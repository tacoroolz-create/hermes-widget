import Foundation
import AVFoundation

/// Audiobook mode for the user's own text files.
///
/// "Hey Hermes, read me widget notes" → reads ~/HermesReading/widget_notes.txt
/// paragraph by paragraph. Position is bookmarked so she can resume later.
/// Independent of Voice: owns its own AVSpeechSynthesizer and reads the same
/// `voice.id` setting, so it works regardless of the `voice.enabled` flag.
final class Reader: NSObject, AVSpeechSynthesizerDelegate {

    /// Fires once when the reader stops — either it reached the end, or
    /// `stop()` was called. The caller (AppDelegate) doesn't need this, but
    /// it's here for future wiring.
    var onStop: (() -> Void)?

    /// Fires with true when the Reader starts producing sound and false when
    /// it goes quiet. main.swift wires it to Voice's mic gate so the open
    /// microphone doesn't transcribe the book being read aloud.
    var onSpeaking: ((Bool) -> Void)?

    private let synth = AVSpeechSynthesizer()
    private var paragraphs: [String] = []
    private var index = 0
    private var filename = ""
    private var paused = false
    private var reading = false
    /// Reading and not paused — the wake word pauses only in that state.
    var isReading: Bool { reading && !paused }
    /// The last utterance of the current paragraph — the delegate only
    /// advances the index when THIS one finishes, so multi-utterance
    /// paragraphs (split for being over the char cap) play in full.
    private var lastUtterance: AVSpeechUtterance?

    /// ~/HermesReading/ — created on first use if missing.
    private let folder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("HermesReading")

    /// ~/HermesReading/.bookmarks.json — { "filename.txt": paragraphIndex }
    private var bookmarksURL: URL { folder.appendingPathComponent(".bookmarks.json") }

    // Bookmarks keyed by filename.
    private var bookmarks: [String: Int] = [:]

    override init() {
        super.init()
        synth.delegate = self
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        loadBookmarks()
    }

    // MARK: - Public API

    /// Load a file by fuzzy name and begin reading from the bookmarked position.
    /// Returns false (without speaking) when no file matched.
    @discardableResult
    func read(_ name: String) -> Bool {
        guard let (file, actual) = resolve(name) else {
            speak("I couldn't find a file called \(name) in your reading folder.")
            return false
        }
        guard let text = try? String(contentsOf: file, encoding: .utf8), !text.isEmpty else {
            speak("That file is empty.")
            return false
        }
        // Stop any current reading before switching files — without this,
        // the synthesiser queues the new file behind the old one and the
        // delegate fires at the wrong index, corrupting the bookmark.
        synth.stopSpeaking(at: .immediate)
        filename = actual
        paragraphs = chunk(text)
        guard !paragraphs.isEmpty else {
            speak("There's nothing to read in that file.")
            return false
        }
        // Resume from bookmark, or start at the top.
        index = min(bookmarks[actual] ?? 0, paragraphs.count - 1)
        paused = false
        reading = true
        speakParagraph()
        return true
    }

    /// Pause: stops after the current paragraph finishes. If she's mid-word,
    /// the current utterance is cancelled and re-queued later.
    func pause() {
        guard reading else { return }
        paused = true
        synth.stopSpeaking(at: .word)   // let the current word finish, then silence
    }

    /// Resume: picks up at the current index (the next unread paragraph).
    func resume() {
        guard !reading || paused else { return }
        guard index < paragraphs.count else { return }
        paused = false
        reading = true
        speakParagraph()
    }

    /// Go back one paragraph and speak it.
    func backUp() {
        guard !paragraphs.isEmpty else { return }
        index = max(0, index - 1)
        saveBookmark()
        // Restart from here even if paused — "back up" implies she wants to hear it.
        paused = false
        reading = true
        synth.stopSpeaking(at: .immediate)
        speakParagraph()
    }

    /// Skip ahead one paragraph and speak it.
    func skipAhead() {
        guard !paragraphs.isEmpty else { return }
        index = min(paragraphs.count - 1, index + 1)
        saveBookmark()
        paused = false
        reading = true
        synth.stopSpeaking(at: .immediate)
        speakParagraph()
    }

    /// Save the current position explicitly.
    func bookmark() {
        guard !filename.isEmpty else { return }
        saveBookmark()
    }

    /// Stop reading. The bookmark persists; the in-memory reading state is cleared.
    func stop() {
        synth.stopSpeaking(at: .immediate)
        reading = false
        paused = false
        onStop?()
    }

    // MARK: - Desktop file management

    /// All files in ~/HermesReading/ with their bookmark position and paragraph
    /// count — for the Reading List window. The position is clamped to the
    /// total so a bookmark from a longer-ago version of the file does not read
    /// "paragraph 17 of 12".
    func listFiles() -> [(name: String, position: Int, total: Int)] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil) else { return [] }
        return entries
            .filter { !($0.lastPathComponent.hasPrefix(".")) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                let name = url.lastPathComponent
                let total: Int
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    total = chunk(text).count
                } else { total = 0 }
                let pos = min(bookmarks[name] ?? 0, max(0, total - 1))
                return (name: name, position: pos + 1, total: total)
            }
    }

    /// Delete a file from ~/HermesReading/ and forget its bookmark. No-op if
    /// the file does not exist — the caller (the Reading List window) just
    /// wants it gone from the list either way.
    func removeFile(_ name: String) {
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        bookmarks.removeValue(forKey: name)
        persistBookmarks()
        // If the file being removed is the one currently loaded, stop reading
        // and clear the in-memory state — without this, resume/backUp/skipAhead
        // would speak the deleted file's cached paragraphs and write a stale
        // bookmark back to the file that was just removed.
        if filename == name {
            stop()
            filename = ""
            paragraphs = []
            index = 0
        }
    }

    /// Resolve a filename (as shown in the Reading List) to its URL in the
    /// reading folder. For the "Read Now" button.
    func fileURL(for name: String) -> URL? {
        let url = folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Internals

    /// Speak the current paragraph, then advance. The delegate callback
    /// `didFinish` chains the next one.
    private func speakParagraph() {
        guard reading, !paused, index < paragraphs.count else { return }
        let clean = Voice.plain(paragraphs[index])
        guard !clean.isEmpty else {
            // Skip empty paragraphs (e.g. trailing whitespace) and move on.
            // A while-style loop isn't possible here (we're in a function that
            // the delegate re-enters), so recursion is fine — empty paragraphs
            // from Voice.plain() are rare and shallow.
            index += 1
            saveBookmark()
            speakParagraph()
            return
        }
        // Split long paragraphs at sentence boundaries so nothing is lost.
        // AVSpeechSynthesizer caps utterances at ~1200 chars; without this,
        // a 5000-char paragraph would speak its first 1200 and drop the rest.
        let pieces = splitSentences(clean, max: 1100)
        for (i, piece) in pieces.enumerated() {
            let u = AVSpeechUtterance(string: piece)
            u.voice = Voice.appleVoice()
            u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9   // audiobook pace
            // Mark the last piece so the delegate knows when the paragraph
            // is done — not just one of its sentence-chunks.
            if i == pieces.count - 1 { lastUtterance = u }
            synth.speak(u)
        }
    }

    /// AVSpeechSynthesizerDelegate: one utterance finished. Only advance the
    /// paragraph index when the LAST utterance of the paragraph completes —
    /// long paragraphs are split into sentence-chunks, and firing on every
    /// chunk would skip the rest of the paragraph.
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        onSpeaking?(true)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        // Whatever else this callback decides, an empty queue means silence.
        defer { if !s.isSpeaking { onSpeaking?(false) } }
        guard reading, !paused, u === lastUtterance else { return }
        lastUtterance = nil
        index += 1
        saveBookmark()
        if index >= paragraphs.count {
            // End of file: stop reading, leave the bookmark at the end so a
            // resume is a no-op (or a re-read if she says "back up").
            reading = false
            onStop?()
            return
        }
        speakParagraph()
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        // Cancellation comes from pause/stop/backUp/skipAhead — they each set
        // the right state before cancelling. Just release the mic gate when
        // the queue actually went quiet.
        if !s.isSpeaking { onSpeaking?(false) }
    }

    // MARK: - Chunking

    /// Split on blank lines (one or more empty lines between paragraphs).
    /// Each non-empty chunk is one utterance (further split by `splitSentences`
    /// if it exceeds the char cap).
    private func chunk(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Break a paragraph into ≤max-char pieces at sentence boundaries (. ! ?),
    /// falling back to word boundaries when no sentence end is in range.
    /// Short paragraphs return a single piece.
    private func splitSentences(_ text: String, max: Int) -> [String] {
        guard text.count > `max` else { return [text] }
        var out: [String] = []
        var rest = text[...]
        while !rest.isEmpty {
            if rest.count <= `max` { out.append(String(rest)); break }
            // Find the last sentence end within the cap.
            let chunk = rest.prefix(`max`)
            let cut = chunk.lastIndex(where: { ".!?".contains($0) }) ?? chunk.lastIndex(of: " ")
            if let cut {
                out.append(String(rest[...cut]).trimmingCharacters(in: .whitespaces))
                rest = rest[rest.index(after: cut)...]
            } else {
                out.append(String(chunk))
                rest = rest[chunk.endIndex...]
            }
        }
        return out.filter { !$0.isEmpty }
    }

    // MARK: - File resolution (fuzzy)

    /// Fuzzy-match a spoken name to a file in ~/HermesReading/.
    /// "widget notes" matches "widget_notes.txt", "widget notes.md",
    /// "Widget Notes.txt", etc. Returns (URL, actualFilename) or nil.
    private func resolve(_ name: String) -> (URL, String)? {
        let key = name.lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil) else { return nil }

        // 1. Exact match (case-insensitive, spaces ↔ underscores).
        for entry in entries {
            let base = entry.lastPathComponent.lowercased()
            if base == key + ".txt" || base == key + ".md" || base == key {
                return (entry, entry.lastPathComponent)
            }
        }

        // 2. Fuzzy: all the words in `name` appear in the filename in order.
        let words = name.lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "_" })
            .map(String.init)
            .filter { !$0.isEmpty }
        for entry in entries {
            let base = entry.lastPathComponent.lowercased()
                .replacingOccurrences(of: "_", with: " ")
            if words.allSatisfy({ base.contains($0) }) && !words.isEmpty {
                return (entry, entry.lastPathComponent)
            }
        }

        // 3. Single-word fuzzy: filename contains the word.
        if words.count == 1 {
            for entry in entries {
                if entry.lastPathComponent.lowercased().contains(words[0]) {
                    return (entry, entry.lastPathComponent)
                }
            }
        }
        return nil
    }

    // MARK: - Bookmarks

    private func loadBookmarks() {
        guard let data = try? Data(contentsOf: bookmarksURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Int]
        else { return }
        bookmarks = dict
    }

    private func saveBookmark() {
        guard !filename.isEmpty else { return }
        bookmarks[filename] = index
        persistBookmarks()
    }

    /// Write the bookmarks dictionary to disk. Called from `saveBookmark`
    /// (after reading a paragraph) and from `removeFile` (when a file is
    /// deleted via the Reading List window).
    private func persistBookmarks() {
        guard let data = try? JSONSerialization.data(
            withJSONObject: bookmarks, options: [.prettyPrinted]) else { return }
        try? data.write(to: bookmarksURL, options: .atomic)
    }

    // MARK: - Fallback TTS for error messages

    /// Speak a short error message using the same voice. Bypasses paragraph
    /// tracking — these are one-off announcements, not reading.
    private func speak(_ text: String) {
        let clean = Voice.plain(text)
        guard !clean.isEmpty else { return }
        let u = AVSpeechUtterance(string: String(clean.prefix(1200)))
        u.voice = Voice.appleVoice()
        synth.speak(u)
    }
}
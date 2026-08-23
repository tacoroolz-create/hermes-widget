import AppKit

/// Making a character, from inside the app.
///
/// `tools_build_char.py` already turns one hero render into a whole character —
/// eight expressions, an idle strip and a portrait sheet, all registered against
/// each other. It was a command line tool in a checkout, which meant the roster
/// was fixed at four for anybody who was not the author. This is the same script
/// with a file picker in front of it, writing into `Support.characters` rather
/// than into the bundle.
///
/// Also the way a character *pack* gets in and out: a pack is just that folder,
/// so importing is a copy and exporting is a copy the other way.
enum CharacterPipeline {
    enum Failure: LocalizedError {
        case noPython, noScript, noPillow, badName(String), exists(String)
        case scriptFailed(String), notACharacter(String)

        var errorDescription: String? {
            switch self {
            case .noPython:
                return "Python 3 was not found. Install the Command Line Tools "
                     + "(xcode-select --install) or Homebrew's python3."
            case .noScript:
                return "The character builder is missing from the app bundle."
            case .noPillow:
                return "Building a character needs the Pillow imaging library.\n\n"
                     + "Install it with:\n    python3 -m pip install --user Pillow\n\n"
                     + "Then try again. Importing an existing character folder "
                     + "works without it."
            case .badName(let why):
                return why
            case .exists(let name):
                return "A character called \"\(name)\" already exists."
            case .notACharacter(let why):
                return why
            case .scriptFailed(let detail):
                // The script's own diagnosis is far better than anything this
                // layer could invent — it knows about backdrop keying, head
                // measurement and every other way a render can defeat it.
                return "The character could not be built.\n\n\(detail)"
            }
        }
    }

    /// Folder names become URL path components and directory names, so the set
    /// is deliberately narrow rather than merely escaped.
    static func slug(from raw: String) throws -> String {
        let cleaned = raw.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter && $0.isASCII || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !cleaned.isEmpty else {
            throw Failure.badName("A character needs a name — letters, numbers and dashes.")
        }
        guard cleaned.count <= 40 else {
            throw Failure.badName("That name is too long. Forty characters at most.")
        }
        guard !Character.all.contains(where: { $0.name == cleaned }) else {
            throw Failure.exists(cleaned)
        }
        return cleaned
    }

    // MARK: - Building from one image

    /// A build in progress, so the Cancel button on the progress sheet is a
    /// real one rather than a way to hide the sheet while the minute of work
    /// carries on and adopts a character nobody is waiting for any more.
    ///
    /// Main thread only, both sides: `build` fills `process` in on main, so a
    /// `cancel()` that lands before the child is even up is still honoured
    /// the moment there is something to kill.
    final class Build {
        fileprivate var process: Process?
        fileprivate(set) var cancelled = false

        func cancel() {
            cancelled = true
            process?.terminate()
        }
    }

    /// Run `tools_build_char.py <image> <slug>`, writing into the user's
    /// characters directory. Long enough to block on — a minute or so — so it
    /// runs off the main queue and reports back on it.
    ///
    /// The returned handle is the interrupt: `cancel()` kills the child, and
    /// the half-written character directory is removed on the way out by the
    /// same path a failed build uses.
    @discardableResult
    static func build(image: URL, name: String, glow: Bool,
                      then done: @escaping (Result<String, Error>) -> Void) -> Build {
        let handle = Build()
        let finish = { (result: Result<String, Error>) in
            DispatchQueue.main.async { done(result) }
        }
        let slug: String
        do { slug = try self.slug(from: name) } catch {
            finish(.failure(error))
            return handle
        }

        guard let script = Bundle.main.url(forResource: "tools_build_char", withExtension: "py",
                                           subdirectory: "web") else {
            finish(.failure(Failure.noScript))
            return handle
        }
        guard let python = python() else {
            finish(.failure(Failure.noPython))
            return handle
        }

        DispatchQueue.global(qos: .userInitiated).async {
            guard hasPillow(python) else { return finish(.failure(Failure.noPillow)) }

            var args = [script.path, image.path, slug]
            if glow { args.append("--glow") }

            let process = Process()
            process.executableURL = python
            process.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["HERMES_CHARACTERS_DIR"] = Support.characters.path
            process.environment = env
            // The script resolves its own ROOT from __file__, but a relative
            // input path would still be read against the working directory.
            process.currentDirectoryURL = script.deletingLastPathComponent()

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            do { try process.run() } catch {
                return finish(.failure(Failure.scriptFailed(error.localizedDescription)))
            }
            // The child is up: hand it to the Cancel button, and honour a
            // cancel that got here first.
            DispatchQueue.main.async {
                handle.process = process
                if handle.cancelled { process.terminate() }
            }
            // Read before waiting: a pipe that fills up blocks the child, and
            // this one prints a line per frame.
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            let log = String(decoding: output, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0 else {
                // A half-written directory would show up in the roster as a
                // broken character; the build either produced one or it did not.
                try? FileManager.default.removeItem(at: Support.characters
                    .appendingPathComponent(slug))
                return finish(.failure(Failure.scriptFailed(
                    log.isEmpty ? "The builder exited with status \(process.terminationStatus)."
                                : String(log.suffix(1500)))))
            }
            writeManifest(slug: slug, label: name, log: log)
            finish(.success(slug))
        }
        return handle
    }

    /// `--glow` prints the block characters.json wants; the label is whatever
    /// the user typed before it was slugged. Written here rather than by the
    /// script because the script does not know it is building for the widget.
    private static func writeManifest(slug: String, label: String, log: String) {
        var manifest: [String: Any] = [
            "label": label.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        if let glow = parseGlow(log) { manifest["glow"] = glow }
        let url = Support.characters.appendingPathComponent(slug)
            .appendingPathComponent("character.json")
        guard let data = try? JSONSerialization.data(withJSONObject: manifest,
                                                     options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? data.write(to: url)
    }

    /// Pull the numbers out of the `"glow": { ... }` block the script prints.
    /// Regex rather than a JSON parse: what it prints is a fragment of a larger
    /// document, surrounded by prose.
    private static func parseGlow(_ log: String) -> [String: Any]? {
        func number(_ key: String) -> Double? {
            let pattern = "\"\(key)\"\\s*:\\s*(-?[0-9.]+)"
            guard let match = log.range(of: pattern, options: .regularExpression) else { return nil }
            return Double(log[match].split(separator: ":").last?
                .trimmingCharacters(in: .whitespaces) ?? "")
        }
        guard let x = number("x"), let y = number("y"), let size = number("size")
        else { return nil }
        var glow: [String: Any] = ["x": x, "y": y, "size": size]
        if let match = log.range(of: "\"color\"\\s*:\\s*\"([0-9, ]+)\"",
                                 options: .regularExpression) {
            glow["color"] = log[match].split(separator: "\"")
                .last.map(String.init) ?? "255,60,40"
        }
        return glow
    }

    // MARK: - Packs

    /// Copy a character folder in. The check is the same one the roster applies
    /// — an `idle_strip.png` — so a folder that imports is a folder that appears.
    static func importPack(_ source: URL) throws -> String {
        let name = source.lastPathComponent
        guard FileManager.default.fileExists(
            atPath: source.appendingPathComponent("idle_strip.png").path)
        else {
            throw Failure.notACharacter(
                "\"\(name)\" does not look like a character — there is no "
                + "idle_strip.png in it.")
        }
        let slug = try self.slug(from: name)
        let destination = Support.characters.appendingPathComponent(slug)
        try FileManager.default.copyItem(at: source, to: destination)
        // The builder's backups are source history, not artwork, and they
        // double the size of a pack.
        for file in (try? FileManager.default.contentsOfDirectory(
            at: destination, includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent.hasSuffix(".orig.png") {
            try? FileManager.default.removeItem(at: file)
        }
        return slug
    }

    static func exportPack(_ name: String, to directory: URL) throws {
        let source = Support.characters.appendingPathComponent(name)
        try FileManager.default.copyItem(
            at: source, to: directory.appendingPathComponent(name))
    }

    /// Only ever a user character — the bundled four are inside the app and
    /// `Entry.removable` is false for them.
    static func remove(_ name: String) throws {
        let target = Support.characters.appendingPathComponent(name)
        // Refuse anything that is not a direct child, so a name that walked out
        // of the directory cannot delete elsewhere.
        guard target.deletingLastPathComponent().standardizedFileURL
            == Support.characters.standardizedFileURL
        else { throw Failure.badName("Refusing to delete outside the characters folder.") }
        try FileManager.default.removeItem(at: target)
    }

    // MARK: - Python

    private static func python() -> URL? {
        for path in ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
        where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// Checked up front so the failure is one sentence about Pillow rather than
    /// a traceback the script prints after the file picker has closed.
    private static func hasPillow(_ python: URL) -> Bool {
        let process = Process()
        process.executableURL = python
        process.arguments = ["-c", "import PIL"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

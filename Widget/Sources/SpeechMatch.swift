import Foundation

/// Spoken-text matching shared by the intent table and the name catalogs
/// (stations, files, Spotify results).
///
/// The recogniser swaps letters that sound alike and drops or invents a
/// character. Two scores cover that: edit distance for typos, and a short
/// phonetic key — the same idea as Double Metaphone (consonant classes, a
/// second key where C/G fork) — for "radio"/"rado" and "music"/"musik".
/// Catalog matches stay in `nameScore`; command phrases stay in `phraseScore`,
/// which refuses a long sentence that merely contains a short command.
enum SpeechMatch {

    // MARK: - Scores

    /// 1 when `spoken` is `phrase`, otherwise edit-distance similarity, raised
    /// when the words sound the same in order. 0 when the lengths disagree
    /// enough that this is a sentence, not a misheard command.
    static func phraseScore(_ spoken: String, _ phrase: String) -> Double {
        if spoken == phrase { return 1 }
        guard !spoken.isEmpty, !phrase.isEmpty else { return 0 }
        let ratio = Double(min(spoken.count, phrase.count)) / Double(max(spoken.count, phrase.count))
        if ratio < 0.75 { return 0 }
        let a = tokens(spoken)
        let b = tokens(phrase)
        if abs(a.count - b.count) > 1 { return 0 }
        let sim = similarity(spoken, phrase)
        if a.count == b.count, !a.isEmpty,
           zip(a, b).allSatisfy({ $0 == $1 || sameSound($0, $1) }) {
            return max(sim, 0.9)
        }
        return sim
    }

    /// How confidently `query` names `candidate`. 0 means "don't use this".
    ///
    /// Equality and a real substring win. A short fragment hiding inside a
    /// longer title does not — that is what made "blue" play a track named
    /// inside "kind of blue". Phonetic agreement of the whole token list is
    /// next, then a high edit-distance score.
    static func nameScore(_ query: String, _ candidate: String) -> Double {
        let q = fold(query)
        let n = fold(candidate)
        if q.isEmpty || n.isEmpty { return 0 }
        if q == n { return 1 }
        if n.contains(q), q.count >= 3 { return 0.93 }
        if q.contains(n), n.count >= 5, Double(n.count) / Double(q.count) >= 0.6 {
            return 0.9
        }
        let qt = tokens(query)
        let nt = tokens(candidate)
        if !qt.isEmpty, qt.count == nt.count,
           zip(qt, nt).allSatisfy({ $0 == $1 || sameSound($0, $1) }) {
            return 0.88
        }
        if qt.count >= 2, qt.allSatisfy({ t in nt.contains { $0 == t || sameSound($0, t) } }) {
            let cover = Double(qt.count) / Double(max(nt.count, 1))
            if cover >= 0.5 { return 0.8 }
        }
        let sim = similarity(q, n)
        return sim >= 0.86 ? sim : 0
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let m = max(a.count, b.count)
        if m == 0 { return 1 }
        return 1 - Double(levenshtein(a, b)) / Double(m)
    }

    static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
    }

    /// Letters and digits, lowercased. The same fold the radio name matcher
    /// uses, so "plaza.one" and "plaza one" agree before any phonetic step.
    static func fold(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: - Phonetic key

    /// True when the two words collapse to the same primary or alternate key.
    static func sameSound(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let ka = keys(a)
        let kb = keys(b)
        guard !ka.primary.isEmpty, !kb.primary.isEmpty else { return false }
        return ka.primary == kb.primary || ka.primary == kb.alternate
            || ka.alternate == kb.primary || ka.alternate == kb.alternate
    }

    /// Primary and alternate keys, at most 6 characters.
    ///
    /// Vowels are kept only as the first letter (so "radio" and "rado" share
    /// a start). Consonants fold into classes the recogniser confuses:
    /// z/s, d/t, v/f, c/k/q. The alternate key flips the two letters that
    /// genuinely fork — C and G before E/I/Y — which is the Double Metaphone
    /// distinction worth keeping without the rest of that table.
    static func keys(_ word: String) -> (primary: String, alternate: String) {
        let chars: [Swift.Character] = Array(word.lowercased().filter { $0.isLetter })
        guard !chars.isEmpty else { return ("", "") }
        return (encode(chars, soft: true), encode(chars, soft: false))
    }

    /// `Swift.Character`, not the app's `enum Character` in Character.swift.
    /// That enum is in the same module, so an unqualified `Character` is the
    /// roster type and this function does not compile.
    private static func encode(_ chars: [Swift.Character], soft: Bool) -> String {
        var out = ""
        var prev: Swift.Character = "\0"
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            let next = i + 1 < chars.count ? chars[i + 1] : "\0"
            let vowel = "aeiouy".contains(ch)

            if ch == "w", "aeiou".contains(next) {
                i += 1
                continue
            }
            if vowel {
                if out.isEmpty {
                    let v: Swift.Character = ch == "y" ? "a" : ch
                    out.append(v)
                    prev = v
                }
                i += 1
                continue
            }
            if ch == "h" && !out.isEmpty {
                i += 1
                continue
            }
            if ch == "p", next == "h" {
                if prev != "f" { out.append("f"); prev = "f" }
                i += 2
                if out.count >= 6 { break }
                continue
            }

            let mapped: Swift.Character
            switch ch {
            case "b": mapped = "b"
            case "f", "v": mapped = "f"
            case "p": mapped = "p"
            case "c", "k", "q":
                mapped = (soft && "eiy".contains(next)) ? "s" : "k"
            case "d", "t": mapped = "t"
            case "g":
                mapped = (soft && "eiy".contains(next)) ? "j" : "k"
            case "j": mapped = "j"
            case "l": mapped = "l"
            case "m": mapped = "m"
            case "n": mapped = "n"
            case "r": mapped = "r"
            case "s", "z", "x": mapped = "s"
            case "h", "w", "y": mapped = ch
            default:
                i += 1
                continue
            }
            if mapped != prev {
                out.append(mapped)
                prev = mapped
            }
            i += 1
            if out.count >= 6 { break }
        }
        return out
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let left = Array(a)
        let right = Array(b)
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }
        var prev = Array(0...right.count)
        var curr = Array(repeating: 0, count: right.count + 1)
        for i in 1...left.count {
            curr[0] = i
            for j in 1...right.count {
                let cost = left[i - 1] == right[j - 1] ? 0 : 1
                curr[j] = min(curr[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[right.count]
    }
}

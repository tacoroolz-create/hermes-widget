import Foundation

/// Word lookups through dictionaryapi.dev — free, keyless, no account.
///
/// Sibling of the radio-browser directory in `RadioController`: a public API
/// with nothing to configure, so a definition works on a fresh install with no
/// backend set up at all. Only the word being looked up leaves the machine.
enum Define {

    /// Look a word up. Hands back a spoken-ready sentence, or nil when the
    /// word has no entry (the API answers 404 with a JSON object rather than
    /// the usual array) or the network is down. Completion is on main.
    static func look(up word: String, completion: @escaping (String?) -> Void) {
        let enc = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word
        Net.get("https://api.dictionaryapi.dev/api/v2/entries/en/\(enc)",
                parse: { parse($0, word: word) }, completion: completion)
    }

    /// First definition of the first entry, with its part of speech:
    /// "Ephemeral, adjective: lasting for a very short time." One definition,
    /// not the list — this is spoken aloud, and the second sense of a word is
    /// something to ask a follow-up about rather than sit through.
    static func parse(_ data: Data, word: String) -> String? {
        guard let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let entry = entries.first,
              let meaning = (entry["meanings"] as? [[String: Any]])?.first,
              let definition = (meaning["definitions"] as? [[String: Any]])?
                  .first?["definition"] as? String,
              !definition.isEmpty
        else { return nil }
        let headword = (entry["word"] as? String ?? word).capitalized
        let part = meaning["partOfSpeech"] as? String ?? ""
        return part.isEmpty ? "\(headword): \(definition)"
                            : "\(headword), \(part): \(definition)"
    }
}

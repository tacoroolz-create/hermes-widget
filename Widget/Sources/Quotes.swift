import Foundation

/// Two more keyless public APIs, in the same spirit as `Define`: a Kanye line
/// when you need inspiration, a zen quote when you need to come down. No
/// account, nothing to configure, and the request carries nothing but the ask.
enum Quotes {

    /// A random Kanye West line — api.kanye.rest answers `{"quote": "..."}`.
    static func kanye(completion: @escaping (String?) -> Void) {
        Net.get("https://api.kanye.rest", parse: parseKanye, completion: completion)
    }

    /// A random zen quote — zenquotes.io answers a one-element array of
    /// `{"q": quote, "a": author}`.
    static func zen(completion: @escaping (String?) -> Void) {
        Net.get("https://zenquotes.io/api/random", parse: parseZen, completion: completion)
    }

    static func parseKanye(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let quote = (obj["quote"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !quote.isEmpty
        else { return nil }
        return "Kanye says: \(quote)"
    }

    static func parseZen(_ data: Data) -> String? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let first = list.first,
              let quote = (first["q"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !quote.isEmpty
        else { return nil }
        let author = (first["a"] as? String) ?? ""
        // zenquotes rate-limits at five calls per thirty seconds and says so
        // in the shape of a quote, attributed to itself. Speaking that back
        // as wisdom is worse than admitting the miss.
        guard author != "zenquotes.io" else { return nil }
        return author.isEmpty ? quote : "\(quote) — \(author)."
    }
}

import Foundation
import NaturalLanguage

/// Wikipedia, through its REST feed — free, keyless, no account.
///
/// Two things live here because they are the same host and the same manners:
/// the summary of a subject ("who is Ada Lovelace"), and what happened on a
/// date. The first is the one that matters — it answers a factual question
/// with no model running at all, which is the whole point of the commands in
/// this corner of the app.
enum Wiki {

    /// The lead paragraph for `subject`, cut to something speakable. nil when
    /// there is no such page, when the title is ambiguous, or when the network
    /// is down — the caller passes the question to the AI in all three cases,
    /// which is the better answer for a subject an encyclopedia doesn't have.
    static func look(up subject: String, completion: @escaping (String?) -> Void) {
        let title = subject.replacingOccurrences(of: " ", with: "_")
        let enc = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
        Net.get("https://en.wikipedia.org/api/rest_v1/page/summary/\(enc)",
                parse: parseSummary, completion: completion)
    }

    /// One thing that happened on this date, picked at random from the dozen
    /// or so Wikipedia calls notable. Random rather than first because the
    /// list is in year order, and the oldest entry every morning gets old.
    static func onThisDay(_ date: Date = Date(), completion: @escaping (String?) -> Void) {
        let cal = Calendar.current
        let month = String(format: "%02d", cal.component(.month, from: date))
        let day = String(format: "%02d", cal.component(.day, from: date))
        Net.get("https://en.wikipedia.org/api/rest_v1/feed/onthisday/selected/\(month)/\(day)",
                parse: parseOnThisDay, completion: completion)
    }

    // MARK: - Parsing

    static func parseSummary(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let extract = (obj["extract"] as? String)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !extract.isEmpty
        else { return nil }
        // A disambiguation page is a list of the things the name could mean,
        // read aloud as "X may refer to:" and then nothing. The AI can pick
        // which one was meant; a page of links cannot.
        guard obj["type"] as? String != "disambiguation" else { return nil }
        return firstSentences(extract, 3)
    }

    static func parseOnThisDay(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = obj["selected"] as? [[String: Any]],
              let event = events.randomElement(),
              let text = (event["text"] as? String)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty
        else { return nil }
        guard let year = event["year"] as? Int else { return text }
        // Years before the era are negative in the feed and would otherwise be
        // spoken as "in minus 44".
        return year < 0 ? "In \(-year) B.C., \(text)" : "In \(year), \(text)"
    }

    /// The first `count` sentences. `NLTokenizer`, not Foundation's own
    /// `.bySentences` and not a split on ". ", because both of those end the
    /// sentence at "U.S." — and an encyclopedia lead is made of exactly those.
    static func firstSentences(_ text: String, _ count: Int) -> String {
        var out: [String] = []
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { out.append(sentence) }
            return out.count < count
        }
        return out.isEmpty ? text : out.joined(separator: " ")
    }
}

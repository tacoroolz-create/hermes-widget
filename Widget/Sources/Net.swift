import Foundation

/// One GET, for the keyless public APIs she leans on — the dictionary, the
/// quotes, the encyclopedia, the forecast.
///
/// Each of them wanted the same four lines: fetch, parse off the network
/// thread, hand the result back on main, and treat every failure alike, since
/// one miss is one apology and no caller can act on the difference between a
/// 404 and a dead wifi. Four copies of that was three too many.
enum Net {
    /// Public APIs ask to be told who is calling, and Wikipedia's will refuse a
    /// request that does not say. One string so there is one to change.
    static let agent = "HermesWidget/1.0 (https://github.com/tacoroolz-create/hermes-widget)"

    /// GET `address`, parse the body, hand back the result on main. nil for
    /// anything that didn't arrive, didn't parse, or wasn't an answer.
    ///
    /// Ten seconds, not the default sixty: this is spoken aloud, and a reply
    /// that lands a minute after the question is worse than no reply.
    static func get<T>(_ address: String,
                       parse: @escaping (Data) -> T?,
                       completion: @escaping (T?) -> Void) {
        guard let url = URL(string: address) else { return completion(nil) }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let value = data.flatMap(parse)
            DispatchQueue.main.async { completion(value) }
        }.resume()
    }
}

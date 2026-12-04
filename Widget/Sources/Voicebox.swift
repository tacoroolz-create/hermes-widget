import Foundation

/// Text-to-speech through Voicebox, a local server that speaks in cloned voice
/// profiles.
///
/// Nothing here streams: a generation takes as long as the model takes — the
/// first one after a cold start can be a minute while weights load — so `speak`
/// queues the line, waits for the server to call it done, and hands back a
/// finished WAV. `Voice` decides whether that reply is still the current one by
/// the time it arrives.
enum Voicebox {
    struct Profile { let id: String, name: String }

    /// The voices offered in the menu. Filled at launch and whenever the menu
    /// opens, because profiles are created in Voicebox's own window.
    private(set) static var profiles: [Profile] = []

    /// Main queue, both the fetch and the completion.
    static func refresh(_ base: String, completion: @escaping () -> Void = {}) {
        guard let url = endpoint(base, "profiles") else {
            profiles = []
            return completion()
        }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let rows = data.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]]
            } ?? []
            let found = rows.compactMap { row -> Profile? in
                guard let id = row["id"] as? String, let name = row["name"] as? String
                else { return nil }
                return Profile(id: id, name: name)
            }
            DispatchQueue.main.async {
                profiles = found
                completion()
            }
        }.resume()
    }

    /// One line, spoken in one profile. `completion` runs on the main queue;
    /// nil means the server could not be reached, refused, or never finished.
    static func speak(_ text: String, base: String, profile: String,
                      completion: @escaping (Data?) -> Void) {
        func fail(_ why: String) {
            NSLog("voice: voicebox — \(why)")
            DispatchQueue.main.async { completion(nil) }
        }
        guard let url = endpoint(base, "generate") else { return fail("bad address “\(base)”") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // ponytail: /generate rather than /speak, for the two knobs /speak has
        // no room for — /speak always runs the 1.7B model, and rewrites the
        // line through an LLM first when the profile has a personality. Both
        // cost seconds a chat reply cannot spare. Same id, same polling.
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "profile_id": profile,
            "text": String(text.prefix(10000)),
            "model_size": "0.6B",
        ])

        URLSession.shared.dataTask(with: request) { data, response, error in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = json["id"] as? String
            else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let detail = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                return fail("HTTP \(code) \(error?.localizedDescription ?? detail)")
            }
            // Hop off URLSession.shared's serial delegate queue before the
            // blocking poll — sleeping here would stall every other completion
            // in the app (transcription, menu refreshes) for the whole wait.
            DispatchQueue.global(qos: .userInitiated).async {
                guard let audio = wait(for: id, base: base) else {
                    return fail("generation \(id) produced no audio")
                }
                DispatchQueue.main.async { completion(audio) }
            }
        }.resume()
    }

    /// Poll until the generation is done, then fetch it. Called off the main
    /// thread, and blocking is the point — there is nothing else to do.
    ///
    /// ponytail: polling, not the `/generate/{id}/status` SSE stream. One
    /// request every half second for a few seconds of speech is nothing, and
    /// SSE here would be a parser and a connection to keep alive.
    private static func wait(for id: String, base: String) -> Data? {
        let deadline = Date().addingTimeInterval(180)  // a cold model load, once
        var misses = 0
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            guard let url = endpoint(base, "history/\(id)") else { return nil }
            // `Data(contentsOf:)` has no timeout — a server that accepts the
            // connection and never answers pinned this thread, and the first
            // 404 (the row not written yet) aborted the whole generation.
            guard let data = fetch(url, timeout: 5),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let status = json["status"] as? String
            else {
                misses += 1
                if misses >= 6 { return nil }
                continue
            }
            misses = 0
            switch status {
            case "completed":
                guard let audio = endpoint(base, "audio/\(id)") else { return nil }
                return fetch(audio, timeout: 30)
            case "generating", "pending", "queued":
                continue
            default:
                NSLog("voice: voicebox — \(status): \(json["error"] as? String ?? "")")
                return nil
            }
        }
        return nil
    }

    /// A short request with a real timeout. Called off the main thread and
    /// off URLSession's delegate queue, so the wait cannot deadlock either.
    private static func fetch(_ url: URL, timeout: TimeInterval) -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let sem = DispatchSemaphore(value: 0)
        var result: Data?
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if let data, !data.isEmpty,
               (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0) {
                result = data
            }
            sem.signal()
        }.resume()
        guard sem.wait(timeout: .now() + timeout + 1) == .success else { return nil }
        return result
    }

    /// Both custom voice servers take an address typed by hand into the same
    /// field, so they normalise it the same way — see `SpeechService.endpoint`.
    static func endpoint(_ base: String, _ path: String) -> URL? {
        SpeechService.endpoint(base, path)
    }
}

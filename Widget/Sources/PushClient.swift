import Foundation

/// Holds `/api/push` open from the host process, so the agent can speak first.
///
/// The web page is perfectly capable of an `EventSource`, and in browser mode it
/// uses one. It cannot be trusted with it here. WebKit suspends a page whose
/// window has never been on screen — roughly five seconds after load its timers
/// stop and its SSE events queue until the window is ordered front. An idle,
/// hidden chat window is precisely the state a proactive message exists to
/// interrupt, so the page is asleep exactly when it would need to be listening.
///
/// A page doing active work stays awake, which is why the other half of the
/// bubble — a reply landing while the chat is hidden — still comes from the page
/// over the sprite bridge. Only the unprompted case needs a listener that never
/// sleeps, and this process is one.
final class PushClient: NSObject, URLSessionDataDelegate {
    private let url: URL
    private let onMessage: (String) -> Void
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var stopped = false

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        // The stream is idle by design. serve.py sends a comment every 25s, so
        // this only has to outlast a missed ping or two.
        config.timeoutIntervalForRequest = 120
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    init(url: URL, onMessage: @escaping (String) -> Void) {
        self.url = url
        self.onMessage = onMessage
        super.init()
        connect()
    }

    func stop() {
        stopped = true
        task?.cancel()
    }

    private func connect() {
        guard !stopped else { return }
        buffer.removeAll()
        var request = URLRequest(url: url)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        task = session.dataTask(with: request)
        task?.resume()
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        // A stream that never sends a blank line would keep this buffer for
        // the life of the process. A real push frame is a short JSON line.
        if buffer.count > 1_048_576 {
            buffer.removeAll()
            NSLog("push: dropped an oversized event")
            return
        }
        // SSE frames are separated by a blank line. A frame can arrive split
        // across packets, so parse only what is complete and keep the rest.
        let separator = Data("\n\n".utf8)
        while let end = buffer.range(of: separator) {
            let frame = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            buffer.removeSubrange(..<end.upperBound)
            parse(frame)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !stopped else { return }
        // The proxy restarts, the machine sleeps, a stream ends. Reconnect — this
        // is the channel that still has to be there hours from now.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.connect() }
    }

    // MARK: - Parsing

    private func parse(_ frame: String) {
        var isPush = false
        var payload = ""
        for line in frame.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("event:") {
                isPush = line.dropFirst(6).trimmingCharacters(in: .whitespaces) == "push"
            } else if line.hasPrefix("data:") {
                payload += line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            }
            // Anything else is a comment (the keep-alive ping) or a field we
            // do not use.
        }
        guard isPush,
              let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)),
              let text = (object as? [String: Any])?["text"] as? String,
              !text.isEmpty
        else { return }
        onMessage(text)
    }
}

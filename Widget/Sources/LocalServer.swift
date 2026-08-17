import Foundation

/// The local servers Hermes starts for herself — the model behind the agent,
/// and the two behind her voice — so the addresses in the Endpoints window have
/// something listening on them.
///
/// Deliberately child processes and not LaunchAgents: they live and die with
/// Hermes, which is the honest relationship — a model server running for an app
/// that is not open is 3GB of nothing.
///
/// Keyed, because there are three of them now and terminating the model server
/// to start a text-to-speech one would be a memorable bug.
enum LocalServer {
    static let model = "model", speaking = "tts", listening = "stt"

    private static var processes: [String: Process] = [:]

    static func isRunning(_ id: String) -> Bool { processes[id]?.isRunning ?? false }

    /// Start `command`, replacing whatever this app started under `id` before —
    /// a second llama-server on the same port would bind-fail and leave the
    /// first one serving, which looks identical to a relaunch that did nothing.
    static func start(_ id: String, _ command: String) throws {
        stop(id)
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // -l because a GUI app launched from Finder inherits a minimal PATH,
        // and llama-server lives in /opt/homebrew/bin — the same problem
        // ProxyProcess.findPython works around by hand. It is also what makes
        // `~` and a virtualenv's python resolvable in a command someone typed.
        task.arguments = ["-lc", trimmed]
        // No console to write to, and an unread pipe fills and blocks the
        // server once it has logged 64KB.
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        processes[id] = task
    }

    static func stop(_ id: String) {
        // `sh -lc` execs the command in place, so terminating the shell pid
        // terminates the server itself rather than orphaning it.
        processes[id]?.terminate()
        processes[id] = nil
    }

    static func stopAll() {
        for id in processes.keys { stop(id) }
    }

    /// Start it only if it is not already up — ours from earlier in this launch,
    /// or one the user started in a terminal, which `probe` is how we find out
    /// about. Starting a second copy would bind-fail against the first and leave
    /// the feature working for reasons nobody could explain later.
    ///
    /// Silent either way. This runs at launch and before she speaks; a modal in
    /// either place would be worse than falling back to the system voice.
    static func ensure(_ id: String, command: String, probe: URL?) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRunning(id) else { return }
        guard let probe else {
            try? start(id, trimmed)
            return
        }
        var request = URLRequest(url: probe)
        request.timeoutInterval = 2
        URLSession.shared.dataTask(with: request) { _, response, _ in
            // Any answer at all — a 404 included — means something is listening.
            guard response == nil else { return }
            DispatchQueue.main.async { try? start(id, trimmed) }
        }.resume()
    }
}

import Foundation
import Darwin

/// The local servers Hermes starts for herself — the model behind the agent,
/// and the two behind her voice — so the addresses in the Endpoints window have
/// something listening on them.
///
/// Deliberately child processes and not LaunchAgents: they live and die with
/// Hermes, which is the honest relationship — a model server running for an
/// app that is not open is 3GB of nothing.
///
/// Keyed, because there are three of them now and terminating the model server
/// to start a text-to-speech one would be a memorable bug.
///
/// All of this runs on the main queue. The probe and the process-exit handler
/// hop there before touching `processes`.
enum LocalServer {
    static let model = "model", speaking = "tts", listening = "stt"

    private static var processes: [String: Process] = [:]
    /// A probe is already in flight. `speak` calls `ensure` on every line, and
    /// without this each of them launched another server while the first probe
    /// was still waiting.
    private static var probing: Set<String> = []
    /// Bumped by `stop` so a restart scheduled for an unexpected exit does not
    /// fire after the user (or a new `start`) already shut that server down.
    private static var generation: [String: Int] = [:]
    /// Crashes inside a two-minute window. Past three, stop trying — a bad
    /// command that exits immediately would otherwise respawn forever.
    private static var crashes: [String: (count: Int, window: Date)] = [:]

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
        // `exec` for a simple command replaces the shell, so terminate() hits
        // the server and not a shell that has already forked it off.
        task.arguments = ["-lc", shellScript(trimmed)]
        // No console to write to, and an unread pipe fills and blocks the
        // server once it has logged 64KB.
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let gen = generation[id] ?? 0
        task.terminationHandler = { finished in
            DispatchQueue.main.async {
                unexpectedExit(id, command: trimmed, task: finished, generation: gen)
            }
        }
        try task.run()
        processes[id] = task
    }

    static func stop(_ id: String) {
        generation[id, default: 0] += 1
        guard let task = processes.removeValue(forKey: id) else { return }
        end(task)
    }

    static func stopAll() {
        for id in Array(processes.keys) { stop(id) }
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
        guard !trimmed.isEmpty, processes[id] == nil, !probing.contains(id) else { return }
        guard let probe else {
            try? start(id, trimmed)
            return
        }
        probing.insert(id)
        var request = URLRequest(url: probe)
        request.timeoutInterval = 2
        URLSession.shared.dataTask(with: request) { _, response, error in
            DispatchQueue.main.async {
                probing.remove(id)
                // Any answer at all — a 404 included — means something is listening.
                if response != nil { return }
                // A timeout is not a free port. Connection refused is.
                if let error = error as NSError?, error.code == NSURLErrorTimedOut {
                    NSLog("local server \(id): probe timed out; not starting a second copy")
                    return
                }
                guard processes[id] == nil else { return }
                try? start(id, trimmed)
            }
        }.resume()
    }

    /// `sh -lc` execs a simple command and stays around for a pipeline. The
    /// shell has to stay for `&&` and redirects, and `stop` still signals it.
    private static func shellScript(_ command: String) -> String {
        let meta = CharacterSet(charactersIn: ";|&()<>`$\\\n")
        if command.rangeOfCharacter(from: meta) != nil { return command }
        return "exec \(command)"
    }

    private static func end(_ task: Process) {
        guard task.isRunning else { return }
        task.terminate()
        let deadline = Date().addingTimeInterval(0.4)
        while task.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if task.isRunning { kill(task.processIdentifier, SIGKILL) }
    }

    private static func unexpectedExit(_ id: String, command: String, task: Process, generation gen: Int) {
        guard processes[id] === task else { return }
        processes[id] = nil
        guard generation[id] == gen else { return }
        let now = Date()
        var info = crashes[id] ?? (0, now)
        if now.timeIntervalSince(info.window) > 120 { info = (0, now) }
        info.count += 1
        crashes[id] = info
        guard info.count <= 3 else {
            NSLog("local server \(id) exited repeatedly; not restarting")
            return
        }
        let delay = Double(info.count)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard generation[id] == gen, processes[id] == nil else { return }
            NSLog("local server \(id) exited; restarting")
            try? start(id, command)
        }
    }
}

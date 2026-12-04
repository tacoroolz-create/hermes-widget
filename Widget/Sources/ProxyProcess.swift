import Foundation

/// Runs the bundled `serve.py` as a child process.
///
/// WIDGET_HANDOFF §5 "Later, optional": this is the one thing keeping the app
/// dependent on a system Python. Replacing it with WKURLSchemeHandler +
/// URLSession is ~100 lines and deliberately not v1 work.
final class ProxyProcess {
    let port: Int
    private let process = Process()

    enum StartError: LocalizedError {
        case noPython, noScript, launchFailed(String)

        var errorDescription: String? {
            switch self {
            case .noPython:
                return "Python 3 was not found.\n\nInstall the Command Line Tools "
                     + "(xcode-select --install) or Homebrew's python3, then reopen Vera Agent."
            case .noScript:
                return "serve.py is missing from the app bundle. The build is incomplete."
            case .launchFailed(let detail):
                return "Could not start the local proxy: \(detail)"
            }
        }
    }

    init() throws {
        guard let script = Bundle.main.url(forResource: "serve", withExtension: "py",
                                           subdirectory: "web")
        else { throw StartError.noScript }
        guard let python = Self.findPython() else { throw StartError.noPython }

        port = Self.freePort()

        var env = ProcessInfo.processInfo.environment
        env["HERMES_SKIN_PORT"] = String(port)
        env["HERMES_SKIN_HOST"] = "127.0.0.1"
        // serve.py exits when this pid does, so a crash here cannot leave an
        // orphaned server holding a port and a Hermes API key.
        env["HERMES_SKIN_PARENT_PID"] = String(ProcessInfo.processInfo.processIdentifier)
        // Which Hermes profile answers, remembered from last launch. serve.py
        // reads that profile's own home, key and api_server port, so this is
        // also what decides the upstream — hence no port here. A hand-set
        // HERMES_API_URL still overrides the lot.
        if !Profile.saved.isEmpty {
            env["HERMES_PROFILE"] = Profile.saved
        }
        // Which agent answers, remembered from last launch. serve.py owns the
        // live value once running; this only decides where it starts.
        env["HERMES_BACKEND"] = Backend.saved
        // Same shape for the folder the agent may work in. Unset means serve.py
        // picks — home, deliberately not the bundle this script was read from.
        if !WorkingFolder.saved.isEmpty {
            env["HERMES_CLAUDE_CWD"] = WorkingFolder.saved
        }
        // Bring-your-own-key: provider, address, model, and the key out of the
        // Keychain. Only read when this backend is the one selected, so an
        // unrelated launch does not touch the Keychain at all.
        if Backend.saved == "direct" {
            env.merge(DirectProvider.environment()) { _, new in new }
        }
        // Characters the user added live outside the bundle; serve.py serves
        // them from here. Passed explicitly so a dev run out of the checkout and
        // the installed app agree on where they are.
        env["HERMES_USER_DATA"] = Support.root.path

        process.executableURL = python
        process.arguments = [script.path]
        process.environment = env
        process.currentDirectoryURL = script.deletingLastPathComponent()
        // The app is an accessory with no console; the proxy's diagnostics would
        // go nowhere useful, and an unread pipe would eventually block it.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do { try process.run() } catch { throw StartError.launchFailed(error.localizedDescription) }
    }

    var url: URL { URL(string: "http://127.0.0.1:\(port)/?widget=1")! }
    var pushURL: URL { URL(string: "http://127.0.0.1:\(port)/api/push")! }

    func stop() {
        guard process.isRunning else { return }
        process.terminate()
    }

    /// A GUI app launched from Finder gets a minimal PATH, so `env python3` is
    /// not enough on its own — check where python actually tends to live first.
    private static func findPython() -> URL? {
        let candidates = [
            "/usr/bin/python3",             // Command Line Tools
            "/opt/homebrew/bin/python3",    // Homebrew, Apple silicon
            "/usr/local/bin/python3",       // Homebrew, Intel
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        // Last resort: whatever the inherited PATH resolves to.
        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        which.arguments = ["python3", "-c", "import sys; print(sys.executable)"]
        let pipe = Pipe()
        which.standardOutput = pipe
        which.standardError = FileHandle.nullDevice
        guard (try? which.run()) != nil else { return nil }
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        which.waitUntilExit()
        let path = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    /// Ask the kernel for an unused loopback port and hand it to serve.py.
    ///
    /// Not the default 8766: the user's own `python3 serve.py` may well be
    /// running, and it serves the *other* checkout's files — sharing it would
    /// silently load a page with no widget mode in it.
    private static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return 8767 }
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0  // "pick one"
        addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 }
        }
        guard bound else { return 8767 }
        let got = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) == 0 }
        }
        guard got else { return 8767 }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}

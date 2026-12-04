import AppKit
#if HAS_SPARKLE
import Sparkle
#endif

/// Automatic updates, via Sparkle.
///
/// Wrapped rather than used directly for two reasons. Sparkle is fetched by
/// build.sh instead of committed, so a checkout without `Vendor/` still has to
/// compile — hence `#if HAS_SPARKLE` and a stub that says so honestly rather
/// than a menu item that silently does nothing. And the feed URL ships empty:
/// until one is set, an updater that checks on a timer would raise a network
/// error dialog on every launch, so nothing starts at all.
///
/// To turn it on:
///   1. `Vendor/bin/generate_keys` — writes an EdDSA private key to your login
///      keychain and prints the public half.
///   2. Put the public half in Info.plist under `SUPublicEDKey`.
///   3. Put the appcast's address in Info.plist under `SUFeedURL`.
///   4. `./tools_release.sh 1.1` builds the DMG and signs the appcast entry.
final class Updater {
    static let shared = Updater()

    /// Whether this build can update itself at all: the framework is linked and
    /// Info.plist names a feed.
    var available: Bool {
        #if HAS_SPARKLE
        return !feedURL.isEmpty
        #else
        return false
        #endif
    }

    private var feedURL: String {
        (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    #if HAS_SPARKLE
    /// Built lazily and only when there is a feed, because constructing it is
    /// what schedules the first background check.
    private lazy var controller: SPUStandardUpdaterController? = {
        guard !feedURL.isEmpty else { return nil }
        return SPUStandardUpdaterController(startingUpdater: true,
                                            updaterDelegate: nil,
                                            userDriverDelegate: nil)
    }()
    #endif

    /// Called at launch. A no-op without a feed, which is the shipped state.
    func start() {
        #if HAS_SPARKLE
        _ = controller
        #endif
    }

    /// The menu item. Deliberately explicit about the three ways this can be
    /// unavailable, because "nothing happened" is the worst of them.
    func checkForUpdates() {
        #if HAS_SPARKLE
        if let controller {
            controller.checkForUpdates(nil)
            return
        }
        report("""
            This build has no update feed set, so it cannot check for updates. \
            Install new versions by replacing Hermes in your Applications folder.
            """)
        #else
        report("""
            This build was made without the updater. Rebuild with ./build.sh, \
            which fetches it, or install new versions by hand.
            """)
        #endif
    }

    /// What the user sees in "Vera Agent 1.0 (1)" form, for the About line and for
    /// anyone reporting a bug.
    var versionString: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return short == build ? short : "\(short) (\(build))"
    }

    private func report(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Vera Agent \(versionString)"
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

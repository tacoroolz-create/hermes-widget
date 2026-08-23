import AppKit

/// Stations & Podcasts — the saved list, with a way to add and delete.
///
/// One window for both because a podcast is just a station whose URL needs one
/// extra hop: RSS feed → newest episode → the same AVPlayer. Which one a URL is
/// gets worked out when it's added, by looking for an `<enclosure>` tag, so
/// there is no radio button for the user to get wrong.
///
/// Ponytail: a stack of NSStackView rows like the Reading List next door, not
/// an NSTableView with a data source and delegate. The list is a handful of
/// entries and the rows are three labels and two buttons.
final class StationsWindowController: NSWindowController, NSWindowDelegate {

    private let radio: RadioController
    /// Playback goes back through the AppDelegate rather than straight to the
    /// controller, so the list behind "next station" is the one that started
    /// playback — the same reason `playStations` is the only entry point there.
    private let onPlay: (RadioController.Station) -> Void

    private let scroll = NSScrollView()
    private var rows: [NSView] = []
    /// Held and mutated rather than re-added: rebuild() runs on every add and
    /// delete, and a fresh constraint each time would stack up conflicts.
    private var scrollHeight: NSLayoutConstraint?

    private let nameField = NSTextField(string: "")
    private let urlField = NSTextField(string: "")
    private let addButton = NSButton(title: "Add", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")

    init(radio: RadioController, onPlay: @escaping (RadioController.Station) -> Void) {
        self.radio = radio
        self.onPlay = onPlay
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 320),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Stations & Podcasts"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.center()
        super.init(window: panel)
        panel.delegate = self
        panel.contentView = build()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Build

    private func build() -> NSView {
        let blurb = NSTextField(wrappingLabelWithString: """
            Anything saved here answers to “play <name>”. Paste a stream URL for \
            a radio station, or an RSS feed URL for a podcast — Hermes works out \
            which it is when you add it, and plays a podcast’s newest episode.
            """)
        blurb.font = .systemFont(ofSize: 11)
        blurb.textColor = .secondaryLabelColor
        blurb.widthAnchor.constraint(equalToConstant: 496).isActive = true

        nameField.placeholderString = "Name (optional — read from the feed)"
        urlField.placeholderString = "Stream or RSS feed URL"
        urlField.target = self
        urlField.action = #selector(add)   // Return in the URL field adds

        addButton.target = self
        addButton.action = #selector(add)
        addButton.bezelStyle = .rounded
        addButton.keyEquivalent = "\r"

        let entry = NSStackView(views: [nameField, urlField, addButton])
        entry.orientation = .horizontal
        entry.spacing = 6
        nameField.widthAnchor.constraint(equalToConstant: 180).isActive = true
        urlField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        entry.widthAnchor.constraint(equalToConstant: 496).isActive = true

        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

        let done = NSButton(title: "Done", target: self, action: #selector(closeWindow))
        done.bezelStyle = .rounded

        let outer = NSStackView(views: [blurb, scroll, entry, status, done])
        outer.orientation = .vertical
        outer.alignment = .centerX
        outer.spacing = 10
        outer.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        outer.widthAnchor.constraint(equalToConstant: 520).isActive = true
        return outer
    }

    /// Rebuild the rows from the saved list. Called on open and after every
    /// add or delete.
    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        let saved = radio.favorites()
        if saved.isEmpty {
            let empty = NSTextField(labelWithString: "Nothing saved yet — add a URL below.")
            empty.textColor = .secondaryLabelColor
            rows.append(empty)
        } else {
            rows.append(contentsOf: saved.map { row(for: $0) })
        }
        let column = NSStackView(views: rows)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        column.widthAnchor.constraint(equalToConstant: 496).isActive = true

        scroll.documentView = column
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        // Short lists get a tight window; long ones cap and scroll.
        let h = max(min(column.fittingSize.height, 260), 44)
        if let scrollHeight {
            scrollHeight.constant = h
        } else {
            scrollHeight = scroll.heightAnchor.constraint(equalToConstant: h)
            scrollHeight?.isActive = true
        }
        window?.setContentSize(NSSize(width: 520, height: h + 190))
    }

    /// One row: name — "podcast"/"radio", spacer, [Play] [Delete].
    private func row(for station: RadioController.Station) -> NSView {
        let name = NSTextField(labelWithString: station.name)
        name.font = .systemFont(ofSize: 12, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        name.cell?.truncatesLastVisibleLine = true
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let kind = NSTextField(labelWithString: station.kind == .podcast ? "podcast" : "radio")
        kind.font = .systemFont(ofSize: 11)
        kind.textColor = .secondaryLabelColor

        let play = StationButton(title: "Play", target: self, action: #selector(playNow(_:)))
        play.bezelStyle = .rounded
        play.station = station

        let delete = StationButton(title: "Delete", target: self, action: #selector(delete(_:)))
        delete.bezelStyle = .rounded
        delete.station = station

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [name, kind, spacer, play, delete])
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        stack.spacing = 6
        stack.widthAnchor.constraint(equalToConstant: 472).isActive = true
        return stack
    }

    // MARK: - Actions

    /// Add whatever is in the URL field. The feed probe decides the kind and,
    /// when the name is blank, supplies the name — a podcast's channel title,
    /// a station's host.
    @objc private func add() {
        let typed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var raw = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        // Pasting from a podcast directory often yields a feed:// URL, which is
        // http with a different coat of paint.
        if raw.hasPrefix("feed://") { raw = "https://" + raw.dropFirst("feed://".count) }
        if !raw.contains("://") { raw = "https://" + raw }
        guard let url = URL(string: raw), url.host != nil else {
            return show("That doesn’t look like a URL.")
        }
        guard !radio.favorites().contains(where: { $0.url == url }) else {
            return show("Already saved.")
        }

        addButton.isEnabled = false
        show("Checking…")
        Podcast.identify(feed: raw) { [weak self] found in
            guard let self else { return }
            self.addButton.isEnabled = true
            // An enclosure means a podcast feed. Anything else — audio, a dead
            // link, HTML — is stored as a station, and a dead one announces
            // itself the first time it's played rather than here.
            let isPodcast = found != nil
            let fallback = url.host ?? raw
            let name = !typed.isEmpty ? typed
                : (found.map { $0.title.isEmpty ? fallback : $0.title } ?? fallback)
            self.radio.addFavorite(name: name, url: url, kind: isPodcast ? .podcast : .station)
            self.nameField.stringValue = ""
            self.urlField.stringValue = ""
            self.show("Added \(name) as \(isPodcast ? "a podcast" : "a radio station").")
            self.rebuild()
        }
    }

    @objc private func playNow(_ sender: StationButton) {
        guard let station = sender.station else { return }
        onPlay(station)
        closeWindow()
    }

    @objc private func delete(_ sender: StationButton) {
        guard let station = sender.station else { return }
        radio.removeFavorite(url: station.url)
        show("Deleted \(station.name).")
        rebuild()
    }

    private func show(_ message: String) { status.stringValue = message }

    @objc private func closeWindow() {
        window?.close()
    }

    // MARK: - Lifecycle

    override func showWindow(_ sender: Any?) {
        show("")
        rebuild()
        NSApp.activate(ignoringOtherApps: true)   // accessory app is never frontmost
        super.showWindow(sender)
        window?.orderFrontRegardless()   // activation may be refused; this is not
    }
}

/// A button that carries the entry it acts on — NSButton has no
/// `representedObject`, and a subclass is cheaper than a tag→index lookup.
private final class StationButton: NSButton {
    var station: RadioController.Station?
}

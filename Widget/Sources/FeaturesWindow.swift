import AppKit

/// Features — which of the optional bits show in the menu, and the commands
/// the user wired up herself.
///
/// One window for both halves because they answer the same question: what is
/// this copy of Vera Agent able to do. Checkboxes on top, the custom-command list
/// below, in the shape the Stations window already uses — a stack of rows, not
/// a table view with a data source.
final class FeaturesWindowController: NSWindowController, NSWindowDelegate {

    private let scroll = NSScrollView()
    private var rows: [NSView] = []
    private var scrollHeight: NSLayoutConstraint?

    private let nameField = NSTextField(string: "")
    private let phraseField = NSTextField(string: "")
    private let urlField = NSTextField(string: "")
    private let status = NSTextField(labelWithString: "")
    private var boxes: [Features.Kind: NSButton] = [:]

    init() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Features"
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
        let blurb = NSTextField(wrappingLabelWithString:
            "Turn a feature off and it leaves the menu. Nothing is uninstalled — "
            + "turn it back on and it comes back with its settings intact.")
        blurb.font = .systemFont(ofSize: 11)
        blurb.textColor = .secondaryLabelColor
        blurb.widthAnchor.constraint(equalToConstant: 536).isActive = true

        let checks = NSStackView(views: Features.Kind.allCases.map { kind in
            let box = NSButton(checkboxWithTitle: kind.label, target: self,
                               action: #selector(toggle))
            box.state = Features.on(kind) ? .on : .off
            box.identifier = NSUserInterfaceItemIdentifier(kind.rawValue)
            boxes[kind] = box
            return box
        })
        checks.orientation = .vertical
        checks.alignment = .leading
        checks.spacing = 4

        let heading = NSTextField(labelWithString: "Custom API commands")
        heading.font = .boldSystemFont(ofSize: 12)

        let howto = NSTextField(wrappingLabelWithString: """
            Paste a URL with {} where the argument goes. A command named “wiki” \
            answers to /wiki ada lovelace in chat and to “wiki ada lovelace” out \
            loud. Leave the spoken phrase empty to keep it to the chat window.
            """)
        howto.font = .systemFont(ofSize: 11)
        howto.textColor = .secondaryLabelColor
        howto.widthAnchor.constraint(equalToConstant: 536).isActive = true

        nameField.placeholderString = "Name (wiki)"
        phraseField.placeholderString = "Spoken phrase (wiki)"
        urlField.placeholderString = "https://api.example.com/thing/{}"
        urlField.target = self
        urlField.action = #selector(add)

        let addButton = NSButton(title: "Add", target: self, action: #selector(add))
        addButton.bezelStyle = .rounded
        addButton.keyEquivalent = "\r"

        let entry = NSStackView(views: [nameField, phraseField, urlField, addButton])
        entry.orientation = .horizontal
        entry.spacing = 6
        nameField.widthAnchor.constraint(equalToConstant: 110).isActive = true
        phraseField.widthAnchor.constraint(equalToConstant: 130).isActive = true
        urlField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        entry.widthAnchor.constraint(equalToConstant: 536).isActive = true

        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

        let done = NSButton(title: "Done", target: self, action: #selector(closeWindow))
        done.bezelStyle = .rounded

        let outer = NSStackView(views: [blurb, checks, heading, howto, scroll, entry,
                                        status, done])
        outer.orientation = .vertical
        outer.alignment = .centerX
        outer.spacing = 10
        outer.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        outer.widthAnchor.constraint(equalToConstant: 560).isActive = true
        return outer
    }

    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        let saved = CustomCommands.all()
        rows = saved.isEmpty
            ? [label("No commands yet — add one below.")]
            : saved.map(row(for:))

        let column = NSStackView(views: rows)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        column.widthAnchor.constraint(equalToConstant: 512).isActive = true

        scroll.documentView = column
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let h = max(min(column.fittingSize.height, 200), 44)
        if let scrollHeight {
            scrollHeight.constant = h
        } else {
            scrollHeight = scroll.heightAnchor.constraint(equalToConstant: h)
            scrollHeight?.isActive = true
        }
        scroll.widthAnchor.constraint(equalToConstant: 536).isActive = true
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.textColor = .secondaryLabelColor
        return field
    }

    private func row(for cmd: CustomCommand) -> NSView {
        let name = NSTextField(labelWithString: "/\(cmd.name)")
        name.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        name.widthAnchor.constraint(equalToConstant: 90).isActive = true

        let spoken = label(cmd.phrase.isEmpty ? "chat only" : "“\(cmd.phrase) …”")
        spoken.widthAnchor.constraint(equalToConstant: 140).isActive = true

        let url = label(cmd.url)
        url.lineBreakMode = .byTruncatingMiddle

        let delete = NSButton(title: "Delete", target: self, action: #selector(remove))
        delete.bezelStyle = .rounded
        delete.identifier = NSUserInterfaceItemIdentifier(cmd.name)

        let row = NSStackView(views: [name, spoken, url, delete])
        row.orientation = .horizontal
        row.spacing = 8
        row.widthAnchor.constraint(equalToConstant: 500).isActive = true
        return row
    }

    // MARK: - Actions

    @objc private func toggle(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let kind = Features.Kind(rawValue: id) else { return }
        Features.set(kind, sender.state == .on)
    }

    @objc private func add() {
        // A name with a slash or a space in it can never be typed as a command,
        // and a URL that isn't one can never be fetched — both are worth
        // catching here rather than failing silently at call time.
        let name = nameField.stringValue
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        let phrase = phraseField.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let url = urlField.stringValue.trimmingCharacters(in: .whitespaces)

        guard !name.isEmpty, !name.contains(" ") else {
            status.stringValue = "A name, one word, no spaces."
            return
        }
        guard url.hasPrefix("http://") || url.hasPrefix("https://"),
              URL(string: url.replacingOccurrences(of: "{}", with: "x")) != nil else {
            status.stringValue = "That URL doesn't look like one."
            return
        }
        CustomCommands.add(CustomCommand(name: name, phrase: phrase, url: url))
        nameField.stringValue = ""
        phraseField.stringValue = ""
        urlField.stringValue = ""
        status.stringValue = "Added /\(name). It works in chat straight away."
        rebuild()
    }

    @objc private func remove(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue else { return }
        CustomCommands.remove(named: name)
        status.stringValue = "Removed /\(name)."
        rebuild()
    }

    @objc private func closeWindow() { window?.close() }

    override func showWindow(_ sender: Any?) {
        for (kind, box) in boxes { box.state = Features.on(kind) ? .on : .off }
        rebuild()
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(nil)
    }
}

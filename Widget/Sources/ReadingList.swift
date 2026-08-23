import AppKit

/// Reading List window — a stack of rows, one per file in ~/HermesReading/.
///
/// Each row shows the filename, its bookmark position, and two buttons:
/// "Read" starts reading that file now; "Remove" deletes it and forgets its
/// bookmark. A "Done" button at the bottom closes the window.
///
/// Ponytail: a stack of NSStackView rows, not an NSTableView with a data
/// source + delegate. The list is short (a handful of files) and the rows
/// are simple, so the extra machinery buys nothing.
final class ReadingListController: NSWindowController, NSWindowDelegate {

    private let reader: Reader
    /// Rebuild the list on reopen — files may have been added or removed
    /// since the window was last shown.
    private let scroll = NSScrollView()
    private var rows: [NSView] = []

    init(reader: Reader) {
        self.reader = reader
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 200),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Reading List"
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
        let done = NSButton(title: "Done", target: self, action: #selector(closeWindow))
        done.bezelStyle = .rounded

        let outer = NSStackView(views: [scroll, done])
        outer.orientation = .vertical
        outer.alignment = .centerX
        outer.spacing = 12
        outer.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        outer.widthAnchor.constraint(equalToConstant: 460).isActive = true
        return outer
    }

    /// Rebuild the rows from the reader's current file list. Called on open
    /// and after every Remove.
    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        let list = reader.listFiles()
        if list.isEmpty {
            let empty = NSTextField(labelWithString: "No files yet — use “Add Reading File…” to add some.")
            empty.textColor = .secondaryLabelColor
            rows.append(empty)
        } else {
            for entry in list {
                rows.append(row(for: entry))
            }
        }
        let column = NSStackView(views: rows)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        column.widthAnchor.constraint(equalToConstant: 460).isActive = true

        scroll.documentView = column
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        // Fit the window to the list — short lists get a tight window, long
        // lists cap at 400px tall and scroll.
        let h = min(column.fittingSize.height + 60, 400)
        window?.setContentSize(NSSize(width: 460, height: h))
    }

    /// One row: filename — "paragraph N of M", spacer, [Read] [Remove].
    private func row(for entry: (name: String, position: Int, total: Int)) -> NSView {
        let name = NSTextField(labelWithString: entry.name)
        name.font = .systemFont(ofSize: 12, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        name.cell?.truncatesLastVisibleLine = true
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let pos = NSTextField(labelWithString: "— paragraph \(entry.position) of \(entry.total)")
        pos.font = .systemFont(ofSize: 11)
        pos.textColor = .secondaryLabelColor

        // NSButton has no representedObject, so carry the filename on a tiny
        // subclass — cheaper than a tag-indexed lookup table.
        let read = FileButton(title: "Read", target: self, action: #selector(readNow(_:)))
        read.bezelStyle = .rounded
        read.filename = entry.name

        let remove = FileButton(title: "Remove", target: self, action: #selector(remove(_:)))
        remove.bezelStyle = .rounded
        remove.filename = entry.name

        // The spacer absorbs extra width so the buttons sit at the right edge.
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [name, pos, spacer, read, remove])
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        stack.spacing = 6
        stack.widthAnchor.constraint(equalToConstant: 440).isActive = true
        return stack
    }

    // MARK: - Actions

    @objc private func readNow(_ sender: FileButton) {
        guard let name = sender.filename else { return }
        // Use the reader's fuzzy resolution by reading the bare name (minus
        // extension) — that way the bookmark is found and reading resumes
        // from where she left off.
        let stem = (name as NSString).deletingPathExtension
        reader.read(stem)
        closeWindow()
    }

    @objc private func remove(_ sender: FileButton) {
        guard let name = sender.filename else { return }
        reader.removeFile(name)
        rebuild()
    }

    @objc private func closeWindow() {
        window?.close()
    }

    // MARK: - Lifecycle

    override func showWindow(_ sender: Any?) {
        rebuild()
        NSApp.activate(ignoringOtherApps: true)   // accessory app is never frontmost
        super.showWindow(sender)
        window?.orderFrontRegardless()   // activation may be refused; this is not
    }
}

/// A button that carries the filename it acts on — NSButton has no
/// `representedObject`, and a subclass is cheaper than a tag→name lookup.
private final class FileButton: NSButton {
    var filename: String?
}
import AppKit

/// Native inspection and control for the Swift app's memory database.
///
/// In particular, "Resolved", "Snooze", and "Ask next launch" change the same
/// follow-up rows the startup selector reads. The window is not a viewer onto a
/// separate prompt cache, and no model call is needed for any of its actions.
final class MemoryWindowController: NSWindowController {
    private let memory: MemoryEngine
    private let scroll = NSScrollView()
    private let entry = NSTextField(string: "")
    private let status = NSTextField(labelWithString: "")
    private var scrollHeight: NSLayoutConstraint?

    init(memory: MemoryEngine) {
        self.memory = memory
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 700, height: 520),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Vera's Memory"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.center()
        super.init(window: panel)
        panel.contentView = build()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func showWindow(_ sender: Any?) {
        status.stringValue = ""
        rebuild()
        NSApp.activate(ignoringOtherApps: true)
        super.showWindow(sender)
        window?.orderFrontRegardless()
    }

    func refresh() {
        guard window?.isVisible == true else { return }
        rebuild()
    }

    private func build() -> NSView {
        let blurb = NSTextField(wrappingLabelWithString:
            "Vera keeps these separately from chat history. Dated follow-ups speak when due; "
            + "undated open loops wait two days. Asking one starts a three-day cooldown. "
            + "Pending memories never speak until you approve them.")
        blurb.font = .systemFont(ofSize: 11)
        blurb.textColor = .secondaryLabelColor
        blurb.widthAnchor.constraint(equalToConstant: 664).isActive = true

        let automatic = NSButton(checkboxWithTitle: "Automatically extract memories after replies (one model call)",
                                 target: self, action: #selector(toggleAutomatic(_:)))
        automatic.state = memory.automaticCaptureEnabled ? .on : .off
        automatic.font = .systemFont(ofSize: 11)
        automatic.alignment = .left
        automatic.widthAnchor.constraint(equalToConstant: 664).isActive = true

        entry.placeholderString = "Remember something…"
        entry.target = self
        entry.action = #selector(add)
        entry.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let addButton = NSButton(title: "Add", target: self, action: #selector(add))
        addButton.bezelStyle = .rounded
        let entryRow = NSStackView(views: [entry, addButton])
        entryRow.orientation = .horizontal
        entryRow.spacing = 8
        entryRow.widthAnchor.constraint(equalToConstant: 664).isActive = true

        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

        let export = NSButton(title: "Export JSON…", target: self, action: #selector(export))
        export.bezelStyle = .rounded
        let done = NSButton(title: "Done", target: self, action: #selector(closeWindow))
        done.bezelStyle = .rounded
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [export, spacer, done])
        buttons.orientation = .horizontal
        buttons.widthAnchor.constraint(equalToConstant: 664).isActive = true

        let outer = NSStackView(views: [blurb, automatic, scroll, entryRow, status, buttons])
        outer.orientation = .vertical
        outer.alignment = .centerX
        outer.spacing = 10
        outer.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        outer.widthAnchor.constraint(equalToConstant: 700).isActive = true
        return outer
    }

    private func rebuild() {
        let items = (try? memory.store.list()) ?? []
        var views: [NSView] = []
        if items.isEmpty {
            let empty = NSTextField(labelWithString: "No memories yet. Add one above or say “remember …” in chat.")
            empty.textColor = .secondaryLabelColor
            views.append(empty)
        } else {
            views.append(contentsOf: items.map(row(for:)))
        }

        let column = NSStackView(views: views)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        column.widthAnchor.constraint(equalToConstant: 664).isActive = true
        scroll.documentView = column
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let height = max(min(column.fittingSize.height, 350), 60)
        if let scrollHeight {
            scrollHeight.constant = height
        } else {
            scrollHeight = scroll.heightAnchor.constraint(equalToConstant: height)
            scrollHeight?.isActive = true
        }
        window?.setContentSize(NSSize(width: 700, height: height + 215))
    }

    private func row(for item: MemoryStore.Item) -> NSView {
        let title = NSTextField(wrappingLabelWithString: item.summary)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.widthAnchor.constraint(equalToConstant: 405).isActive = true
        title.toolTip = item.sourceExcerpt.isEmpty ? nil : "Source: \(item.sourceExcerpt)"

        let meta = NSTextField(labelWithString: metadata(item))
        meta.font = .systemFont(ofSize: 10)
        meta.textColor = .secondaryLabelColor
        meta.lineBreakMode = .byTruncatingTail
        meta.toolTip = metadata(item)

        let labels = NSStackView(views: [title, meta])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        labels.widthAnchor.constraint(equalToConstant: 405).isActive = true

        var buttons: [NSView] = []
        if item.status == "pending" {
            buttons.append(button("Keep", id: item.id, action: #selector(approve(_:))))
        }
        if item.followUp != nil {
            if item.followUp?.state == "resolved" {
                buttons.append(button("Reopen", id: item.id, action: #selector(reopen(_:))))
            } else {
                buttons.append(button("Resolve", id: item.id, action: #selector(resolve(_:))))
                buttons.append(button("Snooze", id: item.id, action: #selector(snooze(_:))))
                buttons.append(button("Ask next start", id: item.id, action: #selector(askNext(_:))))
            }
        } else if item.status == "active" {
            buttons.append(button("Follow up", id: item.id, action: #selector(addFollowUp(_:))))
        }
        buttons.append(button("Edit", id: item.id, action: #selector(edit(_:))))
        buttons.append(button("Delete", id: item.id, action: #selector(delete(_:))))

        // Two rows of small controls keep long summaries readable and avoid a
        // horizontal scroller. NSStackView wraps only with a second stack.
        let first = NSStackView(views: Array(buttons.prefix(3)))
        first.orientation = .horizontal
        first.spacing = 5
        let rest = NSStackView(views: Array(buttons.suffix(from: min(3, buttons.count))))
        rest.orientation = .horizontal
        rest.spacing = 5
        let controls = NSStackView(views: [first, rest])
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 5

        let outer = NSStackView(views: [labels, controls])
        outer.orientation = .horizontal
        outer.alignment = .top
        outer.spacing = 8
        outer.widthAnchor.constraint(equalToConstant: 640).isActive = true
        return outer
    }

    private func metadata(_ item: MemoryStore.Item) -> String {
        var parts = [item.status.uppercased(), item.kind.replacingOccurrences(of: "_", with: " "),
                     "importance \(item.importance)"]
        if let f = item.followUp {
            parts.append("follow-up \(f.state)")
            if let due = f.dueAt {
                let formatter = DateFormatter()
                formatter.dateStyle = .medium
                formatter.timeStyle = .short
                parts.append("due \(formatter.string(from: due))")
            } else {
                parts.append("undated")
            }
            parts.append("asked \(f.askCount)×")
        }
        if !item.topics.isEmpty { parts.append(item.topics.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private func button(_ title: String, id: String, action: Selector) -> NSButton {
        let button = MemoryButton(title: title, target: self, action: action)
        button.id = id
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 10)
        return button
    }

    private func perform(_ sender: MemoryButton, _ verb: String,
                         _ action: (String) throws -> Void) {
        guard let id = sender.id else { return }
        do {
            try action(id)
            status.stringValue = verb
            rebuild()
        } catch { status.stringValue = error.localizedDescription }
    }

    @objc private func toggleAutomatic(_ sender: NSButton) {
        memory.automaticCaptureEnabled = sender.state == .on
        status.stringValue = memory.automaticCaptureEnabled
            ? "Automatic extraction on; explicit memories always work."
            : "Automatic extraction off; existing follow-ups still run."
    }

    @objc private func add() {
        let text = entry.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            _ = try memory.store.add(summary: text, sourceExcerpt: "Added in the Memory window",
                                     importance: 4, confidence: 1)
            entry.stringValue = ""
            status.stringValue = "Remembered."
            rebuild()
        } catch { status.stringValue = error.localizedDescription }
    }

    @objc private func approve(_ sender: MemoryButton) {
        perform(sender, "Approved; it can now inform openings.") { try memory.store.activate(id: $0) }
    }

    @objc private func resolve(_ sender: MemoryButton) {
        perform(sender, "Resolved; it will not be asked again.") { try memory.store.resolve(id: $0) }
    }

    @objc private func snooze(_ sender: MemoryButton) {
        perform(sender, "Snoozed for three days.") { try memory.store.snooze(id: $0) }
    }

    @objc private func reopen(_ sender: MemoryButton) {
        perform(sender, "Reopened.") { try memory.store.reopen(id: $0) }
    }

    @objc private func askNext(_ sender: MemoryButton) {
        perform(sender, "Due now; it is eligible at the next conversation start.") {
            try memory.store.reopen(id: $0, askNow: true)
        }
    }

    @objc private func addFollowUp(_ sender: MemoryButton) {
        guard let id = sender.id, let item = try? memory.store.item(id: id) else { return }
        let alert = NSAlert()
        alert.messageText = "Follow up on this memory"
        alert.informativeText = "Leave the time blank to use the two-day open-loop rule. Examples: tomorrow at 9 am, in 2 hours."
        let question = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        question.stringValue = "About “\(item.summary)”: what changed since we last talked?"
        let when = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        when.placeholderString = "Optional due time"
        let fields = NSStackView(frame: NSRect(x: 0, y: 0, width: 380, height: 56))
        fields.orientation = .vertical
        fields.spacing = 8
        fields.addArrangedSubview(question)
        fields.addArrangedSubview(when)
        alert.accessoryView = fields
        alert.addButton(withTitle: "Add follow-up")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let cleanQuestion = question.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuestion.isEmpty else { status.stringValue = "A follow-up needs a question."; return }
        var due: Date?
        let cleanWhen = when.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanWhen.isEmpty {
            guard let parsed = ScheduleTime.parse(cleanWhen), !parsed.daily else {
                status.stringValue = "Try tomorrow at 9 am or in 2 hours."
                return
            }
            due = parsed.fire
        }
        perform(sender, due == nil ? "Follow-up added; eligible in two days." : "Dated follow-up added.") {
            try memory.store.addFollowUp(id: $0, question: cleanQuestion, dueAt: due)
        }
    }

    @objc private func edit(_ sender: MemoryButton) {
        guard let id = sender.id, let item = try? memory.store.item(id: id) else { return }
        let alert = NSAlert()
        alert.messageText = "Edit this memory"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.stringValue = item.summary
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform(sender, "Memory updated.") { try memory.store.updateSummary(id: $0, summary: field.stringValue) }
    }

    @objc private func delete(_ sender: MemoryButton) {
        guard let id = sender.id, let item = try? memory.store.item(id: id) else { return }
        let alert = NSAlert()
        alert.messageText = "Delete this memory?"
        alert.informativeText = item.summary
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform(sender, "Deleted.") { try memory.store.delete(id: $0) }
    }

    @objc private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "vera-memory.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try memory.store.exportData().write(to: url, options: .atomic)
            status.stringValue = "Exported \(url.lastPathComponent)."
        } catch { status.stringValue = error.localizedDescription }
    }

    @objc private func closeWindow() { window?.close() }
}

private final class MemoryButton: NSButton {
    var id: String?
}

import AppKit

/// Schedule — what is set to fire, and a way to set or drop one by hand.
///
/// The voice grammar is the only grammar: the when field goes through
/// `ScheduleTime.parse`, the same parser *"set an alarm for 7 a.m."* uses. A
/// date picker would have been the native answer for a clock time, but it
/// cannot say *in ten minutes* or *every day at 7*, and a second way of
/// spelling a time is a second thing to keep in step with what she understands.
///
/// Ponytail: a stack of rows like the Stations window next door, not an
/// NSTableView — the list is a handful of entries and a row is a label and a
/// button.
final class ScheduleWindowController: NSWindowController, NSWindowDelegate {

    private let scheduler: Scheduler

    private let scroll = NSScrollView()
    private var rows: [NSView] = []
    /// Held and mutated rather than re-added: rebuild() runs on every add and
    /// delete, and a fresh constraint each time would stack up conflicts.
    private var scrollHeight: NSLayoutConstraint?

    private let kindPopup = NSPopUpButton()
    private let whenField = NSTextField(string: "")
    private let whatField = NSTextField(string: "")
    private let status = NSTextField(labelWithString: "")

    init(scheduler: Scheduler) {
        self.scheduler = scheduler
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 340),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Schedule"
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
            Anything here also answers to your voice — “set an alarm for 7 a.m.”, \
            “remind me at 5 to call mom”, “brief me every day at 7”. A time can be \
            a clock time, in 10 minutes, tomorrow at 7, friday at 9, or every day \
            at 7 to repeat. Vera Agent has to be running and the Mac awake to fire.
            """)
        blurb.font = .systemFont(ofSize: 11)
        blurb.textColor = .secondaryLabelColor
        blurb.widthAnchor.constraint(equalToConstant: 516).isActive = true

        kindPopup.addItems(withTitles: Kind.allCases.map(\.label))
        kindPopup.target = self
        kindPopup.action = #selector(kindChanged)
        kindPopup.widthAnchor.constraint(equalToConstant: 110).isActive = true

        whenField.placeholderString = "7:30 am"
        whenField.target = self
        whenField.action = #selector(add)   // Return in either field adds
        whenField.widthAnchor.constraint(equalToConstant: 150).isActive = true

        whatField.placeholderString = "What to say"
        whatField.target = self
        whatField.action = #selector(add)
        whatField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let addButton = NSButton(title: "Add", target: self, action: #selector(add))
        addButton.bezelStyle = .rounded
        addButton.keyEquivalent = "\r"

        let entry = NSStackView(views: [kindPopup, whenField, whatField, addButton])
        entry.orientation = .horizontal
        entry.spacing = 6
        entry.widthAnchor.constraint(equalToConstant: 516).isActive = true

        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

        let done = NSButton(title: "Done", target: self, action: #selector(closeWindow))
        done.bezelStyle = .rounded

        let outer = NSStackView(views: [blurb, scroll, entry, status, done])
        outer.orientation = .vertical
        outer.alignment = .centerX
        outer.spacing = 10
        outer.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        outer.widthAnchor.constraint(equalToConstant: 540).isActive = true
        kindChanged()
        return outer
    }

    /// What the popup offers. An alarm rings, a reminder speaks the errand
    /// back, a briefing asks the AI — the three actions the Scheduler has.
    private enum Kind: CaseIterable {
        case alarm, reminder, briefing

        var label: String {
            switch self {
            case .alarm:    return "Alarm"
            case .reminder: return "Reminder"
            case .briefing: return "Briefing"
            }
        }
    }

    /// Rebuild the rows from the pending list. Called on open, after every add
    /// or delete, and when an entry fires while the window is up.
    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        let pending = scheduler.entries
        if pending.isEmpty {
            let empty = NSTextField(labelWithString: "Nothing scheduled — set one below.")
            empty.textColor = .secondaryLabelColor
            rows.append(empty)
        } else {
            rows.append(contentsOf: pending.map { row(for: $0) })
        }
        let column = NSStackView(views: rows)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        column.widthAnchor.constraint(equalToConstant: 516).isActive = true

        scroll.documentView = column
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        // Short lists get a tight window; long ones cap and scroll.
        let h = max(min(column.fittingSize.height, 240), 44)
        if let scrollHeight {
            scrollHeight.constant = h
        } else {
            scrollHeight = scroll.heightAnchor.constraint(equalToConstant: h)
            scrollHeight?.isActive = true
        }
        window?.setContentSize(NSSize(width: 540, height: h + 210))
    }

    /// One row: what it is and when, spacer, [Delete]. The wording is
    /// `Scheduler.describe`, so it reads as she says it.
    private func row(for entry: Scheduler.Entry) -> NSView {
        let label = NSTextField(labelWithString: Scheduler.describe(entry).capitalizedFirst)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let delete = EntryButton(title: "Delete", target: self, action: #selector(delete(_:)))
        delete.bezelStyle = .rounded
        delete.id = entry.id

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [label, spacer, delete])
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        stack.spacing = 6
        stack.widthAnchor.constraint(equalToConstant: 492).isActive = true
        return stack
    }

    // MARK: - Actions

    /// Only a reminder has anything to say — an alarm rings and a briefing has
    /// its prompt already. Disabled rather than hidden, so the row does not
    /// jump about as the popup changes.
    @objc private func kindChanged() {
        let isReminder = Kind.allCases[kindPopup.indexOfSelectedItem] == .reminder
        whatField.isEnabled = isReminder
        whatField.placeholderString = isReminder ? "What to say" : "—"
    }

    @objc private func add() {
        let kind = Kind.allCases[kindPopup.indexOfSelectedItem]
        let when = whenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let what = whatField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !when.isEmpty else { return show("Say when — a time, or “in 10 minutes”.") }
        guard let (fire, daily) = ScheduleTime.parse(when) else {
            return show("I can’t read “\(when)”. Try 7:30 am, in 10 minutes, or every day at 7.")
        }
        let action: Scheduler.Action
        switch kind {
        case .alarm:    action = .alarm
        case .briefing: action = .ask(Scheduler.briefingPrompt)
        case .reminder:
            guard !what.isEmpty else { return show("A reminder needs something to say.") }
            action = .say(what)
        }
        let entry = scheduler.add(fire: fire, repeats: daily ? .daily : .once, action: action)
        whenField.stringValue = ""
        whatField.stringValue = ""
        show("Set \(Scheduler.describe(entry)).")
        rebuild()
    }

    @objc private func delete(_ sender: EntryButton) {
        guard let id = sender.id else { return }
        scheduler.remove(id: id)
        show("Deleted.")
        rebuild()
    }

    private func show(_ message: String) { status.stringValue = message }

    @objc private func closeWindow() {
        window?.close()
    }

    // MARK: - Lifecycle

    /// An entry fired — drop it from the list if anyone is looking.
    func refresh() {
        guard window?.isVisible == true else { return }
        rebuild()
    }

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
private final class EntryButton: NSButton {
    var id: String?
}

private extension String {
    /// `describe` is written to be spoken mid-sentence; a row starts one.
    var capitalizedFirst: String {
        isEmpty ? self : prefix(1).uppercased() + dropFirst()
    }
}

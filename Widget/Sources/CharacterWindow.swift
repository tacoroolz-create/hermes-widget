import AppKit

/// Everything a character is, in one window: what she is called, which agent
/// answers as her, what she is told to be, and how she sounds — plus the ways
/// a new one gets in.
///
/// The roster was four rows in a submenu and a handful of file pickers hung off
/// the bottom of it. That was enough while a character was only artwork. Once
/// she carries a backend, a model and a prompt, a submenu is the wrong shape:
/// there is nothing to *read* in a menu, and nowhere to type.
///
/// Built in the shape the Features and Stations windows already use — a stack
/// of rows, no table view and no data source.
final class CharacterWindowController: NSWindowController, NSWindowDelegate {

    /// What this window cannot do for itself. Building, importing, removing and
    /// switching all reach into the sprite, the chat page and a modal progress
    /// sheet, which live in main.swift. One closure rather than six: the window
    /// says what happened and the delegate decides what it costs.
    enum Action {
        case new, importFolder
        case export(String), remove(String)
        case select(String)
        /// Saved. The label, the prompt, the backend and the model are all
        /// things the page acts on, so it has to be told.
        case changed
    }

    private let perform: (Action) -> Void
    private let voice: Voice

    private let picker = NSPopUpButton()
    private let nameField = NSTextField(string: "")
    private let backendPicker = NSPopUpButton()
    private let modelField = NSTextField(string: "")
    private let voicePicker = NSPopUpButton()
    private let prompt = NSTextView()
    private let status = NSTextField(labelWithString: "")
    private let useButton = NSButton(title: "Use This Character", target: nil, action: nil)
    private let exportButton = NSButton(title: "Export…", target: nil, action: nil)
    private let removeButton = NSButton(title: "Remove…", target: nil, action: nil)

    /// Who is being edited, which is not necessarily who is on screen. Held by
    /// name rather than by the picker's selection, because the picker is rebuilt
    /// whenever the roster changes and the selection has to survive that.
    private var editing = Character.saved

    init(voice: Voice, perform: @escaping (Action) -> Void) {
        self.voice = voice
        self.perform = perform
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 10),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Characters"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.center()
        super.init(window: panel)
        panel.delegate = self
        panel.contentView = build()
        panel.setContentSize(panel.contentView!.fittingSize)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Build

    private func build() -> NSView {
        picker.target = self
        picker.action = #selector(pick)

        nameField.placeholderString = "As the manifest named her"

        backendPicker.addItem(withTitle: "Whichever is selected")
        backendPicker.lastItem?.representedObject = ""
        for (title, value) in Backend.all {
            backendPicker.addItem(withTitle: title)
            backendPicker.lastItem?.representedObject = value
        }

        modelField.placeholderString = "Whichever that backend last used"

        prompt.isRichText = false
        prompt.font = .systemFont(ofSize: 12)
        // Smart quotes in a system prompt are a genuine hazard — a model told to
        // emit `"role"` and given `"role"` is being told something else.
        prompt.isAutomaticQuoteSubstitutionEnabled = false
        prompt.isAutomaticDashSubstitutionEnabled = false
        prompt.minSize = NSSize(width: 0, height: 0)
        prompt.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                               height: CGFloat.greatestFiniteMagnitude)
        prompt.isVerticallyResizable = true
        prompt.isHorizontallyResizable = false
        prompt.autoresizingMask = [.width]
        prompt.textContainer?.containerSize = NSSize(width: 0,
                                                     height: CGFloat.greatestFiniteMagnitude)
        prompt.textContainer?.widthTracksTextView = true

        let promptScroll = NSScrollView()
        promptScroll.hasVerticalScroller = true
        promptScroll.borderType = .bezelBorder
        promptScroll.drawsBackground = true
        promptScroll.documentView = prompt
        promptScroll.heightAnchor.constraint(equalToConstant: 110).isActive = true

        let promptHint = hint("""
            Sent as the system message ahead of every conversation, typed or \
            spoken. The one in the chat window's own settings is added after \
            this, so a standing instruction survives a change of character.
            """)

        let save = NSButton(title: "Save", target: self, action: #selector(saveClicked))
        save.bezelStyle = .rounded
        save.keyEquivalent = "\r"

        useButton.bezelStyle = .rounded
        useButton.target = self
        useButton.action = #selector(use)

        let new = NSButton(title: "New from Image…", target: self, action: #selector(new))
        new.bezelStyle = .rounded
        let bring = NSButton(title: "Import Folder…", target: self, action: #selector(bringIn))
        bring.bezelStyle = .rounded
        let reveal = NSButton(title: "Reveal Folder", target: self, action: #selector(revealFolder))
        reveal.bezelStyle = .rounded
        for button in [exportButton, removeButton] {
            button.bezelStyle = .rounded
            button.target = self
        }
        exportButton.action = #selector(exportPack)
        removeButton.action = #selector(removePack)

        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

        let top = NSStackView(views: [picker, useButton])
        top.orientation = .horizontal
        top.spacing = 8
        picker.widthAnchor.constraint(equalToConstant: 220).isActive = true

        // Two rows, not one: five buttons overflow the panel's width and the
        // first one loses its own name to a truncation. They divide cleanly
        // anyway — the top row makes a character, the bottom acts on the one
        // being edited.
        let make = NSStackView(views: [new, bring])
        make.orientation = .horizontal
        make.spacing = 6
        let manage = NSStackView(views: [exportButton, removeButton, reveal])
        manage.orientation = .horizontal
        manage.spacing = 6

        let done = NSButton(title: "Done", target: self, action: #selector(closeWindow))
        done.bezelStyle = .rounded
        let buttons = NSStackView(views: [save, done])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView(views: [
            top,
            row("Display name", nameField),
            row("Backend", backendPicker),
            row("Model", modelField),
            row("Voice", voicePicker),
            row("Prompt", promptScroll),
            promptHint,
            buttons,
            status,
            hint("A new character is built from one image of them on a plain "
                 + "backdrop they are not wearing — magenta is usually safe. "
                 + "Import takes a folder someone else exported, the one holding "
                 + "idle_strip.png."),
            make,
            manage,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.widthAnchor.constraint(equalToConstant: 520).isActive = true
        for view in [nameField, modelField] {
            view.widthAnchor.constraint(equalToConstant: 380).isActive = true
        }
        for view in [backendPicker, voicePicker] {
            view.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        promptScroll.widthAnchor.constraint(equalToConstant: 380).isActive = true
        return stack
    }

    private func row(_ label: String, _ control: NSView) -> NSView {
        let name = NSTextField(labelWithString: label)
        name.alignment = .right
        name.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        name.widthAnchor.constraint(equalToConstant: 96).isActive = true
        let stack = NSStackView(views: [name, control])
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        stack.spacing = 8
        return stack
    }

    private func hint(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        field.widthAnchor.constraint(equalToConstant: 484).isActive = true
        return field
    }

    // MARK: - Showing

    override func showWindow(_ sender: Any?) {
        // A character may have been added or switched from the menu since this
        // was last open, and the voice lists are refilled by whatever last
        // talked to those servers.
        refresh()
        NSApp.activate(ignoringOtherApps: true)   // an accessory app is never frontmost
        super.showWindow(sender)
        window?.orderFrontRegardless()
    }

    /// The roster changed under us — a character was built, imported or removed.
    func refresh() {
        if !Character.all.contains(where: { $0.name == editing }) {
            editing = Character.saved
        }
        picker.removeAllItems()
        for entry in Character.all {
            picker.addItem(withTitle: entry.name == Character.saved
                           ? "\(entry.label) — in use" : entry.label)
            picker.lastItem?.representedObject = entry.name
        }
        picker.selectItem(at: picker.itemArray.firstIndex {
            $0.representedObject as? String == editing
        } ?? 0)
        load()
    }

    /// Fill the fields in from whoever is being edited.
    private func load() {
        guard let entry = Character.all.first(where: { $0.name == editing }) else { return }
        nameField.placeholderString = entry.defaultLabel
        nameField.stringValue = entry.label == entry.defaultLabel ? "" : entry.label
        select(backendPicker, entry.backend)
        modelField.stringValue = entry.model
        prompt.string = entry.prompt

        // Rebuilt every time: the speech server and Voicebox lists are refilled
        // by whatever last spoke to them, so this one may be the first draw that
        // has anything in it.
        voicePicker.menu = NSMenu()
        for option in Voice.pickable() {
            guard let id = option.id else {
                voicePicker.menu?.addItem(.separator())
                continue
            }
            voicePicker.addItem(withTitle: option.label)
            voicePicker.lastItem?.representedObject = id
        }
        select(voicePicker, Voice.storedVoice(editing))

        let removable = entry.removable
        exportButton.isEnabled = removable
        removeButton.isEnabled = removable
        useButton.isEnabled = editing != Character.saved
        useButton.title = editing == Character.saved
            ? "Already in Use" : "Switch to \(entry.label)"
        status.stringValue = removable ? "" : "Built in — the artwork cannot be changed, "
            + "but everything above can."
    }

    /// A value the popup may not have an item for — a voice that was uninstalled,
    /// or a manifest naming a backend this build does not know — leaves the
    /// selection where it was rather than silently reading as the first item.
    private func select(_ popup: NSPopUpButton, _ value: String) {
        guard let index = popup.itemArray.firstIndex(where: {
            $0.representedObject as? String == value
        }) else { return }
        popup.selectItem(at: index)
    }

    // MARK: - Saving

    /// Everything on screen, written down. Called by the Save button, by
    /// switching who is being edited, and on the way out — a form that loses
    /// what was typed because the window was closed is a form nobody trusts.
    private func save() {
        guard let entry = Character.all.first(where: { $0.name == editing }) else { return }
        var fields = CharacterSettings.Fields()
        fields.label = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        fields.backend = backendPicker.selectedItem?.representedObject as? String ?? ""
        fields.model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        fields.prompt = prompt.string.trimmingCharacters(in: .whitespacesAndNewlines)

        let chosenVoice = voicePicker.selectedItem?.representedObject as? String ?? ""
        let voiceChanged = chosenVoice != Voice.storedVoice(editing)
        // Written even when it matches what the character ships with: "System
        // Default" is a real choice and has to beat the manifest's voice, which
        // is exactly what an explicit per-character key is for.
        if voiceChanged {
            UserDefaults.standard.set(chosenVoice, forKey: Voice.voiceKey(editing))
        }

        guard voiceChanged || fields != entry.fields else { return }
        CharacterSettings.set(editing, fields)
        Character.reload()
        // The one already talking is the one who just changed her voice.
        if voiceChanged, editing == Character.saved { voice.stopSpeaking() }
        perform(.changed)
    }

    @objc private func saveClicked() {
        save()
        refresh()
        status.stringValue = "Saved."
    }

    // MARK: - Actions

    @objc private func pick() {
        guard let name = picker.selectedItem?.representedObject as? String,
              name != editing else { return }
        save()                     // whatever was typed belongs to the old one
        editing = name
        load()
        status.stringValue = ""
    }

    @objc private func use() {
        save()
        perform(.select(editing))
        refresh()
    }

    @objc private func new() {
        save()
        perform(.new)
    }

    @objc private func bringIn() {
        save()
        perform(.importFolder)
    }

    @objc private func exportPack() {
        save()
        perform(.export(editing))
    }

    @objc private func removePack() {
        perform(.remove(editing))
    }

    @objc private func revealFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([Support.characters])
    }

    @objc private func closeWindow() { window?.close() }

    func windowWillClose(_ note: Notification) { save() }
}

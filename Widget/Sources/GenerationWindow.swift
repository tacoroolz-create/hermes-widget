import AppKit

/// Small native settings panel for image generation. The combo box is editable:
/// OpenRouter's live catalog is convenient, but a newly released model id can
/// always be entered manually before the next refresh.
final class GenerationWindow: NSObject {
    private let controller: GenerationController
    private let images: OpenRouterImages
    private var window: NSWindow?
    private var models: [OpenRouterImages.Model] = []
    private let modelField = NSComboBox()
    private let capField = NSTextField()
    private let reserveField = NSTextField()
    private let proactive = NSButton(checkboxWithTitle: "Occasionally offer or create a useful image",
                                     target: nil, action: nil)
    private let spent = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")

    init(controller: GenerationController, images: OpenRouterImages = OpenRouterImages()) {
        self.controller = controller
        self.images = images
        super.init()
        controller.onSettingsChange = { [weak self] in self?.refreshSpend() }
    }

    func show() {
        if window == nil { buildWindow() }
        modelField.stringValue = controller.selectedModel
        capField.stringValue = String(format: "%.2f", (controller.monthlyCap as NSDecimalNumber).doubleValue)
        reserveField.stringValue = String(format: "%.2f", (controller.reservationPerImage as NSDecimalNumber).doubleValue)
        proactive.state = controller.proactiveEnabled ? .on : .off
        refreshSpend()
        updateModelDetail()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if models.isEmpty { refreshModels() }
    }

    private func buildWindow() {
        modelField.translatesAutoresizingMaskIntoConstraints = false
        modelField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        modelField.target = self
        modelField.action = #selector(modelChanged)
        modelField.delegate = self

        let refresh = NSButton(title: "Refresh Models", target: self, action: #selector(refreshModels))
        let modelRow = NSStackView(views: [modelField, refresh])
        modelRow.orientation = .horizontal
        modelRow.spacing = 10

        capField.translatesAutoresizingMaskIntoConstraints = false
        capField.widthAnchor.constraint(equalToConstant: 90).isActive = true
        capField.target = self
        capField.action = #selector(capChanged)
        let capRow = NSStackView(views: [NSTextField(labelWithString: "Monthly image cap (USD):"), capField])
        capRow.orientation = .horizontal
        capRow.spacing = 10

        reserveField.translatesAutoresizingMaskIntoConstraints = false
        reserveField.widthAnchor.constraint(equalToConstant: 90).isActive = true
        reserveField.target = self
        reserveField.action = #selector(reserveChanged)
        let reserveRow = NSStackView(views: [NSTextField(labelWithString: "Reserve per image (USD):"), reserveField])
        reserveRow.orientation = .horizontal
        reserveRow.spacing = 10

        proactive.target = self
        proactive.action = #selector(proactiveChanged)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.stringValue = "Model prices are estimates; actual OpenRouter usage is reconciled after each request."

        let stack = NSStackView(views: [
            NSTextField(labelWithString: "OpenRouter image model:"), modelRow,
            status, capRow, reserveRow, proactive, spent,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            modelRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 330),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Image Generation"
        window.contentView = content
        window.isReleasedWhenClosed = false
        self.window = window
    }

    @objc private func refreshModels() {
        status.stringValue = "Loading image models from OpenRouter…"
        images.fetchModels { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): self.status.stringValue = error.localizedDescription
            case .success(let models):
                self.models = models
                self.modelField.removeAllItems()
                self.modelField.addItems(withObjectValues: models.map(\.id))
                self.modelField.stringValue = self.controller.selectedModel
                self.status.stringValue = "\(models.count) image models. You can also type a model id manually."
                self.updateModelDetail()
            }
        }
    }

    @objc private func modelChanged() {
        let id = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !id.isEmpty { controller.selectedModel = id }
        updateModelDetail()
    }

    @objc private func capChanged() {
        guard let value = Double(capField.stringValue.replacingOccurrences(of: ",", with: ".")),
              value >= 0 else {
            capField.stringValue = String(format: "%.2f", (controller.monthlyCap as NSDecimalNumber).doubleValue)
            return
        }
        controller.monthlyCap = Decimal(value)
        refreshSpend()
    }

    @objc private func reserveChanged() {
        guard let value = Double(reserveField.stringValue.replacingOccurrences(of: ",", with: ".")),
              value > 0 else {
            reserveField.stringValue = String(format: "%.2f", (controller.reservationPerImage as NSDecimalNumber).doubleValue)
            return
        }
        controller.reservationPerImage = Decimal(value)
    }

    @objc private func proactiveChanged() {
        controller.proactiveEnabled = proactive.state == .on
    }

    private func refreshSpend() { spent.stringValue = "Spent: \(controller.spentText)" }

    private func updateModelDetail() {
        let id = modelField.stringValue
        if let model = models.first(where: { $0.id == id }), let tokenPrice = model.imageTokenPrice {
            status.stringValue = "\(model.name) — image token price \(String(describing: tokenPrice)); your per-request reserve is below."
        } else if !models.isEmpty {
            status.stringValue = "OpenRouter supplied no image token price; your per-request reserve is below."
        }
    }
}

extension GenerationWindow: NSComboBoxDelegate {
    func comboBoxSelectionDidChange(_ notification: Notification) { modelChanged() }
    func controlTextDidEndEditing(_ notification: Notification) { modelChanged() }
}

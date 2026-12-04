import AppKit

/// Native full-size result viewer. Generated files stay in Application Support;
/// no proxy route exposes private conversation-derived artwork to the network.
final class ImageWindowController: NSObject {
    private var window: NSWindow?
    private let imageView = NSImageView()
    private let caption = NSTextField(wrappingLabelWithString: "")
    private var currentURL: URL?

    func show(url: URL, caption text: String) {
        guard let image = NSImage(contentsOf: url) else { return }
        currentURL = url
        imageView.image = image
        caption.stringValue = text
        if window == nil { buildWindow() }
        window?.title = "Vera's Image"
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildWindow() {
        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        caption.font = .systemFont(ofSize: 13)
        caption.textColor = .secondaryLabelColor
        caption.translatesAutoresizingMaskIntoConstraints = false

        let open = NSButton(title: "Open in Preview", target: self, action: #selector(openPreview))
        let close = NSButton(title: "Close", target: self, action: #selector(closeWindow))
        let buttons = NSStackView(views: [open, close])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(imageView)
        content.addSubview(caption)
        content.addSubview(buttons)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            imageView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            imageView.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            imageView.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -12),
            imageView.heightAnchor.constraint(greaterThanOrEqualToConstant: 360),
            caption.leadingAnchor.constraint(equalTo: imageView.leadingAnchor),
            caption.trailingAnchor.constraint(equalTo: imageView.trailingAnchor),
            caption.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.leadingAnchor.constraint(equalTo: imageView.leadingAnchor),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.contentView = content
        window.isReleasedWhenClosed = false
        self.window = window
    }

    @objc private func openPreview() {
        if let currentURL { NSWorkspace.shared.open(currentURL) }
    }

    @objc private func closeWindow() { window?.orderOut(nil) }
}

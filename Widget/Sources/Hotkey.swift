import AppKit
import Carbon.HIToolbox

/// A system-wide keyboard shortcut, so she can be summoned without first
/// finding a window — which is the entire premise of the app. Without one, an
/// assistant that lives on the desktop still costs a trip to the menu bar or a
/// hunt for a sprite that may be behind a full-screen editor.
///
/// Carbon's `RegisterEventHotKey` rather than `NSEvent.addGlobalMonitorForEvents`:
/// the monitor needs Accessibility permission — a System Settings trip, a
/// restart, and a scary prompt — and this needs none. It is the same API every
/// launcher on the platform uses.
final class Hotkey {
    /// The C event handler is a bare function pointer and cannot capture, so the
    /// live instances are reachable through the type, keyed by the id Carbon
    /// hands back with the press.
    private static var live: [UInt32: Hotkey] = [:]
    /// One handler for the process, not one per shortcut: a second
    /// `InstallEventHandler` would deliver every press to both of them, and
    /// the action would run twice.
    private static var handlerInstalled = false

    private let action: () -> Void
    private let id: UInt32
    private var ref: EventHotKeyRef?

    /// `keyCode` is a virtual key (`kVK_*`), `modifiers` a Carbon mask
    /// (`optionKey`, `cmdKey`, `shiftKey`, `controlKey`). Returns nil when the
    /// combination is already claimed by another app, which is not an error
    /// worth an alert — it means a launcher got there first.
    init?(keyCode: Int, modifiers: Int, id: UInt32, action: @escaping () -> Void) {
        self.action = action
        self.id = id
        Self.live[id] = self
        Self.installHandler()

        let hotKeyID = EventHotKeyID(signature: OSType(0x484D5753), id: id)  // 'HMWS'
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, ref != nil else {
            Self.live[id] = nil
            return nil
        }
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            // Delivered on the main thread by the run loop that owns the app's
            // event target, so the callback can touch AppKit directly.
            guard let event else { return noErr }
            var pressed = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard status == noErr else { return noErr }
            Hotkey.live[pressed.id]?.action()
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// ⌥Space. Carbon's key codes and modifier masks stay in this file rather
    /// than leaking into the app delegate for the sake of two constants.
    ///
    /// Free by default on macOS — ⌘Space is Spotlight and ⌃Space switches input
    /// source — and it is what launchers on this platform conventionally take.
    static func optionSpace(action: @escaping () -> Void) -> Hotkey? {
        Hotkey(keyCode: kVK_Space, modifiers: optionKey, id: 1, action: action)
    }

    /// ⌥Escape — the panic stop. Global, because the one moment it is needed is
    /// the moment the microphone is closed against her own voice and whatever
    /// app is frontmost is not this one.
    static func optionEscape(action: @escaping () -> Void) -> Hotkey? {
        Hotkey(keyCode: kVK_Escape, modifiers: optionKey, id: 2, action: action)
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        Self.live[id] = nil
    }
}

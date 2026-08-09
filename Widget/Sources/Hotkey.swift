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
    /// one live instance is reachable through the type.
    ///
    /// ponytail: a single global, because there is one shortcut. A second one
    /// means a dictionary keyed on `EventHotKeyID.id`, not a redesign.
    private static var current: Hotkey?

    private let action: () -> Void
    private var ref: EventHotKeyRef?

    /// `keyCode` is a virtual key (`kVK_*`), `modifiers` a Carbon mask
    /// (`optionKey`, `cmdKey`, `shiftKey`, `controlKey`). Returns nil when the
    /// combination is already claimed by another app, which is not an error
    /// worth an alert — it means a launcher got there first.
    init?(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        self.action = action
        Self.current = self

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            // Delivered on the main thread by the run loop that owns the app's
            // event target, so the callback can touch AppKit directly.
            Hotkey.current?.action()
            return noErr
        }, 1, &spec, nil, nil)

        let id = EventHotKeyID(signature: OSType(0x484D5753), id: 1)  // 'HMWS'
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, ref != nil else {
            Self.current = nil
            return nil
        }
    }

    /// ⌥Space. Carbon's key codes and modifier masks stay in this file rather
    /// than leaking into the app delegate for the sake of two constants.
    ///
    /// Free by default on macOS — ⌘Space is Spotlight and ⌃Space switches input
    /// source — and it is what launchers on this platform conventionally take.
    static func optionSpace(action: @escaping () -> Void) -> Hotkey? {
        Hotkey(keyCode: kVK_Space, modifiers: optionKey, action: action)
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
    }
}

// The optional preset shortcut (⌃⌥K) through Carbon's RegisterEventHotKey, which needs no permission.

import Carbon.HIToolbox
import Foundation

enum PresetShortcut {
    static let keyCode: UInt32 = 40 // K
    static let modifiers: UInt32 = UInt32(controlKey | optionKey)
    static let label = "⌃⌥K"
}

@MainActor
final class Hotkey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void

    nonisolated(unsafe) private static var current: Hotkey?

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
        Hotkey.current = self
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { Hotkey.current?.action() } }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    /// Turns the shortcut on or off. Returns false if another app already owns it.
    @discardableResult
    func set(enabled: Bool) -> Bool {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        guard enabled else { return true }
        let id = EventHotKeyID(signature: OSType(0x434D_4B42), id: 1) // 'CMKB'
        return RegisterEventHotKey(PresetShortcut.keyCode, PresetShortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr
    }
}

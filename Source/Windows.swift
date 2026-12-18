// How Camknob's own windows behave with Spaces and full-screen apps, kept in one place so it can be checked.
//
// The rule: nothing Camknob opens on its own (Settings, the welcome window, update messages) ever appears over a
// full-screen app's Space. No window joins every Space or acts as a full-screen auxiliary. The panel only opens
// when you click the menu bar icon, like a menu, and closes when you click away.

import AppKit

@MainActor
enum WindowRules {
    /// Settings and the welcome window: ordinary managed windows on a desktop Space.
    static let settingsBehavior: NSWindow.CollectionBehavior = [.managed, .participatesInCycle, .fullScreenNone]
    static let settingsLevel: NSWindow.Level = .normal

    /// Flags that would put a window over, or onto, another app's full-screen Space.
    static let forbidden: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .moveToActiveSpace]

    static func configureSettings(_ window: NSWindow) {
        window.level = settingsLevel
        window.collectionBehavior = settingsBehavior
        assert(window.collectionBehavior.intersection(forbidden).isEmpty)
    }

    /// True while the app in front covers a whole display (a full-screen app in its own Space).
    static func frontIsFullScreen() -> Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return false }
        let displays = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        return list.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid, (info[kCGWindowLayer as String] as? Int) == 0,
                  let b = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary) else { return false }
            return displays.contains { d in
                abs(rect.minX - d.minX) < 1 && abs(rect.minY - d.minY) < 1 && abs(rect.width - d.width) < 1 && abs(rect.height - d.height) < 1
            }
        }
    }
}

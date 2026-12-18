// Camknob: real hardware controls for USB webcams, from the menu bar.

import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    // CAMKNOB_DATA_DIR keeps test runs away from your real settings.
    let store = Store(folder: ProcessInfo.processInfo.environment["CAMKNOB_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Store.defaultFolder)
    lazy var cameras = Cameras(store: store)
    lazy var updater = Updater(store: store)
    let preview = PreviewModel()
    let panelState = PanelState()
    let login = LoginItem()
    let settingsState = SettingsState()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var hotkey: Hotkey!
    private var hotkeyWanted: Bool?
    private var signalSources: [DispatchSourceSignal] = []
    private var firstRunObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "Camknob"
        if let button = statusItem.button {
            button.image = StatusIcon.image
            button.imagePosition = .imageLeading
            button.setAccessibilityLabel("Camknob")
            button.toolTip = "Camknob"
            button.target = self
            button.action = #selector(togglePanel)
        }

        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        let host = NSHostingController(rootView: PanelView(cameras: cameras, preview: preview, updater: updater, state: panelState,
                                                           openSettings: { [weak self] in self?.showSettings(welcome: false) },
                                                           quit: { NSApp.terminate(nil) }))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host

        hotkey = Hotkey { [weak self] in self?.cameras.cyclePreset() }
        cameras.start()
        _ = updater
        observe()

        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }

        if !store.settings.onboarded { showWelcomeWhenNotFullScreen() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        preview.stop()
        store.save()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(welcome: false)
        return false
    }

    /// Keeps the shortcut and the menu bar flash in step with settings (Observation).
    private func observe() {
        withObservationTracking {
            _ = store.settings.hotkeyEnabled
            _ = cameras.flash
            _ = updater.updateAvailable
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.changed(); self?.observe() } }
        }
        changed()
    }

    private func changed() {
        if hotkeyWanted != store.settings.hotkeyEnabled {
            hotkeyWanted = store.settings.hotkeyEnabled
            settingsState.hotkeyTaken = !hotkey.set(enabled: store.settings.hotkeyEnabled)
        }
        // The shortcut's feedback is a word in the menu bar, never a window (so nothing covers a full-screen app).
        statusItem.button?.title = cameras.flash.map { " " + $0 } ?? ""
        statusItem.button?.image = StatusIcon.image(dot: updater.updateAvailable != nil)
        statusItem.button?.toolTip = updater.updateAvailable.map { "Camknob: version \($0.description) is available" } ?? "Camknob"
    }

    // MARK: Panel

    @objc private func togglePanel() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = statusItem.button else { return }
        cameras.rescanIfEmpty()
        NSApp.activate()
        panelState.shown = true
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        cameras.panelVisible(true)
        if panelState.previewOpen, let cam = cameras.selected { preview.start(uniqueID: cam.usb.captureUniqueID) }
    }

    func popoverDidClose(_ notification: Notification) {
        panelState.shown = false
        cameras.panelVisible(false)
        panelState.naming = nil
        // The preview never runs while the panel is closed.
        preview.stop()
    }

    // MARK: Settings and welcome

    /// The welcome waits until you're out of a full-screen app instead of pulling you out of it.
    private func showWelcomeWhenNotFullScreen() {
        if !WindowRules.frontIsFullScreen() { showSettings(welcome: true); return }
        firstRunObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                             object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !WindowRules.frontIsFullScreen() else { return }
                if let token = self.firstRunObserver { NSWorkspace.shared.notificationCenter.removeObserver(token) }
                self.firstRunObserver = nil
                self.showSettings(welcome: true)
            }
        }
    }

    func showSettings(welcome: Bool) {
        popover.performClose(nil)
        settingsState.welcome = welcome
        if welcome { store.settings.onboarded = true }
        login.read()
        if settingsWindow == nil {
            let view = SettingsView(store: store, cameras: cameras, updater: updater, login: login, state: settingsState,
                                    close: { [weak self] in self?.settingsWindow?.performClose(nil) })
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Camknob"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            w.setFrameAutosaveName("CamknobSettings")
            // A normal window: never over a full-screen app, never on every Space. With the app regular while it's
            // open, macOS puts it on a desktop Space.
            WindowRules.configureSettings(w)
            settingsWindow = w
        }
        settingsWindow?.title = welcome ? "Welcome to Camknob" : "Camknob Settings"
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        settingsState.welcome = false
        // Back to a menu bar–only app once Settings closes.
        NSApp.setActivationPolicy(.accessory)
    }
}

/// The menu bar icon: a camera aperture, with a dot when an update is waiting.
enum StatusIcon {
    @MainActor static var image: NSImage { image(dot: false) }

    @MainActor static func image(dot: Bool) -> NSImage {
        let base = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Camknob")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) ?? NSImage()
        guard dot else { base.isTemplate = true; return base }
        let size = NSSize(width: 20, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            let b = base.size
            base.draw(in: NSRect(x: 0, y: (size.height - b.height) / 2, width: b.width, height: b.height))
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: NSRect(x: 12, y: 10, width: 8, height: 8)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 13.5, y: 11.5, width: 5, height: 5)).fill()
            return true
        }
        img.isTemplate = true
        return img
    }
}

#if SNAPSHOT
MainActor.assumeIsolated { _ = NSApplication.shared; Snapshot.run() }
#else
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
#endif

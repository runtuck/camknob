// The Settings window (also the first-run welcome) and launch at login.

import AppKit
import ServiceManagement
import SwiftUI

@MainActor @Observable
final class LoginItem {
    var enabled: Bool = SMAppService.mainApp.status == .enabled
    var needsApproval: Bool = SMAppService.mainApp.status == .requiresApproval
    var error: String?

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = "macOS didn’t accept the change. You can add Camknob in System Settings › General › Login Items."
        }
        read()
    }

    func read() {
        let status = SMAppService.mainApp.status
        enabled = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
    }
}

@MainActor @Observable
final class SettingsState {
    var welcome = false
    var hotkeyTaken = false
}

struct SettingsView: View {
    @Bindable var store: Store
    let cameras: Cameras
    @Bindable var updater: Updater
    @Bindable var login: LoginItem
    @Bindable var state: SettingsState
    let close: () -> Void

    var body: some View {
        Form {
            if state.welcome { welcome } else { header }
            if let error = store.fileError {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }
            Section("General") {
                Toggle("Open Camknob at login", isOn: Binding(get: { login.enabled }, set: { login.set($0) }))
                if login.needsApproval {
                    Text("Allow Camknob in System Settings › General › Login Items.").font(.callout).foregroundStyle(.secondary)
                }
                if let e = login.error { Text(e).font(.callout).foregroundStyle(.secondary) }
                Toggle("Preset shortcut \(PresetShortcut.label)", isOn: $store.file.app.hotkeyEnabled)
                Text(state.hotkeyTaken && store.settings.hotkeyEnabled
                     ? "Another app already uses \(PresetShortcut.label)."
                     : "Switches the current camera to its next preset from anywhere. The preset’s name shows briefly in the menu bar.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !state.welcome {
            Section("Cameras") {
                if cameras.cameras.isEmpty {
                    Text("No USB camera connected. Built-in FaceTime and Studio Display cameras can’t be adjusted by any app.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(cameras.cameras) { cam in
                        let s = cameras.settings(cam)
                        LabeledContent(cam.usb.name) {
                            Text("\(cam.controls.count) controls · \(s.presets.count) preset\(s.presets.count == 1 ? "" : "s")\(s.hold ? " · holding" : "")")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Settings are saved per camera and reapplied on launch, replug, wake and whenever an app starts the camera.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Updates") {
                Toggle("Check for updates automatically (once a day)", isOn: $updater.automatic)
                HStack {
                    updateStatus
                    Spacer()
                    if let v = updater.updateAvailable {
                        Button("What’s New") { updater.openReleasePage() }
                        Button("Update to \(v.description)") { updater.update() }.buttonStyle(.borderedProminent)
                    } else {
                        Button("Check for Updates") { updater.check(manual: true) }
                            .accessibilityLabel("Check for Updates")
                            .disabled(updater.state == .checking || updater.state == .downloading)
                    }
                }
            }
            Section {
                HStack {
                    Text("Camknob \(updater.current.description) · free and open source (MIT)").foregroundStyle(.secondary)
                    Spacer()
                    Link("GitHub", destination: URL(string: "https://github.com/runtuck/camknob")!).foregroundStyle(Theme.accent)
                }
                .font(.callout)
                Text("Camknob only talks to your camera over USB. Its only network request is the update check, to GitHub.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .toggleStyle(KnobSwitch())
        .tint(Theme.accent)
        .frame(minHeight: state.welcome ? 480 : 560, idealHeight: state.welcome ? 480 : 690)
        .tint(Theme.accent)
    }

    @ViewBuilder private var updateStatus: some View {
        switch updater.state {
        case .idle:
            if let last = updater.lastCheck {
                Text("Last checked \(last.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary)
            } else {
                Text("Not checked yet").foregroundStyle(.secondary)
            }
        case .checking: HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…") }
        case .upToDate: Text("Camknob is up to date.").foregroundStyle(.secondary)
        case .available(let v): Text("Version \(v.description) is available.")
        case .downloading: HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Updating…") }
        case .failed(let m): Text(m).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var header: some View {
        Section {
            HStack(spacing: 14) {
                AppIconView().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Camknob").font(.title2.weight(.semibold))
                    Text("Real hardware controls for your USB webcam.").foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var welcome: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    AppIconView().frame(width: 60, height: 60)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Welcome to Camknob").font(.title2.weight(.semibold))
                        Text("Nothing to set up.").foregroundStyle(.secondary)
                    }
                }
                WelcomeStep(symbol: "menubar.arrow.up.rectangle", text: "Click the aperture icon in the menu bar to adjust your USB webcam: exposure, white balance, focus, zoom and more.")
                WelcomeStep(symbol: "arrow.triangle.2.circlepath", text: "Your changes are saved and put back on launch, replug, wake, and whenever Zoom, Meet or any app starts the camera.")
                WelcomeStep(symbol: "eye", text: "The live preview is optional. Camknob asks for Camera access only when you first open it.")
                HStack {
                    Spacer()
                    Button("Get Started") {
                        state.welcome = false
                        close()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

struct WelcomeStep: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Theme.accent).frame(width: 24).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AppIconView: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().interpolation(.high).accessibilityHidden(true)
    }
}

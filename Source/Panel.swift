// The panel under the menu bar icon: camera, preview, presets, controls, Hold.

import AppKit
import SwiftUI

enum Theme {
    static let accent = Color(red: 0xE8 / 255, green: 0xA3 / 255, blue: 0x3D / 255)
    static let accentNS = NSColor(srgbRed: 0xE8 / 255, green: 0xA3 / 255, blue: 0x3D / 255, alpha: 1)
    static let warm = Color(red: 1.0, green: 0.62, blue: 0.27)
    static let cool = Color(red: 0.55, green: 0.72, blue: 1.0)
}

@MainActor @Observable
final class PanelState {
    var previewOpen = false
    #if SNAPSHOT
    /// Video frames show every control without scrolling.
    var scrollMax: CGFloat?
    #endif
    /// The popover is on screen. The preview never starts while it isn't.
    var shown = false
    var naming: NamingMode?
    var draftName = ""

    enum NamingMode: Equatable { case new, rename(UUID) }
}

struct PanelView: View {
    let cameras: Cameras
    let preview: PreviewModel
    let updater: Updater
    @Bindable var state: PanelState
    let openSettings: () -> Void
    let quit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !cameras.scanned {
                ProgressView().controlSize(.small).padding(40)
            } else if let camera = cameras.selected {
                CameraPanel(cameras: cameras, camera: camera, preview: preview, state: state)
            } else {
                EmptyState()
            }
            if let v = updater.updateAvailable {
                Divider()
                UpdateBanner(updater: updater, version: v)
            } else if case .failed(let message) = updater.state, updater.lastWasManual {
                Divider()
                Text(message).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 6)
            }
            Divider()
            footer
        }
        .frame(width: 340)
        .tint(Theme.accent)
        .onChange(of: cameras.selected?.id) { _, id in
            if state.previewOpen, state.shown, let id, let cam = cameras.cameras.first(where: { $0.id == id }) {
                preview.start(uniqueID: cam.usb.captureUniqueID)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "camera.aperture")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            if cameras.cameras.count > 1, let selected = cameras.selected {
                Menu {
                    ForEach(cameras.cameras) { cam in
                        Button {
                            cameras.select(cam)
                        } label: {
                            if cam.id == selected.id { Label(cam.usb.name, systemImage: "checkmark") } else { Text(cam.usb.name) }
                        }
                    }
                } label: {
                    Text(selected.usb.name).font(.headline)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Camera: \(selected.usb.name)")
            } else {
                Text(cameras.selected?.usb.name ?? "Camknob").font(.headline).lineLimit(1)
            }
            Spacer()
            if let camera = cameras.selected {
                Button {
                    state.previewOpen.toggle()
                    if state.previewOpen { preview.start(uniqueID: camera.usb.captureUniqueID) } else { preview.stop() }
                } label: {
                    Image(systemName: state.previewOpen ? "eye.fill" : "eye")
                        .foregroundStyle(state.previewOpen ? Theme.accent : .secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(state.previewOpen ? "Hide preview" : "Show preview")
                .accessibilityLabel(state.previewOpen ? "Hide preview" : "Show preview")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button("Settings…", action: openSettings)
            Spacer()
            if updater.state == .checking || updater.state == .downloading {
                ProgressView().controlSize(.mini)
            } else if updater.updateAvailable == nil {
                Button(updater.state == .upToDate && updater.lastWasManual ? "Up to date" : "Check for Updates") {
                    updater.check(manual: true)
                }
                .disabled(updater.state == .upToDate && updater.lastWasManual)
            }
            Button("Quit", action: quit)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

struct EmptyState: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "web.camera")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("No USB camera").font(.headline)
            Text("Plug in a USB webcam. Built-in FaceTime and Studio Display cameras can’t be adjusted by any app.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Link("Which webcams work", destination: URL(string: "https://github.com/runtuck/camknob#which-cameras-work")!)
                .font(.callout)
                .foregroundStyle(Theme.accent)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity)
    }
}

struct UpdateBanner: View {
    let updater: Updater
    let version: Version

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Camknob \(version.description) is available").font(.callout.weight(.medium))
                Button("What’s new") { updater.openReleasePage() }.buttonStyle(.link).font(.caption)
            }
            Spacer()
            if updater.state == .downloading {
                ProgressView().controlSize(.small)
            } else {
                Button("Update") { updater.update() }.buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

// MARK: - One camera

struct CameraPanel: View {
    let cameras: Cameras
    let camera: CameraState
    let preview: PreviewModel
    @Bindable var state: PanelState

    private var panelScrollMax: CGFloat {
        #if SNAPSHOT
        if let m = state.scrollMax { return m }
        #endif
        return state.previewOpen ? 340 : 520
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.previewOpen { PreviewBox(preview: preview, camera: camera) }
            PresetBar(cameras: cameras, camera: camera, state: state)
            Divider()
            if camera.controls.isEmpty {
                Text("This camera doesn’t offer any adjustable controls.")
                    .font(.callout).foregroundStyle(.secondary).padding(24)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(ControlGroup.allCases, id: \.self) { group in
                            let items = camera.controls.filter { $0.spec.group == group }
                            if !items.isEmpty {
                                GroupBlock(title: group.rawValue, items: items, cameras: cameras, camera: camera)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .frame(maxHeight: panelScrollMax)
                .scrollIndicators(.automatic)
            }
            if let problem = camera.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 6)
            }
            Divider()
            HoldRow(cameras: cameras, camera: camera)
        }
    }
}

struct PreviewBox: View {
    let preview: PreviewModel
    let camera: CameraState

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color.black)
            switch preview.status {
            case .running:
                if let demo = preview.demoImage {
                    Image(nsImage: demo).resizable().aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    PreviewLayerView(layer: preview.layer).clipShape(RoundedRectangle(cornerRadius: 10))
                }
            case .asking:
                Text("Camknob needs Camera access only to show this preview.")
                    .font(.caption).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center).padding()
            case .denied:
                VStack(spacing: 6) {
                    Text("Camera access is off for Camknob, so there’s no preview. The controls still work.")
                        .font(.caption).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center)
                    Button("Open Privacy Settings") { preview.openPrivacySettings() }.controlSize(.small)
                }
                .padding()
            case .unavailable:
                Text("The preview isn’t available for this camera right now.")
                    .font(.caption).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center).padding()
            case .off:
                EmptyView()
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .accessibilityLabel("Live preview")
    }
}

struct PresetBar: View {
    let cameras: Cameras
    let camera: CameraState
    @Bindable var state: PanelState
    @FocusState private var nameFocused: Bool

    var body: some View {
        let settings = cameras.settings(camera)
        let active = settings.presets.first { $0.id == settings.activePreset }
        Group {
            if let mode = state.naming {
                HStack(spacing: 6) {
                    TextField(mode == .new ? "Preset name" : "New name", text: $state.draftName)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                        .onSubmit { commit(mode) }
                        .onAppear { nameFocused = true }
                    Button("Cancel") { state.naming = nil }.controlSize(.small)
                    Button(mode == .new ? "Save" : "Rename") { commit(mode) }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .disabled(Presets.cleanName(state.draftName).isEmpty)
                }
            } else {
                HStack(spacing: 8) {
                    Menu {
                        if settings.presets.isEmpty {
                            Text("No presets yet")
                        }
                        ForEach(settings.presets) { p in
                            Button {
                                cameras.applyPreset(camera, p)
                            } label: {
                                if p.id == settings.activePreset { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                            }
                        }
                        Divider()
                        Button("Save Current Settings as Preset…") {
                            state.draftName = ""
                            state.naming = .new
                        }
                        .disabled(settings.presets.count >= Presets.maxPresets)
                        if let active {
                            Button("Rename “\(active.name)”…") {
                                state.draftName = active.name
                                state.naming = .rename(active.id)
                            }
                            Button("Delete “\(active.name)”") { cameras.deletePreset(camera, active) }
                        }
                        Divider()
                        Button("Reset Camera to Defaults") { cameras.resetAll(camera) }
                    } label: {
                        Label(active?.name ?? (settings.values.isEmpty ? "Camera defaults" : "Custom"), systemImage: "slider.horizontal.3")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Presets, current: \(active?.name ?? "custom")")
                    Spacer()
                    Button {
                        state.draftName = ""
                        state.naming = .new
                    } label: {
                        Image(systemName: "plus").frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Save current settings as a preset")
                    .accessibilityLabel("Save current settings as a preset")
                    .disabled(settings.presets.count >= Presets.maxPresets)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func commit(_ mode: PanelState.NamingMode) {
        let name = Presets.cleanName(state.draftName)
        guard !name.isEmpty else { return }
        switch mode {
        case .new: cameras.savePreset(camera, name: name)
        case .rename(let id):
            if let p = cameras.settings(camera).presets.first(where: { $0.id == id }) { cameras.renamePreset(camera, p, to: name) }
        }
        state.naming = nil
    }
}

struct GroupBlock: View {
    let title: String
    let items: [LiveControl]
    let cameras: Cameras
    let camera: CameraState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(items) { control in
                switch control.spec.kind {
                case .toggle: ToggleRow(control: control, cameras: cameras, camera: camera)
                case .choice: ChoiceRow(control: control, cameras: cameras, camera: camera)
                case .range where control.range.min == 0 && control.range.max == 1:
                    ToggleRow(control: control, cameras: cameras, camera: camera)
                case .range: RangeRow(control: control, cameras: cameras, camera: camera)
                }
            }
        }
    }
}

struct ToggleRow: View {
    let control: LiveControl
    let cameras: Cameras
    let camera: CameraState

    var body: some View {
        Toggle(isOn: Binding(get: { control.value != 0 }, set: { cameras.set(camera, control.id, $0 ? 1 : 0) })) {
            Text(control.spec.title).font(.callout)
        }
        .toggleStyle(KnobSwitch())
        .help(control.id == .lowLight ? "Lets the camera lower its frame rate in dim light to brighten the picture." : "")
    }
}

struct ChoiceRow: View {
    let control: LiveControl
    let cameras: Cameras
    let camera: CameraState

    var body: some View {
        Picker(control.spec.title, selection: Binding(get: { control.value }, set: { cameras.set(camera, control.id, $0) })) {
            ForEach(control.choices, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .accessibilityLabel(control.spec.title)
        .help("Match your mains frequency to stop flicker under artificial light: 60 Hz in North America, 50 Hz in most other places.")
    }
}

struct RangeRow: View {
    let control: LiveControl
    let cameras: Cameras
    let camera: CameraState

    var body: some View {
        let editable = camera.isEditable(control.id)
        let saved = cameras.settings(camera).controlValues[control.id] != nil
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(control.spec.title).font(.callout)
                if !editable {
                    Text("AUTO")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.accent.opacity(0.18)))
                        .foregroundStyle(Theme.accent)
                }
                Spacer()
                Text(Display.text(control.id, control.value, range: control.range))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                if saved && editable && control.value != control.range.def {
                    Button {
                        cameras.resetControl(camera, control.id)
                    } label: {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Back to the camera’s default")
                    .accessibilityLabel("Reset \(control.spec.title)")
                }
            }
            KnobSlider(value: control.value, range: control.range, enabled: editable,
                       label: control.spec.title, valueText: Display.text(control.id, control.value, range: control.range)) {
                cameras.set(camera, control.id, $0)
            }
            if control.id == .whiteBalance {
                LinearGradient(colors: [Theme.warm, .white, Theme.cool], startPoint: .leading, endPoint: .trailing)
                    .frame(height: 3)
                    .clipShape(Capsule())
                    .opacity(editable ? 0.7 : 0.3)
                    .padding(.horizontal, 7)
                    .accessibilityHidden(true)
            }
        }
        .opacity(editable ? 1 : 0.75)
    }
}

struct HoldRow: View {
    let cameras: Cameras
    let camera: CameraState

    var body: some View {
        let hold = cameras.settings(camera).hold
        Toggle(isOn: Binding(get: { hold }, set: { cameras.setHold(camera, $0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Hold settings").font(.callout.weight(.medium))
                Text(hold ? "Puts your settings back if another app changes them."
                     : "Your settings are reapplied on launch, replug, wake and when an app starts the camera.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(KnobSwitch())
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - Camknob's own switch and slider (accent colored whether or not the panel is key)

struct KnobSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.label
            Spacer(minLength: 8)
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? Theme.accent : Color.secondary.opacity(0.28))
                Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5).padding(2)
            }
            .frame(width: 30, height: 18)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.snappy(duration: 0.18)) { configuration.isOn.toggle() } }
        }
        // VoiceOver and other assistive apps see a standard switch with its title.
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

struct KnobSlider: View {
    let value: Int
    let range: ControlRange
    let enabled: Bool
    let label: String
    let valueText: String
    let set: (Int) -> Void
    @FocusState private var focused: Bool

    /// Keyboard and VoiceOver steps: the camera's own step, or 2% of the range when that is finer.
    private var bigStep: Int { max(range.step, (range.span / 50 / range.step) * range.step) }

    private func fraction(_ v: Int) -> CGFloat {
        range.span == 0 ? 0 : CGFloat(v - range.min) / CGFloat(range.span)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width - 14
            let f = fraction(value)
            // Signed ranges (pan, tilt) fill from zero; the rest from the left.
            let origin = range.min < 0 && range.max > 0 ? fraction(0) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2)).frame(height: 4).padding(.horizontal, 7)
                Capsule().fill(enabled ? Theme.accent : Color.secondary.opacity(0.45))
                    .frame(width: max(abs(f - origin) * w, 0), height: 4)
                    .offset(x: 7 + min(f, origin) * w)
                Circle()
                    .fill(.white)
                    .overlay(Circle().stroke(Color.black.opacity(0.08)))
                    .shadow(color: .black.opacity(0.28), radius: 1.5, y: 0.5)
                    .overlay(Circle().stroke(Theme.accent, lineWidth: focused ? 2 : 0))
                    .frame(width: 14, height: 14)
                    .offset(x: f * w)
            }
            .frame(height: 18)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                guard enabled, w > 0 else { return }
                let t = min(max((g.location.x - 7) / w, 0), 1)
                set(range.min + Int((t * CGFloat(range.span)).rounded()))
            })
        }
        .frame(height: 18)
        .opacity(enabled ? 1 : 0.6)
        .focusable(enabled)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { guard enabled else { return .ignored }; set(value - bigStep); return .handled }
        .onKeyPress(.rightArrow) { guard enabled else { return .ignored }; set(value + bigStep); return .handled }
        .onKeyPress(.downArrow) { guard enabled else { return .ignored }; set(value - bigStep); return .handled }
        .onKeyPress(.upArrow) { guard enabled else { return .ignored }; set(value + bigStep); return .handled }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: set(value + bigStep)
            case .decrement: set(value - bigStep)
            @unknown default: break
            }
        }
    }
}

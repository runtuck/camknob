// The connected cameras and everything that happens to them: probing, your changes, presets, and reapplying
// saved settings on launch, replug, wake and when an app starts the camera, plus Hold.
//
// Device I/O runs on one serial queue per camera, so a slow camera never blocks the menu bar.

import AppKit
import Foundation
import Observation

@MainActor @Observable
final class CameraState: Identifiable {
    let usb: USBCamera
    @ObservationIgnored let session: ControlSession
    @ObservationIgnored let queue: DispatchQueue
    var controls: [LiveControl]
    /// Set when the camera stopped answering (usually unplugged mid-change).
    var problem: String?

    nonisolated var id: String { usb.key.raw }
    var key: CameraKey { usb.key }

    @ObservationIgnored private var pending: [ControlID: Int] = [:]
    /// When you last changed each control here, so a refresh already on its way can't snap the slider back.
    @ObservationIgnored private var editedAt: [ControlID: Date] = [:]
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var enforcing = false
    /// Hold: how often in a row each control had to be put back. A camera that never keeps a value is left alone
    /// after a few tries, instead of being rewritten every 2 seconds.
    @ObservationIgnored private var strikes: [ControlID: Int] = [:]
    static let maxStrikes = 3

    func clearStrikes() { strikes = [:] }

    init(usb: USBCamera, session: ControlSession, controls: [LiveControl]) {
        self.usb = usb
        self.session = session
        self.controls = controls
        queue = DispatchQueue(label: "camknob.camera.\(usb.key.raw)", qos: .userInitiated)
    }

    func control(_ id: ControlID) -> LiveControl? { controls.first { $0.id == id } }

    /// Whether a manual value can be changed now (its auto mode, if any, is off).
    func isEditable(_ id: ControlID) -> Bool {
        guard let dep = control(id)?.spec.dependsOn, let auto = control(dep) else { return true }
        return auto.value == 0
    }

    fileprivate func setLocal(_ id: ControlID, _ value: Int, edited: Bool = false) {
        if edited { editedAt[id] = Date() }
        if let i = controls.firstIndex(where: { $0.id == id }) { controls[i].value = value }
    }

    /// Sends a value, coalescing a fast slider drag into the latest value per control.
    fileprivate func enqueue(_ id: ControlID, _ value: Int, then done: @escaping @MainActor () -> Void = {}) {
        pending[id] = value
        guard !flushing else { return }
        flushing = true
        flush(done)
    }

    private func flush(_ done: @escaping @MainActor () -> Void) {
        let batch = pending
        pending = [:]
        guard !batch.isEmpty else { flushing = false; done(); return }
        let session = session
        queue.async {
            var failed = false
            // Catalog order puts each auto toggle before the value it unlocks.
            for id in Catalog.all.map(\.id) {
                if let v = batch[id], session.write(id, v) == nil { failed = true }
            }
            let fresh = Self.liveValues(session)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.merge(fresh)
                    self.problem = failed ? "The camera didn’t accept that change." : nil
                    self.flush(done)
                }
            }
        }
    }

    /// Current values for every control, read on the camera's queue.
    nonisolated static func liveValues(_ session: ControlSession) -> [ControlID: Int] {
        var out: [ControlID: Int] = [:]
        for id in session.controls.keys { if let v = session.read(id) { out[id] = v } }
        return out
    }

    fileprivate func merge(_ values: [ControlID: Int]) {
        let now = Date()
        for (id, v) in values where pending[id] == nil && now.timeIntervalSince(editedAt[id] ?? .distantPast) > 1.2 { setLocal(id, v) }
    }

    /// Re-reads values on the camera (to show what an auto mode picked, or what another app changed).
    func refresh() {
        guard !refreshing else { return } // a slow camera doesn't pile up reads
        refreshing = true
        let session = session
        queue.async {
            let fresh = Self.liveValues(session)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.refreshing = false; self.merge(fresh) } }
        }
    }

    fileprivate func apply(_ values: [ControlID: Int], done: (@MainActor (ApplyReport) -> Void)? = nil) {
        guard !values.isEmpty else { return }
        let session = session
        queue.async {
            let report = session.apply(values)
            let fresh = Self.liveValues(session)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.merge(fresh)
                    done?(report)
                }
            }
        }
    }

    /// Hold: puts back saved values that something else changed.
    fileprivate func enforce(_ values: [ControlID: Int]) {
        guard !values.isEmpty, !flushing, !enforcing else { return }
        enforcing = true
        let session = session
        let giveUp = Set(strikes.filter { $0.value >= Self.maxStrikes }.keys)
        queue.async {
            let drift = session.drifted(values).filter { !giveUp.contains($0) }
            if !drift.isEmpty { session.apply(ControlSession.repair(drift, from: values)) }
            let fresh = drift.isEmpty ? [:] : Self.liveValues(session)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.enforcing = false
                    for id in ControlID.allCases where !giveUp.contains(id) {
                        self.strikes[id] = drift.contains(id) ? (self.strikes[id] ?? 0) + 1 : 0
                    }
                    if !fresh.isEmpty { self.merge(fresh) }
                }
            }
        }
    }
}

@MainActor @Observable
final class Cameras {
    private(set) var cameras: [CameraState] = []
    private(set) var scanned = false
    /// The menu bar shows this briefly after the shortcut switches presets.
    var flash: String?
    @ObservationIgnored let store: Store
    @ObservationIgnored private var usbWatcher: USBWatcher?
    @ObservationIgnored private var captureWatcher: CaptureWatcher?
    @ObservationIgnored private var holdTimer: Timer?
    @ObservationIgnored private var liveTimer: Timer?
    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var rescanAgain = false
    @ObservationIgnored private let scanQueue = DispatchQueue(label: "camknob.scan", qos: .userInitiated)

    init(store: Store) {
        self.store = store
    }

    /// Starts watching USB, wake and camera use, and does the first scan (which applies saved settings).
    func start() {
        usbWatcher = USBWatcher { [weak self] in self?.rescan() }
        captureWatcher = CaptureWatcher { [weak self] started in self?.camerasStarted(started) }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // USB settles a moment after wake.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { MainActor.assumeIsolated { self?.reapplyAll() } }
            }
        }
        holdTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.holdTick() }
        }
        holdTimer?.tolerance = 0.5
        rescan()
    }

    /// For snapshots and tests: cameras without IOKit.
    func setDemo(_ states: [CameraState]) {
        cameras = states
        scanned = true
    }

    var selected: CameraState? {
        if let raw = store.settings.selectedCamera, let c = cameras.first(where: { $0.key.raw == raw }) { return c }
        return cameras.first
    }

    func select(_ camera: CameraState) { store.settings.selectedCamera = camera.key.raw }

    func settings(_ camera: CameraState) -> CameraSettings {
        store.camera(camera.key) ?? CameraSettings(name: camera.usb.name)
    }

    // MARK: Scanning

    func rescan() {
        if scanning { rescanAgain = true; return }
        scanning = true
        let known = Dictionary(uniqueKeysWithValues: cameras.map { ($0.usb.registryID, $0) })
        let saved = Dictionary(uniqueKeysWithValues: store.file.cameras.map { ($0.key, Preset.decode($0.value.values)) })
        scanQueue.async {
            let found = USBScanner.scan()
            var fresh: [(USBCamera, ControlSession, [LiveControl], ApplyReport?)] = []
            for (usb, device) in found where known[usb.registryID] == nil {
                let session = ControlSession(io: device, info: usb.info)
                session.probe()
                // Saved settings go on before the panel shows the camera.
                let report = saved[usb.key.raw].map { session.apply($0) }
                let values = CameraState.liveValues(session)
                let controls = Catalog.all.compactMap { spec -> LiveControl? in
                    guard var c = session.controls[spec.id] else { return nil }
                    if let v = values[spec.id] { c.value = v }
                    return c
                }
                fresh.append((usb, session, controls, report))
            }
            let present = Set(found.map(\.camera.registryID))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    var list = self.cameras.filter { present.contains($0.usb.registryID) }
                    for (usb, session, controls, _) in fresh {
                        let state = CameraState(usb: usb, session: session, controls: controls)
                        list.append(state)
                        if self.store.camera(usb.key) == nil { self.store.update(usb.key, name: usb.name) { _ in } }
                    }
                    self.cameras = list.sorted { ($0.usb.name, $0.usb.locationID) < ($1.usb.name, $1.usb.locationID) }
                    self.scanned = true
                    self.scanning = false
                    if self.rescanAgain { self.rescanAgain = false; self.rescan() }
                }
            }
        }
    }

    /// Opening the panel with nothing listed looks again, in case a notification was missed.
    func rescanIfEmpty() { if cameras.isEmpty { rescan() } }

    // MARK: Reapplying

    private func reapply(_ camera: CameraState) {
        let values = settings(camera).controlValues
        camera.apply(values)
    }

    func reapplyAll() { cameras.forEach(reapply) }

    /// An app just started streaming from these cameras. The driver and the app often set controls as the stream
    /// starts, so saved settings go on shortly after, and once more a little later.
    private func camerasStarted(_ uids: Set<String>) {
        let hit = cameras.filter { uids.contains($0.usb.captureUniqueID) }
        guard !hit.isEmpty else { return }
        for delay in [0.8, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for c in hit where self.cameras.contains(where: { $0 === c }) { self.reapply(c) }
                }
            }
        }
    }

    private func holdTick() {
        for c in cameras where settings(c).hold { c.enforce(settings(c).controlValues) }
    }

    /// While the panel is open, values refresh every second so auto modes and other apps' changes show.
    func panelVisible(_ visible: Bool) {
        liveTimer?.invalidate()
        liveTimer = nil
        guard visible else { return }
        selected?.refresh()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.selected?.refresh() }
        }
    }

    // MARK: Your changes

    func set(_ camera: CameraState, _ id: ControlID, _ value: Int) {
        guard let live = camera.control(id), camera.isEditable(id) else { return }
        let v = live.spec.kind == .range ? live.range.clamp(value) : value
        guard v != live.value else { return } // a slider drag repeats values
        camera.setLocal(id, v, edited: true)
        store.update(camera.key, name: camera.usb.name) {
            var values = $0.controlValues
            values[id] = v
            // A manual value only holds with its auto mode off, so that is saved with it.
            if let auto = live.spec.dependsOn, camera.control(auto) != nil { values[auto] = 0 }
            $0.controlValues = values
            $0.activePreset = nil
        }
        camera.clearStrikes()
        let isAuto = live.spec.isAuto
        camera.enqueue(id, v) { if isAuto { camera.refresh() } }
    }

    /// Puts one control back to the camera's default and forgets it.
    func resetControl(_ camera: CameraState, _ id: ControlID) {
        guard let live = camera.control(id) else { return }
        camera.setLocal(id, live.range.def)
        store.update(camera.key, name: camera.usb.name) {
            var values = $0.controlValues
            values[id] = nil
            $0.controlValues = values
            $0.activePreset = nil
        }
        camera.enqueue(id, live.range.def)
    }

    func resetAll(_ camera: CameraState) {
        store.update(camera.key, name: camera.usb.name) {
            $0.values = [:]
            $0.activePreset = nil
        }
        camera.apply(Dictionary(uniqueKeysWithValues: camera.controls.map { ($0.id, $0.range.def) }))
    }

    func setHold(_ camera: CameraState, _ on: Bool) {
        store.update(camera.key, name: camera.usb.name) { $0.hold = on }
        camera.clearStrikes()
        if on { camera.enforce(settings(camera).controlValues) }
    }

    // MARK: Presets

    /// Saves every control's current value, so applying it later gives the same picture.
    @discardableResult
    func savePreset(_ camera: CameraState, name: String) -> Preset? {
        var made: Preset?
        store.update(camera.key, name: camera.usb.name) {
            guard $0.presets.count < Presets.maxPresets else { return }
            let values = Dictionary(uniqueKeysWithValues: camera.controls.map { ($0.id, $0.value) })
            let preset = Preset(name: Presets.uniqueName(name, existing: $0.presets.map(\.name)), values: values)
            $0.presets.append(preset)
            $0.activePreset = preset.id
            $0.controlValues = values
            made = preset
        }
        return made
    }

    func applyPreset(_ camera: CameraState, _ preset: Preset) {
        let values = preset.controlValues
        store.update(camera.key, name: camera.usb.name) {
            $0.controlValues = values
            $0.activePreset = preset.id
        }
        for (id, v) in values { camera.setLocal(id, v) }
        camera.apply(values)
    }

    func renamePreset(_ camera: CameraState, _ preset: Preset, to name: String) {
        store.update(camera.key, name: camera.usb.name) {
            guard let i = $0.presets.firstIndex(where: { $0.id == preset.id }) else { return }
            let others = $0.presets.filter { $0.id != preset.id }.map(\.name)
            $0.presets[i].name = Presets.uniqueName(name, existing: others)
        }
    }

    func deletePreset(_ camera: CameraState, _ preset: Preset) {
        store.update(camera.key, name: camera.usb.name) {
            $0.presets.removeAll { $0.id == preset.id }
            if $0.activePreset == preset.id { $0.activePreset = nil }
        }
    }

    /// The shortcut: next preset on the selected camera.
    func cyclePreset() {
        guard let camera = selected else { flashText("No USB camera"); return }
        let s = settings(camera)
        guard let next = Presets.next(after: s.activePreset, in: s.presets) else { flashText("No presets yet"); return }
        applyPreset(camera, next)
        flashText(next.name)
    }

    private func flashText(_ text: String) {
        flash = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            MainActor.assumeIsolated { if self?.flash == text { self?.flash = nil } }
        }
    }
}

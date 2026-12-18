// Reading and writing a camera's controls through any `ControlIO`: the real USB device in the app, a mock camera
// in the tests. Also the enforcer: the order saved settings are applied in, and the Hold check.
//
// Not thread safe on its own. The app drives each session from one serial queue.

import Foundation

/// The two things Camknob ever asks of a camera: a class GET request and SET_CUR, both on endpoint 0.
protocol ControlIO: AnyObject {
    func get(_ request: UInt8, unit: UInt8, selector: UInt8, length: Int) -> [UInt8]?
    func set(unit: UInt8, selector: UInt8, data: [UInt8]) -> Bool
}

/// A control as the camera reports it right now.
struct LiveControl: Equatable, Sendable, Identifiable {
    let spec: ControlSpec
    var range: ControlRange
    var value: Int
    var choices: [PowerLine] = []

    var id: ControlID { spec.id }
}

struct ApplyReport: Equatable, Sendable {
    var written: [ControlID] = []
    var failed: [ControlID] = []
    var skipped: [ControlID] = []
}

final class ControlSession: @unchecked Sendable {
    let io: ControlIO
    let info: VideoControlInfo
    /// The AE mode used for "auto exposure on" (decided by `probe`).
    private(set) var autoExposureMode: UInt8 = ExposureMode.aperturePriority
    private(set) var controls: [ControlID: LiveControl] = [:]

    init(io: ControlIO, info: VideoControlInfo) {
        self.io = io
        self.info = info
    }

    private func unitID(_ spec: ControlSpec) -> UInt8? { info.unit(spec.unit)?.id }

    private func get(_ request: UInt8, _ spec: ControlSpec, length: Int? = nil) -> [UInt8]? {
        guard let unit = unitID(spec) else { return nil }
        let n = length ?? spec.length
        guard let bytes = io.get(request, unit: unit, selector: spec.selector, length: n), bytes.count >= n else { return nil }
        return bytes
    }

    private func value(_ request: UInt8, _ spec: ControlSpec) -> Int? {
        guard let bytes = get(request, spec) else { return nil }
        return ValueCodec.decode(bytes, offset: spec.offset, length: spec.partLength, signed: spec.signed)
    }

    // MARK: Probe

    /// Asks the camera about every control its descriptor declares and keeps the ones it can both read and set,
    /// with their real ranges. Returned in catalog order.
    @discardableResult
    func probe() -> [LiveControl] {
        var found: [ControlID: LiveControl] = [:]
        for spec in Catalog.declared(in: info) {
            guard let infoByte = get(UVC.getInfo, spec, length: 1)?.first,
                  infoByte & 0x01 != 0, infoByte & 0x02 != 0 else { continue }
            switch spec.kind {
            case .toggle:
                guard let curByte = get(UVC.getCur, spec)?.first else { continue }
                if spec.id == .autoExposure {
                    let supported = get(UVC.getRes, spec)?.first
                    let defMode = get(UVC.getDef, spec)?.first
                    autoExposureMode = ExposureMode.autoMode(supported: supported, defaultMode: defMode)
                    // A camera that can only do manual (or only auto) has nothing to switch.
                    if let s = supported, s != 0, s & ExposureMode.manual == 0 || s == ExposureMode.manual { continue }
                    let def = defMode.map { ExposureMode.isAuto($0) ? 1 : 0 } ?? 1
                    found[spec.id] = LiveControl(spec: spec, range: ControlRange(min: 0, max: 1, step: 1, def: def),
                                                 value: ExposureMode.isAuto(curByte) ? 1 : 0)
                } else {
                    let defByte: UInt8? = get(UVC.getDef, spec)?.first
                    let def: Int = (defByte ?? 0) != 0 ? 1 : 0
                    found[spec.id] = LiveControl(spec: spec, range: ControlRange(min: 0, max: 1, step: 1, def: def),
                                                 value: curByte != 0 ? 1 : 0)
                }
            case .choice:
                guard let cur = value(UVC.getCur, spec) else { continue }
                let choices = PowerLine.choices(min: value(UVC.getMin, spec), max: value(UVC.getMax, spec), current: cur)
                guard choices.count > 1 else { continue }
                let def = value(UVC.getDef, spec) ?? cur
                found[spec.id] = LiveControl(spec: spec, range: ControlRange(min: choices.first!.rawValue, max: choices.last!.rawValue,
                                                                             step: 1, def: def),
                                             value: cur, choices: choices)
            case .range:
                guard let cur = value(UVC.getCur, spec), let lo = value(UVC.getMin, spec), let hi = value(UVC.getMax, spec),
                      lo != hi else { continue }
                let range = ControlRange(min: lo, max: hi, step: value(UVC.getRes, spec) ?? 1, def: value(UVC.getDef, spec) ?? cur)
                found[spec.id] = LiveControl(spec: spec, range: range, value: cur)
            }
        }
        // A manual value with no way to turn its auto mode off can't be changed either way that matters, but it
        // is still shown: some cameras accept it while auto is on.
        controls = found
        return Catalog.all.compactMap { found[$0.id] }
    }

    // MARK: Read and write

    /// The control's current value from the camera, in the same terms `probe` uses.
    func read(_ id: ControlID) -> Int? {
        guard let live = controls[id] else { return nil }
        let spec = live.spec
        if spec.id == .autoExposure {
            guard let b = get(UVC.getCur, spec)?.first else { return nil }
            return ExposureMode.isAuto(b) ? 1 : 0
        }
        if spec.kind == .toggle {
            guard let b = get(UVC.getCur, spec)?.first else { return nil }
            return b != 0 ? 1 : 0
        }
        return value(UVC.getCur, spec)
    }

    /// Sets one control. Ranges are clamped and snapped first, choices must be ones the camera allows.
    /// Returns the value sent, or nil when the camera refused it (or it isn't available).
    @discardableResult
    func write(_ id: ControlID, _ requested: Int) -> Int? {
        guard let live = controls[id], let unit = unitID(live.spec) else { return nil }
        let spec = live.spec
        let value: Int
        var data: [UInt8]
        switch spec.kind {
        case .toggle:
            value = requested != 0 ? 1 : 0
            data = spec.id == .autoExposure ? [value == 1 ? autoExposureMode : ExposureMode.manual] : [UInt8(value)]
        case .choice:
            guard live.choices.contains(where: { $0.rawValue == requested }) else { return nil }
            value = requested
            data = ValueCodec.encode(value, length: spec.length)
        case .range:
            value = live.range.clamp(requested)
            if spec.length == spec.partLength {
                data = ValueCodec.encode(value, length: spec.length)
            } else {
                // Pan and tilt share one control: keep the other half as the camera has it.
                guard var whole = get(UVC.getCur, spec) else { return nil }
                whole.replaceSubrange(spec.offset ..< spec.offset + spec.partLength, with: ValueCodec.encode(value, length: spec.partLength))
                data = Array(whole.prefix(spec.length))
            }
        }
        guard io.set(unit: unit, selector: spec.selector, data: data) else { return nil }
        controls[id]?.value = value
        return value
    }

    /// Pan and tilt in one SET_CUR.
    private func writePanTilt(pan: Int?, tilt: Int?) -> Bool {
        let spec = Catalog.spec(.pan)
        guard let unit = unitID(spec) else { return false }
        // A half not being set keeps the camera's own current value (even when that half isn't offered).
        let raw = get(UVC.getCur, spec)
        let curPan = raw.flatMap { ValueCodec.decode($0, offset: 0, length: 4, signed: true) }
        let curTilt = raw.flatMap { ValueCodec.decode($0, offset: 4, length: 4, signed: true) }
        guard let p = pan.map({ controls[.pan]?.range.clamp($0) ?? $0 }) ?? curPan,
              let t = tilt.map({ controls[.tilt]?.range.clamp($0) ?? $0 }) ?? curTilt else { return false }
        guard io.set(unit: unit, selector: spec.selector, data: ValueCodec.encode(p, length: 4) + ValueCodec.encode(t, length: 4)) else { return false }
        controls[.pan]?.value = p
        controls[.tilt]?.value = t
        return true
    }

    // MARK: Enforcer

    /// The order saved values are applied in: auto modes first, then everything else, so manual values land
    /// after their auto mode is off. Manual values whose auto mode ends up on are skipped (the camera would
    /// refuse them). Pure, so it's tested on its own.
    static func plan(_ values: [ControlID: Int], available: Set<ControlID>, deviceAuto: [ControlID: Int] = [:]) -> (order: [ControlID], skipped: [ControlID]) {
        var order: [ControlID] = []
        var skipped: [ControlID] = []
        let autos = Catalog.all.filter { $0.isAuto }.map(\.id)
        for id in autos where values[id] != nil && available.contains(id) { order.append(id) }
        for spec in Catalog.all where !spec.isAuto {
            guard values[spec.id] != nil, available.contains(spec.id) else { continue }
            if let auto = spec.dependsOn, available.contains(auto) {
                let autoOn = (values[auto] ?? deviceAuto[auto] ?? 0) != 0
                if autoOn { skipped.append(spec.id); continue }
            }
            order.append(spec.id)
        }
        return (order, skipped)
    }

    /// Applies saved values in plan order.
    @discardableResult
    func apply(_ values: [ControlID: Int]) -> ApplyReport {
        var deviceAuto: [ControlID: Int] = [:]
        for id in [ControlID.autoExposure, .autoWhiteBalance, .autoFocus] where values[id] == nil && controls[id] != nil {
            deviceAuto[id] = read(id) ?? controls[id]?.value
        }
        let (order, skipped) = Self.plan(values, available: Set(controls.keys), deviceAuto: deviceAuto)
        var report = ApplyReport(skipped: skipped)
        var panTiltDone = false
        for id in order {
            if id == .pan || id == .tilt {
                if panTiltDone { continue }
                panTiltDone = true
                let ok = writePanTilt(pan: order.contains(.pan) ? values[.pan] : nil, tilt: order.contains(.tilt) ? values[.tilt] : nil)
                for part in [ControlID.pan, .tilt] where order.contains(part) {
                    if ok { report.written.append(part) } else { report.failed.append(part) }
                }
                continue
            }
            if write(id, values[id]!) != nil { report.written.append(id) } else { report.failed.append(id) }
        }
        return report
    }

    /// Hold: the saved controls the camera no longer has as saved. Manual values under an auto mode that is on are
    /// left alone.
    func drifted(_ values: [ControlID: Int]) -> [ControlID] {
        var out: [ControlID] = []
        for (id, want) in values {
            guard let live = controls[id], let now = read(id) else { continue }
            if let auto = live.spec.dependsOn, controls[auto] != nil, (values[auto] ?? read(auto) ?? 0) != 0 { continue }
            let expected: Int
            switch live.spec.kind {
            case .toggle: expected = want != 0 ? 1 : 0
            case .choice: expected = want
            case .range: expected = live.range.clamp(want)
            }
            if now != expected { out.append(id) }
        }
        return Catalog.all.map(\.id).filter(out.contains)
    }

    /// Hold: the values to rewrite for these drifted controls, with the auto modes they depend on.
    static func repair(_ drift: [ControlID], from values: [ControlID: Int]) -> [ControlID: Int] {
        var out: [ControlID: Int] = [:]
        for id in drift {
            out[id] = values[id]
            if let auto = Catalog.spec(id).dependsOn, let v = values[auto] { out[auto] = v }
        }
        return out
    }

    /// Every control's default, for Reset to Defaults.
    var defaults: [ControlID: Int] {
        controls.mapValues { $0.range.def }
    }
}

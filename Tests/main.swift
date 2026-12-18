// Unit tests for the pure core: descriptor parsing (byte fixtures), value codec and clamping, the control session
// and enforcer against a mock camera, the settings store, presets and the update check. Run with ./build.sh test.

import CryptoKit
import Foundation

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("FAIL line \(line): \(message)")
    }
}

// MARK: - Mock camera

/// A UVC camera in memory. Behaves like real ones where it matters: GET_INFO, ranges, little-endian values,
/// STALL (nil / false) on unknown controls, and manual values refused while their auto mode is on.
final class MockCamera: ControlIO {
    struct Control {
        var length: Int
        var cur: [UInt8]
        var min: [UInt8]?
        var max: [UInt8]?
        var res: [UInt8]?
        var def: [UInt8]?
        var info: UInt8 = 0x03
    }

    var controls: [String: Control] = [:]
    var log: [String] = []
    var failSets = false
    var getCount = 0

    static func key(_ unit: UInt8, _ selector: UInt8) -> String { "\(unit):\(selector)" }

    func add(_ unit: UInt8, _ selector: UInt8, length: Int, cur: Int, min: Int? = nil, max: Int? = nil, res: Int? = 1, def: Int? = nil, info: UInt8 = 0x03) {
        let e = { (v: Int?) in v.map { ValueCodec.encode($0, length: length) } }
        controls[Self.key(unit, selector)] = Control(length: length, cur: ValueCodec.encode(cur, length: length), min: e(min), max: e(max),
                                                     res: e(res), def: e(def), info: info)
    }

    func cur(_ unit: UInt8, _ selector: UInt8) -> Int? {
        guard let c = controls[Self.key(unit, selector)] else { return nil }
        return ValueCodec.decode(c.cur, length: Swift.min(c.length, 4), signed: false)
    }

    func get(_ request: UInt8, unit: UInt8, selector: UInt8, length: Int) -> [UInt8]? {
        getCount += 1
        guard let c = controls[Self.key(unit, selector)] else { return nil }
        switch request {
        case UVC.getInfo: return [c.info]
        case UVC.getCur: return c.cur
        case UVC.getMin: return c.min
        case UVC.getMax: return c.max
        case UVC.getRes: return c.res
        case UVC.getDef: return c.def
        default: return nil
        }
    }

    func set(unit: UInt8, selector: UInt8, data: [UInt8]) -> Bool {
        let k = Self.key(unit, selector)
        guard !failSets, var c = controls[k], data.count == c.length else { return false }
        // Manual values are refused while auto is on (CT unit 1, PU unit 3 in these mocks).
        if unit == 1, selector == 0x04, cur(1, 0x02) != Int(ExposureMode.manual) { return false }
        if unit == 1, selector == 0x06, cur(1, 0x08) == 1 { return false }
        if unit == 3, selector == 0x0A, cur(3, 0x0B) == 1 { return false }
        c.cur = data
        controls[k] = c
        log.append("\(unit):\(String(format: "%02x", selector))=\(data.map { String(format: "%02x", $0) }.joined())")
        return true
    }
}

/// A mock shaped like the C920 (values read from the real camera).
func c920Mock() -> MockCamera {
    let m = MockCamera()
    // Camera terminal, unit 1
    m.add(1, 0x02, length: 1, cur: 8, res: 0x09, def: 8)                       // AE mode: aperture priority, manual|aperture allowed
    m.add(1, 0x03, length: 1, cur: 1, def: 0)                                 // AE priority
    m.add(1, 0x04, length: 4, cur: 333, min: 3, max: 2047, res: 1, def: 250)  // exposure
    m.add(1, 0x06, length: 2, cur: 0, min: 0, max: 250, res: 5, def: 0)       // focus
    m.add(1, 0x08, length: 1, cur: 1, def: 1)                                 // autofocus
    m.add(1, 0x0B, length: 2, cur: 100, min: 100, max: 500, res: 1, def: 100) // zoom
    // pan/tilt: 8 bytes, signed arc-seconds
    m.controls[MockCamera.key(1, 0x0D)] = MockCamera.Control(
        length: 8, cur: ValueCodec.encode(0, length: 4) + ValueCodec.encode(0, length: 4),
        min: ValueCodec.encode(-36000, length: 4) + ValueCodec.encode(-36000, length: 4),
        max: ValueCodec.encode(36000, length: 4) + ValueCodec.encode(36000, length: 4),
        res: ValueCodec.encode(3600, length: 4) + ValueCodec.encode(3600, length: 4),
        def: ValueCodec.encode(0, length: 4) + ValueCodec.encode(0, length: 4))
    // Processing unit, unit 3
    m.add(3, 0x02, length: 2, cur: 128, min: 0, max: 255, res: 1, def: 128)   // brightness
    m.add(3, 0x03, length: 2, cur: 128, min: 0, max: 255, res: 1, def: 128)   // contrast
    m.add(3, 0x07, length: 2, cur: 128, min: 0, max: 255, res: 1, def: 128)   // saturation
    m.add(3, 0x08, length: 2, cur: 128, min: 0, max: 255, res: 1, def: 128)   // sharpness
    m.add(3, 0x0A, length: 2, cur: 4350, min: 2000, max: 6500, res: 1, def: 4000) // WB temperature
    m.add(3, 0x0B, length: 1, cur: 1, def: 1)                                 // auto WB
    m.add(3, 0x01, length: 2, cur: 0, min: 0, max: 1, res: 1, def: 0)         // backlight
    m.add(3, 0x04, length: 2, cur: 0, min: 0, max: 255, res: 1, def: 0)       // gain
    m.add(3, 0x05, length: 1, cur: 2, min: 0, max: 2, def: 2)                 // power line
    return m
}

func c920Info() -> VideoControlInfo { DescriptorParser.videoControls(in: bytes(c920ConfigHex))[0] }

// MARK: - Descriptor parsing

do {
    let config = bytes(c920ConfigHex)
    check(config.count == 3392, "fixture is the whole C920 configuration descriptor (\(config.count))")
    let vcs = DescriptorParser.videoControls(in: config)
    check(vcs.count == 1, "C920 has one VideoControl interface")
    let vc = vcs[0]
    check(vc.interfaceNumber == 0, "VC interface 0")
    check(vc.uvcVersion == 0x0100, "UVC 1.0")
    check(vc.cameraTerminal == UnitInfo(id: 1, controls: [0x2E, 0x0A, 0x02]), "camera terminal id 1, bmControls 2e 0a 02")
    check(vc.processingUnit == UnitInfo(id: 3, controls: [0x5B, 0x17]), "processing unit id 3, bmControls 5b 17")
    let declared = Set(Catalog.declared(in: vc).map(\.id))
    let expected: Set<ControlID> = [.autoExposure, .lowLight, .exposure, .focus, .zoom, .pan, .tilt, .autoFocus,
                                    .brightness, .contrast, .saturation, .sharpness, .whiteBalance, .backlight, .gain,
                                    .powerLine, .autoWhiteBalance]
    check(declared == expected, "C920 declares the expected controls: \(declared.symmetricDifference(expected))")

    // Truncated: cut in the middle of the processing unit descriptor. No crash, PU not reported.
    let cut = Array(config.prefix(62))
    let truncated = DescriptorParser.videoControls(in: cut)
    check(truncated.count == 1 && truncated[0].cameraTerminal != nil && truncated[0].processingUnit == nil, "truncated descriptor: CT only")

    // Garbage: zero lengths and lengths past the end stop the walk.
    check(DescriptorParser.videoControls(in: [0, 0, 0, 0]).isEmpty, "zero-length descriptor")
    check(DescriptorParser.videoControls(in: [9, 4, 0, 0, 1, 0x0E, 1, 0]).isEmpty, "length past the end")
    check(DescriptorParser.videoControls(in: []).isEmpty, "empty")

    // A camera terminal with bControlSize larger than its descriptor is ignored.
    let bad: [UInt8] = [9, 4, 0, 0, 1, 0x0E, 1, 0, 0,
                        15, 0x24, 2, 1, 0x01, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 9]
    let badVC = DescriptorParser.videoControls(in: bad)
    check(badVC.count == 1 && badVC[0].cameraTerminal == nil, "oversized bControlSize ignored")

    // A non-camera input terminal (e.g. composite) is ignored.
    let composite: [UInt8] = [9, 4, 0, 0, 1, 0x0E, 1, 0, 0,
                              18, 0x24, 2, 1, 0x01, 0x04, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0xFF, 0xFF, 0xFF]
    check(DescriptorParser.videoControls(in: composite)[0].cameraTerminal == nil, "composite terminal is not a camera")

    // Two cameras in one device (two VC interfaces) both come back.
    let two: [UInt8] = [9, 4, 0, 0, 1, 0x0E, 1, 0, 0,
                        11, 0x24, 5, 3, 1, 0, 0, 2, 0x01, 0x00, 0,
                        9, 4, 2, 0, 1, 0x0E, 1, 0, 0,
                        11, 0x24, 5, 7, 1, 0, 0, 2, 0x02, 0x00, 0]
    let both = DescriptorParser.videoControls(in: two)
    check(both.count == 2 && both[1].interfaceNumber == 2 && both[1].processingUnit?.id == 7, "two VC interfaces")

    check(UnitInfo(id: 1, controls: [0x00, 0x00, 0x02]).has(bit: 17), "bit 17 is in byte 2")
    check(!UnitInfo(id: 1, controls: [0xFF]).has(bit: 8), "bits past bControlSize are off")
    check(!UnitInfo(id: 1, controls: [0xFF]).has(bit: -1), "negative bit")
}

// MARK: - Codec and clamping

do {
    check(ValueCodec.decode([0x4D, 0x01, 0, 0], length: 4, signed: false) == 333, "exposure 333")
    check(ValueCodec.decode([0xFE, 0x10], length: 2, signed: false) == 4350, "WB 4350")
    check(ValueCodec.decode([0xFF, 0xFF], length: 2, signed: true) == -1, "signed -1")
    check(ValueCodec.decode([0xFF, 0xFF], length: 2, signed: false) == 65535, "unsigned 65535")
    check(ValueCodec.decode([0x60, 0x73, 0xFF, 0xFF], length: 4, signed: true) == -36000, "pan -36000")
    check(ValueCodec.decode([0, 0, 0, 0, 0x60, 0x73, 0xFF, 0xFF], offset: 4, length: 4, signed: true) == -36000, "tilt at offset 4")
    check(ValueCodec.decode([1], length: 2, signed: false) == nil, "short buffer")
    check(ValueCodec.decode([1, 2, 3, 4, 5], length: 5, signed: false) == nil, "length over 4")
    check(ValueCodec.encode(-36000, length: 4) == [0x60, 0x73, 0xFF, 0xFF], "encode negative")
    check(ValueCodec.encode(4350, length: 2) == [0xFE, 0x10], "encode 4350")
    for v in [-32768, -1, 0, 1, 255, 32767] {
        check(ValueCodec.decode(ValueCodec.encode(v, length: 2), length: 2, signed: true) == v, "round trip \(v)")
    }

    let focus = ControlRange(min: 0, max: 250, step: 5, def: 0)
    check(focus.clamp(-10) == 0, "below min")
    check(focus.clamp(999) == 250, "above max")
    check(focus.clamp(12) == 10 && focus.clamp(13) == 15, "snap to step 5")
    let odd = ControlRange(min: 1, max: 10, step: 4, def: 1) // steps 1, 5, 9
    check(odd.clamp(10) == 9, "snap never passes max")
    check(odd.clamp(3) == 1 || odd.clamp(3) == 5, "snap between")
    let swapped = ControlRange(min: 10, max: 0, step: 0, def: 5)
    check(swapped.min == 0 && swapped.max == 10 && swapped.step == 1, "swapped min/max and zero step fixed")
    let pan = ControlRange(min: -36000, max: 36000, step: 3600, def: 0)
    check(pan.clamp(-5000) == -3600 && pan.clamp(5500) == 7200, "negative range snaps")

    check(ExposureMode.autoMode(supported: 0x09, defaultMode: 8) == 8, "C920: aperture priority")
    check(ExposureMode.autoMode(supported: 0x03, defaultMode: 1) == 2, "auto when aperture priority missing")
    check(ExposureMode.autoMode(supported: nil, defaultMode: 2) == 2, "default mode when GET_RES fails")
    check(ExposureMode.autoMode(supported: nil, defaultMode: 1) == 8, "fallback aperture priority")

    check(PowerLine.choices(min: 0, max: 2, current: 2) == [.off, .hz50, .hz60], "C920 power line choices")
    check(PowerLine.choices(min: nil, max: nil, current: 3) == [.hz50, .hz60, .auto], "no range: 50/60 plus current")
    check(PowerLine.choices(min: 0, max: 9, current: 1) == [.hz50, .hz60], "nonsense range ignored")

    check(UVC.captureUniqueID(locationID: 0x0114_0000, vendorID: 0x046D, productID: 0x082D) == "0x1140000046d082d", "AVFoundation unique ID")
    check(UVC.wIndex(unit: 3, interface: 0) == 0x0300 && UVC.wValue(selector: 0x0A) == 0x0A00, "wIndex/wValue")

    check(Display.text(.whiteBalance, 5000, range: .toggle) == "5000 K", "Kelvin")
    check(Display.text(.exposure, 166, range: .toggle) == "1/60 s", "exposure 1/60")
    check(Display.text(.pan, -36000, range: .toggle) == "-10°", "pan degrees")
    check(Display.text(.brightness, 128, range: ControlRange(min: 0, max: 255, step: 1, def: 128)) == "50%", "percent")
}

do {
    // Writes go in catalog order, so every auto toggle must come before the value it unlocks.
    let order = Catalog.all.map(\.id)
    for spec in Catalog.all { if let dep = spec.dependsOn { check(order.firstIndex(of: dep)! < order.firstIndex(of: spec.id)!, "\(dep) before \(spec.id)") } }
    check(Set(order).count == order.count && order.count == ControlID.allCases.count, "catalog covers every control once")
    check(Display.text(.zoom, 150, range: ControlRange(min: 100, max: 500, step: 1, def: 100)) == "1.5×", "zoom factor")
}

// MARK: - Control session against the mock

do {
    let cam = c920Mock()
    let s = ControlSession(io: cam, info: c920Info())
    let controls = s.probe()
    let ids = controls.map(\.id)
    check(ids == Catalog.all.map(\.id).filter(Set(ids).contains), "probe returns catalog order")
    check(ids.count == 17, "all 17 C920 controls found (\(ids.count))")
    check(s.autoExposureMode == 8, "auto exposure mode from GET_RES")
    let byID = Dictionary(uniqueKeysWithValues: controls.map { ($0.id, $0) })
    check(byID[.autoExposure]?.value == 1, "AE on")
    check(byID[.whiteBalance]?.range == ControlRange(min: 2000, max: 6500, step: 1, def: 4000), "WB range")
    check(byID[.focus]?.range.step == 5, "focus step")
    check(byID[.pan]?.range.min == -36000 && byID[.tilt]?.range.max == 36000, "pan/tilt ranges")
    check(byID[.powerLine]?.choices == [.off, .hz50, .hz60], "power line choices")

    // GET_INFO says not settable: hidden.
    cam.controls[MockCamera.key(3, 0x08)]?.info = 0x01
    // Zoom with min == max: hidden.
    cam.add(1, 0x0B, length: 2, cur: 100, min: 100, max: 100)
    // Contrast missing entirely (STALL): hidden.
    cam.controls[MockCamera.key(3, 0x03)] = nil
    let fewer = Set(ControlSession(io: cam, info: c920Info()).probe().map(\.id))
    check(!fewer.contains(.sharpness) && !fewer.contains(.zoom) && !fewer.contains(.contrast) && fewer.contains(.brightness),
          "unsettable, fixed and stalled controls are hidden")
}

do {
    let cam = c920Mock()
    let s = ControlSession(io: cam, info: c920Info())
    s.probe()
    check(s.write(.brightness, 300) == 255, "write clamps to max")
    check(cam.cur(3, 0x02) == 255, "camera got 255")
    check(s.write(.focus, 42) == nil, "focus refused while autofocus on")
    check(s.write(.autoFocus, 0) == 0 && s.write(.focus, 42) == 40, "autofocus off, then focus snaps to 40")
    check(s.write(.autoExposure, 0) == 0 && cam.cur(1, 0x02) == 1, "AE off writes manual mode 1")
    check(s.write(.autoExposure, 1) == 1 && cam.cur(1, 0x02) == 8, "AE on writes aperture priority 8")
    check(s.write(.powerLine, 1) == 1 && s.write(.powerLine, 3) == nil, "power line: allowed choice only")
    check(s.write(.pan, 7300) == 7200, "pan snapped")
    _ = s.write(.tilt, -3600)
    check(s.read(.pan) == 7200 && s.read(.tilt) == -3600, "pan kept when tilt written")
    check(s.write(.lowLight, 5) == 1, "toggle normalizes to 1")
}

do {
    // Enforcer: order and skipping.
    let all = Set(ControlID.allCases)
    let plan = ControlSession.plan([.exposure: 100, .autoExposure: 0, .brightness: 10, .focus: 20], available: all,
                                   deviceAuto: [.autoFocus: 1])
    check(plan.order.first == .autoExposure, "auto mode first")
    check(plan.order.firstIndex(of: .exposure)! > plan.order.firstIndex(of: .autoExposure)!, "exposure after AE off")
    check(plan.skipped == [.focus], "focus skipped while the camera's autofocus is on")
    let plan2 = ControlSession.plan([.whiteBalance: 5000, .autoWhiteBalance: 1], available: all)
    check(plan2.skipped == [.whiteBalance] && plan2.order == [.autoWhiteBalance], "WB skipped when saved auto WB is on")
    let plan3 = ControlSession.plan([.zoom: 200, .brightness: 5], available: [.brightness])
    check(plan3.order == [.brightness] && plan3.skipped.isEmpty, "unavailable controls dropped")

    let cam = c920Mock()
    let s = ControlSession(io: cam, info: c920Info())
    s.probe()
    let saved: [ControlID: Int] = [.exposure: 166, .autoExposure: 0, .whiteBalance: 5000, .autoWhiteBalance: 0,
                                   .pan: 3600, .tilt: -7200, .brightness: 140, .powerLine: 1]
    let report = s.apply(saved)
    check(report.failed.isEmpty, "apply: nothing failed \(report.failed)")
    check(Set(report.written) == Set(saved.keys), "apply: all written")
    check(cam.cur(1, 0x04) == 166 && cam.cur(3, 0x0A) == 5000 && cam.cur(3, 0x02) == 140, "values on the camera")
    check(s.read(.pan) == 3600 && s.read(.tilt) == -7200, "pan/tilt applied")
    check(cam.log.filter { $0.hasPrefix("1:0d") }.count == 1, "pan and tilt in one write")
    let aeIndex = cam.log.firstIndex { $0.hasPrefix("1:02") }!, expIndex = cam.log.firstIndex { $0.hasPrefix("1:04") }!
    check(aeIndex < expIndex, "AE mode written before exposure")

    // Hold: nothing drifted, then another app changes things.
    check(s.drifted(saved).isEmpty, "no drift right after apply")
    cam.add(3, 0x0B, length: 1, cur: 1, def: 1)  // auto WB back on
    cam.add(3, 0x02, length: 2, cur: 128, min: 0, max: 255, res: 1, def: 128)
    let drift = s.drifted(saved)
    check(drift.contains(.autoWhiteBalance) && drift.contains(.brightness), "drift found: \(drift)")
    check(!drift.contains(.whiteBalance), "manual WB not judged while auto WB is on")
    s.apply(saved)
    check(s.drifted(saved).isEmpty && cam.cur(3, 0x0A) == 5000, "reapplied")
    // Hold rewrites only what drifted, with the auto mode it depends on.
    let fix = ControlSession.repair([.whiteBalance, .brightness], from: saved)
    check(fix == [.whiteBalance: 5000, .autoWhiteBalance: 0, .brightness: 140], "repair set: \(fix)")
    // Pan alone keeps the camera's tilt.
    s.write(.pan, 7200)
    check(s.read(.pan) == 7200 && s.read(.tilt) == -7200, "pan write keeps tilt")

    // Unplugged mid-apply: failures reported, no crash.
    cam.failSets = true
    let failed = s.apply([.brightness: 1, .pan: 0])
    check(failed.written.isEmpty && Set(failed.failed) == [.brightness, .pan], "failures reported")

    // Reset to defaults.
    cam.failSets = false
    let s2 = ControlSession(io: cam, info: c920Info())
    s2.probe()
    s2.apply(s2.defaults)
    check(cam.cur(3, 0x02) == 128 && cam.cur(1, 0x02) == 8 && cam.cur(3, 0x0B) == 1 && cam.cur(1, 0x08) == 1, "defaults restored")
}

// MARK: - Store and presets

do {
    check(CameraKey(vendorID: 0x046D, productID: 0x082D, serial: "AE431E9F", locationID: 0x0114_0000).raw == "046d:082d:AE431E9F", "key with serial")
    check(CameraKey(vendorID: 0x046D, productID: 0x082D, serial: "  ", locationID: 0x0114_0000).raw == "046d:082d:loc-01140000", "key without serial")
    check(CameraKey(vendorID: 1, productID: 2, serial: "a/b:c\u{0}d", locationID: 0).raw == "0001:0002:abcd", "serial sanitized")

    var cs = CameraSettings(name: "C920")
    cs.controlValues = [.brightness: 140, .autoFocus: 0]
    check(cs.values == ["brightness": 140, "autoFocus": 0], "values stored by name")
    check(Preset.decode(["brightness": 1, "nonsense": 2]) == [.brightness: 1], "unknown controls ignored")

    let names = ["Bright", "Bright 2"]
    check(Presets.uniqueName("Bright", existing: names) == "Bright 3", "unique name")
    check(Presets.uniqueName("  ", existing: []) == "Preset", "empty name")
    check(Presets.cleanName(String(repeating: "x", count: 100)).count == Presets.maxNameLength, "name length capped")
    check(Presets.cleanName("a\nb") == "a b", "newlines removed")
    let p1 = Preset(name: "A", values: [:]), p2 = Preset(name: "B", values: [:])
    check(Presets.next(after: nil, in: [p1, p2])?.id == p1.id, "cycle starts at first")
    check(Presets.next(after: p2.id, in: [p1, p2])?.id == p1.id, "cycle wraps")
    check(Presets.next(after: UUID(), in: [p1, p2])?.id == p1.id, "unknown active starts at first")
    check(Presets.next(after: nil, in: []) == nil, "no presets")

    // Older or partial files still load.
    let partial = #"{"app":{"onboarded":true},"cameras":{"046d:082d:X":{"name":"C920","values":{"zoom":200}}}}"#
    if let f = try? JSONDecoder.camknob.decode(SettingsFile.self, from: Data(partial.utf8)) {
        check(f.app.onboarded && f.app.autoCheckUpdates && !f.app.hotkeyEnabled, "missing app keys default")
        check(f.cameras["046d:082d:X"]?.controlValues == [.zoom: 200] && f.cameras["046d:082d:X"]?.hold == false, "camera loaded")
    } else {
        check(false, "partial file decodes")
    }
    var file = SettingsFile()
    file.cameras["k"] = cs
    let round = try! JSONDecoder.camknob.decode(SettingsFile.self, from: JSONEncoder.camknob.encode(file))
    check(round == file, "settings round trip")
}

MainActor.assumeIsolated {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("camknob-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = Store(folder: dir)
    let key = CameraKey(raw: "046d:082d:AE431E9F")
    store.update(key, name: "C920") { $0.controlValues = [.zoom: 150]; $0.hold = true }
    store.save()
    let attrs = try? FileManager.default.attributesOfItem(atPath: store.url.path)
    check((attrs?[.posixPermissions] as? Int) == 0o600, "settings file is 0600")
    let again = Store(folder: dir)
    check(again.camera(key)?.controlValues == [.zoom: 150] && again.camera(key)?.hold == true, "store persists")
    try? Data("not json".utf8).write(to: store.url)
    let broken = Store(folder: dir)
    check(broken.fileError != nil && broken.file.cameras.isEmpty, "unreadable file: fresh start with a note")
    let kept = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.contains { $0.hasPrefix("settings-unreadable-") } ?? false
    check(kept, "unreadable file kept aside")
}

// MARK: - Camera keys

do {
    typealias C = CameraKey.Candidate
    let two = CameraKey.unique([C(vendorID: 0x046d, productID: 0x082d, serial: "SAME", locationID: 0x0114_0000, interface: 0),
                                C(vendorID: 0x046d, productID: 0x082d, serial: "SAME", locationID: 0x0115_0000, interface: 0)])
    check(two.map(\.raw) == ["046d:082d:loc-01140000", "046d:082d:loc-01150000"], "shared serial falls back to location: \(two)")
    let multi = CameraKey.unique([C(vendorID: 1, productID: 2, serial: "S", locationID: 5, interface: 0),
                                  C(vendorID: 1, productID: 2, serial: "S", locationID: 5, interface: 2)])
    check(Set(multi.map(\.raw)).count == 2 && multi[1].raw.hasSuffix(":if2"), "two functions of one device: \(multi)")
    let one = CameraKey.unique([C(vendorID: 0x046d, productID: 0x082d, serial: "AE431E9F", locationID: 1, interface: 0)])
    check(one[0].raw == "046d:082d:AE431E9F", "normal key unchanged")
}

// MARK: - Update check

do {
    check(Version("1.2.3")! > Version("1.2.2")! && Version("v2.0.0")! > Version("1.9.9")!, "version order")
    check(Version("1.2") == nil && Version("1.2.3.4") == nil && Version("1.x.3") == nil, "bad versions")
    func release(tag: String, assets: [String], base: String = "https://github.com/runtuck/camknob/releases/download/") -> Data {
        let list = assets.map { #"{"name":"\#($0)","browser_download_url":"\#(base)\#(tag)/\#($0)"}"# }.joined(separator: ",")
        return Data(#"{"tag_name":"\#(tag)","draft":false,"prerelease":false,"html_url":"https://github.com/runtuck/camknob/releases/tag/\#(tag)","assets":[\#(list)]}"#.utf8)
    }
    let names = ["Camknob-1.1.0.zip", "Camknob-1.1.0.zip.sha256", "Camknob-1.1.0.zip.sig"]
    check(ReleaseCheck.parse(release(tag: "v1.1.0", assets: names))?.version == Version("1.1.0"), "parse release")
    check(ReleaseCheck.parse(release(tag: "v1.1.0", assets: Array(names.prefix(2)))) == nil, "missing signature refused")
    check(ReleaseCheck.parse(release(tag: "v1.1.0", assets: names, base: "https://evil.example/")) == nil, "foreign download refused")
    check(ReleaseCheck.isAllowedRedirect(URL(string: "https://objects.githubusercontent.com/x")) &&
          !ReleaseCheck.isAllowedRedirect(URL(string: "http://github.com/x")) &&
          !ReleaseCheck.isAllowedRedirect(URL(string: "https://example.com/x")), "redirect hosts")
    let hash = String(repeating: "a", count: 64)
    check(ReleaseCheck.checksum(from: "\(hash)  Camknob-1.1.0.zip\n", fileName: "Camknob-1.1.0.zip") == hash, "checksum line")
    check(ReleaseCheck.checksum(from: "\(hash)  Other.zip", fileName: "Camknob-1.1.0.zip") == nil, "checksum name must match")
    let key = Curve25519.Signing.PrivateKey()
    let sig = try! key.signature(for: ReleaseCheck.signedMessage(fileName: "Camknob-1.1.0.zip", sha256: hash)).base64EncodedString()
    let pub = key.publicKey.rawRepresentation.base64EncodedString()
    check(ReleaseCheck.verifySignature(sig, fileName: "Camknob-1.1.0.zip", sha256: hash, publicKey: pub), "signature ok")
    check(!ReleaseCheck.verifySignature(sig, fileName: "Camknob-1.1.1.zip", sha256: hash, publicKey: pub), "signature bound to name")
    check(!ReleaseCheck.verifySignature(sig, fileName: "Camknob-1.1.0.zip", sha256: hash), "wrong key refused")
    let now = Date()
    check(ReleaseCheck.isDue(lastCheck: nil, now: now) && !ReleaseCheck.isDue(lastCheck: now.addingTimeInterval(-60), now: now) &&
          ReleaseCheck.isDue(lastCheck: now.addingTimeInterval(-90_000), now: now), "daily check")
}

print("\(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)

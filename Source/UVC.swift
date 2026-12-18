// The pure core of Camknob: UVC constants, the configuration-descriptor parser, the catalog of controls Camknob
// offers, value encoding and clamping. No IOKit here, so all of it is unit tested with byte fixtures.

import Foundation

enum UVC {
    // Class-specific request codes (UVC 1.5, table A-8).
    static let setCur: UInt8 = 0x01
    static let getCur: UInt8 = 0x81
    static let getMin: UInt8 = 0x82
    static let getMax: UInt8 = 0x83
    static let getRes: UInt8 = 0x84
    static let getLen: UInt8 = 0x85
    static let getInfo: UInt8 = 0x86
    static let getDef: UInt8 = 0x87

    /// bmRequestType for class requests to an interface: device-to-host (GET) and host-to-device (SET).
    static let requestTypeGet: UInt8 = 0xA1
    static let requestTypeSet: UInt8 = 0x21

    static let classVideo: UInt8 = 0x0E
    static let subclassVideoControl: UInt8 = 0x01
    static let descriptorInterface: UInt8 = 0x04
    static let descriptorCSInterface: UInt8 = 0x24
    static let subtypeHeader: UInt8 = 0x01
    static let subtypeInputTerminal: UInt8 = 0x02
    static let subtypeProcessingUnit: UInt8 = 0x05
    static let terminalTypeCamera: UInt16 = 0x0201

    /// wValue / wIndex for a control request.
    static func wValue(selector: UInt8) -> UInt16 { UInt16(selector) << 8 }
    static func wIndex(unit: UInt8, interface: UInt8) -> UInt16 { (UInt16(unit) << 8) | UInt16(interface) }

    /// The `uniqueID` AVFoundation and CoreMediaIO give a USB camera: "0x" + location ID + VID + PID in hex.
    static func captureUniqueID(locationID: UInt32, vendorID: UInt16, productID: UInt16) -> String {
        String(format: "0x%x%04x%04x", locationID, vendorID, productID)
    }
}

// MARK: - Descriptor parsing

/// A unit inside the camera that holds controls, as the descriptor declares it.
struct UnitInfo: Equatable, Sendable {
    var id: UInt8
    /// The bmControls bitmap, least significant byte first.
    var controls: [UInt8]

    func has(bit: Int) -> Bool {
        let byte = bit / 8
        guard bit >= 0, byte < controls.count else { return false }
        return controls[byte] & (1 << UInt8(bit % 8)) != 0
    }
}

/// What a camera's VideoControl interface declares.
struct VideoControlInfo: Equatable, Sendable {
    var interfaceNumber: UInt8
    var uvcVersion: UInt16 = 0
    var cameraTerminal: UnitInfo?
    var processingUnit: UnitInfo?

    func unit(_ kind: UnitKind) -> UnitInfo? { kind == .camera ? cameraTerminal : processingUnit }
}

enum DescriptorParser {
    /// Walks a full configuration descriptor and returns each VideoControl interface it declares, in order.
    /// Malformed or truncated descriptors stop the walk instead of reading past the end.
    static func videoControls(in config: [UInt8]) -> [VideoControlInfo] {
        var result: [VideoControlInfo] = []
        var current: VideoControlInfo?
        var i = 0
        while i + 2 <= config.count {
            let length = Int(config[i])
            guard length >= 2, i + length <= config.count else { break }
            let d = Array(config[i ..< i + length])
            let type = d[1]
            if type == UVC.descriptorInterface, length >= 9 {
                if let c = current { result.append(c) }
                current = nil
                // Alternate setting 0 of a VideoControl interface starts a new camera function.
                if d[5] == UVC.classVideo, d[6] == UVC.subclassVideoControl, d[3] == 0,
                   !result.contains(where: { $0.interfaceNumber == d[2] }) {
                    current = VideoControlInfo(interfaceNumber: d[2])
                }
            } else if type == UVC.descriptorCSInterface, current != nil, length >= 3 {
                switch d[2] {
                case UVC.subtypeHeader where length >= 5:
                    current?.uvcVersion = UInt16(d[3]) | UInt16(d[4]) << 8
                case UVC.subtypeInputTerminal where length >= 15:
                    let terminalType = UInt16(d[4]) | UInt16(d[5]) << 8
                    let size = Int(d[14])
                    if terminalType == UVC.terminalTypeCamera, current?.cameraTerminal == nil, 15 + size <= length {
                        current?.cameraTerminal = UnitInfo(id: d[3], controls: Array(d[15 ..< 15 + size]))
                    }
                case UVC.subtypeProcessingUnit where length >= 8:
                    let size = Int(d[7])
                    if current?.processingUnit == nil, 8 + size <= length {
                        current?.processingUnit = UnitInfo(id: d[3], controls: Array(d[8 ..< 8 + size]))
                    }
                default: break
                }
            }
            i += length
        }
        if let c = current { result.append(c) }
        return result
    }
}

// MARK: - Controls

enum UnitKind: String, Sendable { case camera, processing }

/// Every control Camknob can show. The raw value is what settings files store.
enum ControlID: String, CaseIterable, Codable, Sendable, Identifiable {
    case autoExposure, exposure, lowLight, gain, backlight
    case autoWhiteBalance, whiteBalance
    case autoFocus, focus
    case zoom, pan, tilt
    case brightness, contrast, saturation, sharpness
    case powerLine

    var id: String { rawValue }
}

enum ControlKind: Sendable, Equatable {
    case range
    case toggle
    case choice
}

enum ControlGroup: String, CaseIterable, Sendable {
    case exposure = "Exposure"
    case whiteBalance = "White Balance"
    case focus = "Focus"
    case framing = "Framing"
    case image = "Image"
    case powerLine = "Power Line"
}

struct ControlSpec: Sendable, Equatable {
    let id: ControlID
    let title: String
    let group: ControlGroup
    let unit: UnitKind
    /// bmControls bit in the unit's descriptor.
    let bit: Int
    let selector: UInt8
    /// Bytes on the wire for the whole control (pan/tilt is one 8-byte control).
    let length: Int
    /// For split controls: which 4-byte half (pan 0, tilt 4).
    let offset: Int
    let partLength: Int
    let signed: Bool
    let kind: ControlKind
    /// The auto toggle that must be off before this value can be set.
    let dependsOn: ControlID?

    init(_ id: ControlID, _ title: String, _ group: ControlGroup, _ unit: UnitKind, bit: Int, selector: UInt8, length: Int,
         offset: Int = 0, partLength: Int? = nil, signed: Bool = false, kind: ControlKind = .range, dependsOn: ControlID? = nil) {
        self.id = id
        self.title = title
        self.group = group
        self.unit = unit
        self.bit = bit
        self.selector = selector
        self.length = length
        self.offset = offset
        self.partLength = partLength ?? length
        self.signed = signed
        self.kind = kind
        self.dependsOn = dependsOn
    }

    var isAuto: Bool { kind == .toggle && [.autoExposure, .autoWhiteBalance, .autoFocus].contains(id) }
}

enum Catalog {
    /// Every control, in the order the panel shows them.
    static let all: [ControlSpec] = [
        // Camera Terminal (UVC 1.5 table 3-6 bits, table A-12 selectors)
        ControlSpec(.autoExposure, "Auto exposure", .exposure, .camera, bit: 1, selector: 0x02, length: 1, kind: .toggle),
        ControlSpec(.exposure, "Exposure", .exposure, .camera, bit: 3, selector: 0x04, length: 4, dependsOn: .autoExposure),
        ControlSpec(.gain, "Gain", .exposure, .processing, bit: 9, selector: 0x04, length: 2),
        ControlSpec(.lowLight, "Low-light frame rate", .exposure, .camera, bit: 2, selector: 0x03, length: 1, kind: .toggle),
        ControlSpec(.backlight, "Backlight compensation", .exposure, .processing, bit: 8, selector: 0x01, length: 2),
        // Processing Unit (table 3-8 bits, table A-13 selectors)
        ControlSpec(.autoWhiteBalance, "Auto white balance", .whiteBalance, .processing, bit: 12, selector: 0x0B, length: 1, kind: .toggle),
        ControlSpec(.whiteBalance, "Temperature", .whiteBalance, .processing, bit: 6, selector: 0x0A, length: 2, dependsOn: .autoWhiteBalance),
        ControlSpec(.autoFocus, "Autofocus", .focus, .camera, bit: 17, selector: 0x08, length: 1, kind: .toggle),
        ControlSpec(.focus, "Focus", .focus, .camera, bit: 5, selector: 0x06, length: 2, dependsOn: .autoFocus),
        ControlSpec(.zoom, "Zoom", .framing, .camera, bit: 9, selector: 0x0B, length: 2),
        ControlSpec(.pan, "Pan", .framing, .camera, bit: 11, selector: 0x0D, length: 8, offset: 0, partLength: 4, signed: true),
        ControlSpec(.tilt, "Tilt", .framing, .camera, bit: 11, selector: 0x0D, length: 8, offset: 4, partLength: 4, signed: true),
        ControlSpec(.brightness, "Brightness", .image, .processing, bit: 0, selector: 0x02, length: 2, signed: true),
        ControlSpec(.contrast, "Contrast", .image, .processing, bit: 1, selector: 0x03, length: 2),
        ControlSpec(.saturation, "Saturation", .image, .processing, bit: 3, selector: 0x07, length: 2),
        ControlSpec(.sharpness, "Sharpness", .image, .processing, bit: 4, selector: 0x08, length: 2),
        ControlSpec(.powerLine, "Power line frequency", .powerLine, .processing, bit: 10, selector: 0x05, length: 1, kind: .choice),
    ]

    static func spec(_ id: ControlID) -> ControlSpec { all.first { $0.id == id }! }

    /// The controls the descriptor says exist. Getting and setting them is checked separately (GET_INFO).
    static func declared(in info: VideoControlInfo) -> [ControlSpec] {
        all.filter { spec in info.unit(spec.unit)?.has(bit: spec.bit) ?? false }
    }
}

// MARK: - Values

enum ValueCodec {
    /// Reads `length` little-endian bytes at `offset` as a signed or unsigned integer.
    static func decode(_ bytes: [UInt8], offset: Int = 0, length: Int, signed: Bool) -> Int? {
        guard length > 0, length <= 4, offset >= 0, offset + length <= bytes.count else { return nil }
        var raw: UInt64 = 0
        for i in 0 ..< length { raw |= UInt64(bytes[offset + i]) << (8 * UInt64(i)) }
        if signed {
            let bits = UInt64(length * 8)
            let sign: UInt64 = 1 << (bits - 1)
            if raw & sign != 0 { return Int(Int64(bitPattern: raw | ~((sign << 1) &- 1))) }
        }
        return Int(raw)
    }

    /// Writes `value` as `length` little-endian bytes (two's complement when negative).
    static func encode(_ value: Int, length: Int) -> [UInt8] {
        let raw = UInt64(bitPattern: Int64(value))
        return (0 ..< length).map { UInt8((raw >> (8 * UInt64($0))) & 0xFF) }
    }
}

/// A control's range as the camera reports it.
struct ControlRange: Equatable, Codable, Sendable {
    var min: Int
    var max: Int
    var step: Int
    var def: Int

    init(min: Int, max: Int, step: Int, def: Int) {
        // Some cameras report min and max swapped, or a step of 0.
        self.min = Swift.min(min, max)
        self.max = Swift.max(min, max)
        self.step = step > 0 ? step : 1
        self.def = def
    }

    static let toggle = ControlRange(min: 0, max: 1, step: 1, def: 0)

    /// Clamps into [min, max] and snaps to the camera's step, counted from min.
    func clamp(_ value: Int) -> Int {
        let v = Swift.min(Swift.max(value, min), max)
        let steps = ((Double(v - min) / Double(step)).rounded())
        let snapped = min + Int(steps) * step
        return snapped > max ? snapped - step : snapped
    }

    var span: Int { max - min }
}

/// Auto-exposure modes (CT_AE_MODE bitmap).
enum ExposureMode {
    static let manual: UInt8 = 0x01
    static let auto: UInt8 = 0x02
    static let shutterPriority: UInt8 = 0x04
    static let aperturePriority: UInt8 = 0x08

    /// The mode to use for "auto exposure on", from the modes the camera allows (GET_RES bitmap) or,
    /// failing that, its default mode.
    static func autoMode(supported: UInt8?, defaultMode: UInt8?) -> UInt8 {
        if let s = supported, s != 0 {
            for m in [aperturePriority, auto, shutterPriority] where s & m != 0 { return m }
        }
        if let d = defaultMode, d != manual, [auto, shutterPriority, aperturePriority].contains(d) { return d }
        return aperturePriority
    }

    static func isAuto(_ mode: UInt8) -> Bool { mode != manual }
}

/// Power line frequency values (PU_POWER_LINE_FREQUENCY).
enum PowerLine: Int, CaseIterable, Sendable {
    case off = 0, hz50 = 1, hz60 = 2, auto = 3

    var title: String {
        switch self {
        case .off: "Off"
        case .hz50: "50 Hz"
        case .hz60: "60 Hz"
        case .auto: "Auto"
        }
    }

    /// The choices a camera allows: its reported range when it has one, else 50 and 60 Hz plus whatever is current.
    static func choices(min: Int?, max: Int?, current: Int?) -> [PowerLine] {
        if let min, let max, min <= max, min >= 0, max <= 3 {
            return (min ... max).compactMap(PowerLine.init(rawValue:))
        }
        var set: Set<Int> = [1, 2]
        if let current, (0 ... 3).contains(current) { set.insert(current) }
        return set.sorted().compactMap(PowerLine.init(rawValue:))
    }
}

// MARK: - Display

enum Display {
    /// Human value for a control, e.g. "5000 K", "+12", "1/60 s".
    static func text(_ id: ControlID, _ value: Int, range: ControlRange) -> String {
        switch id {
        case .whiteBalance: return "\(value) K"
        case .exposure:
            // Exposure time is in 100 µs units.
            let seconds = Double(value) / 10_000
            if seconds <= 0 { return "0 s" }
            if seconds >= 0.25 { return String(format: "%.2g s", seconds) }
            return "1/\(Int((1 / seconds).rounded())) s"
        case .pan, .tilt:
            // Arc-seconds; show degrees.
            return String(format: "%+.0f°", Double(value) / 3600)
        case .zoom where range.min > 0:
            return String(format: "%.1f×", Double(value) / Double(range.min))
        case .powerLine: return PowerLine(rawValue: value)?.title ?? "\(value)"
        case .autoExposure, .autoWhiteBalance, .autoFocus, .lowLight: return value != 0 ? "On" : "Off"
        default:
            guard range.span > 0 else { return "\(value)" }
            let percent = Double(value - range.min) / Double(range.span) * 100
            return "\(Int(percent.rounded()))%"
        }
    }
}

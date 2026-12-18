// Camknob's settings: per-camera saved values and presets, plus app settings, as one JSON file in
// ~/Library/Application Support/Camknob/settings.json (0600). Pure Foundation, so it's unit tested.

import Foundation
import Observation

/// How a camera is recognized across replugs: VID:PID:serial, or VID:PID:loc-<location ID> without a serial.
struct CameraKey: Hashable, Codable, Sendable, CustomStringConvertible {
    let raw: String

    init(raw: String) { self.raw = raw }

    init(vendorID: UInt16, productID: UInt16, serial: String?, locationID: UInt32) {
        let base = String(format: "%04x:%04x", vendorID, productID)
        let cleaned = (serial ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
        if !cleaned.isEmpty {
            raw = "\(base):\(String(cleaned.prefix(64)))"
        } else {
            raw = "\(base):loc-\(String(format: "%08x", locationID))"
        }
    }

    var description: String { raw }

    /// Two cameras must never share a key. A serial number shared by two plugged-in cameras (cheap webcams often
    /// report the same one) falls back to the USB location; a device with more than one camera function gets the
    /// interface number added.
    struct Candidate: Sendable {
        let vendorID: UInt16, productID: UInt16, serial: String?, locationID: UInt32, interface: UInt8
    }

    static func unique(_ items: [Candidate]) -> [CameraKey] {
        var keys = items.map { CameraKey(vendorID: $0.vendorID, productID: $0.productID, serial: $0.serial, locationID: $0.locationID) }
        func dupes() -> Set<String> {
            Set(Dictionary(grouping: keys.map(\.raw), by: { $0 }).filter { $0.value.count > 1 }.keys)
        }
        var d = dupes()
        for i in keys.indices where d.contains(keys[i].raw) {
            keys[i] = CameraKey(vendorID: items[i].vendorID, productID: items[i].productID, serial: nil, locationID: items[i].locationID)
        }
        d = dupes()
        for i in keys.indices where d.contains(keys[i].raw) {
            keys[i] = CameraKey(raw: keys[i].raw + ":if\(items[i].interface)")
        }
        return keys
    }
}

struct Preset: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var values: [String: Int]

    init(id: UUID = UUID(), name: String, values: [ControlID: Int]) {
        self.id = id
        self.name = name
        self.values = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) })
    }

    var controlValues: [ControlID: Int] { Self.decode(values) }

    static func decode(_ raw: [String: Int]) -> [ControlID: Int] {
        var out: [ControlID: Int] = [:]
        for (k, v) in raw { if let id = ControlID(rawValue: k) { out[id] = v } }
        return out
    }
}

struct CameraSettings: Codable, Equatable, Sendable {
    var name: String
    /// Only the controls you changed.
    var values: [String: Int] = [:]
    var presets: [Preset] = []
    /// The preset last applied, while the values still match it.
    var activePreset: UUID?
    var hold = false

    init(name: String) { self.name = name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Camera"
        values = try c.decodeIfPresent([String: Int].self, forKey: .values) ?? [:]
        presets = try c.decodeIfPresent([Preset].self, forKey: .presets) ?? []
        activePreset = try c.decodeIfPresent(UUID.self, forKey: .activePreset)
        hold = try c.decodeIfPresent(Bool.self, forKey: .hold) ?? false
    }

    var controlValues: [ControlID: Int] {
        get { Preset.decode(values) }
        set { values = Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) }) }
    }
}

struct AppSettings: Codable, Equatable, Sendable {
    var onboarded = false
    var autoCheckUpdates = true
    var lastUpdateCheck: Date?
    var hotkeyEnabled = false
    var selectedCamera: String?

    init() {}

    // Missing keys fall back to defaults, so older or hand-edited files still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        onboarded = try c.decodeIfPresent(Bool.self, forKey: .onboarded) ?? false
        autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
        lastUpdateCheck = try c.decodeIfPresent(Date.self, forKey: .lastUpdateCheck)
        hotkeyEnabled = try c.decodeIfPresent(Bool.self, forKey: .hotkeyEnabled) ?? false
        selectedCamera = try c.decodeIfPresent(String.self, forKey: .selectedCamera)
    }
}

struct SettingsFile: Codable, Equatable, Sendable {
    var version = 1
    var app = AppSettings()
    var cameras: [String: CameraSettings] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        app = try c.decodeIfPresent(AppSettings.self, forKey: .app) ?? AppSettings()
        cameras = try c.decodeIfPresent([String: CameraSettings].self, forKey: .cameras) ?? [:]
    }
}

enum Presets {
    static let maxNameLength = 40
    static let maxPresets = 20

    static func cleanName(_ name: String) -> String {
        let one = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(one.prefix(maxNameLength))
    }

    /// A name not already used: "Bright", "Bright 2", ...
    static func uniqueName(_ name: String, existing: [String]) -> String {
        let base = cleanName(name).isEmpty ? "Preset" : cleanName(name)
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// The preset after `current` for the cycling shortcut (the first when none is active).
    static func next(after current: UUID?, in presets: [Preset]) -> Preset? {
        guard !presets.isEmpty else { return nil }
        guard let current, let i = presets.firstIndex(where: { $0.id == current }) else { return presets[0] }
        return presets[(i + 1) % presets.count]
    }
}

@MainActor @Observable
final class Store {
    var file: SettingsFile { didSet { if file != oldValue { scheduleSave() } } }
    private(set) var fileError: String?
    private var readOnly = false
    @ObservationIgnored let url: URL
    @ObservationIgnored private var pending: DispatchWorkItem?

    var settings: AppSettings {
        get { file.app }
        set { file.app = newValue }
    }

    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Camknob", isDirectory: true)
    }

    init(folder: URL = Store.defaultFolder) {
        url = folder.appendingPathComponent("settings.json")
        let exists = FileManager.default.fileExists(atPath: url.path)
        if exists, (try? Data(contentsOf: url)) == nil {
            // Present but unreadable (permissions): never overwrite it, keep changes in memory only.
            file = SettingsFile()
            readOnly = true
            fileError = "Camknob can’t read its settings file, so changes won’t be saved this time."
        } else if let data = try? Data(contentsOf: url) {
            if let decoded = try? JSONDecoder.camknob.decode(SettingsFile.self, from: data) {
                file = decoded
            } else {
                // Keep the unreadable file for the user instead of overwriting it.
                let backup = folder.appendingPathComponent("settings-unreadable-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: url, to: backup)
                file = SettingsFile()
                fileError = "Your settings file couldn’t be read, so Camknob started fresh. The old file is \(backup.lastPathComponent)."
            }
        } else {
            file = SettingsFile()
        }
    }

    func camera(_ key: CameraKey) -> CameraSettings? { file.cameras[key.raw] }

    func update(_ key: CameraKey, name: String, _ change: (inout CameraSettings) -> Void) {
        var c = file.cameras[key.raw] ?? CameraSettings(name: name)
        c.name = name
        change(&c)
        file.cameras[key.raw] = c
    }

    private func scheduleSave() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func save() {
        pending?.cancel()
        pending = nil
        guard !readOnly else { return }
        do {
            let folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder.camknob.encode(file)
            // Written owner-only from the start, then moved into place.
            let temp = folder.appendingPathComponent(".settings-\(UUID().uuidString).tmp")
            guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            if rename(temp.path, url.path) != 0 {
                try? FileManager.default.removeItem(at: temp)
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            fileError = "Camknob couldn’t save its settings: \(error.localizedDescription)"
        }
    }
}

extension JSONEncoder {
    static var camknob: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var camknob: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

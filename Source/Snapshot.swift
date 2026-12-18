// Snapshot builds only (./build.sh snapshot): renders the real views with demo data to PNGs, offscreen, for the README
// screenshots and the release video. Never part of a release build.

#if SNAPSHOT
import AppKit
import SwiftUI

/// A camera in memory, shaped like a typical 1080p USB webcam.
final class DemoIO: ControlIO, @unchecked Sendable {
    struct C { var len: Int; var cur: [UInt8]; var min: [UInt8]?; var max: [UInt8]?; var res: [UInt8]?; var def: [UInt8]? }
    var c: [String: C] = [:]

    func add(_ unit: UInt8, _ sel: UInt8, _ len: Int, cur: Int, min: Int? = nil, max: Int? = nil, res: Int? = 1, def: Int? = nil) {
        let e = { (v: Int?) in v.map { ValueCodec.encode($0, length: len) } }
        c["\(unit):\(sel)"] = C(len: len, cur: ValueCodec.encode(cur, length: len), min: e(min), max: e(max), res: e(res), def: e(def ?? cur))
    }

    func get(_ request: UInt8, unit: UInt8, selector: UInt8, length: Int) -> [UInt8]? {
        guard let x = c["\(unit):\(selector)"] else { return nil }
        switch request {
        case UVC.getInfo: return [0x03]
        case UVC.getCur: return x.cur
        case UVC.getMin: return x.min
        case UVC.getMax: return x.max
        case UVC.getRes: return x.res
        case UVC.getDef: return x.def
        default: return nil
        }
    }

    func set(unit: UInt8, selector: UInt8, data: [UInt8]) -> Bool {
        guard c["\(unit):\(selector)"] != nil else { return false }
        c["\(unit):\(selector)"]!.cur = data
        return true
    }

    static func webcam(fourK: Bool = false) -> DemoIO {
        let d = DemoIO()
        d.add(1, 0x02, 1, cur: 1, res: 0x09, def: 8)            // manual exposure
        d.add(1, 0x03, 1, cur: 0, def: 0)
        d.add(1, 0x04, 4, cur: 166, min: 3, max: 2047, def: 250)
        d.add(1, 0x06, 2, cur: 35, min: 0, max: 250, res: 5, def: 0)
        d.add(1, 0x08, 1, cur: 0, def: 1)
        d.add(1, 0x0B, 2, cur: 130, min: 100, max: fourK ? 400 : 500, def: 100)
        d.c["1:13"] = C(len: 8, cur: ValueCodec.encode(3600, length: 4) + ValueCodec.encode(-3600, length: 4),
                        min: ValueCodec.encode(-36000, length: 4) + ValueCodec.encode(-36000, length: 4),
                        max: ValueCodec.encode(36000, length: 4) + ValueCodec.encode(36000, length: 4),
                        res: ValueCodec.encode(3600, length: 4) + ValueCodec.encode(3600, length: 4),
                        def: [UInt8](repeating: 0, count: 8))
        d.add(3, 0x02, 2, cur: 150, min: 0, max: 255, def: 128)
        d.add(3, 0x03, 2, cur: 135, min: 0, max: 255, def: 128)
        d.add(3, 0x07, 2, cur: 140, min: 0, max: 255, def: 128)
        d.add(3, 0x08, 2, cur: 110, min: 0, max: 255, def: 128)
        d.add(3, 0x0A, 2, cur: 4800, min: 2000, max: 6500, def: 4000)
        d.add(3, 0x0B, 1, cur: 0, def: 1)
        d.add(3, 0x01, 2, cur: 1, min: 0, max: 1, def: 0)
        d.add(3, 0x04, 2, cur: 48, min: 0, max: 255, def: 0)
        d.add(3, 0x05, 1, cur: 2, min: 0, max: 2, def: 2)
        return d
    }
}

/// A drawn "webcam frame" for the preview: a person at a desk in a warm room. No real camera, no real person.
enum DemoFrame {
    static func draw(width: CGFloat = 1280, height: CGFloat = 720) -> NSImage {
        NSImage(size: NSSize(width: width, height: height), flipped: false) { r in
            func c(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
                NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
            }
            NSGradient(colors: [c(0x3E3A36), c(0x6B5A4A)])!.draw(in: r, angle: 90)
            // shelf and window light
            NSGradient(colors: [c(0xFFE2B0, 0.55), c(0xFFE2B0, 0)])!.draw(fromCenter: NSPoint(x: r.width * 0.82, y: r.height * 0.78), radius: 0,
                                                                         toCenter: NSPoint(x: r.width * 0.82, y: r.height * 0.78), radius: r.width * 0.35, options: [])
            c(0x2E2A26).setFill(); NSBezierPath(rect: NSRect(x: r.width * 0.05, y: r.height * 0.58, width: r.width * 0.28, height: 14)).fill()
            for (i, col) in [0x9C6B4E, 0x4E6B8C, 0xC9A56A, 0x6E8C5A].enumerated() {
                c(UInt32(col)).setFill()
                NSBezierPath(rect: NSRect(x: r.width * 0.07 + CGFloat(i) * 34, y: r.height * 0.58 + 14, width: 26, height: 70 + CGFloat(i % 2) * 18)).fill()
            }
            // plant
            c(0x3F6B45).setFill()
            for i in 0 ..< 7 {
                let a = CGFloat(i) / 6 * .pi
                NSBezierPath(ovalIn: NSRect(x: r.width * 0.86 + cos(a) * 60 - 30, y: r.height * 0.32 + sin(a) * 70, width: 60, height: 110)).fill()
            }
            c(0x8A5A3C).setFill(); NSBezierPath(rect: NSRect(x: r.width * 0.84, y: 0, width: 110, height: r.height * 0.33)).fill()
            // person: shoulders and head
            let cx = r.width * 0.5
            c(0x2F4F6E).setFill()
            NSBezierPath(roundedRect: NSRect(x: cx - 260, y: -80, width: 520, height: 330), xRadius: 200, yRadius: 160).fill()
            c(0xC98F6B).setFill()
            NSBezierPath(rect: NSRect(x: cx - 42, y: 210, width: 84, height: 70)).fill()
            NSBezierPath(ovalIn: NSRect(x: cx - 105, y: 250, width: 210, height: 260)).fill()
            c(0x3A2A20).setFill()
            NSBezierPath(ovalIn: NSRect(x: cx - 112, y: 400, width: 224, height: 130)).fill()
            return true
        }
    }
}

@MainActor
enum Snapshot {
    static func demoCamera(name: String, serial: String, location: UInt32, io: DemoIO) -> CameraState {
        let info = VideoControlInfo(interfaceNumber: 0, uvcVersion: 0x0100,
                                    cameraTerminal: UnitInfo(id: 1, controls: [0x2E, 0x0A, 0x02]),
                                    processingUnit: UnitInfo(id: 3, controls: [0x5B, 0x17]))
        let usb = USBCamera(key: CameraKey(vendorID: 0x1234, productID: 0x5678, serial: serial, locationID: location), name: name,
                            vendorID: 0x1234, productID: 0x5678, locationID: location, interfaceNumber: 0, info: info, registryID: UInt64(location))
        let session = ControlSession(io: io, info: info)
        return CameraState(usb: usb, session: session, controls: session.probe())
    }

    static func run() {
        NSApp.setActivationPolicy(.prohibited)
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CAMKNOB_SNAPSHOT_DIR"] ?? "docs/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if let icon = NSImage(contentsOfFile: "Source/icon.png") { NSApp.applicationIconImage = icon }
        write(DemoFrame.draw(), to: out.appendingPathComponent("demo-frame.png"))
        write(StatusIcon.image(dot: false), scale: 4, to: out.appendingPathComponent("status-icon.png"))

        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("camknob-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = Store(folder: tmp)
        store.settings.onboarded = true
        store.settings.autoCheckUpdates = true  // the default; the snapshot never starts a check
        store.settings.lastUpdateCheck = Date().addingTimeInterval(-3600)
        let cameras = Cameras(store: store)
        let studio = demoCamera(name: "Studio Webcam 1080p", serial: "DEMO1", location: 0x0114_0000, io: .webcam())
        cameras.setDemo([studio])
        let calls = cameras.savePreset(studio, name: "Video calls")!
        _ = calls
        store.update(studio.key, name: studio.usb.name) {
            $0.presets.append(Preset(name: "Evening lamp", values: [.whiteBalance: 3200, .brightness: 170]))
            $0.presets.append(Preset(name: "Bright office", values: [.whiteBalance: 5600, .brightness: 128]))
            $0.hold = true
        }
        let updater = Updater(store: store)
        let preview = PreviewModel()
        let state = PanelState()

        func panel(_ name: String, cams: Cameras, preview: PreviewModel, state: PanelState, updater: Updater) {
            for dark in [false, true] {
                let view = PanelView(cameras: cams, preview: preview, updater: updater, state: state, openSettings: {}, quit: {})
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.12)))
                    .padding(20)
                render(view, width: 380, dark: dark, to: out.appendingPathComponent("\(name)\(dark ? "-dark" : "").png"))
            }
        }

        panel("panel", cams: cameras, preview: preview, state: state, updater: updater)
        let previewOn = PanelState()
        previewOn.previewOpen = true
        let demoPreview = PreviewModel()
        demoPreview.showDemo(DemoFrame.draw())
        panel("panel-preview", cams: cameras, preview: demoPreview, state: previewOn, updater: updater)

        let naming = PanelState()
        naming.naming = .new
        naming.draftName = "Late meetings"
        panel("panel-save-preset", cams: cameras, preview: preview, state: naming, updater: updater)

        let updating = Updater(store: store)
        updating.demo(.available(Version("1.1.0")!))
        panel("panel-update", cams: cameras, preview: preview, state: state, updater: updating)

        let emptyStore = Store(folder: tmp.appendingPathComponent("empty"))
        let empty = Cameras(store: emptyStore)
        empty.setDemo([])
        panel("panel-empty", cams: empty, preview: preview, state: state, updater: updater)

        let two = Cameras(store: store)
        two.setDemo([studio, demoCamera(name: "Desk Cam 4K", serial: "DEMO2", location: 0x0120_0000, io: .webcam(fourK: true))])
        panel("panel-two-cameras", cams: two, preview: preview, state: state, updater: updater)

        let login = LoginItem()
        for welcome in [false, true] {
            for dark in [false, true] {
                let s = SettingsState()
                s.welcome = welcome
                let view = SettingsView(store: store, cameras: cameras, updater: updater, login: login, state: s, close: {}).frame(height: welcome ? 480 : 690)
                render(view, width: 500, dark: dark, to: out.appendingPathComponent("\(welcome ? "welcome" : "settings")\(dark ? "-dark" : "").png"))
            }
        }
        print("snapshots in \(out.path)")
        if let v = ProcessInfo.processInfo.environment["CAMKNOB_VIDEO_DIR"] { videoFrames(to: URL(fileURLWithPath: v, isDirectory: true)) }
    }

    /// Frames for the release video and Short: the dark panel at 4x, one PNG per step of the story
    /// (everything on auto and washed out, then exposure, white balance and focus taken over by hand).
    static func videoFrames(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("camknob-video-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = Store(folder: tmp)
        store.settings.onboarded = true
        let state = PanelState()
        state.scrollMax = 2000
        let updater = Updater(store: store)
        let preview = PreviewModel()
        struct Step { var name: String; var ae = 8; var exp = 600; var awb = 1; var wb = 6500; var af = 1; var focus = 0; var hold = false; var preset: String? = nil }
        var steps: [Step] = [Step(name: "v-auto")]
        var s = Step(name: "v-ae-off"); s.ae = 1; steps.append(s)
        for v in [480, 360, 250, 166] { s.name = "v-exp-\(v)"; s.exp = v; steps.append(s) }
        s.name = "v-awb-off"; s.awb = 0; steps.append(s)
        for v in [6000, 5400, 4800] { s.name = "v-wb-\(v)"; s.wb = v; steps.append(s) }
        s.name = "v-af-off"; s.af = 0; steps.append(s)
        for v in [10, 25, 35] { s.name = "v-focus-\(v)"; s.focus = v; steps.append(s) }
        s.name = "v-hold-on"; s.hold = true; steps.append(s)
        s.name = "v-preset"; s.preset = "Video calls"; steps.append(s)
        for step in steps {
            let io = DemoIO.webcam()
            func put(_ unit: UInt8, _ sel: UInt8, _ v: Int) { io.c["\(unit):\(sel)"]!.cur = ValueCodec.encode(v, length: io.c["\(unit):\(sel)"]!.len) }
            put(1, 0x02, step.ae); put(1, 0x04, step.exp); put(3, 0x0B, step.awb); put(3, 0x0A, step.wb); put(1, 0x08, step.af); put(1, 0x06, step.focus)
            let cam = demoCamera(name: "Studio Webcam 1080p", serial: "DEMO1", location: 0x0114_0000, io: io)
            store.update(cam.key, name: cam.usb.name) {
                $0.hold = step.hold
                $0.presets = step.preset.map { [Preset(name: $0, values: [:])] } ?? []
                $0.activePreset = step.preset == nil ? nil : $0.presets.first?.id
            }
            let cams = Cameras(store: store)
            cams.setDemo([cam])
            let view = PanelView(cameras: cams, preview: preview, updater: updater, state: state, openSettings: {}, quit: {})
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            render(view, width: 340, dark: true, scale: 4, to: dir.appendingPathComponent("\(step.name).png"))
        }
        print("video frames in \(dir.path)")
    }

    static func render<V: View>(_ view: V, width: CGFloat, dark: Bool, scale: CGFloat = 2, to url: URL) {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light).environment(\.controlActiveState, .key))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: max(size.height, 1))
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        let bounds = host.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = bounds.size
        host.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    static func write(_ image: NSImage, scale: CGFloat = 1, to url: URL) {
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif

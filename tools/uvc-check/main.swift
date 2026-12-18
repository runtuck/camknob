// Headless hardware check: lists every UVC camera and the controls Camknob would show, with ranges and current
// values. With --roundtrip it also proves SET_CUR works by nudging brightness by one step and putting it back
// (skipped while any app is using the camera). Build and run with ./build.sh check [--roundtrip].

import Foundation

let roundtrip = CommandLine.arguments.contains("--roundtrip")
let inUse: Set<String> = MainActor.assumeIsolated { CaptureWatcher { _ in }.running }
let found = USBScanner.scan()
if found.isEmpty { print("No UVC camera found.") }
for (usb, device) in found {
    print("\(usb.name)  key \(usb.key)  capture id \(usb.captureUniqueID)  UVC \(String(format: "%x.%02x", usb.info.uvcVersion >> 8, usb.info.uvcVersion & 0xFF))")
    let session = ControlSession(io: device, info: usb.info)
    for c in session.probe() {
        let range = c.spec.kind == .range ? "  [\(c.range.min) … \(c.range.max) step \(c.range.step), default \(c.range.def)]" : ""
        let choices = c.choices.isEmpty ? "" : "  choices \(c.choices.map(\.title))"
        print("  " + c.spec.title.padding(toLength: 24, withPad: " ", startingAt: 0) + Display.text(c.id, c.value, range: c.range) + range + choices)
    }
    if roundtrip, inUse.contains(usb.captureUniqueID) {
        print("  roundtrip skipped: an app is using this camera")
    } else if roundtrip, let b = session.controls[.brightness] {
        let original = b.value
        let target = original + b.range.step <= b.range.max ? original + b.range.step : original - b.range.step
        let wrote = session.write(.brightness, target)
        let readBack = session.read(.brightness)
        let restored = session.write(.brightness, original)
        let final = session.read(.brightness)
        print("  roundtrip brightness \(original) -> \(wrote.map(String.init) ?? "refused") (read \(readBack.map(String.init) ?? "-")) -> \(restored.map(String.init) ?? "refused") (read \(final.map(String.init) ?? "-"))")
        print(wrote == target && readBack == target && final == original ? "  SET_CUR OK" : "  SET_CUR FAILED")
    }
}

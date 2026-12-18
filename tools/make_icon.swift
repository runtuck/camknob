// Draws Camknob's app icon: swift tools/make_icon.swift Source/icon.png
// A graphite tile with a machined knob: amber tick marks around the dial, an amber pointer,
// and a camera lens set into the knob's face.

import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.translateBy(x: 0, y: size); ctx.scaleBy(x: 1, y: -1) // top-left origin

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }
func circle(_ c: CGPoint, _ r: CGFloat) -> NSBezierPath { NSBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)) }

let amber = 0xE8A33D as UInt32
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: rgb(0x000000, 0.3).cgColor)
rgb(0x1C1D21).setFill(); rounded(tile, 185).fill()
ctx.restoreGState()
ctx.saveGState()
rounded(tile, 185).addClip()
NSGradient(colors: [rgb(0x34363D), rgb(0x16171A)])!.draw(in: tile, angle: 90)
NSGradient(colors: [rgb(amber, 0.22), rgb(amber, 0)])!.draw(fromCenter: CGPoint(x: 512, y: 540), radius: 0,
                                                           toCenter: CGPoint(x: 512, y: 540), radius: 430, options: [])

let center = CGPoint(x: 512, y: 540)
// Tick marks over a 270° sweep (from 7:30 to 4:30), the first ones lit like a level meter.
let ticks = 27
for i in 0 ..< ticks {
    let t = Double(i) / Double(ticks - 1)
    let angle = (225 - 270 * t) * .pi / 180          // math angle, counter-clockwise from 3 o'clock
    let lit = t <= 0.68
    let inner: CGFloat = i % 3 == 0 ? 318 : 330
    let outer: CGFloat = 362
    let p1 = CGPoint(x: center.x + inner * cos(angle), y: center.y - inner * sin(angle))
    let p2 = CGPoint(x: center.x + outer * cos(angle), y: center.y - outer * sin(angle))
    let path = NSBezierPath()
    path.move(to: p1); path.line(to: p2)
    path.lineWidth = i % 3 == 0 ? 16 : 10
    path.lineCapStyle = .round
    (lit ? rgb(amber) : rgb(0x5A5C64)).setStroke()
    path.stroke()
}

// Knob body: drop shadow, brushed rim, darker face.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -26), blur: 50, color: rgb(0x000000, 0.6).cgColor)
rgb(0x2A2C31).setFill(); circle(center, 272).fill()
ctx.restoreGState()
NSGradient(colors: [rgb(0x6E7079), rgb(0x2C2E34)])!.draw(in: circle(center, 272), angle: -70)
NSGradient(colors: [rgb(0x2B2D33), rgb(0x1A1B1F)])!.draw(in: circle(center, 236), angle: -90)
// Knurled edge: fine radial lines.
for i in 0 ..< 72 {
    let a = Double(i) / 72 * 2 * .pi
    let path = NSBezierPath()
    path.move(to: CGPoint(x: center.x + 242 * cos(a), y: center.y + 242 * sin(a)))
    path.line(to: CGPoint(x: center.x + 266 * cos(a), y: center.y + 266 * sin(a)))
    path.lineWidth = 4
    rgb(0x000000, 0.25).setStroke(); path.stroke()
}

// Lens set into the face.
NSGradient(colors: [rgb(0x0B0C0F), rgb(0x24262C)])!.draw(in: circle(center, 150), angle: 60)
rgb(0x3A3D45).setStroke(); let ring = circle(center, 150); ring.lineWidth = 10; ring.stroke()
NSGradient(colors: [rgb(0x1D3B5C), rgb(0x05070B)])!.draw(fromCenter: CGPoint(x: center.x - 20, y: center.y - 25), radius: 0,
                                                       toCenter: center, radius: 105, options: [])
rgb(amber, 0.85).setStroke(); let glint = circle(center, 104); glint.lineWidth = 3; glint.stroke()
rgb(0xFFFFFF, 0.55).setFill(); circle(CGPoint(x: center.x - 42, y: center.y - 46), 22).fill()
rgb(0xFFFFFF, 0.25).setFill(); circle(CGPoint(x: center.x + 30, y: center.y + 34), 9).fill()

// Pointer at the lit end of the sweep.
let pa = (225 - 270 * 0.68) * Double.pi / 180
let pointer = NSBezierPath()
pointer.move(to: CGPoint(x: center.x + 178 * cos(pa), y: center.y - 178 * sin(pa)))
pointer.line(to: CGPoint(x: center.x + 226 * cos(pa), y: center.y - 226 * sin(pa)))
pointer.lineWidth = 26; pointer.lineCapStyle = .round
rgb(amber).setStroke(); pointer.stroke()
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")

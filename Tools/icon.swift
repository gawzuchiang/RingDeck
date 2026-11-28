import AppKit

// Draws the app icon (a dark tile with a ring of dots) to a 1024px PNG.
let out = CommandLine.arguments[1]
let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let bg = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(white: 0.20, alpha: 1), ending: NSColor(white: 0.07, alpha: 1))!.draw(in: bg, angle: -90)

let c = CGPoint(x: S / 2, y: S / 2)
let ring = NSBezierPath()
ring.appendOval(in: NSRect(x: c.x - 300, y: c.y - 300, width: 600, height: 600))
ring.appendOval(in: NSRect(x: c.x - 165, y: c.y - 165, width: 330, height: 330))
ring.windingRule = .evenOdd
NSColor(white: 1, alpha: 0.10).setFill()
ring.fill()

let wedge = NSBezierPath()
wedge.appendArc(withCenter: c, radius: 300, startAngle: 60, endAngle: 120, clockwise: false)
wedge.appendArc(withCenter: c, radius: 165, startAngle: 120, endAngle: 60, clockwise: true)
wedge.close()
NSColor(red: 0.25, green: 0.56, blue: 1, alpha: 1).setFill()
wedge.fill()

for i in 0..<6 {
    let a = CGFloat.pi / 2 - CGFloat(i) * CGFloat.pi / 3
    let p = CGPoint(x: c.x + 232 * cos(a), y: c.y + 232 * sin(a))
    NSColor(white: 1, alpha: i == 0 ? 1 : 0.75).setFill()
    NSBezierPath(ovalIn: NSRect(x: p.x - 34, y: p.y - 34, width: 68, height: 68)).fill()
}

NSGraphicsContext.current?.flushGraphics()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))

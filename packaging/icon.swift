// Draws the application icon (1024 px) into the given PNG.
import AppKit
let n = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: n - 200, height: n - 200), xRadius: 186, yRadius: 186)
NSGradient(colors: [NSColor(red: 0.10, green: 0.16, blue: 0.36, alpha: 1), NSColor(red: 0.16, green: 0.42, blue: 0.92, alpha: 1)])!.draw(in: tile, angle: 60)
func rr(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ c: NSColor) { c.setFill(); NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill() }
rr(232, 372, 560, 370, 36, .white)
rr(256, 396, 512, 322, 18, NSColor(red: 0.13, green: 0.30, blue: 0.66, alpha: 1))
rr(300, 520, 220, 160, 14, NSColor(white: 1, alpha: 0.92)); rr(430, 440, 250, 180, 14, NSColor(white: 1, alpha: 0.60))
rr(470, 300, 84, 74, 0, .white); rr(392, 276, 240, 34, 17, .white)
rr(676, 250, 150, 280, 30, NSColor(red: 0.06, green: 0.09, blue: 0.20, alpha: 1)); rr(690, 270, 122, 240, 18, NSColor(red: 0.42, green: 0.70, blue: 1, alpha: 1))
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

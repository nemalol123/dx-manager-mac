// Background of the DMG window (640×400 pt, drawn at 2x): drag the app onto Applications.
import AppKit
let out = CommandLine.arguments[1]
let W = 1280, H = 800
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: 640, height: 400)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGradient(starting: NSColor(calibratedRed: 0.97, green: 0.97, blue: 0.99, alpha: 1), ending: NSColor(calibratedRed: 0.90, green: 0.92, blue: 0.97, alpha: 1))!
    .draw(in: NSRect(x: 0, y: 0, width: 640, height: 400), angle: -90)
func text(_ s: String, _ y: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight, _ alpha: CGFloat) {
    let p = NSMutableParagraphStyle(); p.alignment = .center
    let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(white: 0.12, alpha: alpha), .paragraphStyle: p]
    (s as NSString).draw(in: NSRect(x: 20, y: y, width: 600, height: size * 1.5), withAttributes: a)
}
text("Перетащите DX Manager в «Программы»", 330, 20, .semibold, 0.9)
text("Drag DX Manager to Applications", 306, 13, .regular, 0.55)
// Arrow between the icons (icons sit at x = 170 and x = 470, y = 190 from the top)
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 262, y: 210)); arrow.line(to: NSPoint(x: 370, y: 210))
arrow.move(to: NSPoint(x: 354, y: 222)); arrow.line(to: NSPoint(x: 372, y: 210)); arrow.line(to: NSPoint(x: 354, y: 198))
arrow.lineWidth = 5; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
NSColor(calibratedRed: 0.25, green: 0.45, blue: 0.95, alpha: 0.85).setStroke(); arrow.stroke()
text("Первый запуск: правый клик по приложению → «Открыть»", 104, 12, .medium, 0.6)
text("First launch: right-click the app → Open", 86, 11, .regular, 0.45)
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))

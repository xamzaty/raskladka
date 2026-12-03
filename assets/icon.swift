// Draws the app icon: swift assets/icon.swift <out.png>   (1024×1024)
import AppKit

let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// macOS-style rounded square with a soft drop shadow
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSColor.black.setFill(); tilePath.fill()
ctx.restoreGState()
NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.42, blue: 0.55, alpha: 1),
                    NSColor(srgbRed: 0.53, green: 0.32, blue: 0.96, alpha: 1),
                    NSColor(srgbRed: 0.18, green: 0.36, blue: 0.95, alpha: 1)])!
    .draw(in: tilePath, angle: -60)

// keycap
func keycap(_ r: NSRect) {
    let p = NSBezierPath(roundedRect: r, xRadius: 70, yRadius: 70)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -22), blur: 40, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    NSColor(srgbRed: 0.86, green: 0.84, blue: 0.95, alpha: 1).setFill(); p.fill()
    ctx.restoreGState()
    let top = NSBezierPath(roundedRect: r.insetBy(dx: 26, dy: 26).offsetBy(dx: 0, dy: 14), xRadius: 52, yRadius: 52)
    NSGradient(starting: .white, ending: NSColor(srgbRed: 0.95, green: 0.94, blue: 1, alpha: 1))!.draw(in: top, angle: -90)
}
let cap = NSRect(x: 252, y: 252, width: 520, height: 520)
keycap(cap)

func glyph(_ s: String, _ pt: CGFloat, _ color: NSColor, center: NSPoint) {
    let font = NSFont.systemFont(ofSize: pt, weight: .heavy)
    let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: pt) } ?? font
    let str = NSAttributedString(string: s, attributes: [.font: rounded, .foregroundColor: color])
    let b = str.size()
    str.draw(at: NSPoint(x: center.x - b.width / 2, y: center.y - b.height / 2))
}
glyph("A", 250, NSColor(srgbRed: 0.18, green: 0.36, blue: 0.95, alpha: 1), center: NSPoint(x: 405, y: 615))
glyph("Я", 250, NSColor(srgbRed: 0.93, green: 0.36, blue: 0.55, alpha: 1), center: NSPoint(x: 620, y: 405))

// swap arrow between the letters
let arrow = NSBezierPath()
arrow.lineWidth = 22; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
arrow.move(to: NSPoint(x: 395, y: 420)); arrow.curve(to: NSPoint(x: 455, y: 360), controlPoint1: NSPoint(x: 395, y: 385), controlPoint2: NSPoint(x: 420, y: 360))
arrow.move(to: NSPoint(x: 430, y: 330)); arrow.line(to: NSPoint(x: 460, y: 360)); arrow.line(to: NSPoint(x: 430, y: 390))
arrow.move(to: NSPoint(x: 630, y: 605)); arrow.curve(to: NSPoint(x: 570, y: 665), controlPoint1: NSPoint(x: 630, y: 640), controlPoint2: NSPoint(x: 605, y: 665))
arrow.move(to: NSPoint(x: 595, y: 695)); arrow.line(to: NSPoint(x: 565, y: 665)); arrow.line(to: NSPoint(x: 595, y: 635))
NSColor(srgbRed: 0.53, green: 0.32, blue: 0.96, alpha: 0.85).setStroke(); arrow.stroke()

img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

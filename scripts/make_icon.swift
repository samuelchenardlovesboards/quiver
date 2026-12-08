// Draws Quiver's app icon: three arrows in a blue rounded square. Run: swift make_icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let path = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(path); ctx.clip()
let colors = [NSColor(srgbRed: 0.20, green: 0.46, blue: 0.86, alpha: 1).cgColor, NSColor(srgbRed: 0.07, green: 0.20, blue: 0.47, alpha: 1).cgColor] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: size / 2, y: rect.maxY), end: CGPoint(x: size / 2, y: rect.minY), options: [])
// Three arrows, fanned slightly, like arrows in a quiver.
func arrow(angle: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: size / 2, y: 300)
    ctx.rotate(by: angle)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(34); ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: 0, y: 0)); ctx.addLine(to: CGPoint(x: 0, y: 400)); ctx.strokePath()
    // head
    ctx.move(to: CGPoint(x: 0, y: 520)); ctx.addLine(to: CGPoint(x: -62, y: 390)); ctx.addLine(to: CGPoint(x: 62, y: 390)); ctx.closePath(); ctx.fillPath()
    // fletching
    ctx.setLineWidth(22)
    for dy in [CGFloat(20), 70] {
        ctx.move(to: CGPoint(x: 0, y: dy + 40)); ctx.addLine(to: CGPoint(x: -46, y: dy)); ctx.strokePath()
        ctx.move(to: CGPoint(x: 0, y: dy + 40)); ctx.addLine(to: CGPoint(x: 46, y: dy)); ctx.strokePath()
    }
    ctx.restoreGState()
}
arrow(angle: 0.30); arrow(angle: -0.30); arrow(angle: 0)
ctx.restoreGState()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

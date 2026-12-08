// Draws Quiver's app icon: a bold "Q" on a white rounded square, with a black arrow behind it.
// Run: swift scripts/make_icon.swift <out.png> [variant]
// Variants: blue (default, blue Q), black (near-black Q).
import AppKit

let args = CommandLine.arguments
let out = URL(fileURLWithPath: args.count > 1 ? args[1] : "icon.png")
let variant = args.count > 2 ? args[2] : "blue"
let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}
let ink = variant == "black" ? rgb(0x1C1C1E) : rgb(0x2F6FEB)

// White rounded square, the size macOS uses for app icons (824 in 1024), with a soft shadow
// and a faint edge so it holds its shape on a white desktop.
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: CGFloat(size) - 2 * inset, height: CGFloat(size) - 2 * inset)
let square = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.25))
ctx.addPath(square); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(square); ctx.clip()
let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [rgb(0xFFFFFF), rgb(0xF1F3F6)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: rect.maxY), end: CGPoint(x: 512, y: rect.minY), options: [])
ctx.addPath(square); ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.08)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

// The Q: SF Pro Rounded, heavy, centred on its own outline (not the font's line box).
let base = NSFont.systemFont(ofSize: 600, weight: .heavy)
let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 600) } ?? base
let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Q", attributes: [.font: font]))
let glyphPath = CGMutablePath()
for run in (CTLineGetGlyphRuns(line) as! [CTRun]) {
    var glyph = CGGlyph(); var pos = CGPoint.zero
    CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
    CTRunGetPositions(run, CFRange(location: 0, length: 1), &pos)
    if let p = CTFontCreatePathForGlyph(font as CTFont, glyph, nil) {
        glyphPath.addPath(p, transform: CGAffineTransform(translationX: pos.x, y: pos.y))
    }
}
let box = glyphPath.boundingBoxOfPath
// Optical centre: the tail hangs below, so centre the round part (the cap height), not the box.
let capBox = CGRect(x: box.minX, y: 0, width: box.width, height: font.capHeight)
let move = CGAffineTransform(translationX: CGFloat(size) / 2 - capBox.midX, y: CGFloat(size) / 2 - capBox.midY + 10)
let q = glyphPath.copy(using: [move]) ?? glyphPath

// The arrow: one diagonal from bottom left to top right, behind the Q.
let arrowInk = rgb(0x1C1C1E)
ctx.saveGState()
ctx.addPath(square); ctx.clip()
ctx.translateBy(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
ctx.rotate(by: .pi / 4)                       // 45°, pointing up and to the right
ctx.setFillColor(arrowInk)
ctx.setStrokeColor(arrowInk)
ctx.setLineCap(.round)
let half: CGFloat = 385                       // tail at -half, tip at +half
ctx.setLineWidth(34)
ctx.move(to: CGPoint(x: -half + 40, y: 0)); ctx.addLine(to: CGPoint(x: half - 90, y: 0)); ctx.strokePath()
// Head
let head = CGMutablePath()
head.move(to: CGPoint(x: half, y: 0))
head.addLine(to: CGPoint(x: half - 130, y: 68))
head.addLine(to: CGPoint(x: half - 130, y: -68))
head.closeSubpath()
ctx.addPath(head); ctx.fillPath()
// Fletching: two feathers on each side of the tail
for i in 0..<2 {
    let x0 = -half + CGFloat(i) * 62
    for side in [-1.0, 1.0] {
        let f = CGMutablePath()
        f.move(to: CGPoint(x: x0 + 70, y: 0))
        f.addLine(to: CGPoint(x: x0 + 20, y: CGFloat(side) * 52))
        f.addLine(to: CGPoint(x: x0 - 16, y: CGFloat(side) * 52))
        f.addLine(to: CGPoint(x: x0 + 34, y: 0))
        f.closeSubpath()
        ctx.addPath(f); ctx.fillPath()
    }
}
ctx.restoreGState()

// The Q on top, with a white edge so it stands clear of the arrow.
ctx.addPath(q)
ctx.setStrokeColor(rgb(0xFFFFFF)); ctx.setLineWidth(36); ctx.setLineJoin(.round)
ctx.strokePath()
ctx.addPath(q)
ctx.setFillColor(ink)
ctx.fillPath()

let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print(out.path)

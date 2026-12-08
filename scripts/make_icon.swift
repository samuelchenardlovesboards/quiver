// Draws Quiver's app icon: a flat, simple quiver with three arrows fanning out, on a rounded square.
// Run: swift scripts/make_icon.swift <out.png> [variant]
// Variants: blue (default), orange.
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

let (top, bottom, ink): (CGColor, CGColor, CGColor) = switch variant {
case "orange": (rgb(0xFF9F43), rgb(0xF2672E), rgb(0xFFFFFF))
case "outline": (rgb(0xFFFFFF), rgb(0xEEF1F5), rgb(0x2E6BE6))
default: (rgb(0x4C8DFF), rgb(0x2A5FD8), rgb(0xFFFFFF))
}

// Rounded square, the size macOS uses for app icons (824 in 1024), with a soft shadow.
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: CGFloat(size) - 2 * inset, height: CGFloat(size) - 2 * inset)
let square = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.3))
ctx.addPath(square); ctx.setFillColor(bottom); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(square); ctx.clip()
let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [top, bottom] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: rect.maxY), end: CGPoint(x: 512, y: rect.minY), options: [])
ctx.restoreGState()

// The quiver: a rounded body with three arrows fanning out of the top. Flat, one colour.
ctx.beginTransparencyLayer(auxiliaryInfo: nil)   // so cut-outs only cut the quiver
ctx.saveGState()
ctx.translateBy(x: 512, y: 450)
ctx.rotate(by: -0.12)
ctx.setFillColor(ink)
ctx.setStrokeColor(ink)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

// Arrows first, so the body sits over their shafts. They pivot from inside the body.
for angle in [0.30, 0.0, -0.30] {
    ctx.saveGState()
    ctx.translateBy(x: 0, y: -120)
    ctx.rotate(by: CGFloat(angle))
    let len: CGFloat = angle == 0 ? 470 : 440
    ctx.setLineWidth(28)
    ctx.move(to: .zero); ctx.addLine(to: CGPoint(x: 0, y: len - 40)); ctx.strokePath()
    // Flight: a straight-edged feather on each side, like an arrow's fletching.
    for side in [-1.0, 1.0] {
        let x = CGFloat(side)
        let f = CGMutablePath()
        f.move(to: CGPoint(x: 0, y: len - 140))
        f.addLine(to: CGPoint(x: x * 44, y: len - 104))
        f.addLine(to: CGPoint(x: x * 44, y: len))
        f.addLine(to: CGPoint(x: 0, y: len - 36))
        f.closeSubpath()
        ctx.addPath(f); ctx.fillPath()
    }
    ctx.restoreGState()
}

let body = CGRect(x: -130, y: -340, width: 260, height: 350)
// Round at the bottom, nearly square at the opening.
let bodyPath: CGPath = {
    let p = CGMutablePath()
    let r: CGFloat = 130, rt: CGFloat = 36
    p.move(to: CGPoint(x: body.minX, y: body.maxY - rt))
    p.addLine(to: CGPoint(x: body.minX, y: body.minY + r))
    p.addArc(tangent1End: CGPoint(x: body.minX, y: body.minY), tangent2End: CGPoint(x: body.midX, y: body.minY), radius: r)
    p.addArc(tangent1End: CGPoint(x: body.maxX, y: body.minY), tangent2End: CGPoint(x: body.maxX, y: body.minY + r), radius: r)
    p.addLine(to: CGPoint(x: body.maxX, y: body.maxY - rt))
    p.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY), tangent2End: CGPoint(x: body.maxX - rt, y: body.maxY), radius: rt)
    p.addLine(to: CGPoint(x: body.minX + rt, y: body.maxY))
    p.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY), tangent2End: CGPoint(x: body.minX, y: body.maxY - rt), radius: rt)
    p.closeSubpath()
    return p
}()
// A clear gap around the body so it stands apart from the shafts.
ctx.setBlendMode(.clear)
ctx.setLineWidth(36)
ctx.addPath(bodyPath); ctx.strokePath()
ctx.setBlendMode(.normal)
if variant == "outline" {
    ctx.setLineWidth(40); ctx.addPath(bodyPath); ctx.strokePath()
} else {
    ctx.addPath(bodyPath); ctx.fillPath()
    // One band near the top, cut out so it reads even at 16 px.
    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()
    ctx.setBlendMode(.clear)
    ctx.fill(CGRect(x: -150, y: -60, width: 300, height: 26))
    ctx.restoreGState()
}
ctx.restoreGState()
ctx.endTransparencyLayer()

let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print(out.path)

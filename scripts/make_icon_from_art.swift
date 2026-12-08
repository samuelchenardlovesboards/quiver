// Turns square artwork into Quiver's Mac app icon: the art is zoomed, clipped to the macOS
// rounded square (824 pt in a 1024 canvas, like system icons) and given a soft drop shadow.
// Run: swift scripts/make_icon_from_art.swift art/icon-art.png out.png [zoom]
// The art in art/icon-art.png was made with Stability's sketch-to-image model on Amazon Bedrock.
import AppKit

let args = CommandLine.arguments
guard args.count >= 3, let art = NSImage(contentsOfFile: args[1])?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    print("usage: make_icon_from_art.swift <art.png> <out.png> [zoom]"); exit(1)
}
let zoom = args.count > 3 ? CGFloat(Double(args[3]) ?? 1.15) : 1.15
let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: CGFloat(size) - 2 * inset, height: CGFloat(size) - 2 * inset)
let path = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath()
ctx.restoreGState()

/// The art's background colour, sampled left of centre (the subject sits in the middle).
func backgroundColor(of image: CGImage) -> CGColor {
    let px = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let w = CGFloat(image.width), h = CGFloat(image.height)
    px.draw(image, in: CGRect(x: -w * 0.22, y: -h * 0.5, width: w, height: h))
    let d = px.data!.assumingMemoryBound(to: UInt8.self)
    return CGColor(srgbRed: CGFloat(d[0]) / 255, green: CGFloat(d[1]) / 255, blue: CGFloat(d[2]) / 255, alpha: 1)
}

ctx.saveGState()
ctx.addPath(path); ctx.clip()
ctx.interpolationQuality = .high
// Fill with the art's own background colour, then lay the art on top with its outer ring faded
// out, so any darker edge in the art doesn't show in the icon's corners.
ctx.setFillColor(backgroundColor(of: art)); ctx.fill(rect)
let side = rect.width * zoom
let artRect = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
let mask = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1), CGColor(gray: 0, alpha: 1)] as CFArray, locations: [0, 0.62, 1])!
let c = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
mask.drawRadialGradient(fade, startCenter: c, startRadius: 0, endCenter: c, endRadius: side * 0.52, options: [])
ctx.saveGState()
ctx.clip(to: CGRect(x: 0, y: 0, width: size, height: size), mask: mask.makeImage()!)
ctx.draw(art, in: artRect)
ctx.restoreGState()
// A faint inner edge so the icon holds its shape on light and dark backgrounds.
ctx.addPath(path); ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.18)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

let out = URL(fileURLWithPath: args[2])
let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print(out.path)

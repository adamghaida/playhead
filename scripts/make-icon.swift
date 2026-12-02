import AppKit

// Renders the Playhead app icon into an .iconset directory.
// Usage: make-icon <output.iconset>

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    let accent = CGColor(red: 0.33, green: 1.0, blue: 0.76, alpha: 1)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Body
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.45))
    ctx.addPath(shape)
    ctx.setFillColor(CGColor(gray: 0.05, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let space = CGColorSpaceCreateDeviceRGB()
    let bg = CGGradient(colorsSpace: space, colors: [
        CGColor(red: 0.10, green: 0.13, blue: 0.15, alpha: 1), CGColor(red: 0.02, green: 0.03, blue: 0.04, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Grid
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.05))
    ctx.setLineWidth(3)
    var p: CGFloat = 100
    while p <= 924 {
        ctx.move(to: CGPoint(x: p, y: 100)); ctx.addLine(to: CGPoint(x: p, y: 924))
        ctx.move(to: CGPoint(x: 100, y: p)); ctx.addLine(to: CGPoint(x: 924, y: p))
        p += 103
    }
    ctx.strokePath()

    // Glow
    let glow = CGGradient(colorsSpace: space, colors: [
        CGColor(red: 0.33, green: 1.0, blue: 0.76, alpha: 0.32), CGColor(red: 0.33, green: 1.0, blue: 0.76, alpha: 0),
    ] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 540), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 540), endRadius: 420, options: [])

    // Timeline track + progress
    let track = CGRect(x: 220, y: 236, width: 584, height: 26)
    ctx.addPath(CGPath(roundedRect: track, cornerWidth: 13, cornerHeight: 13, transform: nil))
    ctx.setFillColor(CGColor(gray: 1, alpha: 0.16))
    ctx.fillPath()
    let progress = CGRect(x: 220, y: 236, width: 250, height: 26)
    ctx.addPath(CGPath(roundedRect: progress, cornerWidth: 13, cornerHeight: 13, transform: nil))
    ctx.setFillColor(accent)
    ctx.fillPath()

    // Playhead
    ctx.setShadow(offset: .zero, blur: 30, color: accent)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 458, y: 196, width: 24, height: 106), cornerWidth: 12, cornerHeight: 12, transform: nil))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fillPath()

    // Play triangle
    let tri = CGMutablePath()
    tri.move(to: CGPoint(x: 410, y: 400))
    tri.addLine(to: CGPoint(x: 410, y: 720))
    tri.addLine(to: CGPoint(x: 680, y: 560))
    tri.closeSubpath()
    ctx.setShadow(offset: .zero, blur: 60, color: accent)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(56)
    ctx.setStrokeColor(accent)
    ctx.setFillColor(accent)
    ctx.addPath(tri)
    ctx.drawPath(using: .fillStroke)
    ctx.restoreGState()

    // Rim
    ctx.addPath(shape)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
    ctx.setLineWidth(4)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
] {
    try render(px).write(to: out.appendingPathComponent("\(name).png"))
}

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

    // Marais: deep wine body, blush play mark, a thin timeline with its playhead.
    let blush = CGColor(red: 0.965, green: 0.710, blue: 0.765, alpha: 1)
    let cream = CGColor(red: 0.984, green: 0.929, blue: 0.910, alpha: 1)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(CGColor(red: 0.2, green: 0.06, blue: 0.11, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let space = CGColorSpaceCreateDeviceRGB()
    let bg = CGGradient(colorsSpace: space, colors: [
        CGColor(red: 0.33, green: 0.12, blue: 0.19, alpha: 1), CGColor(red: 0.18, green: 0.05, blue: 0.10, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Play mark
    let tri = CGMutablePath()
    tri.move(to: CGPoint(x: 408, y: 442))
    tri.addLine(to: CGPoint(x: 408, y: 730))
    tri.addLine(to: CGPoint(x: 656, y: 586))
    tri.closeSubpath()
    ctx.setLineJoin(.round)
    ctx.setLineWidth(44)
    ctx.setStrokeColor(blush)
    ctx.setFillColor(blush)
    ctx.addPath(tri)
    ctx.drawPath(using: .fillStroke)

    // Timeline
    ctx.addPath(CGPath(roundedRect: CGRect(x: 236, y: 282, width: 552, height: 12), cornerWidth: 6, cornerHeight: 6, transform: nil))
    ctx.setFillColor(CGColor(red: 0.984, green: 0.929, blue: 0.910, alpha: 0.22))
    ctx.fillPath()
    ctx.addPath(CGPath(roundedRect: CGRect(x: 236, y: 282, width: 230, height: 12), cornerWidth: 6, cornerHeight: 6, transform: nil))
    ctx.setFillColor(blush)
    ctx.fillPath()
    ctx.addPath(CGPath(roundedRect: CGRect(x: 458, y: 248, width: 16, height: 80), cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.setFillColor(cream)
    ctx.fillPath()
    ctx.restoreGState()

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

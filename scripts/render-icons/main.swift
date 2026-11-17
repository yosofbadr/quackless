import AppKit

// Usage: render-icons <iconset folder> <Raycast icon.png>. Run it through scripts/render-icons.sh.

func color(_ hex: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

/// Draws the icon in a 1024-point square. The yellow tile is `inset` from each edge.
func draw(_ context: CGContext, pixels: Int, inset: CGFloat, shadow: Bool) {
    let side = 1024 - 2 * inset
    context.saveGState()
    if shadow {
        let unit = CGFloat(pixels) / 1024 // Shadows are measured in pixels and ignore the drawing scale.
        context.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 24 * unit, color: CGColor(gray: 0, alpha: 0.3))
    }
    context.addPath(CGPath(roundedRect: CGRect(x: inset, y: inset, width: side, height: side),
                           cornerWidth: side * 0.225, cornerHeight: side * 0.225, transform: nil))
    context.setFillColor(color(0xFFCB2E))
    context.fillPath()
    context.restoreGState()

    // The shapes span 3 to 33 across and about 4 to 31 down, so 18 and 17.5 are their middle.
    let scale = side * 0.78 / QuacklessIcon.grid
    context.translateBy(x: 512 - 18 * scale, y: 512 - 17.5 * scale)
    context.scaleBy(x: scale, y: scale)
    let ink = color(0x1D2433)
    context.setLineCap(.round)
    context.setLineWidth(QuacklessIcon.bandWidth)
    context.setStrokeColor(ink)
    context.addPath(QuacklessIcon.band)
    context.strokePath()
    context.setFillColor(ink)
    context.addPath(QuacklessIcon.cups())
    context.fillPath()
    context.setFillColor(color(0xFF7A1A))
    context.addPath(QuacklessIcon.bill)
    context.fillPath()
}

func write(_ pixels: Int, inset: CGFloat, shadow: Bool, to url: URL) throws {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: scale, y: -scale)
    draw(context, pixels: pixels, inset: inset, shadow: shadow)
    try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!.write(to: url)
}

let iconset = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    try write(size, inset: 100, shadow: true, to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try write(size * 2, inset: 100, shadow: true, to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try write(512, inset: 32, shadow: false, to: URL(fileURLWithPath: CommandLine.arguments[2]))

import AppKit
// Draws the app icon: Snazzy-coloured rounded square with a prompt and a folder strip.
let out = CommandLine.arguments[1]
func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.09
    let r = NSRect(x: inset, y: inset, width: s - 2*inset, height: s - 2*inset)
    let bg = NSBezierPath(roundedRect: r, xRadius: s*0.2, yRadius: s*0.2)
    NSColor(srgbRed: 0x28/255, green: 0x2a/255, blue: 0x36/255, alpha: 1).setFill(); bg.fill()
    // sidebar strip
    let side = NSRect(x: r.minX, y: r.minY, width: r.width*0.28, height: r.height)
    NSGraphicsContext.current?.saveGraphicsState(); bg.addClip()
    NSColor(srgbRed: 0x1e/255, green: 0x1f/255, blue: 0x29/255, alpha: 1).setFill(); side.fill()
    let colors: [NSColor] = [NSColor(srgbRed: 0x57/255, green: 0xc7/255, blue: 1, alpha: 1), NSColor(srgbRed: 0xff/255, green: 0x6a/255, blue: 0xc1/255, alpha: 1), NSColor(srgbRed: 0x5a/255, green: 0xf7/255, blue: 0x8e/255, alpha: 1)]
    for (i, c) in colors.enumerated() {
        let y = r.maxY - r.height*0.2 - CGFloat(i) * r.height*0.15
        c.setFill(); NSBezierPath(roundedRect: NSRect(x: side.minX + side.width*0.2, y: y, width: side.width*0.6, height: r.height*0.08), xRadius: s*0.015, yRadius: s*0.015).fill()
    }
    NSGraphicsContext.current?.restoreGraphicsState()
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: s*0.26, weight: .bold), .foregroundColor: NSColor(srgbRed: 0x5a/255, green: 0xf7/255, blue: 0x8e/255, alpha: 1)]
    (">_" as NSString).draw(at: NSPoint(x: r.minX + r.width*0.36, y: r.midY - s*0.16), withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (name, px) in [("16x16",16),("16x16@2x",32),("32x32",32),("32x32@2x",64),("128x128",128),("128x128@2x",256),("256x256",256),("256x256@2x",512),("512x512",512),("512x512@2x",1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}

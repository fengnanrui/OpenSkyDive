import AppKit

let root = URL(fileURLWithPath: ".build/OpenSkyDive.iconset")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
for width in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let n = width * factor
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(n) / 100, y: CGFloat(n) / 100)
        let square = NSBezierPath(roundedRect: NSRect(x: 6, y: 6, width: 88, height: 88), xRadius: 20, yRadius: 20)
        NSGradient(starting: NSColor(srgbRed: 0.04, green: 0.74, blue: 0.69, alpha: 1),
                   ending: NSColor(srgbRed: 0.01, green: 0.29, blue: 0.31, alpha: 1))!.draw(in: square, angle: -55)
        func wing(_ points: [(Int,Int)], color: NSColor) {
            let path = NSBezierPath()
            for (idx, pair) in points.enumerated() {
                let point = NSPoint(x: pair.0, y: pair.1)
                if idx == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            path.close()
            color.setFill()
            path.fill()
        }
        wing([(19,54),(79,78),(44,43)], color: .white)
        wing([(47,40),(79,78),(59,19)], color: NSColor(srgbRed: 0.65, green: 1, blue: 0.92, alpha: 1))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(width)x\(width)" + (factor == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(name))
    }
}

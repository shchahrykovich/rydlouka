import AppKit

/// The sidebar's sign for a Claude session: the spark the status bar's Usage battery shows, in its clay color, so the
/// row does not tint it like its SF Symbols.
enum SparkGlyph {
    static func image(side: CGFloat = 14) -> NSImage {
        // flipped, so the rays turn the way they do in a SwiftUI canvas
        NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            let k = rect.width / 16
            let center = NSPoint(x: 8 * k, y: 8 * k)
            clay.setStroke()
            for (index, length) in [7.4, 5.6, 7.0, 6.0, 7.6, 5.4, 6.8, 6.2, 7.5, 5.7, 7.1, 6.1].enumerated() {
                let angle = Double(index * 30 + 12) * .pi / 180
                let ray = NSBezierPath()
                ray.lineWidth = 1.75 * k
                ray.lineCapStyle = .round
                ray.move(to: NSPoint(x: center.x + cos(angle) * 0.8 * k, y: center.y + sin(angle) * 0.8 * k))
                ray.line(to: NSPoint(x: center.x + cos(angle) * length * k, y: center.y + sin(angle) * length * k))
                ray.stroke()
            }
            return true
        }
    }

    /// The spark as a row icon file: `IconStore` takes a PNG, and a remote viewer fetches the same file.
    static func png(pixels: Int = 64) -> Data? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image(side: CGFloat(pixels)).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }

    private static let clay = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
}

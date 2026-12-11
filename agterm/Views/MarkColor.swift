import AppKit
import CoreImage

/// The colors of the marks beside a name, quiet enough to look at all day and still told apart at a glance.
enum MarkColor {
    static let messages = NSColor(srgbRed: 0.30, green: 0.38, blue: 0.49, alpha: 1)
    static let notifications = NSColor(srgbRed: 0.62, green: 0.33, blue: 0.30, alpha: 1)
    static let waiting = NSColor(srgbRed: 0.79, green: 0.60, blue: 0.36, alpha: 1)
    static let done = NSColor(srgbRed: 0.56, green: 0.68, blue: 0.49, alpha: 1)
    static let count = NSColor(srgbRed: 0.91, green: 0.93, blue: 0.95, alpha: 1)
}

extension NSImage {
    /// The same picture with part of its color taken out, at the two pixels a point that a row shows; itself when it cannot be drawn.
    func muted(saturation: Double) -> NSImage {
        let pixels = NSSize(width: size.width * 2, height: size.height * 2)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return self }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw(in: NSRect(origin: .zero, size: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard let drawn = CIImage(bitmapImageRep: bitmap) else { return self }
        let quiet = drawn.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation])
        guard let picture = CIContext().createCGImage(quiet, from: drawn.extent) else { return self }
        let image = NSImage(cgImage: picture, size: size)
        image.isTemplate = isTemplate
        return image
    }
}

import AppKit

/// The sidebar's sign for a Claude session: tapered rays around a small center, as a template image so the row tints
/// it like its SF Symbols. No SF Symbol has this shape; `asterisk` read as a plain star.
enum SparkGlyph {
    static func image(side: CGFloat = 13) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let radius = rect.width / 2
            let rays = 10
            for index in 0..<rays {
                let angle = CGFloat(index) * 2 * .pi / CGFloat(rays) + .pi / 2
                let length = radius * (index.isMultiple(of: 2) ? 1 : 0.8)
                let halfBase = radius * 0.13
                let ray = NSBezierPath()
                ray.move(to: NSPoint(x: -halfBase, y: 0))
                ray.line(to: NSPoint(x: 0, y: length))
                ray.line(to: NSPoint(x: halfBase, y: 0))
                ray.close()
                var turn = AffineTransform(translationByX: center.x, byY: center.y)
                turn.rotate(byRadians: angle - .pi / 2)
                ray.transform(using: turn)
                ray.fill()
            }
            let core = radius * 0.24
            NSBezierPath(ovalIn: NSRect(x: center.x - core, y: center.y - core, width: 2 * core, height: 2 * core)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}

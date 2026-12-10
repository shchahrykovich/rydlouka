import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/// Scales a PNG down to what a sidebar row icon may be. A target of its own, because agtermCore imports no CoreGraphics.
public enum IconImage {
    /// The data as it is when it fits, is no PNG, or cannot be read; its check then says what is wrong.
    public static func fitted(_ data: Data, maxPixels: Int, maxBytes: Int) -> Data {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetType(source) as String? == "public.png",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return data }
        let longest = max(width, height)
        guard longest > maxPixels || data.count > maxBytes else { return data }
        // a row icon is 16 points, so the smallest of these is still sharp
        for side in [maxPixels, 256, 128, 64] where side < longest || side == maxPixels {
            if let smaller = scaled(source, to: min(side, longest)), smaller.count <= maxBytes { return smaller }
        }
        #endif
        return data
    }

    #if canImport(ImageIO)
    private static func scaled(_ source: CGImageSource, to side: Int) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
    #endif
}

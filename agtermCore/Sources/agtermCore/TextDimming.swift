import Foundation

/// How far a text color can fade into a theme's background and stay readable.
public enum TextDimming {
    /// The WCAG ratio for body text.
    static let readableContrast = 4.5

    public struct RGB: Equatable, Sendable {
        let red, green, blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    /// `wanted`, or the smallest opacity above it that keeps the text readable; 1 when the theme itself is below that.
    public static func opacity(_ wanted: Double, of text: RGB, on background: RGB) -> Double {
        var opacity = wanted
        while opacity < 1, contrast(blend(text, over: background, opacity), background) < readableContrast { opacity += 0.05 }
        return min(1, opacity)
    }

    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (first, second) = (luminance(a), luminance(b))
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private static func blend(_ text: RGB, over background: RGB, _ opacity: Double) -> RGB {
        func mix(_ a: Double, _ b: Double) -> Double { a * opacity + b * (1 - opacity) }
        return RGB(red: mix(text.red, background.red), green: mix(text.green, background.green), blue: mix(text.blue, background.blue))
    }

    private static func luminance(_ color: RGB) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }
}

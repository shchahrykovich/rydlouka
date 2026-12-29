/// PageStyle is how a reading page, a markdown or text file agterm renders, is set: Settings ▸ Pages and
/// `page.style`. A web page gets every value as a custom property of the theme stylesheet, where `page.css` owns
/// the look; the Mac's native page reads them through `NativeTextTheme`.
public struct PageStyle: Equatable, Sendable {
    /// Tone is the page's colors: the terminal theme's, or a fixed warm dark or paper set that replaces them.
    public enum Tone: String, CaseIterable, Sendable {
        case theme, warm, paper
    }

    /// Width is the text column of a markdown page, in characters of its own size; a text page fills the view.
    public enum Width: String, CaseIterable, Sendable {
        case narrow, wide
    }

    public enum Font: String, CaseIterable, Sendable {
        case sans, serif
    }

    /// Size is a markdown page's body text; the page zoom still scales it.
    public enum Size: String, CaseIterable, Sendable {
        case small, medium, large
    }

    public var tone: Tone
    public var width: Width
    public var font: Font
    public var size: Size

    public init(tone: Tone = .theme, width: Width = .narrow, font: Font = .sans, size: Size = .medium) {
        self.tone = tone
        self.width = width
        self.font = font
        self.size = size
    }

    /// measure is the width of the text column, in multiples of `points`.
    public var measure: Int { width == .narrow ? 39 : 55 }

    /// points is the body text's size before the page zoom.
    public var points: Int {
        switch size {
        case .small: 15
        case .medium: 16
        case .large: 18
        }
    }

    /// properties are the custom properties `page.css` reads; the values are fixed here, so none can close the
    /// single-quoted string the theme script carries them in.
    var properties: String {
        let family = font == .sans ? "-apple-system, BlinkMacSystemFont, \"Helvetica Neue\", sans-serif"
            : "Charter, \"Iowan Old Style\", Georgia, serif"
        let paint = tone.colors.map { "--agterm-page-paint: \($0.background); " } ?? ""
        return "--agterm-page-measure: \(measure)em; --agterm-page-font: \(family); --agterm-page-size: \(points)px; \(paint)"
    }
}

extension PageStyle.Tone {
    /// colors replace the terminal theme on a reading page, nil for `theme`. Each palette fills the 16 ANSI slots
    /// because `page.css` and `text.css` take accents, code and search marks from them.
    var colors: HtmlOverlayTheme? {
        switch self {
        case .theme:
            nil
        case .warm:
            HtmlOverlayTheme(background: "#262521", foreground: "#dcd5c6", dark: true, palette: [
                "#262521", "#d0705f", "#9fb36a", "#d9b45a", "#7f9fc4", "#c08fb8", "#76b3a8", "#dcd5c6",
                "#6b665c", "#e08a76", "#b5c77f", "#e2c27a", "#9db6d4", "#d3a5cb", "#8fc7bc", "#eee7d8"])
        case .paper:
            HtmlOverlayTheme(background: "#f3f0e8", foreground: "#2b2a27", dark: false, palette: [
                "#2b2a27", "#b0392e", "#3f7a2e", "#8a6a10", "#2f5f9a", "#7d3f8f", "#1f6f7a", "#f3f0e8",
                "#8a857a", "#c4483b", "#4b8a36", "#9a7410", "#2f5f9a", "#8d4c9e", "#24808c", "#ffffff"])
        }
    }
}

extension PageStyle {
    /// Change is the parts `page.style` sets; a nil part keeps the current one.
    public struct Change: Equatable, Sendable {
        public var tone: Tone?
        public var width: Width?
        public var font: Font?
        public var size: Size?

        public init(tone: Tone? = nil, width: Width? = nil, font: Font? = nil, size: Size? = nil) {
            self.tone = tone
            self.width = width
            self.font = font
            self.size = size
        }

        public var isEmpty: Bool { self == Change() }

        public func applied(to style: PageStyle) -> PageStyle {
            PageStyle(tone: tone ?? style.tone, width: width ?? style.width, font: font ?? style.font, size: size ?? style.size)
        }
    }

    /// summary is the reply text of `page.style`.
    public var summary: String { "tone \(tone.rawValue), width \(width.rawValue), font \(font.rawValue), size \(size.rawValue)" }
}

/// ControlPageStyle carries `page.style`'s parts on the wire, raw `PageStyle` values, and reads them back as
/// top-level `tree.pageStyle`, always whole there.
public struct ControlPageStyle: Codable, Sendable, Equatable {
    public var tone: String?
    public var width: String?
    public var font: String?
    public var size: String?

    public init(tone: String? = nil, width: String? = nil, font: String? = nil, size: String? = nil) {
        self.tone = tone
        self.width = width
        self.font = font
        self.size = size
    }

    public init(_ style: PageStyle) {
        self.init(tone: style.tone.rawValue, width: style.width.rawValue, font: style.font.rawValue, size: style.size.rawValue)
    }
}

extension AppSettings {
    /// effectivePageStyle resolves each part to its default when it is nil or a value this build does not know.
    public var effectivePageStyle: PageStyle {
        get {
            let fallback = PageStyle()
            return PageStyle(tone: pageTone.flatMap(PageStyle.Tone.init(rawValue:)) ?? fallback.tone,
                             width: pageWidth.flatMap(PageStyle.Width.init(rawValue:)) ?? fallback.width,
                             font: pageFont.flatMap(PageStyle.Font.init(rawValue:)) ?? fallback.font,
                             size: pageSize.flatMap(PageStyle.Size.init(rawValue:)) ?? fallback.size)
        }
        set {
            let fallback = PageStyle()
            pageTone = newValue.tone == fallback.tone ? nil : newValue.tone.rawValue
            pageWidth = newValue.width == fallback.width ? nil : newValue.width.rawValue
            pageFont = newValue.font == fallback.font ? nil : newValue.font.rawValue
            pageSize = newValue.size == fallback.size ? nil : newValue.size.rawValue
        }
    }
}

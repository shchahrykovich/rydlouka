import Foundation

/// A sidebar row's own icon (`workspace.icon`, `session.icon`): up to four images, one per state and theme, each
/// the name of a file in `IconStore`. Marked is a workspace in the focus set or a flagged session.
public struct RowIcon: Codable, Sendable, Equatable {
    public var normalLight: String?
    public var normalDark: String?
    public var markedLight: String?
    public var markedDark: String?

    public init(normalLight: String? = nil, normalDark: String? = nil, markedLight: String? = nil, markedDark: String? = nil) {
        self.normalLight = normalLight
        self.normalDark = normalDark
        self.markedLight = markedLight
        self.markedDark = markedDark
    }

    /// The image a row shows: the state's image for the theme, else the state's other one. Nil means the built-in
    /// glyph for that state, so a marked row with no marked image keeps the built-in marker.
    public func imageName(marked: Bool, dark: Bool) -> String? {
        let (light, darkName) = marked ? (markedLight, markedDark) : (normalLight, normalDark)
        return dark ? (darkName ?? light) : (light ?? darkName)
    }

    public subscript(variant: RowIconVariant) -> String? {
        get {
            switch variant {
            case .normalLight: normalLight
            case .normalDark: normalDark
            case .markedLight: markedLight
            case .markedDark: markedDark
            }
        }
        set {
            switch variant {
            case .normalLight: normalLight = newValue
            case .normalDark: normalDark = newValue
            case .markedLight: markedLight = newValue
            case .markedDark: markedDark = newValue
            }
        }
    }

    public var names: [String] { RowIconVariant.allCases.compactMap { self[$0] } }

    /// orNil is nil for an icon with no image, the form a row stores; the catalog sends that as an empty icon.
    public var orNil: RowIcon? { names.isEmpty ? nil : self }

    /// applying returns the icon after `update`, nil once no image is left.
    public static func applying(_ update: ControlIconUpdate, to icon: RowIcon?) -> RowIcon? {
        var next = icon ?? RowIcon()
        switch update {
        case .set(let name, let variants): for variant in variants { next[variant] = name }
        case .clear(let variants): for variant in variants { next[variant] = nil }
        }
        return next.names.isEmpty ? nil : next
    }

    /// Decodes each name through `IconStore.isValidName`, so a hand-edited file cannot point a row outside the folder.
    enum CodingKeys: String, CodingKey {
        case normalLight, normalDark, markedLight, markedDark
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func name(_ key: CodingKeys) -> String? {
            let value: String? = (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil
            return value.flatMap { IconStore.isValidName($0) ? $0 : nil }
        }
        self.init(normalLight: name(.normalLight), normalDark: name(.normalDark),
                  markedLight: name(.markedLight), markedDark: name(.markedDark))
    }
}

public enum RowIconVariant: String, CaseIterable, Sendable, Hashable {
    case normalLight, normalDark, markedLight, markedDark

    public var marked: Bool { self == .markedLight || self == .markedDark }
    public var dark: Bool { self == .normalDark || self == .markedDark }

    /// variants selects by state and theme; a nil term takes both.
    public static func variants(marked: Bool?, dark: Bool?) -> Set<RowIconVariant> {
        Set(allCases.filter { (marked == nil || $0.marked == marked) && (dark == nil || $0.dark == dark) })
    }
}

/// A parsed `workspace.icon`/`session.icon` request: an image already in the store, or a clear.
public enum ControlIconUpdate: Equatable, Sendable {
    case set(String, variants: Set<RowIconVariant>)
    case clear(Set<RowIconVariant>)

    /// The wire spellings of `ControlArgs.iconState` and `iconTheme`.
    public static let states = ["normal", "marked"]
    public static let themes = ["light", "dark"]
}

/// A checked `workspace.icon`/`session.icon` request before its image is stored: what a server window forwards and a
/// host stores. A nil term selects both of its kind; a set with no state means the normal state.
public struct RowIconRequest: Equatable, Sendable {
    /// image is the SVG or PNG a set stores, nil for a clear.
    public var image: Data?
    public var marked: Bool?
    public var dark: Bool?

    public init(image: Data?, marked: Bool? = nil, dark: Bool? = nil) {
        self.image = image
        self.marked = marked
        self.dark = dark
    }

    /// parse checks the arguments and the image's format; `command` names the refusal.
    public static func parse(_ args: ControlArgs?, command: String) -> Result<RowIconRequest, RowIconRejection> {
        let marked: Bool?
        switch args?.iconState {
        case nil: marked = nil
        case "normal": marked = false
        case "marked": marked = true
        case let other?: return .failure(RowIconRejection("invalid icon state: \(other) (normal|marked)"))
        }
        let dark: Bool?
        switch args?.iconTheme {
        case nil: dark = nil
        case "light": dark = false
        case "dark": dark = true
        case let other?: return .failure(RowIconRejection("invalid icon theme: \(other) (light|dark)"))
        }
        switch args?.mode {
        case "set":
            guard let encoded = args?.iconData else { return .failure(RowIconRejection("\(command) set requires an image")) }
            guard let data = Data(base64Encoded: encoded) else { return .failure(RowIconRejection("\(command) set: the image is not base64")) }
            return RowIconFormat.detect(data).map { _ in RowIconRequest(image: data, marked: marked, dark: dark) }
        case "clear":
            guard args?.iconData == nil else { return .failure(RowIconRejection("\(command) clear takes no image")) }
            return .success(RowIconRequest(image: nil, marked: marked, dark: dark))
        default:
            return .failure(RowIconRejection("invalid icon mode: \(args?.mode ?? "") (set|clear)"))
        }
    }

    /// update stores the image of a set in `store` and names the images it touches.
    public func update(in store: IconStore) -> Result<ControlIconUpdate, RowIconRejection> {
        guard let image else { return .success(.clear(RowIconVariant.variants(marked: marked, dark: dark))) }
        let variants = RowIconVariant.variants(marked: marked ?? false, dark: dark)
        return store.put(image).map { .set($0, variants: variants) }
    }

    /// words are `agtermctl session icon`'s and `workspace icon`'s mode and flags, the image inline.
    public var words: [String] {
        (image.map { ["set", "--data=" + $0.base64EncodedString()] } ?? ["clear"])
            + (marked.map { ["--state=" + ($0 ? "marked" : "normal")] } ?? [])
            + (dark.map { ["--theme=" + ($0 ? "dark" : "light")] } ?? [])
    }
}

/// The image formats a row icon accepts, told apart by content rather than by a file's name.
public enum RowIconFormat: String, Sendable {
    case svg, png

    public static let maxBytes = 32 * 1024
    public static let maxPixels = 512

    /// detect accepts a PNG by signature, within `maxPixels` a side, or UTF-8 text whose first element is `<svg`.
    public static func detect(_ data: Data) -> Result<RowIconFormat, RowIconRejection> {
        guard !data.isEmpty else { return .failure(RowIconRejection("the image is empty")) }
        guard data.count <= maxBytes else {
            return .failure(RowIconRejection("the image is \(data.count) bytes; the limit is \(maxBytes)"))
        }
        let bytes = [UInt8](data)
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            guard bytes.count >= 24 else { return .failure(RowIconRejection("the PNG is truncated")) }
            let width = bytes[16..<20].reduce(0) { $0 << 8 | Int($1) }
            let height = bytes[20..<24].reduce(0) { $0 << 8 | Int($1) }
            guard width > 0, height > 0, width <= maxPixels, height <= maxPixels else {
                return .failure(RowIconRejection("the PNG is \(width)x\(height); the limit is \(maxPixels)x\(maxPixels)"))
            }
            return .success(.png)
        }
        guard let text = String(data: data, encoding: .utf8), firstElement(of: text) == "svg" else {
            return .failure(RowIconRejection("the image is neither SVG nor PNG"))
        }
        return .success(.svg)
    }

    /// firstElement skips the XML declaration, processing instructions, comments and a doctype.
    static func firstElement(of text: String) -> String? {
        var rest = Substring(text).drop { $0.isWhitespace || $0 == "\u{FEFF}" }
        while rest.hasPrefix("<") {
            if rest.hasPrefix("<?") || rest.hasPrefix("<!--") || rest.hasPrefix("<!") {
                let end = rest.hasPrefix("<!--") ? "-->" : ">"
                guard let range = rest.range(of: end) else { return nil }
                rest = rest[range.upperBound...].drop { $0.isWhitespace }
                continue
            }
            let name = rest.dropFirst().prefix { !$0.isWhitespace && $0 != ">" && $0 != "/" }
            return name.lowercased()
        }
        return nil
    }
}

public struct RowIconRejection: Error, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

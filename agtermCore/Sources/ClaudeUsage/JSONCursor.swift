import Foundation

/// Walks JSON text in place. Transcripts are gigabytes and most of a line is content nobody reads, so a value
/// that is not needed is skipped without being decoded.
struct JSONCursor {
    let base: UnsafePointer<UInt8>
    let end: Int
    var at: Int

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        // an empty buffer may have no address; `end` 0 keeps the pointer unread
        base = bytes.baseAddress ?? UnsafePointer(bitPattern: 1)!
        end = bytes.count
        at = 0
    }

    private init(base: UnsafePointer<UInt8>, range: Range<Int>) {
        self.base = base
        end = range.upperBound
        at = range.lowerBound
    }

    func cursor(over range: Range<Int>) -> JSONCursor { JSONCursor(base: base, range: range) }

    mutating func skipSpace() {
        while at < end, base[at] == 0x20 || base[at] == 0x0A || base[at] == 0x0D || base[at] == 0x09 { at += 1 }
    }

    mutating func take(_ byte: UInt8) -> Bool {
        skipSpace()
        guard at < end, base[at] == byte else { return false }
        at += 1
        return true
    }

    /// The bytes between the quotes of the string at the cursor, escapes left as they are.
    mutating func rawString() -> Range<Int>? {
        guard take(UInt8(ascii: "\"")) else { return nil }
        let start = at
        while at < end {
            guard let found = memchr(base + at, 0x22, end - at) else { return nil }
            let quote = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            at = quote + 1
            var slashes = 0
            while quote - slashes > start, base[quote - slashes - 1] == 0x5C { slashes += 1 }
            if slashes % 2 == 0 { return start ..< quote }
        }
        return nil
    }

    mutating func string() -> String? { rawString().map(decode) }

    func decode(_ range: Range<Int>) -> String {
        let bytes = UnsafeBufferPointer(start: base + range.lowerBound, count: range.count)
        guard !range.isEmpty, memchr(base + range.lowerBound, 0x5C, range.count) != nil else { return String(decoding: bytes, as: UTF8.self) }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            guard bytes[i] == 0x5C, i + 1 < bytes.count else {
                out.append(bytes[i])
                i += 1
                continue
            }
            i += 2
            switch bytes[i - 1] {
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "t"): out.append(0x09)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "u"):
                guard var code = Self.hex4(bytes, i) else { break }
                i += 4
                if (0xD800 ..< 0xDC00).contains(code), i + 1 < bytes.count, bytes[i] == 0x5C, bytes[i + 1] == UInt8(ascii: "u"),
                   let low = Self.hex4(bytes, i + 2), (0xDC00 ..< 0xE000).contains(low) {
                    code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                    i += 6
                }
                out.append(contentsOf: String(Unicode.Scalar(code) ?? "\u{FFFD}").utf8)
            default: out.append(bytes[i - 1])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func hex4(_ bytes: UnsafeBufferPointer<UInt8>, _ from: Int) -> UInt32? {
        guard from + 4 <= bytes.count else { return nil }
        var value: UInt32 = 0
        for byte in bytes[from ..< from + 4] {
            guard let digit = Character(Unicode.Scalar(byte)).hexDigitValue else { return nil }
            value = value << 4 | UInt32(digit)
        }
        return value
    }

    /// Steps over one value and returns its bytes; nil when the text ends inside it.
    mutating func skipValue() -> Range<Int>? {
        skipSpace()
        guard at < end else { return nil }
        let start = at
        switch base[at] {
        case UInt8(ascii: "\""):
            guard rawString() != nil else { return nil }
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            var depth = 0
            repeat {
                guard at < end else { return nil }
                switch base[at] {
                case UInt8(ascii: "\""):
                    guard rawString() != nil else { return nil }
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                default: break
                }
                at += 1
            } while depth > 0
        default:
            while at < end, !Self.endsScalar(base[at]) { at += 1 }
            guard at > start else { return nil }
        }
        return start ..< at
    }

    private static func endsScalar(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: ",") || byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") || byte <= 0x20
    }

    /// Visits the fields of the object at the cursor with each key and its value's bytes.
    /// Returns false when the text is not a whole object.
    mutating func fields(_ visit: (JSONKey, Range<Int>) -> Void) -> Bool {
        guard take(UInt8(ascii: "{")) else { return false }
        if take(UInt8(ascii: "}")) { return true }
        while true {
            skipSpace()
            guard let key = rawString(), take(UInt8(ascii: ":")), let value = skipValue() else { return false }
            visit(JSONKey(bytes: UnsafeBufferPointer(start: base + key.lowerBound, count: key.count)), value)
            if take(UInt8(ascii: "}")) { return true }
            guard take(UInt8(ascii: ",")) else { return false }
        }
    }

    func text(_ range: Range<Int>) -> String? {
        var inner = cursor(over: range)
        return inner.string()
    }

    func isTrue(_ range: Range<Int>) -> Bool { range.count == 4 && base[range.lowerBound] == UInt8(ascii: "t") }

    /// A whole number that is not negative; token counts are nothing else.
    func count(_ range: Range<Int>) -> Int {
        var value = 0
        for i in range {
            guard (0x30 ... 0x39).contains(base[i]) else { return value }
            let (product, overflow) = value.multipliedReportingOverflow(by: 10)
            if overflow { return 0 }
            value = product + Int(base[i] - 0x30)
        }
        return value
    }

    func contains(_ text: String, in range: Range<Int>) -> Bool {
        var text = text
        return text.withUTF8 { needle in
            guard let start = needle.baseAddress, !needle.isEmpty else { return true }
            return memmem(base + range.lowerBound, range.count, start, needle.count) != nil
        }
    }
}

/// An object key compared without making a `String` of it.
struct JSONKey {
    let bytes: UnsafeBufferPointer<UInt8>

    static func ~= (pattern: StaticString, key: JSONKey) -> Bool {
        key.bytes.count == pattern.utf8CodeUnitCount && memcmp(key.bytes.baseAddress ?? pattern.utf8Start, pattern.utf8Start, key.bytes.count) == 0
    }
}

/// A decoded JSON value, for the records whose content is read in full.
enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// nil when `bytes` are not exactly one JSON value.
    static func parse(_ bytes: UnsafeBufferPointer<UInt8>) -> JSONValue? {
        var cursor = JSONCursor(bytes)
        guard let value = cursor.value(depth: 0) else { return nil }
        cursor.skipSpace()
        return cursor.at == cursor.end ? value : nil
    }

    static func parse(_ text: String) -> JSONValue? {
        var text = text
        return text.withUTF8 { parse($0) }
    }

    subscript(key: String) -> JSONValue {
        guard case let .object(fields) = self else { return .null }
        return fields[key] ?? .null
    }

    var string: String? {
        guard case let .string(text) = self else { return nil }
        return text
    }

    var items: [JSONValue]? {
        guard case let .array(items) = self else { return nil }
        return items
    }

    var bool: Bool? {
        guard case let .bool(value) = self else { return nil }
        return value
    }

    /// A whole number that is not negative.
    var count: Int? {
        guard case let .number(value) = self, value >= 0, value < 9e15, value == value.rounded() else { return nil }
        return Int(value)
    }

    /// The value as compact JSON, its keys in order.
    var compactText: String {
        switch self {
        case .null: return "null"
        case let .bool(value): return value ? "true" : "false"
        case let .number(value): return value == value.rounded() && abs(value) < 9e15 ? String(Int(value)) : String(value)
        case let .string(text): return Self.quoted(text)
        case let .array(items): return "[" + items.map(\.compactText).joined(separator: ",") + "]"
        case let .object(fields):
            return "{" + fields.sorted { $0.key < $1.key }.map { Self.quoted($0.key) + ":" + $0.value.compactText }.joined(separator: ",") + "}"
        }
    }

    private static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"", "\\": out += "\\\(scalar)"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}

extension JSONCursor {
    /// Deeper nesting than any tool input; it keeps a hostile line from exhausting the stack.
    private static let maxDepth = 128

    mutating func value(depth: Int) -> JSONValue? {
        guard depth < Self.maxDepth else { return nil }
        skipSpace()
        guard at < end else { return nil }
        switch base[at] {
        case UInt8(ascii: "\""): return string().map(JSONValue.string)
        case UInt8(ascii: "{"): return object(depth: depth)
        case UInt8(ascii: "["): return array(depth: depth)
        default:
            guard let range = skipValue() else { return nil }
            switch String(decoding: UnsafeBufferPointer(start: base + range.lowerBound, count: range.count), as: UTF8.self) {
            case "null": return .null
            case "true": return .bool(true)
            case "false": return .bool(false)
            case let text: return Double(text).map(JSONValue.number)
            }
        }
    }

    private mutating func object(depth: Int) -> JSONValue? {
        at += 1
        var fields: [String: JSONValue] = [:]
        if take(UInt8(ascii: "}")) { return .object(fields) }
        while true {
            guard let key = string(), take(UInt8(ascii: ":")), let value = value(depth: depth + 1) else { return nil }
            fields[key] = value
            if take(UInt8(ascii: "}")) { return .object(fields) }
            guard take(UInt8(ascii: ",")) else { return nil }
        }
    }

    private mutating func array(depth: Int) -> JSONValue? {
        at += 1
        var items: [JSONValue] = []
        if take(UInt8(ascii: "]")) { return .array(items) }
        while true {
            guard let value = value(depth: depth + 1) else { return nil }
            items.append(value)
            if take(UInt8(ascii: "]")) { return .array(items) }
            guard take(UInt8(ascii: ",")) else { return nil }
        }
    }
}

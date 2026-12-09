import Foundation

/// The texts of transcript records: shortened for a list, and cleaned of what Claude Code adds around a prompt.
enum TranscriptText {
    static let promptLength = 300

    /// `text` on one line, cut to `limit` characters with `…` at the end.
    static func clip(_ text: String, _ limit: Int) -> String {
        var out = String.UnicodeScalarView()
        var count = 0
        var gap = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                gap = count > 0
                continue
            }
            if gap {
                out.append(" ")
                count += 1
                gap = false
            }
            out.append(scalar)
            count += 1
            if count > limit { return String(String.UnicodeScalarView(out.prefix(limit - 1))) + "…" }
        }
        return String(out)
    }

    /// The last `limit` characters, with `…` in front when cut: a path's file name says more than its start.
    static func clipStart(_ text: String, _ limit: Int) -> String {
        let scalars = text.unicodeScalars
        guard scalars.count > limit else { return text }
        return "…" + String(String.UnicodeScalarView(scalars.suffix(limit - 1)))
    }

    static func trimmed(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
              let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return "" }
        return String(scalars[first ... last])
    }

    static func between(_ text: String, _ open: String, _ close: String) -> String? {
        guard let start = text.range(of: open, options: .literal),
              let end = text.range(of: close, options: .literal, range: start.upperBound ..< text.endIndex) else { return nil }
        return String(text[start.upperBound ..< end.lowerBound])
    }

    /// The texts of a message's `content`, each text block on its own line; nil when it has none.
    static func joinedText(_ content: JSONValue) -> String? {
        switch content {
        case let .string(text): return text
        case let .array(parts):
            let texts = parts.filter { $0["type"].string == "text" }.compactMap { $0["text"].string }
            return texts.isEmpty ? nil : texts.joined(separator: "\n")
        default: return nil
        }
    }

    private static let addedByClaudeCode = [
        "<local-command-", "<bash-stdout>", "<bash-stderr>", "<system-reminder>", "<task-notification>", "[Request interrupted",
        "Caveat: The messages below",
    ]

    /// What a person typed, from a user message's `content`; nil for tool results and for text Claude Code adds.
    static func prompt(_ content: JSONValue) -> String? {
        guard let joined = joinedText(content) else { return nil }
        let text = trimmed(joined)
        if let raw = between(text, "<command-name>", "</command-name>") {
            let name = trimmed(raw)
            let args = trimmed(between(text, "<command-args>", "</command-args>") ?? "")
            return clip((name.hasPrefix("/") ? name : "/" + name) + (args.isEmpty ? "" : " " + args), promptLength)
        }
        if let command = between(text, "<bash-input>", "</bash-input>") { return clip("! " + trimmed(command), promptLength) }
        if text.isEmpty || addedByClaudeCode.contains(where: text.hasPrefix) { return nil }
        return clip(text, promptLength)
    }

    /// The sender and the text of an `<agent-message from="ID">`: how a background subagent's report comes back.
    static func agentMessage(_ text: String) -> (from: String, body: String)? {
        guard let open = text.range(of: "<agent-message from=\"", options: .literal) else { return nil }
        let rest = text[open.upperBound...]
        guard let quote = rest.firstIndex(of: "\""), let bracket = rest.firstIndex(of: ">") else { return nil }
        var body = String(rest[rest.index(after: bracket)...])
        if let close = body.range(of: "</agent-message>", options: .literal) { body = String(body[..<close.lowerBound]) }
        if let frame = body.range(of: "The report follows:", options: .literal) { body = String(body[frame.upperBound...]) }
        return (String(rest[..<quote]), trimmed(body))
    }

    /// An RFC 3339 time such as `2026-11-02T10:00:05.123Z`. A formatter is far too slow for every line.
    static func date(_ text: String) -> Date? {
        var text = text
        return text.withUTF8 { bytes in
            func number(_ from: Int, _ length: Int) -> Int? {
                guard from + length <= bytes.count else { return nil }
                var value = 0
                for byte in bytes[from ..< from + length] {
                    guard (0x30 ... 0x39).contains(byte) else { return nil }
                    value = value * 10 + Int(byte - 0x30)
                }
                return value
            }
            guard let year = number(0, 4), let month = number(5, 2), let day = number(8, 2), let hour = number(11, 2),
                  let minute = number(14, 2), let second = number(17, 2), (1 ... 12).contains(month) else { return nil }
            var at = 19
            var millis = 0.0
            if at < bytes.count, bytes[at] == UInt8(ascii: ".") {
                at += 1
                var scale = 100.0
                while at < bytes.count, (0x30 ... 0x39).contains(bytes[at]) {
                    millis += Double(bytes[at] - 0x30) * scale
                    scale /= 10
                    at += 1
                }
            }
            var offset = 0
            guard at < bytes.count else { return nil }
            if bytes[at] == UInt8(ascii: "+") || bytes[at] == UInt8(ascii: "-") {
                guard let hours = number(at + 1, 2), let minutes = number(at + 4, 2) else { return nil }
                offset = (hours * 60 + minutes) * (bytes[at] == UInt8(ascii: "+") ? 60 : -60)
            } else if bytes[at] != UInt8(ascii: "Z") { return nil }
            let seconds = daysSince1970(year, month, day) * 86400 + hour * 3600 + minute * 60 + second - offset
            return Date(timeIntervalSince1970: Double(seconds) + millis.rounded() / 1000)
        }
    }

    private static func daysSince1970(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let year = month <= 2 ? year - 1 : year
        let era = year / 400
        let yearOfEra = year - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }
}

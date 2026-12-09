import Foundation

/// The totals of one transcript file, read line by line. The state is saved and fed the lines added later, so a
/// file that grows is read only from where it ended.
struct Transcript: Codable, Equatable {
    struct HourUse: Codable, Equatable {
        var usage = TokenUsage()
        var costMicros = 0
    }

    private struct LastAnswer: Codable, Equatable {
        var key: String
        var model: String
        var usage: TokenUsage
        var costMicros: Int
        var hour: Int?
    }

    var cwd: String?
    var gitBranch: String?
    var version: String?
    /// The title Claude Code made, and the name the user gave with `/rename`.
    var aiTitle: String?
    var agentName: String?
    var firstPrompt: String?
    var lastPrompt: String?
    var startedAt: Date?
    var updatedAt: Date?
    /// Prompts a person typed.
    var prompts = 0
    var usage: [String: TokenUsage] = [:]
    var costMicros = 0
    /// By the hour the answer came, Unix time / 3600.
    var hours: [Int: HourUse] = [:]
    var continuedIn: String?
    private var lastAnswer: LastAnswer?
    private(set) var fork: ForkCopy?

    init() {}

    /// `call` is the tool call that started the `fork` subagent whose file this is.
    init(forkedBy call: String) { fork = ForkCopy(call: call) }

    /// The fields of one line that the totals need.
    private struct Record {
        var type: Range<Int>?
        var message: Range<Int>?
        var requestID = ""
        var timestamp: Date?
        var isAdded = false
        var cwd: Range<Int>?
        var gitBranch: Range<Int>?
        var version: Range<Int>?
        /// The one value of a record that names something: a title, a folder, the next session, the last prompt.
        var named: Range<Int>?
        var messageID = ""
        var model = ""
        var usage: Range<Int>?
        var content: Range<Int>?
        var key: String { messageID + " " + requestID }
    }

    /// Reads one line. A line that is not a JSON record is skipped.
    mutating func feed(_ line: UnsafeBufferPointer<UInt8>) {
        var cursor = JSONCursor(line)
        let walker = cursor
        var record = Record()
        var badTime = false
        let whole = cursor.fields { key, value in
            switch key {
            case "type": record.type = value
            case "timestamp":
                record.timestamp = walker.text(value).flatMap(TranscriptText.date)
                badTime = record.timestamp == nil && walker.base[value.lowerBound] == UInt8(ascii: "\"")
            case "requestId": record.requestID = walker.text(value) ?? ""
            case "cwd": record.cwd = value
            case "gitBranch": record.gitBranch = value
            case "version": record.version = value
            case "isMeta", "isSidechain", "isCompactSummary": record.isAdded = record.isAdded || walker.isTrue(value)
            case "message": record.message = value
            case "aiTitle", "agentName", "relocatedCwd", "continuedInSessionId", "lastPrompt": record.named = value
            default: break
            }
        }
        guard whole, !badTime else { return }
        func isType(_ name: StaticString) -> Bool {
            guard let type = record.type, type.count >= 2 else { return false }
            return name ~= JSONKey(bytes: UnsafeBufferPointer(start: walker.base + type.lowerBound + 1, count: type.count - 2))
        }
        if let message = record.message {
            var inner = walker.cursor(over: message)
            _ = inner.fields { key, value in
                switch key {
                case "id": record.messageID = walker.text(value) ?? ""
                case "model": record.model = walker.text(value) ?? ""
                case "usage": record.usage = value
                case "content": record.content = value
                default: break
                }
            }
        }
        let isAnswer = isType("assistant")
        if isAnswer, isForkCopy(record, walker) { return }
        if let at = record.timestamp {
            startedAt = min(startedAt ?? at, at)
            updatedAt = max(updatedAt ?? at, at)
        }
        func text(_ range: Range<Int>?) -> String? { range.flatMap(walker.text).flatMap { $0.isEmpty ? nil : $0 } }
        if cwd == nil { cwd = text(record.cwd) }
        gitBranch = text(record.gitBranch) ?? gitBranch
        version = text(record.version) ?? version
        if isType("ai-title") { aiTitle = text(record.named) ?? aiTitle }
        if isType("agent-name") { agentName = text(record.named) ?? agentName }
        if isType("relocated") { cwd = text(record.named) ?? cwd }
        if isType("continued-in") { continuedIn = text(record.named) }
        if isType("last-prompt") { lastPrompt = text(record.named).map { TranscriptText.clip($0, TranscriptText.promptLength) } ?? lastPrompt }
        if isAnswer { answer(record, walker) }
        if isType("user"), !record.isAdded, let content = record.content { prompt(content, walker) }
    }

    /// A line of the copy at the start of a fork's file. The last one forgets what the lines before it added.
    private mutating func isForkCopy(_ record: Record, _ walker: JSONCursor) -> Bool {
        guard var copy = fork else { return false }
        let line = copy.read(record.key) { call in
            guard let content = record.content, walker.contains(call, in: content) else { return false }
            var inner = walker.cursor(over: content)
            return inner.value(depth: 0).map { ForkCopy.holds(call, $0) } ?? false
        }
        fork = copy
        switch line {
        case .own: return false
        case .restOfCopy: return true
        case .endOfCopy:
            self = Transcript()
            fork = copy
            return true
        }
    }

    private mutating func answer(_ record: Record, _ walker: JSONCursor) {
        // an answer Claude Code makes itself, such as an error, costs nothing
        guard let raw = record.usage, walker.base[raw.lowerBound] == UInt8(ascii: "{"), record.model != "<synthetic>" else { return }
        var usage = TokenUsage(requests: 1)
        var inner = walker.cursor(over: raw)
        _ = inner.fields { key, value in
            switch key {
            case "input_tokens": usage.input = walker.count(value)
            case "cache_creation_input_tokens": usage.cacheWrite = walker.count(value)
            case "cache_read_input_tokens": usage.cacheRead = walker.count(value)
            case "output_tokens": usage.output = walker.count(value)
            case "cache_creation":
                var creation = walker.cursor(over: value)
                _ = creation.fields { if case "ephemeral_1h_input_tokens" = $0 { usage.cacheWrite1h = walker.count($1) } }
            default: break
            }
        }
        let cost = ModelPrice.costMicros(record.model, usage)
        var hour = record.timestamp.map { Int(($0.timeIntervalSince1970 / 3600).rounded(.down)) }
        if let last = lastAnswer, last.key == record.key, record.key != " " {
            // the same answer again: its newest usage replaces the old one, in the hour of its first line
            self.usage[last.model, default: TokenUsage()] -= last.usage
            costMicros = max(0, costMicros - last.costMicros)
            if let old = last.hour, var bucket = hours[old] {
                bucket.usage -= last.usage
                bucket.costMicros = max(0, bucket.costMicros - last.costMicros)
                hours[old] = bucket
            }
            hour = last.hour ?? hour
        }
        self.usage[record.model, default: TokenUsage()] += usage
        costMicros += cost
        if let hour {
            hours[hour, default: HourUse()].usage += usage
            hours[hour, default: HourUse()].costMicros += cost
        }
        lastAnswer = LastAnswer(key: record.key, model: record.model, usage: usage, costMicros: cost, hour: hour)
    }

    private mutating func prompt(_ content: Range<Int>, _ walker: JSONCursor) {
        guard let text = TranscriptText.prompt(Self.typedContent(content, walker)) else { return }
        prompts += 1
        if firstPrompt == nil { firstPrompt = text }
        lastPrompt = text
    }

    /// A user message's content with only its text blocks decoded: a tool result can be megabytes.
    private static func typedContent(_ content: Range<Int>, _ walker: JSONCursor) -> JSONValue {
        var cursor = walker.cursor(over: content)
        guard cursor.take(UInt8(ascii: "[")) else { return cursor.string().map(JSONValue.string) ?? .null }
        var parts: [JSONValue] = []
        while let block = cursor.skipValue() {
            var fields: [String: JSONValue] = [:]
            var inner = walker.cursor(over: block)
            _ = inner.fields { key, value in
                switch key {
                case "type": fields["type"] = walker.text(value).map(JSONValue.string)
                case "text": fields["text"] = walker.text(value).map(JSONValue.string)
                default: break
                }
            }
            parts.append(.object(fields))
            guard cursor.take(UInt8(ascii: ",")) else { break }
        }
        return .array(parts)
    }

    var total: TokenUsage { usage.values.reduce(into: TokenUsage()) { $0 += $1 } }
}

/// A `fork` subagent's file starts with a copy of its parent's history, up to the message with the tool call that
/// started the fork. The parent's file counts those answers already, so reading forgets them at that call.
/// A file without that call stays counted as a whole.
struct ForkCopy: Codable, Equatable {
    enum Line { case own, endOfCopy, restOfCopy }

    let call: String
    /// The copied message's `message.id requestId`, once the copy has ended.
    private var copiedAnswer: String?

    init(call: String) { self.call = call }

    var ended: Bool { copiedAnswer != nil }

    mutating func read(_ key: String, holdsCall: (String) -> Bool) -> Line {
        if let copiedAnswer { return copiedAnswer == key && key != " " ? .restOfCopy : .own }
        guard holdsCall(call) else { return .own }
        copiedAnswer = key
        return .endOfCopy
    }

    static func holds(_ call: String, _ content: JSONValue) -> Bool {
        content.items?.contains { $0["type"].string == "tool_use" && $0["id"].string == call } ?? false
    }
}

import Foundation

/// Reads the lines of one transcript file into a lane's events.
struct LaneReader {
    private static let summaryLength = 160
    private static let errorLength = 300
    private static let outputLength = 4000
    private static let fileTools: Set<String> = ["Read", "Write", "Edit", "MultiEdit", "NotebookEdit"]

    private(set) var lane: SessionDetail.Lane
    private var fork: ForkCopy?
    /// `message.id requestId` of the last answer, and its event.
    private var answer: (key: String, event: Int)?
    /// Tool calls without a result yet, by id.
    private var pending: [String: Int] = [:]
    /// When the lane's last event ended: the next request went out then.
    private var last: Date?
    private var models: [String: Int] = [:]
    private let keepsTexts: Bool
    private(set) var texts: [Int: EventText] = [:]

    init(lane: SessionDetail.Lane, fork: ForkCopy? = nil, keepsTexts: Bool = false) {
        self.lane = lane
        self.fork = fork
        self.keepsTexts = keepsTexts
    }

    static func main(keepsTexts: Bool = false) -> LaneReader {
        LaneReader(lane: .init(id: SessionDetail.Lane.main, name: "Main session"), keepsTexts: keepsTexts)
    }

    static func subagent(_ id: String, _ meta: LaneMeta, keepsTexts: Bool = false) -> LaneReader {
        let name = meta.description.flatMap { $0.isEmpty ? nil : $0 } ?? "Subagent \(id)"
        let lane = SessionDetail.Lane(id: id, name: name, agentType: meta.agentType, toolUseID: meta.toolUseId)
        return LaneReader(lane: lane, fork: meta.forkCall.map(ForkCopy.init), keepsTexts: keepsTexts)
    }

    /// The parts of one line that events are made of.
    private struct Record {
        var type = ""
        var subtype = ""
        var at: Date?
        var requestID = ""
        var isAdded = false
        var message: Range<Int>?
        var content: Range<Int>?
        var compact: Range<Int>?
        var agentID: String?
    }

    mutating func feed(_ line: UnsafeBufferPointer<UInt8>) {
        var cursor = JSONCursor(line)
        let walker = cursor
        var record = Record()
        let whole = cursor.fields { key, value in
            switch key {
            case "type": record.type = walker.text(value) ?? ""
            case "subtype": record.subtype = walker.text(value) ?? ""
            case "timestamp": record.at = walker.text(value).flatMap(TranscriptText.date)
            case "requestId": record.requestID = walker.text(value) ?? ""
            case "isMeta", "isCompactSummary": record.isAdded = record.isAdded || walker.isTrue(value)
            case "message": record.message = value
            case "content": record.content = value
            case "compactMetadata": record.compact = value
            case "toolUseResult":
                // it repeats the whole output, so only the one field is read
                var result = walker.cursor(over: value)
                _ = result.fields { if case "agentId" = $0 { record.agentID = walker.text($1) } }
            default: break
            }
        }
        guard whole else { return }
        func value(_ range: Range<Int>?) -> JSONValue {
            guard let range else { return .null }
            var inner = walker.cursor(over: range)
            return inner.value(depth: 0) ?? .null
        }
        let message = record.type == "assistant" || record.type == "user" ? value(record.message) : .null
        if record.type == "assistant", isForkCopy(message, record.requestID) { return }
        guard let at = record.at else { return }
        lane.startedAt = min(lane.startedAt ?? at, at)
        lane.endedAt = max(lane.endedAt ?? at, at)
        switch record.type {
        case "assistant": answer(message, record.requestID, at)
        case "user": user(message["content"], record, at)
        case "system": system(record.subtype, value(record.compact), value(record.content).string, at)
        default: break
        }
    }

    private mutating func isForkCopy(_ message: JSONValue, _ requestID: String) -> Bool {
        guard var copy = fork else { return false }
        let line = copy.read((message["id"].string ?? "") + " " + requestID) { ForkCopy.holds($0, message["content"]) }
        fork = copy
        switch line {
        case .own: return false
        case .restOfCopy: return true
        case .endOfCopy:
            let fresh = SessionDetail.Lane(id: lane.id, name: lane.name, agentType: lane.agentType, toolUseID: lane.toolUseID)
            self = LaneReader(lane: fresh, fork: copy, keepsTexts: keepsTexts)
            return true
        }
    }

    private mutating func push(_ kind: SessionDetail.Event.Kind, _ start: Date, _ end: Date, text: String? = nil) -> Int {
        lane.events.append(.init(kind: kind, start: start, end: end, text: text.flatMap { $0.isEmpty ? nil : $0 }))
        return lane.events.count - 1
    }

    private mutating func keep(_ event: Int, _ change: (inout EventText) -> Void) {
        if keepsTexts { change(&texts[event, default: EventText(event: event)]) }
    }

    private mutating func wait(until at: Date) { last = max(last ?? at, at) }

    private mutating func answer(_ message: JSONValue, _ requestID: String, _ at: Date) {
        let model = message["model"].string ?? ""
        guard model != "<synthetic>" else { return }
        let key = (message["id"].string ?? "") + " " + requestID
        let event: Int
        if let answer, answer.key == key, key != " " {
            event = answer.event
            lane.events[event].end = at
        } else {
            event = push(.answer, min(last ?? at, at), at)
            lane.events[event].model = model.isEmpty ? nil : model
            models[model, default: 0] += 1
            answer = (key, event)
        }
        let raw = message["usage"]
        if case .object = raw {
            let usage = TokenUsage(input: raw["input_tokens"].count ?? 0, cacheWrite: raw["cache_creation_input_tokens"].count ?? 0,
                                   cacheWrite1h: raw["cache_creation"]["ephemeral_1h_input_tokens"].count ?? 0,
                                   cacheRead: raw["cache_read_input_tokens"].count ?? 0, output: raw["output_tokens"].count ?? 0, requests: 1)
            if let old = lane.events[event].usage { lane.usage -= old }
            lane.usage += usage
            let cost = ModelPrice.costMicros(lane.events[event].model ?? "", usage)
            lane.costMicros += cost - lane.events[event].costMicros
            lane.events[event].usage = usage
            lane.events[event].costMicros = cost
        }
        for block in message["content"].items ?? [] {
            switch block["type"].string {
            case "text":
                let text = block["text"].string ?? ""
                if lane.events[event].text == nil {
                    let short = TranscriptText.clip(text, Self.summaryLength)
                    lane.events[event].text = short.isEmpty ? nil : short
                }
                let full = TranscriptText.trimmed(text)
                if !full.isEmpty { keep(event) { $0.text = $0.text.map { $0 + "\n\n" + full } ?? full } }
            case "thinking", "redacted_thinking": keep(event) { $0.hasThinking = true }
            case "tool_use": toolCall(block, at)
            default: break
            }
        }
        wait(until: at)
    }

    private mutating func toolCall(_ block: JSONValue, _ at: Date) {
        let name = block["name"].string ?? "tool"
        let id = block["id"].string ?? ""
        guard id.isEmpty || pending[id] == nil else { return }
        let event = push(.tool, at, at, text: Self.summary(of: name, block["input"]))
        lane.events[event].tool = name
        if name == "Bash" { lane.events[event].program = ShellCommand.program(block["input"]["command"].string ?? "") }
        if !id.isEmpty {
            lane.events[event].toolUseID = id
            pending[id] = event
        }
        keep(event) { $0.input = Self.text(ofInput: block["input"]) }
    }

    private mutating func user(_ content: JSONValue, _ record: Record, _ at: Date) {
        let parts = content.items ?? []
        let results = parts.filter { $0["type"].string == "tool_result" }
        if !results.isEmpty {
            let task = forkTask(parts)
            for result in results { toolResult(result, record.agentID, at) }
            wait(until: at)
            if let task {
                let event = push(.prompt, at, at, text: TranscriptText.clip(task, TranscriptText.promptLength))
                keep(event) { $0.text = task }
            }
            return
        }
        let whole = content.string ?? parts.compactMap { $0["text"].string }.joined(separator: "\n")
        if let (from, body) = TranscriptText.agentMessage(whole) {
            let event = push(.report, at, at, text: TranscriptText.clip(body, TranscriptText.promptLength))
            lane.events[event].agentID = from
            lane.events[event].resultBytes = whole.utf8.count
            keep(event) { $0.text = body }
            wait(until: at)
            return
        }
        // not every record is a prompt, but the next model call goes out after it
        guard !record.isAdded, let prompt = TranscriptText.prompt(content) else { return wait(until: at) }
        let event = push(.prompt, at, at, text: prompt)
        let full = TranscriptText.trimmed(whole)
        keep(event) { $0.text = full.isEmpty || full.contains("<command-name>") ? prompt : full }
        last = at
    }

    private mutating func toolResult(_ result: JSONValue, _ agentID: String?, _ at: Date) {
        guard let id = result["tool_use_id"].string, let event = pending.removeValue(forKey: id) else { return }
        let content = result["content"]
        lane.events[event].end = max(at, lane.events[event].start)
        lane.events[event].resultBytes = Self.size(ofResult: content)
        if let agentID { lane.events[event].agentID = agentID }
        if result["is_error"].bool == true {
            lane.events[event].isError = true
            let text = content.string ?? (content.items ?? []).compactMap { $0["text"].string }.joined(separator: " ")
            let short = TranscriptText.clip(text, Self.errorLength)
            lane.events[event].error = short.isEmpty ? nil : short
        }
        keep(event) {
            let text = content.string ?? (content.items ?? []).map { $0["text"].string ?? "[\($0["type"].string ?? "data")]" }.joined(separator: "\n")
            $0.outputIsCut = text.unicodeScalars.count > Self.outputLength
            $0.output = $0.outputIsCut ? String(String.UnicodeScalarView(text.unicodeScalars.prefix(Self.outputLength))) : text
        }
    }

    /// A fork's task stands beside the result of the copied call, after Claude Code's own rules for forks.
    private func forkTask(_ parts: [JSONValue]) -> String? {
        guard let fork, fork.ended, lane.events.isEmpty,
              parts.contains(where: { $0["type"].string == "tool_result" && $0["tool_use_id"].string == fork.call }) else { return nil }
        let text = parts.filter { $0["type"].string == "text" }.compactMap { $0["text"].string }.joined(separator: "\n")
        let end = text.range(of: "</fork-boilerplate>", options: [.literal, .backwards])?.upperBound ?? text.startIndex
        let task = TranscriptText.trimmed(String(text[end...]))
        return task.isEmpty ? nil : task
    }

    private mutating func system(_ subtype: String, _ compact: JSONValue, _ content: String?, _ at: Date) {
        switch subtype {
        case "compact_boundary":
            let before = compact["preTokens"].count ?? 0
            let start = at.addingTimeInterval(-Double(compact["durationMs"].count ?? 0) / 1000)
            let after = compact["postTokens"].count.map { " → " + UsageFormat.tokens($0) } ?? ""
            _ = push(.compact, min(max(start, last ?? start), at), at, text: "Compacted: \(UsageFormat.tokens(before))\(after) tokens")
            last = at
        case "api_error":
            let event = push(.error, at, at, text: content.map { TranscriptText.clip($0, Self.summaryLength) } ?? "API error")
            lane.events[event].isError = true
        default: break
        }
    }

    func finish() -> SessionDetail.Lane {
        var lane = lane
        // the last name wins among equals, so the answer does not depend on the dictionary's order
        lane.model = models.filter { !$0.key.isEmpty }.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
        return lane
    }

    /// The command, file, pattern or question of a tool call; for an unknown tool its first text.
    static func summary(of tool: String, _ input: JSONValue) -> String? {
        func text(_ keys: String...) -> String? {
            for key in keys { if let text = input[key].string, !text.isEmpty { return text } }
            return nil
        }
        var found: String?
        switch tool {
        case "Bash": found = text("description", "command")
        case _ where fileTools.contains(tool): found = text("file_path", "notebook_path")
        case "Grep": found = text("pattern").map { pattern in text("path").map { "\(pattern) in \($0)" } ?? pattern }
        case "Agent", "Task": found = text("description").map { task in text("subagent_type").map { "\(task) (\($0))" } ?? task }
        case "Glob": found = text("pattern")
        case "WebSearch", "ToolSearch": found = text("query")
        case "WebFetch": found = text("url")
        case "Skill": found = text("skill")
        case "SendMessage": found = text("to").map { "to " + $0 }
        default: break
        }
        if found == nil, case let .object(fields) = input {
            found = fields.sorted { $0.key < $1.key }.lazy.compactMap(\.value.string).first { !$0.isEmpty }
        }
        return found.map { fileTools.contains(tool) ? TranscriptText.clipStart($0, summaryLength) : TranscriptText.clip($0, summaryLength) }
    }

    /// The input as `key: value` lines; the command alone for Bash.
    private static func text(ofInput input: JSONValue) -> String? {
        guard case let .object(fields) = input, !fields.isEmpty else { return nil }
        if let command = fields["command"]?.string { return command }
        return fields.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.string ?? $0.value.compactText)" }.joined(separator: "\n")
    }

    /// Bytes of text a tool gave back; an image counts as its base64 data.
    private static func size(ofResult content: JSONValue) -> Int {
        switch content {
        case let .string(text): return text.utf8.count
        case let .array(parts): return parts.reduce(0) { $0 + ($1["text"].string ?? $1["source"]["data"].string ?? "").utf8.count }
        case .null: return 0
        default: return content.compactText.utf8.count
        }
    }
}

enum ShellCommand {
    private static let interpreters: Set<String> = ["node", "python", "python3", "ruby", "deno", "bun", "bash", "sh", "zsh", "perl"]
    private static let withSubcommand: Set<String> = ["git", "npm", "pnpm", "yarn", "cargo", "gh", "docker", "swift", "go", "kubectl", "brew", "make"]
    private static let optionsWithValue: Set<String> = ["-c", "-C", "--git-dir", "--work-tree", "-p", "--package"]

    /// The program a command runs, so calls can be counted by it: `sed`, `git commit`, `node build.js`, `for loop`.
    /// A leading `cd <dir> &&` and `NAME=value` are skipped, and only the first command of a pipe or list counts.
    static func program(_ command: String) -> String {
        let line = TranscriptText.trimmed(command).split(whereSeparator: \.isNewline).first ?? ""
        var words = line.split(whereSeparator: \.isWhitespace).map(String.init)[...]
        while let word = words.first {
            if word == "cd" {
                guard let end = words.firstIndex(where: { $0 == "&&" || $0.hasSuffix(";") }) else { return "cd" }
                words = words[(end + 1)...]
            } else if let value = assignedValue(word) {
                words = words.dropFirst(wordsOfQuoted(value, words))
                if words.first == "&&" || words.first == ";" { words.removeFirst() }
            } else if word == "rtk" {
                words.removeFirst()
            } else { break }
        }
        guard let first = words.first else { return "(empty)" }
        if ["for", "while", "until"].contains(first) { return first + " loop" }
        if first.hasPrefix("$") { return "(program in a variable)" }
        var program = fileName(first)
        while program.hasSuffix(";") { program.removeLast() }
        let rest = words.dropFirst()
        if interpreters.contains(program) { return interpreter(program, rest) }
        guard withSubcommand.contains(program) else { return program }
        var skipsNext = false
        for word in rest {
            if skipsNext {
                skipsNext = false
            } else if optionsWithValue.contains(word) {
                skipsNext = true
            } else if !word.hasPrefix("-") { return isPlain(word) ? "\(program) \(word)" : program }
        }
        return program
    }

    private static func interpreter(_ program: String, _ words: ArraySlice<String>) -> String {
        let rest = words.drop { $0.hasPrefix("-") && !["-", "-c", "-e"].contains($0) }
        guard let script = rest.first else { return program }
        if ["-", "-c", "-e"].contains(script) || script.hasPrefix("<<") { return program + " (inline script)" }
        if script.hasPrefix("$") { return program + " (path in a variable)" }
        let name = "\(program) \(fileName(script))"
        return rest.dropFirst().first.flatMap { isPlain($0) ? "\(name) \($0)" : nil } ?? name
    }

    private static func fileName(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

    private static func isPlain(_ word: String) -> Bool {
        !word.isEmpty && word.utf8.allSatisfy { isNameByte($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: ":") }
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte) || (0x41 ... 0x5A).contains(byte) || (0x61 ... 0x7A).contains(byte) || byte == UInt8(ascii: "_")
    }

    private static func assignedValue(_ word: String) -> Substring? {
        guard let equals = word.firstIndex(of: "="), equals > word.startIndex, word[..<equals].utf8.allSatisfy(isNameByte) else { return nil }
        return word[word.index(after: equals)...]
    }

    /// A quoted value can hold spaces: it ends at the word with the closing quote.
    private static func wordsOfQuoted(_ value: Substring, _ words: ArraySlice<String>) -> Int {
        guard let quote = value.first, quote == "\"" || quote == "'" else { return 1 }
        func closes(_ word: Substring) -> Bool { word.last { $0 != ";" } == quote }
        if value.count > 1, closes(value) { return 1 }
        return words.dropFirst().firstIndex { closes($0[...]) }.map { $0 - words.startIndex + 1 } ?? words.count
    }
}

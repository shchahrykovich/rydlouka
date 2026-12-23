import Foundation
import Testing
@testable import ClaudeUsage

/// Lines of a Claude Code transcript.
enum Line {
    static func json(_ fields: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    static func answer(_ id: String, request: String? = nil, model: String = "claude-opus-5-5", input: Int = 0, write: Int = 0, write1h: Int = 0,
                       read: Int = 0, output: Int = 0, at: String = "2026-11-02T10:00:05Z", content: [[String: Any]] = [["type": "text", "text": "ok"]]) -> String {
        json(["type": "assistant", "requestId": request ?? id, "timestamp": at,
              "message": ["id": id, "model": model, "content": content,
                          "usage": ["input_tokens": input, "cache_creation_input_tokens": write, "cache_read_input_tokens": read, "output_tokens": output,
                                    "cache_creation": ["ephemeral_1h_input_tokens": write1h]] as [String: Any]] as [String: Any]])
    }

    static func call(_ id: String, _ useID: String, tool: String = "Agent", input: [String: Any] = [:], at: String = "2026-11-02T09:00:00Z",
                     read: Int = 500, output: Int = 9) -> String {
        answer(id, read: read, output: output, at: at, content: [["type": "tool_use", "id": useID, "name": tool, "input": input]])
    }

    static func user(_ content: Any, at: String = "2026-11-02T10:00:00Z", extra: [String: Any] = [:]) -> String {
        json(["type": "user", "sessionId": "s1", "cwd": "/p", "gitBranch": "main", "version": "2.5.0", "timestamp": at,
              "message": ["role": "user", "content": content]].merging(extra) { $1 })
    }

    static func result(_ useID: String, _ text: String, isError: Bool = false, at: String) -> String {
        user([["type": "tool_result", "tool_use_id": useID, "content": text, "is_error": isError] as [String: Any]], at: at)
    }
}

extension Transcript {
    init(_ lines: [String], fork: String? = nil) {
        self = fork.map(Transcript.init(forkedBy:)) ?? Transcript()
        for line in lines { feed(line) }
    }

    mutating func feed(_ line: String) {
        var line = line
        line.withUTF8 { feed($0) }
    }
}

struct TranscriptTests {
    @Test func answerOfSeveralLinesCountsOnce() {
        let t = Transcript([
            Line.answer("m1", input: 3, write: 100, output: 10), Line.answer("m1", input: 3, write: 100, output: 12),
            Line.answer("m2", input: 1, write: 20, read: 100, output: 30), Line.answer("m3", model: "haiku", input: 5, read: 50, output: 7),
            Line.answer("e1", model: "<synthetic>", input: 9, output: 9), "not json", "{\"type\":\"assistant\"",
        ])
        #expect(t.usage["claude-opus-5-5"] == TokenUsage(input: 4, cacheWrite: 120, cacheRead: 100, output: 42, requests: 2))
        #expect(t.usage["haiku"]?.requests == 1)
        #expect(t.usage.count == 2)
    }

    @Test func forkCountsOnlyWhatFollowsItsCall() {
        let t = Transcript([
            Line.answer("old", read: 100, output: 5), Line.call("m1", "toolu_1"), Line.call("m1", "toolu_2"),
            Line.answer("new", input: 2, read: 200, output: 7),
        ], fork: "toolu_1")
        #expect(t.total == TokenUsage(input: 2, cacheRead: 200, output: 7, requests: 1))
        #expect(t.startedAt == TranscriptText.date("2026-11-02T10:00:05Z"))
        #expect(Transcript([Line.answer("a"), Line.call("b", "other")], fork: "toolu_1").total.requests == 2)
    }

    @Test func savedStateContinuesAtAnyLine() throws {
        let lines = [Line.answer("old"), Line.call("m1", "toolu_1"), Line.call("m1", "toolu_2"), Line.answer("n", output: 3), Line.answer("n", output: 4)]
        for split in 0 ... lines.count {
            var t = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(Transcript(Array(lines[..<split]), fork: "toolu_1")))
            for line in lines[split...] { t.feed(line) }
            #expect(t == Transcript(lines, fork: "toolu_1"), "split at \(split)")
        }
    }

    @Test func costGoesToTheHourOfTheFirstLine() throws {
        let t = Transcript([
            Line.answer("a", write: 1000, write1h: 1000, output: 100, at: "2026-11-02T10:59:59Z"),
            Line.answer("a", write: 1000, write1h: 1000, output: 100, at: "2026-11-02T11:00:01Z"),
            Line.answer("b", write: 1000, write1h: 1000, output: 50, at: "2026-11-02T11:30:00Z"),
        ])
        let ten = try Int(#require(TranscriptText.date("2026-11-02T10:00:00Z")).timeIntervalSince1970) / 3600
        #expect(t.costMicros == 19000)
        #expect(t.hours.mapValues(\.costMicros) == [ten: 10000, ten + 1: 9000])
    }

    @Test func promptsTitlesAndPlace() {
        let t = Transcript([
            Line.user("<command-message>init</command-message>\n<command-name>/init</command-name>\n<command-args>a tool</command-args>"),
            Line.user("meta", at: "2026-11-02T09:59:00Z", extra: ["isMeta": true]),
            Line.user([["type": "tool_result", "content": "x"]], at: "2026-11-02T10:01:00Z"),
            Line.user("<local-command-stdout>done</local-command-stdout>", at: "2026-11-02T10:02:00Z"),
            Line.user([["type": "text", "text": "fix   the\nbug"]], at: "2026-11-02T10:03:00Z"),
            Line.json(["type": "ai-title", "aiTitle": "First title"]), Line.json(["type": "ai-title", "aiTitle": "Better title"]),
            Line.json(["type": "relocated", "relocatedCwd": "/q"]),
        ])
        #expect((t.cwd, t.gitBranch, t.version) == ("/q", "main", "2.5.0"))
        #expect((t.firstPrompt, t.lastPrompt, t.prompts, t.aiTitle) == ("/init a tool", "fix the bug", 2, "Better title"))
        #expect(t.startedAt == TranscriptText.date("2026-11-02T09:59:00Z"))
        #expect(t.updatedAt == TranscriptText.date("2026-11-02T10:03:00Z"))
    }

    @Test func textsAreClippedOnOneLine() {
        let long = TranscriptText.clip(String(repeating: "word ", count: 200), 300)
        #expect(long.unicodeScalars.count == 300 && long.hasSuffix("…"))
        #expect(TranscriptText.clip("  a \n b  ", 300) == "a b")
        #expect(TranscriptText.clipStart("/a/long/path.md", 8) == "…path.md")
        #expect(TranscriptText.prompt(.string("<bash-input>ls -la</bash-input>")) == "! ls -la")
        #expect(TranscriptText.prompt(.string("[Request interrupted by user]")) == nil)
    }

    @Test(arguments: [("2026-11-02T10:00:05.123Z", 1_793_613_605.123), ("2026-11-02T12:00:05+02:00", 1_793_613_605), ("1970-01-01T00:00:00Z", 0)])
    func dates(_ text: String, _ seconds: Double) {
        #expect(TranscriptText.date(text)?.timeIntervalSince1970 == seconds)
        #expect(TranscriptText.date("yesterday") == nil)
    }

    @Test func pricesByModelFamilyAndCacheLifetime() {
        #expect(ModelPrice.costMicros("claude-opus-5-5", TokenUsage(input: 2, cacheWrite: 40823, cacheWrite1h: 40823, cacheRead: 29199, output: 198, requests: 1)) == 336_392)
        #expect(ModelPrice.costMicros("claude-sonnet-5-5", TokenUsage(cacheWrite: 1_000_000, cacheWrite1h: 400_000)) == 3_100_000)
        #expect(ModelPrice.costMicros("claude-haiku-5-5", TokenUsage(input: 100_000, output: 1000)) == 10500)
        #expect(ModelPrice.costMicros("claude-haiku-5-5", TokenUsage(input: 100_001, output: 1000)) == 52501)
        #expect(ModelPrice.of("claude-opus-4-5@20251101") == ModelPrice.of("claude-opus-5-5"))
        #expect(ModelPrice.of("anthropic.claude-sonnet-4-6").input == 3)
        #expect(ModelPrice.of("something-else") == ModelPrice.of("claude-opus-5-5"))
        #expect(ModelPrice.costMicros("claude-fable-5-2", TokenUsage(input: 1_000_000, cacheRead: 1_000_000, output: 1_000_000)) == 48_200_000)
        #expect(ModelPrice.costMicros("claude-opus-5-6-20261201", TokenUsage(input: 1_000_000, cacheRead: 1_000_000, output: 1_000_000)) == 24_200_000)
        #expect(ModelPrice.of("claude-sonnet-5-6").cacheRead == 0.1)
        #expect(ModelPrice.of("claude-opus-5-9") == ModelPrice.of("claude-opus-5-6"), "a new version is not an older one with a suffix")
        #expect(ModelPrice.of("claude-opus-5-20260801").input == 5)
    }

    @Test func amounts() {
        #expect([812, 46355, 999_499, 999_600, 9_311_043, 9_960_000, 1_234_000_000].map(UsageFormat.tokens) == ["812", "46K", "999K", "1.0M", "9.3M", "10M", "1.2B"])
        #expect((UsageFormat.model("claude-opus-5-5"), UsageFormat.model("claude-haiku-4-5-20251001")) == ("Opus 5.5", "Haiku 4.5"))
    }
}

struct JSONTests {
    @Test func decodesValuesAndEscapes() {
        let value = JSONValue.parse(#"{"a": [1, -2.5, true, null], "b": "x\n\"é😀\\", "c": {}}"#)
        #expect(value == .object(["a": .array([.number(1), .number(-2.5), .bool(true), .null]), "b": .string("x\n\"é😀\\"), "c": .object([:])]))
        #expect(value?.compactText == #"{"a":[1,-2.5,true,null],"b":"x\n\"é😀\\","c":{}}"#)
    }

    @Test(arguments: ["", "{", "{\"a\":", "{\"a\":1", "[1,", "\"a", "{\"a\":1}x", "nope", String(repeating: "[", count: 200)])
    func refusesBrokenText(_ text: String) { #expect(JSONValue.parse(text) == nil) }
}

struct TranscriptIndexTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("claude-usage-\(UUID().uuidString)")
    private var index: TranscriptIndex {
        TranscriptIndex(projects: root.appendingPathComponent("projects"), cache: root.appendingPathComponent("cache"), configuration: "default")
    }

    private func write(_ name: String, _ text: String) throws {
        let file = root.appendingPathComponent("projects/-p/" + name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func append(_ name: String, _ text: String) throws {
        let handle = try FileHandle(forWritingTo: root.appendingPathComponent("projects/-p/" + name))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    @Test func addsSubagentsAndReadsOnlyWhatIsNew() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("s1.jsonl", Line.user("hello") + "\n" + Line.answer("a", output: 10) + "\n")
        try write("s1/subagents/agent-1.jsonl", Line.answer("b", model: "haiku", output: 100, at: "2026-11-02T10:07:00Z") + "\n")
        let first = try #require(try index.scan().sessions.first)
        #expect((first.title, first.project, first.subagents) == ("hello", "p", 1))
        #expect((first.usage.output, first.usage.requests) == (110, 2))
        #expect(first.updatedAt == TranscriptText.date("2026-11-02T10:07:00Z"))

        let half = Line.answer("c", output: 5)
        try append("s1.jsonl", String(half.prefix(40)))
        #expect(try index.scan().sessions.first?.usage.output == 110)
        try append("s1.jsonl", String(half.dropFirst(40)) + "\n")
        let next = try index.scan()
        #expect(next.sessions.first?.usage.output == 115)
        #expect(next.bytesRead == half.utf8.count + 1)
        #expect(try index.scan().bytesRead == 0)
    }

    @Test func missingFolderHasNoSessions() throws { #expect(try index.scan().sessions.isEmpty) }

    @Test func longLinesPassTheBuffer() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let long = String(repeating: "x", count: 3 << 20)
        try write("s1.jsonl", "short\n" + long + "\nlast")
        var lengths: [Int] = []
        let end = LineReader.read(root.appendingPathComponent("projects/-p/s1.jsonl").path) { lengths.append($0.count); return true }
        #expect(lengths == [5, 3 << 20, 4])
        #expect(end == 6 + (3 << 20) + 1 + 4)
    }
}

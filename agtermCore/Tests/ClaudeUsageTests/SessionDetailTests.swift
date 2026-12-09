import Foundation
import Testing
@testable import ClaudeUsage

struct SessionDetailTests {
    private func lane(_ lines: [String], _ reader: LaneReader = .main()) -> SessionDetail.Lane {
        var reader = reader
        feed(lines, to: &reader)
        var lane = reader.finish()
        ContextSplit.fill(&lane)
        return lane
    }

    private func feed(_ lines: [String], to reader: inout LaneReader) {
        for var line in lines { line.withUTF8 { reader.feed($0) } }
    }

    private func detail(_ lanes: SessionDetail.Lane...) -> SessionDetail { SessionReader.build(id: "s", lanes) }

    private func tip(_ detail: SessionDetail, _ kind: SessionDetail.Tip.Kind) -> SessionDetail.Tip? { detail.tips.first { $0.kind == kind } }

    private func time(_ second: Int) -> String { String(format: "2026-11-02T10:%02d:%02dZ", second / 60, second % 60) }

    @Test func turnsHoldTheirCallsAndSubagents() {
        let main = lane([
            Line.user("first", at: time(0)),
            Line.call("a", "t1", input: ["description": "look"], at: time(5), read: 1000, output: 10),
            Line.result("t1", "found", at: time(60)), Line.answer("b", read: 2000, output: 10, at: time(65)),
            Line.user("second", at: time(100)), Line.answer("c", read: 3000, at: time(105)),
        ])
        let child = lane([Line.user("task", at: time(6)), Line.answer("x", read: 500_000, at: time(50))],
                         .subagent("a1", LaneMeta(agentType: "Explore", description: "look", toolUseId: "t1")))
        let detail = detail(main, child)
        #expect(detail.lanes[1].parent == "main")
        #expect(detail.lanes[0].events.first { $0.kind == .tool }?.agentID == "a1")
        #expect(detail.turns.map(\.prompt) == ["first", "second"])
        #expect(detail.turns.map(\.costMicros) == [400 + 600 + 100_000, 600])
        #expect(detail.turns.map(\.subagents) == [["a1"], []])
        #expect(detail.turns[0].toolCalls == 1)
        #expect(detail.costMicros == 101_600)
    }

    @Test func costGoesToWhatMadeTheModelRun() {
        let detail = detail(lane([
            Line.user("go", at: time(0)), Line.call("a", "t1", tool: "Bash", input: ["command": "cd /x && git status"], at: time(1), read: 1000, output: 0),
            Line.call("a", "t2", tool: "Read", input: ["file_path": "/p/a.md"], at: time(1), read: 1000, output: 0),
            Line.result("t1", "no match", isError: true, at: time(2)), Line.result("t2", "text", at: time(3)),
            Line.answer("b", read: 2000, at: time(4)),
        ]))
        let costs = Dictionary(uniqueKeysWithValues: detail.causes.map { ($0.name, $0.costMicros) })
        #expect(costs == ["Your prompts": 200, "Bash": 200, "Read": 200])
        #expect(detail.causes.first { $0.name == "Bash" }?.errorCostMicros == 200)
        #expect(detail.lanes[0].events.map(\.costMicros) == [200, 200, 200, 200, 400])
        #expect(detail.lanes[0].events[2].program == "git status")
        #expect(detail.lanes[0].events[2].error == "no match")
        let bash = detail.causes.first { $0.name == "Bash" }?.items.first
        #expect(bash.map(detail.label) == detail.lanes[0].events[2].text)
        let session = UsageSession(id: "s", directory: "/x", title: "Title", updatedAt: Date(), active: false, prompts: 1, subagents: 0,
                                   usage: TokenUsage(), costMicros: 600, transcript: "/t.jsonl", configuration: "default")
        let report = detail.report(session)
        #expect(report.hasPrefix("Title\n\nCost: $0.00"))
        #expect(report.contains("\n- Bash: $0.00, 1 call, 1 failed\n"))
    }

    @Test func contextIsSplitAndAlwaysAddsUp() throws {
        let lane = lane([
            Line.user("go", at: time(0)), Line.call("a", "t1", tool: "Read", input: ["file_path": "/p/a.md"], at: time(1), read: 10000, output: 100),
            Line.result("t1", String(repeating: "x", count: 900), at: time(2)), Line.answer("b", read: 11000, output: 50, at: time(3)),
            Line.user("shrink", at: time(4)), Line.answer("c", read: 5500, output: 10, at: time(5)),
            Line.json(["type": "system", "subtype": "compact_boundary", "timestamp": time(6), "compactMetadata": ["preTokens": 5500, "postTokens": 900]]),
            Line.answer("d", read: 12000, at: time(7)),
        ])
        #expect(lane.context.map(\.total) == [10000, 11000, 5500, 12000])
        #expect(lane.context.allSatisfy { $0.groups.reduce(0, +) == $0.total })
        #expect(lane.context[1].groups == [10000, 100, 900, 0])
        #expect(lane.context[3].groups == [10000, 2000, 0, 0])
        for call in lane.context.indices {
            #expect(lane.contextItems.filter { $0.firstCall <= call && call <= $0.lastCall }.reduce(0) { $0 + $1.tokens } == lane.context[call].total)
        }
        let rows = detail(lane).contextRows(lane: 0, call: 1, directory: "/p")
        #expect(rows.map(\.label).dropFirst() == ["a.md", "Claude's answers"])
        #expect(try #require(lane.events.first { $0.kind == .compact }?.text) == "Compacted: 6K → 900 tokens")
    }

    @Test func sharesAddUpToTheWhole() {
        #expect(ContextSplit.split(10, [1, 1, 1]) == [4, 3, 3])
        #expect(ContextSplit.split(7, [0, 0]) == [4, 3])
        #expect(ContextSplit.split(5, []) == nil)
        #expect(ContextSplit.split(1_000_000_000_000, [3_000_000_000, 1_000_000_000]) == [750_000_000_000, 250_000_000_000])
    }

    @Test func forkStartsWithItsTask() {
        let lane = lane([
            Line.answer("old", output: 5, at: time(0)), Line.call("m", "t1", at: time(1)),
            Line.user([["type": "tool_result", "tool_use_id": "t1", "content": "started"],
                       ["type": "text", "text": "<fork-boilerplate>rules</fork-boilerplate>\nFix the bug"]], at: time(2)),
            Line.answer("new", output: 7, at: time(3)),
        ], .subagent("f1", LaneMeta(agentType: "fork", description: "fix", toolUseId: "t1")))
        #expect(lane.events.map(\.kind) == [.prompt, .answer])
        #expect(lane.events[0].text == "Fix the bug")
        #expect(lane.usage.output == 7)
    }

    @Test func textsAreKeptOnlyWhenAsked() throws {
        var reader = LaneReader.main(keepsTexts: true)
        feed([
            Line.user("a\nlong prompt", at: time(0)),
            Line.answer("m", at: time(1), content: [["type": "thinking", "thinking": ""], ["type": "text", "text": "one"], ["type": "text", "text": "two"],
                                                    ["type": "tool_use", "id": "t", "name": "Bash", "input": ["command": "ls\npwd", "description": "List"]]]),
            Line.result("t", String(repeating: "x", count: 5000), at: time(2)),
        ], to: &reader)
        #expect(reader.texts[0]?.text == "a\nlong prompt")
        #expect((reader.texts[1]?.text, reader.texts[1]?.hasThinking) == ("one\n\ntwo", true))
        let call = try #require(reader.texts[2])
        #expect((call.input, call.output?.count, call.outputIsCut) == ("ls\npwd", 4000, true))
        #expect(reader.lane.events[2].text == "List")
    }

    @Test func reportComesFromItsSubagent() {
        let lane = lane([Line.user("<agent-message from=\"a1\">Frame. The report follows:\n\nAll done</agent-message>", at: time(0)), Line.answer("m", at: time(1))])
        #expect((lane.events[0].kind, lane.events[0].agentID, lane.events[0].text) == (.report, "a1", "All done"))
    }

    @Test(arguments: [
        ("sed -n 1p a.md | head", "sed"), ("cd /a/b && rtk git -C /x commit -m y", "git commit"), ("A=\"x y\" node tools/build.js context", "node build.js context"),
        ("python3 - <<'E'", "python3 (inline script)"), ("for f in a b; do", "for loop"), ("$R/run", "(program in a variable)"), ("", "(empty)"), ("cd /a", "cd"),
        ("/usr/bin/env;", "env"), ("make", "make"),
    ])
    func programs(_ command: String, _ program: String) { #expect(ShellCommand.program(command) == program) }

    @Test func toolSummaries() {
        func summary(_ tool: String, _ json: String) -> String? { JSONValue.parse(json).flatMap { LaneReader.summary(of: tool, $0) } }
        #expect(summary("Bash", #"{"command":"ls","description":"List"}"#) == "List")
        #expect(summary("Grep", #"{"pattern":"a","path":"/p"}"#) == "a in /p")
        #expect(summary("Agent", #"{"description":"look","subagent_type":"Explore"}"#) == "look (Explore)")
        #expect(summary("mcp__wiki__get", #"{"z":"last","b":"first","a":3}"#) == "first")
        #expect(summary("Read", "{}") == nil)
    }

    @Test func cheapWorkOnAnExpensiveModelGetsATip() throws {
        let main = lane([Line.user("go", at: time(0)), Line.call("a", "t1", at: time(1), read: 0, output: 10)])
        let child = lane([Line.user("task", at: time(2)), Line.answer("x", input: 1_000_000, at: time(3))],
                         .subagent("a1", LaneMeta(description: "count files", toolUseId: "t1")))
        let found = try #require(tip(detail(main, child), .model))
        #expect((found.costMicros, found.savingMicros) == (4_000_000, 2_000_000))
        #expect(found.title == "1 subagent ran on Opus 5.5; Sonnet would cost about $2.00")
    }

    @Test func failedCallsAreCountedWithTheirReason() throws {
        var lines = [Line.user("go", at: time(0))]
        for i in 0 ..< 4 {
            lines.append(Line.call("m\(i)", "t\(i)", tool: "Bash", input: ["command": "foo"], at: time(2 * i + 1), read: 1000, output: 0))
            lines.append(Line.result("t\(i)", "zsh: command not found: foo", isError: i > 0, at: time(2 * i + 2)))
        }
        let detail = detail(lane(lines + [Line.answer("z", read: 1000, at: time(20))]))
        let found = try #require(tip(detail, .errors))
        #expect(found.title == "3 tool calls failed, and the model had to try again")
        #expect(found.detail == "Failed: Bash 3. Why: 3× The program is not installed, or not on the PATH.")
        #expect(found.savingMicros == 600)
    }

    @Test func rewrittenCacheAndLateCompactionGetTips() throws {
        let pause = detail(lane([Line.user("go", at: time(0)), Line.answer("a", write: 100_000, at: time(1)), Line.answer("b", read: 100_000, at: time(2)),
                                 Line.user("back", at: time(500)), Line.answer("c", write: 100_000, at: time(501))]))
        #expect(tip(pause, .cacheRewrites)?.savingMicros == 480_000)
        let long = detail(lane((0 ..< 60).map { Line.answer("m\($0)", read: 20000 + $0 * 12000, output: 10, at: time($0)) }))
        let late = try #require(tip(long, .lateCompaction))
        #expect(late.title == "Compacting the conversation at 300K tokens would cost less", "\(late)")
        #expect(tip(long, .bigContext) != nil)
    }

    @Test func toolsAddUpByServerAndProject() {
        func use(_ session: String, _ project: String, _ tool: String, _ cost: Int) -> ToolUse {
            ToolUse(session: session, project: project, tool: tool, calls: 2, errors: 1, costMicros: cost,
                    top: [.init(text: tool, at: .distantPast, costMicros: cost, isError: false)])
        }
        let rows = ToolRow.rows([use("1", "shop", "Bash", 5), use("2", "blog", "Bash", 7), use("1", "shop", "mcp__wiki__get", 20), use("1", "shop", "mcp__wiki__put", 1)])
        #expect(rows.map(\.name) == ["wiki", "Bash"])
        #expect((rows[0].isServer, rows[0].calls, rows[0].sessions) == (true, 4, 1))
        #expect(rows[0].top.map(\.tool) == ["get", "put"])
        #expect(rows[1].projects == [.init(name: "blog", costMicros: 7), .init(name: "shop", costMicros: 5)])
        #expect(ToolRow.server(of: "mcp__x") == nil)
    }
}

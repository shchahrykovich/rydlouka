import Foundation
import Testing
@testable import ClaudeUsage

struct ScheduledAgentTests {
    private func agent(_ program: ScheduledAgent.Program = .claude, arguments: [String] = [], mode: String? = "acceptEdits") -> ScheduledAgent {
        ScheduledAgent(program: program, job: "digest", prompt: "- sum up", model: "opus", permissionMode: mode, arguments: arguments, cli: "ctl")
    }

    @Test func claudePrintsItsAnswerWithoutATerminal() {
        let words = agent(arguments: ["--add-dir", "/x"]).printing(session: "s1")
        #expect(words.starts(with: ["claude", "-p", "--session-id", "s1", "--model", "opus", "--permission-mode", "acceptEdits"]))
        #expect(words.suffix(4) == ["--add-dir", "/x", "--", "- sum up"])
        #expect(words.contains("Bash(ctl automation message:*)"))
    }

    @Test func claudeInATerminalHasHooksAndCannotAsk() throws {
        let words = agent().inTerminal(session: nil)
        #expect(!words.contains("-p") && !words.contains("--session-id"))
        #expect(words.suffix(2) == ["--", "- sum up"])
        let settings = try #require(words.firstIndex(of: "--settings").map { words[$0 + 1] })
        let hooks = try #require(JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: [String: Any]])["hooks"]
        #expect(hooks?.keys.sorted() == ["PermissionRequest", "PostToolUse", "Stop", "UserPromptSubmit"])
        #expect(words.firstIndex(of: "--disallowedTools").map { words[$0 + 1] } == "AskUserQuestion")
    }

    @Test func codexTakesItsOwnOptions() {
        #expect(agent(.codex, arguments: ["--full-auto"], mode: nil).printing(session: nil) == ["codex", "exec", "--model", "opus", "--full-auto", "--", "- sum up"])
    }

    @Test func theJobCanChooseItsSession() {
        #expect(agent().newSession()?.count == 36)
        #expect(agent(arguments: ["--resume=abc"]).newSession() == nil)
        #expect(agent(arguments: ["-c"]).newSession() == nil)
        #expect(agent(.codex).newSession() == nil)
    }

    @Test func aHookWritesOneLineForItsInput() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let words = agent().inTerminal(session: nil)
        let settings = words[words.firstIndex(of: "--settings")! + 1]
        struct Settings: Decodable { var hooks: [String: [[String: [[String: String]]]]] }
        let hooks = try JSONDecoder().decode(Settings.self, from: Data(settings.utf8)).hooks
        for (name, input) in [("UserPromptSubmit", "{}"), ("Stop", "{\"background_tasks\":\n []}\n")] {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", try #require(hooks[name]?.first?["hooks"]?.first?["command"])]
            process.environment = [ScheduledAgent.eventsVariable: file.path, "PATH": "/usr/bin:/bin"]
            process.standardInput = pipe
            try process.run()
            try? pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try pipe.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text == "prompt\nstop {\"background_tasks\": []}\n")
        #expect(ScheduledAgentEvents(text).turn == .done)
    }

    @Test func theLastLineSaysWhereClaudeIs() {
        func turn(_ text: String) -> ScheduledAgentEvents.Turn { ScheduledAgentEvents(text).turn }
        #expect(!ScheduledAgentEvents("").hasStarted)
        #expect(ScheduledAgentEvents("prompt\n").hasStarted)
        #expect(turn("prompt\n") == .working)
        #expect(turn("prompt\nstop {\"background_tasks\":[]}\n") == .done)
        #expect(turn("prompt\nstop {}\n") == .done)
        #expect(turn("prompt\nstop {\"background_tasks\":[") == .working)
        #expect(turn("prompt\nstop {\"background_tasks\":[{\"type\":\"subagent\",\"description\":\"Translate\"}]}\n") == .waits(["subagent \"Translate\""]))
        #expect(turn("prompt\nstop {}\nprompt\n") == .working)
        #expect(turn("prompt\nasks {\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git push\"}}\n") == .asks("Bash: git push"))
        #expect(turn("prompt\nasks {}\nworks\n") == .working)
    }

    @Test func opensAFinishedSessionWithItsConfiguration() {
        #expect(ScheduledAgent.resume("s1", configuration: nil).hasPrefix("env -u CLAUDE_CONFIG_DIR claude --resume"))
        #expect(ScheduledAgent.resume("s1", configuration: "/Users/me/.claude-work").contains("CLAUDE_CONFIG_DIR="))
    }
}

#if os(macOS)
import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct AutomationCommandsTests {
    private let zone = TimeZone(identifier: "UTC")!
    // Wednesday, 9 December 2026, 12:00 UTC
    private let now = Date(timeIntervalSince1970: 1_796_817_600)

    private func parse<T>(_ argv: [String], as type: T.Type = T.self) throws -> T {
        try #require(try Agtermctl.parseAsRoot(["automation"] + argv) as? T)
    }

    private func job(_ argv: [String]) throws -> AutomationJob { try parse(["add"] + argv, as: AutomationCommands.Add.self).build(directory: "/work") }

    private func message(_ argv: [String]) -> String {
        do {
            _ = try Agtermctl.parseAsRoot(["automation"] + argv)
            return ""
        } catch { return Agtermctl.message(for: error) }
    }

    @Test func addMakesAJobFromItsOptions() throws {
        let made = try job(["deps", "--schedule", "0 9 * * wed", "--claude", "Check it", "--model", "opus", "--permission-mode", "acceptEdits",
                            "--arg=--allowedTools", "--arg=Bash(git *)", "--dir", "shop", "--env", "A=b=c", "--secret", "GH_TOKEN=github-token",
                            "--timeout", "30m", "--catch-up", "false", "--note", "why"])
        #expect(made == AutomationJob(id: "deps", schedule: "0 9 * * wed", kind: .claude, prompt: "Check it", model: "opus", permissionMode: "acceptEdits",
                                      args: ["--allowedTools", "Bash(git *)"], dir: "/work/shop", env: ["A": "b=c"], secretEnv: ["GH_TOKEN": "github-token"],
                                      timeout: 1800, catchUp: false, note: "why"))
        #expect(try made.validated() == AutomationSchedule("0 9 * * wed"))
        let monitor = try job(["web", "--schedule", "@always", "--shell", "npm start", "--restart", "failure", "--max-restarts", "3", "--restart-delay", "10s",
                               "--stop-code", "2", "--disabled"])
        #expect(monitor.restart == AutomationRestart(on: .failure, max: 3, delay: 10, stopCodes: [2]) && !monitor.enabled && monitor.dir == "/work")
    }

    @Test func addReadsAFileAndChangesIt() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("job-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"id":"a","schedule":"@daily","kind":"shell","command":"true","dir":"/tmp"}"#.utf8).write(to: file)
        let made = try job(["b", "--file", file.path, "--schedule", "@hourly"])
        #expect(made == AutomationJob(id: "b", schedule: "@hourly", kind: .shell, command: "true", dir: "/tmp"))
        try Data("{}".utf8).write(to: file)
        #expect(throws: ValidationError.self) { try job(["--file", file.path]) }

        let prompt = "Write the article.\n# Step 4: publish 'it' with \"gh pr create\" $HOME\n" + String(repeating: "More. ", count: 2000)
        try Data(prompt.utf8).write(to: file)
        let agent = try job(["c", "--schedule", "@daily", "--claude-file", file.path, "--model", "opus"])
        #expect(agent.kind == .claude && agent.prompt == prompt)
        let codex: AutomationCommands.Edit = try parse(["edit", "c", "--codex-file", file.path])
        var changed = agent
        try codex.job.apply(to: &changed)
        #expect(changed.kind == .codex && changed.prompt == prompt && changed.model == nil)
        try Data(" \n".utf8).write(to: file)
        #expect(throws: ValidationError.self) { try job(["c", "--schedule", "@daily", "--claude-file", file.path]) }
    }

    @Test func anEditChangesOnlyWhatItNames() throws {
        var job = AutomationJob(id: "a", schedule: "@daily", kind: .claude, prompt: "old", model: "opus", dir: "/tmp", env: ["A": "1", "B": "2"], note: "why")
        let edit: AutomationCommands.Edit = try parse(["edit", "a", "--claude", "new", "--env", "A=", "--env", "C=3"])
        try edit.job.apply(to: &job)
        #expect(job == AutomationJob(id: "a", schedule: "@daily", kind: .claude, prompt: "new", model: "opus", dir: "/tmp", env: ["B": "2", "C": "3"], note: "why"))
        let shell: AutomationCommands.Edit = try parse(["edit", "a", "--shell", "true"])
        try shell.job.apply(to: &job)
        #expect(job.kind == .shell && job.command == "true" && job.prompt == nil && job.model == nil)
        #expect(try edit.command() == .get("a"))
    }

    @Test func badOptionsAreRefused() {
        #expect(message(["add", "a", "--shell", "true"]).contains("give a --schedule"))
        #expect(message(["add", "a", "--schedule", "@daily"]).contains("give --shell, --claude, --codex, --claude-file or --codex-file"))
        #expect(message(["add", "--schedule", "@daily", "--shell", "true"]).contains("give the job a name"))
        #expect(throws: ValidationError.self) { try job(["a", "--schedule", "@daily", "--shell", "true", "--codex", "x"]) }
        #expect(throws: ValidationError.self) { try job(["a", "--schedule", "61 * * * *", "--shell", "true"]) }
        #expect(throws: ValidationError.self) { try job(["a", "--schedule", "@daily", "--shell", "true", "--timeout", "soon"]) }
        #expect(throws: ValidationError.self) { try job(["a", "--schedule", "@daily", "--shell", "true", "--env", "A"]) }
        #expect(message(["set"]).contains("--max-concurrent"))
        #expect(message(["secret", "set", "a", "--keep-value"]).contains("--description"))
    }

    @Test func theOtherCommandsSendTheirRequest() throws {
        func command(_ argv: [String]) throws -> AutomationCommand { try parse(argv, as: (any AutomationRequestCommand).self).command() }
        #expect(try command(["list"]) == .list)
        #expect(try command(["remove", "a"]) == .remove("a"))
        #expect(try command(["enable", "a"]) == .enable("a", true))
        #expect(try command(["disable", "a"]) == .enable("a", false))
        #expect(try command(["run", "a", "--early"]) == .run("a", early: true))
        #expect(try command(["cancel", "a.1", "--force"]) == .cancel("a.1", force: true))
        #expect(try command(["runs", "--limit", "3"]) == .runs(job: nil, limit: 3))
        #expect(try command(["log", "a"]) == .log("a", limit: AutomationCommand.defaultLog))
        #expect(try command(["session", "a.1"]) == .session(run: "a.1"))
        #expect(try command(["preview", "@daily"]) == .preview("@daily", count: 5))
        #expect(try command(["status"]) == .status)
        #expect(try command(["pause"]) == .set(paused: true, maxConcurrent: nil, logBudget: nil))
        #expect(try command(["resume"]) == .set(paused: false, maxConcurrent: nil, logBudget: nil))
        #expect(try command(["set", "--max-concurrent", "2"]) == .set(paused: nil, maxConcurrent: 2, logBudget: nil))
        #expect(try command(["secret", "list"]) == .secrets)
        #expect(try command(["secret", "set", "a", "--keep-value", "--description", "x"]) == .setSecret("a", value: nil, description: "x"))
        #expect(try command(["secret", "remove", "a"]) == .removeSecret("a"))
        #expect(try command(["message", "all", "done", "--run", "a.1"]) == .message(run: "a.1", text: "all done"))
        #expect(try command(["report", "error", "no", "network", "--run", "a.1"]) == .report(run: "a.1", .init(failed: true, note: "no network")))
    }

    @Test func aRunIsTakenFromTheEnvironment() throws {
        #expect(try currentRun(nil, environment: [AutomationPlace.runVariable: "a.1"]) == "a.1")
        #expect(try currentRun("b.2", environment: [AutomationPlace.runVariable: "a.1"]) == "b.2")
        #expect(throws: ValidationError.self) { try currentRun(nil, environment: [:]) }
    }

    @Test func theAppsCloseLeavesTheBackgroundProgram() throws {
        let state = URL(fileURLWithPath: "/tmp/rc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: state) }
        let list: AutomationCommands.List = try parse(["list", "--socket", state.appendingPathComponent("agterm.sock").path])
        #expect(throws: SocketClientError.self) { try list.send(.list) }

        let listener = try UnixSocket.listening(path: AutomationPlace.socket(inState: state))
        defer { close(listener) }
        let answer: @Sendable () -> Void = {
            let connection = accept(listener, nil, nil)
            defer { close(connection) }
            guard AutomationClient.line(from: connection, limit: 10_000) != nil else { return }
            _ = AutomationClient.send(Data(#"{"ok":true,"result":{"automation":{"jobs":[]}}}"#.utf8), to: connection)
        }
        Thread(block: answer).start()
        #expect(try list.send(.list).response.result?.automation?.jobs == [])
    }

    // MARK: - Text

    private func node(_ change: (inout AutomationNode) -> Void = { _ in }) -> AutomationNode {
        var node = AutomationNode(job: AutomationJob(id: "deps", schedule: "0 9 * * wed", kind: .claude, prompt: "Check it", dir: "/work"), words: "At 09:00 on Wednesday")
        change(&node)
        return node
    }

    private func run(_ status: AutomationRun.Status, at: TimeInterval) -> AutomationRun {
        AutomationRun(id: "deps.1", job: "deps", trigger: .schedule, status: status, queuedAt: now.timeIntervalSince1970 + at, startedAt: now.timeIntervalSince1970 + at,
                      endedAt: status.isFinished ? now.timeIntervalSince1970 + at + 65 : nil)
    }

    @Test func aListSaysWhatIsNextAndWhatWas() {
        let planned = node { ($0.nextRun, $0.lastRun) = (now.timeIntervalSince1970 + 3600, run(.succeeded, at: -7200)) }
        #expect(AutomationFormatter.list(.init(jobs: [planned]), now: now, in: zone) == "deps  At 09:00 on Wednesday  next 13:00  last 10:00: OK")
        #expect(AutomationFormatter.list(.init(jobs: [node { $0.activeRun = run(.running, at: 0) }]), now: now, in: zone).contains("[running]"))
        #expect(AutomationFormatter.list(.init(jobs: [node { $0.job.enabled = false }]), now: now, in: zone).contains("[off]"))
        #expect(AutomationFormatter.list(.init(jobs: []), now: now, in: zone) == "no automations")
    }

    @Test func aSavedJobSaysWhatIsMissing() {
        var reply = AutomationReply(jobs: [node { $0.secretsAllowed = false }])
        reply.missingSecrets = ["github-token"]
        let text = AutomationFormatter.saved(reply, now: now, in: zone)
        #expect(text.contains("automation secret set github-token") && text.contains("click Allow"))
    }

    @Test func runsAndLogsAreLines() {
        #expect(AutomationFormatter.runs(.init(runs: [run(.succeeded, at: -3600)]), now: now, in: zone) == "deps.1  11:00  1 min 5 s  Schedule  OK")
        var reply = AutomationReply(runs: [run(.succeeded, at: 0)])
        (reply.log, reply.truncated) = ("end\n", true)
        reply.runs?[0].log = "/x.log"
        #expect(AutomationFormatter.log(reply) == "(only the end; all of it: /x.log)\nend")
        var preview = AutomationReply()
        (preview.words, preview.times) = ("At 12:00", [now.timeIntervalSince1970])
        #expect(AutomationFormatter.preview(preview, in: zone) == "At 12:00\n2026-12-09 12:00")
    }
}
#endif

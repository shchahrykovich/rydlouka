import Foundation
import Testing
import agtermCore
@testable import AutomationsRuntime

/// Claude Code jobs in real zmx sessions, with a script in the place of Claude Code.
@Suite(.enabled(if: EngineFixture.hasZmx, "zmx is built by scripts/setup.sh"))
struct RunTerminalTests {
    @Test func theRunEndsWhenClaudeIsDone() async throws {
        try await offPool {
            let fixture = try EngineFixture(terminals: true, claude: """
            echo prompt >> "$RYDLOUKA_RUN_EVENTS"
            echo "working on it, full screen off: $CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN"
            echo 'stop {"background_tasks":[]}' >> "$RYDLOUKA_RUN_EVENTS"
            sleep 60
            """)
            try fixture.add(fixture.claude())
            let run = try fixture.run()
            #expect(run.status == .succeeded && run.terminal == nil && run.session?.count == 36)
            let log = try fixture.log(run.id)
            #expect(log.contains("working on it, full screen off: 1"))
            #expect(!log.contains("goes on without a terminal"))
            #expect(!fixture.isAlive(try #require(run.pid)))
        }
    }

    /// A session of the app stays attached until the user closes it, and the run must not wait for that.
    @Test func anOpenTerminalHoldsTheRunOnlyForAWhile() async throws {
        try await offPool {
            let fixture = try EngineFixture(terminals: true, claude: """
            echo prompt >> "$RYDLOUKA_RUN_EVENTS"
            while ! test -e attached; do sleep 0.1; done
            echo 'stop {"background_tasks":[]}' >> "$RYDLOUKA_RUN_EVENTS"
            sleep 60
            """)
            try fixture.add(fixture.claude())
            try fixture.ask(.run("job", early: false))
            let name = try fixture.wait("the terminal") { try fixture.node("job").activeRun?.terminal }
            let folder = AutomationPlace.terminals(inState: fixture.state)
            let client = Process()
            client.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            client.arguments = ["-q", "/dev/null", EngineFixture.zmx, "attach", name, "/bin/sh", "-c", "true"]
            client.environment = ["ZMX_DIR": folder, "TERM": "xterm", "PATH": "/usr/bin:/bin"]
            let keyboard = Pipe()
            (client.standardInput, client.standardOutput) = (keyboard, FileHandle.nullDevice)
            try client.run()
            defer { client.terminate() }
            let terminal = RunTerminal(zmx: EngineFixture.zmx, folder: folder, name: name, files: fixture.state)
            _ = try fixture.wait("the client") { terminal.isOpen ? true : nil }

            let done = Date().timeIntervalSince1970
            try Data().write(to: fixture.state.appendingPathComponent("attached"))
            let run = try fixture.wait("the end") { try fixture.node("job").activeRun == nil ? try fixture.node("job").lastRun : nil }
            #expect(run.status == .succeeded)
            #expect(try #require(run.endedAt) - done >= 3, "the user had time to type")
        }
    }

    @Test func aBackgroundTaskKeepsTheRunGoing() async throws {
        try await offPool {
            let fixture = try EngineFixture(terminals: true, claude: """
            echo prompt >> "$RYDLOUKA_RUN_EVENTS"
            echo 'stop {"background_tasks":[{"type":"subagent","description":"Translate"}]}' >> "$RYDLOUKA_RUN_EVENTS"
            sleep 2
            echo prompt >> "$RYDLOUKA_RUN_EVENTS"
            echo "translated"
            echo 'stop {"background_tasks":[]}' >> "$RYDLOUKA_RUN_EVENTS"
            sleep 60
            """)
            try fixture.add(fixture.claude())
            let log = try fixture.log(fixture.run().id)
            #expect(log.contains("1 background task still at work: subagent \"Translate\""))
            #expect(log.contains("translated"))
        }
    }

    @Test func aQuestionForAPermissionIsNews() async throws {
        try await offPool {
            let fixture = try EngineFixture(terminals: true, claude: """
            echo prompt >> "$RYDLOUKA_RUN_EVENTS"
            echo 'asks {"tool_name":"Bash","tool_input":{"command":"git push"}}' >> "$RYDLOUKA_RUN_EVENTS"
            while ! test -e allowed; do sleep 0.1; done
            echo works >> "$RYDLOUKA_RUN_EVENTS"
            echo 'stop {}' >> "$RYDLOUKA_RUN_EVENTS"
            sleep 60
            """)
            try fixture.add(fixture.claude())
            try fixture.ask(.run("job", early: false))
            let asks = try fixture.wait("the question") { try fixture.node().activeRun?.asks }
            #expect(asks == "Bash: git push")
            #expect(try fixture.node().activeRun?.terminal == "job")
            #expect(fixture.messages.first?.text.contains("git push") == true)
            try Data().write(to: fixture.state.appendingPathComponent("allowed"))
            let run = try fixture.waitForEnd(of: "job.1")
            #expect(run.status == .succeeded && run.asks == nil)
            #expect(fixture.messages.count == 1)
        }
    }

    @Test func withoutABeginningTheRunGoesOnWithoutATerminal() async throws {
        try await offPool {
            let fixture = try EngineFixture(terminals: true, claude: """
            if test "$1" = -p; then echo "printed the answer"; exit 0; fi
            echo "Do you trust this folder?"
            sleep 60
            """)
            try fixture.add(fixture.claude())
            let run = try fixture.run()
            #expect(run.status == .succeeded)
            let log = try fixture.log(run.id)
            #expect(log.contains("Do you trust this folder?") && log.contains("goes on without a terminal") && log.contains("printed the answer"))
        }
    }

    @Test func anExitInTheMiddleIsAFailure() async throws {
        try await offPool {
            let fixture = try EngineFixture(terminals: true, claude: "echo prompt >> \"$RYDLOUKA_RUN_EVENTS\"; sleep 1; echo oops; exit 5")
            try fixture.add(fixture.claude())
            let run = try fixture.run()
            #expect(run.status == .failed && run.exitCode == 5)
            #expect(try fixture.log(run.id).contains("oops"), "its screen is read before zmx forgets it")
        }
    }

    @Test func aCanceledRunClosesItsTerminal() async throws {
        try await offPool {
            let fixture = try EngineFixture(terminals: true, claude: "echo prompt >> \"$RYDLOUKA_RUN_EVENTS\"; sleep 60")
            try fixture.add(fixture.claude())
            try fixture.ask(.run("job", early: false))
            let pid = try fixture.wait("the terminal") { try fixture.node().activeRun?.terminal == nil ? nil : fixture.node().activeRun?.pid }
            try fixture.ask(.cancel("job", force: false))
            #expect(try fixture.waitForEnd(of: "job.1").status == .canceled)
            #expect(!fixture.isAlive(pid))
        }
    }
}

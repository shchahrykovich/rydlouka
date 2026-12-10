import Foundation
import Testing
import agtermCore
@testable import AutomationsRuntime

struct AutomationHostTests {
    private let standard = URL(fileURLWithPath: "/standard")

    @Test func readsItsArguments() {
        #expect(AutomationHost.Options([], standard: standard)?.state.path == "/standard")
        let options = AutomationHost.Options(["--state-dir", "/tmp/x", "--with-pid", "42"], standard: standard)
        #expect(options?.state.path == "/tmp/x" && options?.app == 42)
        #expect(AutomationHost.Options(["--state-dir"], standard: standard) == nil)
        #expect(AutomationHost.Options(["--with-pid", "x"], standard: standard) == nil)
        #expect(AutomationHost.Options(["--help", "x"], standard: standard) == nil)
    }

    @Test func thePathOfTheShellComesFirstAndUsualFoldersAreAdded() {
        let path = RunEnvironment.path(fromShell: "welcome\n__RYDLOUKA_PATH__=/me/bin:/usr/bin\nbye\n", home: "/me", tools: "/app")
        #expect(path == "/app:/me/bin:/usr/bin:/me/.local/bin:/opt/homebrew/bin:/usr/local/bin:/bin:/usr/sbin:/sbin")
        #expect(RunEnvironment.path(fromShell: nil, home: "/me", tools: nil).hasPrefix("/me/.local/bin:"))
    }

    @Test func theAppsOwnVariablesDoNotReachARun() {
        let environment = RunEnvironment(["CLAUDECODE": "1", "AGTERM_SESSION_ID": "x", "KEPT": "y", "SHELL": "/bin/sh"], tools: nil, path: "/bin")
            .environment(path: "/bin", ["CLAUDE_CONFIG_DIR": "/me/.claude-work"])
        #expect(environment["CLAUDECODE"] == nil && environment["AGTERM_SESSION_ID"] == nil)
        #expect(environment["KEPT"] == "y" && environment["CLAUDE_CONFIG_DIR"] == "/me/.claude-work" && environment["SHELL"] == "/bin/sh")
    }

    @Test func servesRequestsOnItsSocket() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            let path = AutomationPlace.socket(inState: fixture.state)
            let client = AutomationClient(path: path)
            #expect(throws: AutomationClient.Failure.notRunning) { try client.watch(after: nil) }
            let server = try AutomationServer(engine: fixture.engine, path: path) { _ in false }
            defer { server.stop() }
            let job = fixture.shell("job", "true") { $0.secretEnv = ["A": "a"] }
            #expect(try client.send(AutomationCommand.add(job, replace: false).request).result?.automation?.jobs?.first?.id == "job")
            let snapshot = try client.watch(after: nil)
            #expect(snapshot.jobs.map(\.id) == ["job"] && snapshot.messages.count == 1)
            #expect(try client.send(AutomationAppRequest(.allow, job: job)).error?.hasPrefix("only Rydlouka") == true)
            #expect(try client.send(AutomationAppRequest(.posted, message: snapshot.messages[0].id)).ok)
            #expect(try client.watch(after: snapshot.revision).messages.isEmpty)
            #expect(try client.send(ControlRequest(cmd: .tree)).error == "tree is not about automations")
            let reply = try client.exchange(Data("nonsense".utf8), timeout: 10)
            #expect(try JSONDecoder().decode(ControlResponse.self, from: reply).ok == false)
        }
    }

    @Test func anUnsignedPeerIsNotTheApp() {
        #expect(!AppPeer(helper: URL(fileURLWithPath: "/usr/bin/true")).isApp(0))
    }

    @Test func theProgramEndsWithTheApp() async throws {
        try await offPool {
            let state = URL(fileURLWithPath: "/tmp/rh-\(UUID().uuidString.prefix(8))", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: state) }
            let app = Process()
            app.executableURL = URL(fileURLWithPath: "/bin/sleep")
            app.arguments = ["60"]
            try app.run()
            let program = Process()
            program.executableURL = Bundle(for: EngineFixture.self).bundleURL.deletingLastPathComponent().appendingPathComponent("agterm-automations")
            program.arguments = ["--state-dir", state.path, "--with-pid", "\(app.processIdentifier)"]
            try program.run()
            let client = AutomationClient(path: AutomationPlace.socket(inState: state))
            let end = Date().addingTimeInterval(60)
            while (try? client.watch(after: nil)) == nil, Date() < end { usleep(50_000) }
            #expect(try client.send(AutomationCommand.status.request).result?.automation?.status?.jobs == 0)
            app.terminate()
            program.waitUntilExit()
            #expect(program.terminationStatus == 0)
            #expect(!FileManager.default.fileExists(atPath: client.path))
        }
    }
}

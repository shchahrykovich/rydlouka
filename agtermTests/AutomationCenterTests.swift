import ServiceManagement
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class AutomationCenterTests: ChatTestCase {
    private typealias Fixture = AutomationFixture

    private func make(_ program: any AutomationProgram = SilentProgram()) -> AutomationCenter {
        let center = AutomationCenter(directory: stateDir, program: program, version: "1")
        center.retry = .milliseconds(5)
        center.patience = .milliseconds(300)
        return center
    }

    // MARK: - The background program

    /// The whole way: the app, the program from its bundle, a job, and what comes back.
    func testAJobRunsInTheProgramThatComesWithTheApp() async throws {
        // the socket needs a short path
        let state = URL(fileURLWithPath: "/tmp/ryd-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: state) }
        let automations = AutomationCenter(directory: state)
        defer { automations.stop() }
        var events: [ControlEventDraft] = []
        automations.onEvents = { events += $0 }
        automations.onMessages = { [center] in center?.post($0) ?? false }

        let job = AutomationJob(id: "broken", schedule: "0 0 1 1 *", kind: .shell, command: "echo hello; exit 3", dir: "/tmp")
        let added = await automations.perform(.add(job, replace: false))
        XCTAssertTrue(added.ok, added.error ?? "")
        try await wait("the job") { automations.node("broken") != nil }
        XCTAssertEqual(automations.state, .running)

        let started = await automations.perform(.run("broken", early: false))
        XCTAssertTrue(started.ok, started.error ?? "")
        try await wait("the end of the run") { automations.runs(of: "broken").first?.status == .failed }
        XCTAssertEqual(events.last?.payload.name, "broken")
        XCTAssertEqual(events.last?.payload.state, "failed")
        XCTAssertEqual(events.last?.payload.reason, "exit code 3")
        let log = try XCTUnwrap(automations.runs(of: "broken").first?.log)
        XCTAssertTrue(AutomationLogView.read(log).text.contains("hello"))

        try await wait("the news in the chat") { try messages(ChatChannel.commonNumber).contains { $0.hasPrefix("broken: ") } }
        try await wait("the program to know") { automations.snapshot?.messages.isEmpty == true }
    }

    func testAQuestionWithoutJobsStartsNothing() async {
        let program = SilentProgram()
        let automations = make(program)
        automations.startIfNeeded()
        for command in [AutomationCommand.list, .runs(job: nil, limit: 5), .status, .secrets] {
            let response = await automations.perform(command)
            XCTAssertTrue(response.ok)
        }
        XCTAssertEqual(automations.state, .idle)
        XCTAssertEqual(program.starts, 0)
    }

    func testAProgramThatMacOSHoldsBackSaysWhatToDo() async throws {
        let program = SilentProgram()
        program.refusal = AutomationError("turn on Rydlouka in System Settings")
        let automations = make(program)
        defer { automations.stop() }
        let response = await automations.perform(.run("a", early: false))
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error, "Turn on Rydlouka in System Settings")
        XCTAssertTrue(automations.needsApproval)
    }

    func testAProgramThatDoesNotAnswerIsStartedAndThenGivenUp() async throws {
        let program = SilentProgram()
        let automations = make(program)
        defer { automations.stop() }
        let response = await automations.perform(.run("a", early: false))
        XCTAssertEqual(response.error, "the background program of the automations does not answer")
        XCTAssertGreaterThan(program.starts, 0)
    }

    func testTheInstalledProgramIsRegisteredOnceAndAgainWhenItIsSilent() async throws {
        final class Service: LoginItemService {
            var status = SMAppService.Status.notFound
            var calls: [String] = []
            func register() throws { (calls, status) = (calls + ["register"], .enabled) }
            func unregister() throws { (calls, status) = (calls + ["unregister"], .notRegistered) }
        }
        let service = Service()
        let program = LaunchedAutomationProgram(service: service)
        try program.start()
        try program.start()
        XCTAssertEqual(service.calls, ["register"])
        try await program.startAgain()
        XCTAssertEqual(service.calls, ["register", "unregister", "register"])
        service.status = .requiresApproval
        XCTAssertThrowsError(try program.start()) { XCTAssertTrue($0.localizedDescription.contains("Login Items")) }
        XCTAssertTrue(program.needsApproval)
    }

    // MARK: - What the user hears

    func testOnlyWhatChangedIsAnEvent() {
        let old = Fixture.snapshot(runs: [Fixture.run("a.1", .running), Fixture.run("b.2", .succeeded)])
        var failed = Fixture.run("a.1", .failed)
        failed.report = .init(failed: true, note: "no network")
        let new = Fixture.snapshot(runs: [Fixture.run("c.4", .queued), Fixture.run("a.3", .running), Fixture.run("b.2", .succeeded), failed])
        let events = AutomationCenter.events(from: old, to: new)
        XCTAssertEqual(events.map(\.payload.run), ["a.1", "a.3"])
        XCTAssertEqual(events.map(\.payload.reason), ["no network", nil])
    }

    func testAMessageIsPostedOnce() throws {
        let automations = make()
        automations.onMessages = { [center] in center?.post($0) ?? false }
        let message = AutomationMessage(id: 1, job: "deps", at: 0, text: "I failed")
        automations.take(Fixture.snapshot(messages: [message], revision: 1))
        automations.take(Fixture.snapshot(messages: [message, AutomationMessage(id: 2, job: "deps", at: 1, text: "Again")], revision: 2))
        XCTAssertEqual(try messages(ChatChannel.commonNumber), ["deps: I failed", "deps: Again"])
        XCTAssertEqual(try chats.read(ChatChannel.commonNumber, after: 0, limit: 9).map(\.author), [.agent, .agent])
    }

    func testTheSidebarCountsJobsAndSaysWhenOneNeedsTheUser() {
        let automations = make()
        let busy = Fixture.node("a", active: Fixture.run("a.1", .running))
        let monitor = Fixture.node("web", "@always", active: Fixture.run("web.2", .running), monitor: .init(state: .running, restarts: 0))
        automations.take(Fixture.snapshot([busy, monitor]))
        XCTAssertEqual(automations.runningCount, 1)
        XCTAssertFalse(automations.needsUser)
        automations.take(Fixture.snapshot([Fixture.node("a", secrets: ["KEY": "token"], allowed: false)], revision: 2))
        XCTAssertTrue(automations.needsUser)
    }

    // MARK: - Terminals

    func testEachRunHasATerminalToOpen() throws {
        let automations = make()
        var live = Fixture.run("deps.3", .running, session: "s3")
        live.terminal = "deps"
        let runs = [live, Fixture.run("deps.2", .succeeded, session: "s2"), Fixture.run("shell.1", .succeeded), Fixture.run("gone.1", .succeeded, session: "s")]
        let deps = Fixture.node("deps", kind: .claude, dir: docs.path, env: ["CLAUDE_CONFIG_DIR": "/Users/me/.claude-work"], active: live)
        automations.take(Fixture.snapshot([deps, Fixture.node("shell", dir: docs.path)], runs: runs))
        func command(_ target: String) throws -> String? {
            let (job, run) = try automations.terminal(target)
            return run.map { automations.sessionCommand($0, of: job, zmx: "/app/zmx", shell: "/bin/zsh") }
        }

        let attach = try XCTUnwrap(try command("deps"))
        XCTAssertTrue(attach.contains("'/app/zmx' 'attach' 'deps'"), attach)
        XCTAssertTrue(attach.contains("ZMX_DIR=" + AutomationPlace.terminals(inState: stateDir)), attach)
        let resume = try XCTUnwrap(try command("deps.2"))
        XCTAssertTrue(resume.contains("s2") && resume.contains("/Users/me/.claude-work"), resume)
        XCTAssertNil(try command("shell"), "a shell in the folder")
        XCTAssertThrowsError(try command("gone.1"))
        XCTAssertThrowsError(try command("nothing"))
    }

    func testATerminalOpensInTheFolderOfTheJobAndOnlyOnce() throws {
        let automations = make()
        actions.automations = automations
        automations.take(Fixture.snapshot([Fixture.node("shell", dir: docs.path), Fixture.node("lost", dir: "/nowhere/at/all")],
                                          runs: [Fixture.run("shell.2", .succeeded)]))
        let opened = try actions.openTerminal("shell.2")
        let workspace = try XCTUnwrap(store.folder(withID: docs.id)?.workspace)
        XCTAssertEqual(workspace.sessions(inFolder: docs.id).map(\.id), [opened])
        XCTAssertEqual(store.selectedSessionID, opened)
        XCTAssertEqual(try actions.openTerminal("shell"), opened, "the same folder, the same shell")
        XCTAssertThrowsError(try actions.openTerminal("lost")) { XCTAssertTrue($0.localizedDescription.contains("is gone")) }
    }

    // MARK: - Questions in the chats

    private func know(_ nodes: [AutomationNode], _ runs: [AutomationRun] = []) {
        let snapshot = Fixture.snapshot(nodes, runs: runs)
        center.automations = { snapshot }
    }

    func testANamedAutomationAnswersForItself() async throws {
        know([Fixture.node("deps", dir: docs.path), Fixture.node("backup")], [Fixture.run("deps.7", .failed), Fixture.run("backup.6", .succeeded)])
        stand.reply(.success(.init(text: "No network.", session: "s")))
        try await center.say("@deps why did you fail?", in: ChatChannel.commonNumber)
        try await wait("the answer") { try messages(ChatChannel.commonNumber).count == 2 }
        XCTAssertEqual(try messages(ChatChannel.commonNumber).last, "deps: No network.")
        let asked = try XCTUnwrap(stand.automations.first ?? nil)
        XCTAssertEqual(asked.name, "deps")
        XCTAssertEqual(asked.folder, docs.path)
        XCTAssertTrue(asked.about.contains("deps.7") && !asked.about.contains("backup.6"), asked.about)
        XCTAssertEqual(stand.prompts, ["why did you fail?"].map { "@deps " + $0 })
        XCTAssertEqual(stand.sessions, [nil], "Rydlouka's own session goes on without it")
        try await wait("the end") { center.answering.isEmpty && chats.activity[ChatChannel.commonNumber] == nil }
    }

    func testTwoNamedAutomationsAnswerOneAfterTheOther() async throws {
        know([Fixture.node("deps"), Fixture.node("backup")])
        stand.close()
        try await center.say("@deps @backup are you fine?", in: ChatChannel.commonNumber)
        try await wait("the first") { stand.automations.count == 1 }
        XCTAssertEqual(center.answering[ChatChannel.commonNumber], "deps")
        stand.open()
        try await wait("both answers") { try messages(ChatChannel.commonNumber).count == 3 }
        XCTAssertEqual(stand.automations.map(\.?.name), ["deps", "backup"])
    }

    func testAnAutomationAnswersInTheChannelWhereItIsNamed() async throws {
        know([Fixture.node("deps")])
        let number = try channel()
        stand.reply(.success(.init(text: "All green.", session: "s")))
        try await center.say("run @deps now", in: number)
        try await wait("the answer") { try messages(number).count == 2 }
        XCTAssertEqual(try messages(number).last, "deps: All green.")
        XCTAssertEqual(stand.automations.map(\.?.name), ["deps"])
        XCTAssertEqual(stand.places.map(\.chat), [number])
        XCTAssertEqual(try messages(ChatChannel.commonNumber), [])
    }

    func testAFolderAndAnAutomationOfOneMessageBothGetIt() async throws {
        know([Fixture.node("deps")])
        let number = try channel()
        try await center.say("@docs @deps look at this", in: number)
        try await wait("the answer") { try messages(number).contains("deps: ok") }
        XCTAssertEqual(try chats.read(number, after: 0, limit: 9).first?.note, "Opened a session in docs")
    }

    func testAFolderKeepsItsNameFromAnAutomation() throws {
        know([Fixture.node("docs"), Fixture.node("deps")])
        let number = try channel()
        XCTAssertEqual(center.automations(of: try XCTUnwrap(chats.channel(number))).map(\.id), ["deps"])
        XCTAssertEqual(center.automations(of: try XCTUnwrap(chats.channel(ChatChannel.commonNumber))).map(\.id), ["docs", "deps"])
    }

    func testStopLeavesTheQuestionsOfOtherChats() async throws {
        know([Fixture.node("deps"), Fixture.node("backup")])
        let number = try channel()
        stand.close()
        try await center.say("@deps @backup one", in: ChatChannel.commonNumber)
        try await center.say("@deps @backup two", in: number)
        try await wait("a question in each") { stand.automations.count == 2 }
        center.stop(number)
        stand.open()
        try await wait("the common chat") { try messages(ChatChannel.commonNumber).count == 3 }
        try await wait("the end") { center.answering.isEmpty }
        XCTAssertEqual(stand.automations.count, 3)
    }

    func testAskInChatPutsTheNameInTheField() {
        let number = ChatChannel.commonNumber
        know([Fixture.node("deps"), Fixture.node("backup")])
        actions.ask(automation: "deps", in: store)
        XCTAssertEqual(store.windowView, .chat)
        XCTAssertEqual(center.drafts[number], "@deps ")
        actions.ask(automation: "deps", in: store)
        XCTAssertEqual(center.drafts[number], "@deps ")
        actions.ask(automation: "backup", in: store)
        XCTAssertEqual(center.drafts[number], "@backup ", "a name without a question is dropped")
        center.drafts[number] = "why is it red?"
        actions.ask(automation: "deps", in: store)
        XCTAssertEqual(center.drafts[number], "@deps why is it red?")
    }
}

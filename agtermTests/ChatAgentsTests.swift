import ClaudeUsage
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ChatAgentsTests: ChatTestCase {
    /// An agent that got its first task and is idle now.
    private func idleAgent(in number: Int) async throws -> Session {
        try await center.say("@app first", in: number)
        let session = try XCTUnwrap(store.folder(withID: app.id)?.workspace.sessions(inFolder: app.id).first)
        stand.running = [session.id: .working]
        await agents.check()
        agents.didWrite(session.id)
        stand.running = [session.id: .idle]
        await agents.check()
        return session
    }

    func testTheNextTaskGoesToTheSameSession() async throws {
        let number = try channel()
        _ = try await idleAgent(in: number)
        try await center.say("@app second", in: number)
        XCTAssertEqual(typed, ["Task from the chat # general, number \(number): second"])
        try await center.say("@app /clear", in: number)
        XCTAssertEqual(typed.count, 1, "the agent works now")
        XCTAssertEqual(store.folder(withID: app.id)?.workspace.sessions(inFolder: app.id).count, 1)
    }

    func testAnAgentMovedIntoAnotherFolderGetsNoTaskOfThatFolder() async throws {
        let number = try channel()
        let moved = try await idleAgent(in: number)
        store.moveSessions([moved.id], toFolder: docs.id)
        XCTAssertEqual(store.folder(ofSession: moved.id)?.id, docs.id)
        try await center.say("@docs write", in: number)
        XCTAssertEqual(typed, [], "its Claude Code works in the folder app")
        XCTAssertEqual(store.folder(withID: docs.id)?.workspace.sessions(inFolder: docs.id).count, 2)
    }

    func testABusyAgentGetsTheTaskWhenItIsFree() async throws {
        let number = try channel()
        let session = try await idleAgent(in: number)
        stand.running = [session.id: .working]
        await agents.check()
        try await center.say("@app /clear", in: number)
        XCTAssertEqual(try chats.read(number, after: 0, limit: 10).last?.note, "app gets it when it is free")
        await agents.check()
        XCTAssertEqual(typed, [])

        stand.running = [session.id: .idle]
        await agents.check()
        XCTAssertEqual(typed, ["/clear"])
    }

    func testAHeldTaskWhoseAgentEndedIsTold() async throws {
        let number = try channel()
        let session = try await idleAgent(in: number)
        stand.running = [session.id: .working]
        await agents.check()
        try await center.say("@app second", in: number)
        stand.running = [:]
        await agents.check()
        XCTAssertEqual(try messages(number).last,
                       "Rydlouka: app did not get the last task: its Claude Code has ended. Send the task again to open a new session.")
        try await center.say("@app second", in: number)
        XCTAssertEqual(store.folder(withID: app.id)?.workspace.sessions(inFolder: app.id).count, 2)
    }

    func testAnAgentThatWaitsIsShownAndNeverGetsATaskAsItsAnswer() async throws {
        let number = try channel()
        let session = try await idleAgent(in: number)
        agents.waits(session.id, command: "git push")
        XCTAssertEqual(chats.waiting(in: number).map(\.wait.command), ["git push"])
        XCTAssertEqual(session.agentIndicator.status, .blocked)

        try await center.say("@app second", in: number)
        XCTAssertEqual(typed, [])
        stand.running = [session.id: .waiting]
        await agents.check(now: Date().addingTimeInterval(60))
        XCTAssertEqual(chats.waiting(in: number).map(\.wait.command), ["git push"], "the command stays on the card")

        stand.running = [session.id: .working]
        await agents.check(now: Date().addingTimeInterval(60))
        XCTAssertTrue(chats.waits.isEmpty)
        XCTAssertEqual(session.agentIndicator.status, .idle)
    }

    func testAStatusFromElsewhereStaysWhenTheWaitEnds() async throws {
        let session = try await idleAgent(in: try channel())
        store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: session.id)
        agents.waits(session.id, command: nil)
        agents.endWait(session.id)
        XCTAssertEqual(session.agentIndicator.status, .blocked)
    }

    func testANewSessionWithoutASignOfLifeAsksSomething() async throws {
        let number = try channel()
        try await center.say("@app first", in: number)
        await agents.check(now: Date().addingTimeInterval(5))
        XCTAssertTrue(chats.waits.isEmpty)
        await agents.check(now: Date().addingTimeInterval(60))
        XCTAssertEqual(chats.waiting(in: number).count, 1)
    }

    func testAnAgentThatEndsWithoutAWordIsToldOnce() async throws {
        let number = try channel()
        try await center.say("@app first", in: number)
        let session = try XCTUnwrap(chats.allAgents.first?.session)
        stand.running = [session: .working]
        await agents.check()
        stand.running = [session: .idle]
        await agents.check()
        await agents.check()
        XCTAssertEqual(try messages(number), ["You: @app first", "Rydlouka: app is done and wrote nothing here. Its session shows the result."])
    }

    func testAClosedSessionLeavesNoCard() async throws {
        let session = try await idleAgent(in: try channel())
        agents.waits(session.id, command: "ls")
        store.closeSession(session.id)
        await agents.check()
        XCTAssertTrue(chats.waits.isEmpty)
    }
}

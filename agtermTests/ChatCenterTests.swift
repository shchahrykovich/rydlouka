import ClaudeUsage
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ChatCenterTests: ChatTestCase {
    // MARK: - The Claude of a chat

    func testClaudeAnswersAMessageWithoutANameAndKnowsItsWorkspace() async throws {
        let number = try channel()
        stand.reply(.success(.init(text: " Two folders. \n", session: "first")))
        try await center.say("which folders?", in: number)
        try await wait("the answer") { try messages(number).count == 2 }

        XCTAssertEqual(try messages(number), ["You: which folders?", "Rydlouka: Two folders."])
        let place = try XCTUnwrap(stand.places.first)
        XCTAssertEqual(place.workspace, "work")
        XCTAssertEqual(place.folders.map(\.name), ["app", "docs"])
        try await wait("the end") { chats.activity[number] == nil }

        try await center.say("and now?", in: number)
        try await wait("the second answer") { stand.prompts.count == 2 }
        XCTAssertEqual(stand.sessions, [nil, "first"])
        XCTAssertEqual(stand.prompts, ["which folders?", "and now?"])
    }

    func testTheCommonChatSeesTheFoldersOfAllWorkspaces() async throws {
        let other = store.addWorkspace(name: "other")
        _ = try store.addFolder(stateDir.path, toWorkspace: other.id).get()
        try await center.say("hello", in: ChatChannel.commonNumber)
        try await wait("the question") { !stand.places.isEmpty }
        let place = try XCTUnwrap(stand.places.first)
        XCTAssertNil(place.workspace)
        XCTAssertEqual(place.folders.count, 3)
    }

    func testWhatIsWrittenDuringAnAnswerIsReadInTheNextOne() async throws {
        let number = try channel()
        stand.close()
        try await center.say("one", in: number)
        try await wait("the first question") { stand.prompts.count == 1 }
        try await center.say("two", in: number)
        try await center.say("three", in: number)
        stand.open()
        try await wait("the second question") { stand.prompts.count == 2 }
        XCTAssertEqual(stand.prompts, ["one", "[You] two\n\n[You] three"])
    }

    func testAForgottenSessionIsStartedAgainAndAFailureIsTold() async throws {
        let number = try channel()
        stand.reply(.success(.init(text: "ok", session: "old")), .failure(.failed("No conversation found with session ID: old")),
                    .success(.init(text: "again", session: "new")), .failure(.failed("limit reached")))
        for (text, count) in [("one", 2), ("two", 4), ("three", 6)] {
            try await center.say(text, in: number)
            try await wait("the answer to \(text)") { try messages(number).count == count && chats.activity[number] == nil }
        }
        XCTAssertEqual(stand.sessions, [nil, "old", nil, "new"])
        XCTAssertEqual(stand.prompts[1], "two")
        let again = stand.prompts[2]
        XCTAssertTrue(again.contains("[You] one\n\n[Rydlouka] ok"), again)
        XCTAssertTrue(again.hasSuffix("\n\n[You] two"), again)
        XCTAssertEqual(again.components(separatedBy: "[You] two").count, 2, "once, as a new message")
        XCTAssertEqual(stand.prompts[3], "three")
        XCTAssertEqual(try messages(number).suffix(3), ["Rydlouka: again", "You: three", "Rydlouka: Claude Code could not answer: limit reached"])
    }

    func testACallRydloukaWasRefusedRunsOnlyWhenTheUserAllowsIt() async throws {
        let number = try channel()
        let refused = ChatDenial(shown: "tool disable x", rule: "Bash(tool disable x)")
        stand.reply(.success(.init(text: "I may not.", session: "s1", denials: [refused])))
        try await center.say("turn it off", in: number)
        try await wait("the card") { center.permissions[number] != nil }
        XCTAssertEqual(center.status(of: number), .blocked)
        try await center.say("why?", in: number)
        XCTAssertEqual(center.status(of: number), .active)
        try await wait("the next answer") { stand.prompts.count == 2 && chats.activity[number] == nil }
        XCTAssertNil(center.permissions[number], "a new answer replaces the card")
        stand.reply(.success(.init(text: "Still no.", session: "s2", denials: [refused])))
        try await center.say("again", in: number)
        try await wait("the card") { center.permissions[number] != nil }
        stand.reply(.success(.init(text: "Refused again.", session: "s2", denials: [refused])))
        center.allow(number)
        try await wait("the allowed run") { stand.prompts.count == 4 && chats.activity[number] == nil }
        XCTAssertNil(center.permissions[number], "what Allow could not help is not offered again")
        XCTAssertEqual(center.status(of: number), .idle)
        XCTAssertEqual(stand.allowed, [[], [], [], ["Bash(tool disable x)"]])
        XCTAssertEqual(stand.sessions.last, "s2")
        XCTAssertTrue(stand.prompts[3].contains("tool disable x"), stand.prompts[3])
    }

    func testRydloukaReadsWhatTheAppWroteInHerName() async throws {
        let number = try channel()
        try await center.say("@docs", in: number)
        try await center.say("what went wrong?", in: number)
        try await wait("the question") { stand.prompts.count == 1 }
        XCTAssertEqual(stand.prompts, ["[You] @docs\n\n[App] Write the task after the name.\n\n[You] what went wrong?"])
    }

    // MARK: - Tasks

    func testANamedFolderGetsTheTaskAndClaudeStaysSilent() async throws {
        let number = try channel()
        try await center.say("@docs add a page", in: number)

        let session = try XCTUnwrap(store.folder(withID: docs.id)?.workspace.sessions(inFolder: docs.id).first)
        XCTAssertEqual(chats.chat(ofAgent: session.id), number)
        XCTAssertEqual(session.initialCwd, docs.path)
        XCTAssertNotEqual(store.selectedSessionID, session.id, "a task never takes the user away from the chat")
        XCTAssertEqual(try chats.read(number, after: 0, limit: 10).map(\.note), ["Opened a session in docs"])
        XCTAssertTrue(stand.prompts.isEmpty)

        let files = try XCTUnwrap(FileManager.default.subpaths(atPath: stateDir.appendingPathComponent("chats/agents").path))
        let task = try XCTUnwrap(files.first { $0.hasSuffix("task.txt") })
        XCTAssertEqual(try String(contentsOf: stateDir.appendingPathComponent("chats/agents/" + task), encoding: .utf8), "add a page")
    }

    func testRydloukaAnswersWhenSheIsNamedAndPassesTheWorkOnHerself() async throws {
        let number = try channel()
        stand.reply(.success(.init(text: "Done.", session: "s")))
        try await center.say("@Rydlouka ask @docs to add a page", in: number)
        try await wait("the answer") { try messages(number).count == 2 }
        XCTAssertEqual(try messages(number).last, "Rydlouka: Done.")
        XCTAssertEqual(try chats.read(number, after: 0, limit: 9).map(\.author), [.user, .assistant])
        XCTAssertNil(agents.session(of: docs, in: try XCTUnwrap(store.workspaces.first { $0.id == work })))
    }

    func testANameWithoutATaskOpensNothing() async throws {
        let number = try channel()
        try await center.say("@docs", in: number)
        XCTAssertEqual(try messages(number), ["You: @docs", "Rydlouka: Write the task after the name."])
        XCTAssertTrue(chats.allAgents.isEmpty)
    }

    func testAFolderCanBeAddedFromTheChat() throws {
        let empty = store.addWorkspace(name: "empty")
        center.chooseFolder = { _ in nil }
        XCTAssertNil(try center.addFolder(to: empty.id))
        center.chooseFolder = { [app] _ in app?.path }
        XCTAssertEqual(try center.addFolder(to: empty.id)?.name, "app")
        XCTAssertEqual(store.workspaces.first { $0.id == empty.id }?.folders.map(\.path), [app.path])
        center.chooseFolder = { _ in "/no/such/folder" }
        XCTAssertThrowsError(try center.addFolder(to: empty.id))
    }

    func testAFolderThatIsGoneIsTold() async throws {
        let number = try channel()
        store.removeFolder(app.id)
        do {
            _ = try await center.give("x", to: app, chat: number)
            XCTFail("the folder is not in a workspace")
        } catch {
            XCTAssertEqual(error as? WorkspaceFolderRefusal, .noSuchFolder("app"))
        }
    }

    func testAMessageBecomesAnEvent() throws {
        let number = try channel()
        let message = try chats.post("done", to: number, author: .agent, name: "docs", session: work)
        let event = ChatCenter.draft(try XCTUnwrap(chats.channel(number)), .message(message))
        XCTAssertEqual(event.payload.chat, number)
        XCTAssertEqual(event.payload.from, "docs")
        XCTAssertEqual(event.payload.messageID, String(message.id))
    }
}

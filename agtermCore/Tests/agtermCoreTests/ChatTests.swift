#if canImport(SQLite3)
import Foundation
import SQLite3
import Testing
@testable import agtermCore

@MainActor
struct ChatTests {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("chats-\(UUID().uuidString)/chats.sqlite")
    private let work = UUID()

    private func open() throws -> Chats { try Chats(ChatStore(file)) }

    private func failure(_ body: () throws -> Void) -> String? {
        do { try body() } catch { return error.localizedDescription }
        return nil
    }

    @Test func theCommonChatIsAlwaysThereAndStays() throws {
        let chats = try open()
        #expect(chats.channels.map(\.number) == [ChatChannel.commonNumber])
        #expect(chats.channels[0].isCommon && chats.channels[0].title == "# general" && chats.channels[0].name == "general")
        #expect(failure { try chats.remove(1) } == "the common chat always stays, with its name")
        #expect(failure { try chats.rename(1, to: "x") } == "the common chat always stays, with its name")
    }

    @Test func theFirstChannelIsGeneralAndTheNextOnesNeedAName() throws {
        let chats = try open()
        let first = try chats.create(nil, in: work)
        #expect(first.number == 2 && first.title == "# general")
        #expect(failure { _ = try chats.create(nil, in: work) } == "the workspace already has a channel: give the new one a name")
        #expect(try chats.create("# Deploys of Today ", in: work).name == "deploys-of-today")
        #expect(try chats.create("GENERAL", in: work) == first)
        #expect(failure { _ = try chats.create(" # ", in: work) } == "a channel needs a name")
        #expect(try chats.create("general", in: UUID()).number == 4)
    }

    @Test func aNumberIsNeverUsedAgain() throws {
        let chats = try open()
        let first = try chats.create(nil, in: work)
        try chats.post("hello", to: first.number, author: .agent, name: "app")
        try chats.remove(first.number)
        #expect(failure { try chats.post("late", to: 2, author: .agent, name: "app") } == "there is no chat 2")
        #expect(try chats.create(nil, in: work).number == 3)
        #expect(try open().channels.map(\.number) == [1, 3])
    }

    @Test func renamingKeepsTheNumberAndRefusesATakenName() throws {
        let chats = try open()
        let first = try chats.create(nil, in: work)
        _ = try chats.create("deploys", in: work)
        #expect(failure { try chats.rename(first.number, to: "Deploys") } == "there is already a channel # deploys")
        try chats.rename(first.number, to: "news")
        #expect(try open().channel(first.number)?.name == "news")
    }

    @Test func messagesAreKeptInOrderWithTheirAuthors() throws {
        let chats = try open()
        let session = UUID()
        let mine = try chats.post("it's \"quoted\"; DROP TABLE message;\n-- да", to: 1, author: .user, name: "You")
        try chats.post("done", to: 1, author: .agent, name: "app", session: session)
        try chats.setNote("Sent to app", of: mine)
        let again = try open()
        try again.open(1)
        let messages = try #require(again.loaded[1])
        #expect(messages.map(\.text) == ["it's \"quoted\"; DROP TABLE message;\n-- да", "done"])
        #expect(messages.map(\.author) == [.user, .agent])
        #expect(messages.map(\.note) == ["Sent to app", nil])
        #expect(messages[1].session == session)
    }

    @Test func messagesOfOthersAreUnreadUntilTheChatIsOpened() throws {
        let chats = try open()
        try chats.post("question", to: 1, author: .user, name: "You")
        #expect(chats.unread.isEmpty)
        try chats.post("one", to: 1, author: .agent, name: "app")
        try chats.post("two", to: 1, author: .assistant, name: "Rydlouka")
        #expect(chats.unread == [1: 2])
        #expect(try open().unread == [1: 2])
        try chats.open(1)
        #expect(chats.unread.isEmpty)
        chats.isOnScreen = { $0 == 1 }
        try chats.post("three", to: 1, author: .agent, name: "app")
        #expect(try open().unread.isEmpty)
    }

    @Test func aLongChatIsReadInParts() throws {
        let chats = try open()
        for number in 1 ... Chats.page + 5 { try chats.post("\(number)", to: 1, author: .agent, name: "app") }
        try chats.open(1)
        #expect(chats.loaded[1]?.first?.text == "6" && chats.hasEarlier[1] == true)
        try chats.loadEarlier(1)
        #expect(chats.loaded[1]?.map(\.text) == (1 ... Chats.page + 5).map(String.init))
        #expect(chats.hasEarlier[1] == false)
        #expect(try chats.read(1, after: 103, limit: 10).map(\.text) == ["104", "105"])
        #expect(try chats.read(1, after: 0, limit: 2).map(\.text) == ["104", "105"])
    }

    @Test func claudeGetsOnlyWhatItHasNotRead() throws {
        let chats = try open()
        let first = try chats.post("one", to: 1, author: .user, name: "You")
        #expect(try chats.forClaude(1).session == nil)
        try chats.setClaude("abc", through: first.id, of: 1)
        try chats.post("two", to: 1, author: .agent, name: "app")
        let next = try open().forClaude(1)
        #expect(next.session == "abc" && next.messages.map(\.text) == ["two"])
    }

    @Test func aWaitBelongsToTheChatOfItsAgentAndKeepsItsCommand() throws {
        let chats = try open()
        let channel = try chats.create(nil, in: work).number
        let agent = UUID(), stranger = UUID()
        try chats.setAgent(agent, chat: 1)
        try chats.setAgent(agent, chat: channel)
        chats.setWaiting(agent, command: "git push origin main")
        chats.setWaiting(agent, command: nil)
        chats.setWaiting(stranger, command: "ls")
        #expect(chats.waiting(in: channel).map(\.wait.command) == ["git push origin main"])
        #expect(chats.waiting(in: 1).isEmpty)
        chats.endWaiting(agent)
        #expect(chats.waiting(in: channel).isEmpty)
        #expect(try open().chat(ofAgent: agent) == channel)
        try chats.remove(channel)
        #expect(chats.chat(ofAgent: agent) == nil)
    }

    @Test func everyChangeIsReported() throws {
        let chats = try open()
        var changes: [String] = []
        chats.onChange = { channel, change in
            switch change {
            case .created: changes.append("created \(channel.name)")
            case .renamed: changes.append("renamed \(channel.name)")
            case .removed: changes.append("removed \(channel.name)")
            case .message(let message): changes.append("message \(message.text)")
            }
        }
        let channel = try chats.create(nil, in: work)
        _ = try chats.create("general", in: work)
        try chats.rename(channel.number, to: "news")
        try chats.rename(channel.number, to: "news")
        try chats.post("hi", to: channel.number, author: .user, name: "You")
        try chats.remove(channel.number)
        #expect(changes == ["created general", "renamed news", "message hi", "removed news"])
    }

    @Test func theFileIsForItsOwnerOnly() throws {
        _ = try open()
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aSentFileOutlivesItsOriginalAndABadOneLeavesNoMessage() throws {
        let chats = try open()
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("chat-files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outside) }
        let one = outside.appendingPathComponent("one/chart.png"), two = outside.appendingPathComponent("two/chart.png")
        for (url, text) in [(one, "first"), (two, "second")] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try chats.post("", to: 1, author: .agent, name: "app", files: [one, two])
        try FileManager.default.removeItem(at: outside.appendingPathComponent("one"))
        #expect(failure { try chats.post("x", to: 1, author: .agent, name: "app", files: [two, outside]) } == "\(outside.lastPathComponent) is a folder: only files can be sent")
        #expect(failure { try chats.post("x", to: 1, author: .agent, name: "app", files: [one]) } == "cannot read \(one.path)")
        let kept = try open().read(1, after: 0, limit: 10)
        #expect(kept.count == 1 && kept[0].files.map(\.name) == ["chart.png", "chart 2.png"])
        #expect(try kept[0].files.map { try String(contentsOf: $0.url, encoding: .utf8) } == ["first", "second"])
        // a build from before files opens only a user_version it knows
        var database: OpaquePointer?
        #expect(sqlite3_open(file.path, &database) == SQLITE_OK)
        var statement: OpaquePointer?
        sqlite3_prepare_v2(database, "PRAGMA user_version", -1, &statement, nil)
        sqlite3_step(statement)
        #expect(sqlite3_column_int(statement, 0) == 1)
        sqlite3_finalize(statement)
        sqlite3_close(database)
    }

    @Test func aFileOfANewerAppIsLeftAlone() throws {
        _ = try open()
        var database: OpaquePointer?
        #expect(sqlite3_open(file.path, &database) == SQLITE_OK)
        #expect(sqlite3_exec(database, "PRAGMA user_version = 2", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(database)
        #expect(failure { _ = try open() } == "the chats were saved by a newer version of the app")
    }
}

struct ChatMentionTests {
    private let folders = ["app", "app-2", "Слайды"]

    @Test(arguments: [
        ("@app add a page", ["app"], "add a page"),
        ("@APP-2: add a page", ["app-2"], "add a page"),
        ("@app, @Слайды add new ones", ["app", "Слайды"], "add new ones"),
        ("compare @app and @app-2", ["app", "app-2"], "compare @app and @app-2"),
        ("@app", ["app"], ""),
        ("@app look at @app/x", ["app"], "look at @app/x")
    ] as [(String, [String], String)])
    func namesOfFoldersAreFound(_ text: String, _ names: [String], _ task: String) {
        #expect(ChatMention.parse(text, folders: folders) == ChatMention(folders: names, task: task))
    }

    @Test(arguments: ["hello", "@apps add", "me@app.com", "@", "@nobody do it", ""])
    func otherTextIsForClaude(_ text: String) {
        #expect(ChatMention.parse(text, folders: folders) == nil)
    }

    @Test func theListOpensWhileANameIsTyped() {
        #expect(ChatMention.typed(in: "@") == "")
        #expect(ChatMention.typed(in: "ask @ap") == "ap")
        #expect(ChatMention.typed(in: "@app ") == nil)
        #expect(ChatMention.typed(in: "me@app") == nil)
        #expect(ChatMention.typed(in: "hello") == nil)
    }

    @Test(arguments: [
        ("@", ["rydlouka", "folder:kola-site", "folder:site", "folder:docs"]),
        ("ask @SITE", ["folder:site", "folder:kola-site"]),
        ("@do", ["folder:docs"]),
        ("@ry", ["rydlouka"]),
        ("@wor", [])
    ] as [(String, [String])])
    func theListHoldsTheNamesWithTheTypedPart(_ text: String, _ names: [String]) {
        let folders = ["kola-site", "site", "docs"].map { WorkspaceFolder(path: "/\($0)", name: $0) }
        #expect(ChatMention.choices(for: text, among: folders, canAddFolder: true)?.map(\.id) == names)
    }

    @Test func automationsAreNamedInTheCommonChat() {
        let jobs = ["deps-check", "ci-watch"].map {
            AutomationNode(job: AutomationJob(id: $0, schedule: "@daily", kind: .shell, command: "true", dir: "/"), words: "every day")
        }
        func names(_ text: String) -> [String]? { ChatMention.choices(for: text, among: [], automations: jobs, canAddFolder: false)?.map(\.id) }
        #expect(names("@") == ["rydlouka", "automation:deps-check", "automation:ci-watch"])
        #expect(names("@che") == ["automation:deps-check"])
        #expect(names("@deps-check") == nil)
    }

    @Test func aWorkspaceWithoutFoldersOffersToAddOne() {
        #expect(ChatMention.choices(for: "@wor", among: [], canAddFolder: true) == [.addFolder])
        #expect(ChatMention.choices(for: "@", among: [], canAddFolder: true) == [.assistant, .addFolder])
        #expect(ChatMention.choices(for: "@", among: [], canAddFolder: false) == [.assistant])
    }

    @Test(arguments: ["@docs", "@Rydlouka", "wor", "@wor is"])
    func theListIsClosedWhenNoNameIsBeingTyped(_ text: String) {
        #expect(ChatMention.choices(for: text, among: [WorkspaceFolder(path: "/docs", name: "docs")], canAddFolder: true) == nil)
    }

    @Test func namesAreShownApart() {
        let pieces = ChatMention.pieces(of: "@app and @app-2, me@app", folders: folders)
        #expect(pieces.map(\.text) == ["@app", " and ", "@app-2", ", me@app"])
        #expect(pieces.map(\.isFolder) == [true, false, true, false])
    }
}
#endif

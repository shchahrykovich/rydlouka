import ClaudeUsage
import XCTest
@testable import agterm
import agtermCore

/// A window with the workspace "work", two folders on disk, and chats whose Claude and terminals are stand-ins.
@MainActor
class ChatTestCase: XCTestCase {
    final class Stand: @unchecked Sendable {
        private struct Question {
            let prompt: String
            let claude: ChatClaude
        }

        private let lock = NSLock()
        private var states: [UUID: RunningSession.State] = [:]
        private var replies: [Result<ChatClaude.Reply, ChatClaude.Failure>] = []
        private var asked: [Question] = []
        private var gate: DispatchSemaphore?

        var running: [UUID: RunningSession.State] {
            get { lock.withLock { states } }
            set { lock.withLock { states = newValue } }
        }

        var prompts: [String] { lock.withLock { asked.map(\.prompt) } }
        var sessions: [String?] { lock.withLock { asked.map(\.claude.session) } }
        var places: [ChatPlace] { lock.withLock { asked.map(\.claude.place) } }
        var automations: [ChatAutomation?] { lock.withLock { asked.map(\.claude.automation) } }
        var allowed: [[String]] { lock.withLock { asked.map { $0.claude.allowed.map(\.rule) } } }

        func reply(_ results: Result<ChatClaude.Reply, ChatClaude.Failure>...) { lock.withLock { replies += results } }

        /// The next answers wait until `open` is called.
        func close() { lock.withLock { gate = DispatchSemaphore(value: 0) } }

        func open() {
            lock.withLock {
                gate?.signal()
                gate = nil
            }
        }

        func answer(_ claude: ChatClaude, _ prompt: String) throws -> ChatClaude.Reply {
            let (gate, result) = lock.withLock {
                asked.append(Question(prompt: prompt, claude: claude))
                return (self.gate, replies.isEmpty ? .success(ChatClaude.Reply(text: "ok", session: "s")) : replies.removeFirst())
            }
            if let gate, gate.wait(timeout: .now() + 30) == .success { gate.signal() }
            return try result.get()
        }
    }

    var stateDir: URL!
    var library: WindowLibrary!
    var actions: AppActions!
    var store: AppStore!
    var center: ChatCenter!
    var work: UUID!
    var app: WorkspaceFolder!
    var docs: WorkspaceFolder!
    var typed: [String] = []
    let stand = Stand()

    var chats: Chats { center.chats }
    var agents: ChatAgents { center.agents }

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-chat-tests-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        for name in ["app", "docs"] {
            try FileManager.default.createDirectory(at: stateDir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        library = WindowLibrary(directory: stateDir)
        actions = AppActions(library: library)
        store = try XCTUnwrap(library.activeStore)
        work = store.addWorkspace(name: "work").id
        app = try store.addFolder(stateDir.appendingPathComponent("app").path, toWorkspace: work).get()
        docs = try store.addFolder(stateDir.appendingPathComponent("docs").path, toWorkspace: work).get()
        center = try makeCenter()
        actions.chatCenter = center
    }

    override func tearDown() async throws {
        stand.open()
        center.stopAll()
        (center, actions, store, library) = (nil, nil, nil, nil)
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    func makeCenter() throws -> ChatCenter {
        let stand = stand
        let center = ChatCenter(chats: try Chats(ChatStore(ChatStore.file(in: stateDir))), library: library, state: stateDir,
                                configurations: { ClaudeConfigurations() },
                                answerer: { claude, prompt, _, _ in try stand.answer(claude, prompt) })
        center.agents.cli = "cli"
        center.agents.reader = { _ in stand.running }
        center.agents.comesBack = { false }
        center.agents.type = { [weak self] text, _ in
            self?.typed.append(text)
            return true
        }
        return center
    }

    func channel() throws -> Int { try chats.create(nil, in: work).number }

    func messages(_ number: Int) throws -> [String] {
        try chats.read(number, after: 0, limit: 100).map { "\($0.name): \($0.text)" }
    }

    func wait(_ what: String, until isDone: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(30)
        while try !isDone() {
            guard Date() < deadline else { return XCTFail("not in time: \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

import agtermCore
import AppKit
import ClaudeUsage
import Observation

/// Everything behind the chats: the messages, Rydlouka, who answers in each chat through Claude Code, and the agents that get tasks there.
@MainActor
@Observable
final class ChatCenter {
    typealias Answerer = @Sendable (ChatClaude, String, ChatProcess, @escaping @Sendable (String) -> Void) throws -> ChatClaude.Reply

    let chats: Chats
    let agents: ChatAgents
    /// What the user has typed and not sent, by chat.
    var drafts: [Int: String] = [:]
    /// The files picked for the next message, by chat.
    var attachments: [Int: [URL]] = [:]
    @ObservationIgnored var chooseFolder: @MainActor (AppStore) -> String? = WorkspaceSidebar.Coordinator.folderFromPanel
    /// What the background program of the automations said last; they answer in every chat.
    @ObservationIgnored var automations: @MainActor () -> AutomationSnapshot? = { nil }
    /// The automation that answers now, by chat; none while Rydlouka does.
    private(set) var answering: [Int: String] = [:]
    /// What Rydlouka's last answer was refused, by chat, until the user allows or denies it or a new answer starts.
    private(set) var permissions: [Int: Permission] = [:]

    struct Permission: Equatable {
        let session: String
        /// The last message the refused answer read.
        let through: Int
        let denials: [ChatDenial]
    }

    @ObservationIgnored private let library: WindowLibrary
    @ObservationIgnored private let configurations: () -> ClaudeConfigurations
    @ObservationIgnored private let answerer: Answerer
    @ObservationIgnored private var runs: [Int: ChatProcess] = [:]
    /// The chats with a message that Rydlouka has to answer.
    @ObservationIgnored private var wanted: Set<Int> = []
    /// What the user asked automations, oldest first.
    @ObservationIgnored private var questions: [(job: String, message: ChatMessage)] = []
    /// The refusals the user allowed, to run next in their chat.
    @ObservationIgnored private var allowed: [Int: Permission] = [:]

    init(chats: Chats, library: WindowLibrary, state: URL, configurations: @escaping () -> ClaudeConfigurations, answerer: Answerer? = nil) {
        self.chats = chats
        self.library = library
        self.configurations = configurations
        self.answerer = answerer ?? Self.answerer(directory: state.appendingPathComponent("chats/claude", isDirectory: true))
        agents = ChatAgents(chats: chats, library: library, state: state, configurations: configurations)
        agents.onFailure = { [weak self] in self?.report($0, in: $1) }
        chats.isOnScreen = { [weak library] number in
            guard NSApp?.isActive == true, let library else { return false }
            return library.openIDs().contains { library.store(for: $0)?.shownChat?.number == number }
        }
        chats.onChange = { [weak library] channel, change in library?.emitAppEvent(Self.draft(channel, change)) }
    }

    static func draft(_ channel: ChatChannel, _ change: Chats.Change) -> ControlEventDraft {
        var payload = ControlEventPayload(name: channel.name)
        payload.chat = channel.number
        var session: UUID?
        switch change {
        case .created: payload.state = "created"
        case .renamed: payload.state = "renamed"
        case .removed: payload.state = "removed"
        case .message(let message):
            payload.state = "message"
            payload.from = message.name
            payload.messageID = String(message.id)
            session = message.session
        }
        return ControlEventDraft(kind: .chat, session: session?.uuidString, payload: payload)
    }

    // MARK: - Where a chat is

    private var stores: [AppStore] { library.openIDs().compactMap { library.store(for: $0) } }

    /// The open workspace of a channel; nil for the common chat and for a workspace that is closed.
    func home(of channel: ChatChannel) -> Workspace? {
        channel.workspace.flatMap { id in stores.lazy.compactMap { $0.workspaces.first { $0.id == id } }.first }
    }

    /// The folders a message of the chat can name.
    func folders(of channel: ChatChannel) -> [WorkspaceFolder] { home(of: channel)?.folders ?? [] }

    /// The automations a message of the chat can name. A folder of the workspace keeps its name from them.
    func automations(of channel: ChatChannel) -> [AutomationNode] {
        let folders = Set(folders(of: channel).map { $0.name.lowercased() })
        return (automations()?.jobs ?? []).filter { !folders.contains($0.id.lowercased()) }
    }

    /// Adds the folder that the user chooses; nil when they cancel.
    func addFolder(to workspace: UUID) throws -> WorkspaceFolder? {
        guard let store = stores.first(where: { $0.workspaces.contains { $0.id == workspace } }) else { throw WorkspaceFolderRefusal.noSuchWorkspace }
        return try chooseFolder(store).map { try store.addFolder($0, toWorkspace: workspace).get() }
    }

    private func place(of channel: ChatChannel) -> ChatPlace {
        guard channel.isCommon else { return place(channel, workspace: home(of: channel)?.name ?? "", folders: folders(of: channel)) }
        let all = stores.filter(\.takesFoldersAndChannels).flatMap(\.workspaces).flatMap { workspace in
            workspace.folders.map { ChatPlace.Folder(name: $0.name, path: $0.path, workspace: workspace.name) }
        }
        return ChatPlace(chat: channel.number, title: channel.title, workspace: nil, workspaceID: nil, folders: all, cli: agents.cli)
    }

    private func place(_ channel: ChatChannel, workspace: String, folders: [WorkspaceFolder]) -> ChatPlace {
        ChatPlace(chat: channel.number, title: channel.title, workspace: workspace, workspaceID: channel.workspace?.uuidString,
                  folders: folders.map { .init(name: $0.name, path: $0.path) }, cli: agents.cli)
    }

    /// What the sidebar shows for a chat: blocked while a card in it waits for the user, active while an answer is written.
    /// The secrets of an automation are asked for in every chat, so only the Automations entry marks them.
    func status(of number: Int) -> AgentStatus {
        if permissions[number] != nil || !chats.waiting(in: number).isEmpty { return .blocked }
        return chats.activity[number] == nil ? .idle : .active
    }

    // MARK: - Writing

    func automation(_ name: String?) -> AutomationNode? { automations()?.jobs.first { $0.id == name } }

    /// An automation writes without a session, in every chat.
    func isAutomation(_ message: ChatMessage) -> Bool {
        message.author == .agent && message.session == nil && automation(message.name) != nil
    }

    func attach(_ urls: [URL], to number: Int) {
        let present = attachments[number] ?? []
        attachments[number] = present + urls.filter { !present.contains($0) }
    }

    /// Posts what the user wrote. The folders it names get it as a task, and the automations it names answer it; without one, or when it
    /// names her, Rydlouka answers.
    func say(_ text: String, files: [URL] = [], in number: Int) async throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let channel = chats.channel(number), !text.isEmpty || !files.isEmpty else { return }
        let message = try chats.post(text, to: number, author: .user, name: ChatClaude.userName, files: files)
        let folders = folders(of: channel), jobs = automations(of: channel).map(\.id)
        guard let mention = ChatMention.parse(text, folders: folders.map(\.name) + jobs + [ChatMention.assistant]),
              !mention.folders.contains(ChatMention.assistant) else {
            wanted.insert(number)
            return answer(in: number)
        }
        guard !mention.task.isEmpty || !files.isEmpty else { return report("Write the \(mention.folders.allSatisfy(jobs.contains) ? "question" : "task") after the name.", in: number) }
        questions += mention.folders.filter(jobs.contains).map { ($0, message) }
        answer(in: number)
        var done: [String] = []
        for folder in folders where mention.folders.contains(folder.name) {
            do {
                switch try await give(Self.withFiles(mention.task, message.files), to: folder, chat: number) {
                case .opened: done.append("Opened a session in \(folder.name)")
                case .sent: done.append("Sent to \(folder.name)")
                case .held: done.append("\(folder.name) gets it when it is free")
                }
            } catch {
                report("\(folder.name) did not get the task: \(error.localizedDescription)", in: number)
            }
        }
        if !done.isEmpty { try chats.setNote(done.joined(separator: " · "), of: message) }
    }

    /// Gives a task to the agent of a folder, which answers in the chat.
    func give(_ task: String, to folder: WorkspaceFolder, chat number: Int) async throws -> ChatAgents.Handover {
        guard let channel = chats.channel(number) else { throw ChatStoreError(message: "there is no chat \(number)") }
        guard let store = stores.first(where: { $0.folder(withID: folder.id) != nil }), let workspace = store.folder(withID: folder.id)?.workspace else {
            throw WorkspaceFolderRefusal.noSuchFolder(folder.name)
        }
        return try await agents.give(task, to: folder, in: store, place: place(channel, workspace: workspace.name, folders: workspace.folders))
    }

    /// What jobs have to tell the user; false when the chat cannot take it.
    func post(_ messages: [AutomationMessage]) -> Bool {
        messages.allSatisfy { (try? chats.post($0.text, to: ChatChannel.commonNumber, author: .agent, name: $0.job)) != nil }
    }

    private func report(_ text: String, in number: Int) {
        _ = try? chats.post(text, to: number, author: .app, name: ForkBranding.assistantName)
    }

    // MARK: - Rydlouka

    /// Runs what was refused, once, in the session that asked for it. Only the user does this: no control command does.
    func allow(_ number: Int) {
        guard let permission = permissions.removeValue(forKey: number) else { return }
        allowed[number] = permission
        answer(in: number)
    }

    func deny(_ number: Int) { permissions[number] = nil }

    func stop(_ number: Int) {
        wanted.remove(number)
        allowed[number] = nil
        permissions[number] = nil
        questions.removeAll { $0.message.chat == number }
        runs[number]?.stop()
    }

    func stopAll() { runs.values.forEach { $0.stop() } }

    /// One answer at a time: what is written meanwhile is read in the next one.
    private func answer(in number: Int) {
        guard runs[number] == nil else { return }
        let grant = allowed.removeValue(forKey: number)
        let isForHer = grant == nil && wanted.remove(number) != nil
        let question = grant != nil || isForHer ? nil : questions.firstIndex { $0.message.chat == number }.map { questions.remove(at: $0) }
        guard grant != nil || isForHer || question != nil else { return }
        // what was refused belongs to the answer before; a new one asks again if it still needs it
        permissions[number] = nil
        let run = ChatProcess()
        runs[number] = run
        answering[number] = question?.job
        chats.setActivity("", of: number)
        Task {
            if let grant {
                await go(on: grant, in: number, run: run)
            } else if let question {
                await reply(of: question.job, to: question.message, run: run)
            } else {
                await turn(in: number, run: run)
            }
            runs[number] = nil
            answering[number] = nil
            chats.setActivity(nil, of: number)
            answer(in: number)
        }
    }

    private func turn(in number: Int, run: ChatProcess) async {
        do {
            guard let channel = chats.channel(number) else { return }
            let (session, messages) = try chats.forClaude(number)
            let lines = messages.filter { $0.author != .assistant }.map(Self.line)
            guard let first = messages.first, let last = messages.last, !lines.isEmpty else { return }
            let (configuration, place) = (configurations().forNewSession, place(of: channel))
            let earlier = (try chats.earlier(than: first) + messages.filter { $0.author == .assistant }).map(Self.line)
            let afresh = ChatClaude.prompt(lines, earlier: earlier)
            var answer = await ask(ChatClaude(configuration: configuration, place: place, session: session),
                                   session == nil ? afresh : ChatClaude.prompt(lines), run: run, number: number)
            // Claude Code deletes old sessions, and another configuration does not know this one's
            if session != nil, case .failure(let error) = answer, (error as? ChatClaude.Failure)?.isUnknownSession == true {
                answer = await ask(ChatClaude(configuration: configuration, place: place, session: nil), afresh, run: run, number: number)
            }
            let (reply, steps) = try answer.get()
            try chats.setClaude(reply.session, through: last.id, of: number)
            try post(reply, steps, in: number, through: last.id)
        } catch {
            report(error.localizedDescription, in: number)
        }
    }

    private func go(on grant: Permission, in number: Int, run: ChatProcess) async {
        do {
            guard let channel = chats.channel(number) else { return }
            let claude = ChatClaude(configuration: configurations().forNewSession, place: place(of: channel), session: grant.session,
                                    allowed: grant.denials)
            let prompt = "The user allowed this once:\n" + grant.denials.map { "- \($0.shown)" }.joined(separator: "\n") + "\nRun it again exactly as before, then go on."
            let (reply, steps) = try await ask(claude, prompt, run: run, number: number).get()
            try chats.setClaude(reply.session, through: grant.through, of: number)
            // a call refused after it was allowed is refused for a reason Allow cannot change
            let new = reply.denials.filter { !grant.denials.contains($0) }
            try post(.init(text: reply.text, session: reply.session, denials: new), steps, in: number, through: grant.through)
        } catch {
            report(error.localizedDescription, in: number)
        }
    }

    private func post(_ reply: ChatClaude.Reply, _ steps: [String], in number: Int, through: Int) throws {
        try post(reply, steps, in: number, author: .assistant, name: ForkBranding.assistantName)
        if let session = reply.session, !reply.denials.isEmpty {
            permissions[number] = Permission(session: session, through: through, denials: reply.denials)
        }
    }

    /// An automation answers once and remembers nothing: what it needs is in its runs and in the chat.
    private func reply(of job: String, to message: ChatMessage, run: ChatProcess) async {
        do {
            guard let channel = chats.channel(message.chat), let known = automations(), let node = known.jobs.first(where: { $0.id == job }) else {
                throw AutomationError("The automation \(job) is gone.")
            }
            let runs = known.runs.lazy.filter { $0.job == job }.prefix(10).map { AutomationText.line($0) }
            let about = AutomationText.details(node) + "\nIts last runs, newest first:\n" + (runs.isEmpty ? "none" : runs.joined(separator: "\n"))
            let place = ChatPlace(chat: channel.number, title: channel.title, workspace: nil, workspaceID: nil, folders: [], cli: agents.cli)
            let claude = ChatClaude(configuration: configurations().forNewSession, place: place, session: nil,
                                    automation: ChatAutomation(name: job, about: about, folder: node.job.dir))
            let prompt = ChatClaude.prompt([Self.line(message)], earlier: try chats.earlier(than: message).map(Self.line))
            let (reply, steps) = try await ask(claude, prompt, run: run, number: channel.number).get()
            try post(reply, steps, in: channel.number, author: .agent, name: job)
        } catch {
            report(error.localizedDescription, in: message.chat)
        }
    }

    private func post(_ reply: ChatClaude.Reply, _ steps: [String], in number: Int, author: ChatMessage.Author, name: String) throws {
        let summary = ChatClaude.summary(steps)
        let isSilent = reply.text.allSatisfy(\.isWhitespace)
        let text = isSilent ? summary == nil ? "I have no answer to this." : "Done." : reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        try chats.post(text, to: number, author: author, name: name, note: summary)
    }

    private static func line(_ message: ChatMessage) -> ChatClaude.Line {
        // only the user's: an agent can attach any file, and Rydlouka, who reads every file, would show it to that agent
        .init(name: message.name, text: message.author == .user ? withFiles(message.text, message.files) : message.text,
              role: message.author == .user ? .user : message.author == .app ? .app : message.author == .assistant ? .assistant : .other)
    }

    /// An agent reads a sent file at the chat's copy.
    private static func withFiles(_ text: String, _ files: [ChatFile]) -> String {
        files.isEmpty ? text : ([text] + files.map { "Attached file: \($0.url.path)" }).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func ask(_ claude: ChatClaude, _ prompt: String, run: ChatProcess,
                     number: Int) async -> Result<(reply: ChatClaude.Reply, steps: [String]), any Error> {
        let steps = Steps(), answerer = answerer
        let show: @Sendable (String) -> Void = { [weak self] line in
            steps.add(line)
            DispatchQueue.main.async { self?.show(line, in: number, of: run) }
        }
        let result = await Background.run(.userInitiated) { Result { try answerer(claude, prompt, run, show) } }
        return result.map { ($0, steps.all) }
    }

    private func show(_ line: String, in number: Int, of run: ChatProcess) {
        if runs[number] === run { chats.setActivity(line, of: number) }
    }

    private static func answerer(directory: URL) -> Answerer {
        { claude, prompt, run, onActivity in
            // one folder for all answers: Claude Code finds a session again only where it began
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return try claude.answer(prompt, directory: directory.path, environment: ChatTool.environment(), running: run, onActivity: onActivity)
        }
    }

    private final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        var all: [String] { lock.withLock { lines } }
        func add(_ line: String) { lock.withLock { lines.append(line) } }
    }
}

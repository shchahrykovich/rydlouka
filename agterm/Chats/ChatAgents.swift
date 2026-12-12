import agtermCore
import AppKit
import ClaudeUsage
import Observation

/// The agents of the chats: Claude Code in terminal sessions of a workspace's folders. It gives them tasks and sees
/// when one waits for an answer.
@MainActor
@Observable
final class ChatAgents {
    /// What happened with a task.
    enum Handover: Equatable {
        case opened(UUID)
        case sent(UUID)
        /// The agent gets the task when it is free.
        case held(UUID)

        var session: UUID {
            switch self {
            case .opened(let id), .sent(let id), .held(let id): id
            }
        }
    }

    private struct Held {
        let session: UUID
        let folder: String
        let chat: Int
        let text: String
    }

    /// A task whose agent has not written in the chat yet.
    private struct Owed {
        let chat: Int
        var since = Date()
        var began = false
    }

    typealias Reader = @Sendable ([ClaudeConfiguration]) -> [UUID: RunningSession.State]

    /// The terminal sessions in which Claude Code runs.
    private(set) var states: [UUID: RunningSession.State] = [:]

    @ObservationIgnored private let chats: Chats
    @ObservationIgnored private let library: WindowLibrary
    @ObservationIgnored private let state: URL
    @ObservationIgnored private let configurations: () -> ClaudeConfigurations
    @ObservationIgnored var cli = ChatTool.path
    @ObservationIgnored var reader: Reader = { ChatAgents.read($0) }
    /// Puts a text in the input of a running Claude Code and submits it; false when its terminal cannot take it now.
    @ObservationIgnored var type: @MainActor (String, Session) async -> Bool = { await ChatAgents.type($0, into: $1) }
    /// Whether this launch starts the programs of restored sessions again.
    @ObservationIgnored var comesBack: @MainActor () -> Bool = { GhosttyApp.shared.launchRestoreMode != .none }
    @ObservationIgnored var onFailure: ((String, Int) -> Void)?
    /// The sessions opened here that have not begun their first task: a question at the start of Claude Code, like the one
    /// about trusting a folder, must not get a later task as its answer.
    @ObservationIgnored private var opened: [UUID: Date] = [:]
    @ObservationIgnored private var held: [Held] = []
    @ObservationIgnored private var owed: [UUID: Owed] = [:]
    /// The sessions whose blocked status was set here, so that only that one is cleared here.
    @ObservationIgnored private var marked: Set<UUID> = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let madeAt = Date()

    /// Claude Code of a restored session needs this long to come back after the start of the app.
    private static let comesBackWithin: TimeInterval = 30
    /// Without a sign of life for this long, a new session probably asks something before it starts.
    private static let startsWithin: TimeInterval = 20
    /// A turn this short can begin and end between two checks.
    private static let beginsWithin: TimeInterval = 10
    private static let checkEvery: Duration = .milliseconds(1500)

    init(chats: Chats, library: WindowLibrary, state: URL, configurations: @escaping () -> ClaudeConfigurations) {
        self.chats = chats
        self.library = library
        self.state = state
        self.configurations = configurations
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await check()
                try? await Task.sleep(for: Self.checkEvery)
            }
        }
    }

    // MARK: - Tasks

    /// The session of the folder whose Claude takes the next task; nil when a new one has to be opened.
    func session(of folder: WorkspaceFolder, in workspace: Workspace) -> Session? {
        workspace.sessions(inFolder: folder.id).last { chats.chat(ofAgent: $0.id) != nil && works($0, in: folder) && isAlive($0) }
    }

    /// False for an agent of another folder that the user moved into this one.
    private func works(_ session: Session, in folder: WorkspaceFolder) -> Bool {
        func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        return resolved(session.initialCwd) == resolved(folder.path)
    }

    private func isAlive(_ session: Session) -> Bool {
        if states[session.id] != nil { return true }
        if hasEnded(session) { return false }
        return opened[session.id] != nil || comesBack() && Date().timeIntervalSince(madeAt) < Self.comesBackWithin
    }

    private var exits: URL { ClaudeExitStatus.folder(inState: state) }

    /// The command of a Claude Code session opened with `wait`: a failure stays on screen with its reason, and `endedWell`
    /// closes it after a normal end.
    func terminalCommand(_ program: String, in folder: String, shell: String) -> String {
        try? FileManager.default.createDirectory(at: exits, withIntermediateDirectories: true)
        return ClaudeConfiguration.terminalCommand(program, in: folder, shell: shell, statusFolder: exits.path)
    }

    /// Whether the held program of a session opened with `terminalCommand` ended with 0.
    func endedWell(_ session: UUID) -> Bool { ClaudeExitStatus.takeSucceeded(session: session, in: exits) }

    private func hasEnded(_ session: Session) -> Bool { (session.surface as? GhosttySurfaceView)?.childExitHeld == true }

    func give(_ task: String, to folder: WorkspaceFolder, in store: AppStore, place: ChatPlace) async throws -> Handover {
        guard let workspace = store.folder(withID: folder.id)?.workspace else {
            throw WorkspaceFolderRefusal.noSuchFolder(folder.name)
        }
        guard let session = session(of: folder, in: workspace) else {
            return .opened(try open(task, folder: folder, workspace: workspace, store: store, place: place))
        }
        try chats.setAgent(session.id, chat: place.chat)
        // a command of Claude Code works only at the start of the input
        let text = task.hasPrefix("/") ? task : "Task from the chat \(place.title), number \(place.chat): \(task)"
        if !held.contains(where: { $0.session == session.id }), await send(text, to: session) { return .sent(session.id) }
        held.append(Held(session: session.id, folder: folder.name, chat: place.chat, text: text))
        return .held(session.id)
    }

    private func open(_ task: String, folder: WorkspaceFolder, workspace: Workspace, store: AppStore, place: ChatPlace) throws -> UUID {
        let others = workspace.folders.filter { $0.id != folder.id }.map(\.path)
        let program = try ChatAgent(state: state, configuration: configurations().forNewSession, cli: cli)
            .prepare(task: task, rules: place.working(in: folder.name), folder: folder.path, others: others)
        let shell = ZmxLaunch.passwordDatabaseLoginShell() ?? "/bin/zsh"
        guard let session = store.addSession(toWorkspace: workspace.id, cwd: folder.path,
                                             command: terminalCommand(program, in: folder.path, shell: shell), wait: true,
                                             select: false, folderID: folder.id)
        else { throw ChatStoreError(message: "a session could not be opened in \(folder.name)") }
        store.markClaudeSession(session.id)
        opened[session.id] = Date()
        owed[session.id] = Owed(chat: place.chat)
        store.setFolderExpanded(folder.id, expanded: true)
        try chats.setAgent(session.id, chat: place.chat)
        return session.id
    }

    /// Only an agent with nothing to do gets a text: the Return after it would answer a question that is on its screen.
    private func send(_ text: String, to session: Session) async -> Bool {
        guard opened[session.id] == nil, chats.waits[session.id] == nil, states[session.id] == .idle else { return false }
        let configurations = configurations().all, reader = reader
        let now = await Background.run(.userInitiated) { reader(configurations) }
        guard now[session.id] == .idle, chats.waits[session.id] == nil, await type(text, session) else { return false }
        states[session.id] = .working
        owed[session.id] = chats.chat(ofAgent: session.id).map { Owed(chat: $0) }
        return true
    }

    /// The agent wrote in a chat, so it has begun.
    func didWrite(_ session: UUID) {
        opened[session] = nil
        owed[session] = nil
    }

    // MARK: - What the agents do

    func check(now: Date = Date()) async {
        let open = chats.allAgents.compactMap { library.store(forSession: $0.session)?.session(withID: $0.session) }
        let ids = Set(open.map(\.id))
        for gone in chats.waits.keys where !ids.contains(gone) { chats.endWaiting(gone) }
        opened = opened.filter { ids.contains($0.key) }
        owed = owed.filter { ids.contains($0.key) }
        guard !open.isEmpty else {
            if !states.isEmpty { states = [:] }
            return dropHeld(whoseAgentIsNotIn: [])
        }
        let configurations = configurations().all, reader = reader
        let found = await Background.run(.utility) { reader(configurations) }
        if found != states { states = found }
        for session in open {
            follow(session, now: now)
            guard let next = held.first(where: { $0.session == session.id }), await send(next.text, to: session),
                  let index = held.firstIndex(where: { $0.session == session.id }) else { continue }
            held.remove(at: index)
        }
        dropHeld(whoseAgentIsNotIn: Set(open.filter(isAlive).map(\.id)))
    }

    private func dropHeld(whoseAgentIsNotIn alive: Set<UUID>) {
        let lost = held.filter { !alive.contains($0.session) }
        held.removeAll { !alive.contains($0.session) }
        for task in lost {
            onFailure?("\(task.folder) did not get the last task: its Claude Code has ended. Send the task again to open a new session.", task.chat)
        }
    }

    private func follow(_ session: Session, now: Date) {
        let id = session.id
        switch states[id] {
        case .waiting:
            owed[id]?.began = true
            waits(id, command: nil)
        case .working:
            opened[id] = nil
            owed[id]?.began = true
            worksAgain(id, now: now)
        case .idle:
            worksAgain(id, now: now)
            guard let task = owed[id], task.began || now.timeIntervalSince(task.since) > Self.beginsWithin else { return }
            owed[id] = nil
            onFailure?("\(name(of: session)) is done and wrote nothing here. Its session shows the result.", task.chat)
        case nil:
            owed[id]?.since = now
            guard let since = opened[id] else { return worksAgain(id, now: now) }
            if hasEnded(session) {
                opened[id] = nil
                endWait(id)
                owed[id] = nil
                chats.chat(ofAgent: id).map { onFailure?("Claude Code ended in \(name(of: session)) before it began. Its session shows why.", $0) }
            } else if now.timeIntervalSince(since) > Self.startsWithin {
                waits(id, command: nil)
            }
        }
    }

    private func name(of session: Session) -> String {
        library.store(forSession: session.id)?.folder(ofSession: session.id)?.name ?? session.displayName
    }

    /// The agent cannot go on: its chat shows it, and so does its row.
    func waits(_ session: UUID, command: String?) {
        guard chats.chat(ofAgent: session) != nil else { return }
        let isNew = chats.waits[session] == nil
        chats.setWaiting(session, command: command)
        guard isNew, let store = library.store(forSession: session),
              store.session(withID: session)?.agentIndicator.status != .blocked else { return }
        store.setAgentIndicator(AgentIndicator(status: .blocked, statusPane: .left), forSession: session)
        marked.insert(session)
    }

    private func worksAgain(_ session: UUID, now: Date) {
        // the hook tells about a question a moment before Claude Code's own files do
        guard let wait = chats.waits[session], now.timeIntervalSince(wait.since) > 3 else { return }
        endWait(session)
    }

    func endWait(_ session: UUID) {
        chats.endWaiting(session)
        guard marked.remove(session) != nil, let store = library.store(forSession: session),
              store.session(withID: session)?.agentIndicator.status == .blocked else { return }
        store.setAgentIndicator(AgentIndicator(), forSession: session)
    }

    // MARK: - Claude Code's own files and terminals

    nonisolated private static func read(_ configurations: [ClaudeConfiguration]) -> [UUID: RunningSession.State] {
        var found: [UUID: RunningSession] = [:]
        for running in configurations.flatMap({ RunningSession.read($0).values }) {
            guard let id = ForegroundProcess.environment(of: running.process)?["AGTERM_SESSION_ID"].flatMap(UUID.init(uuidString:)) else { continue }
            // a Claude Code that another one started in the same terminal is younger
            if let other = found[id], other.process < running.process { continue }
            found[id] = running
        }
        return found.mapValues(\.state)
    }

    private static func type(_ text: String, into session: Session) async -> Bool {
        guard let surface = session.surface as? GhosttySurfaceView, surface.isRealized, surface.pasteRefusal == nil else { return false }
        surface.insertPasted(text: text)
        // Claude Code takes a Return that comes with the text for a part of it
        try? await Task.sleep(for: .milliseconds(150))
        return surface.inject(text: "\r")
    }
}

/// The app's command line tool as the agents call it.
enum ChatTool {
    static var folder: String { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS").path }

    /// Its full path, so that an older installed copy is not taken. The permission rules of Claude Code need one plain
    /// word: in an app folder with a space in its path only the name is left.
    static var path: String {
        let path = folder + "/" + ForkBranding.cliName
        return path.contains(" ") || !FileManager.default.isExecutableFile(atPath: path) ? ForkBranding.cliName : path
    }

    /// What a process outside a terminal gets: this app's socket and tool, and no session it would speak for.
    static func environment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base.filter { key, _ in
            key == "AGTERM_STATE_DIR" || !["AGTERM_", "RYDLOUKA_", "GHOSTTY_"].contains { key.hasPrefix($0) }
        }
        environment["PATH"] = folder + ":" + (base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        return environment
    }
}

#if canImport(SQLite3)
import Foundation
import Observation

/// The chats of this Mac as the windows show them: `ChatStore` holds the same on disk.
@MainActor
@Observable
public final class Chats {
    public enum Change: Equatable {
        case created, renamed, removed
        case message(ChatMessage)
    }

    /// An agent that cannot go on without an answer in its terminal.
    public struct Wait: Equatable, Sendable {
        /// What it asks to run; nil when it asks something else.
        public var command: String?
        public let since: Date
    }

    /// An agent session and the chat its answers go to.
    public struct Agent: Equatable, Sendable {
        public let session: UUID
        public let chat: Int
    }

    /// The common chat first, then the channels in the order they were made.
    public private(set) var channels: [ChatChannel]
    public private(set) var unread: [Int: Int]
    /// The last messages of the chats that were opened; `messages(in:)` reads a chat the first time.
    public private(set) var loaded: [Int: [ChatMessage]] = [:]
    /// Whether a chat has older messages than the loaded ones.
    public private(set) var hasEarlier: [Int: Bool] = [:]
    public private(set) var waits: [UUID: Wait] = [:]
    /// What Rydlouka does now in a chat, one line, empty before her first step; no entry when she does nothing.
    public private(set) var activity: [Int: String] = [:]

    @ObservationIgnored public var onChange: ((ChatChannel, Change) -> Void)?
    /// Whether the user has the chat on screen now, so that a new message is read at once.
    @ObservationIgnored public var isOnScreen: (Int) -> Bool = { _ in false }
    @ObservationIgnored private let store: ChatStore
    @ObservationIgnored private var agents: [UUID: Int]

    public static let page = 100

    public init(_ store: ChatStore) throws {
        self.store = store
        channels = try store.channels()
        unread = try store.unread()
        agents = Dictionary(uniqueKeysWithValues: try store.agents().map { ($0.session, $0.chat) })
    }

    // MARK: - Chats

    public func channel(_ number: Int) -> ChatChannel? { channels.first { $0.number == number } }

    public func channel(withID id: UUID) -> ChatChannel? { channels.first { $0.id == id } }

    public func channels(of workspace: UUID) -> [ChatChannel] { channels.filter { $0.workspace == workspace } }

    /// Makes a channel, or returns the one that has the name already.
    public func create(_ name: String?, in workspace: UUID) throws -> ChatChannel {
        let present = channels(of: workspace)
        guard let wanted = name ?? (present.isEmpty ? ChatChannel.firstName : nil) else {
            throw ChatStoreError(message: "the workspace already has a channel: give the new one a name")
        }
        guard let name = ChatChannel.normalized(wanted) else { throw ChatStoreError(message: "a channel needs a name") }
        if let same = present.first(where: { $0.name == name }) { return same }
        let channel = try store.addChannel(name, workspace: workspace)
        channels.append(channel)
        onChange?(channel, .created)
        return channel
    }

    public func rename(_ number: Int, to wanted: String) throws {
        let channel = try owned(number)
        guard let name = ChatChannel.normalized(wanted) else { throw ChatStoreError(message: "a channel needs a name") }
        guard name != channel.name else { return }
        guard !channels.contains(where: { $0.workspace == channel.workspace && $0.name == name }) else {
            throw ChatStoreError(message: "there is already a channel # \(name)")
        }
        try store.rename(number, to: name)
        guard let index = channels.firstIndex(where: { $0.number == number }) else { return }
        channels[index].name = name
        onChange?(channels[index], .renamed)
    }

    public func remove(_ number: Int) throws {
        let channel = try owned(number)
        try store.delete(number)
        channels.removeAll { $0.number == number }
        unread[number] = nil
        loaded[number] = nil
        activity[number] = nil
        onChange?(channel, .removed)
    }

    private func existing(_ number: Int) throws -> ChatChannel {
        guard let channel = channel(number) else { throw ChatStoreError(message: "there is no chat \(number)") }
        return channel
    }

    private func owned(_ number: Int) throws -> ChatChannel {
        let channel = try existing(number)
        guard !channel.isCommon else { throw ChatStoreError(message: "the common chat always stays, with its name") }
        return channel
    }

    // MARK: - Messages

    @discardableResult
    public func post(_ text: String, to number: Int, author: ChatMessage.Author, name: String, session: UUID? = nil,
                     note: String? = nil, files: [URL] = []) throws -> ChatMessage {
        let channel = try existing(number)
        let message = try store.add(to: number, author: author, name: name, session: session, text: text, note: note, files: files)
        loaded[number]?.append(message)
        if author != .user {
            if isOnScreen(number) { try store.markRead(number) } else { unread[number, default: 0] += 1 }
        }
        onChange?(channel, .message(message))
        return message
    }

    public func setNote(_ note: String?, of message: ChatMessage) throws {
        try store.setNote(note, ofMessage: message.id)
        guard let index = loaded[message.chat]?.firstIndex(where: { $0.id == message.id }) else { return }
        loaded[message.chat]?[index].note = note
    }

    /// Reads the chat's last messages and marks them as seen.
    public func open(_ number: Int) throws {
        _ = try existing(number)
        if loaded[number] == nil {
            let messages = try store.messages(in: number, limit: Self.page)
            loaded[number] = messages
            hasEarlier[number] = messages.count == Self.page
        }
        guard unread[number] != nil else { return }
        try store.markRead(number)
        unread[number] = nil
    }

    public func loadEarlier(_ number: Int) throws {
        guard let messages = loaded[number], let first = messages.first else { return }
        let earlier = try store.messages(in: number, before: first.id, limit: Self.page)
        loaded[number] = earlier + messages
        hasEarlier[number] = earlier.count == Self.page
    }

    public func read(_ number: Int, after: Int, limit: Int) throws -> [ChatMessage] {
        _ = try existing(number)
        return try store.messages(in: number, after: after, limit: limit)
    }

    // MARK: - Agents

    /// The chat an agent session answers in; the last task it got names it.
    public func chat(ofAgent session: UUID) -> Int? { agents[session].flatMap { channel($0)?.number } }

    public func setAgent(_ session: UUID, chat number: Int) throws {
        try store.setAgent(session, chat: number)
        agents[session] = number
    }

    public var allAgents: [Agent] { agents.map { Agent(session: $0.key, chat: $0.value) } }

    /// The agents of the chat that wait for an answer, the longest wait first.
    public func waiting(in number: Int) -> [(session: UUID, wait: Wait)] {
        waits.filter { agents[$0.key] == number }.map { ($0.key, $0.value) }.sorted { $0.wait.since < $1.wait.since }
    }

    /// A wait without a command never takes away the command of the one that is up.
    public func setWaiting(_ session: UUID, command: String?, at date: Date = Date()) {
        if var wait = waits[session] {
            guard let command, wait.command != command else { return }
            wait.command = command
            waits[session] = wait
        } else {
            waits[session] = Wait(command: command, since: date)
        }
    }

    public func endWaiting(_ session: UUID) {
        if waits[session] != nil { waits[session] = nil }
    }

    // MARK: - The Claude of a chat

    public func setActivity(_ line: String?, of number: Int) {
        if activity[number] != line { activity[number] = line }
    }

    /// What the Claude of the chat has not read yet, and its Claude Code session.
    public func forClaude(_ number: Int) throws -> (session: String?, messages: [ChatMessage]) {
        let state = try store.claude(of: number)
        return (state.session, try store.messages(in: number, after: state.through, limit: Self.page))
    }

    /// The last messages before `message`, for a Claude whose session is gone.
    public func earlier(than message: ChatMessage) throws -> [ChatMessage] {
        try store.messages(in: message.chat, before: message.id, limit: Self.page)
    }

    public func setClaude(_ session: String?, through message: Int, of number: Int) throws {
        try store.setClaude(session, through: message, of: number)
    }
}
#endif

#if canImport(SQLite3)
import Foundation
import SQLite3

public struct ChatStoreError: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) { self.message = message }
}

/// Every chat of this Mac, in `chats.sqlite` of the state folder. Only the app writes it.
/// A channel of a closed workspace stays in the file, so it is there again when the workspace is reopened.
public final class ChatStore {
    private var database: OpaquePointer?
    /// The copies of the files sent with messages, one folder per message.
    private let files: URL

    public static func file(in state: URL) -> URL { state.appendingPathComponent("chats.sqlite") }
    public static let largestFile = 100 * 1024 * 1024

    public init(_ file: URL) throws {
        files = file.deletingLastPathComponent().appendingPathComponent("chats/files", isDirectory: true)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            throw ChatStoreError(message: "cannot open \(file.path): \(problem)")
        }
        // the messages can hold anything the user or an agent wrote
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try execute("PRAGMA foreign_keys = ON")
        try migrate()
        // without a new user_version, so that a build from before files still opens the chats
        try execute("""
            CREATE TABLE IF NOT EXISTS attachment (
                message INTEGER NOT NULL REFERENCES message (id),
                position INTEGER NOT NULL,
                name TEXT NOT NULL,
                size INTEGER NOT NULL,
                PRIMARY KEY (message, position)
            )
            """)
    }

    deinit { sqlite3_close_v2(database) }

    private func migrate() throws {
        let version = try rows("PRAGMA user_version") { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
        guard version <= 1 else { throw ChatStoreError(message: "the chats were saved by a newer version of the app") }
        guard version == 0 else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            try createTables()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func createTables() throws {
        try execute("""
            CREATE TABLE chat (
                number INTEGER PRIMARY KEY AUTOINCREMENT,
                id TEXT NOT NULL UNIQUE,
                workspace TEXT,
                name TEXT NOT NULL,
                claude_session TEXT,
                claude_through INTEGER NOT NULL DEFAULT 0,
                read_through INTEGER NOT NULL DEFAULT 0,
                deleted_at REAL
            )
            """)
        try execute("CREATE UNIQUE INDEX chat_name ON chat (workspace, name) WHERE deleted_at IS NULL")
        try execute("""
            CREATE TABLE message (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                chat INTEGER NOT NULL REFERENCES chat (number),
                at REAL NOT NULL,
                author TEXT NOT NULL,
                name TEXT NOT NULL,
                session TEXT,
                text TEXT NOT NULL,
                note TEXT
            )
            """)
        try execute("CREATE INDEX message_chat ON message (chat, id)")
        try execute("CREATE TABLE agent (session TEXT PRIMARY KEY, chat INTEGER NOT NULL REFERENCES chat (number))")
        try execute("INSERT INTO chat (number, id, name) VALUES (?, ?, 'general')", ChatChannel.commonNumber, UUID())
        try execute("PRAGMA user_version = 1")
    }

    // MARK: - Chats

    public func channels() throws -> [ChatChannel] {
        try rows("SELECT number, id, workspace, name FROM chat WHERE deleted_at IS NULL ORDER BY number") { row in
            ChatChannel(number: Int(sqlite3_column_int64(row, 0)), id: Self.uuid(row, 1) ?? UUID(), workspace: Self.uuid(row, 2),
                        name: Self.text(row, 3) ?? "")
        }
    }

    public func addChannel(_ name: String, workspace: UUID) throws -> ChatChannel {
        let id = UUID()
        try execute("INSERT INTO chat (id, workspace, name) VALUES (?, ?, ?)", id, workspace, name)
        return ChatChannel(number: Int(sqlite3_last_insert_rowid(database)), id: id, workspace: workspace, name: name)
    }

    public func rename(_ number: Int, to name: String) throws {
        try execute("UPDATE chat SET name = ? WHERE number = ?", name, number)
    }

    /// The messages stay in the file, and the number is never given to another chat.
    public func delete(_ number: Int, at date: Date = Date()) throws {
        try execute("UPDATE chat SET deleted_at = ? WHERE number = ?", date.timeIntervalSince1970, number)
    }

    // MARK: - Messages

    /// Copies `files` into the chat with the message; a file that cannot be sent leaves no message.
    public func add(to chat: Int, author: ChatMessage.Author, name: String, session: UUID? = nil, text: String, note: String? = nil,
                    files sent: [URL] = [], largest: Int = largestFile, at date: Date = Date()) throws -> ChatMessage {
        let sizes = try sent.map { try Self.size(of: $0, largest: largest) }
        try execute("BEGIN IMMEDIATE")
        var folder: URL?
        do {
            try execute("INSERT INTO message (chat, at, author, name, session, text, note) VALUES (?, ?, ?, ?, ?, ?, ?)",
                        chat, date.timeIntervalSince1970, author.rawValue, name, session, text, note)
            let id = Int(sqlite3_last_insert_rowid(database))
            var copies: [ChatFile] = []
            if !sent.isEmpty {
                let place = files.appendingPathComponent(String(id), isDirectory: true)
                folder = place
                // an id given again after a rollback may find the copies of the message that failed
                try? FileManager.default.removeItem(at: place)
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                for (position, (url, size)) in zip(sent, sizes).enumerated() {
                    let copy = place.appendingPathComponent(Self.name(of: url, besides: copies.map(\.name)))
                    try FileManager.default.copyItem(at: url.resolvingSymlinksInPath(), to: copy)
                    try execute("INSERT INTO attachment (message, position, name, size) VALUES (?, ?, ?, ?)", id, position, copy.lastPathComponent, size)
                    copies.append(ChatFile(name: copy.lastPathComponent, size: size, url: copy))
                }
            }
            try execute("COMMIT")
            return ChatMessage(id: id, chat: chat, at: date, author: author, name: name, session: session, text: text, note: note, files: copies)
        } catch {
            try? execute("ROLLBACK")
            folder.map { try? FileManager.default.removeItem(at: $0) }
            throw error
        }
    }

    private static func size(of url: URL, largest: Int) throws -> Int {
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
        guard let values, values.isRegularFile == true || values.isDirectory == true else {
            throw ChatStoreError(message: "cannot read \(url.path)")
        }
        guard values.isRegularFile == true else { throw ChatStoreError(message: "\(url.lastPathComponent) is a folder: only files can be sent") }
        let size = values.fileSize ?? 0
        guard size <= largest else {
            throw ChatStoreError(message: "\(url.lastPathComponent) is larger than \(ByteCountFormatter.string(fromByteCount: Int64(largest), countStyle: .file))")
        }
        return size
    }

    /// The file's own name, numbered like Finder's copies when another file of the message has it.
    static func name(of url: URL, besides taken: [String]) -> String {
        let own = url.lastPathComponent
        let name = own.isEmpty || own == "." || own == ".." || own == "/" ? "file" : own
        guard taken.contains(name) else { return name }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        let numbered = (2...).lazy.map { ext.isEmpty ? "\(base) \($0)" : "\(base) \($0).\(ext)" }
        return numbered.first { !taken.contains($0) } ?? name
    }

    public func setNote(_ note: String?, ofMessage id: Int) throws {
        try execute("UPDATE message SET note = ? WHERE id = ?", note, id)
    }

    /// The newest `limit` messages between `after` and `before`, both left out, oldest first.
    public func messages(in chat: Int, after: Int = 0, before: Int = .max, limit: Int) throws -> [ChatMessage] {
        let found: [ChatMessage] = try rows("""
            SELECT id, chat, at, author, name, session, text, note FROM message
            WHERE chat = ? AND id > ? AND id < ? ORDER BY id DESC LIMIT ?
            """, chat, after, before, limit) { row in
            ChatMessage(id: Int(sqlite3_column_int64(row, 0)), chat: Int(sqlite3_column_int64(row, 1)),
                        at: Date(timeIntervalSince1970: sqlite3_column_double(row, 2)),
                        author: Self.text(row, 3).flatMap(ChatMessage.Author.init(rawValue:)) ?? .agent, name: Self.text(row, 4) ?? "",
                        session: Self.uuid(row, 5), text: Self.text(row, 6) ?? "", note: Self.text(row, 7))
        }.reversed()
        return try withFiles(found)
    }

    private func withFiles(_ messages: [ChatMessage]) throws -> [ChatMessage] {
        guard let first = messages.first?.id, let last = messages.last?.id else { return messages }
        let rows = try rows("SELECT message, name, size FROM attachment WHERE message BETWEEN ? AND ? ORDER BY message, position", first, last) {
            (Int(sqlite3_column_int64($0, 0)), Self.text($0, 1) ?? "", Int(sqlite3_column_int64($0, 2)))
        }
        guard !rows.isEmpty else { return messages }
        let byMessage = Dictionary(grouping: rows, by: \.0)
        return messages.map { message in
            var message = message
            message.files = (byMessage[message.id] ?? []).map {
                ChatFile(name: $0.1, size: $0.2, url: files.appendingPathComponent(String(message.id)).appendingPathComponent($0.1))
            }
            return message
        }
    }

    /// How many messages of others came to each chat since the user looked at it; a chat with none is left out.
    public func unread() throws -> [Int: Int] {
        let counts = try rows("""
            SELECT message.chat, COUNT(*) FROM message JOIN chat ON chat.number = message.chat
            WHERE message.id > chat.read_through AND message.author != 'user' AND chat.deleted_at IS NULL GROUP BY message.chat
            """) { (Int(sqlite3_column_int64($0, 0)), Int(sqlite3_column_int64($0, 1))) }
        return Dictionary(uniqueKeysWithValues: counts)
    }

    public func markRead(_ chat: Int) throws {
        try execute("UPDATE chat SET read_through = COALESCE((SELECT MAX(id) FROM message WHERE chat = ?), 0) WHERE number = ?", chat, chat)
    }

    // MARK: - Agents

    /// The sessions that were given a task, each with the chat it answers in.
    public func agents() throws -> [(session: UUID, chat: Int)] {
        try rows("SELECT session, chat FROM agent") { (Self.uuid($0, 0), Int(sqlite3_column_int64($0, 1))) }
            .compactMap { row in row.0.map { ($0, row.1) } }
    }

    public func setAgent(_ session: UUID, chat: Int) throws {
        try execute("INSERT INTO agent (session, chat) VALUES (?, ?) ON CONFLICT (session) DO UPDATE SET chat = excluded.chat", session, chat)
    }

    // MARK: - The Claude of a chat

    /// The Claude Code session that answers in the chat, and the last message it was given.
    public func claude(of chat: Int) throws -> (session: String?, through: Int) {
        try rows("SELECT claude_session, claude_through FROM chat WHERE number = ?", chat) {
            (Self.text($0, 0), Int(sqlite3_column_int64($0, 1)))
        }.first ?? (nil, 0)
    }

    public func setClaude(_ session: String?, through: Int, of chat: Int) throws {
        try execute("UPDATE chat SET claude_session = ?, claude_through = ? WHERE number = ?", session, through, chat)
    }

    // MARK: - SQLite

    private var problem: String { sqlite3_errmsg(database).map { String(cString: $0) } ?? "unknown error" }

    private func execute(_ sql: String, _ values: Any?...) throws {
        _ = try run(sql, values) { _ in }
    }

    private func rows<T>(_ sql: String, _ values: Any?..., read: (OpaquePointer) -> T) throws -> [T] {
        try run(sql, values, read: read)
    }

    private func run<T>(_ sql: String, _ values: [Any?], read: (OpaquePointer) -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw ChatStoreError(message: problem) }
        defer { sqlite3_finalize(statement) }
        // SQLite copies the text, which Swift frees after the call
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let place = Int32(index + 1)
            let status = switch value {
            case let value as Int: sqlite3_bind_int64(statement, place, Int64(value))
            case let value as Double: sqlite3_bind_double(statement, place, value)
            case let value as String: sqlite3_bind_text(statement, place, value, -1, copy)
            case let value as UUID: sqlite3_bind_text(statement, place, value.uuidString, -1, copy)
            default: sqlite3_bind_null(statement, place)
            }
            guard status == SQLITE_OK else { throw ChatStoreError(message: problem) }
        }
        var found: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: found.append(read(statement))
            case SQLITE_DONE: return found
            default: throw ChatStoreError(message: problem)
            }
        }
    }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(row, column).map { String(cString: $0) }
    }

    private static func uuid(_ row: OpaquePointer, _ column: Int32) -> UUID? { text(row, column).flatMap(UUID.init(uuidString:)) }
}
#endif

import Foundation

/// A chat: the common one, or a channel of a workspace. Its number is unique on this Mac and never used again.
public struct ChatChannel: Equatable, Identifiable, Sendable {
    public static let commonNumber = 1
    /// The name of a workspace's first channel.
    public static let firstName = "general"

    public let number: Int
    public let id: UUID
    /// nil for the common chat.
    public let workspace: UUID?
    public var name: String

    public var isCommon: Bool { workspace == nil }
    /// `# general`.
    public var title: String { "# \(isCommon ? WindowView.chat.displayName : name)" }

    public init(number: Int, id: UUID = UUID(), workspace: UUID?, name: String) {
        self.number = number
        self.id = id
        self.workspace = workspace
        self.name = name
    }

    /// The name as it is saved: lowercase, one word, no leading `#`. Nil when nothing is left.
    public static func normalized(_ name: String) -> String? {
        let plain = name.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "#" }
        let words = TerminalText.sanitized(String(plain)).lowercased().split { $0.isWhitespace }
        let joined = String(words.joined(separator: "-").prefix(80))
        return joined.isEmpty ? nil : joined
    }
}

public struct ChatMessage: Equatable, Identifiable, Sendable {
    public enum Author: String, Codable, Sendable {
        case user
        /// Rydlouka, who answers in the chat.
        case assistant
        /// A session that wrote with `chat.send`.
        case agent
        /// The app itself, about a task or an answer that failed; shown as Rydlouka, who reads it like the others' messages.
        case app
    }

    /// Grows with each message, over all chats.
    public let id: Int
    public let chat: Int
    public let at: Date
    public let author: Author
    /// The shown name: `You`, `Rydlouka`, or the agent's folder or session.
    public let name: String
    public let session: UUID?
    public let text: String
    /// What was done for the message, one short line: `Sent to prompts`.
    public var note: String?
    /// Copies the chat keeps, so a file moved or deleted later still opens here.
    public var files: [ChatFile]

    public init(id: Int, chat: Int, at: Date, author: Author, name: String, session: UUID? = nil, text: String, note: String? = nil,
                files: [ChatFile] = []) {
        self.id = id
        self.chat = chat
        self.at = at
        self.author = author
        self.name = name
        self.session = session
        self.text = text
        self.note = note
        self.files = files
    }
}

public struct ChatFile: Equatable, Sendable {
    public let name: String
    public let size: Int
    public let url: URL

    public init(name: String, size: Int, url: URL) {
        self.name = name
        self.size = size
        self.url = url
    }

    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp"]
    public var isImage: Bool { Self.imageExtensions.contains(url.pathExtension.lowercased()) }
}

/// A line of the list above a chat's field while the user types a name.
public enum ChatChoice: Equatable, Identifiable, Sendable {
    case assistant
    case folder(WorkspaceFolder)
    /// A job that answers for itself.
    case automation(AutomationNode)
    case addFolder

    public var id: String {
        switch self {
        case .assistant: ChatMention.assistant
        case .folder(let folder): "folder:" + folder.name
        case .automation(let node): "automation:" + node.id
        case .addFolder: "add-folder"
        }
    }
}

/// A message of the user split into the folders or automations it names and the task for them.
public struct ChatMention: Equatable, Sendable {
    /// The name that calls the assistant, in every chat; no folder can have it.
    public static let assistant = ForkBranding.assistantName.lowercased()

    /// The names as the folders have them, each once, in the order of the text.
    public let folders: [String]
    /// The text without the names it starts with.
    public let task: String

    /// nil when the text names no folder: the message is for the assistant then.
    public static func parse(_ text: String, folders: [String]) -> ChatMention? {
        var found: [String] = []
        var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        var task = rest
        var isLeading = true
        var previous: Character?
        while let character = rest.first {
            if character == "@", startsWord(after: previous), let name = name(at: rest.dropFirst(), among: folders) {
                if !found.contains(name) { found.append(name) }
                rest = rest.dropFirst(1 + name.count)
                previous = name.last
                if isLeading { task = rest }
                continue
            }
            if !character.isWhitespace, character != "," { isLeading = false }
            previous = character
            rest = rest.dropFirst()
        }
        guard !found.isEmpty else { return nil }
        return ChatMention(folders: found, task: String(task.drop { $0.isWhitespace || $0 == "," || $0 == ":" }))
    }

    /// The text in pieces, the names of folders apart, for a message that shows them in another color.
    public static func pieces(of text: String, folders: [String]) -> [(text: String, isFolder: Bool)] {
        var pieces: [(text: String, isFolder: Bool)] = []
        var plain = ""
        var rest = Substring(text)
        while let character = rest.first {
            if character == "@", startsWord(after: plain.last ?? pieces.last?.text.last), let name = name(at: rest.dropFirst(), among: folders) {
                if !plain.isEmpty { pieces.append((plain, false)) }
                plain = ""
                pieces.append((String(rest.prefix(1 + name.count)), true))
                rest = rest.dropFirst(1 + name.count)
                continue
            }
            plain.append(character)
            rest = rest.dropFirst()
        }
        return plain.isEmpty ? pieces : pieces + [(plain, false)]
    }

    /// The part of a name typed after the `@` that ends `text`, for the list of folders; nil when none is being typed.
    public static func typed(in text: String) -> String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        let before = at == text.startIndex ? nil : text[text.index(before: at)]
        let part = text[text.index(after: at)...]
        return startsWord(after: before) && !part.contains(where: \.isWhitespace) ? String(part) : nil
    }

    /// nil when no name is being typed, or the only name with the typed part is there in full; empty when no name has it.
    public static func choices(for text: String, among folders: [WorkspaceFolder], automations: [AutomationNode] = [],
                               canAddFolder: Bool) -> [ChatChoice]? {
        guard let part = typed(in: text)?.lowercased() else { return nil }
        let names = [(name: assistant, choice: ChatChoice.assistant)] + folders.map { ($0.name.lowercased(), .folder($0)) }
            + automations.map { ($0.id, .automation($0)) }
        let found = names.filter { part.isEmpty || $0.name.contains(part) }
        if found.count == 1, found[0].name == part { return nil }
        let ranks = found.map { $0.name == part ? 0 : $0.name.hasPrefix(part) ? 1 : 2 }
        let sorted = (0 ... 2).flatMap { rank in zip(found, ranks).filter { $0.1 == rank }.map(\.0.choice) }
        return sorted + (canAddFolder && folders.isEmpty ? [.addFolder] : [])
    }

    private static func startsWord(after previous: Character?) -> Bool {
        previous.map { $0.isWhitespace || "([,;:".contains($0) } ?? true
    }

    // the longest name wins, so `@app-2` is never read as `@app`
    private static func name(at text: Substring, among names: [String]) -> String? {
        names.sorted { $0.count > $1.count }.first { name in
            guard text.prefix(name.count).lowercased() == name.lowercased() else { return false }
            guard let next = text.dropFirst(name.count).first else { return true }
            return !next.isLetter && !next.isNumber && next != "-" && next != "_"
        }
    }
}

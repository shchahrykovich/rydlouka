import Foundation

/// A folder of a workspace, in `tree` and in the reply of `folder.*`.
public struct ControlFolderNode: Codable, Sendable, Equatable {
    public var id: String
    /// name is what `@name` in a chat and the `folder.*` commands take.
    public var name: String
    public var path: String
    public var collapsed: Bool?
    /// The buttons of its row when they are not the default ones (`folder.buttons`).
    public var buttons: [RowButton]?
    /// The workspace and the window, omitted in `tree`, where the node sits in its workspace.
    public var workspace: String?
    public var workspaceName: String?
    public var window: String?
    /// sessions are the ids of the sessions listed under the folder.
    public var sessions: [String]

    @MainActor public init(_ folder: WorkspaceFolder, in workspace: Workspace, window: String? = nil) {
        id = folder.id.uuidString
        name = folder.name
        path = folder.path
        collapsed = folder.isExpanded ? nil : true
        buttons = folder.buttons
        sessions = workspace.sessions(inFolder: folder.id).map(\.id.uuidString)
        guard let window else { return }
        self.window = window
        self.workspace = workspace.id.uuidString
        workspaceName = workspace.name
    }
}

/// A chat in the reply of `chat.list` and of the commands that change one.
public struct ControlChatNode: Codable, Sendable, Equatable {
    /// number is how every `chat.*` command addresses the chat.
    public var number: Int
    public var name: String
    /// The workspace of a channel; omitted for the common chat.
    public var workspace: String?
    public var workspaceName: String?
    /// The window that has the workspace open, omitted when none has.
    public var window: String?
    /// unread is how many messages came since the user looked at the chat; omitted at none.
    public var unread: Int?
    /// `active` while an answer is written, `blocked` while the chat waits for the user; nil otherwise.
    public var status: String?

    public init(_ channel: ChatChannel, workspaceName: String? = nil, window: String? = nil, unread: Int? = nil, status: AgentStatus = .idle) {
        number = channel.number
        name = channel.name
        workspace = channel.workspace?.uuidString
        self.workspaceName = workspaceName
        self.window = window
        self.unread = unread
        self.status = status == .idle ? nil : status.rawValue
    }
}

public struct ControlChatMessage: Codable, Sendable, Equatable {
    public var id: Int
    public var at: TimeInterval
    /// author is `user`, `assistant` (Rydlouka), `agent`, or `app` for a notice in her name.
    public var author: String
    public var name: String
    public var session: String?
    public var text: String
    public var note: String?
    /// The paths of the chat's copies of the files the message carries.
    public var files: [String]?

    public init(_ message: ChatMessage) {
        id = message.id
        at = message.at.timeIntervalSince1970
        author = message.author.rawValue
        name = message.name
        session = message.session?.uuidString
        text = message.text
        note = message.note
        files = message.files.isEmpty ? nil : message.files.map(\.url.path)
    }
}

/// Where a `folder.*` or `chat.*` command looks when a name alone does not say it.
public struct ChatScope: Equatable, Sendable {
    public let workspace: String?
    public let window: String?
    /// The session the command was run in: its workspace comes before the active one.
    public let session: String?
    /// The automation whose run gave the command.
    public let job: String?

    public init(workspace: String? = nil, window: String? = nil, session: String? = nil, job: String? = nil) {
        self.workspace = workspace
        self.window = window
        self.session = session
        self.job = job
    }
}

public enum FolderCommand: Equatable, Sendable {
    case add(path: String)
    case remove(String)
    case list
    /// file is a path inside the folder.
    case show(String, file: String?, list: FolderList?)
    /// chat is where the agent answers.
    case task(String, text: String, chat: Int?)
    case move(String, ReorderDirection)
    /// Opens a shell in the folder.
    case session(String)
    /// Lists open sessions of its window under the folder.
    case take(String, sessions: [String])
    /// Opens the folder in an app of this Mac; nil is the one chosen in Settings, Finder by default.
    case open(String, app: String?)
    /// Opens the folder's page on GitHub in the browser.
    case openOnGitHub(String)
    /// `workspace.directory`: changes the folder of the workspace itself, or only reads it.
    case own(WorkspaceDirectoryChange?)
    /// `workspace.directory` with the mode `show`: shows that folder in its window, as a click on the workspace does.
    case showOwn
}

public enum WorkspaceDirectoryChange: Equatable, Sendable {
    case set(String)
    /// Back to the folder Settings gives.
    case clear
}

public enum ChatCommand: Equatable, Sendable {
    case list
    /// Without a name: `general` when the workspace has no channel yet.
    case new(name: String?)
    case send(Int, text: String, files: [String])
    case read(Int, after: Int, limit: Int)
    case show(Int)
    case rename(Int, name: String)
    case remove(Int)
    /// The agent of the calling session waits for an answer to `command` in its terminal; nil when it works again.
    case waits(command: String?)

    public static let defaultReadLimit = 50
    public static let maxReadLimit = 500
}

extension ControlDispatcher {
    func dispatchFolderCommand(_ request: ControlRequest) async -> ControlResponse {
        let args = request.args
        let target = request.target?.trimmedOrNil
        let command: FolderCommand
        switch request.cmd {
        case .folderAdd:
            guard let path = args?.path?.trimmedOrNil, path.hasPrefix("/") || path.hasPrefix("~") else {
                return ControlResponse(ok: false, error: "folder.add requires an absolute path")
            }
            command = .add(path: path)
        case .folderList:
            command = .list
        case .workspaceDirectory:
            switch (args?.path?.trimmedOrNil, args?.mode) {
            case (nil, nil): command = .own(nil)
            case (nil, "clear"): command = .own(.clear)
            case (nil, "show"): command = .showOwn
            case (let path?, nil) where path.hasPrefix("/") || path.hasPrefix("~"): command = .own(.set(path))
            case (_?, nil): return ControlResponse(ok: false, error: "workspace.directory requires an absolute path")
            default: return ControlResponse(ok: false, error: "workspace.directory takes a path or the mode clear|show")
            }
        default:
            guard let target else { return ControlResponse(ok: false, error: "\(request.cmd.rawValue) requires a folder name or id") }
            switch request.cmd {
            case .folderRemove: command = .remove(target)
            case .folderShow:
                let list = args?.mode.map { FolderList(rawValue: $0) }
                if case .some(.none) = list { return ControlResponse(ok: false, error: "folder.show --list must be files|changes|sizes|history") }
                command = .show(target, file: args?.path?.trimmedOrNil, list: list ?? nil)
            case .folderSession: command = .session(target)
            case .folderTake: command = .take(target, sessions: args?.targets ?? ["active"])
            case .folderOpen:
                let app = args?.app?.trimmedOrNil
                guard let mode = args?.mode else { command = .open(target, app: app); break }
                guard mode == "github", app == nil else {
                    return ControlResponse(ok: false, error: app == nil ? "folder.open mode must be github" : "folder.open takes an app or github, not both")
                }
                command = .openOnGitHub(target)
            case .folderMove:
                guard let direction = args?.to.flatMap(ReorderDirection.init(rawValue:)) else {
                    return ControlResponse(ok: false, error: "folder.move --to must be up|down|top|bottom")
                }
                command = .move(target, direction)
            default:
                guard let text = args?.text?.trimmedOrNil else { return ControlResponse(ok: false, error: "folder.task requires a task") }
                command = .task(target, text: text, chat: args?.chat)
            }
        }
        return await actions.perform(command, in: Self.scope(args))
    }

    func dispatchChatCommand(_ request: ControlRequest) async -> ControlResponse {
        let args = request.args
        let name = request.cmd.rawValue
        switch request.cmd {
        case .chatList: return await actions.perform(ChatCommand.list, in: Self.scope(args))
        case .chatNew: return await actions.perform(.new(name: args?.name?.trimmedOrNil), in: Self.scope(args))
        case .chatWaits:
            guard args?.session?.trimmedOrNil != nil else { return ControlResponse(ok: false, error: "chat.waits requires a session") }
            return await actions.perform(.waits(command: args?.command?.trimmedOrNil), in: Self.scope(args))
        default: break
        }
        guard let number = args?.chat else { return ControlResponse(ok: false, error: "\(name) requires a chat number, see chat.list") }
        let command: ChatCommand
        switch request.cmd {
        case .chatSend:
            let files = args?.files ?? []
            guard files.allSatisfy({ $0.hasPrefix("/") }) else { return ControlResponse(ok: false, error: "chat.send --file takes absolute paths") }
            let text = args?.text?.trimmedOrNil
            guard text != nil || !files.isEmpty else { return ControlResponse(ok: false, error: "chat.send requires a text or a file") }
            command = .send(number, text: text ?? "", files: files)
        case .chatRead:
            let after = args?.after.map { Int($0) } ?? 0
            guard let after, after >= 0 else { return ControlResponse(ok: false, error: "chat.read --after takes a message id") }
            let limit = args?.limit ?? ChatCommand.defaultReadLimit
            guard (1...ChatCommand.maxReadLimit).contains(limit) else {
                return ControlResponse(ok: false, error: "chat.read --limit takes 1 to \(ChatCommand.maxReadLimit)")
            }
            command = .read(number, after: after, limit: limit)
        case .chatRename:
            guard let newName = args?.name?.trimmedOrNil else { return ControlResponse(ok: false, error: "chat.rename requires a name") }
            command = .rename(number, name: newName)
        case .chatRemove: command = .remove(number)
        default: command = .show(number)
        }
        return await actions.perform(command, in: Self.scope(args))
    }

    static func scope(_ args: ControlArgs?) -> ChatScope {
        ChatScope(workspace: args?.workspace?.trimmedOrNil, window: args?.window?.trimmedOrNil, session: args?.session?.trimmedOrNil,
                  job: args?.job?.trimmedOrNil)
    }
}

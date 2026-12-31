#if os(macOS)
import ArgumentParser
import Foundation
import agtermCore

private extension String {
    var nonBlank: String? { allSatisfy(\.isWhitespace) ? nil : self }
}

/// What Claude Code gives its `PermissionRequest` hook.
private struct PermissionPayload: Decodable {
    struct Input: Decodable {
        var command: String?
        var filePath: String?
        var url: String?
    }
    var toolName: String?
    var toolInput: Input?
}

/// The session a command was run in, so that the app looks in its workspace first and names it as the author.
private func caller(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
    environment["AGTERM_SESSION_ID"]?.nonBlank
}

extension ControlArgs {
    /// Says where the command was run.
    mutating func sign(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        session = caller(environment)
        job = environment[AutomationPlace.jobVariable]?.nonBlank
    }
}

func arguments(_ options: ClientOptions, workspace: String? = nil) -> ControlArgs {
    var args = options.withWindow(ControlArgs(workspace: workspace)) ?? ControlArgs()
    args.sign()
    return args
}

/// The words of a message, or the standard input for `-`.
private func text(_ words: [String]) throws -> String {
    let joined = words.joined(separator: " ")
    guard joined == "-" else { return joined }
    return try decodeTypedStdin(FileHandle.standardInput.readDataToEndOfFile())
}

struct FolderCommands: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "folder",
        abstract: "Folders of a workspace: show what they hold, and give their agents work.",
        discussion: "A folder is an agent: a task opens a session in it and starts Claude Code there. FOLDER is the name "
            + "from the sidebar or an id. The workspace of the calling session comes first, then every open window.",
        subcommands: [Add.self, List.self, Show.self, Task.self, NewSession.self, Take.self, Move.self, Open.self, RowButtons<FolderRowOptions>.self, Remove.self]
    )

    struct Add: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Add a folder to a workspace.")
        @Argument(help: "The folder on disk.") var path: String
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active' (default: the calling session's, then the active one).") var workspace: String?
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            var args = arguments(options, workspace: workspace)
            args.path = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
            return ControlRequest(cmd: .folderAdd, args: args)
        }
    }

    struct List: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "List the folders of every workspace, or of one.")
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active'.") var workspace: String?
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .folderList, args: arguments(options, workspace: workspace)) }
    }

    struct Show: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Show a folder in its window: its files, their changes, their sizes or its commits.")
        @Argument(help: "The folder.") var folder: String
        @Option(name: .long, help: "A file inside the folder to show, or whose history to show with --list history.") var file: String?
        @Option(name: .long, help: "What to show: files, changes since the main branch, sizes on disk, or history, the commits.") var list: String?
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active'.") var workspace: String?
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            var args = arguments(options, workspace: workspace)
            args.path = file
            args.mode = list
            return ControlRequest(cmd: .folderShow, target: folder, args: args)
        }
    }

    struct Task: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Give a task to the agent of a folder.",
            discussion: """
            folder task slideshows "add three new slideshows" --chat 3

            Claude Code that already runs in a session of the folder gets the task as its next message; otherwise a new \
            session opens in the folder and starts it. With --chat the agent writes its answers there. Returns at once, \
            with the id of the session.
            """)
        @Argument(help: "The folder.") var folder: String
        @Argument(help: "The task; '-' reads it from the standard input.") var task: [String]
        @Option(name: .long, help: "The number of the chat the agent answers in.") var chat: Int?
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active'.") var workspace: String?
        @OptionGroup var options: ClientOptions
        var echoesResultID: Bool { true }

        func makeRequest() throws -> ControlRequest {
            var args = arguments(options, workspace: workspace)
            args.text = try text(task)
            args.chat = chat
            return ControlRequest(cmd: .folderTask, target: folder, args: args)
        }
    }

    struct NewSession: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "session", abstract: "Open a shell in a folder, listed under it, without selecting it; prints the session's id.")
        @Argument(help: "The folder.") var folder: String
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active'.") var workspace: String?
        @OptionGroup var options: ClientOptions
        var echoesResultID: Bool { true }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .folderSession, target: folder, args: arguments(options, workspace: workspace))
        }
    }

    struct Take: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "List open sessions under a folder.",
            discussion: "folder take app --target 3f2a --target 91bc\n\nThe sessions come from any workspace of the folder's window and go on "
                + "in their own directories. `session move WORKSPACE` takes them out again.")
        @Argument(help: "The folder.") var folder: String
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active'.") var workspace: String?
        @OptionGroup var target: BatchTargetOptions
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            var args = arguments(options, workspace: workspace)
            args.targets = target.targets.isEmpty ? ["active"] : target.targets
            return ControlRequest(cmd: .folderTake, target: folder, args: args)
        }
    }

    struct Move: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Reorder a folder among the folders of its workspace.")
        @Argument(help: "The folder.") var folder: String
        @Option(name: .long, help: "Direction: up, down, top, or bottom.") var to: String
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active'.") var workspace: String?
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            var args = arguments(options, workspace: workspace)
            args.to = to
            return ControlRequest(cmd: .folderMove, target: folder, args: args)
        }
    }

    struct Open: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Open a folder in an app of this Mac, the one chosen in Settings by default, or its page on GitHub.",
            discussion: "folder open app --app Zed\nfolder open app --github\n\nWithout --app the folder opens where the sidebar's open button opens it: "
                + "Finder, or the app chosen in Settings ▸ Interface.")
        @Argument(help: "The folder.") var folder: String
        @Option(name: .long, help: "The app: its name, bundle id, or the path of its .app.") var app: String?
        @Flag(name: .long, help: "Open the folder's page on GitHub in the browser.") var github = false
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active'.") var workspace: String?
        @OptionGroup var options: ClientOptions

        func validate() throws {
            if github, app != nil { throw ValidationError("--github and --app cannot be used together") }
        }

        func makeRequest() throws -> ControlRequest {
            var args = arguments(options, workspace: workspace)
            args.app = app
            args.mode = github ? "github" : nil
            return ControlRequest(cmd: .folderOpen, target: folder, args: args)
        }
    }

    struct Remove: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Take a folder out of its workspace; its files stay on disk.")
        @Argument(help: "The folder.") var folder: String
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active'.") var workspace: String?
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .folderRemove, target: folder, args: arguments(options, workspace: workspace))
        }
    }
}

struct ChatCommands: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "chat",
        abstract: "Chats with the user: the common one and the channels of workspaces.",
        discussion: "Every chat has a number that never changes; 1 is the common chat. A message from a session appears "
            + "under the name of its folder, or of the session, and one from a run under the name of the automation.",
        subcommands: [List.self, Send.self, Read.self, New.self, Show.self, Rename.self, Remove.self, Waits.self]
    )

    /// A command about one chat and nothing else.
    private static func request(_ cmd: Command, _ number: Int, _ options: ClientOptions, change: (inout ControlArgs) -> Void = { _ in }) -> ControlRequest {
        var args = arguments(options)
        args.chat = number
        change(&args)
        return ControlRequest(cmd: cmd, args: args)
    }

    struct List: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "List the chats with their numbers.")
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .chatList, args: arguments(options)) }
    }

    struct Send: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write a message in a chat.",
            discussion: """
                chat send 3 "The new build is ready."
                chat send 3 "The chart of today" --file chart.png

                The chat keeps a copy of each file, up to 100 MB each. Rydlouka, the assistant of the chats, does not answer a message \
                sent this way.
                """)
        @Argument(help: "The number of the chat.") var number: Int
        @Argument(help: "The message; '-' reads it from the standard input.") var message: [String] = []
        @Option(name: .long, help: "A file the message carries; give it again for more.") var file: [String] = []
        @OptionGroup var options: ClientOptions

        func validate() throws {
            guard !message.isEmpty || !file.isEmpty else { throw ValidationError("Give a message, a --file, or both.") }
        }

        func makeRequest() throws -> ControlRequest {
            let text = message.isEmpty ? nil : try text(message)
            let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            let files = file.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, relativeTo: here).standardizedFileURL.path }
            return request(.chatSend, number, options) {
                $0.text = text
                $0.files = files.isEmpty ? nil : files
            }
        }
    }

    struct Read: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Print the newest messages of a chat.")
        @Argument(help: "The number of the chat.") var number: Int
        @Option(name: .long, help: "How many messages (default: \(ChatCommand.defaultReadLimit)).") var limit: Int?
        @Option(name: .long, help: "Only the messages after this message id.") var after: Int?
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            request(.chatRead, number, options) {
                $0.limit = limit
                $0.after = after.map(String.init)
            }
        }
    }

    struct New: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Make a channel in a workspace.",
            discussion: "A channel with the same name is returned as it is. Without a name the first channel is \"\(ChatChannel.firstName)\".")
        @Argument(help: "The name of the channel.") var name: String?
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active' (default: the calling session's, then the active one).") var workspace: String?
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            var args = arguments(options, workspace: workspace)
            args.name = name
            return ControlRequest(cmd: .chatNew, args: args)
        }
    }

    struct Show: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Show a chat in the window of its workspace.")
        @Argument(help: "The number of the chat.") var number: Int
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest { request(.chatShow, number, options) }
    }

    struct Rename: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Rename a channel; its number stays.")
        @Argument(help: "The number of the chat.") var number: Int
        @Argument(help: "The new name.") var name: String
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest { request(.chatRename, number, options) { $0.name = name } }
    }

    struct Remove: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Delete a channel with its messages.")
        @Argument(help: "The number of the chat.") var number: Int
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest { request(.chatRemove, number, options) }
    }

    /// The `PermissionRequest` hook of an agent that `folder task` started.
    struct Waits: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Claude Code hook: the session waits for an answer.", shouldDisplay: false)
        @Flag(name: .long, help: "Read the payload of the hook from the standard input.") var hook = false
        @OptionGroup var options: BasicOptions

        static func request(payload: Data, environment: [String: String]) -> ControlRequest? {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let session = caller(environment), let payload = try? decoder.decode(PermissionPayload.self, from: payload) else { return nil }
            let input = payload.toolInput
            let subject = (input?.command ?? input?.filePath ?? input?.url)?.nonBlank
            var args = ControlArgs()
            args.session = session
            args.command = input?.command?.nonBlank ?? [payload.toolName, subject].compactMap { $0 }.joined(separator: " ").nonBlank
            return ControlRequest(cmd: .chatWaits, args: args)
        }

        // a hook never stops Claude Code: what goes wrong here only leaves the card without its command
        func run() throws {
            guard let request = Self.request(payload: FileHandle.standardInput.readDataToEndOfFile(), environment: ProcessInfo.processInfo.environment)
            else { return }
            _ = try? SocketClient(path: options.socketPath()).send(request)
        }
    }
}

extension SocketClient {
    static func formatChatResult(_ response: ControlResponse, echoID: Bool) -> String? {
        if !echoID, let folders = response.result?.folders { return formatFolders(folders) }
        if !echoID, let resources = response.result?.resources { return formatResources(resources) }
        if let chats = response.result?.chats { return formatChats(chats) }
        return response.result?.chatMessages.map { formatMessages($0) }
    }

    static func formatFolders(_ folders: [ControlFolderNode]) -> String {
        guard !folders.isEmpty else { return "no folders" }
        return folders.map { "\($0.name)  \($0.path)" + ($0.workspaceName.map { "  (\($0))" } ?? "") }.joined(separator: "\n")
    }

    static func formatChats(_ chats: [ControlChatNode]) -> String {
        chats.map { chat in
            "\(chat.number)  " + (chat.workspace == nil ? "# general  (all workspaces)" : "# \(chat.name)  (\(chat.workspaceName ?? "closed workspace"))")
                + (chat.unread.map { "  \($0) unread" } ?? "") + (chat.status.map { "  \($0)" } ?? "")
        }.joined(separator: "\n")
    }

    static func formatMessages(_ messages: [ControlChatMessage], zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd HH:mm"
        return messages.map { message in
            "[\(message.id)] \(format.string(from: Date(timeIntervalSince1970: message.at))) \(message.name): "
                + message.text.split(separator: "\n", omittingEmptySubsequences: false).map { TerminalText.sanitized(String($0)) }.joined(separator: "\n")
                + (message.files ?? []).map { "\n  file: " + TerminalText.sanitized($0) }.joined()
        }.joined(separator: "\n")
    }
}
#endif

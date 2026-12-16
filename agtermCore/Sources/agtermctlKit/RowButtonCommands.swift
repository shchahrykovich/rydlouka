import ArgumentParser
import Foundation
import agtermCore

/// How a command names the sidebar row whose buttons it works on.
protocol RowOptions: ParsableArguments {
    static var command: Command { get }
    /// The words that name the row, for the help.
    static var example: (row: String, name: String) { get }
    var options: ClientOptions { get }
    var target: String { get }
    func args() -> ControlArgs
}

struct FolderRowOptions: RowOptions {
    static let command = Command.folderButtons
    static let example = (row: " app", name: "folder")
    @Argument(help: "The folder.") var folder: String
    @Option(name: .long, help: "Workspace id, unique prefix, or 'active'.") var workspace: String?
    @OptionGroup var options: ClientOptions
    var target: String { folder }

    func args() -> ControlArgs {
        var args = options.withWindow(ControlArgs(workspace: workspace)) ?? ControlArgs()
        // a folder is looked for in the workspace of the calling session first
        args.session = ProcessInfo.processInfo.environment["AGTERM_SESSION_ID"]?.trimmingCharacters(in: .whitespaces)
        if args.session?.isEmpty == true { args.session = nil }
        return args
    }
}

struct WorkspaceRowOptions: RowOptions {
    static let command = Command.workspaceButtons
    static let example = (row: "", name: "workspace")
    @OptionGroup var row: TargetOptions
    @OptionGroup var options: ClientOptions
    var target: String { row.target }

    func args() -> ControlArgs { options.withWindow(ControlArgs()) ?? ControlArgs() }
}

extension RowOptions {
    func request(_ mode: String, _ button: RowButtonArgs? = nil) -> ControlRequest {
        var args = args()
        args.mode = mode
        args.rowButton = button
        return ControlRequest(cmd: Self.command, target: target, args: args)
    }
}

struct RowButtonIconOptions: ParsableArguments {
    @Option(name: .long, help: "The tooltip.") var label: String?
    @Option(name: .long, help: "The icon: the name of an SF Symbol, such as hammer.") var symbol: String?
    @Option(name: .long, help: "The icon: an SVG or PNG file, or - for standard input.") var image: String?

    func args(_ button: String) throws -> RowButtonArgs {
        var args = RowButtonArgs(button: button)
        args.label = label
        args.symbol = symbol
        args.iconData = try image.map { try IconRequestOptions.image($0).base64EncodedString() }
        return args
    }
}

struct RowButtonActionOptions: ParsableArguments {
    @Option(name: .long, help: "A shell line the button runs in a new session, which stays open when the line ends.") var session: String?
    @Option(name: .long, help: "A shell line the button runs in the background; a failure shows a notification.") var run: String?
    @Option(name: .long, help: "An app the button opens the folder in: its name, bundle id, or the path of its .app.") var app: String?

    func apply(to args: inout RowButtonArgs) {
        args.session = session
        args.run = run
        args.app = app
    }
}

struct RowButtons<Row: RowOptions>: ParsableCommand {
    static var configuration: CommandConfiguration {
        let (row, name) = Row.example
        return CommandConfiguration(
            commandName: "buttons",
            abstract: "The buttons the \(name)'s sidebar row shows on hover: list, add, change, move, remove.",
            discussion: """
            \(name) buttons list\(row)
            \(name) buttons add\(row) tests --session "make test" --label "Run tests" --symbol hammer
            \(name) buttons add\(row) zed --app Zed --at first
            \(name) buttons set\(row) claude --image robot.svg
            \(name) buttons move\(row) claude --to first
            \(name) buttons remove\(row) open
            \(name) buttons reset\(row)

            The built-in buttons are \(RowButton.defaults(for: Row.command == .folderButtons ? .folder : .workspace).map(\.id).joined(separator: ", ")); \
            a removed one comes back with add. Every row has its own set, so a workspace's buttons do not change those of its \
            folders. A folder that shares the row of its workspace changes that row. A button works in the folder of its row, \
            or where New Session starts in a workspace without one.
            """,
            subcommands: [List.self, Add.self, Set.self, Move.self, Remove.self, Reset.self, Press.self])
    }

    struct List: RequestCommand {
        static var configuration: CommandConfiguration { .init(commandName: "list", abstract: "List the buttons of the row, left to right.") }
        @OptionGroup var row: Row
        var options: ClientOptions { row.options }

        func makeRequest() throws -> ControlRequest { row.request("list") }
    }

    struct Add: RequestCommand {
        static var configuration: CommandConfiguration {
            .init(commandName: "add", abstract: "Add a button: a built-in one by its name, or your own with --session, --run or --app.", discussion: """
            --session and --run take a line for /bin/sh. --run gets the row as AGT_WORKSPACE_ID, AGT_WORKSPACE_NAME, AGT_WINDOW_ID, \
            AGT_WINDOW_NAME, AGT_SOCKET and, for a folder, AGT_FOLDER_ID and AGT_FOLDER_NAME.
            """)
        }
        @OptionGroup var row: Row
        @Argument(help: "The button's name: a built-in one, or letters, digits, - and _.") var button: String
        @OptionGroup var action: RowButtonActionOptions
        @OptionGroup var icon: RowButtonIconOptions
        @Option(name: .long, help: "Its place: first, last (the default), or a number from 1.") var at: String?
        var options: ClientOptions { row.options }

        func makeRequest() throws -> ControlRequest {
            var args = try icon.args(button)
            action.apply(to: &args)
            args.position = at
            return row.request("add", args)
        }
    }

    struct Set: RequestCommand {
        static var configuration: CommandConfiguration {
            .init(commandName: "set", abstract: "Change a button's icon, tooltip or action; a built-in one keeps its action.")
        }
        @OptionGroup var row: Row
        @Argument(help: "The button's name.") var button: String
        @OptionGroup var action: RowButtonActionOptions
        @OptionGroup var icon: RowButtonIconOptions
        @Flag(name: .long, help: "Go back to the button's own icon.") var defaultIcon = false
        var options: ClientOptions { row.options }

        func makeRequest() throws -> ControlRequest {
            var args = try icon.args(button)
            action.apply(to: &args)
            args.standardIcon = defaultIcon ? true : nil
            return row.request("set", args)
        }
    }

    struct Move: RequestCommand {
        static var configuration: CommandConfiguration { .init(commandName: "move", abstract: "Move a button along the row.") }
        @OptionGroup var row: Row
        @Argument(help: "The button's name.") var button: String
        @Option(name: .long, help: "first, last, left, right, or a number from 1.") var to: String
        var options: ClientOptions { row.options }

        func makeRequest() throws -> ControlRequest {
            var args = RowButtonArgs(button: button)
            args.position = to
            return row.request("move", args)
        }
    }

    struct Remove: RequestCommand {
        static var configuration: CommandConfiguration { .init(commandName: "remove", abstract: "Remove a button from the row.") }
        @OptionGroup var row: Row
        @Argument(help: "The button's name.") var button: String
        var options: ClientOptions { row.options }

        func makeRequest() throws -> ControlRequest { row.request("remove", RowButtonArgs(button: button)) }
    }

    struct Reset: RequestCommand {
        static var configuration: CommandConfiguration { .init(commandName: "reset", abstract: "Go back to the default buttons.") }
        @OptionGroup var row: Row
        var options: ClientOptions { row.options }

        func makeRequest() throws -> ControlRequest { row.request("reset") }
    }

    struct Press: RequestCommand {
        static var configuration: CommandConfiguration {
            .init(commandName: "press", abstract: "Do what a click on a button of your own does; prints the id of the session it opened.",
                  discussion: "The new session is not selected. The built-in buttons have commands of their own: folder session, folder open, folder add and chat new.")
        }
        @OptionGroup var row: Row
        @Argument(help: "The button's name.") var button: String
        var options: ClientOptions { row.options }
        var echoesResultID: Bool { true }

        func makeRequest() throws -> ControlRequest { row.request("press", RowButtonArgs(button: button)) }
    }
}

extension SocketClient {
    static func formatRowButtons(_ row: ControlRowButtons) -> String {
        let width = row.buttons.map(\.id.count).max() ?? 0
        let lines = row.buttons.enumerated().map { index, button in
            // without a label the title is the line itself
            let action: String? = switch button.action {
            case .builtin: nil
            case .session(let line): button.label == nil ? "session" : "session: \(line)"
            case .run(let line): button.label == nil ? "run" : "run: \(line)"
            case .app(let app): "app: \(app)"
            }
            let notes = [action, (button.symbol ?? button.image).map { "icon: \($0)" },
                         row.hidden?.contains(button.id) == true ? "not shown now" : nil].compactMap(\.self)
            return "\(index + 1)  \(button.id.padding(toLength: width, withPad: " ", startingAt: 0))  \(button.title)"
                + (notes.isEmpty ? "" : "  (\(notes.joined(separator: ", ")))")
        }
        return (["\(row.place.rawValue) \(row.name): \(row.custom ? "own buttons" : "default buttons")"] + (lines.isEmpty ? ["no buttons"] : lines))
            .joined(separator: "\n")
    }
}

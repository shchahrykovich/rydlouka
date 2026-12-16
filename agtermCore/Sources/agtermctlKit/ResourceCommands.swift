#if os(macOS)
import ArgumentParser
import Foundation
import agtermCore

struct ResourceOptions: ParsableArguments {
    @Option(name: .long, help: "When it starts: click (its row is opened), launch (with Rydlouka), or always (with Rydlouka, and again each time it ends).")
    var start: String?
    @Option(name: .long, help: "Minutes without use after which it stops, or never. 15 for a new one; one that always runs never stops.")
    var stopAfter: String?
    @Option(name: .long, help: "The icon: the name of an SF Symbol, such as chart.bar; 'default' goes back to the usual one. For an image use 'session icon set'.")
    var symbol: String?

    func apply(to args: inout ResourceArgs) throws {
        args.start = start
        if let stopAfter {
            guard let minutes = stopAfter == "never" ? 0 : Int(stopAfter) else { throw ValidationError("--stop-after takes a number of minutes or never") }
            args.stopAfter = minutes
        }
        args.symbol = symbol == "default" ? "" : symbol
    }
}

struct ResourcePlaceOptions: ParsableArguments {
    @Option(name: .long, help: "Workspace id, unique prefix, or 'active' (default: the calling session's, then the active one).") var workspace: String?
    @Option(name: .long, help: "A folder of the workspace to list it under.") var folder: String?
    @Option(name: .long, help: "The name of its row.") var name: String?
    @Flag(name: .long, help: "Open it now.") var open = false
}

struct ResourceCommands: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "resource",
        abstract: "What a workspace holds besides folders: web pages, terminal apps and automations.",
        discussion: """
        resource add page https://stats.example.com --name Statistics
        resource add app "ssh build.example.com" --stop-after never --symbol server.rack
        resource add app "uv run price-archive" --dir ~/Projects/books --start always
        resource add automation nightly-backup
        resource set --target ID --start always     make a terminal app of a session, from the program it runs now
        resource stop ID

        Each one is a row in the sidebar. A page or a terminal app starts when its row is opened and stops after 15 minutes without use; \
        its row stays. One that is on the screen, has an agent at work or is shown on another device counts as used. To stop, the \
        programs of the terminal get a hangup signal, as when a session is closed. Windows of this Mac only.
        """,
        subcommands: [Add.self, List.self, Show.self, Set.self, Start.self, Stop.self, Remove.self])

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add a web page, a terminal app or an automation to a workspace.",
                                                        subcommands: [Page.self, App.self, Automation.self])
    }

    struct Page: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Add a web page; prints the id of its row.")
        @Argument(help: "The address; https unless it says otherwise.") var url: String
        @OptionGroup var place: ResourcePlaceOptions
        @OptionGroup var resource: ResourceOptions
        @OptionGroup var options: ClientOptions
        var echoesResultID: Bool { true }

        func makeRequest() throws -> ControlRequest {
            var args = ResourceArgs()
            args.kind = "page"
            args.url = url
            return try request(args, place, resource, options)
        }
    }

    struct App: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Add a terminal app; prints the id of its row.")
        @Argument(help: "The shell line it runs.") var command: String
        @Option(name: .long, help: "The folder it runs in (default: the folder it is listed under, else this one).") var dir: String?
        @OptionGroup var place: ResourcePlaceOptions
        @OptionGroup var resource: ResourceOptions
        @OptionGroup var options: ClientOptions
        var echoesResultID: Bool { true }

        func makeRequest() throws -> ControlRequest {
            var args = ResourceArgs()
            args.kind = "app"
            args.command = command
            args.directory = dir.map(absolute) ?? (place.folder == nil ? FileManager.default.currentDirectoryPath : nil)
            return try request(args, place, resource, options)
        }
    }

    struct Automation: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Show a job of Automations in a workspace: when it runs next and how it went.")
        @Argument(help: "The name of the job.") var job: String
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active' (default: the calling session's, then the active one).") var workspace: String?
        @OptionGroup var options: ClientOptions
        var echoesResultID: Bool { true }

        func makeRequest() throws -> ControlRequest {
            var args = arguments(options, workspace: workspace)
            args.resource = ResourceArgs()
            args.resource?.kind = "automation"
            args.resource?.job = job
            return ControlRequest(cmd: .resourceAdd, args: args)
        }
    }

    private static func absolute(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    private static func request(_ resource: ResourceArgs, _ place: ResourcePlaceOptions, _ rule: ResourceOptions,
                                _ options: ClientOptions) throws -> ControlRequest {
        var resource = resource
        try rule.apply(to: &resource)
        resource.folder = place.folder
        resource.open = place.open ? true : nil
        var args = arguments(options, workspace: place.workspace)
        args.name = place.name
        args.resource = resource
        return ControlRequest(cmd: .resourceAdd, args: args)
    }

    struct List: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "List them in every workspace, or in one.")
        @Option(name: .long, help: "Workspace id, unique prefix, or 'active'.") var workspace: String?
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .resourceList, args: arguments(options, workspace: workspace)) }
    }

    struct Set: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change how a page or terminal app starts and stops, or make one of a session.", discussion: """
            A terminal session without --command keeps the program that runs in it now. The terminal starts again with another command, \
            and a page with another address; other changes leave it running.
            """)
        @OptionGroup var target: TargetOptions
        @Option(name: .long, help: "The shell line it runs.") var command: String?
        @Option(name: .long, help: "The folder it runs in.") var dir: String?
        @Option(name: .long, help: "The address of a page.") var url: String?
        @Option(name: .long, help: "The name of its row.") var name: String?
        @OptionGroup var resource: ResourceOptions
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            var resource = ResourceArgs()
            try self.resource.apply(to: &resource)
            resource.command = command
            resource.directory = dir.map(absolute)
            resource.url = url
            var args = arguments(options, workspace: nil)
            args.name = name
            args.resource = resource
            return ControlRequest(cmd: .resourceSet, target: target.target, args: args)
        }
    }

    struct Show: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show it in its window: the page, the terminal, or the runs and logs of a job. A stopped one starts.")
        @Argument(help: "The id, a unique prefix of it, or the name of a job.") var target: String
        @Option(name: .long, help: "The workspace to look for a job in.") var workspace: String?
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .resourceShow, target: target, args: arguments(options, workspace: workspace)) }
    }

    struct Start: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Start a stopped page or terminal app, without opening it.")
        @Argument(help: "The id, or a unique prefix of it.") var target: String
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .resourceStart, target: target, args: arguments(options, workspace: nil)) }
    }

    struct Stop: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Stop a page or terminal app. Its row stays, and a click starts it again.")
        @Argument(help: "The id, or a unique prefix of it.") var target: String
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .resourceStop, target: target, args: arguments(options, workspace: nil)) }
    }

    struct Remove: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove it from its workspace. A page or terminal app is closed; the job of an automation stays.")
        @Argument(help: "The id, a unique prefix of it, or the name of a job.") var target: String
        @Option(name: .long, help: "The workspace to remove a job from.") var workspace: String?
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .resourceRemove, target: target, args: arguments(options, workspace: workspace))
        }
    }
}

extension SocketClient {
    static func formatResources(_ resources: [ControlResourceNode]) -> String {
        guard !resources.isEmpty else { return "no pages, terminal apps or automations" }
        return resources.map { node in
            let state = node.kind == "automation" ? nil : node.stopped.map { "stopped (\($0))" } ?? "running"
            let rule = node.start.map { start in
                start == "always" ? "always runs" : "starts on \(start), " + (node.stopAfter.map { "stops after \($0) min" } ?? "never stops")
            }
            return ["\((node.id ?? "").prefix(8))  \(node.kind)  \(node.name ?? node.job ?? "")", node.url ?? node.command, state, rule,
                    node.workspaceName.map { "in \($0)" }].compactMap(\.self).joined(separator: "  ·  ")
        }.joined(separator: "\n")
    }
}
#endif

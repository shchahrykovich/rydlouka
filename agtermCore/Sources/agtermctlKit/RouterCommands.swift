#if os(macOS)
import ArgumentParser
import Foundation
import agtermCore

/// A rule of the routes refused the arguments: the same sentence the app would answer with.
func checked<T>(_ body: () throws -> T) throws -> T {
    do { return try body() } catch let error as LocalRouteError { throw ValidationError(error.message) }
}

/// What every HTTP route can have.
struct RouteHTTPOptions: ParsableArguments {
    @Option(name: .long, help: "Answer only this path and what is under it, for example /blog.") var path: String?
    @Option(name: .long, help: "A note the Router view shows beside the route.") var note: String?
    @Flag(name: .long, help: "With --path: remove the path before the request reaches the server.") var stripPath = false
    @Flag(name: .long, help: "Send http:// requests to https://.") var httpsOnly = false

    func apply(to route: inout LocalRoute) throws {
        route.path = try checked { try path.flatMap { try LocalRoute.normalizedPath($0) } }
        guard !stripPath || route.path != nil else { throw ValidationError("--strip-path requires --path") }
        route.stripPath = stripPath
        route.httpsOnly = httpsOnly
        route.note = note ?? ""
    }
}

struct RouterCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "router",
        abstract: "Names under .localhost for dev servers, TCP ports and folders on this Mac.",
        discussion: "http://shop.localhost leads to a dev server, db.shop.localhost:15432 to a database, and a folder route "
            + "is a small web server for HTML files. The names work while the app runs, on this Mac only.",
        subcommands: [Run.self, Add.self, List.self, Remove.self, Status.self, Trust.self]
    )

    static func request(adding route: LocalRoute) -> ControlRequest {
        var args = ControlArgs()
        args.route = route
        return ControlRequest(cmd: .routerAdd, args: args)
    }

    struct Add: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Give a name to a server that already runs, or to a folder.",
            discussion: """
            router add shop 5173
            router add shop 8000 --path /api
            router add db.shop 5432 --tcp --listen 15432
            router add report.shop --folder ./report

            TARGET is a port, or http://, https:// or tcp:// with 127.0.0.1, localhost or [::1]. The route stays until \
            it is removed, also after a restart; with --owner-pid it goes away with that process. \
            A route with the same name and path is replaced. Prints the address.
            """)

        @Argument(help: "The name, for example shop or api.shop.") var name: String
        @Argument(help: "The port or URL the server listens on.") var target: String?
        @Option(name: .long, help: "Serve the files of this folder instead of a server.") var folder: String?
        @Flag(name: .long, help: "A TCP route: a database or another server that does not speak HTTP.") var tcp = false
        @Option(name: .long, help: "With --tcp: the port clients connect to (default: a free one).") var listen: Int?
        @Option(name: .long, help: "Remove the route when this process ends.") var ownerPid: Int32?
        @OptionGroup var http: RouteHTTPOptions
        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard (target == nil) != (folder == nil) else { throw ValidationError("give a port or URL, or --folder, and not both") }
            guard listen == nil || tcp else { throw ValidationError("--listen requires --tcp") }
            _ = try route()
        }

        func route(environment: [String: String] = ProcessInfo.processInfo.environment,
                   directory: String = FileManager.default.currentDirectoryPath) throws -> LocalRoute {
            var route = LocalRoute(host: name, kind: tcp ? .tcp : .http, target: target ?? "", listenPort: tcp ? listen ?? 0 : nil,
                                   ownerPID: ownerPid, session: environment["AGTERM_SESSION_ID"])
            try http.apply(to: &route)
            if let folder {
                let absolute = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
                route.target = RouteTarget.folderScheme + absolute.standardizedFileURL.path
            }
            return try checked { try RouteTable().validated(route, ports: RouterPorts(http: nil, https: nil)) }
        }

        func makeRequest() throws -> ControlRequest { RouterCommand.request(adding: try route()) }
    }

    struct Remove: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Remove a route; its server keeps running.")
        @Argument(help: "The name, for example shop or shop/blog.") var name: String
        @Option(name: .long, help: "The path of the route, for example /blog.") var path: String?
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest {
            let path = try checked { try path.flatMap { try LocalRoute.normalizedPath($0) } }
            return ControlRequest(cmd: .routerRemove, target: name + (path ?? ""))
        }
    }

    struct List: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the routes: address, target, and whether the target answers now.")
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .routerList) }
    }

    struct Status: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the open ports, the certificate and what keeps the router from working.")
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .routerStatus) }
    }

    struct Trust: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Trust the router's certificate, so https:// opens with no warning.",
            discussion: "macOS shows its own password dialog, and the command waits for the answer. "
                + "The certificate can sign only names under .localhost. Once it is trusted, addresses start with https://.")
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .routerTrust) }
    }
}
#endif

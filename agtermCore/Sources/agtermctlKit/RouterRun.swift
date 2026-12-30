#if os(macOS)
import ArgumentParser
import Darwin
import Foundation
import agtermCore

/// A command that runs in this terminal as if the shell had started it: same process group, so Ctrl+C reaches it.
struct ForegroundCommand {
    let pid: pid_t

    init(_ arguments: [String]) throws {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in Self.ignored { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
        // this process outlives Ctrl+C, to pass on the command's own exit code
        for signal in Self.ignored { Darwin.signal(signal, SIG_IGN) }

        var pid: pid_t = 0
        let argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let error = posix_spawnp(&pid, arguments[0], nil, &attributes, argv, environ)
        guard error == 0 else { throw SocketClientError("cannot start \(arguments[0]): \(String(cString: strerror(error)))") }
        self.pid = pid
    }

    private static let ignored = [SIGINT, SIGQUIT]

    /// Passes a hangup or a termination on to the command, whose exit then ends this process too.
    func forwardSignals() -> [any DispatchSourceSignal] {
        [SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { [pid] in _ = kill(pid, number) }
            source.activate()
            return source
        }
    }

    /// The exit code as a shell reports it.
    func wait() -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }
}

/// Finds the port a command opens and keeps its route on it, on a thread beside the running command.
final class RouteFollower: @unchecked Sendable {
    struct Dependencies: Sendable {
        var ports: @Sendable () -> [ListeningPort]
        var answer: @Sendable (ListeningPort) -> PortAnswer
        var add: @Sendable (LocalRoute) throws -> ControlResponse
        var say: @Sendable (String) -> Void
    }

    static let pollDelay: TimeInterval = 0.25
    /// Looks without a port before the user is told, about 30 seconds.
    static let patience = 120

    private let route: LocalRoute
    private let port: Int?
    private let dependencies: Dependencies
    private var current: ListeningPort?
    private var looks = 0

    init(route: LocalRoute, port: Int?, dependencies: Dependencies) {
        self.route = route
        self.port = port
        self.dependencies = dependencies
    }

    func start() {
        let run: @Sendable () -> Void = {
            while true {
                self.look()
                Thread.sleep(forTimeInterval: self.current == nil ? Self.pollDelay : 1)
            }
        }
        Thread(block: run).start()
    }

    /// One look. A command may open its ports one after another, so a new set of ports has to stay for one more look.
    private var previous: [ListeningPort] = []

    func look() {
        looks += 1
        let ports = dependencies.ports().filter { port == nil || $0.port == port }
        defer { previous = ports }
        if let current, ports.contains(current) { return }
        guard !ports.isEmpty, ports == previous else {
            if looks == Self.patience, current == nil {
                dependencies.say(port.map { "nothing listens on port \($0) yet" } ?? "the command has opened no port yet")
            }
            return
        }
        add(choose(ports))
    }

    /// The port that shows a page, else one that speaks HTTP, else the lowest.
    private func choose(_ ports: [ListeningPort]) -> (port: ListeningPort, answer: PortAnswer) {
        let answers = ports.map { (port: $0, answer: dependencies.answer($0)) }
        let best = answers.map(\.answer).max()
        return answers.first { $0.answer == best } ?? (ports[0], .silent)
    }

    private func add(_ found: (port: ListeningPort, answer: PortAnswer)) {
        current = found.port
        var route = route
        route.target = found.port.target(scheme: found.answer == .https ? "https" : "http")
        do {
            let response = try dependencies.add(route)
            guard response.ok, let node = response.result?.routes?.first else {
                return dependencies.say("no route: \(response.error ?? "the app did not answer")")
            }
            dependencies.say("\(node.address) → \(node.target)")
            for problem in response.result?.router?.problems ?? [] { dependencies.say(problem) }
        } catch {
            dependencies.say("no route: \(error)")
        }
    }
}

extension RouterCommand {
    struct Run: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Run a dev server and give it a name.",
            discussion: """
            router run shop -- npm run dev

            Starts the command in this terminal, finds the port it listens on and adds the route \
            http://shop.localhost. The route goes away when the command ends, and the exit code is the command's own. \
            With several open ports it takes the one that shows a web page; --port names another.

            --companion runs it in a new companion of this session instead, prints the address once the route is \
            there and returns. The companion keeps running and shows the server's output.
            """)

        static let timeoutExitCode: Int32 = 124

        @Argument(help: "The name, for example shop or feat-login.shop.") var name: String
        @OptionGroup var http: RouteHTTPOptions
        @Option(name: .long, help: "The port to wait for, when the command opens several.") var port: Int?
        @Flag(name: .long, help: "Run it in a new companion of this session and print the address.") var companion = false
        @Option(name: .long, help: "With --companion: seconds to wait for the route (default 60).") var timeout: Double?
        @OptionGroup var options: BasicOptions
        @Argument(parsing: .postTerminator, help: "The command, after --.") var command: [String] = []

        func validate() throws {
            guard !command.isEmpty else { throw ValidationError("name the command after --, for example: router run \(name) -- npm run dev") }
            if let port, !(1...65_535).contains(port) { throw ValidationError("--port must be 1 to 65535") }
            if let timeout {
                guard companion else { throw ValidationError("--timeout requires --companion") }
                guard timeout.isFinite, timeout > 0 else { throw ValidationError("--timeout must be a positive number of seconds") }
            }
            if options.json, !companion { throw ValidationError("--json requires --companion: the output is the command's own") }
            _ = try route(environment: [:])
        }

        /// The route without its target, which the running command decides.
        func route(environment: [String: String]) throws -> LocalRoute {
            var route = LocalRoute(host: try checked { try LocalRoute.normalizedHost(name) }, target: "", session: environment["AGTERM_SESSION_ID"])
            try http.apply(to: &route)
            if route.note.isEmpty { route.note = String(command.joined(separator: " ").prefix(LocalRoute.maxNoteLength)) }
            return route
        }

        func run() throws {
            let environment = ProcessInfo.processInfo.environment
            if companion { return try runInCompanion(environment) }
            let socketPath = options.socketPath()
            var route = try route(environment: environment)
            let running = try ForegroundCommand(command)
            route.ownerPID = running.pid
            let signals = running.forwardSignals()
            RouteFollower(route: route, port: port, dependencies: .init(
                ports: { ListeningPort.all(under: running.pid) },
                answer: { PortAnswer.of($0) },
                add: { try SocketClient(path: socketPath).send(RouterCommand.request(adding: $0)).response },
                say: { FileHandle.standardError.write(Data("\(ForkBranding.cliName): \($0)\n".utf8)) }
            )).start()
            let code = running.wait()
            signals.forEach { $0.cancel() }
            throw ExitCode(code)
        }

        // MARK: in a companion

        /// The companion's command line. The companion starts with the PATH of the app, so this shell's goes along.
        func companionCommand(executable: String, socketPath: String, environment: [String: String]) -> String {
            var words = ["/usr/bin/env"]
            if let path = environment["PATH"] { words.append("PATH=\(path)") }
            words += [executable, "router", "run", name, "--socket", socketPath]
            if let path = http.path { words += ["--path", path] }
            if let note = http.note { words += ["--note", note] }
            if http.stripPath { words.append("--strip-path") }
            if http.httpsOnly { words.append("--https-only") }
            if let port { words += ["--port", String(port)] }
            return (words + ["--"] + command).map(Self.quoted).joined(separator: " ")
        }

        static func quoted(_ word: String) -> String {
            let isPlain = !word.isEmpty && word.utf8.allSatisfy { byte in
                (0x61...0x7A).contains(byte) || (0x41...0x5A).contains(byte) || (0x30...0x39).contains(byte) || "-_./:=@%+,".utf8.contains(byte)
            }
            return isPlain ? word : "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        }

        private func runInCompanion(_ environment: [String: String]) throws {
            let client = SocketClient(path: options.socketPath())
            let route = try route(environment: environment)
            let line = companionCommand(executable: Bundle.main.executablePath ?? CommandLine.arguments[0],
                                        socketPath: options.socketPath(), environment: environment)
            // --wait keeps the output of a command that fails at once
            var args = ControlArgs(name: command.joined(separator: " "), cwd: FileManager.default.currentDirectoryPath, noSelect: true,
                                   command: line, wait: true)
            args.openerPID = OpeningProgram.current
            let created = try companionSend(client.send, json: options.json)(
                ControlRequest(cmd: .sessionCompanionNew, target: environment["AGTERM_SESSION_ID"] ?? "active", args: args))
            guard created.response.ok, let id = created.response.result?.id else {
                SocketClient.printResponse(created, json: options.json)
                throw ExitCode.failure
            }
            let deadline = DispatchTime.now().uptimeNanoseconds + UInt64((timeout ?? 60) * 1_000_000_000)
            while DispatchTime.now().uptimeNanoseconds < deadline {
                let reply = try client.send(ControlRequest(cmd: .routerList))
                guard reply.response.ok else { throw SocketClientError(reply.response.error ?? "router.list failed") }
                if let node = reply.response.result?.routes?.first(where: { $0.key == route.key && $0.session == id }) {
                    try report(node, session: id, problems: reply.response.result?.router?.problems ?? [])
                    return
                }
                Thread.sleep(forTimeInterval: RouteFollower.pollDelay)
            }
            let text = "no route yet: the command has opened no port. It runs in the companion \(id); "
                + "read its output with: \(ForkBranding.cliName) session text --target \(id)\n"
            FileHandle.standardError.write(Data(text.utf8))
            throw ExitCode(Self.timeoutExitCode)
        }

        private func report(_ node: ControlRouteNode, session: String, problems: [String]) throws {
            for problem in problems { FileHandle.standardError.write(Data("\(problem)\n".utf8)) }
            guard options.json else {
                print("\(node.address)\ncompanion \(session)")
                return
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            print(String(decoding: try encoder.encode(node), as: UTF8.self))
        }
    }
}
#endif

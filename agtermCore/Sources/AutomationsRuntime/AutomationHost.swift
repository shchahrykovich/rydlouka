import Darwin
import Foundation
import agtermCore

/// The background program: the scheduler and its socket, until launchd, the app or a signal ends it.
public enum AutomationHost {
    public struct Options: Sendable {
        /// The state directory of the app.
        public var state: URL
        /// The app that started it, for a build that launchd does not know: the program ends with it.
        public var app: Int32?

        /// `--state-dir PATH [--with-pid PID]`; nil when they are something else.
        public init?(_ arguments: [String], standard: URL) {
            state = standard
            var rest = arguments[...]
            while let word = rest.popFirst() {
                guard let value = rest.popFirst() else { return nil }
                switch word {
                case "--state-dir": state = URL(fileURLWithPath: value, isDirectory: true)
                case "--with-pid":
                    guard let pid = Int32(value), pid > 1 else { return nil }
                    app = pid
                default: return nil
                }
            }
        }
    }

    /// A longer log begins anew when the program starts; the old one stays beside it.
    private static let longestLog = 5_000_000

    /// Returns when the program must end.
    public static func run(_ options: Options) throws {
        let folder = AutomationPlace.folder(inState: options.state)
        let lock: StateDirectoryLock
        switch StateDirectoryLock.acquire(directory: folder) {
        case .owned(let owned): lock = owned
        // the one that runs serves the jobs
        case .heldByAnother: return
        case .unavailable(let why): throw AutomationError(why)
        }
        defer { withExtendedLifetime(lock) {} }
        let files = AutomationFiles(folder: folder)
        logToFile(files.programLog)

        let program = Bundle.main.executableURL?.resolvingSymlinksInPath()
        let tools = program?.deletingLastPathComponent()
        let contents = tools?.deletingLastPathComponent()
        let app = contents.flatMap { $0.lastPathComponent == "Contents" ? Bundle(url: $0.deletingLastPathComponent()) : nil }
        let version = app?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let zmx = tools?.appendingPathComponent("zmx").path
        // the service has the state directory, so that a second instance on this Mac has secrets of its own
        let service = "com.shchahrykovich.rydlouka.automations" + (options.app == nil ? "" : "." + options.state.lastPathComponent)
        let engine = try AutomationEngine(.init(
            state: options.state, version: version,
            environment: RunEnvironment(tools: tools?.path),
            secrets: KeychainSecrets(service: service),
            zmx: zmx.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil },
            cli: ForkBranding.cliName))
        let peer = AppPeer(helper: program)
        let server = try AutomationServer(engine: engine, path: AutomationPlace.socket(inState: options.state)) { peer.isApp($0) }
        AutomationLog.write("started, version \(version), process \(getpid())")

        let ended = DispatchSemaphore(value: 0)
        let sources = stopSources(options.app) { reason in
            AutomationLog.write("stops: \(reason)")
            ended.signal()
        }
        engine.thread("scheduler") {
            engine.schedule()
            ended.signal()
        }
        ended.wait()
        sources.forEach { $0.cancel() }
        server.stop()
        engine.shutdown()
        AutomationLog.write("stopped")
    }

    private static func stopSources(_ app: Int32?, _ stop: @escaping @Sendable (String) -> Void) -> [any DispatchSourceProtocol] {
        let queue = DispatchQueue(label: "automations.signals")
        var sources: [any DispatchSourceProtocol] = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { @Sendable in stop("signal \(number)") }
            return source
        }
        if let app {
            let source = DispatchSource.makeProcessSource(identifier: app, eventMask: .exit, queue: queue)
            source.setEventHandler { @Sendable in stop("the app ended") }
            sources.append(source)
        }
        sources.forEach { $0.activate() }
        // it can have ended before the source was there
        if let app, kill(app, 0) != 0, errno == ESRCH { stop("the app ended") }
        return sources
    }

    private static func logToFile(_ file: URL) {
        guard isatty(STDERR_FILENO) == 0 else { return }
        if AutomationFiles.size(file.path) > longestLog { rename(file.path, file.appendingPathExtension("old").path) }
        let output = open(file.path, O_CREAT | O_WRONLY | O_APPEND | O_CLOEXEC, 0o600)
        guard output >= 0 else { return }
        dup2(output, STDERR_FILENO)
        close(output)
    }
}

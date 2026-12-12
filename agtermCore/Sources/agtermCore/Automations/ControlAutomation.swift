import Foundation

/// The arguments of `automation.*`; the target is a job, or a run for the commands about one.
public struct AutomationArgs: Codable, Equatable, Sendable {
    public var job: AutomationJob?
    /// replace lets `automation.add` change the job that has the name already.
    public var replace: Bool?
    public var on: Bool?
    public var early: Bool?
    public var force: Bool?
    public var limit: Int?
    public var schedule: String?
    public var paused: Bool?
    public var maxConcurrent: Int?
    public var logBudget: Int?
    public var value: String?
    public var description: String?
    public var text: String?
    public var failed: Bool?
    /// Of `automation.folder`; nil takes the job out of its folder.
    public var folder: String?

    public init() {}
}

/// A job in the replies of `automation.*`.
public struct AutomationNode: Codable, Equatable, Identifiable, Sendable {
    public struct Monitor: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case running, waiting, stopped, off }
        public var state: State
        /// The restarts in a row.
        public var restarts: Int
        /// Why it is stopped.
        public var message: String?

        public init(state: State, restarts: Int, message: String? = nil) {
            self.state = state
            self.restarts = restarts
            self.message = message
        }
    }

    public var job: AutomationJob
    /// The schedule in words.
    public var words: String
    public var nextRun: TimeInterval?
    public var activeRun: AutomationRun?
    public var lastRun: AutomationRun?
    /// Whether the job may read its secrets; omitted for a job without any.
    public var secretsAllowed: Bool?
    public var monitor: Monitor?

    public var id: String { job.id }
    public var next: Date? { nextRun.map(Date.init(timeIntervalSince1970:)) }
    public var waitsForPermission: Bool { secretsAllowed == false }

    public init(job: AutomationJob, words: String, nextRun: TimeInterval? = nil, activeRun: AutomationRun? = nil, lastRun: AutomationRun? = nil,
                secretsAllowed: Bool? = nil, monitor: Monitor? = nil) {
        self.job = job
        self.words = words
        self.nextRun = nextRun
        self.activeRun = activeRun
        self.lastRun = lastRun
        self.secretsAllowed = secretsAllowed
        self.monitor = monitor
    }
}

/// What `automation.secrets` tells about a secret: never its value.
public struct AutomationSecretNode: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var description: String?
    public var updatedAt: TimeInterval
    /// Why a run cannot read the value; omitted when it can.
    public var problem: String?
    public var usedBy: [String]

    public var id: String { name }

    public init(name: String, description: String? = nil, updatedAt: TimeInterval, problem: String? = nil, usedBy: [String]) {
        self.name = name
        self.description = description
        self.updatedAt = updatedAt
        self.problem = problem
        self.usedBy = usedBy
    }
}

public struct AutomationStatus: Codable, Equatable, Sendable {
    public var jobs: Int
    /// Without the monitors: one that is up is no news.
    public var running: Int
    /// The monitors that are up.
    public var monitors: Int
    public var queued: Int
    public var paused: Bool
    public var maxConcurrent: Int
    /// In megabytes; the oldest runs go when their logs need more.
    public var logBudget: Int
    public var logBytes: Int
    public var nextJob: String?
    public var nextRun: TimeInterval?
    /// The folder with the jobs, the runs and their logs.
    public var folder: String

    public init(jobs: Int, running: Int, monitors: Int = 0, queued: Int, paused: Bool, maxConcurrent: Int, logBudget: Int, logBytes: Int,
                nextJob: String? = nil, nextRun: TimeInterval? = nil, folder: String) {
        self.jobs = jobs
        self.running = running
        self.monitors = monitors
        self.queued = queued
        self.paused = paused
        self.maxConcurrent = maxConcurrent
        self.logBudget = logBudget
        self.logBytes = logBytes
        self.nextJob = nextJob
        self.nextRun = nextRun
        self.folder = folder
    }
}

public struct AutomationReply: Codable, Equatable, Sendable {
    public var jobs: [AutomationNode]?
    /// Newest first.
    public var runs: [AutomationRun]?
    public var status: AutomationStatus?
    public var secrets: [AutomationSecretNode]?
    /// The end of a run's output; truncated when it has more.
    public var log: String?
    public var truncated: Bool?
    /// times are the next ones of `automation.preview`, words its schedule in words.
    public var times: [TimeInterval]?
    public var words: String?
    /// The secrets of an added job that have no value yet.
    public var missingSecrets: [String]?

    public init(jobs: [AutomationNode]? = nil, runs: [AutomationRun]? = nil, status: AutomationStatus? = nil, secrets: [AutomationSecretNode]? = nil) {
        self.jobs = jobs
        self.runs = runs
        self.status = status
        self.secrets = secrets
    }
}

public enum AutomationCommand: Equatable, Sendable {
    case list
    case get(String)
    case add(AutomationJob, replace: Bool)
    case remove(String)
    case enable(String, Bool)
    /// `early`: the next run of the schedule now, not one more.
    case run(String, early: Bool)
    case cancel(String, force: Bool)
    case runs(job: String?, limit: Int)
    case log(String, limit: Int)
    case preview(String, count: Int)
    case status
    case set(paused: Bool?, maxConcurrent: Int?, logBudget: Int?)
    case secrets
    /// Without a value only the description changes.
    case setSecret(String, value: String?, description: String?)
    case removeSecret(String)
    case message(run: String, text: String)
    case report(run: String, AutomationRun.Report)
    /// Opens the terminal of a run, or the session of its agent when it is over.
    case session(run: String)
    /// A job's image in the Automations view; it has no marked state.
    case icon(String, RowIconRequest)
    /// The folder of the Automations list a job is shown in; nil for none.
    case folder(String, String?)

    public static let all: [Command] = [.automationList, .automationGet, .automationAdd, .automationRemove, .automationEnable, .automationRun,
                                        .automationCancel, .automationRuns, .automationLog, .automationPreview, .automationStatus, .automationSet,
                                        .automationSecrets, .automationSecretSet, .automationSecretRemove, .automationMessage, .automationReport,
                                        .automationSession, .automationIcon, .automationFolder]
    public static let defaultRuns = 50
    public static let maxRuns = 5000
    public static let defaultLog = 64 * 1024
    public static let maxLog = 1024 * 1024

    public init(_ request: ControlRequest) throws {
        let name = request.cmd.rawValue
        let args = request.args?.automation ?? AutomationArgs()
        func target(_ what: String) throws -> String {
            guard let target = request.target?.trimmedOrNil else { throw AutomationError("\(name) requires \(what)") }
            return target
        }
        func limit(_ standard: Int, _ most: Int) throws -> Int {
            let limit = args.limit ?? standard
            guard (1...most).contains(limit) else { throw AutomationError("\(name) takes a limit of 1 to \(most)") }
            return limit
        }
        switch request.cmd {
        case .automationList: self = .list
        case .automationStatus: self = .status
        case .automationSecrets: self = .secrets
        case .automationGet: self = .get(try target("a job"))
        case .automationRemove: self = .remove(try target("a job"))
        case .automationRun: self = .run(try target("a job"), early: args.early ?? false)
        case .automationCancel: self = .cancel(try target("a run"), force: args.force ?? false)
        case .automationLog: self = .log(try target("a run"), limit: try limit(Self.defaultLog, Self.maxLog))
        case .automationRuns: self = .runs(job: request.target?.trimmedOrNil, limit: try limit(Self.defaultRuns, Self.maxRuns))
        case .automationSession: self = .session(run: try target("a run or a job"))
        case .automationSecretRemove: self = .removeSecret(try target("a secret"))
        case .automationSecretSet:
            guard args.value != nil || args.description != nil else { throw AutomationError("\(name) requires a value or a description") }
            self = .setSecret(try target("a secret"), value: args.value, description: args.description)
        case .automationAdd:
            guard let job = args.job else { throw AutomationError("\(name) requires a job") }
            self = .add(job, replace: args.replace ?? false)
        case .automationEnable:
            guard let isOn = args.on else { throw AutomationError("\(name) requires on or off") }
            self = .enable(try target("a job"), isOn)
        case .automationPreview:
            guard let schedule = args.schedule?.trimmedOrNil else { throw AutomationError("\(name) requires a schedule") }
            self = .preview(schedule, count: try limit(5, 100))
        case .automationSet:
            guard args.paused != nil || args.maxConcurrent != nil || args.logBudget != nil else { throw AutomationError("\(name) requires a setting") }
            self = .set(paused: args.paused, maxConcurrent: args.maxConcurrent, logBudget: args.logBudget)
        case .automationMessage: self = .message(run: try target("a run"), text: try AutomationMessage.checked(args.text ?? ""))
        case .automationIcon:
            let icon: RowIconRequest
            switch RowIconRequest.parse(request.args, command: name) {
            case .success(let request): icon = request
            case .failure(let rejection): throw AutomationError(rejection.message)
            }
            guard icon.marked != true else { throw AutomationError("a job's icon has no marked state") }
            self = .icon(try target("a job"), icon)
        case .automationFolder: self = .folder(try target("a job"), try AutomationJob.checked(folder: args.folder))
        case .automationReport:
            guard let hasFailed = args.failed else { throw AutomationError("\(name) requires success or error") }
            self = .report(run: try target("a run"), .init(failed: hasFailed, note: try AutomationMessage.checked(note: args.text ?? "")))
        default: throw AutomationError("\(name) is not about automations")
        }
    }

    public var request: ControlRequest {
        var args = AutomationArgs()
        let command: Command
        var target: String?
        switch self {
        case .list: command = .automationList
        case .status: command = .automationStatus
        case .secrets: command = .automationSecrets
        case .get(let job): (command, target) = (.automationGet, job)
        case .remove(let job): (command, target) = (.automationRemove, job)
        case .run(let job, let early): (command, target, args.early) = (.automationRun, job, early ? true : nil)
        case .cancel(let run, let force): (command, target, args.force) = (.automationCancel, run, force ? true : nil)
        case .log(let run, let limit): (command, target, args.limit) = (.automationLog, run, limit)
        case .runs(let job, let limit): (command, target, args.limit) = (.automationRuns, job, limit)
        case .session(let run): (command, target) = (.automationSession, run)
        case .removeSecret(let name): (command, target) = (.automationSecretRemove, name)
        case .setSecret(let name, let value, let description):
            (command, target, args.value, args.description) = (.automationSecretSet, name, value, description)
        case .add(let job, let replace): (command, args.job, args.replace) = (.automationAdd, job, replace ? true : nil)
        case .enable(let job, let isOn): (command, target, args.on) = (.automationEnable, job, isOn)
        case .preview(let schedule, let count): (command, args.schedule, args.limit) = (.automationPreview, schedule, count)
        case .set(let paused, let maxConcurrent, let logBudget):
            (command, args.paused, args.maxConcurrent, args.logBudget) = (.automationSet, paused, maxConcurrent, logBudget)
        case .message(let run, let text): (command, target, args.text) = (.automationMessage, run, text)
        case .report(let run, let report):
            (command, target, args.failed, args.text) = (.automationReport, run, report.failed, report.note.isEmpty ? nil : report.note)
        case .icon(let job, _): (command, target) = (.automationIcon, job)
        case .folder(let job, let folder): (command, target, args.folder) = (.automationFolder, job, folder)
        }
        var all: ControlArgs?
        if args != AutomationArgs() {
            all = ControlArgs()
            all?.automation = args
        }
        if case .icon(_, let icon) = self {
            all = ControlArgs(mode: icon.image == nil ? "clear" : "set")
            all?.iconData = icon.image?.base64EncodedString()
            all?.iconState = icon.marked.map { $0 ? "marked" : "normal" }
            all?.iconTheme = icon.dark.map { $0 ? "dark" : "light" }
        }
        return ControlRequest(cmd: command, target: target, args: all)
    }
}

extension ControlDispatcher {
    func dispatchAutomationCommand(_ request: ControlRequest) async -> ControlResponse {
        do {
            return await actions.perform(try AutomationCommand(request))
        } catch {
            return ControlResponse(ok: false, error: error.localizedDescription)
        }
    }
}

/// What only the app asks its background program, over the same socket as the control commands.
public struct AutomationAppRequest: Codable, Sendable {
    public enum Ask: String, Codable, Sendable {
        /// Everything, as soon as it differs from `revision`.
        case watch
        /// The user allowed `job`, as it is here, to read its secrets.
        case allow
        /// The messages up to `message` are in the chat.
        case posted
        /// End when nothing runs any more; a newer version takes over.
        case retire
    }

    public var app: Ask
    public var revision: Int?
    public var job: AutomationJob?
    public var message: Int?

    public init(_ ask: Ask, revision: Int? = nil, job: AutomationJob? = nil, message: Int? = nil) {
        app = ask
        self.revision = revision
        self.job = job
        self.message = message
    }
}

/// Everything the Automations view shows.
public struct AutomationSnapshot: Codable, Equatable, Sendable {
    /// Grows with each change while the background program runs.
    public var revision: Int
    /// The version of the app that the background program came with.
    public var version: String
    public var status: AutomationStatus
    public var jobs: [AutomationNode]
    /// Newest first.
    public var runs: [AutomationRun]
    public var secrets: [AutomationSecretNode]
    /// What is not in the chat yet, oldest first.
    public var messages: [AutomationMessage]

    public init(revision: Int, version: String, status: AutomationStatus, jobs: [AutomationNode], runs: [AutomationRun],
                secrets: [AutomationSecretNode], messages: [AutomationMessage]) {
        self.revision = revision
        self.version = version
        self.status = status
        self.jobs = jobs
        self.runs = runs
        self.secrets = secrets
        self.messages = messages
    }
}

/// What waits for the user, by the tab that shows it; the sidebar marks Automations while any of them does.
extension AutomationSnapshot {
    /// A job waits for the OK to read its secrets, or a run asks a question.
    public var jobsNeedUser: Bool { jobs.contains { $0.waitsForPermission || $0.activeRun?.asks != nil } }

    /// The secrets that jobs read and that have no value yet, by name.
    public var missingSecrets: [(name: String, jobs: [String])] {
        let known = Set(secrets.map(\.name))
        let wanted = jobs.flatMap { node in Set(node.job.secretEnv.values).map { (name: $0, job: node.id) } }.filter { !known.contains($0.name) }
        return Dictionary(grouping: wanted, by: \.name).map { ($0.key, $0.value.map(\.job).sorted()) }.sorted { $0.name < $1.name }
    }

    /// A secret that a job reads has no value, or its value cannot be read.
    public var secretsNeedUser: Bool { !missingSecrets.isEmpty || secrets.contains { $0.problem != nil && !$0.usedBy.isEmpty } }
}

/// The places and names that the app, its command line tool and the background program share.
public enum AutomationPlace {
    /// The variable with the id of the run in everything the run starts.
    public static let runVariable = "RYDLOUKA_RUN_ID"
    public static let jobVariable = "RYDLOUKA_JOB_ID"
    public static let program = "agterm-automations"

    public static func folder(inState state: URL) -> URL { state.appendingPathComponent("automations", isDirectory: true) }

    /// The file that exists once a job was added.
    public static func jobs(inState state: URL) -> URL { folder(inState: state).appendingPathComponent("jobs.json") }

    /// The zmx folder of the runs, where each has the name of its job. Its sockets need a short path, and the app's own folder beside it
    /// must not list them.
    public static func terminals(inState state: URL) -> String { ZmxSupport.socketDirectory(forStateDirectory: state.path) + "-jobs" }

    /// Beside the control socket, where the path is short enough.
    public static func socket(inState state: URL) -> String { state.appendingPathComponent("automations.sock").path }

    /// The background program's socket beside a control socket.
    public static func socket(besideControl socket: String) -> String {
        URL(fileURLWithPath: socket).deletingLastPathComponent().appendingPathComponent("automations.sock").path
    }
}

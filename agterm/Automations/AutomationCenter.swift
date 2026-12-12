import agtermCore
import ClaudeUsage
import Foundation
import Observation

/// The automations as the app sees them. A program in the background runs them, also while the app is closed; this follows what it does and
/// gives it the user's wishes.
@MainActor
@Observable
final class AutomationCenter {
    /// Nothing starts in the background until there is a job.
    enum State: Equatable { case idle, starting, running, failed(String) }

    private(set) var state = State.idle
    private(set) var snapshot: AutomationSnapshot?
    /// The opened session of each run, or of a job for a shell in its folder, so that a second click shows it and opens no other.
    @ObservationIgnored var sessions: [String: UUID] = [:]
    /// What happened to runs since the last look.
    @ObservationIgnored var onEvents: (([ControlEventDraft]) -> Void)?
    /// Puts messages of jobs in the chat; false leaves them for later.
    @ObservationIgnored var onMessages: (([AutomationMessage]) -> Bool)?

    let directory: URL
    @ObservationIgnored private let client: AutomationClient
    @ObservationIgnored private let program: any AutomationProgram
    @ObservationIgnored private let version: String
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var postedMessage = 0
    @ObservationIgnored private var askedToRetire = false
    /// How long a command waits for a program that just starts.
    @ObservationIgnored var patience = Duration.seconds(20)
    @ObservationIgnored var retry = Duration.milliseconds(250)

    init(directory: URL, program: (any AutomationProgram)? = nil,
         version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") {
        self.directory = directory
        self.program = program ?? AutomationPrograms.standard(state: directory)
        self.version = version
        client = AutomationClient(path: AutomationPlace.socket(inState: directory))
    }

    var nodes: [AutomationNode] { snapshot?.jobs ?? [] }
    func node(_ job: String) -> AutomationNode? { nodes.first { $0.id == job } }
    func runs(of job: String) -> [AutomationRun] { snapshot?.runs.filter { $0.job == job } ?? [] }
    /// A monitor always runs, so it is not counted.
    var runningCount: Int { nodes.count { $0.activeRun?.status == .running && $0.monitor == nil } }
    var needsApproval: Bool { program.needsApproval }
    /// Something waits for the user, and its tab shows it.
    var needsUser: Bool { snapshot.map { $0.jobsNeedUser || $0.secretsNeedUser } ?? false }

    // MARK: - Following the program

    /// At the start of the app: a user without jobs has no program in the background.
    func startIfNeeded() {
        if FileManager.default.fileExists(atPath: AutomationPlace.jobs(inState: directory).path) { start() }
    }

    func start() {
        guard loop == nil else { return }
        state = .starting
        loop = Task { [weak self, client] in
            // looks in a row that found nothing
            var misses = 0
            while !Task.isCancelled {
                let revision = misses == 0 ? self?.snapshot?.revision : nil
                let result = await Background.run(.utility) { Result { try client.watch(after: revision) } }
                guard let self, !Task.isCancelled else { return }
                if case .success(let new) = result {
                    misses = 0
                    take(new)
                } else {
                    await launch(misses)
                    misses += 1
                    try? await Task.sleep(for: min(.seconds(5), retry * misses))
                }
            }
        }
    }

    /// The program of an installed app goes on.
    func stop() {
        loop?.cancel()
        loop = nil
    }

    private func launch(_ misses: Int) async {
        do {
            // after some ten seconds without an answer
            if misses == 8 { try await program.startAgain() } else { try program.start() }
            if misses > 12 { throw AutomationError("the background program of the automations does not answer; its log is in \(AutomationPlace.folder(inState: directory).path)") }
            if case .failed = state {} else { state = .starting }
        } catch {
            state = .failed(AutomationText.capitalized(error.localizedDescription))
        }
    }

    func take(_ new: AutomationSnapshot) {
        state = .running
        let old = snapshot
        guard new != old else { return }
        snapshot = new
        if let old { onEvents?(Self.events(from: old, to: new)) }
        post(new.messages)
        // the app was updated while the program ran; launchd, or this app, starts the new one
        if new.version != version, !askedToRetire {
            askedToRetire = true
            tell(AutomationAppRequest(.retire))
        }
    }

    private func post(_ messages: [AutomationMessage]) {
        let new = messages.filter { $0.id > postedMessage }
        guard let last = messages.last, !new.isEmpty, onMessages?(new) == true else { return }
        postedMessage = last.id
        tell(AutomationAppRequest(.posted, message: last.id))
    }

    private func tell(_ request: AutomationAppRequest) {
        let client = client
        Task { _ = await Background.run(.utility) { try? client.send(request) } }
    }

    /// The runs that began, ended or were skipped between two looks, oldest first.
    static func events(from old: AutomationSnapshot, to new: AutomationSnapshot) -> [ControlEventDraft] {
        let before = Dictionary(old.runs.map { ($0.id, $0.status) }) { first, _ in first }
        return new.runs.reversed().filter { $0.status != .queued && before[$0.id] != $0.status }.map { run in
            let code = run.exitCode.map { "exit code \($0)" }
            var payload = ControlEventPayload(name: run.job, state: run.status.rawValue,
                                              reason: run.hasFailed || run.status == .skipped ? AutomationText.note(run) ?? run.message ?? code : nil)
            payload.run = run.id
            return ControlEventDraft(kind: .automation, session: nil, payload: payload)
        }
    }

    // MARK: - The user's wishes

    func perform(_ command: AutomationCommand) async -> ControlResponse {
        if loop == nil, let empty = Self.empty(command, folder: directory) { return Self.answer(empty) }
        return await send { try $0.send(command.request) }
    }

    /// The user allowed the job, as it is here, to read its secrets.
    func allow(_ job: AutomationJob) async -> ControlResponse {
        await send { try $0.send(AutomationAppRequest(.allow, job: job)) }
    }

    private func send(_ call: @escaping @Sendable (AutomationClient) throws -> ControlResponse) async -> ControlResponse {
        start()
        let client = client
        let end = ContinuousClock.now + patience
        while true {
            let result = await Background.run(.userInitiated) { Result { try call(client) } }
            switch result {
            case .success(let response): return response
            case .failure(AutomationClient.Failure.notRunning) where ContinuousClock.now < end:
                if case .failed(let why) = state { return ControlResponse(ok: false, error: why) }
                try? await Task.sleep(for: retry)
            case .failure: return ControlResponse(ok: false, error: "the background program of the automations does not answer")
            }
        }
    }

    /// What a question gets while there are no jobs: asking must not start a program in the background.
    static func empty(_ command: AutomationCommand, folder: URL) -> AutomationReply? {
        switch command {
        case .list: AutomationReply(jobs: [])
        case .runs: AutomationReply(runs: [])
        case .secrets: AutomationReply(secrets: [])
        case .status: AutomationReply(status: AutomationStatus(jobs: 0, running: 0, queued: 0, paused: false, maxConcurrent: 2, logBudget: 1024, logBytes: 0,
                                                               folder: AutomationPlace.folder(inState: folder).path))
        default: nil
        }
    }

    private static func answer(_ reply: AutomationReply) -> ControlResponse {
        var result = ControlResult()
        result.automation = reply
        return ControlResponse(ok: true, result: result)
    }

    // MARK: - Terminals

    /// Whether the run has a terminal of its own: the live one while it runs, the conversation of its agent afterwards.
    func hasSession(_ run: AutomationRun) -> Bool {
        guard node(run.job) != nil else { return false }
        return run.status.isFinished ? run.session != nil : run.terminal != nil
    }

    /// What a terminal is opened for. `target` is a run, or a job: then the run that works now, else the last one with a terminal of its own.
    func terminal(_ target: String) throws -> (job: AutomationJob, run: AutomationRun?) {
        if let run = snapshot?.runs.first(where: { $0.id == target }) {
            guard let job = node(run.job)?.job else { throw AutomationError("the automation \(run.job) is gone, so there is no terminal to open") }
            return (job, hasSession(run) ? run : nil)
        }
        guard let node = node(target) else { throw AutomationError("there is no run or automation \(target)") }
        return (node.job, (node.activeRun.map { [$0] } ?? runs(of: target)).first(where: hasSession))
    }

    /// The command of a session that shows the run. `claude` builds the command of a resumed Claude Code session.
    func sessionCommand(_ run: AutomationRun, of job: AutomationJob, zmx: String, shell: String,
                        claude: ((String, String, String) -> String)? = nil) -> String {
        if let terminal = run.terminal {
            // the last words are for a run that ended meanwhile: without a command zmx would open an empty shell
            return CommandRestore.shellQuotedLine(["/usr/bin/env", "-u", "ZMX_SESSION", "ZMX_DIR=" + AutomationPlace.terminals(inState: directory),
                                                   zmx, "attach", terminal, "/bin/sh", "-c", "echo 'This run is over.'; sleep 5"])
        }
        let resume = ScheduledAgent.resume(run.session ?? "", configuration: job.env["CLAUDE_CONFIG_DIR"])
        return claude?(resume, job.dir, shell) ?? ClaudeConfiguration.terminalCommand(resume, in: job.dir, shell: shell)
    }
}

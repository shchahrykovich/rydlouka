import ClaudeUsage
import Darwin
import Foundation
import agtermCore

/// How a run ended, before the engine looks at why.
struct RunEnd: Equatable {
    var code: Int32?
    var message: String?
}

extension AutomationEngine {
    /// With the lock held.
    func start(_ id: String, isMonitor: Bool) {
        guard let index = runs.firstIndex(where: { $0.id == id }), let job = slots[runs[index].job]?.job else { return }
        runs[index].status = .running
        runs[index].startedAt = Date().timeIntervalSince1970
        runs[index].log = files.log(of: runs[index]).path
        active[id] = Active(deadline: isMonitor ? nil : ProcessInfo.processInfo.systemUptime + Double(job.timeout), isMonitor: isMonitor)
        saveRuns()
        changed()
        let run = runs[index]
        thread("run.\(id)") { [self] in execute(run, job) }
    }

    private func update(_ id: String, _ change: (inout AutomationRun) -> Void) {
        locked {
            guard let index = runs.firstIndex(where: { $0.id == id }) else { return }
            change(&runs[index])
            saveRuns()
            changed()
        }
    }

    private func execute(_ run: AutomationRun, _ job: AutomationJob) {
        let file = files.log(of: run)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let output = open(file.path, O_CREAT | O_WRONLY | O_APPEND | O_CLOEXEC, 0o600)
        guard output >= 0 else { return finish(run.id, RunEnd(message: "cannot write \(file.path): \(String(cString: strerror(errno)))")) }
        let log = RunLog(output)
        defer { close(output) }
        let values: [(variable: String, name: String, value: Data)]
        do {
            guard (try? FileManager.default.contentsOfDirectory(atPath: job.dir)) != nil else {
                throw AutomationError("the folder \(job.dir) is not there or cannot be read")
            }
            values = try secretValues(of: job)
        } catch {
            return finish(run.id, RunEnd(message: error.localizedDescription))
        }
        let path = setup.environment.path
        var variables = [AutomationPlace.runVariable: run.id, AutomationPlace.jobVariable: job.id, "AGTERM_STATE_DIR": setup.state.path]
        variables.merge(job.env) { $1 }
        variables.merge(values.map { ($0.variable, String(decoding: $0.value, as: UTF8.self)) }) { $1 }
        let environment = setup.environment.environment(path: path, variables)
        log.note("\(run.id) started \(AutomationText.stamp()) in \(job.dir)")

        var end: RunEnd?
        if job.kind == .claude, let zmx = setup.zmx, RunProgram.find("claude", in: path) != nil {
            let terminal = RunTerminal(zmx: zmx, folder: AutomationPlace.terminals(inState: setup.state), name: job.id, files: file.deletingPathExtension())
            end = runInTerminal(run, job, terminal, environment, log)
        }
        let result = end ?? runWithoutTerminal(run, job, path, environment, log)
        hide(values.map { ($0.name, $0.value) }, in: file)
        finish(run.id, result)
    }

    private func agent(_ job: AutomationJob) -> ScheduledAgent? {
        ScheduledAgent.Program(rawValue: job.kind.rawValue).map {
            ScheduledAgent(program: $0, job: job.id, prompt: job.prompt ?? "", model: job.model, permissionMode: job.permissionMode,
                           arguments: job.args, cli: setup.cli)
        }
    }

    private func runWithoutTerminal(_ run: AutomationRun, _ job: AutomationJob, _ path: String, _ environment: [String: String], _ log: RunLog) -> RunEnd {
        let agent = agent(job)
        let session = agent?.newSession()
        let arguments = agent?.printing(session: session) ?? [setup.environment.shell, "-c", job.command ?? ""]
        let pid: Int32
        do {
            pid = try RunProgram.start(arguments, path: path, folder: job.dir, environment: environment, output: log.output)
        } catch {
            return RunEnd(message: error.localizedDescription)
        }
        let processes = RunProcesses(root: pid)
        attach(processes, to: run.id) { $0.session = session }
        let ended = DispatchSemaphore(value: 0)
        thread("look.\(run.id)") {
            repeat { processes.look() } while ended.wait(timeout: .now() + 1) == .timedOut
        }
        let (code, signal) = RunProgram.wait(pid)
        ended.signal()
        sweep(processes, log)
        return RunEnd(code: code, message: signal.map { "ended by signal \($0)" })
    }

    /// nil when Claude Code did not begin its work there, so that the run goes on without a terminal.
    private func runInTerminal(_ run: AutomationRun, _ job: AutomationJob, _ terminal: RunTerminal, _ environment: [String: String],
                               _ log: RunLog) -> RunEnd? {
        guard let agent = agent(job) else { return nil }
        let session = agent.newSession()
        guard let pid = terminal.start(agent.inTerminal(session: session), in: job.dir, environment: environment) else {
            log.note("no terminal could be opened, so Claude Code runs without one")
            return nil
        }
        let processes = RunProcesses(root: pid)
        attach(processes, to: run.id) { ($0.session, $0.terminal) = (session, terminal.name) }
        let end = follow(run, terminal, processes, log)
        let screen = terminal.screen
        terminal.close()
        terminal.forget()
        log.text(screen + "\n")
        sweep(processes, log)
        if end == nil {
            log.note("Claude Code did not begin its work in a terminal. A question can wait there, such as whether to trust this folder: "
                + "open the folder once in Claude Code and answer it. This run goes on without a terminal")
        }
        update(run.id) { ($0.terminal, $0.asks) = (nil, nil) }
        return end
    }

    private func follow(_ run: AutomationRun, _ terminal: RunTerminal, _ processes: RunProcesses, _ log: RunLog) -> RunEnd? {
        let begin = ProcessInfo.processInfo.systemUptime
        var doneAt = begin
        var last = ScheduledAgentEvents("").turn
        var isOpen = false
        while true {
            usleep(isOpen ? 2_000_000 : 300_000)
            processes.look()
            let progress = terminal.progress
            let isStopped = locked { active[run.id].map { $0.stop != nil } ?? true }
            if progress.turn != last {
                last = progress.turn
                doneAt = ProcessInfo.processInfo.systemUptime
                report(last, of: run, log)
            }
            let counts = progress.hasStarted || isStopped
            switch terminal.state(of: processes) {
            case .ended(let code): return counts ? RunEnd(code: last == .done ? 0 : code) : nil
            case .gone: return counts ? RunEnd(message: "its terminal was closed") : nil
            case .running: break
            }
            if !counts, ProcessInfo.processInfo.systemUptime - begin > setup.startGrace { return nil }
            guard last == .done else { continue }
            // the user can have the terminal open and type; but a session of the app stays open while nobody looks at it
            isOpen = ProcessInfo.processInfo.systemUptime - doneAt < setup.typingGrace && terminal.isOpen
            if !isOpen { return RunEnd(code: 0) }
        }
    }

    private func report(_ turn: ScheduledAgentEvents.Turn, of run: AutomationRun, _ log: RunLog) {
        var asks: String?
        switch turn {
        case .asks(let what):
            asks = what.isEmpty ? "a permission" : what
            log.note("waits for your permission: \(what)")
        case .waits(let tasks): log.note("a turn ended, \(AutomationText.count(tasks.count, "background task")) still at work: \(tasks.joined(separator: ", "))")
        case .working, .done: break
        }
        locked {
            guard let index = runs.firstIndex(where: { $0.id == run.id }), runs[index].asks != asks else { return }
            runs[index].asks = asks
            // once for each run: the user knows then, and the list of jobs shows the rest
            if let asks, !messages.contains(where: { $0.run == run.id }), !told.contains(run.id) {
                told.insert(run.id)
                try? tell(run.job, run: run.id, "I wait for your permission: \(asks). Click Open Terminal in Automations to answer.")
            }
            saveRuns()
            changed()
        }
    }

    private func attach(_ processes: RunProcesses, to id: String, _ change: (inout AutomationRun) -> Void) {
        locked { active[id]?.processes = processes }
        update(id) {
            $0.pid = processes.root
            change(&$0)
        }
    }

    private func sweep(_ processes: RunProcesses, _ log: RunLog) {
        let left = processes.sweep(grace: setup.stopGrace)
        if !left.isEmpty { log.note("stopped what still ran at the end: \(left.joined(separator: ", "))") }
    }

    /// A log longer than this keeps its secrets; `automation.log` hides them in what it shows.
    private static let longestCleaned = 64 * 1024 * 1024

    private func hide(_ secrets: [(name: String, value: Data)], in file: URL) {
        guard !secrets.isEmpty, AutomationFiles.size(file.path) <= Self.longestCleaned, let text = try? Data(contentsOf: file) else { return }
        let clean = AutomationSecret.hide(secrets, in: text)
        guard clean != text else { return }
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: clean)
        } catch {
            AutomationLog.write("the secrets in \(file.path) could not be hidden: \(error)")
        }
    }

    // MARK: - The end of a run

    private func finish(_ id: String, _ end: RunEnd) {
        locked {
            // a shutdown has written the end already
            guard !isStopping, let index = runs.firstIndex(where: { $0.id == id }) else { return }
            let stop = active.removeValue(forKey: id)?.stop?.status
            runs[index].endedAt = Date().timeIntervalSince1970
            runs[index].exitCode = end.code
            runs[index].status = stop ?? (end.code == 0 ? .succeeded : .failed)
            if stop == nil { runs[index].message = end.message }
            let run = runs[index]
            var notes = ["ended \(AutomationText.stamp()): \(AutomationText.result(run))"]
            if slots[run.job] == nil { forgetRuns(of: run.job) }
            tellFailure(run)
            notes += [afterMonitor(run), afterRandom(run)].compactMap { $0 }
            removeIfDone(run)
            if let path = run.log, let file = FileHandle(forWritingAtPath: path) {
                _ = try? file.seekToEnd()
                try? file.write(contentsOf: Data(notes.map { "# \($0)\n" }.joined().utf8))
                try? file.close()
                if let index = runs.firstIndex(where: { $0.id == id }) { runs[index].logBytes = AutomationFiles.size(path) }
            }
            told.remove(id)
            said[id] = nil
            prune()
            saveRuns()
            changed()
        }
    }

    /// The first failure after a good run is news; the next ones are not. A monitor says itself when it gives up.
    private func tellFailure(_ run: AutomationRun) {
        guard run.hasFailed, let slot = slots[run.job], !slot.schedule.isAlways, !messages.contains(where: { $0.run == run.id }), !told.contains(run.id)
        else { return }
        let before = runs.last { $0.job == run.job && $0.id != run.id && $0.status.isFinished && $0.status != .skipped && $0.status != .canceled }
        guard before?.hasFailed != true else { return }
        try? tell(run.job, run: run.id, "My run of \(AutomationText.clock(run.at)) did not work out. \(AutomationText.result(run)). Ask me about it: @\(run.job) …")
    }

    /// Starts a monitor again, or not. Returns a line for the log.
    private func afterMonitor(_ run: AutomationRun) -> String? {
        guard let slot = slots[run.job], slot.schedule.isAlways else { return nil }
        guard slot.job.enabled else {
            slots[run.job]?.next = nil
            slots[run.job]?.restartsNow = false
            return nil
        }
        if slot.restartsNow {
            slots[run.job] = Slot(job: slot.job, schedule: slot.schedule, next: Date())
            return "starts again now, because the job was changed or turned on"
        }
        switch (slot.job.restart ?? AutomationRestart()).next(after: run, restarts: slot.restarts) {
        case .restart(let wait, let inARow):
            slots[run.job] = Slot(job: slot.job, schedule: slot.schedule, next: Date().addingTimeInterval(Double(wait)), restarts: inARow)
            return "starts again in \(wait) s, restart \(inARow) in a row"
        case .stop(let why, let gaveUp):
            slots[run.job]?.next = nil
            slots[run.job]?.stopped = why
            if gaveUp {
                try? tell(run.job, run: run.id, "I stopped: \(why). My last run: \(AutomationText.result(run)). Start me again with Run Now when the cause is fixed.")
            }
            return "does not start again: \(why)"
        }
    }

    private func afterRandom(_ run: AutomationRun) -> String? {
        guard let slot = slots[run.job], slot.schedule.isRandom, slot.next == nil, chooseRandomTimes(Date()), let next = slots[run.job]?.next else { return nil }
        try? saveJobs()
        return "the next run is at \(AutomationText.when(next)), a random time"
    }

    /// A job that runs once goes after its run; the run stays. A change since then gave the job a new time.
    private func removeIfDone(_ run: AutomationRun) {
        guard let slot = slots[run.job], slot.schedule.isOnce, !slot.job.enabled, run.trigger != .manual, (slot.job.updatedAt ?? 0) <= run.queuedAt else { return }
        slots[run.job] = nil
        guard (try? saveJobs()) != nil else {
            slots[run.job] = slot
            return
        }
        if grants.removeValue(forKey: run.job) != nil { try? saveSecrets() }
    }

    func forgetRuns(of job: String) {
        runs.removeAll { $0.job == job && $0.status.isFinished }
        if !runs.contains(where: { $0.job == job }) { try? FileManager.default.removeItem(at: files.logs(of: job)) }
    }

    /// Takes the oldest runs away until the logs fit. The newest run of each job stays.
    func prune() {
        let budget = settings.logBudget * 1_000_000
        var bytes = runs.reduce(0) { $0 + ($1.logBytes ?? 0) }
        guard bytes > budget || runs.count > Self.maxRuns else { return }
        var kept: Set<String> = []
        for job in slots.keys { kept.formUnion(runs.last { $0.job == job && $0.status.isFinished }.map { [$0.id] } ?? []) }
        var gone: Set<String> = []
        for run in runs where bytes > budget || runs.count - gone.count > Self.maxRuns {
            guard run.status.isFinished, !kept.contains(run.id) else { continue }
            gone.insert(run.id)
            bytes -= run.logBytes ?? 0
            if let log = run.log { try? FileManager.default.removeItem(atPath: log) }
        }
        runs.removeAll { gone.contains($0.id) }
    }
}

/// The log of a run, which its program writes too.
final class RunLog: Sendable {
    let output: Int32

    init(_ output: Int32) { self.output = output }

    func note(_ line: String) { text("# \(line)\n") }

    func text(_ text: String) {
        var rest = Data(text.utf8)[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { write(output, $0.baseAddress, $0.count) }
            guard count > 0 else { return }
            rest = rest.dropFirst(count)
        }
    }
}

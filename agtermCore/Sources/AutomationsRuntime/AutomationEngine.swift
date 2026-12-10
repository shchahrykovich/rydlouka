import Darwin
import Foundation
import agtermCore

/// The scheduler. One lock holds all state. Its thread sleeps until the next due time, a time limit or a change, and each run has a thread
/// of its own that waits for the program:
///
///     scheduler ── due job ──► queue ── free place ──► run thread ── starts ──► process group
///         ▲                                               │ waits
///         └────────── wakes: a job was saved, a run ended ┘
final class AutomationEngine: @unchecked Sendable {
    struct Setup: Sendable {
        var state: URL
        var version: String
        var environment: RunEnvironment
        var secrets: any SecretValues
        /// The zmx program; nil runs Claude Code without a terminal.
        var zmx: String?
        /// How the jobs call the app's command line tool.
        var cli: String
        /// How long Claude Code may take to begin its work in a terminal.
        var startGrace: TimeInterval = 90
        /// How long the user of an open terminal can stay silent after Claude is done.
        var typingGrace: TimeInterval = 120
        /// From SIGTERM to SIGKILL.
        var stopGrace: TimeInterval = 10
    }

    struct Slot {
        var job: AutomationJob
        var schedule: AutomationSchedule
        /// Of a monitor: when it starts (again), nil while it runs or is stopped. Of a random job: the chosen time, nil while its run runs.
        var next: Date?
        /// A monitor's restarts in a row.
        var restarts = 0
        /// Why a monitor does not start again by itself.
        var stopped: String?
        /// The monitor was saved or turned on during its run: it starts again when that ends, whatever its restart rule says.
        var restartsNow = false
    }

    struct Active {
        var processes: RunProcesses?
        /// In system uptime, which stands still while the Mac sleeps; nil for a monitor.
        var deadline: TimeInterval?
        var isMonitor: Bool
        /// Why it is being stopped, and when it got SIGTERM.
        var stop: (status: AutomationRun.Status, sent: TimeInterval?)?
        var isKilled = false
    }

    /// A time older than this when the scheduler sees it was missed.
    static let late: TimeInterval = 90
    /// A woken Mac or a changed clock is noticed within this time.
    static let longestSleep: TimeInterval = 60
    static let maxRuns = 5000

    let setup: Setup
    let files: AutomationFiles
    /// Guards everything below, and is signaled on every change.
    let condition = NSCondition()

    var slots: [String: Slot] = [:]
    /// Oldest first.
    var runs: [AutomationRun] = []
    var nextRun = 1
    var queue: [String] = []
    var active: [String: Active] = [:]
    var settings: AutomationFiles.Settings
    var secrets: [String: AutomationFiles.Secrets.Secret] = [:]
    var grants: [String: AutomationFiles.Secrets.Grant] = [:]
    /// Why a secret cannot be read, by name.
    var problems: [String: String] = [:]
    var messages: [AutomationMessage] = []
    var nextMessage = 1
    /// How many messages each unfinished run sent, and the runs the user was told about.
    var said: [String: Int] = [:]
    var told: Set<String> = []
    /// Begins high, so that the app sees a new one after a restart.
    var revision = Int(Date().timeIntervalSince1970)
    var isStopping = false
    /// The program ends when nothing runs any more but monitors.
    var isRetiring = false

    init(_ setup: Setup) throws {
        self.setup = setup
        files = AutomationFiles(folder: AutomationPlace.folder(inState: setup.state))
        try FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        settings = AutomationFiles.load(files.settings, or: .init())
        if (try? settings.validate()) == nil { settings = .init() }
        let jobs = AutomationFiles.load(files.jobs, or: AutomationFiles.Jobs())
        let saved = AutomationFiles.load(files.runs, or: AutomationFiles.Runs())
        let secrets = AutomationFiles.load(files.secrets, or: AutomationFiles.Secrets())
        let messages = AutomationFiles.load(files.messages, or: AutomationFiles.Messages())
        (runs, nextRun) = (saved.runs, saved.next)
        (self.messages, nextMessage) = (messages.messages, messages.next)
        self.secrets = Dictionary(secrets.secrets.map { ($0.name, $0) }) { $1 }
        grants = Dictionary(secrets.grants.map { ($0.job, $0) }) { $1 }
        loseUnfinishedRuns()
        let now = Date()
        for job in jobs.jobs {
            guard let schedule = try? job.validated() else {
                AutomationLog.write("the job \(job.id) is not valid and was left out")
                continue
            }
            let lastDue = [runs.filter { $0.job == job.id }.compactMap(\.due).max(), settings.resumedAt.map(Date.init(timeIntervalSince1970:))]
                .compactMap { $0 }.max()
            let next = schedule.isRandom ? jobs.chosen[job.id].map(Date.init(timeIntervalSince1970:))
                : AutomationTimes.atStart(job, schedule, lastDue: lastDue, now: now)
            slots[job.id] = Slot(job: job, schedule: schedule, next: next)
        }
        checkSecrets()
        prune()
        saveRuns()
    }

    /// The processes of runs that were going on when the program ended are not ours any more.
    private func loseUnfinishedRuns() {
        var orphans: [(pid: Int32, started: Date)] = []
        for index in runs.indices where !runs[index].status.isFinished {
            if let pid = runs[index].pid, let started = runs[index].started { orphans.append((pid, started)) }
            runs[index].status = .failed
            runs[index].endedAt = Date().timeIntervalSince1970
            runs[index].message = "the scheduler stopped during this run"
            (runs[index].terminal, runs[index].asks) = (nil, nil)
        }
        guard !orphans.isEmpty else { return }
        let (lost, grace) = (orphans, setup.stopGrace)
        thread("orphans") { RunProcesses.stopOrphans(lost, grace: grace) }
    }

    func thread(_ name: String, _ body: @escaping @Sendable () -> Void) {
        let thread = Thread(block: body)
        thread.name = "automations." + name
        thread.start()
    }

    func locked<Value>(_ body: () throws -> Value) rethrows -> Value {
        condition.lock()
        defer { condition.unlock() }
        return try body()
    }

    /// After every change, with the lock held: wakes the scheduler and whoever waits for news.
    func changed() {
        revision += 1
        condition.broadcast()
    }

    // MARK: - Scheduler

    /// The body of the scheduler's thread; returns when the program must end.
    func schedule() {
        locked {
            while !isStopping {
                let wait = tick(now: Date())
                if isRetiring, queue.isEmpty, active.values.allSatisfy(\.isMonitor) { return }
                condition.wait(until: Date().addingTimeInterval(wait))
            }
        }
    }

    /// Queues due jobs, starts queued runs and stops late ones. Returns how long to sleep.
    private func tick(now: Date) -> TimeInterval {
        if !isRetiring { queueDueJobs(now) }
        startQueuedRuns()
        var wait = Self.longestSleep
        let uptime = ProcessInfo.processInfo.systemUptime
        for id in active.keys {
            if let left = enforceLimits(id, uptime) { wait = min(wait, left) }
        }
        let next = slots.values.filter { $0.job.enabled && !(settings.paused && $0.schedule.isAlways) }.compactMap(\.next).min()
        if let next, !isRetiring { wait = min(wait, next.timeIntervalSince(Date())) }
        return max(wait, 0.005)
    }

    private func queueDueJobs(_ now: Date) {
        var jobsChanged = false
        for (id, slot) in slots.sorted(by: { $0.key < $1.key }) {
            guard slot.job.enabled, let due = slot.next, due <= now else { continue }
            if slot.schedule.isAlways {
                // its start waits for the end of a pause
                guard !settings.paused else { continue }
                slots[id]?.next = nil
                if isBusy(id) {
                    slots[id]?.restartsNow = true
                } else {
                    enqueue(id, slot.restarts > 0 ? .restart : .schedule, due: nil)
                }
                continue
            }
            let isLate = now.timeIntervalSince(due) > Self.late
            slots[id]?.next = slot.schedule.next(after: now)
            if slot.schedule.isOnce { slots[id]?.job.enabled = false }
            jobsChanged = jobsChanged || slot.schedule.isOnce || slot.schedule.isRandom
            if settings.paused || isLate && !slot.job.catchUp {
                AutomationLog.write("\(id) missed \(AutomationText.when(due)), \(settings.paused ? "the jobs are paused" : "it does not catch up")")
                // a date in the past would never run and never go away
                if slot.schedule.isOnce { slots[id] = nil }
                continue
            }
            enqueue(id, isLate ? .catchUp : .schedule, due: due)
        }
        if chooseRandomTimes(now) || jobsChanged {
            try? saveJobs()
            changed()
        }
    }

    /// Gives each random job without a next time one, unless its run is not over. Returns whether a time was chosen.
    @discardableResult
    func chooseRandomTimes(_ now: Date) -> Bool {
        var hasChosen = false
        for (id, slot) in slots where slot.job.enabled && slot.next == nil {
            guard case .random(let times) = slot.schedule else { continue }
            slots[id]?.next = AutomationTimes.random(slot.job, times, runs: runs, now: now, roll: Double.random(in: 0 ..< 1))
            hasChosen = hasChosen || slots[id]?.next != nil
        }
        return hasChosen
    }

    /// A monitor runs all the time, so it takes none of the places.
    private func startQueuedRuns() {
        for id in queue {
            let isMonitor = slots[AutomationRun.job(ofRun: id)]?.schedule.isAlways == true
            guard isMonitor || active.values.filter({ !$0.isMonitor }).count < settings.maxConcurrent else { continue }
            queue.removeAll { $0 == id }
            start(id, isMonitor: isMonitor)
        }
    }

    /// Stops a run that is over its time or was canceled. Returns when to look again.
    private func enforceLimits(_ id: String, _ now: TimeInterval) -> TimeInterval? {
        guard var run = active[id] else { return nil }
        defer { active[id] = run }
        if run.stop == nil, let deadline = run.deadline {
            guard now >= deadline else { return deadline - now }
            run.stop = (.timedOut, nil)
        }
        guard let stop = run.stop, let processes = run.processes, !run.isKilled else { return nil }
        guard let sent = stop.sent else {
            processes.signal(SIGTERM)
            run.stop?.sent = now
            return setup.stopGrace
        }
        let left = sent + setup.stopGrace - now
        guard left <= 0 else { return left }
        processes.signal(SIGKILL)
        run.isKilled = true
        return nil
    }

    func isBusy(_ job: String) -> Bool { unfinished(job) != nil }

    func unfinished(_ job: String) -> AutomationRun? { runs.last { $0.job == job && !$0.status.isFinished } }

    /// A new run, which is skipped when the job has one already.
    @discardableResult
    func enqueue(_ job: String, _ trigger: AutomationRun.Trigger, due: Date?) -> AutomationRun {
        var run = AutomationRun(id: "\(job).\(nextRun)", job: job, trigger: trigger, dueAt: due?.timeIntervalSince1970,
                                queuedAt: Date().timeIntervalSince1970)
        nextRun += 1
        if let busy = unfinished(job) {
            run.status = .skipped
            run.endedAt = run.queuedAt
            run.message = "\(busy.id) is not over"
            // the time of an early run that did not start stays in the schedule
            if trigger == .early { run.dueAt = nil }
        } else {
            queue.append(run.id)
        }
        runs.append(run)
        prune()
        saveRuns()
        changed()
        return run
    }

    /// Stops the program: every run ends as canceled.
    func shutdown() {
        locked {
            isStopping = true
            for index in runs.indices where !runs[index].status.isFinished {
                active[runs[index].id]?.processes?.signal(SIGTERM)
                runs[index].status = .canceled
                runs[index].endedAt = Date().timeIntervalSince1970
                runs[index].message = "the scheduler stopped"
                (runs[index].terminal, runs[index].asks) = (nil, nil)
            }
            active = [:]
            queue = []
            saveRuns()
            changed()
        }
    }

    // MARK: - Files

    func saveJobs() throws {
        let chosen = slots.filter { $0.value.schedule.isRandom }.compactMapValues { $0.next?.timeIntervalSince1970 }
        try AutomationFiles.save(AutomationFiles.Jobs(jobs: slots.values.map(\.job).sorted { $0.id < $1.id }, chosen: chosen), to: files.jobs)
    }

    func saveRuns() {
        do { try AutomationFiles.save(AutomationFiles.Runs(next: nextRun, runs: runs), to: files.runs) } catch {
            AutomationLog.write(error.localizedDescription)
        }
    }

    func saveSecrets() throws {
        try AutomationFiles.save(AutomationFiles.Secrets(secrets: secrets.values.sorted { $0.name < $1.name }, grants: grants.values.sorted { $0.job < $1.job }),
                                 to: files.secrets)
    }

    func saveMessages() throws { try AutomationFiles.save(AutomationFiles.Messages(next: nextMessage, messages: messages), to: files.messages) }

    /// Puts a message for the user in the box that the app empties into the common chat.
    func tell(_ job: String, run: String? = nil, _ text: String) throws {
        let before = (messages, nextMessage)
        messages = (messages + [AutomationMessage(id: nextMessage, job: job, run: run, at: Date().timeIntervalSince1970, text: text)])
            .suffix(AutomationMessage.maxKept)
        nextMessage += 1
        do { try saveMessages() } catch {
            (messages, nextMessage) = before
            throw error
        }
    }
}

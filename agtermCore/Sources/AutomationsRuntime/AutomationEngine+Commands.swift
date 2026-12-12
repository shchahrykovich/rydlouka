import Darwin
import Foundation
import agtermCore

/// What the control commands and the app ask for.
extension AutomationEngine {
    func perform(_ command: AutomationCommand) -> ControlResponse {
        do {
            var result = ControlResult()
            result.automation = try reply(command)
            return ControlResponse(ok: true, result: result)
        } catch {
            return ControlResponse(ok: false, error: error.localizedDescription)
        }
    }

    private func reply(_ command: AutomationCommand) throws -> AutomationReply {
        switch command {
        case .list: return locked { AutomationReply(jobs: nodes, status: status) }
        case .status: return locked { AutomationReply(status: status) }
        case .get(let id): return try locked { AutomationReply(jobs: [node(try slot(id))]) }
        case .add(let job, let replace): return try add(job, replace: replace)
        case .remove(let id): return try remove(id)
        case .enable(let id, let isOn): return try enable(id, isOn)
        case .run(let id, let early): return try locked { AutomationReply(runs: [try run(id, early: early)]) }
        case .cancel(let id, let force): return try locked { AutomationReply(runs: [try cancel(id, force: force)]) }
        case .runs(let job, let limit):
            return locked { AutomationReply(runs: Array(runs.reversed().lazy.filter { job == nil || $0.job == job }.prefix(limit))) }
        case .log(let id, let limit): return try log(of: id, limit: limit)
        case .preview(let text, let count): return try preview(text, count: count)
        case .set(let paused, let maxConcurrent, let logBudget): return try set(paused: paused, maxConcurrent: maxConcurrent, logBudget: logBudget)
        case .secrets: return listSecrets()
        case .setSecret(let name, let value, let description): return try setSecret(name, value: value, description: description)
        case .removeSecret(let name): return try removeSecret(name)
        case .message(let id, let text): return try message(text, from: id)
        case .report(let id, let report): return try self.report(report, of: id)
        case .session: throw AutomationError("a session opens in the app, which is not running")
        case .icon(let id, let request): return try icon(of: id, request)
        case .folder(let id, let folder): return try put(id, in: folder)
        }
    }

    // MARK: - Views, with the lock held

    private func slot(_ id: String) throws -> Slot {
        guard let slot = slots[id] else { throw AutomationError("there is no automation \(id)") }
        return slot
    }

    private var nodes: [AutomationNode] { slots.keys.sorted().compactMap { slots[$0] }.map(node) }

    private func isAllowed(_ job: AutomationJob) -> Bool { grants[job.id]?.scope == job.secretScope }

    private func node(_ slot: Slot) -> AutomationNode {
        let job = slot.job
        let running = unfinished(job.id)
        var node = AutomationNode(job: job, words: slot.schedule.words, nextRun: job.enabled ? slot.next?.timeIntervalSince1970 : nil, activeRun: running,
                                  lastRun: runs.last { $0.job == job.id && $0.status.isFinished },
                                  secretsAllowed: job.secretEnv.isEmpty ? nil : isAllowed(job))
        if slot.schedule.isAlways {
            node.words += ", " + (job.restart ?? AutomationRestart()).words
            let state: AutomationNode.Monitor.State = running != nil ? .running : !job.enabled ? .off : slot.next != nil ? .waiting : .stopped
            node.monitor = .init(state: state, restarts: slot.restarts, message: state == .stopped ? slot.stopped ?? "it does not start again by itself" : nil)
        }
        return node
    }

    private var status: AutomationStatus {
        let next = slots.values.filter { $0.job.enabled && !$0.schedule.isAlways }.compactMap { slot in slot.next.map { (job: slot.job.id, at: $0) } }
            .min { ($0.at, $0.job) < ($1.at, $1.job) }
        let monitors = active.values.count(where: \.isMonitor)
        return AutomationStatus(jobs: slots.count, running: active.count - monitors, monitors: monitors, queued: queue.count, paused: settings.paused, maxConcurrent: settings.maxConcurrent,
                                logBudget: settings.logBudget, logBytes: runs.reduce(0) { $0 + ($1.logBytes ?? 0) }, nextJob: next?.job,
                                nextRun: next?.at.timeIntervalSince1970, folder: files.folder.path)
    }

    /// Everything, as soon as it differs from `revision`, or what there is after `wait` seconds.
    func snapshot(after revision: Int?, wait: TimeInterval) -> AutomationSnapshot {
        let end = Date().addingTimeInterval(wait)
        return locked {
            while self.revision == revision, !isStopping, condition.wait(until: end) {}
            return AutomationSnapshot(revision: self.revision, version: setup.version, status: status, jobs: nodes, runs: runs.reversed(),
                                      secrets: secretNodes, messages: messages)
        }
    }

    // MARK: - Jobs

    private func add(_ new: AutomationJob, replace: Bool) throws -> AutomationReply {
        var job = new
        let now = Date()
        job.schedule = try AutomationSchedule.resolved(job.schedule, now: now)
        job.dir = (job.dir as NSString).standardizingPath
        let schedule = try job.validated()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: job.dir, isDirectory: &isFolder), isFolder.boolValue else {
            throw AutomationError("there is no folder \(job.dir)")
        }
        guard !schedule.isOnce || !job.enabled || schedule.next(after: now) != nil else { throw AutomationError("\(schedule.words) is in the past") }
        job.updatedAt = now.timeIntervalSince1970
        return try locked {
            let old = slots[job.id]
            guard old == nil || replace else { throw AutomationError("there is an automation \(job.id) already; replace it, or choose another name") }
            (job.icon, job.folder) = (old?.job.icon, old?.job.folder)
            let keepsTimes = old?.job.schedule == job.schedule
            let next = keepsTimes ? AutomationTimes.again(job, schedule, present: old?.next, runs: runs, now: now) : schedule.next(after: now)
            slots[job.id] = Slot(job: job, schedule: schedule, next: next)
            chooseRandomTimes(now)
            do { try saveJobs() } catch {
                slots[job.id] = old
                throw error
            }
            afterSave(job.id, old)
            let missing = Set(job.secretEnv.values).subtracting(secrets.keys).sorted()
            if !job.secretEnv.isEmpty, !isAllowed(job), old.map({ $0.job.secretScope != job.secretScope }) ?? true {
                let names = Set(job.secretEnv.values).sorted()
                try? tell(job.id, "I need your permission to read \(names.count == 1 ? "the secret" : "the secrets") \(names.joined(separator: ", ")). "
                    + "Click Allow below, or in Automations, Jobs.")
            }
            changed()
            var reply = AutomationReply(jobs: [node(try slot(job.id))])
            reply.missingSecrets = missing.isEmpty ? nil : missing
            return reply
        }
    }

    private func put(_ id: String, in folder: String?) throws -> AutomationReply {
        try locked {
            let old = try slot(id)
            slots[id]?.job.folder = folder
            do { try saveJobs() } catch {
                slots[id] = old
                throw error
            }
            changed()
            return AutomationReply(jobs: [node(try slot(id))])
        }
    }

    private func icon(of id: String, _ request: RowIconRequest) throws -> AutomationReply {
        _ = try locked { try slot(id) }
        let update: ControlIconUpdate
        switch request.update(in: IconStore.standard(stateDir: setup.state)) {
        case .success(let value): update = value
        case .failure(let rejection): throw AutomationError(rejection.message)
        }
        return try locked {
            let old = try slot(id)
            slots[id]?.job.icon = RowIcon.applying(update, to: old.job.icon)
            do { try saveJobs() } catch {
                slots[id] = old
                throw error
            }
            changed()
            return AutomationReply(jobs: [node(try slot(id))])
        }
    }

    /// Starts a saved monitor, or stops its run when it does something else now, so that it starts again with the new command.
    private func afterSave(_ id: String, _ old: Slot?) {
        guard let new = slots[id] else { return }
        let running = unfinished(id)
        var isStopped = false
        if let running, let old, old.schedule.isAlways,
           !new.schedule.isAlways || !new.job.enabled || old.job.secretScope != new.job.secretScope {
            isStopped = stop(running.id, "the job was changed")
        }
        guard new.schedule.isAlways else { return }
        if running != nil, !isStopped, let old, old.schedule.isAlways {
            // the run goes on, and the new rule decides when it ends
            slots[id]?.restarts = old.restarts
        } else if new.job.enabled {
            if running != nil { slots[id]?.restartsNow = true } else { slots[id]?.next = Date() }
        }
    }

    private func remove(_ id: String) throws -> AutomationReply {
        try locked {
            let old = try slot(id)
            slots[id] = nil
            do { try saveJobs() } catch {
                slots[id] = old
                throw error
            }
            if let running = unfinished(id) { _ = stop(running.id, "the job was removed") }
            forgetRuns(of: id)
            saveRuns()
            if grants.removeValue(forKey: id) != nil { try? saveSecrets() }
            changed()
            return AutomationReply()
        }
    }

    private func enable(_ id: String, _ isOn: Bool) throws -> AutomationReply {
        try locked {
            let old = try slot(id)
            if old.job.enabled != isOn {
                let now = Date()
                guard !isOn || !old.schedule.isOnce || old.schedule.next(after: now) != nil else { throw AutomationError("\(old.schedule.words) is in the past") }
                slots[id]?.job.enabled = isOn
                slots[id]?.job.updatedAt = now.timeIntervalSince1970
                slots[id]?.next = AutomationTimes.again(old.job, old.schedule, present: old.next, runs: runs, now: now)
                if isOn { chooseRandomTimes(now) }
                do { try saveJobs() } catch {
                    slots[id] = old
                    throw error
                }
                if old.schedule.isAlways {
                    let running = unfinished(id)
                    slots[id].map { slots[id] = Slot(job: $0.job, schedule: $0.schedule, next: isOn && running == nil ? now : nil, restartsNow: isOn && running != nil) }
                    if !isOn, let running { _ = stop(running.id, "the job was turned off") }
                }
                changed()
            }
            return AutomationReply(jobs: [node(try slot(id))])
        }
    }

    // MARK: - Runs

    /// One run more, or the next one of the schedule now; that time does not run again.
    private func run(_ id: String, early: Bool) throws -> AutomationRun {
        let slot = try slot(id)
        if slot.schedule.isAlways {
            guard !early else { throw AutomationError("\(id) is a monitor without a next time; run it without early") }
            // starts a stopped monitor with a fresh count
            if !isBusy(id) { slots[id] = Slot(job: slot.job, schedule: slot.schedule) }
        }
        guard early else { return enqueue(id, .manual, due: nil) }
        guard slot.job.enabled, let due = slot.next else { throw AutomationError("\(id) has no next run: it is off, or its time has passed") }
        let run = enqueue(id, .early, due: due)
        if run.status == .queued {
            // a random job gets its next time when this run ends
            slots[id]?.next = slot.schedule.next(after: due)
            if slot.schedule.isOnce { slots[id]?.job.enabled = false }
            if slot.schedule.isOnce || slot.schedule.isRandom { try? saveJobs() }
            changed()
        }
        return run
    }

    private func cancel(_ id: String, force: Bool) throws -> AutomationRun {
        guard let run = runs.last(where: { $0.id == id || $0.job == id && !$0.status.isFinished }) else { throw AutomationError("there is no run \(id)") }
        guard !run.status.isFinished else { throw AutomationError("\(run.id) is over already") }
        _ = stop(run.id, AutomationText.canceled, force: force)
        changed()
        return runs.last { $0.id == run.id } ?? run
    }

    /// Takes a run out of the queue, or lets the scheduler stop it: SIGTERM, then SIGKILL, with `force` at once.
    private func stop(_ id: String, _ why: String, force: Bool = false) -> Bool {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return false }
        if queue.contains(id) {
            queue.removeAll { $0 == id }
            runs[index].status = .canceled
            runs[index].endedAt = Date().timeIntervalSince1970
        } else {
            guard let run = active[id], !run.isKilled, run.stop == nil || force else { return false }
            active[id]?.stop = (run.stop?.status ?? .canceled, force ? -.infinity : nil)
        }
        runs[index].message = why
        saveRuns()
        changed()
        return true
    }

    private func log(of id: String, limit: Int) throws -> AutomationReply {
        // a job stands for its newest run
        let run = locked { runs.last { $0.id == id || $0.job == id && $0.log != nil } }
        guard let run else { throw AutomationError("there is no run \(id)") }
        var reply = AutomationReply(runs: [run])
        let (data, isCut) = run.log.map { AutomationFiles.tail($0, limit: limit) } ?? (Data(), false)
        let names = locked { Set(slots[run.job]?.job.secretEnv.values.map { $0 } ?? []) }
        // the file is cleaned when the run ends; this is for one that still runs
        let values = names.compactMap { name in (try? setup.secrets.value(of: name)).flatMap { $0 }.map { (name: name, value: $0) } }
        reply.log = String(decoding: AutomationSecret.hide(values, in: data), as: UTF8.self)
        reply.truncated = isCut ? true : nil
        return reply
    }

    private func preview(_ text: String, count: Int) throws -> AutomationReply {
        let now = Date()
        let schedule = try AutomationSchedule(AutomationSchedule.resolved(text, now: now))
        var times: [Date] = []
        while times.count < count, let next = schedule.next(after: times.last ?? now) { times.append(next) }
        var reply = AutomationReply()
        (reply.times, reply.words) = (times.map(\.timeIntervalSince1970), schedule.words)
        return reply
    }

    private func set(paused: Bool?, maxConcurrent: Int?, logBudget: Int?) throws -> AutomationReply {
        try locked {
            var new = settings
            new.maxConcurrent = maxConcurrent ?? new.maxConcurrent
            new.logBudget = logBudget ?? new.logBudget
            new.paused = paused ?? new.paused
            let now = Date()
            if settings.paused, !new.paused { new.resumedAt = now.timeIntervalSince1970 }
            try new.validate()
            try AutomationFiles.save(new, to: files.settings)
            let old = settings
            settings = new
            if new.paused, !old.paused {
                for id in queue where runs.contains(where: { $0.id == id && $0.trigger != .manual && $0.trigger != .early }) { _ = stop(id, "the jobs were paused") }
            }
            if old.paused, !new.paused {
                for (id, slot) in slots where !slot.schedule.isAlways {
                    slots[id]?.next = AutomationTimes.again(slot.job, slot.schedule, present: slot.next, runs: runs, now: now)
                }
            }
            prune()
            saveRuns()
            changed()
            return AutomationReply(status: status)
        }
    }

    /// Only a run that works may speak, so that nothing changes an old one.
    private func running(_ id: String) throws -> Int {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { throw AutomationError("there is no run \(id)") }
        guard runs[index].status == .running else { throw AutomationError("\(id) does not run now; only a running job can do this") }
        return index
    }

    private func message(_ text: String, from id: String) throws -> AutomationReply {
        try locked {
            let run = runs[try running(id)]
            let sent = said[id, default: 0]
            guard sent < AutomationMessage.maxPerRun else {
                throw AutomationError("\(id) sent \(sent) messages already, the most for one run: put the rest in its output")
            }
            try tell(run.job, run: id, text)
            said[id] = sent + 1
            told.insert(id)
            changed()
            return AutomationReply()
        }
    }

    private func report(_ report: AutomationRun.Report, of id: String) throws -> AutomationReply {
        try locked {
            let index = try running(id)
            runs[index].report = report
            saveRuns()
            changed()
            return AutomationReply(runs: [runs[index]])
        }
    }

    // MARK: - Secrets

    /// Reads every secret once, so that the list can say which ones do not work.
    func checkSecrets() {
        for name in secrets.keys { problems[name] = problem(with: name) }
    }

    private func problem(with name: String) -> String? {
        do { return try setup.secrets.value(of: name) == nil ? "it has no value" : nil } catch { return error.localizedDescription }
    }

    private var secretNodes: [AutomationSecretNode] {
        secrets.values.sorted { $0.name < $1.name }.map { secret in
            AutomationSecretNode(name: secret.name, description: secret.description, updatedAt: secret.updatedAt, problem: problems[secret.name],
                                 usedBy: slots.values.filter { $0.job.secretEnv.values.contains(secret.name) }.map(\.job.id).sorted())
        }
    }

    private func listSecrets() -> AutomationReply {
        locked {
            let before = problems
            checkSecrets()
            if problems != before { changed() }
            return AutomationReply(secrets: secretNodes)
        }
    }

    private func setSecret(_ name: String, value: String?, description: String?) throws -> AutomationReply {
        try AutomationSecret.check(name: name)
        try description.map(AutomationSecret.check(description:))
        try value.map(AutomationSecret.check(value:))
        return try locked {
            let old = secrets[name]
            guard value != nil || old != nil else { throw AutomationError("there is no secret \(name); give it a value") }
            if let value { try setup.secrets.set(Data(value.utf8), for: name) }
            let text = (description ?? old?.description).flatMap { $0.isEmpty ? nil : $0 }
            secrets[name] = .init(name: name, description: text, updatedAt: value == nil ? old?.updatedAt ?? 0 : Date().timeIntervalSince1970)
            do { try saveSecrets() } catch {
                secrets[name] = old
                throw error
            }
            problems[name] = problem(with: name)
            changed()
            return AutomationReply(secrets: secretNodes.filter { $0.name == name })
        }
    }

    private func removeSecret(_ name: String) throws -> AutomationReply {
        try locked {
            guard let old = secrets.removeValue(forKey: name) else { throw AutomationError("there is no secret \(name)") }
            do {
                try saveSecrets()
                try setup.secrets.remove(name)
            } catch {
                secrets[name] = old
                try? saveSecrets()
                throw error
            }
            problems[name] = nil
            changed()
            return AutomationReply()
        }
    }

    /// The values of a job's secrets, or why it does not get them.
    func secretValues(of job: AutomationJob) throws -> [(variable: String, name: String, value: Data)] {
        guard !job.secretEnv.isEmpty else { return [] }
        guard locked({ isAllowed(job) }) else {
            throw AutomationError("it may not read its secrets yet; click Allow in Automations, Jobs. A job that does something else needs a new permission")
        }
        return try job.secretEnv.sorted { $0.key < $1.key }.map { variable, name in
            let help = "run \(AutomationText.setCommand(name)) in a terminal"
            do {
                guard let value = try setup.secrets.value(of: name) else { throw AutomationError("it has no value") }
                return (variable, name, value)
            } catch {
                throw AutomationError("the secret \(name) cannot be read: \(error.localizedDescription); \(help)")
            }
        }
    }

    /// The user allowed `job`, as the app showed it. A change in the meantime must not pass.
    func allow(_ job: AutomationJob) throws {
        try locked {
            let current = try slot(job.id).job
            guard current.secretScope == job.secretScope else { throw AutomationError("\(job.id) was changed in the meantime; look at it again") }
            guard !current.secretEnv.isEmpty else { throw AutomationError("\(job.id) has no secrets") }
            let old = grants[job.id]
            grants[job.id] = .init(job: job.id, scope: current.secretScope, at: Date().timeIntervalSince1970)
            do { try saveSecrets() } catch {
                grants[job.id] = old
                throw error
            }
            changed()
        }
    }

    /// The messages up to `last` are in the chat.
    func posted(_ last: Int) throws {
        try locked {
            let before = messages
            messages.removeAll { $0.id <= last }
            guard messages != before else { return }
            do { try saveMessages() } catch {
                messages = before
                throw error
            }
            changed()
        }
    }

    func retire() {
        locked {
            isRetiring = true
            changed()
        }
    }
}

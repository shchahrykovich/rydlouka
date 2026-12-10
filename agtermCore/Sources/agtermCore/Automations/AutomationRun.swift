import Foundation

/// One run of a job.
public struct AutomationRun: Codable, Equatable, Identifiable, Sendable {
    public enum Trigger: String, Codable, Sendable {
        case schedule
        /// Its time passed while the Mac slept or was off.
        case catchUp = "catch-up"
        /// Someone asked for an extra run.
        case manual
        /// Someone asked for the next run of the schedule now; that time does not run again.
        case early
        /// A monitor started again.
        case restart
    }

    public enum Status: String, Codable, Sendable {
        /// Waits until another run ends.
        case queued
        case running
        case succeeded
        case failed
        case timedOut = "timed-out"
        case canceled
        /// Not started: the run before it was not over.
        case skipped

        public var isFinished: Bool { self != .queued && self != .running }
    }

    /// What the job itself said about its work: an agent can end well and still have failed.
    public struct Report: Codable, Equatable, Sendable {
        public var failed: Bool
        public var note: String

        public init(failed: Bool, note: String = "") {
            self.failed = failed
            self.note = note
        }
    }

    /// `deps-check.12`.
    public var id: String
    public var job: String
    public var trigger: Trigger
    public var status: Status
    /// The time of the schedule this run is for; nil for a run that someone asked for.
    public var dueAt: TimeInterval?
    public var queuedAt: TimeInterval
    public var startedAt: TimeInterval?
    public var endedAt: TimeInterval?
    public var exitCode: Int32?
    public var pid: Int32?
    /// The path of the file with its output.
    public var log: String?
    public var logBytes: Int?
    /// Why it failed, was skipped or stopped.
    public var message: String?
    /// The name of its terminal while it runs in one.
    public var terminal: String?
    /// What its agent waits for the user to allow.
    public var asks: String?
    /// The session of the agent, which can be opened again after the run.
    public var session: String?
    public var report: Report?

    public init(id: String, job: String, trigger: Trigger, status: Status = .queued, dueAt: TimeInterval? = nil, queuedAt: TimeInterval,
                startedAt: TimeInterval? = nil, endedAt: TimeInterval? = nil) {
        self.id = id
        self.job = job
        self.trigger = trigger
        self.status = status
        self.dueAt = dueAt
        self.queuedAt = queuedAt
        self.startedAt = startedAt
        self.endedAt = endedAt
    }

    /// `deps-check.12` belongs to `deps-check`.
    public static func job(ofRun id: String) -> String { id.lastIndex(of: ".").map { String(id[..<$0]) } ?? id }

    public var due: Date? { dueAt.map(Date.init(timeIntervalSince1970:)) }
    public var started: Date? { startedAt.map(Date.init(timeIntervalSince1970:)) }
    public var ended: Date? { endedAt.map(Date.init(timeIntervalSince1970:)) }
    /// When it started, or when it should have.
    public var at: Date { started ?? Date(timeIntervalSince1970: queuedAt) }

    public var hasFailed: Bool { status == .failed || status == .timedOut || status.isFinished && report?.failed == true }

    /// How long it took, or takes until `now`.
    public func seconds(now: Date = Date()) -> TimeInterval? { startedAt.map { (endedAt ?? now.timeIntervalSince1970) - $0 } }
}

/// What a job has to tell the user, posted in the common chat.
public struct AutomationMessage: Codable, Equatable, Sendable {
    public static let maxLength = 2000
    public static let maxNote = 500
    public static let maxPerRun = 3
    public static let maxKept = 200

    public var id: Int
    public var job: String
    public var run: String?
    public var at: TimeInterval
    public var text: String

    public init(id: Int, job: String, run: String? = nil, at: TimeInterval, text: String) {
        self.id = id
        self.job = job
        self.run = run
        self.at = at
        self.text = text
    }

    public static func checked(_ text: String) throws -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AutomationError("the message is empty") }
        guard text.count <= maxLength else { throw AutomationError("the message has \(text.count) characters, at most \(maxLength): put the rest in the run's output") }
        return text
    }

    public static func checked(note: String) throws -> String {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard note.count <= maxNote else { throw AutomationError("the note has \(note.count) characters, at most \(maxNote)") }
        return note
    }
}

/// When a job runs next, from its schedule and the runs it had.
public enum AutomationTimes {
    /// After a start: a time that passed meanwhile is the next one, so that it is caught up once.
    public static func atStart(_ job: AutomationJob, _ schedule: AutomationSchedule, lastDue: Date?, now: Date, in zone: TimeZone = .current) -> Date? {
        if schedule.isAlways { return now }
        let base = min([lastDue, job.updated].compactMap { $0 }.max() ?? now, now)
        var next = schedule.next(after: base, in: zone)
        if let time = next, time <= now, !job.catchUp { next = schedule.next(after: now, in: zone) }
        // an early run can have taken a time that is still ahead
        if let lastDue, let time = next, time <= lastDue { return schedule.next(after: lastDue, in: zone) }
        return next
    }

    /// The job was turned on, or saved with the same schedule: the next time that no early run has taken.
    public static func again(_ job: AutomationJob, _ schedule: AutomationSchedule, present: Date?, runs: [AutomationRun], now: Date,
                             in zone: TimeZone = .current) -> Date? {
        if schedule.isRandom { return present.flatMap { $0 > now ? $0 : nil } }
        let taken = runs.filter { $0.job == job.id && $0.trigger == .early }.compactMap(\.due).max() ?? now
        return schedule.next(after: max(taken, now), in: zone)
    }

    /// The next time of a random job; nil while a run of its schedule is not over. A run that someone asked for is outside the
    /// schedule: it does not count for the day.
    public static func random(_ job: AutomationJob, _ times: RandomTimes, runs: [AutomationRun], now: Date, roll: Double,
                              in zone: TimeZone = .current) -> Date? {
        let mine = runs.filter { $0.job == job.id && $0.dueAt != nil }
        guard mine.allSatisfy(\.status.isFinished) else { return nil }
        let ran = mine.filter { $0.startedAt != nil }
        return times.pick(now: now, lastEnd: ran.compactMap(\.ended).max(), started: ran.compactMap(\.started), roll: roll, in: zone)
    }
}

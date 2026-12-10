import Foundation

/// A run in the calendar, past, running or planned.
public struct AutomationMark: Equatable, Identifiable, Sendable {
    public enum State: String, CaseIterable, Sendable { case ok, failed, running, planned }

    public let id: String
    public let job: String
    public let state: State
    public let start: Date
    /// nil while it runs and for a planned one.
    public let end: Date?
    public let run: String?

    public init(id: String, job: String, state: State, start: Date, end: Date? = nil, run: String? = nil) {
        self.id = id
        self.job = job
        self.state = state
        self.start = start
        self.end = end
        self.run = run
    }

    /// nil for a run that never started because another one was there: it says nothing about the work.
    public init?(_ run: AutomationRun) {
        guard run.status != .skipped, run.status != .canceled || run.startedAt != nil else { return nil }
        let state: State = run.status.isFinished ? run.hasFailed ? .failed : .ok : .running
        self.init(id: run.id, job: run.job, state: state, start: run.at, end: run.ended, run: run.id)
    }
}

/// The marks of a stretch of days.
public struct AutomationCalendar: Equatable, Sendable {
    /// A job that runs every two hours or more often would fill every hour of the grid, so it has a line of its own above it.
    static let frequentGap: TimeInterval = 2 * 3600
    static let frequentCount = 4

    /// The marks of the hour grid, with the failed runs of the frequent jobs: a problem must be seen.
    public let grid: [AutomationMark]
    /// All marks of the frequent jobs, by job.
    public let lines: [(job: String, marks: [AutomationMark])]

    public static func == (one: AutomationCalendar, other: AutomationCalendar) -> Bool {
        one.grid == other.grid && one.lines.elementsEqual(other.lines) { $0.job == $1.job && $0.marks == $1.marks }
    }

    public init(_ marks: [AutomationMark]) {
        let frequent = Self.frequent(marks)
        grid = marks.filter { !frequent.contains($0.job) || $0.state == .failed }
        lines = Dictionary(grouping: marks.filter { frequent.contains($0.job) }, by: \.job).sorted { $0.key < $1.key }
            .map { (job: $0.key, marks: $0.value.sorted { $0.start < $1.start }) }
    }

    /// Past runs and planned times that start in the days. `isShown` filters by job.
    public static func marks(nodes: [AutomationNode], runs: [AutomationRun], during days: Range<Date>, now: Date, paused: Bool,
                             in zone: TimeZone = .current, isShown: (String) -> Bool = { _ in true }) -> [AutomationMark] {
        let past = runs.filter { isShown($0.job) && days.contains($0.at) }.compactMap(AutomationMark.init)
        guard !paused else { return past }
        let planned = nodes.filter { isShown($0.id) && $0.job.enabled }.flatMap { node -> [AutomationMark] in
            guard let schedule = try? AutomationSchedule(node.job.schedule), !schedule.isAlways, let next = node.next else { return [] }
            // the first one is what the scheduler has chosen; the schedule alone does not know that an early run took a time
            return ([next] + schedule.times(after: max(next, days.lowerBound.addingTimeInterval(-1)), through: days.upperBound.addingTimeInterval(-1), in: zone))
                .filter(days.contains)
                .map { AutomationMark(id: "\(node.id)@\(Int($0.timeIntervalSince1970))", job: node.id, state: .planned, start: $0) }
        }
        return past + planned
    }

    static func frequent(_ marks: [AutomationMark]) -> Set<String> {
        Set(Dictionary(grouping: marks, by: \.job).compactMap { job, marks in
            let starts = marks.map(\.start).sorted()
            let gaps = zip(starts, starts.dropFirst()).map { $1.timeIntervalSince($0) }.filter { $0 >= 60 }.sorted()
            // the usual gap, so that one more run by hand changes nothing
            guard starts.count >= frequentCount, !gaps.isEmpty, gaps[gaps.count / 2] <= frequentGap else { return nil }
            return job
        })
    }

    /// The Monday of the week that holds the date, and the six days after it.
    public static func week(of date: Date, calendar: Calendar = .current) -> [Date] {
        var calendar = calendar
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
        return (0 ..< 7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
}

/// The place of a mark in the column of its day.
public struct AutomationBlock: Equatable, Identifiable, Sendable {
    public let mark: AutomationMark
    /// Minutes from the start of the day.
    public let top: Double
    public let bottom: Double
    /// Its lane among the blocks that overlap, and how many lanes they need.
    public fileprivate(set) var lane = 0
    public fileprivate(set) var lanes = 1

    public var id: String { mark.id }

    /// A block is at least `least` minutes tall, so that a short run can be read.
    public static func blocks(_ marks: [AutomationMark], day: Date, now: Date, least: Double = 45) -> [AutomationBlock] {
        let dayLength = 24 * 60.0
        var blocks = marks.sorted { ($0.start, $0.id) < ($1.start, $1.id) }.map { mark in
            let top = min(max(0, mark.start.timeIntervalSince(day) / 60), dayLength - least)
            let end = mark.end ?? (mark.state == .running ? now : mark.start)
            return AutomationBlock(mark: mark, top: top, bottom: min(dayLength, max(top + least, end.timeIntervalSince(day) / 60)))
        }
        var group: [Int] = []
        func close() {
            var ends: [Double] = []
            for index in group {
                let lane = ends.firstIndex { $0 <= blocks[index].top } ?? ends.count
                if lane == ends.count { ends.append(0) }
                ends[lane] = blocks[index].bottom
                blocks[index].lane = lane
            }
            for index in group { blocks[index].lanes = ends.count }
            group = []
        }
        for index in blocks.indices {
            if let end = group.map({ blocks[$0].bottom }).max(), blocks[index].top >= end { close() }
            group.append(index)
        }
        close()
        return blocks
    }
}

/// One line of the Runs table and of a job's recent runs: a run, or the good runs of a frequent job on one day.
public enum AutomationRunLine: Equatable, Identifiable, Sendable {
    case run(AutomationRun)
    /// `failed` of them have lines of their own.
    case day(job: String, day: Date, runs: [AutomationRun], failed: Int)

    public var id: String {
        switch self {
        case .run(let run): run.id
        case .day(let job, let day, _, _): "\(job)@\(Int(day.timeIntervalSince1970))"
        }
    }

    /// `runs` are newest first, and so are the lines.
    public static func lines(_ runs: [AutomationRun], calendar: Calendar = .current) -> [AutomationRunLine] {
        struct Key: Hashable {
            let job: String
            let day: Date
        }
        let days = Dictionary(grouping: runs) { Key(job: $0.job, day: calendar.startOfDay(for: $0.at)) }
        // a day with more runs than this has one line for them
        let grouped = days.filter { $0.value.count > 5 }
        var placed: Set<Key> = []
        return runs.compactMap { run in
            let key = Key(job: run.job, day: calendar.startOfDay(for: run.at))
            guard let all = grouped[key], run.status.isFinished, !run.hasFailed else { return .run(run) }
            guard placed.insert(key).inserted else { return nil }
            return .day(job: run.job, day: key.day, runs: all, failed: all.filter(\.hasFailed).count)
        }
    }
}

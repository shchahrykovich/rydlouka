import Foundation

/// The usage of every configuration, and what is kept about it between runs: `claude.json` and `claude-usage/` in the
/// state folder.
public struct UsageArchive: Sendable {
    public struct Snapshot: Equatable, Sendable {
        public var configuration: ClaudeConfiguration
        /// The newest first.
        public var sessions: [UsageSession]
        public var plan: PlanState?
        /// The cost by hour, Unix time / 3600.
        var costs: [Int: Int]

        public func week(now: Date = Date(), calendar: Calendar = .current) -> WeekStatus? {
            plan.flatMap { WeekStatus($0, costs: costs, now: now, calendar: calendar) }
        }
    }

    public let state: URL

    public init(state: URL) { self.state = state }

    private func folder(_ configuration: ClaudeConfiguration) -> URL {
        state.appendingPathComponent("claude-usage").appendingPathComponent(configuration.id)
    }

    private func planFile(_ configuration: ClaudeConfiguration) -> URL { folder(configuration).appendingPathComponent("limits.json") }

    /// Reads what is new in the configuration's transcripts.
    public func snapshot(_ configuration: ClaudeConfiguration, now: Date = Date()) throws -> Snapshot {
        let index = TranscriptIndex(projects: configuration.projects, cache: folder(configuration), configuration: configuration.id)
        let found = try index.scan(now: now)
        return Snapshot(configuration: configuration, sessions: found.sessions, plan: plan(configuration), costs: found.hours)
    }

    private func plan(_ configuration: ClaudeConfiguration) -> PlanState? {
        (try? Data(contentsOf: planFile(configuration))).flatMap { try? JSONDecoder().decode(PlanState.self, from: $0) }
    }

    /// Asks Claude Code for the limits and keeps the answer. It takes seconds.
    public func readLimits(_ configuration: ClaudeConfiguration) throws -> Snapshot {
        try keep(LimitsReader.read(configuration), of: configuration)
    }

    func keep(_ limits: UsageLimits, of configuration: ClaudeConfiguration) throws -> Snapshot {
        var snapshot = try snapshot(configuration, now: limits.readAt)
        let plan = PlanState.updated(snapshot.plan, with: limits, costs: snapshot.costs)
        try FileManager.default.createDirectory(at: folder(configuration), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(plan).write(to: planFile(configuration), options: .atomic)
        snapshot.plan = plan
        return snapshot
    }

    /// Forgets a removed configuration, so a new one with its name does not start with its limits.
    public func forget(_ configuration: ClaudeConfiguration) {
        try? FileManager.default.removeItem(at: folder(configuration))
    }
}

/// The period Usage shows.
public enum UsagePeriod: String, CaseIterable, Codable, Sendable {
    case today, week, month, all

    public var title: String {
        switch self {
        case .today: return "Today"
        case .week: return "Last 7 days"
        case .month: return "Last 30 days"
        case .all: return "All time"
        }
    }

    /// Whole days, so a list grouped by day does not begin in the middle of one.
    public func start(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .today: return today
        case .week: return calendar.date(byAdding: .day, value: -6, to: today) ?? today
        case .month: return calendar.date(byAdding: .day, value: -29, to: today) ?? today
        case .all: return .distantPast
        }
    }
}

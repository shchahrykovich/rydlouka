import Foundation

/// The last limits read for one configuration, and what its week is worth in API cost. Claude Code gives only a
/// percentage; with the cost of the same days it tells the size of the week, so the numbers stay current between
/// two readings.
public struct PlanState: Codable, Equatable, Sendable {
    public var limits: UsageLimits
    public var weekMicros: Int?
    /// What the sessions on this Mac had cost since the week's start when the limits were read; nil when it was not kept.
    var readMicros: Int?

    /// A small percentage is rounded too much to tell the size of the week.
    private static let exactPercent = 5.0
    /// No plan's week is worth less: a smaller result means that most of the use was not on this Mac.
    static let smallestWeek = 5_000_000

    init(limits: UsageLimits, weekMicros: Int? = nil) {
        self.limits = limits
        self.weekMicros = weekMicros
    }

    /// The limit was also used on another Mac or on claude.ai, so the sessions here do not tell how much of it is left.
    public var isUsedElsewhere: Bool {
        guard let percent = limits.week?.usedPercent, let readMicros else { return false }
        guard readMicros > 0, let size = weekMicros, size >= Self.smallestWeek else { return percent >= 1 }
        return abs(Double(readMicros) / Double(size) * 100 - percent) > 2
    }

    static func updated(_ old: PlanState?, with limits: UsageLimits, costs: [Int: Int]) -> PlanState {
        let known = old?.weekMicros.flatMap { $0 >= smallestWeek ? $0 : nil }
        var state = PlanState(limits: limits, weekMicros: known)
        guard let week = limits.week, let reset = week.resetsAt else { return state }
        let used = WeekStatus.cost(costs, WeekStatus.start(reset: reset, now: limits.readAt), limits.readAt)
        state.readMicros = used
        guard week.usedPercent >= (known == nil ? 1 : exactPercent) else { return state }
        let size = Int((Double(used) / (week.usedPercent / 100)).rounded())
        if size >= smallestWeek { state.weekMicros = size }
        return state
    }
}

/// How much of the week's limit is used, and how much of today's part of it.
public struct WeekStatus: Codable, Equatable, Sendable {
    public struct Day: Codable, Equatable, Sendable {
        public var start: Date
        public var end: Date
        public var costMicros: Int
        public var isToday: Bool
        public var isFuture: Bool
    }

    public static let length: TimeInterval = 7 * 24 * 3600
    /// From this part on a limit is nearly used; `LimitTone` also looks at how much of the week has passed.
    static let nearlyUsed = 0.9

    public var start: Date
    public var end: Date
    public var days: [Day]
    public var usedMicros: Int
    public var weekMicros: Int

    static func start(reset: Date, now: Date) -> Date {
        reset.addingTimeInterval((now.timeIntervalSince(reset) / length).rounded(.down) * length)
    }

    /// `costs` is by hour, Unix time / 3600.
    static func cost(_ costs: [Int: Int], _ from: Date, _ to: Date) -> Int {
        costs.reduce(0) { sum, hour in
            let start = Double(hour.key) * 3600
            return start + 3600 > from.timeIntervalSince1970 && start < to.timeIntervalSince1970 ? sum + hour.value : sum
        }
    }

    /// nil until the limits were read and they told the size of the week, and while the limit is used elsewhere too.
    public init?(_ state: PlanState, costs: [Int: Int], now: Date, calendar: Calendar = .current) {
        guard let reset = state.limits.week?.resetsAt, let size = state.weekMicros, size >= PlanState.smallestWeek else { return nil }
        let start = Self.start(reset: reset, now: now)
        if state.isUsedElsewhere, state.limits.readAt >= start { return nil }
        let end = start.addingTimeInterval(Self.length)
        var days: [Day] = []
        var day = start
        while day < end {
            let next = min(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)) ?? end, end)
            let isFuture = day > now
            days.append(Day(start: day, end: next, costMicros: isFuture ? 0 : Self.cost(costs, day, min(next, now.addingTimeInterval(1))),
                            isToday: day <= now && now < next, isFuture: isFuture))
            day = next
        }
        self.start = start
        self.end = end
        self.days = days
        usedMicros = Self.cost(costs, start, now.addingTimeInterval(1))
        weekMicros = size
    }

    public var usedPart: Double { Double(usedMicros) / Double(weekMicros) }
    public var dailyShareMicros: Int { weekMicros / 7 }
    public var todayMicros: Int { days.first(where: \.isToday)?.costMicros ?? 0 }

    /// Today's part of what was left of the week this morning.
    public var todayLimitMicros: Int {
        guard let today = days.first(where: \.isToday) else { return 0 }
        let left = max(0, weekMicros - (usedMicros - todayMicros))
        return Int((Double(left) * today.end.timeIntervalSince(today.start) / end.timeIntervalSince(today.start)).rounded())
    }

    /// Above 1 when more was used today than its part.
    public var todayPart: Double {
        let limit = todayLimitMicros
        return limit > 0 ? Double(todayMicros) / Double(limit) : todayMicros > 0 || usedPart >= 1 ? 1 : 0
    }

    public var todayIsNearlyUsed: Bool { todayPart >= Self.nearlyUsed }
}

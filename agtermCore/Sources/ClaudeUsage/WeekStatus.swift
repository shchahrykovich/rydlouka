import Foundation

/// The last limits read for one configuration, and what its week is worth in API cost. Claude Code gives only a
/// percentage; with the cost of the same days it tells the size of the week, so the numbers stay current between
/// two readings.
public struct PlanState: Codable, Equatable, Sendable {
    public var limits: UsageLimits
    public var weekMicros: Int?

    /// A small percentage is rounded too much to tell the size of the week.
    private static let exactPercent = 5.0

    init(limits: UsageLimits, weekMicros: Int? = nil) {
        self.limits = limits
        self.weekMicros = weekMicros
    }

    static func updated(_ old: PlanState?, with limits: UsageLimits, costs: [Int: Int]) -> PlanState {
        var state = PlanState(limits: limits, weekMicros: old?.weekMicros)
        guard let week = limits.week, let reset = week.resetsAt, week.usedPercent >= (old?.weekMicros == nil ? 1 : exactPercent) else { return state }
        let start = WeekStatus.start(reset: reset, now: limits.readAt)
        let used = WeekStatus.cost(costs, start, limits.readAt)
        if used > 0 { state.weekMicros = Int((Double(used) / (week.usedPercent / 100)).rounded()) }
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
    /// From this part of a limit on, its number is shown in orange.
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

    /// nil until the limits were read and they told the size of the week.
    public init?(_ state: PlanState, costs: [Int: Int], now: Date, calendar: Calendar = .current) {
        guard let reset = state.limits.week?.resetsAt, let size = state.weekMicros, size > 0 else { return nil }
        let start = Self.start(reset: reset, now: now)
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
    public var weekIsNearlyUsed: Bool { usedPart >= Self.nearlyUsed }
}

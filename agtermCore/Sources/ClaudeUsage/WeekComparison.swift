import Foundation

/// This week and the week before it as running totals from each week's reset, cut at the point of the week reached
/// now: is this week ahead of the last one?
public struct WeekComparison: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        /// Hours since the week's reset.
        public var hour: Double
        /// The cost from the reset to this point.
        public var micros: Int
    }

    public var start: Date
    /// From the reset to now.
    public var current: [Point]
    /// The week before, to the same hour.
    public var previous: [Point]
    /// The cost of the whole week before.
    public var previousTotalMicros: Int

    public var currentTotalMicros: Int { current.last?.micros ?? 0 }
    public var previousByNowMicros: Int { previous.last?.micros ?? 0 }
    public var hours: Double { max(1, current.last?.hour ?? 1) }

    /// `costs` is by hour, Unix time / 3600, as `WeekStatus` takes them.
    init(week: WeekStatus, costs: [Int: Int], now: Date) {
        let now = min(now, week.end)
        start = week.start
        current = Self.points(costs, from: week.start, to: now)
        let before = week.start.addingTimeInterval(-WeekStatus.length)
        previous = Self.points(costs, from: before, to: before.addingTimeInterval(now.timeIntervalSince(week.start)))
        previousTotalMicros = WeekStatus.cost(costs, before, week.start)
    }

    /// The top of the y axis: the first round number at or above `value`, so its label reads well.
    public static func axisTop(_ value: Double) -> Double {
        guard value > 0, value.isFinite else { return 0.01 }
        let magnitude = pow(10, (log10(value)).rounded(.down))
        return ([1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10].first { $0 * magnitude >= value * (1 - 1e-9) } ?? 10) * magnitude
    }

    /// The marks on the time axis, in hours after `start`: each midnight over 36 hours, else round clock hours.
    /// None in the last 8% of the range, where its label would be cut off.
    public func axisTicks(calendar: Calendar = .current) -> (hours: [Double], byDay: Bool) {
        let end = start.addingTimeInterval(hours * 3600)
        let lastTick = start.addingTimeInterval(hours * 3600 * 0.92)
        var ticks: [Double] = []
        func add(_ date: Date) {
            if date > start, date <= lastTick { ticks.append(date.timeIntervalSince(start) / 3600) }
        }
        if hours > 36 {
            var day = calendar.startOfDay(for: start)
            while day < end, let next = calendar.date(byAdding: .day, value: 1, to: day) {
                add(day)
                day = next
            }
            return (ticks, true)
        }
        let step = hours <= 6 ? 1 : hours <= 12 ? 2 : 6
        var date = calendar.dateInterval(of: .hour, for: start)?.start ?? start
        while date < end {
            if calendar.component(.hour, from: date) % step == 0 { add(date) }
            date = date.addingTimeInterval(3600)
        }
        return (ticks, false)
    }

    private static func points(_ costs: [Int: Int], from: Date, to: Date) -> [Point] {
        let first = Int((from.timeIntervalSince1970 / 3600).rounded(.down))
        let last = Int((to.timeIntervalSince1970 / 3600).rounded(.up))
        var total = 0
        var points = [Point(hour: 0, micros: 0)]
        for hour in first ..< max(first, last) {
            guard let cost = costs[hour], cost > 0 else { continue }
            total += cost
            let end = min(to.timeIntervalSince1970, Double(hour + 1) * 3600)
            points.append(Point(hour: max(0, (end - from.timeIntervalSince1970) / 3600), micros: total))
        }
        let span = to.timeIntervalSince(from) / 3600
        if points.last?.hour != span { points.append(Point(hour: span, micros: total)) }
        return points
    }
}

extension UsageArchive.Snapshot {
    public func comparison(now: Date = Date(), calendar: Calendar = .current) -> WeekComparison? {
        week(now: now, calendar: calendar).map { WeekComparison(week: $0, costs: costs, now: now) }
    }
}

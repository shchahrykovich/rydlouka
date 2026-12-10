import Foundation

/// `@random 4/day gap 3h 09:00-21:00`: so many runs a day, at times chosen one by one.
public struct RandomTimes: Equatable, Sendable {
    static let maxTimes = 100

    let times: Int
    /// The least time from the end of a run to the start of the next one.
    let gap: Int
    /// A run starts from `from` up to, not at, `to`, in seconds after midnight.
    let from: Int
    let to: Int

    init(_ text: String) throws {
        func bad(_ why: String) -> AutomationError {
            AutomationError("@random \(why). Write it like \"@random 1/day\", \"@random 4/day gap 3h\" or \"@random 4/day gap 3h 09:00-21:00\"")
        }
        var times: Int?
        var (gap, from, to) = (0, 0, WallTime.day)
        var words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)[...]
        while let word = words.popFirst() {
            if word.hasSuffix("/day") {
                guard let number = Int(word.dropLast(4)), (1...Self.maxTimes).contains(number) else {
                    throw bad("takes 1 to \(Self.maxTimes) runs a day, not \"\(word)\"")
                }
                times = number
            } else if word == "gap" {
                guard let seconds = words.popFirst().flatMap(AutomationSchedule.seconds), seconds < WallTime.day else {
                    throw bad("needs a time shorter than a day after gap, like \"gap 3h\" or \"gap 1h30m\"")
                }
                gap = seconds
            } else if word.contains("-") {
                let ends = word.split(separator: "-", omittingEmptySubsequences: false).map(Self.clock)
                guard ends.count == 2, let first = ends[0], let last = ends[1], first < last else {
                    throw bad("needs a part of the day like 09:00-21:00, not \"\(word)\"")
                }
                (from, to) = (first, last)
            } else {
                throw bad("does not know \"\(word)\"")
            }
        }
        guard let times else { throw bad("needs the runs a day, like 4/day") }
        (self.times, self.gap, self.from, self.to) = (times, gap, from, to)
        // after the gaps the last run of the day still needs a minute to start in
        guard gap * (times - 1) <= to - from - WallTime.minute else {
            throw bad("cannot fit \(times) runs that are \(AutomationSchedule.words(seconds: gap)) apart into "
                + (isWholeDay ? "a day" : "\(Self.clockText(from))-\(Self.clockText(to))"))
        }
    }

    private var isWholeDay: Bool { from == 0 && to == WallTime.day }

    /// `24:00` is the end of the day.
    private static func clock(_ text: Substring) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy(\.isNumber) }), let hour = Int(parts[0]),
              let minute = Int(parts[1]), minute < 60, hour < 24 || hour == 24 && minute == 0 else { return nil }
        return hour * WallTime.hour + minute * WallTime.minute
    }

    private static func clockText(_ seconds: Int) -> String { "\(WallTime.padded(seconds / 3600)):\(WallTime.padded(seconds % 3600 / 60))" }

    var words: String {
        (times == 1 ? "Once a day at a random time" : "\(times) times a day at random times")
            + (gap > 0 ? ", at least \(AutomationSchedule.words(seconds: gap)) apart" : "")
            + (isWholeDay ? "" : ", between \(Self.clockText(from)) and \(Self.clockText(to))")
    }

    /// The start of the next run, a whole minute after `now`. `started` are the starts of this schedule's earlier runs, `roll` is a
    /// random number from 0 up to 1.
    ///
    /// The runs that the day still owes are so many random points in the time it has left, each the gap after the one before.
    /// This is the first of them, so a run that took long or a Mac that slept changes the later ones. When they do not all fit
    /// any more the day has fewer runs.
    public func pick(now: Date, lastEnd: Date?, started: [Date], roll: Double, in zone: TimeZone = .current) -> Date? {
        let free = WallTime(max(now, lastEnd?.addingTimeInterval(Double(gap)) ?? now), in: zone)
        var first = free.second == 0 ? free : free.wholeMinute.adding(WallTime.minute)
        if first <= WallTime(now, in: zone) { first = first.adding(WallTime.minute) }
        let startDays = started.map { WallTime($0, in: zone).midnight }
        var midnight = first.midnight
        // the gap is shorter than a day, so one of these days has room
        for _ in 0 ..< 3 {
            let open = max(midnight.adding(from), first)
            let last = midnight.adding(to - WallTime.minute)
            func latest(_ left: Int) -> WallTime { last.adding(-gap * (left - 1)) }
            var left = max(0, times - startDays.filter { $0 == midnight }.count)
            while left > 0, open > latest(left) { left -= 1 }
            if left > 0 {
                let room = (latest(left).seconds - open.seconds) / WallTime.minute
                // the first of `left` random points
                let share = 1 - pow(1 - min(max(roll, 0), 1), 1 / Double(left))
                let time = open.adding(min(Int(Double(room + 1) * share), room) * WallTime.minute)
                // the hour that spring leaves out: the one after it
                guard let found = time.date(in: zone) ?? time.adding(WallTime.hour).date(in: zone) else { return nil }
                return found > now ? found : now.addingTimeInterval(60)
            }
            midnight = midnight.adding(WallTime.day)
        }
        return nil
    }
}

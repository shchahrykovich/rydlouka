import Foundation

/// A rule of the automations refused what it got; the message is for the user.
public struct AutomationError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// When a job runs, in the local time of the Mac:
/// - five cron fields, `minute hour day-of-month month day-of-week`, or `@hourly`, `@daily`, `@weekly`, `@monthly`, `@yearly`
/// - `@at 2026-11-05 09:00`: once. `@in 20m` is saved as `@at`, so that its time stays when the Mac starts again
/// - `@random 4/day gap 3h 09:00-21:00`: at times that are chosen one by one, each when the run before it ended
/// - `@always`: a monitor, a program that is kept running
public enum AutomationSchedule: Equatable, Sendable {
    case cron(CronTimes)
    case at(WallTime)
    case random(RandomTimes)
    case always

    /// 29 February comes within eight years.
    static let lookaheadDays = 366 * 9

    public init(_ text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rest = Self.rest(of: text, after: "@at") {
            self = .at(try Self.time(rest))
        } else if text.lowercased() == "@always" {
            self = .always
        } else if Self.rest(of: text, after: "@in") != nil {
            throw AutomationError("\"\(text)\" is a time from now: @in becomes @at when the job is saved")
        } else if let rest = Self.rest(of: text, after: "@random") {
            self = .random(try RandomTimes(rest))
        } else {
            let names = ["@yearly": "0 0 1 1 *", "@annually": "0 0 1 1 *", "@monthly": "0 0 1 * *", "@weekly": "0 0 * * 0",
                         "@daily": "0 0 * * *", "@midnight": "0 0 * * *", "@hourly": "0 * * * *"]
            let fields = names[text.lowercased()] ?? text
            guard !fields.hasPrefix("@") else {
                throw AutomationError("unknown schedule \"\(text)\": use five cron fields, @hourly, @daily, @weekly, @monthly, @yearly, "
                    + "@at YYYY-MM-DD HH:MM, @in 20m, @random 4/day gap 3h or @always")
            }
            self = .cron(try CronTimes(fields))
        }
    }

    public var isOnce: Bool { if case .at = self { true } else { false } }
    public var isAlways: Bool { self == .always }
    public var isRandom: Bool { if case .random = self { true } else { false } }

    /// The first time after `date`; nil when there is none, or when the schedule has no list of times.
    public func next(after date: Date, in zone: TimeZone = .current) -> Date? {
        switch self {
        case .cron(let cron): cron.next(after: date, in: zone)
        case .at(let time): time.date(in: zone).flatMap { $0 > date ? $0 : nil }
        case .random, .always: nil
        }
    }

    /// The times after `date` up to `end`.
    public func times(after date: Date, through end: Date, in zone: TimeZone = .current) -> [Date] {
        var times: [Date] = []
        var last = date
        while let next = next(after: last, in: zone), next <= end {
            times.append(next)
            last = next
        }
        return times
    }

    /// `At 09:00 on Wednesday`.
    public var words: String {
        switch self {
        case .cron(let cron): cron.words
        case .random(let random): random.words
        case .always: "Always on"
        case .at(let time):
            "Once, on \(CronTimes.weekdays[time.weekday].prefix(3)) \(time.day) \(CronTimes.months[time.month - 1].prefix(3)) \(time.year) at \(time.clock)"
        }
    }

    /// `@in 20m` as the `@at` that long after `now`; any other schedule as it is.
    public static func resolved(_ text: String, now: Date, in zone: TimeZone = .current) throws -> String {
        guard let rest = rest(of: text.trimmingCharacters(in: .whitespacesAndNewlines), after: "@in") else { return text }
        guard let seconds = seconds(rest), seconds > 0, seconds <= lookaheadDays * WallTime.day else {
            throw AutomationError("@in needs a time from now like \"@in 20m\", \"@in 1h30m\" or \"@in 45s\", not "
                + "\"\(rest.trimmingCharacters(in: .whitespaces))\"")
        }
        return "@at " + WallTime(now.addingTimeInterval(Double(seconds)), in: zone).text
    }

    private static func rest(of text: String, after name: String) -> String? {
        guard text.lowercased().hasPrefix(name) else { return nil }
        let rest = text.dropFirst(name.count)
        // `@inside` is an unknown name, not a time
        return rest.first?.isLetter == true ? nil : String(rest)
    }

    private static func time(_ text: String) throws -> WallTime {
        let text = text.trimmingCharacters(in: .whitespaces)
        let shape = String(text.map { $0.isASCII && $0.isNumber ? "0" : $0 == "T" ? " " : $0 })
        let numbers = text.split { " T:-".contains($0) }.compactMap { Int($0) }
        guard shape == "0000-00-00 00:00" || shape == "0000-00-00 00:00:00",
              let time = WallTime(year: numbers[0], month: numbers[1], day: numbers[2], hour: numbers[3], minute: numbers[4],
                                  second: numbers.count > 5 ? numbers[5] : 0)
        else { throw AutomationError("@at needs a local time like \"@at 2026-11-05 09:00\", not \"\(text)\"") }
        return time
    }

    /// `20m`, `1h30m`, `1h 30m`, `45s`, `2 days` in seconds.
    public static func seconds(_ text: String) -> Int? {
        let units = ["s": 1, "sec": 1, "secs": 1, "second": 1, "seconds": 1, "m": 60, "min": 60, "mins": 60, "minute": 60, "minutes": 60,
                     "h": 3600, "hr": 3600, "hrs": 3600, "hour": 3600, "hours": 3600, "d": 86_400, "day": 86_400, "days": 86_400]
        var rest = text.lowercased()[...].drop(while: \.isWhitespace)
        guard !rest.isEmpty else { return nil }
        var total = 0
        while !rest.isEmpty {
            let number = rest.prefix(while: \.isNumber)
            rest = rest.dropFirst(number.count).drop(while: \.isWhitespace)
            let letters = rest.prefix(while: \.isLetter)
            rest = rest.dropFirst(letters.count).drop(while: \.isWhitespace)
            guard number.count < 10, let count = Int(number), let unit = units[String(letters)] else { return nil }
            total += count * unit
        }
        return total
    }

    /// `3 hours`, `1 hour 30 minutes`.
    static func words(seconds: Int) -> String {
        [(seconds / 3600, "hour"), (seconds % 3600 / 60, "minute"), (seconds % 60, "second")].filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: " ")
    }
}

/// The five fields of a cron expression.
public struct CronTimes: Equatable, Sendable {
    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    private let minutes: Set<Int>
    private let hours: Set<Int>
    private let days: Set<Int>
    private let monthSet: Set<Int>
    private let weekdaySet: Set<Int>
    private let anyDay: Bool
    private let anyWeekday: Bool

    init(_ text: String) throws {
        let fields = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 else {
            throw AutomationError("a cron expression has 5 fields (minute hour day-of-month month day-of-week), \"\(text)\" has \(fields.count)")
        }
        minutes = try Self.field(fields[0], "minute", 0...59)
        hours = try Self.field(fields[1], "hour", 0...23)
        days = try Self.field(fields[2], "day-of-month", 1...31)
        monthSet = try Self.field(fields[3], "month", 1...12, names: Self.months)
        // 7 is Sunday too
        weekdaySet = Set(try Self.field(fields[4], "day-of-week", 0...7, names: Self.weekdays).map { $0 % 7 })
        anyDay = fields[2].hasPrefix("*")
        anyWeekday = fields[4].hasPrefix("*")
    }

    private static func field(_ text: String, _ name: String, _ range: ClosedRange<Int>, names: [String] = []) throws -> Set<Int> {
        func bad(_ why: String) -> AutomationError { AutomationError("\(name) field \"\(text)\": \(why)") }
        func value(_ text: Substring) -> Int? {
            if let index = names.firstIndex(where: { $0.prefix(3).lowercased() == text.lowercased() }) { return index + range.lowerBound }
            return Int(text).flatMap { range.contains($0) ? $0 : nil }
        }
        var found: Set<Int> = []
        for item in text.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = item.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            var step = 1
            if parts.count == 2 {
                guard let number = Int(parts[1]), number > 0 else { throw bad("the step after / must be a number above 0") }
                step = number
            }
            let ends = parts[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let from: Int, to: Int
            if parts[0] == "*" {
                (from, to) = (range.lowerBound, range.upperBound)
            } else if ends.count == 2 {
                guard let first = value(ends[0]), let last = value(ends[1]) else { throw bad("use \(range.lowerBound)-\(range.upperBound)") }
                (from, to) = (first, last)
            } else {
                guard let only = value(parts[0]) else { throw bad("use \(range.lowerBound)-\(range.upperBound)") }
                // `5/10` is from 5 to the end, every 10
                (from, to) = (only, parts.count == 2 ? range.upperBound : only)
            }
            guard from <= to else { throw bad("a range must go from low to high") }
            found.formUnion(stride(from: from, through: to, by: step))
        }
        return found
    }

    /// As in every cron: when both day fields are limited, a day needs only one of them.
    private func matches(_ day: WallTime) -> Bool {
        let (inMonth, inWeek) = (days.contains(day.day), weekdaySet.contains(day.weekday))
        return anyDay || anyWeekday ? inMonth && inWeek : inMonth || inWeek
    }

    func next(after date: Date, in zone: TimeZone) -> Date? {
        let start = WallTime(date, in: zone)
        var time = start.wholeMinute.adding(WallTime.minute)
        let limit = start.adding(AutomationSchedule.lookaheadDays * WallTime.day)
        while time < limit {
            guard monthSet.contains(time.month), matches(time) else {
                time = time.midnight.adding(WallTime.day)
                continue
            }
            guard hours.contains(time.hour) else {
                time = time.adding(WallTime.hour - time.minute * WallTime.minute)
                continue
            }
            if minutes.contains(time.minute), let found = time.date(in: zone), found > date { return found }
            time = time.adding(WallTime.minute)
        }
        return nil
    }

    var words: String {
        let (minutes, hours) = (minutes.sorted(), hours.sorted())
        let allDay = hours.count == 24
        let time: String
        if minutes.count == 1, hours.count == 1 {
            time = "At \(WallTime.padded(hours[0])):\(WallTime.padded(minutes[0]))"
        } else if minutes.count == 1, allDay {
            time = minutes[0] == 0 ? "Every hour" : "Every hour at minute \(minutes[0])"
        } else if minutes == [0], let step = Self.step(of: hours, in: 24) {
            time = "Every \(step) hours"
        } else if minutes.count == 1 {
            time = "At " + Self.joined(hours.map { "\(WallTime.padded($0)):\(WallTime.padded(minutes[0]))" })
        } else if allDay, minutes.count == 60 {
            time = "Every minute"
        } else if allDay, let step = Self.step(of: minutes, in: 60) {
            time = "Every \(step) minutes"
        } else {
            return "Custom cron schedule"
        }
        var parts = [time]
        let weekdays = weekdaySet.sorted()
        let onWeekdays = weekdays == [1, 2, 3, 4, 5] ? "on weekdays" : weekdays == [0, 6] ? "on weekends"
            : "on " + Self.joined(weekdays.map { Self.weekdays[$0] })
        let onDays = "on day \(Self.joined(days.sorted().map(String.init))) of the month"
        switch (anyDay, anyWeekday) {
        case (true, true): break
        case (true, false): parts.append(onWeekdays)
        case (false, true): parts.append(onDays)
        case (false, false): parts.append("\(onDays) or \(onWeekdays)")
        }
        if monthSet.count != 12 { parts.append("in " + Self.joined(monthSet.sorted().map { Self.months[$0 - 1] })) }
        return parts.joined(separator: " ")
    }

    private static func step(of values: [Int], in size: Int) -> Int? {
        guard values.count > 1, values[0] == 0, case let step = values[1], size % step == 0 else { return nil }
        return values == Array(stride(from: 0, to: size, by: step)) ? step : nil
    }

    private static func joined(_ items: [String]) -> String {
        items.count < 2 ? items.first ?? "" : items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }
}

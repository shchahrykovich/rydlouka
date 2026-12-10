import Foundation

/// What a clock on the wall shows, as the seconds since 1970 that the same numbers would be in UTC.
public struct WallTime: Comparable, Sendable {
    static let minute = 60
    static let hour = 3600
    static let day = 86_400

    let seconds: Int

    init(seconds: Int) { self.seconds = seconds }

    init(_ date: Date, in zone: TimeZone) {
        seconds = Int(date.timeIntervalSince1970.rounded(.down)) + zone.secondsFromGMT(for: date)
    }

    init?(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) {
        guard (1...12).contains(month), (1...31).contains(day), (0..<24).contains(hour), (0..<60).contains(minute), (0..<60).contains(second)
        else { return nil }
        seconds = Self.days(year, month, day) * Self.day + hour * Self.hour + minute * Self.minute + second
        // 31 February would be a day of March
        guard self.month == month else { return nil }
    }

    public static func < (one: WallTime, other: WallTime) -> Bool { one.seconds < other.seconds }

    private var dayNumber: Int { Self.floored(seconds, Self.day) }
    private var secondOfDay: Int { seconds - dayNumber * Self.day }

    var midnight: WallTime { WallTime(seconds: dayNumber * Self.day) }
    var hour: Int { secondOfDay / Self.hour }
    var minute: Int { secondOfDay % Self.hour / Self.minute }
    var second: Int { secondOfDay % Self.minute }
    /// 0 is Sunday.
    var weekday: Int { ((dayNumber + 4) % 7 + 7) % 7 }
    var year: Int { civil.year }
    var month: Int { civil.month }
    var day: Int { civil.day }

    func adding(_ seconds: Int) -> WallTime { WallTime(seconds: self.seconds + seconds) }

    /// The whole minute this time is in.
    var wholeMinute: WallTime { adding(-second) }

    /// The moment in a zone. An hour that comes twice in autumn gives the first one; one that spring leaves out gives nil.
    func date(in zone: TimeZone) -> Date? {
        let offsets = [-Self.day, Self.day].map { zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(seconds + $0))) }
        return offsets.map { (offset: $0, date: Date(timeIntervalSince1970: Double(seconds - $0))) }
            .filter { zone.secondsFromGMT(for: $0.date) == $0.offset }.map(\.date).min()
    }

    private static func floored(_ value: Int, _ size: Int) -> Int { value >= 0 ? value / size : (value - size + 1) / size }

    // the proleptic Gregorian calendar, counted in years that begin in March
    private static func days(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let year = month <= 2 ? year - 1 : year
        let era = floored(year, 400)
        let yearOfEra = year - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    private var civil: (year: Int, month: Int, day: Int) {
        let shifted = dayNumber + 719_468
        let era = Self.floored(shifted, 146_097)
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let index = (5 * dayOfYear + 2) / 153
        let month = index < 10 ? index + 3 : index - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * index + 2) / 5 + 1)
    }

    /// `2026-11-05 09:00`, with the seconds when they are not zero.
    var text: String {
        let (year, month, day) = civil
        return Self.padded(year, 4) + "-" + Self.padded(month) + "-" + Self.padded(day) + " " + clock
    }

    /// `09:00`, with the seconds when they are not zero.
    var clock: String { Self.padded(hour) + ":" + Self.padded(minute) + (second == 0 ? "" : ":" + Self.padded(second)) }

    static func padded(_ value: Int, _ width: Int = 2) -> String {
        let text = String(value)
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }
}

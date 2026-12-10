import Foundation
import Testing
@testable import agtermCore

let utcZone = TimeZone(secondsFromGMT: 0)!

func wallDate(_ text: String, _ zone: TimeZone = utcZone) -> Date {
    let numbers = text.split { " -:".contains($0) }.map { Int($0)! }
    return WallTime(year: numbers[0], month: numbers[1], day: numbers[2], hour: numbers[3], minute: numbers[4],
                    second: numbers.count > 5 ? numbers[5] : 0)!.date(in: zone)!
}

func wallText(_ date: Date?, _ zone: TimeZone = utcZone) -> String? { date.map { WallTime($0, in: zone).text } }

struct WallTimeTests {
    @Test func countsDaysAsTheGregorianCalendarDoes() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utcZone
        // Foundation's calendar is Julian before 1582
        for day in stride(from: -40_000, through: 40_000, by: 13) {
            let date = Date(timeIntervalSince1970: Double(day) * 86_400 + 4521)
            let (time, parts) = (WallTime(date, in: utcZone), calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: date))
            #expect([time.year, time.month, time.day, time.weekday + 1, time.hour, time.minute, time.second]
                == [parts.year, parts.month, parts.day, parts.weekday, parts.hour, parts.minute, parts.second])
            #expect(WallTime(year: time.year, month: time.month, day: time.day, hour: 1, minute: 15, second: 21) == time)
        }
    }

    @Test func refusesADayThatIsNotThere() {
        #expect(WallTime(year: 2026, month: 2, day: 29) == nil)
        #expect(WallTime(year: 2028, month: 2, day: 29) != nil)
        #expect(WallTime(year: 2026, month: 13, day: 1) == nil)
    }
}

struct AutomationScheduleTests {
    private func next(_ schedule: String, _ from: String) throws -> String? {
        wallText(try AutomationSchedule(schedule).next(after: wallDate(from), in: utcZone))
    }

    @Test(arguments: [
        ("0 9 * * 3", "2026-10-28 08:59", "2026-10-28 09:00"),
        ("0 9 * * wed", "2026-10-28 09:00", "2026-11-04 09:00"),
        ("*/15 * * * *", "2026-10-28 10:07", "2026-10-28 10:15"),
        ("5/20 * * * *", "2026-10-28 10:26", "2026-10-28 10:45"),
        ("30 8 * * mon-fri", "2026-10-30 09:00", "2026-11-02 08:30"),
        ("0 0 1,15 * *", "2026-10-02 00:00", "2026-10-15 00:00"),
        ("0 12 * jan *", "2026-10-28 00:00", "2027-01-01 12:00"),
        ("0 10 * * 7", "2026-10-28 00:00", "2026-11-01 10:00"),
        ("0 10 * * 0", "2026-10-28 00:00", "2026-11-01 10:00"),
        ("0 0 1 * fri", "2026-10-28 00:00", "2026-10-30 00:00"),
        ("0 0 1 * fri", "2026-10-30 00:00", "2026-11-01 00:00"),
        ("0 0 */1 * fri", "2026-10-28 00:00", "2026-10-30 00:00"),
        ("0 0 29 2 *", "2026-10-28 00:00", "2028-02-29 00:00"),
        ("@daily", "2026-10-28 10:00", "2026-10-29 00:00"),
        ("@hourly", "2026-10-28 10:00", "2026-10-28 11:00"),
        ("@weekly", "2026-10-28 10:00", "2026-11-01 00:00"),
        ("@monthly", "2026-10-28 10:00", "2026-11-01 00:00"),
        ("@at 2026-11-05 09:00", "2026-10-28 00:00", "2026-11-05 09:00"),
        ("@at 2026-11-05T09:00:30", "2026-11-05 09:00", "2026-11-05 09:00:30"),
    ])
    func findsTheNextTime(schedule: String, from: String, expected: String) throws {
        #expect(try next(schedule, from) == expected)
    }

    @Test func someSchedulesHaveNoNextTime() throws {
        #expect(try next("0 0 31 2 *", "2026-10-28 00:00") == nil)
        #expect(try next("@at 2026-11-05 09:00", "2026-11-05 09:00") == nil)
        #expect(try next("@always", "2026-11-05 09:00") == nil)
        #expect(try next("@random 4/day gap 3h", "2026-11-05 09:00") == nil)
    }

    @Test func clockChangesSkipOrKeepOneRun() throws {
        let zone = try #require(TimeZone(identifier: "Europe/London"))
        let daily = try AutomationSchedule("30 1 * * *")
        // 01:30 is missing on 28 March 2027 and comes twice on 25 October 2026
        #expect(wallText(daily.next(after: wallDate("2027-03-27 12:00", zone), in: zone), zone) == "2027-03-29 01:30")
        let first = try #require(daily.next(after: wallDate("2026-10-25 00:00", zone), in: zone))
        #expect(first == wallDate("2026-10-25 00:30"))
        #expect(wallText(daily.next(after: first, in: zone), zone) == "2026-10-26 01:30")
    }

    @Test func listsTheTimesOfAStretch() throws {
        let times = try AutomationSchedule("0 */6 * * *").times(after: wallDate("2026-10-28 06:00"), through: wallDate("2026-10-29 00:00"), in: utcZone)
        #expect(times.map { wallText($0) } == ["2026-10-28 12:00", "2026-10-28 18:00", "2026-10-29 00:00"])
    }

    @Test(arguments: [
        ("0 9 * * wed", "At 09:00 on Wednesday"),
        ("30 8 * * 1-5", "At 08:30 on weekdays"),
        ("0 9,17 * * *", "At 09:00 and 17:00"),
        ("*/15 * * * *", "Every 15 minutes"),
        ("* * * * *", "Every minute"),
        ("0 * * * *", "Every hour"),
        ("20 * * * *", "Every hour at minute 20"),
        ("0 */2 * * *", "Every 2 hours"),
        ("0 0 1 * *", "At 00:00 on day 1 of the month"),
        ("0 6 * jan,jul mon", "At 06:00 on Monday in January and July"),
        ("@at 2026-11-05 09:00", "Once, on Thu 5 Nov 2026 at 09:00"),
        ("1,7 9 * * *", "Custom cron schedule"),
        ("@ALWAYS", "Always on"),
        ("@random 1/day", "Once a day at a random time"),
        ("@RANDOM 4/Day GAP 3H", "4 times a day at random times, at least 3 hours apart"),
        ("@random 09:00-21:00 gap 90m 3/day", "3 times a day at random times, at least 1 hour 30 minutes apart, between 09:00 and 21:00"),
    ])
    func saysTheScheduleInWords(schedule: String, words: String) throws {
        #expect(try AutomationSchedule(schedule).words == words)
    }

    @Test(arguments: [
        ("0 9 * *", "5 fields"), ("60 9 * * *", "minute"), ("0 24 * * *", "hour"), ("0 9 * * funday", "day-of-week"),
        ("*/0 * * * *", "step"), ("0 9 5-1 * *", "low to high"), ("@sometimes", "unknown schedule"), ("@at tomorrow", "@at"),
        ("@at 2026-02-30 09:00", "@at"), ("@in 20m", "@in"), ("@random", "runs a day"), ("@random 0/day", "@random 4/day gap 3h"),
        ("@random 4/day gap 24h", "shorter than a day"), ("@random 4/day 21:00-09:00", "part of the day"), ("@random 4/day often", "often"),
        ("@random 4/day gap 8h", "cannot fit 4 runs that are 8 hours apart into a day"), ("@random 2/day gap 3h 09:00-12:00", "into 09:00-12:00"),
    ])
    func anErrorNamesTheProblem(schedule: String, part: String) {
        let error = #expect(throws: AutomationError.self) { try AutomationSchedule(schedule) }
        #expect(error?.message.contains(part) == true, "\(error?.message ?? "")")
    }

    @Test(arguments: [
        ("@in 20m", "@at 2026-10-29 14:27:13"), ("@in 1h 30m", "@at 2026-10-29 15:37:13"), ("@IN 2 Days", "@at 2026-10-31 14:07:13"),
        ("0 9 * * wed", "0 9 * * wed"),
    ])
    func aTimeFromNowIsSavedAsADate(schedule: String, saved: String) throws {
        #expect(try AutomationSchedule.resolved(schedule, now: wallDate("2026-10-29 14:07:13"), in: utcZone) == saved)
    }

    @Test(arguments: ["@in", "@in 0m", "@in 20", "@in m", "@in 20 parsecs", "@in -5m", "@in 99999999999999999999s", "@in 10000d"])
    func aBadTimeFromNowIsRefused(schedule: String) {
        #expect(throws: AutomationError.self) { try AutomationSchedule.resolved(schedule, now: Date(), in: utcZone) }
    }
}

struct RandomTimesTests {
    private func picked(_ schedule: String, now: String, ended: String? = nil, started: [String] = [], roll: Double) throws -> String? {
        guard case .random(let times) = try AutomationSchedule(schedule) else { return nil }
        return wallText(times.pick(now: wallDate(now), lastEnd: ended.map { wallDate($0) }, started: started.map { wallDate($0) }, roll: roll, in: utcZone))
    }

    @Test func theFirstTimeLeavesRoomForTheOthers() throws {
        // 4 runs, 3 gaps of 3 hours: the first one starts by 14:59
        #expect(try picked("@random 4/day gap 3h", now: "2026-10-28 00:00", roll: 0) == "2026-10-28 00:01")
        #expect(try picked("@random 4/day gap 3h", now: "2026-10-28 00:00", roll: 1) == "2026-10-28 14:59")
        #expect(try picked("@random 4/day gap 3h", now: "2026-10-28 00:00", roll: 0.5) == "2026-10-28 02:24")
        #expect(try picked("@random 1/day", now: "2026-10-28 00:00", roll: 0.5) == "2026-10-28 12:00")
    }

    @Test func theNextTimeWaitsForTheGapAfterTheLastEnd() throws {
        let (schedule, started) = ("@random 4/day gap 3h", ["2026-10-28 08:00"])
        #expect(try picked(schedule, now: "2026-10-28 08:30", ended: "2026-10-28 08:30", started: started, roll: 0) == "2026-10-28 11:30")
        #expect(try picked(schedule, now: "2026-10-28 08:30", ended: "2026-10-28 08:30", started: started, roll: 1) == "2026-10-28 17:59")
        #expect(try picked(schedule, now: "2026-10-28 13:10", ended: "2026-10-28 08:30", started: started, roll: 0) == "2026-10-28 13:11")
    }

    @Test func aDayThatHasItsRunsGetsNoMore() throws {
        #expect(try picked("@random 1/day", now: "2026-10-28 10:05", ended: "2026-10-28 10:05", started: ["2026-10-28 10:00"], roll: 0) == "2026-10-29 00:00")
        let started = ["2026-10-28 01:00", "2026-10-28 07:00", "2026-10-28 15:00", "2026-10-28 22:50"]
        #expect(try picked("@random 4/day gap 3h", now: "2026-10-28 23:00", ended: "2026-10-28 23:00", started: started, roll: 0) == "2026-10-29 02:00")
    }

    @Test func aLateDayHasFewerRuns() throws {
        #expect(try picked("@random 4/day gap 3h", now: "2026-10-28 22:00", roll: 1) == "2026-10-28 23:59")
        #expect(try picked("@random 4/day gap 3h", now: "2026-10-28 18:00", roll: 1) == "2026-10-28 20:59")
    }

    @Test func timesStayInTheirPartOfTheDay() throws {
        let schedule = "@random 2/day gap 2h 09:00-21:00"
        #expect(try picked(schedule, now: "2026-10-28 07:00", roll: 0) == "2026-10-28 09:00")
        #expect(try picked(schedule, now: "2026-10-28 07:00", roll: 1) == "2026-10-28 18:59")
        #expect(try picked(schedule, now: "2026-10-28 21:30", roll: 0) == "2026-10-29 09:00")
    }

    @Test func aTimeIsAWholeMinuteAfterNow() throws {
        #expect(try picked("@random 1/day", now: "2026-10-28 14:07:13", roll: 0) == "2026-10-28 14:08")
        #expect(try picked("@random 4/day gap 3h", now: "2026-10-28 14:07:13", ended: "2026-10-28 12:30:20", started: ["2026-10-28 12:00"], roll: 0)
            == "2026-10-28 15:31")
    }

    @Test(arguments: [0, 50])
    func sixtyDaysKeepTheirGaps(minutes: Int) throws {
        guard case .random(let times) = try AutomationSchedule("@random 4/day gap 3h") else { return }
        var seed: UInt64 = 42
        var now = wallDate("2026-10-28 00:00")
        var runs: [(start: Date, end: Date)] = []
        while now < wallDate("2026-12-27 00:00") {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let roll = Double(seed >> 11) / Double(UInt64(1) << 53)
            let start = try #require(times.pick(now: now, lastEnd: runs.last?.end, started: runs.map(\.start), roll: roll, in: utcZone))
            #expect(start > now)
            now = start.addingTimeInterval(Double(minutes) * 60)
            runs.append((start, now))
        }
        #expect(zip(runs, runs.dropFirst()).allSatisfy { $1.start.timeIntervalSince($0.end) >= 3 * 3600 })
        let days = Dictionary(grouping: runs) { WallTime($0.start, in: utcZone).midnight.seconds }.mapValues(\.count)
        #expect(days.values.allSatisfy { (1...4).contains($0) })
        #expect(runs.count >= (minutes == 0 ? 240 : 180))
    }
}

import Foundation
import Testing
@testable import agtermCore

struct AutomationCalendarTests {
    private let day = wallDate("2026-12-09 00:00")
    private let now = wallDate("2026-12-09 12:00")

    private func run(_ id: String, _ start: String, minutes: Double? = 1, _ status: AutomationRun.Status = .succeeded) -> AutomationRun {
        let start = wallDate(start).timeIntervalSince1970
        return AutomationRun(id: id, job: AutomationRun.job(ofRun: id), trigger: .schedule, status: status, dueAt: start, queuedAt: start,
                             startedAt: status == .skipped ? nil : start, endedAt: minutes.map { start + $0 * 60 })
    }

    private func node(_ id: String, _ schedule: String, next: String?, enabled: Bool = true) -> AutomationNode {
        AutomationNode(job: AutomationJob(id: id, schedule: schedule, kind: .shell, command: "true", dir: "/", enabled: enabled), words: "",
                       nextRun: next.map { wallDate($0).timeIntervalSince1970 })
    }

    private func marks(_ nodes: [AutomationNode], _ runs: [AutomationRun] = [], paused: Bool = false) -> [AutomationMark] {
        AutomationCalendar.marks(nodes: nodes, runs: runs, during: day ..< day.addingTimeInterval(86_400), now: now, paused: paused, in: utcZone)
    }

    @Test func showsPastRunsAndPlannedTimes() {
        let nodes = [node("a", "0 9,18 * * *", next: "2026-12-09 18:00"), node("off", "0 13 * * *", next: "2026-12-09 13:00", enabled: false)]
        let found = marks(nodes, [run("a.1", "2026-12-09 09:00"), run("a.0", "2026-12-08 09:00"), run("a.2", "2026-12-09 10:00", .skipped)])
        #expect(found.map(\.state) == [.ok, .planned])
        #expect(found.map { wallText($0.start) } == ["2026-12-09 09:00", "2026-12-09 18:00"])
    }

    @Test func aTimeTakenByAnEarlyRunIsNotPlanned() {
        #expect(marks([node("a", "0 18 * * *", next: "2026-12-10 18:00")]).isEmpty)
    }

    @Test func aPauseHidesThePlan() {
        #expect(marks([node("a", "0 18 * * *", next: "2026-12-09 18:00")], paused: true).isEmpty)
    }

    @Test func aRandomJobShowsTheOneTimeThatIsChosen() {
        #expect(marks([node("a", "@random 4/day gap 3h", next: "2026-12-09 15:21")]).map { wallText($0.start) } == ["2026-12-09 15:21"])
    }

    @Test func aFrequentJobHasItsOwnLineAndItsFailuresStayInTheGrid() {
        let runs = (0 ..< 12).map { run("sync.\($0)", "2026-12-09 11:\(WallTime.padded($0 * 5))", $0 == 3 ? .failed : .succeeded) }
        let calendar = AutomationCalendar(marks([node("sync", "*/5 * * * *", next: "2026-12-09 12:05"), node("a", "0 18 * * *", next: "2026-12-09 18:00")], runs))
        #expect(calendar.lines.map(\.job) == ["sync"])
        #expect(calendar.lines[0].marks.count == 12 + 143)
        #expect(calendar.grid.map(\.id).sorted() == ["a@\(Int(wallDate("2026-12-09 18:00").timeIntervalSince1970))", "sync.3"])
    }

    @Test func overlappingBlocksShareTheWidth() {
        let found = AutomationBlock.blocks([
            AutomationMark(id: "a", job: "a", state: .ok, start: wallDate("2026-12-09 09:00"), end: wallDate("2026-12-09 11:00")),
            AutomationMark(id: "b", job: "b", state: .ok, start: wallDate("2026-12-09 09:30"), end: wallDate("2026-12-09 09:31")),
            AutomationMark(id: "c", job: "c", state: .ok, start: wallDate("2026-12-09 10:30"), end: wallDate("2026-12-09 10:31")),
            AutomationMark(id: "d", job: "d", state: .planned, start: wallDate("2026-12-09 23:59")),
        ], day: day, now: now)
        #expect(found.map(\.lane) == [0, 1, 1, 0])
        #expect(found.map(\.lanes) == [2, 2, 2, 1])
        #expect(found[1].bottom - found[1].top == 45)
        #expect(found[3].bottom == 24 * 60)
    }

    @Test func aRunningBlockGrowsUntilNow() {
        let mark = AutomationMark(id: "a", job: "a", state: .running, start: wallDate("2026-12-09 09:00"))
        #expect(AutomationBlock.blocks([mark], day: day, now: now)[0].bottom == 12 * 60)
    }

    @Test func aWeekBeginsOnMonday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utcZone
        for date in ["2026-12-07 00:00", "2026-12-13 23:59"] {
            let week = AutomationCalendar.week(of: wallDate(date), calendar: calendar)
            #expect(week.count == 7)
            #expect(wallText(week.first) == "2026-12-07 00:00")
        }
    }

    @Test func goodRunsOfABusyDayAreOneLine() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utcZone
        let busy = (0 ..< 10).reversed().map { run("sync.\($0)", "2026-12-09 11:\(WallTime.padded($0 * 5))", $0 == 3 ? .failed : .succeeded) }
        let lines = AutomationRunLine.lines(busy + [run("a.1", "2026-12-09 09:00")], calendar: calendar)
        #expect(lines.map(\.id) == ["sync@\(Int(day.timeIntervalSince1970))", "sync.3", "a.1"])
        guard case .day(_, _, let runs, let failed) = lines[0] else { return }
        #expect(runs.count == 10 && failed == 1)
    }
}

struct AutomationTextTests {
    private let now = wallDate("2026-12-09 12:00")

    @Test(arguments: [(0.42, "0.4 s"), (12, "12 s"), (185, "3 min 5 s"), (120, "2 min"), (3725, "1 h 2 min"), (7210, "2 h"), (-1, "0.0 s")])
    func saysHowLongItTook(seconds: Double, text: String) { #expect(AutomationText.duration(seconds) == text) }

    @Test(arguments: [("2026-12-09 17:40", "17:40"), ("2026-12-10 09:00", "tomorrow 09:00"), ("2026-12-08 18:00", "yesterday 18:00"),
                      ("2026-12-12 09:00", "Sat 09:00"), ("2026-11-05 09:00", "5 Nov 09:00")])
    func saysWhen(date: String, text: String) { #expect(AutomationText.when(wallDate(date), now: now, in: utcZone) == text) }

    @Test func saysHowARunEnded() {
        func text(_ status: AutomationRun.Status, _ change: (inout AutomationRun) -> Void = { _ in }) -> String {
            var run = AutomationRun(id: "a.1", job: "a", trigger: .schedule, status: status, queuedAt: 0)
            change(&run)
            return AutomationText.result(run)
        }
        #expect(text(.succeeded) == "OK")
        #expect(text(.succeeded) { $0.report = .init(failed: false, note: "3 new issues") } == "OK: 3 new issues")
        #expect(text(.succeeded) { $0.report = .init(failed: true) } == "Reported an error")
        #expect(text(.failed) { $0.exitCode = 2 } == "Failed: exit code 2")
        #expect(text(.failed) { $0.message = "no such folder" } == "Failed: no such folder")
        #expect(text(.canceled) { $0.message = AutomationText.canceled } == "Stopped by you")
        #expect(text(.skipped) { $0.message = "the run before it is not over" } == "Not started: the run before it is not over")
    }

    @Test func summarizesTheJobs() {
        var status = AutomationStatus(jobs: 7, running: 1, queued: 0, paused: false, maxConcurrent: 2, logBudget: 1024, logBytes: 0, nextJob: "ci",
                                      nextRun: wallDate("2026-12-09 17:40").timeIntervalSince1970, folder: "/")
        #expect(AutomationText.summary(status, now: now, in: utcZone) == "7 jobs · 1 running · next: ci, 17:40")
        status.monitors = 2
        #expect(AutomationText.summary(status, now: now, in: utcZone) == "7 jobs · 2 always on · 1 running · next: ci, 17:40")
        (status.paused, status.running, status.monitors, status.jobs) = (true, 0, 0, 1)
        #expect(AutomationText.summary(status, now: now, in: utcZone) == "1 job · paused")
    }
}

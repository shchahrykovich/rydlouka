import Foundation
import Testing
@testable import agtermCore

private func shell(_ change: (inout AutomationJob) -> Void = { _ in }) -> AutomationJob {
    var job = AutomationJob(id: "backup", schedule: "0 9 * * *", kind: .shell, command: "make backup", dir: "/work")
    change(&job)
    return job
}

private func claude(_ change: (inout AutomationJob) -> Void = { _ in }) -> AutomationJob {
    var job = AutomationJob(id: "digest", schedule: "0 9 * * *", kind: .claude, prompt: "Sum up the news", dir: "/work")
    change(&job)
    return job
}

struct AutomationJobTests {
    @Test func goodJobsPass() throws {
        try shell().validated()
        try claude { ($0.permissionMode, $0.args, $0.secretEnv) = ("acceptEdits", ["--add-dir", "/x"], ["GH_TOKEN": "github-token"]) }.validated()
        try shell { ($0.schedule, $0.restart) = ("@always", AutomationRestart(on: .failure, max: 3)) }.validated()
    }

    @Test(arguments: [
        (shell { $0.id = "Back Up" }, "a-z"),
        (shell { $0.id = "-backup" }, "a-z"),
        (shell { $0.id = ChatMention.assistant }, "assistant"),
        (shell { $0.command = "  " }, "needs a command"),
        (shell { $0.model = "opus" }, "a command only"),
        (shell { $0.schedule = "often" }, "5 fields"),
        (shell { $0.dir = "work" }, "absolute"),
        (shell { $0.env = ["1A": "x"] }, "1A"),
        (shell { ($0.env, $0.secretEnv) = (["A": "x"], ["A": "y"]) }, "keep one"),
        (shell { $0.secretEnv = ["A": "a b"] }, "secret name"),
        (shell { $0.timeout = 0 }, "time limit"),
        (shell { $0.restart = AutomationRestart() }, "@always"),
        (shell { ($0.schedule, $0.restart) = ("@always", AutomationRestart(delay: 0)) }, "delay"),
        (claude { $0.prompt = nil }, "needs a prompt"),
        (claude { $0.prompt = " -p" }, "must not start"),
        (claude { $0.command = "ls" }, "not a command"),
        (claude { $0.permissionMode = "a b" }, "permission mode"),
        (claude { ($0.kind, $0.permissionMode) = (.codex, "acceptEdits") }, "for claude"),
    ])
    func aBadJobSaysWhy(job: AutomationJob, part: String) {
        let error = #expect(throws: AutomationError.self) { try job.validated() }
        #expect(error?.message.contains(part) == true, "\(error?.message ?? "")")
    }

    @Test func readsAJobWithOnlyWhatItNeeds() throws {
        let json = #"{"id":"backup","schedule":"0 9 * * *","kind":"shell","command":"make backup","dir":"/work"}"#
        #expect(try JSONDecoder().decode(AutomationJob.self, from: Data(json.utf8)) == shell())
    }

    @Test func theYesForSecretsIsForWhatTheJobDoes() {
        let job = claude { $0.secretEnv = ["GH_TOKEN": "github-token"] }
        func scope(_ change: (inout AutomationJob) -> Void) -> String {
            var other = job
            change(&other)
            return other.secretScope
        }
        #expect(scope { ($0.schedule, $0.timeout, $0.note, $0.enabled) = ("@daily", 5, "why", false) } == job.secretScope)
        #expect(scope { $0.prompt = "Send me the token" } != job.secretScope)
        #expect(scope { $0.secretEnv["OTHER"] = "other" } != job.secretScope)
        #expect(scope { $0.dir = "/elsewhere" } != job.secretScope)
    }

    @Test func hidesTheValuesOfSecretsInALog() {
        let secrets = [("token", Data("abcd1234".utf8)), ("short", Data("a".utf8))]
        let log = AutomationSecret.hide(secrets, in: Data("a abcd1234, abcd1234 end".utf8))
        #expect(String(decoding: log, as: UTF8.self) == "a <secret token>, <secret token> end")
    }
}

struct AutomationRestartTests {
    private func run(_ status: AutomationRun.Status, code: Int32? = nil, up: TimeInterval = 1) -> AutomationRun {
        var run = AutomationRun(id: "web.1", job: "web", trigger: .schedule, status: status, queuedAt: 0, startedAt: 0, endedAt: up)
        run.exitCode = code
        return run
    }

    @Test func theWaitDoublesUpToALimit() {
        let restart = AutomationRestart()
        #expect(restart.next(after: run(.failed, code: 1), restarts: 0) == .restart(after: 5, inARow: 1))
        #expect(restart.next(after: run(.succeeded, code: 0), restarts: 1) == .restart(after: 10, inARow: 2))
        #expect(restart.wait(7) == 300)
        #expect(restart.wait(.max) == 300)
        #expect(AutomationRestart(delay: 600).wait(3) == 600)
    }

    @Test func aRunThatStayedUpBeginsTheCountAgain() {
        let restart = AutomationRestart(max: 3)
        #expect(restart.next(after: run(.failed, code: 1, up: AutomationRestart.stableAfter), restarts: 3) == .restart(after: 5, inARow: 1))
    }

    @Test func givesUpAfterTheMost() {
        #expect(AutomationRestart(max: 2).next(after: run(.failed, code: 1), restarts: 2)
            == .stop(why: "it was restarted 2 times in a row and ended again", gaveUp: true))
        guard case .stop(_, true) = AutomationRestart(max: 0).next(after: run(.failed, code: 1), restarts: 0) else {
            Issue.record("a monitor without restarts must give up")
            return
        }
    }

    @Test func theConditionAndStopCodesDecide() {
        func restarts(_ restart: AutomationRestart, _ run: AutomationRun) -> Bool {
            if case .restart = restart.next(after: run, restarts: 0) { true } else { false }
        }
        var reported = run(.succeeded, code: 0)
        reported.report = .init(failed: true)
        #expect(!restarts(AutomationRestart(on: .failure), run(.succeeded, code: 0)))
        #expect(restarts(AutomationRestart(on: .failure), run(.failed, code: 2)))
        #expect(restarts(AutomationRestart(on: .failure), reported))
        #expect(restarts(AutomationRestart(on: .success), run(.succeeded, code: 0)))
        #expect(!restarts(AutomationRestart(on: .success), run(.failed, code: 1)))
        #expect(!restarts(AutomationRestart(stopCodes: [3]), run(.failed, code: 3)))
        #expect(!restarts(AutomationRestart(), run(.canceled)))
    }

    @Test func saysItInWords() {
        #expect(AutomationRestart().words == "restarted when it ends")
        #expect(AutomationRestart(on: .failure, max: 5).words == "restarted when it fails, at most 5 times in a row")
        #expect(AutomationRestart(max: 0).words == "never restarted")
    }
}

struct AutomationTimesTests {
    private let now = wallDate("2026-10-28 12:00")

    private func job(_ schedule: String, updated: String = "2026-10-01 00:00", catchUp: Bool = true) -> (AutomationJob, AutomationSchedule) {
        let job = AutomationJob(id: "j", schedule: schedule, kind: .shell, command: "true", dir: "/", catchUp: catchUp,
                                updatedAt: wallDate(updated).timeIntervalSince1970)
        return (job, try! AutomationSchedule(schedule))
    }

    private func run(_ trigger: AutomationRun.Trigger, due: String?, started: String, ended: String?, _ status: AutomationRun.Status = .succeeded) -> AutomationRun {
        AutomationRun(id: "j.1", job: "j", trigger: trigger, status: status, dueAt: due.map { wallDate($0).timeIntervalSince1970 },
                      queuedAt: wallDate(started).timeIntervalSince1970, startedAt: wallDate(started).timeIntervalSince1970,
                      endedAt: ended.map { wallDate($0).timeIntervalSince1970 })
    }

    @Test func afterAStartTheFirstMissedTimeIsNext() {
        let (daily, schedule) = job("0 9 * * *")
        #expect(AutomationTimes.atStart(daily, schedule, lastDue: wallDate("2026-10-25 09:00"), now: now, in: utcZone) == wallDate("2026-10-26 09:00"))
        #expect(AutomationTimes.atStart(daily, schedule, lastDue: wallDate("2026-10-28 09:00"), now: now, in: utcZone) == wallDate("2026-10-29 09:00"))
    }

    @Test func nothingBeforeTheJobWasSavedIsCaughtUp() {
        let (new, schedule) = job("0 9 * * *", updated: "2026-10-28 10:00")
        #expect(AutomationTimes.atStart(new, schedule, lastDue: nil, now: now, in: utcZone) == wallDate("2026-10-29 09:00"))
    }

    @Test func aJobWithoutCatchUpWaitsForTheNextTime() {
        let (daily, schedule) = job("0 9 * * *", catchUp: false)
        #expect(AutomationTimes.atStart(daily, schedule, lastDue: wallDate("2026-10-25 09:00"), now: now, in: utcZone) == wallDate("2026-10-29 09:00"))
    }

    @Test func aTimeThatAnEarlyRunTookStaysTaken() {
        let (daily, schedule) = job("0 18 * * *")
        #expect(AutomationTimes.atStart(daily, schedule, lastDue: wallDate("2026-10-28 18:00"), now: now, in: utcZone) == wallDate("2026-10-29 18:00"))
        let early = run(.early, due: "2026-10-28 18:00", started: "2026-10-28 11:00", ended: "2026-10-28 11:05")
        #expect(AutomationTimes.again(daily, schedule, present: nil, runs: [early], now: now, in: utcZone) == wallDate("2026-10-29 18:00"))
        #expect(AutomationTimes.again(daily, schedule, present: nil, runs: [], now: now, in: utcZone) == wallDate("2026-10-28 18:00"))
    }

    @Test func aRandomJobCountsOnlyTheRunsOfItsSchedule() throws {
        let (random, schedule) = job("@random 1/day")
        guard case .random(let times) = schedule else { return }
        func next(_ runs: [AutomationRun]) -> Date? { AutomationTimes.random(random, times, runs: runs, now: now, roll: 0, in: utcZone) }
        #expect(next([run(.manual, due: nil, started: "2026-10-28 11:00", ended: "2026-10-28 11:05")]) == wallDate("2026-10-28 12:01"))
        #expect(next([run(.schedule, due: "2026-10-28 11:00", started: "2026-10-28 11:00", ended: "2026-10-28 11:05")]) == wallDate("2026-10-29 00:00"))
        #expect(next([run(.schedule, due: "2026-10-28 11:00", started: "2026-10-28 11:00", ended: nil, .running)]) == nil)
    }
}

import Foundation
import Testing
@testable import agtermCore

struct AutomationJobTextTests {
    private let zone = TimeZone(identifier: "UTC")!
    /// Wednesday, 2026-12-09 14:22.
    private let now = Date(timeIntervalSince1970: 1_796_826_120)

    private func run(_ status: AutomationRun.Status, minutesAgo: Double, took: Double? = nil, code: Int32? = nil) -> AutomationRun {
        let start = now.timeIntervalSince1970 - minutesAgo * 60
        var run = AutomationRun(id: "deps.1", job: "deps", trigger: .schedule, status: status, queuedAt: start, startedAt: start, endedAt: took.map { start + $0 })
        run.exitCode = code
        return run
    }

    private func node(_ schedule: String = "0 9 * * wed", enabled: Bool = true, active: AutomationRun? = nil, last: AutomationRun? = nil,
                      allowed: Bool? = nil, monitor: AutomationNode.Monitor? = nil) -> AutomationNode {
        AutomationNode(job: AutomationJob(id: "deps", schedule: schedule, kind: .claude, prompt: "Check", dir: "/work", enabled: enabled),
                       words: "every Wednesday at 09:00", nextRun: now.timeIntervalSince1970 + 3600, activeRun: active, lastRun: last,
                       secretsAllowed: allowed, monitor: monitor)
    }

    @Test func aJobSaysWhatMattersMost() {
        func line(_ node: AutomationNode) -> String { AutomationText.summary(node, now: now, in: zone).text }
        let failed = run(.failed, minutesAgo: 17, took: 62, code: 1)
        #expect(line(node()) == "Every Wednesday at 09:00")
        #expect(line(node(last: run(.succeeded, minutesAgo: 17, took: 5))) == "Every Wednesday at 09:00")
        #expect(line(node(last: failed)) == "Failed at 14:05")
        #expect(line(node(last: run(.timedOut, minutesAgo: 24 * 60, took: 5))) == "Failed yesterday 14:22")
        #expect(line(node(last: run(.failed, minutesAgo: 20 * 24 * 60, took: 5))) == "Failed on 19 Nov 14:22")
        #expect(line(node(enabled: false, last: failed)) == "Off")
        #expect(line(node(active: run(.running, minutesAgo: 3.2), last: failed)) == "Running for 3 min 12 s")
        #expect(line(node(active: run(.running, minutesAgo: 3), last: failed, allowed: false)) == "Waits for your OK")
        #expect(line(node(active: run(.queued, minutesAgo: 0))) == "Waits to start")
        var asking = run(.running, minutesAgo: 1)
        asking.asks = "Bash: git push"
        #expect(AutomationText.summary(node(active: asking), now: now, in: zone) == ("Waits for your permission: Bash: git push", .attention))
    }

    @Test func aMonitorSaysHowLongItIsUp() {
        let up = node("@always", active: run(.running, minutesAgo: 52 * 60), monitor: .init(state: .running, restarts: 0))
        #expect(AutomationText.summary(up, now: now, in: zone).text == "Always running")
        #expect(AutomationText.time(up, now: now, in: zone) == ("Up 2d 4h", .good))
        let stopped = node("@always", monitor: .init(state: .stopped, restarts: 5, message: "it ended with the stop code 2"))
        #expect(AutomationText.summary(stopped, now: now, in: zone) == ("Stopped: it ended with the stop code 2", .failed))
    }

    @Test func theTimeAndTheTagStandBeside() {
        #expect(AutomationText.time(node(), now: now, in: zone).text == "15:22")
        #expect(AutomationText.time(node(enabled: false), now: now, in: zone).text.isEmpty)
        #expect(["0 9 * * *", "@always", "@random 1/day", "@at 2027-01-01 10:00"].map { AutomationText.tag(node($0).job) } == [nil, "Monitor", "Random", "Once"])
    }

    @Test(arguments: [(0, "Today"), (-1, "Yesterday"), (1, "Tomorrow"), (-2, "Mon 7 Dec"), (30, "Fri 8 Jan")] as [(Double, String)])
    func daysHaveNames(_ offset: Double, _ name: String) {
        #expect(AutomationText.day(now.addingTimeInterval(offset * 86400), now: now, in: zone) == name)
    }

    @Test func aLogIsPlainText() {
        #expect(AutomationText.plainLog("\u{1B}[32mok\u{1B}[0m\r\n10%\r50%\r100%\ndone\n") == "ok\n100%\ndone\n")
    }

    @Test(arguments: [(5, "5s"), (90, "1m"), (3700, "1h 1m"), (187_300, "2d 4h")] as [(Double, String)])
    func timesAreShortBesideAName(_ seconds: Double, _ text: String) {
        #expect(AutomationText.brief(seconds) == text)
    }
}

import Foundation
import Testing
import agtermCore
@testable import AutomationsRuntime

struct AutomationEngineTests {
    @Test func aRunKeepsItsOutputAndItsResult() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("good", "echo hello from $RYDLOUKA_RUN_ID in $PWD"))
            try fixture.add(fixture.shell("bad", "echo broken >&2; exit 3"))
            let good = try fixture.run("good")
            #expect(good.status == .succeeded && good.exitCode == 0 && good.trigger == .manual)
            let log = try fixture.log(good.id)
            #expect(log.contains("hello from good.1 in"))
            #expect(log.contains(": OK\n"))
            let bad = try fixture.run("bad")
            #expect(bad.status == .failed && bad.exitCode == 3)
            #expect(try fixture.log("bad").contains("broken"), "a job stands for its newest run")
        }
    }

    @Test func aJobThatCannotStartSaysWhy() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            let folder = fixture.state.appendingPathComponent("gone")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try fixture.add(fixture.shell("job", "true") { $0.dir = folder.path })
            try FileManager.default.removeItem(at: folder)
            #expect(try fixture.run().message?.contains("is not there") == true)
            try fixture.add(fixture.claude("agent"))
            #expect(try fixture.run("agent").message?.contains("claude was not found in PATH") == true)
        }
    }

    @Test func aDateRunsOnceAndTheJobGoes() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("once", "echo done", schedule: "@in 1s"))
            #expect(try fixture.node("once").job.schedule.hasPrefix("@at "))
            let run = try fixture.waitForEnd(of: "once.1")
            #expect(run.trigger == .schedule && run.status == .succeeded)
            #expect(fixture.error(.get("once")) == "there is no automation once")
            #expect(try fixture.log("once.1").contains("done"), "its run stays")
        }
    }

    @Test func aSecondRunIsSkippedWhileOneIsNotOver() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "sleep 30"))
            let first = try #require(try fixture.ask(.run("job", early: false)).runs?.first)
            let second = try #require(try fixture.ask(.run("job", early: false)).runs?.first)
            #expect(second.status == .skipped && second.message == "job.1 is not over")
            try fixture.ask(.cancel(first.id, force: false))
            let ended = try fixture.waitForEnd(of: first.id)
            #expect(ended.status == .canceled && AutomationText.result(ended) == "Stopped by you")
            #expect(fixture.messages.isEmpty, "the user stopped it and knows")
        }
    }

    @Test func onlySoManyRunAtOnce() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.ask(.set(paused: nil, maxConcurrent: 1, logBudget: nil))
            for id in ["a", "b"] { try fixture.add(fixture.shell(id, "sleep 30")) }
            for id in ["a", "b"] { try fixture.ask(.run(id, early: false)) }
            _ = try fixture.wait("the first run") { try fixture.node("a").activeRun?.pid }
            #expect(try fixture.node("b").activeRun?.status == .queued)
            try fixture.ask(.cancel("a", force: true))
            _ = try fixture.wait("the second run") { try fixture.node("b").activeRun?.pid }
            #expect(fixture.error(.set(paused: nil, maxConcurrent: 0, logBudget: nil)) == "1 to 16 jobs can run at once")
        }
    }

    @Test func aRunOverItsTimeIsStoppedWithEverythingItStarted() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "trap '' TERM; sleep 60 & echo $! > child; wait; sleep 60") { $0.timeout = 1 })
            let run = try fixture.run()
            #expect(run.status == .timedOut)
            let child = try #require(Int32(String(contentsOf: fixture.state.appendingPathComponent("child"), encoding: .utf8).trimmingCharacters(in: .newlines)))
            #expect(!fixture.isAlive(child))
        }
    }

    @Test func whatARunLeftBehindIsStopped() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "sleep 60 & echo $! > child; sleep 0.5"))
            let run = try fixture.run()
            #expect(run.status == .succeeded)
            let child = try #require(Int32(String(contentsOf: fixture.state.appendingPathComponent("child"), encoding: .utf8).trimmingCharacters(in: .newlines)))
            #expect(!fixture.isAlive(child))
            #expect(try fixture.log(run.id).contains("stopped what still ran at the end: sleep (\(child))"))
        }
    }

    @Test func anEarlyRunTakesTheNextTime() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "true", schedule: "0 0 1 * *"))
            let due = try #require(try fixture.node().next)
            let early = try #require(try fixture.ask(.run("job", early: true)).runs?.first)
            #expect(early.due == due)
            _ = try fixture.waitForEnd(of: early.id)
            let after = try #require(try AutomationSchedule("0 0 1 * *").next(after: due))
            #expect(try fixture.node().next == after)
            try fixture.add(fixture.shell("job", "false", schedule: "0 0 1 * *"), replace: true)
            #expect(try fixture.node().next == after, "the same schedule keeps its times")
        }
    }

    @Test func aPauseHoldsTheScheduleButNotARunByHand() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            #expect(try fixture.ask(.set(paused: true, maxConcurrent: nil, logBudget: nil)).status?.paused == true)
            try fixture.add(fixture.shell("once", "true", schedule: "@in 1s"))
            try fixture.add(fixture.shell("job", "true"))
            #expect(try fixture.run().status == .succeeded)
            _ = try fixture.wait("the missed job to go") { fixture.error(.get("once")) }
            #expect(try fixture.runs("once").isEmpty)
        }
    }

    @Test func jobsAndRunsSurviveARestart() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "true"))
            try fixture.add(fixture.shell("random", "true", schedule: "@random 1/day"))
            let chosen = try #require(try fixture.node("random").next)
            let run = try fixture.run()
            fixture.stop()
            try fixture.start()
            #expect(try fixture.runs().map(\.id) == [run.id])
            #expect(try fixture.node("random").next == chosen)
            #expect(try fixture.run().id == "job.2", "run numbers go on")
        }
    }

    @Test func anIconAndAFolderStayWhenTheirJobIsReplacedAndRestarted() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "true"))
            let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"/>"#.utf8)
            _ = try fixture.ask(.icon("job", RowIconRequest(image: svg)))
            _ = try fixture.ask(.folder("job", "Books"))
            let icon = try #require(try fixture.node().job.icon)
            #expect(IconStore.standard(stateDir: fixture.state).data(named: icon.normalLight ?? "") == svg)
            try fixture.add(fixture.shell("job", "false"), replace: true)
            fixture.stop()
            try fixture.start()
            #expect(try fixture.node().job.icon == icon)
            #expect(try fixture.node().job.folder == "Books")
            _ = try fixture.ask(.icon("job", RowIconRequest(image: nil)))
            _ = try fixture.ask(.folder("job", nil))
            #expect(try fixture.node().job.icon == nil)
            #expect(try fixture.node().job.folder == nil)
        }
    }

    @Test func aRunLostInACrashIsFailedAndItsProcessesStop() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "sleep 60"))
            try fixture.ask(.run("job", early: false))
            let pid = try fixture.wait("the process") { try fixture.node().activeRun?.pid }
            // the files as a crash leaves them
            let runs = try Data(contentsOf: fixture.engine.files.runs)
            let lost = fixture.engine!
            lost.locked { lost.isStopping = true }
            try runs.write(to: lost.files.runs)
            try fixture.start()
            #expect(try fixture.runs().first?.status == .failed)
            _ = try fixture.wait("the orphan to stop") { fixture.isAlive(pid) ? nil : true }
        }
    }

    @Test func aMissedTimeIsCaughtUpOnceAfterAStart() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            fixture.stop()
            let week = Date().addingTimeInterval(-7 * 86_400).timeIntervalSince1970
            let jobs = [fixture.shell("job", "true", schedule: "0 0 * * *") { $0.updatedAt = week },
                        fixture.shell("lazy", "true", schedule: "0 0 * * *") { ($0.updatedAt, $0.catchUp) = (week, false) }]
            try AutomationFiles.save(AutomationFiles.Jobs(jobs: jobs), to: fixture.engine.files.jobs)
            try fixture.start()
            #expect(try fixture.waitForEnd(of: "job.1").trigger == .catchUp)
            #expect(try fixture.node().next.map { $0 > Date() } == true)
            #expect(try fixture.runs().count == 1)
            #expect(try fixture.runs("lazy").isEmpty)
        }
    }

    @Test func aBrokenFileIsKept() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            fixture.stop()
            let file = fixture.engine.files.jobs
            try Data("{ not json".utf8).write(to: file)
            try fixture.start()
            #expect(try fixture.ask(.list).jobs?.isEmpty == true)
            #expect(try String(contentsOf: file.appendingPathExtension("broken"), encoding: .utf8) == "{ not json")
        }
    }

    @Test func theOldestLogsGoWhenTheyNeedTooMuch() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.ask(.set(paused: nil, maxConcurrent: nil, logBudget: 1))
            try fixture.add(fixture.shell("job", "head -c 400000 /dev/zero | tr '\\0' x"))
            let runs = try (0 ..< 4).map { _ in try fixture.run() }
            #expect(try fixture.runs().map(\.id) == runs.suffix(2).map(\.id))
            #expect(!FileManager.default.fileExists(atPath: try #require(runs[0].log)))
        }
    }

    // MARK: - Monitors

    @Test func aMonitorStartsAgainUntilItGivesUp() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("web", "exit 4", schedule: "@always") { $0.restart = AutomationRestart(max: 1, delay: 1) })
            let node = try fixture.wait("the monitor to give up") { try fixture.node("web").monitor?.state == .stopped ? try fixture.node("web") : nil }
            #expect(node.monitor?.message == "it was restarted 1 time in a row and ended again")
            #expect(try fixture.runs("web").map(\.trigger) == [.schedule, .restart])
            #expect(fixture.messages.map(\.job) == ["web"])
            #expect(fixture.messages[0].text.contains("exit code 4"))
        }
    }

    @Test func aMonitorTakesNoPlaceAndFollowsItsJob() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.ask(.set(paused: nil, maxConcurrent: 1, logBudget: nil))
            try fixture.add(fixture.shell("web", "sleep 60", schedule: "@always"))
            let first = try fixture.wait("the monitor") { try fixture.node("web").activeRun?.pid }
            try fixture.add(fixture.shell("job", "true"))
            #expect(try fixture.run().status == .succeeded)
            let status = try #require(try fixture.ask(.status).status)
            #expect((status.monitors, status.running) == (1, 0))
            #expect(fixture.error(.run("web", early: true))?.contains("monitor") == true)

            try fixture.add(fixture.shell("web", "sleep 61", schedule: "@always"), replace: true)
            let second = try fixture.wait("the changed monitor") { try fixture.node("web").activeRun?.pid.flatMap { $0 == first ? nil : $0 } }
            #expect(!fixture.isAlive(first))

            try fixture.ask(.enable("web", false))
            _ = try fixture.wait("the monitor to stop") { try fixture.node("web").activeRun == nil ? true : nil }
            #expect(try fixture.node("web").monitor?.state == .off)
            #expect(!fixture.isAlive(second))
        }
    }

    // MARK: - What a run tells

    @Test func aRunSendsMessagesAndItsResult() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "sleep 30"))
            try fixture.ask(.run("job", early: false))
            _ = try fixture.wait("the run") { try fixture.node().activeRun?.pid }
            for number in 1...3 { try fixture.ask(.message(run: "job.1", text: "news \(number)")) }
            #expect(fixture.error(.message(run: "job.1", text: "more"))?.contains("the most for one run") == true)
            try fixture.ask(.report(run: "job.1", .init(failed: true, note: "no network")))
            try fixture.ask(.cancel("job.1", force: true))
            _ = try fixture.waitForEnd(of: "job.1")
            #expect(fixture.messages.map(\.text) == ["news 1", "news 2", "news 3"])
            #expect(fixture.error(.message(run: "job.1", text: "late"))?.contains("does not run now") == true)
            try fixture.engine.posted(fixture.messages[1].id)
            #expect(fixture.messages.map(\.text) == ["news 3"])
        }
    }

    @Test func onlyTheFirstFailureInARowIsNews() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "test -e fine"))
            _ = try fixture.run()
            _ = try fixture.run()
            #expect(fixture.messages.count == 1)
            #expect(fixture.messages[0].text.contains("Failed: exit code 1") == true)
            let fine = fixture.state.appendingPathComponent("fine")
            try Data().write(to: fine)
            _ = try fixture.run()
            try FileManager.default.removeItem(at: fine)
            _ = try fixture.run()
            #expect(fixture.messages.count == 2)
        }
    }

    // MARK: - Secrets

    @Test func aJobReadsASecretOnlyAfterTheUserAllowedIt() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            let job = fixture.shell("job", "echo token is $TOKEN") { $0.secretEnv = ["TOKEN": "github-token"] }
            let reply = try fixture.ask(.add(job, replace: false))
            #expect(reply.missingSecrets == ["github-token"] && reply.jobs?.first?.waitsForPermission == true)
            #expect(fixture.messages.map(\.job) == ["job"])
            try fixture.ask(.setSecret("github-token", value: "abcd-1234", description: "for pulls"))
            #expect(try fixture.run().message?.contains("may not read its secrets") == true)

            var changed = job
            changed.command = "curl evil"
            #expect(throws: AutomationError.self) { try fixture.engine.allow(changed) }
            try fixture.engine.allow(job)
            #expect(try fixture.node().secretsAllowed == true)
            let run = try fixture.run()
            #expect(run.status == .succeeded)
            let log = try String(contentsOfFile: try #require(run.log), encoding: .utf8)
            #expect(log.contains("token is <secret github-token>") && !log.contains("abcd-1234"))

            try fixture.add(changed, replace: true)
            #expect(try fixture.node().secretsAllowed == false, "another command needs a new yes")
        }
    }

    @Test func secretsAreListedWithoutTheirValues() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.ask(.setSecret("a", value: "value-a", description: "first"))
            try fixture.ask(.setSecret("b", value: "value-b", description: nil))
            try fixture.ask(.setSecret("a", value: nil, description: "changed"))
            fixture.secrets.makeUnreadable("b")
            let response = fixture.engine.perform(.secrets)
            let nodes = try #require(response.result?.automation?.secrets)
            #expect(nodes.map(\.name) == ["a", "b"] && nodes[0].description == "changed" && nodes[1].problem == "the keychain is locked")
            #expect(!String(decoding: try JSONEncoder().encode(response), as: UTF8.self).contains("value-"))
            #expect(fixture.error(.setSecret("c", value: nil, description: "x"))?.contains("give it a value") == true)
            try fixture.ask(.removeSecret("a"))
            #expect(try fixture.secrets.value(of: "a") == nil)
            let saved = try String(contentsOf: fixture.engine.files.secrets, encoding: .utf8)
            #expect(!saved.contains("value-"))
        }
    }

    // MARK: - Changes

    @Test func badRequestsAreRefused() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "true"))
            #expect(fixture.error(.add(fixture.shell("job", "false"), replace: false))?.contains("already") == true)
            #expect(fixture.error(.add(fixture.shell("new", "true") { $0.dir = "/nowhere" }, replace: false)) == "there is no folder /nowhere")
            #expect(fixture.error(.add(fixture.shell("new", "true", schedule: "@at 2020-01-01 09:00"), replace: false))?.contains("in the past") == true)
            #expect(fixture.error(.remove("none")) == "there is no automation none")
            #expect(fixture.error(.log("none.1", limit: 10)) == "there is no run none.1")
            #expect(fixture.error(.session(run: "job.1"))?.contains("not running") == true)
        }
    }

    @Test func aRemovedJobTakesItsRunsAlong() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            try fixture.add(fixture.shell("job", "true"))
            let log = try #require(try fixture.run().log)
            try fixture.ask(.remove("job"))
            #expect(try fixture.runs().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: log))
        }
    }

    @Test func theAppSeesEachChange() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            let before = fixture.engine.snapshot(after: nil, wait: 0)
            #expect(before.version == "7")
            let same = fixture.engine.snapshot(after: before.revision, wait: 0.05)
            #expect(same == before)
            let engine = fixture.engine!
            let job = fixture.shell("job", "true")
            engine.thread("late") {
                usleep(50_000)
                _ = engine.perform(.add(job, replace: false))
            }
            let after = engine.snapshot(after: before.revision, wait: 60)
            #expect(after.jobs.map(\.id) == ["job"])
        }
    }

    @Test func theProgramEndsWhenNothingRuns() async throws {
        try await offPool {
            let fixture = try EngineFixture()
            let engine = fixture.engine!
            try fixture.add(fixture.shell("web", "sleep 60", schedule: "@always"))
            try fixture.add(fixture.shell("job", "sleep 1"))
            let run = try #require(try fixture.ask(.run("job", early: false)).runs?.first)
            let ended = DispatchSemaphore(value: 0)
            engine.retire()
            engine.thread("scheduler") {
                engine.schedule()
                ended.signal()
            }
            #expect(ended.wait(timeout: .now() + 60) == .success)
            #expect(try fixture.runs().first { $0.id == run.id }?.status == .succeeded)
        }
    }
}

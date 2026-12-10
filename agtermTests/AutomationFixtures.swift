import Foundation
@testable import agterm
import agtermCore

enum AutomationFixture {
    static func node(_ id: String, _ schedule: String = "0 9 * * *", kind: AutomationJob.Kind = .shell, dir: String = "/tmp", secrets: [String: String] = [:],
                     env: [String: String] = [:], active: AutomationRun? = nil, last: AutomationRun? = nil, allowed: Bool? = nil,
                     monitor: AutomationNode.Monitor? = nil) -> AutomationNode {
        let job = AutomationJob(id: id, schedule: schedule, kind: kind, command: kind == .shell ? "echo \(id)" : nil, prompt: kind == .shell ? nil : "Do \(id)",
                                dir: dir, env: env, secretEnv: secrets)
        let parsed = try? AutomationSchedule(schedule)
        return AutomationNode(job: job, words: parsed?.words ?? "", nextRun: parsed?.next(after: Date())?.timeIntervalSince1970, activeRun: active, lastRun: last,
                              secretsAllowed: allowed, monitor: monitor)
    }

    static func run(_ id: String, _ status: AutomationRun.Status, at start: Date = Date(), session: String? = nil) -> AutomationRun {
        let start = start.timeIntervalSince1970
        var run = AutomationRun(id: id, job: AutomationRun.job(ofRun: id), trigger: .schedule, status: status, queuedAt: start, startedAt: start,
                                endedAt: status.isFinished ? start + 60 : nil)
        run.session = session
        return run
    }

    static func snapshot(_ jobs: [AutomationNode] = [], runs: [AutomationRun] = [], messages: [AutomationMessage] = [], version: String = "1",
                         revision: Int = 1) -> AutomationSnapshot {
        AutomationSnapshot(revision: revision, version: version,
                           status: AutomationStatus(jobs: jobs.count, running: 0, queued: 0, paused: false, maxConcurrent: 2, logBudget: 1024, logBytes: 0, folder: "/tmp"),
                           jobs: jobs, runs: runs, secrets: [], messages: messages)
    }
}

/// A background program that never answers.
@MainActor
final class SilentProgram: AutomationProgram {
    private(set) var starts = 0
    var refusal: AutomationError?
    var needsApproval: Bool { refusal != nil }

    func start() throws {
        starts += 1
        if let refusal { throw refusal }
    }

    func startAgain() throws { try start() }
}

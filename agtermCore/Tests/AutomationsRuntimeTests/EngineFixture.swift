import Foundation
import Testing
import agtermCore
@testable import AutomationsRuntime

/// Secrets in memory, so that no test touches a keychain.
final class MemorySecrets: SecretValues, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    private var unreadable: Set<String> = []

    func value(of name: String) throws -> Data? {
        try lock.withLock {
            if unreadable.contains(name) { throw AutomationError("the keychain is locked") }
            return values[name]
        }
    }

    func set(_ value: Data, for name: String) { lock.withLock { values[name] = value } }
    func remove(_ name: String) { lock.withLock { values[name] = nil } }
    func makeUnreadable(_ name: String) { lock.withLock { _ = unreadable.insert(name) } }
}

/// An engine with its scheduler in a folder of its own.
final class EngineFixture: @unchecked Sendable {
    static let zmx = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("agterm/Resources/zmx/zmx").path
    static let hasZmx = FileManager.default.isExecutableFile(atPath: zmx)

    let state: URL
    let secrets = MemorySecrets()
    private(set) var engine: AutomationEngine!
    private let terminals: Bool

    /// `claude` is the text of a shell script that stands for Claude Code.
    init(terminals: Bool = false, claude: String? = nil) throws {
        state = URL(fileURLWithPath: "/tmp/ra-\(UUID().uuidString.prefix(8))", isDirectory: true)
        self.terminals = terminals
        let tools = state.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        if let claude {
            let file = tools.appendingPathComponent("claude")
            try Data("#!/bin/sh\n\(claude)\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try start()
    }

    func start() throws {
        let environment = RunEnvironment(["SHELL": "/bin/sh", "HOME": state.path], tools: nil, path: state.path + "/bin:/usr/bin:/bin")
        let engine = try AutomationEngine(.init(state: state, version: "7", environment: environment, secrets: secrets, zmx: terminals ? Self.zmx : nil,
                                                cli: "ctl", startGrace: 2, typingGrace: 3, stopGrace: 1))
        self.engine = engine
        engine.thread("scheduler") { engine.schedule() }
    }

    func stop() { engine.shutdown() }

    deinit {
        engine?.shutdown()
        try? FileManager.default.removeItem(at: state)
        try? FileManager.default.removeItem(atPath: AutomationPlace.terminals(inState: state))
    }

    func shell(_ id: String = "job", _ command: String, schedule: String = "0 0 1 1 *", change: (inout AutomationJob) -> Void = { _ in }) -> AutomationJob {
        var job = AutomationJob(id: id, schedule: schedule, kind: .shell, command: command, dir: state.path)
        change(&job)
        return job
    }

    func claude(_ id: String = "job", change: (inout AutomationJob) -> Void = { _ in }) -> AutomationJob {
        var job = AutomationJob(id: id, schedule: "0 0 1 1 *", kind: .claude, prompt: "do it", dir: state.path)
        change(&job)
        return job
    }

    @discardableResult
    func ask(_ command: AutomationCommand) throws -> AutomationReply {
        let response = engine.perform(command)
        guard response.ok else { throw AutomationError(response.error ?? "") }
        return try #require(response.result?.automation)
    }

    func error(_ command: AutomationCommand) -> String? { engine.perform(command).error }

    func add(_ job: AutomationJob, replace: Bool = false) throws { try ask(.add(job, replace: replace)) }

    func node(_ id: String = "job") throws -> AutomationNode { try #require(try ask(.get(id)).jobs?.first) }

    /// Oldest first.
    func runs(_ job: String = "job") throws -> [AutomationRun] { try #require(try ask(.runs(job: job, limit: 100)).runs).reversed() }

    func log(_ run: String) throws -> String { try #require(try ask(.log(run, limit: AutomationCommand.defaultLog)).log) }

    var messages: [AutomationMessage] { engine.snapshot(after: nil, wait: 0).messages }

    /// Looks until `find` gives something; a slow machine needs the long limit.
    func wait<Value>(_ what: String, for find: () throws -> Value?) throws -> Value {
        let end = Date().addingTimeInterval(60)
        while Date() < end {
            if let found = try find() { return found }
            usleep(20_000)
        }
        Issue.record("waited too long for \(what)")
        throw AutomationError("waited too long for \(what)")
    }

    func waitForEnd(of run: String) throws -> AutomationRun {
        try wait("the end of \(run)") { try ask(.runs(job: nil, limit: 100)).runs?.first { $0.id == run && $0.status.isFinished } }
    }

    /// Runs the job now and waits for its end.
    func run(_ job: String = "job") throws -> AutomationRun {
        try waitForEnd(of: #require(try ask(.run(job, early: false)).runs?.first).id)
    }

    func isAlive(_ pid: Int32) -> Bool { RunProcesses.Info(pid).map { !$0.isZombie } ?? false }
}

/// Runs a blocking test body away from the few threads that all tests share.
func offPool(_ body: @escaping @Sendable () throws -> Void) async throws {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
        let work: @Sendable () -> Void = { done.resume(with: Result { try body() }) }
        Thread(block: work).start()
    }
}

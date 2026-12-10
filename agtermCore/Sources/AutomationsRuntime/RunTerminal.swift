import ClaudeUsage
import Foundation
import agtermCore

/// The zmx session a Claude Code job runs in, so that the user can open it, watch and type while it works. zmx forgets a session when its
/// program ends, so a small shell around the program writes its exit code to a file and stays until the screen is read.
struct RunTerminal: Sendable {
    /// What is left of a finished session after a scheduler that ended in between.
    private static let stay = 10

    let zmx: String
    /// `ZMX_DIR`, away from the app's own sessions.
    let folder: String
    let name: String
    private let files: URL

    /// `files` is the path of the run's log without its extension.
    init(zmx: String, folder: String, name: String, files: URL) {
        self.zmx = zmx
        self.folder = folder
        self.name = name
        self.files = files
    }

    private var events: URL { files.appendingPathExtension("events") }
    private var exit: URL { files.appendingPathExtension("exit") }

    private func call(_ arguments: [String], environment: [String: String] = [:], in directory: String = "/") -> String? {
        RunProgram.output([zmx] + arguments, environment: environment.merging(["ZMX_DIR": folder]) { $1 }, folder: directory)
    }

    /// The pid of its first process, or nil when it did not start.
    func start(_ arguments: [String], in directory: String, environment: [String: String]) -> Int32? {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        close()
        forget()
        var environment = environment.merging(ScheduledAgent.terminalVariables) { $1 }
        environment[ScheduledAgent.eventsVariable] = events.path
        environment["RYDLOUKA_RUN_EXIT"] = exit.path
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        let script = "trap : TERM; \"$@\"; printf %s \"$?\" > \"$RYDLOUKA_RUN_EXIT\"; sleep \(Self.stay)"
        guard call(["attach", "--detached", name, "/bin/sh", "-c", script, "sh"] + arguments, environment: environment, in: directory) != nil else { return nil }
        return record?.leaderPID
    }

    private var record: ZmxSessionRecord? { call(["list"]).flatMap { try? ZmxListParser.parse($0) }?.first { $0.name == name } }

    enum State: Equatable {
        case running
        case ended(Int32?)
        case gone
    }

    func state(of processes: RunProcesses) -> State {
        if let code = try? String(contentsOf: exit, encoding: .utf8), !code.isEmpty { return .ended(Int32(code)) }
        return processes.isRootAlive ? .running : .gone
    }

    /// Someone looks at it.
    var isOpen: Bool { (record?.clients ?? 0) > 0 }

    var progress: ScheduledAgentEvents { ScheduledAgentEvents((try? String(contentsOf: events, encoding: .utf8)) ?? "") }

    /// Everything it printed, without the empty lines a full-screen program leaves.
    var screen: String {
        var lines: [Substring] = []
        for line in (call(["history", name]) ?? "").split(separator: "\n", omittingEmptySubsequences: false) {
            let end = line.lastIndex { !$0.isWhitespace }
            let line = end.map { line[...$0] } ?? ""
            if !line.isEmpty || !(lines.last?.isEmpty ?? true) { lines.append(line) }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    func close() { _ = call(["kill", name, "--force"]) }

    func forget() { [events, exit].forEach { try? FileManager.default.removeItem(at: $0) } }
}

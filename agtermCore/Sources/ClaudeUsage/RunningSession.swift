import Foundation

/// A session that a Claude Code process has open now, from the file Claude Code keeps for each of its processes.
public struct RunningSession: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case working
        /// Claude asked something and cannot go on without an answer.
        case waiting
        case idle
    }

    public var session: String
    public var process: Int32
    public var state: State

    /// The running sessions of a configuration, by session id. A file whose process is gone is left out.
    public static func read(_ configuration: ClaudeConfiguration,
                            isAlive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) -> [String: RunningSession] {
        struct File: Decodable {
            var pid: Int32
            var sessionId: String
            var status: String?
            var updatedAt: Double?
        }
        let folder = URL(fileURLWithPath: configuration.path).appendingPathComponent("sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let found = files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(File.self, from: $0) } }
            .filter { $0.pid > 0 && isAlive($0.pid) }
            .sorted { $0.updatedAt ?? 0 < $1.updatedAt ?? 0 }
        return Dictionary(found.map { file in
            (file.sessionId, RunningSession(session: file.sessionId, process: file.pid, state: state(file.status)))
        }, uniquingKeysWith: { $1 })
    }

    private static func state(_ status: String?) -> State {
        switch status {
        case "waiting": return .waiting
        case "busy", "shell": return .working
        default: return .idle
        }
    }
}

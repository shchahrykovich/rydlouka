import Foundation
import agtermCore

/// What the scheduler keeps on disk, in the `automations` folder of the state directory.
struct AutomationFiles: Sendable {
    struct Jobs: Codable {
        var jobs: [AutomationJob] = []
        /// The next time of each job with a random schedule, so that a restart does not choose another one.
        var chosen: [String: TimeInterval] = [:]
    }

    struct Runs: Codable {
        /// The number in the id of the next run.
        var next = 1
        /// Oldest first.
        var runs: [AutomationRun] = []
    }

    struct Secrets: Codable {
        struct Secret: Codable, Equatable {
            var name: String
            var description: String?
            var updatedAt: TimeInterval
        }

        /// The user allowed the job to read its secrets while its scope was this.
        struct Grant: Codable, Equatable {
            var job: String
            var scope: String
            var at: TimeInterval
        }

        var secrets: [Secret] = []
        var grants: [Grant] = []
    }

    struct Messages: Codable {
        var next = 1
        /// Not in the chat yet, oldest first.
        var messages: [AutomationMessage] = []
    }

    struct Settings: Codable, Equatable {
        static let maxConcurrent = 1...16
        static let logBudget = 1...100_000

        var maxConcurrent = 2
        var logBudget = 1024
        var paused = false
        /// Times before it passed during a pause and are never caught up.
        var resumedAt: TimeInterval?

        func validate() throws {
            guard Self.maxConcurrent.contains(maxConcurrent) else { throw AutomationError("1 to 16 jobs can run at once") }
            guard Self.logBudget.contains(logBudget) else { throw AutomationError("the logs can take 1 to 100000 MB") }
        }
    }

    let folder: URL

    var jobs: URL { folder.appendingPathComponent("jobs.json") }
    var runs: URL { folder.appendingPathComponent("runs.json") }
    var secrets: URL { folder.appendingPathComponent("secrets.json") }
    var messages: URL { folder.appendingPathComponent("messages.json") }
    var settings: URL { folder.appendingPathComponent("settings.json") }
    var programLog: URL { folder.appendingPathComponent("automations.log") }

    func logs(of job: String) -> URL { folder.appendingPathComponent("logs/\(job)", isDirectory: true) }
    func log(of run: AutomationRun) -> URL { logs(of: run.job).appendingPathComponent("\(run.id).log") }

    /// Only the user may read the files: a command or a variable can say more than other accounts should know.
    static func save(_ value: some Encodable, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        let new = file.appendingPathExtension("new")
        try? FileManager.default.removeItem(at: new)
        guard FileManager.default.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(new.path, file.path) == 0 else {
            throw AutomationError("cannot save \(file.path): \(String(cString: strerror(errno)))")
        }
    }

    /// A file that cannot be read is kept beside the new one: the scheduler must start, and the user's jobs must not be lost.
    static func load<Value: Decodable>(_ file: URL, or standard: Value) -> Value {
        guard FileManager.default.fileExists(atPath: file.path) else { return standard }
        do {
            return try JSONDecoder().decode(Value.self, from: Data(contentsOf: file))
        } catch {
            let broken = file.appendingPathExtension("broken")
            try? FileManager.default.removeItem(at: broken)
            try? FileManager.default.moveItem(at: file, to: broken)
            AutomationLog.write("\(file.lastPathComponent) cannot be read, kept as \(broken.lastPathComponent): \(error)")
            return standard
        }
    }

    static func size(_ path: String?) -> Int {
        path.flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? Int } ?? 0
    }

    /// The last bytes of a file, and whether it has more.
    static func tail(_ path: String, limit: Int) -> (data: Data, isCut: Bool) {
        guard let file = FileHandle(forReadingAtPath: path) else { return (Data(), false) }
        defer { try? file.close() }
        let size = Int((try? file.seekToEnd()) ?? 0)
        try? file.seek(toOffset: UInt64(max(0, size - limit)))
        return ((try? file.read(upToCount: limit)) ?? Data(), size > limit)
    }
}

/// The log of the background program itself, its standard error.
enum AutomationLog {
    static func write(_ line: String) {
        let time = Date().formatted(.iso8601.dateTimeSeparator(.space).timeZoneSeparator(.colon))
        try? FileHandle.standardError.write(contentsOf: Data("\(time) \(line)\n".utf8))
    }
}

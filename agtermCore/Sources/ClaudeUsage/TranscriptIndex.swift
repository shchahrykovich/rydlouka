import Foundation

/// One session: its main transcript and its subagents together.
public struct UsageSession: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// The folder the session ran in.
    public var directory: String
    public var title: String
    public var branch: String?
    public var startedAt: Date?
    /// The newest record of the session or its subagents, or else when its file last changed.
    public var updatedAt: Date
    /// A file of the session changed in the last two minutes.
    public var active: Bool
    public var prompts: Int
    public var subagents: Int
    public var usage: TokenUsage
    public var costMicros: Int
    public var transcript: String
    /// The `ClaudeConfiguration.id` the session belongs to.
    public var configuration: String

    /// `shop` for `/Users/me/code/shop`.
    public var project: String {
        directory.split(separator: "/").last.map(String.init) ?? directory
    }
}

/// The totals of every transcript in one Claude Code folder, kept on disk between runs. A run reads only the bytes
/// added to each file since the last one.
struct TranscriptIndex {
    struct File: Equatable {
        var path: String
        /// The folder's name in `projects`.
        var folder: String
        var session: String
        var isSubagent: Bool
        var size: Int
        var inode: UInt64
        var modified: Double
    }

    private struct Entry: Codable {
        var size: Int
        var inode: UInt64
        var modified: Double
        /// Bytes read so far, always the end of a whole line.
        var offset: Int
        var transcript: Transcript
    }

    private struct Stored: Codable {
        var format: Int
        var files: [String: Entry]
    }

    struct Result {
        var sessions: [UsageSession]
        var hours: [Int: Int]
        var bytesRead: Int
    }

    /// Raise it when `Transcript` changes meaning or a price in `ModelPrice` does, because costs are stored:
    /// an index of another format is dropped and every file read again.
    private static let format = 2
    private static let activeSeconds = 120.0

    let projects: URL
    let cache: URL
    let configuration: String

    func scan(now: Date = Date()) throws -> Result {
        let files = try Self.files(in: projects)
        var stored = load()
        let before = stored.files.count
        let work = files.compactMap { file -> (File, Entry?)? in
            guard let entry = stored.files[file.path], entry.inode == file.inode else { return (file, nil) }
            if entry.size == file.size, entry.modified == file.modified { return nil }
            return (file, file.size >= entry.offset ? entry : nil)
        }
        let done = Collected<(String, Entry, Int)>()
        DispatchQueue.concurrentPerform(iterations: work.count) { i in
            let (file, old) = work[i]
            var entry = old ?? Entry(size: 0, inode: file.inode, modified: 0, offset: 0, transcript: Transcript())
            // a fork is known only once its meta file is there, which can be after its first lines
            if file.isSubagent, entry.transcript.fork == nil, let call = LaneMeta.read(beside: file.path).forkCall {
                entry.transcript = Transcript(forkedBy: call)
                entry.offset = 0
            }
            let start = entry.offset
            guard let end = LineReader.read(file.path, from: start, wholeLinesOnly: true, { entry.transcript.feed($0); return true }) else { return }
            entry.offset = end
            entry.size = file.size
            entry.inode = file.inode
            entry.modified = file.modified
            done.append((file.path, entry, end - start))
        }
        let read = done.values
        for (path, entry, _) in read { stored.files[path] = entry }
        let present = Set(files.map(\.path))
        stored.files = stored.files.filter { present.contains($0.key) }
        if !read.isEmpty || stored.files.count != before { try save(stored) }

        var subagents: [String: [(File, Entry)]] = [:]
        for file in files where file.isSubagent {
            if let entry = stored.files[file.path] { subagents[file.folder + "/" + file.session, default: []].append((file, entry)) }
        }
        let sessions = files.filter { !$0.isSubagent }.compactMap { file -> UsageSession? in
            guard let entry = stored.files[file.path] else { return nil }
            return session(file, entry.transcript, subagents[file.folder + "/" + file.session] ?? [], now)
        }
        var hours: [Int: Int] = [:]
        for entry in stored.files.values {
            for (hour, use) in entry.transcript.hours { hours[hour, default: 0] += use.costMicros }
        }
        return Result(sessions: sessions.sorted { ($1.updatedAt, $0.id) < ($0.updatedAt, $1.id) }, hours: hours,
                      bytesRead: read.reduce(0) { $0 + $1.2 })
    }

    private func session(_ file: File, _ main: Transcript, _ subagents: [(File, Entry)], _ now: Date) -> UsageSession {
        var usage = main.total
        var cost = main.costMicros
        var updated = main.updatedAt
        var modified = file.modified
        for (file, entry) in subagents {
            usage += entry.transcript.total
            cost += entry.transcript.costMicros
            updated = [updated, entry.transcript.updatedAt].compactMap(\.self).max()
            modified = max(modified, file.modified)
        }
        return UsageSession(id: file.session, directory: main.cwd ?? file.folder,
                            title: main.agentName ?? main.aiTitle ?? main.firstPrompt ?? "(no prompt)",
                            branch: main.gitBranch, startedAt: main.startedAt,
                            updatedAt: updated ?? Date(timeIntervalSince1970: modified),
                            active: now.timeIntervalSince1970 - modified < Self.activeSeconds,
                            prompts: main.prompts, subagents: subagents.count, usage: usage, costMicros: cost,
                            transcript: file.path, configuration: configuration)
    }

    /// `<projects>/<folder>/<id>.jsonl` and `<projects>/<folder>/<id>/subagents/*.jsonl`.
    static func files(in projects: URL) throws -> [File] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: projects.path) else { return [] }
        var out: [File] = []
        func add(_ path: String, _ folder: String, _ session: String, _ isSubagent: Bool) {
            var info = stat()
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return }
            #if os(Linux)
            let time = info.st_mtim
            #else
            let time = info.st_mtimespec
            #endif
            out.append(File(path: path, folder: folder, session: session, isSubagent: isSubagent, size: Int(info.st_size),
                            inode: UInt64(info.st_ino), modified: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9))
        }
        for folder in try manager.contentsOfDirectory(atPath: projects.path) {
            let path = projects.path + "/" + folder
            for item in (try? manager.contentsOfDirectory(atPath: path)) ?? [] {
                if item.hasSuffix(".jsonl") {
                    add(path + "/" + item, folder, String(item.dropLast(".jsonl".count)), false)
                } else {
                    let agents = path + "/" + item + "/subagents"
                    for agent in (try? manager.contentsOfDirectory(atPath: agents)) ?? [] where agent.hasSuffix(".jsonl") {
                        add(agents + "/" + agent, folder, item, true)
                    }
                }
            }
        }
        return out
    }

    private var storedFile: URL { cache.appendingPathComponent("index.json") }

    private func load() -> Stored {
        guard let data = try? Data(contentsOf: storedFile), let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.format == Self.format else { return Stored(format: Self.format, files: [:]) }
        return stored
    }

    private func save(_ stored: Stored) throws {
        // titles and prompts are in the index, so only the user may read it, as with the transcripts
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(stored).write(to: storedFile, options: .atomic)
    }
}

/// What `agent-<id>.meta.json` beside a subagent's file says about it.
struct LaneMeta: Codable, Equatable {
    var agentType: String?
    var description: String?
    var toolUseId: String?

    /// The call that started this subagent, when it is a `fork`; see `ForkCopy`.
    var forkCall: String? { agentType == "fork" ? toolUseId : nil }

    static func read(beside transcript: String) -> LaneMeta {
        let meta = URL(fileURLWithPath: transcript).deletingPathExtension().appendingPathExtension("meta.json")
        return (try? Data(contentsOf: meta)).flatMap { try? JSONDecoder().decode(LaneMeta.self, from: $0) } ?? LaneMeta()
    }
}

/// Reads a file line by line in one growing buffer. Not mapped memory: a file cut short under a mapping would end
/// the process.
enum LineReader {
    private static let chunk = 1 << 20

    /// Calls `body` with each line until it returns false. Returns the offset after the last line, or nil when the
    /// file cannot be read. With `wholeLinesOnly` a last line without its newline waits for the next read.
    static func read(_ path: String, from offset: Int = 0, wholeLinesOnly: Bool = false,
                     _ body: (UnsafeBufferPointer<UInt8>) -> Bool) -> Int? {
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        guard lseek(file, off_t(offset), SEEK_SET) >= 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: chunk)
        var filled = 0
        var searched = 0
        var position = offset
        while true {
            if buffer.count - filled < chunk / 2 { buffer.append(contentsOf: repeatElement(0, count: buffer.count)) }
            let got = buffer.withUnsafeMutableBytes { bytes in
                Foundation.read(file, bytes.baseAddress! + filled, bytes.count - filled)
            }
            if got < 0, errno == EINTR { continue }
            guard got >= 0 else { return nil }
            filled += got
            var start = 0
            var goOn = true
            buffer.withUnsafeBufferPointer { bytes in
                let base = bytes.baseAddress!
                while goOn, let found = memchr(base + searched, 0x0A, filled - searched) {
                    let newline = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                    goOn = body(UnsafeBufferPointer(start: base + start, count: newline - start))
                    start = newline + 1
                    searched = start
                }
                if goOn, got == 0, filled > start, !wholeLinesOnly {
                    goOn = body(UnsafeBufferPointer(start: base + start, count: filled - start))
                    start = filled
                }
            }
            position += start
            if got == 0 || !goOn { return position }
            buffer.withUnsafeMutableBytes { bytes in
                _ = memmove(bytes.baseAddress!, bytes.baseAddress! + start, filled - start)
            }
            filled -= start
            searched = filled
        }
    }
}

/// Results gathered from `concurrentPerform`.
final class Collected<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Value] = []

    func append(_ value: Value) { lock.withLock { items.append(value) } }
    var values: [Value] { lock.withLock { items } }
}

import Darwin
import Foundation
import agtermCore

/// The program of a run, started in a process group of its own.
enum RunProgram {
    /// `output` gets both its output and its errors.
    static func start(_ arguments: [String], path: String, folder: String, environment: [String: String], output: Int32) throws -> Int32 {
        guard let program = find(arguments[0], in: path) else { throw AutomationError("\(arguments[0]) was not found in PATH \(path)") }
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&actions)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&actions)
        }
        // the scheduler blocks and ignores signals that its children must get
        var (none, all) = (sigset_t(), sigset_t())
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, output, STDERR_FILENO)
        posix_spawn_file_actions_addchdir_np(&actions, folder)
        let (argv, env) = (strings(arguments), strings(environment.map { "\($0.key)=\($0.value)" }))
        defer { (argv + env).forEach { free($0) } }
        var pid: Int32 = 0
        let result = posix_spawn(&pid, program, &actions, &attributes, argv, env)
        guard result == 0 else { throw AutomationError("cannot start \(arguments[0]): \(String(cString: strerror(result)))") }
        return pid
    }

    private static func strings(_ values: [String]) -> [UnsafeMutablePointer<CChar>?] { values.map { strdup($0) } + [nil] }

    static func find(_ program: String, in path: String) -> String? {
        if program.contains("/") { return access(program, X_OK) == 0 ? program : nil }
        return path.split(separator: ":").map { "\($0)/\(program)" }.first {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &isFolder) && !isFolder.boolValue && access($0, X_OK) == 0
        }
    }

    /// Waits for the end: its exit code, or the signal that ended it.
    static func wait(_ pid: Int32) -> (code: Int32?, signal: Int32?) {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { return (nil, nil) }
        }
        let signal = status & 0x7F
        return signal == 0 ? ((status >> 8) & 0xFF, nil) : (nil, signal)
    }

    /// Runs a short command and gives its output; nil when it failed or took longer than `limit`.
    static func output(_ arguments: [String], environment: [String: String], folder: String = "/", limit: TimeInterval = 10) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        guard (try? process.run()) != nil else { return nil }
        let data = LockedData()
        let read = DispatchSemaphore(value: 0)
        let body: @Sendable () -> Void = {
            data.set(pipe.fileHandleForReading.readDataToEndOfFile())
            read.signal()
        }
        Thread(block: body).start()
        guard ended.wait(timeout: .now() + limit) == .success else {
            kill(process.processIdentifier, SIGKILL)
            return nil
        }
        // something it started can keep the pipe open
        guard read.wait(timeout: .now() + 2) == .success, process.terminationStatus == 0 else { return nil }
        return String(decoding: data.value, as: UTF8.self)
    }

    private final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        var value: Data { lock.withLock { data } }
        func set(_ data: Data) { lock.withLock { self.data = data } }
    }
}

/// The processes of one run. A process belongs to it when it is in the group of the first one, or when its parent belongs to it, so one
/// that leaves the group is still found when its parent was alive at an earlier look.
final class RunProcesses: @unchecked Sendable {
    struct Info: Equatable {
        let parent: Int32
        let group: Int32
        /// In microseconds since 1970; with the pid it names the process.
        let started: UInt64
        let isZombie: Bool

        init?(_ pid: Int32) {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            parent = Int32(info.pbi_ppid)
            group = Int32(info.pbi_pgid)
            started = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
            isZombie = info.pbi_status == UInt32(SZOMB)
        }
    }

    /// The first process; the group has its pid.
    let root: Int32
    private let lock = NSLock()
    private var members: [Int32: UInt64] = [:]
    private var seen: Set<Int32> = []

    init(root: Int32) { self.root = root }

    private static func list(_ call: (UnsafeMutablePointer<Int32>?, Int32) -> Int32) -> [Int32] {
        var room = Int(max(0, call(nil, 0))) + 64
        for _ in 0 ..< 4 {
            var pids = [Int32](repeating: 0, count: room)
            let count = Int(call(&pids, Int32(room * MemoryLayout<Int32>.size)))
            if count < room { return pids.prefix(max(0, count)).filter { $0 > 0 } }
            room = count * 2
        }
        return []
    }

    static func group(_ group: Int32) -> [Int32] { list { proc_listpgrppids(group, $0, $1) } }

    static func name(_ pid: Int32) -> String {
        var name = [CChar](repeating: 0, count: 256)
        let count = Int(proc_name(pid, &name, UInt32(name.count)))
        return count > 0 ? String(decoding: name.prefix(count).map(UInt8.init(bitPattern:)), as: UTF8.self) : "?"
    }

    /// The members now. Looks must be frequent enough to see a parent before it ends.
    @discardableResult
    func look() -> [Int32] {
        lock.withLock {
            let all = Set(Self.list { proc_listallpids($0, $1) })
            // a pid can be another process by now
            members = members.filter { all.contains($0.key) && Info($0.key)?.started == $0.value }
            let new = all.subtracting(seen).subtracting([getpid()]).compactMap { pid in Info(pid).map { (pid: pid, info: $0) } }
            for (pid, info) in new.sorted(by: { $0.info.started < $1.info.started })
            where pid == root || info.group == root || members[info.parent] != nil {
                members[pid] = info.started
            }
            for pid in Self.group(root) where members[pid] == nil { members[pid] = Info(pid)?.started }
            seen = all
            return members.keys.sorted()
        }
    }

    var isRootAlive: Bool { lock.withLock { members[root] }.map { Info(root)?.started == $0 && Info(root)?.isZombie == false } ?? false }

    var alive: [Int32] { look().filter { Info($0).map { !$0.isZombie } ?? false } }

    func signal(_ signal: Int32) {
        let members = look()
        kill(-root, signal)
        members.forEach { kill($0, signal) }
    }

    /// Stops what still runs after the first process ended, and names it.
    func sweep(grace: TimeInterval) -> [String] {
        let left = alive
        guard !left.isEmpty else { return [] }
        let names = left.map { "\(Self.name($0)) (\($0))" }
        signal(SIGTERM)
        let end = Date().addingTimeInterval(grace)
        while Date() < end {
            usleep(100_000)
            if alive.isEmpty { return names }
        }
        signal(SIGKILL)
        return names
    }

    /// Stops the groups of runs whose scheduler ended without stopping them. A group whose processes began before the run is another program's.
    static func stopOrphans(_ runs: [(pid: Int32, started: Date)], grace: TimeInterval) {
        func left(_ run: (pid: Int32, started: Date)) -> [Int32] {
            let since = UInt64(max(0, run.started.timeIntervalSince1970 - 1) * 1_000_000)
            return group(run.pid).filter { Info($0).map { !$0.isZombie && $0.started >= since } ?? false }
        }
        runs.flatMap(left).forEach { kill($0, SIGTERM) }
        let end = Date().addingTimeInterval(grace)
        while Date() < end, runs.contains(where: { !left($0).isEmpty }) { usleep(100_000) }
        runs.flatMap(left).forEach { kill($0, SIGKILL) }
    }
}

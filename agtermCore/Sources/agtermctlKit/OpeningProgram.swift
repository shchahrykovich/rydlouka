import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// OpeningProgram finds the program this command works for, such as the agent whose tool runs it.
enum OpeningProgram {
    struct Process {
        var parent: Int32
        var group: Int32
        /// foreground is the group in front in the process's terminal, 0 without a terminal.
        var foreground: Int32
    }

    /// pid is the nearest ancestor in front in its terminal. A script shares this command's group and is passed over:
    /// it may end right after the command, while what it opened is still needed.
    static func pid(from start: Int32, read: (Int32) -> Process?) -> Int32? {
        guard let own = read(start) else { return nil }
        var next = own.parent
        while next > 1, let process = read(next) {
            if process.foreground > 0, process.foreground == process.group, process.group != own.group { return next }
            next = process.parent
        }
        return nil
    }

    static var current: Int32? {
        #if canImport(Darwin)
        pid(from: getpid()) { pid in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return Process(parent: Int32(bitPattern: info.pbi_ppid), group: Int32(bitPattern: info.pbi_pgid), foreground: Int32(bitPattern: info.e_tpgid))
        }
        #else
        nil
        #endif
    }
}

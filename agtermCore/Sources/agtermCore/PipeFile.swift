import Foundation

/// PipeFile reads a named pipe that the user chose, such as the `.env` of 1Password: the program behind it writes the
/// contents when somebody opens it, often after asking the user. A clicked link never comes here; `BoundedFile` refuses its pipe.
public enum PipeFile {
    public enum Failure: Error, Sendable, Equatable, CustomStringConvertible {
        case unreadable(String)
        case tooLarge(String)
        case empty(String)
        case cancelled

        public var description: String {
            switch self {
            case .unreadable(let path): "unreadable pipe: \(path)"
            case .tooLarge(let path): "too much text in the pipe: \(path)"
            case .empty(let path): "The program behind this pipe wrote nothing. Choose the file again to ask it again.\n\(path)"
            case .cancelled: "cancelled"
            }
        }
    }

    public static func isPipe(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFIFO
    }

    /// load waits for the program behind the pipe for as long as it takes, until the task is cancelled.
    public static func load(path: String, maxBytes: Int) async -> Result<Data, Failure> {
        let isCancelled = Locked(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { result in
                // a thread of its own: a person may have to approve the read first
                let work: @Sendable () -> Void = {
                    result.resume(returning: drain(path, maxBytes: maxBytes) { isCancelled.withLock { $0 } })
                }
                Thread.detachNewThread(work)
            }
        } onCancel: {
            isCancelled.withLock { $0 = true }
        }
    }

    private static func drain(_ path: String, maxBytes: Int, isCancelled: () -> Bool) -> Result<Data, Failure> {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(.unreadable(path)) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { return .failure(.unreadable(path)) }
        var data = Data()
        var hadWriter = false
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while !isCancelled() {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                hadWriter = true
                data.append(contentsOf: buffer[..<count])
                if data.count > maxBytes { return .failure(.tooLarge(path)) }
                continue
            }
            // a read of nothing means no writer: not yet, or not any more
            if count == 0, hadWriter { return data.isEmpty ? .failure(.empty(path)) : .success(data) }
            if count < 0 {
                guard errno == EAGAIN || errno == EINTR else { return .failure(.unreadable(path)) }
                if errno == EAGAIN { hadWriter = true }
            }
            // macOS wakes poll for data but not for a writer that leaves, so the end is looked for often
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&event, 1, data.isEmpty ? 50 : 2) > 0, event.revents & Int16(POLLIN) == 0 { usleep(10_000) }
        }
        return .failure(.cancelled)
    }
}

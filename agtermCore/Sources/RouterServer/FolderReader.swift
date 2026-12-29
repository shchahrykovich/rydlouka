import Darwin
import NIOCore
import NIOHTTP1
import NIOPosix

/// Reads the disk for folder routes on a thread pool, so a slow disk never stops the other connections.
enum FolderReader {
    enum Opened: Sendable {
        case file(OpenFile, FileResponse)
        case answer(RouterFolderAnswer)
    }

    static func open(folder: String, request: String, headers: HTTPHeaders, on loop: any EventLoop) -> EventLoopFuture<Opened> {
        NIOThreadPool.singleton.runIfActive(eventLoop: loop) {
            let answer = FolderFiles.answer(folder: folder, request: request)
            guard case .file(let path) = answer else { return .answer(answer) }
            let descriptor = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            guard descriptor >= 0 else { return .answer(errno == ENOENT ? .notFound : .denied(String(cString: strerror(errno)))) }
            var info = stat()
            // a pipe or a device would block or never end
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                Darwin.close(descriptor)
                return .answer(.notFound)
            }
            let response = FileResponse(request: headers, size: info.st_size, modified: info.st_mtimespec,
                                        contentType: FolderFiles.contentType(path))
            return .file(OpenFile(descriptor: descriptor), response)
        }
    }
}

struct OpenFile: Sendable {
    private static let chunk = 128 * 1_024

    let descriptor: Int32

    func read(_ range: Range<Int64>, on loop: any EventLoop) -> EventLoopFuture<ByteBuffer> {
        NIOThreadPool.singleton.runIfActive(eventLoop: loop) {
            var buffer = ByteBufferAllocator().buffer(capacity: Self.chunk)
            let length = Int(min(Int64(Self.chunk), Int64(range.count)))
            let count = buffer.writeWithUnsafeMutableBytes(minimumWritableBytes: length) { bytes in
                max(0, pread(descriptor, bytes.baseAddress, length, off_t(range.lowerBound)))
            }
            _ = count
            return buffer
        }
    }

    func close() {
        Darwin.close(descriptor)
    }
}

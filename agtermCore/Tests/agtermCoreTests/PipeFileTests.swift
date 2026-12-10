import Foundation
import Testing
@testable import agtermCore

struct PipeFileTests {
    private let path: String

    init() throws {
        path = NSTemporaryDirectory() + "agterm-pipe-\(UUID().uuidString)"
        try #require(mkfifo(path, 0o600) == 0)
    }

    /// Opens the pipe as its program does, which blocks until somebody reads.
    private func serve(_ parts: [String], pause: TimeInterval = 0) {
        let path = path
        let write: @Sendable () -> Void = {
            let fd = open(path, O_WRONLY)
            guard fd >= 0 else { return }
            for part in parts {
                if pause > 0 { Thread.sleep(forTimeInterval: pause) }
                try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: Data(part.utf8))
            }
            if parts.isEmpty { Thread.sleep(forTimeInterval: 0.3) }
            close(fd)
        }
        Thread.detachNewThread(write)
    }

    @Test(.timeLimit(.minutes(1))) func aPipeIsReadToItsEndEveryTime() async {
        defer { unlink(path) }
        for _ in 0 ..< 2 {
            serve(["A=1\n", "B=2\n"], pause: 0.05)
            #expect(await PipeFile.load(path: path, maxBytes: 100) == .success(Data("A=1\nB=2\n".utf8)))
        }
    }

    @Test(.timeLimit(.minutes(1))) func contentsLargerThanThePipeBufferArriveWhole() async {
        defer { unlink(path) }
        let text = String(repeating: "x", count: 300_000)
        serve([text])
        #expect(await PipeFile.load(path: path, maxBytes: 300_000) == .success(Data(text.utf8)))
    }

    @Test(.timeLimit(.minutes(1))) func tooMuchIsRefused() async {
        defer { unlink(path) }
        serve(["12345"])
        #expect(await PipeFile.load(path: path, maxBytes: 4) == .failure(.tooLarge(path)))
    }

    @Test(.timeLimit(.minutes(1))) func aProgramThatWritesNothingEndsTheWait() async {
        defer { unlink(path) }
        serve([])
        #expect(await PipeFile.load(path: path, maxBytes: 100) == .failure(.empty(path)))
    }

    @Test(.timeLimit(.minutes(1))) func theWaitForAProgramCanBeCancelled() async {
        defer { unlink(path) }
        let path = path
        let load = Task { await PipeFile.load(path: path, maxBytes: 100) }
        try? await Task.sleep(for: .milliseconds(100))
        load.cancel()
        #expect(await load.value == .failure(.cancelled))
    }

    @Test func onlyAPipeIsAPipe() async throws {
        defer { unlink(path) }
        let file = path + ".txt"
        try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        defer { unlink(file) }
        #expect(PipeFile.isPipe(path))
        #expect(!PipeFile.isPipe(file))
        #expect(!PipeFile.isPipe(path + ".gone"))
        #expect(await PipeFile.load(path: file, maxBytes: 100) == .failure(.unreadable(file)))
    }
}

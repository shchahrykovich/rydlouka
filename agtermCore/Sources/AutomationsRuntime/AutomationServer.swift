import Darwin
import Foundation
import agtermCore

/// The socket of the background program: one JSON line for a request and one for its reply, as on the app's control socket. Each connection
/// has a thread, because the app waits on one for news.
final class AutomationServer: Sendable {
    static let readTimeout = 10
    /// How long `watch` waits for a change. The app asks again after it.
    static let watchTime: TimeInterval = 25

    private let engine: AutomationEngine
    private let path: String
    private let isApp: @Sendable (Int32) -> Bool
    private let loop: ControlAcceptLoop

    init(engine: AutomationEngine, path: String, isApp: @escaping @Sendable (Int32) -> Bool) throws {
        self.engine = engine
        self.path = path
        self.isApp = isApp
        let listener = try UnixSocket.listening(path: path)
        guard let loop = ControlAcceptLoop(listenFD: listener) else {
            close(listener)
            throw AutomationError("the socket \(path) cannot be served")
        }
        self.loop = loop
        engine.thread("accept") { [self] in
            while let connection = loop.next() { engine.thread("client") { self.serve(connection) } }
            loop.finish()
        }
    }

    func stop() {
        loop.stop()
        unlink(path)
    }

    private func serve(_ connection: Int32) {
        defer { close(connection) }
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: Self.readTimeout, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        guard let line = AutomationClient.line(from: connection, limit: ControlWire.maxRequestLineBytes) else { return }
        _ = AutomationClient.send(reply(to: line, from: connection), to: connection)
    }

    private func reply(to line: Data, from connection: Int32) -> Data {
        func encoded(_ value: some Encodable) -> Data { (try? JSONEncoder().encode(value)) ?? Data() }
        if let request = try? JSONDecoder().decode(AutomationAppRequest.self, from: line) {
            if request.app == .watch { return encoded(engine.snapshot(after: request.revision, wait: Self.watchTime)) }
            do {
                try answer(request, from: connection)
                return encoded(ControlResponse(ok: true))
            } catch {
                return encoded(ControlResponse(ok: false, error: error.localizedDescription))
            }
        }
        do {
            return encoded(engine.perform(try AutomationCommand(JSONDecoder().decode(ControlRequest.self, from: line))))
        } catch let error as AutomationError {
            return encoded(ControlResponse(ok: false, error: error.message))
        } catch {
            return encoded(ControlResponse(ok: false, error: ControlWire.invalidRequestMessage(error)))
        }
    }

    private func answer(_ request: AutomationAppRequest, from connection: Int32) throws {
        switch request.app {
        case .watch: break
        case .posted: try engine.posted(request.message ?? 0)
        case .retire: engine.retire()
        case .allow:
            guard isApp(connection) else { throw AutomationError("only Rydlouka can allow this, after it asked the user") }
            guard let job = request.job else { throw AutomationError("the request has no job") }
            try engine.allow(job)
        }
    }
}

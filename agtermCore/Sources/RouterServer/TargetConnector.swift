import agtermCore
import Darwin
import Foundation
import NIOCore
import NIOPosix
import NIOSSL

/// Opens connections to route targets, always on this Mac.
enum TargetConnector {
    static let timeout = TimeAmount.seconds(2)

    /// A dev server signs its own certificate, and no other machine can stand between two ends of a loopback
    /// connection, so the certificate of an `https://` target is not checked.
    private static let tls: NIOSSLContext? = {
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.certificateVerification = .none
        configuration.applicationProtocols = ["http/1.1"]
        return try? NIOSSLContext(configuration: configuration)
    }()

    /// Tries the target's addresses in order and gives the first one that accepts.
    static func connect(_ target: RouteTarget, on loop: any EventLoop, halfClosure: Bool = false, timeout: TimeAmount = timeout,
                        setUp: @escaping @Sendable (any Channel) throws -> Void) -> EventLoopFuture<any Channel> {
        @Sendable func attempt(_ address: String) -> EventLoopFuture<any Channel> {
            ClientBootstrap(group: loop)
                .connectTimeout(timeout)
                .channelOption(.tcpOption(.tcp_nodelay), value: 1)
                .channelOption(.allowRemoteHalfClosure, value: halfClosure)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        if target.scheme == .https, let tls {
                            try channel.pipeline.syncOperations.addHandler(
                                NIOSSLClientHandler(context: tls, serverHostname: target.host == "localhost" ? "localhost" : nil))
                        }
                        try setUp(channel)
                    }
                }
                .connect(host: address, port: target.port)
        }
        return target.addresses.dropFirst().reduce(attempt(target.addresses[0])) { earlier, address in
            earlier.flatMapError { _ in attempt(address) }
        }
    }

    /// The failure in words an agent can act on.
    static func reason(_ error: any Error, port: Int) -> String {
        if let failure = error as? NIOConnectionError {
            return failure.connectionErrors.first.map { reason($0.error, port: port) } ?? "cannot connect to port \(port)"
        }
        switch error {
        case let error as IOError where error.errnoCode == ECONNREFUSED: return "nothing listens on port \(port)"
        case ChannelError.connectTimeout: return "port \(port) did not answer within \(timeout.nanoseconds / 1_000_000_000) seconds"
        case is NIOSSLError, is BoringSSLError: return "port \(port) does not speak HTTPS"
        default: return "the connection to port \(port) failed: \(error)"
        }
    }
}

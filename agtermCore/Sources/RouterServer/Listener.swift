import Darwin
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix

/// Opens one port for IPv4 and IPv6, for clients on this Mac only.
enum Listener {
    /// `loopbackOnly` binds the loopback addresses. macOS lets a program without root open a port below 1024 only on
    /// all addresses, so the shared ports bind those and refuse every other machine before a byte is read.
    static func open(port: Int, loopbackOnly: Bool, halfClosure: Bool, group: any EventLoopGroup,
                     setUp: @escaping @Sendable (any Channel) throws -> Void) async throws -> (channels: [any Channel], port: Int) {
        // a program on 127.0.0.1 would get the connections while a bind to all addresses still succeeds
        if port != 0, await isTaken(port, group: group) { throw RouterServer.PortsInUse(ports: [port]) }
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(.backlog, value: 256)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
            .childChannelOption(.allowRemoteHalfClosure, value: halfClosure)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    guard channel.remoteAddress?.isOnThisMac == true else { throw ChannelError.ioOnClosedChannel }
                    try setUp(channel)
                }
            }
        do {
            let first = try await bootstrap.bind(host: loopbackOnly ? "127.0.0.1" : "0.0.0.0", port: port).get()
            guard let port = first.localAddress?.port else { throw ChannelError.unknownLocalAddress }
            do {
                let second = try await bootstrap.serverChannelOption(ChannelOptions.Types.SocketOption(level: .ipv6, name: .ipv6_v6only), value: 1)
                    .bind(host: loopbackOnly ? "::1" : "::", port: port).get()
                return ([first, second], port)
            } catch let error as IOError where error.errnoCode == EADDRNOTAVAIL || error.errnoCode == EAFNOSUPPORT {
                return ([first], port)
            } catch {
                try? await first.close()
                throw error
            }
        } catch let error as IOError where error.errnoCode == EADDRINUSE {
            throw RouterServer.PortsInUse(ports: [port])
        }
    }

    private static func isTaken(_ port: Int, group: any EventLoopGroup) async -> Bool {
        for address in ["127.0.0.1", "::1"] {
            if let channel = try? await ClientBootstrap(group: group).connectTimeout(.milliseconds(500)).connect(host: address, port: port).get() {
                channel.close(promise: nil)
                return true
            }
        }
        return false
    }
}

extension SocketAddress {
    /// `127.0.0.0/8`, `::1` and `::ffff:127.x.x.x`.
    var isOnThisMac: Bool {
        guard let address = ipAddress?.lowercased() else { return false }
        return address == "::1" || address.hasPrefix("127.") || address.hasPrefix("::ffff:127.")
    }
}

/// The open connections of a TCP route, which end when the route goes away.
final class TCPConnections: Sendable {
    private let channels = NIOLockedValueBox<[ObjectIdentifier: any Channel]>([:])

    func add(_ channel: any Channel) {
        let id = ObjectIdentifier(channel)
        channels.withLockedValue { $0[id] = channel }
        channel.closeFuture.whenComplete { [channels] _ in channels.withLockedValue { $0[id] = nil } }
    }

    func closeAll() {
        for channel in channels.withLockedValue({ Array($0.values) }) { channel.close(promise: nil) }
    }
}

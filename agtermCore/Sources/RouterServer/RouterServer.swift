import agtermCore
import Darwin
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOTLS

/// The router for `*.localhost`: two shared ports for HTTP and HTTPS, chosen by name, and one port per TCP route.
/// It answers only this Mac. Nothing is open until `open` or `openTCP`.
public actor RouterServer {
    /// The ports the router could not open because another program has them.
    public struct PortsInUse: Error, Equatable {
        public let ports: [Int]
    }

    private struct TCPListener {
        let port: Int
        let channels: [any Channel]
        let connections: TCPConnections
    }

    private let state = RouterState()
    private let group: any EventLoopGroup
    private var shared: [any Channel] = []
    private var tcp: [String: TCPListener] = [:]

    public init(group: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton) {
        self.group = group
    }

    /// The routes every later request and connection sees.
    public nonisolated func update(_ table: RouteTable) {
        state.update { $0.table = table }
    }

    public nonisolated var ports: RouterPorts { state.snapshot.ports }

    // MARK: the shared ports

    /// Opens the shared ports; both or none. `certificates` is nil when HTTPS cannot work, and then only HTTP opens.
    /// Port 0 takes a free one.
    public func open(_ wanted: RouterPorts, certificates: RouterCertificates?) async throws {
        await close()
        do {
            var ports = RouterPorts(http: nil, https: nil)
            var inUse: [Int] = []
            do {
                if let http = wanted.http {
                    ports.http = try await listen(http) { [state] channel in
                        try channel.addRouterHandlers(state: state, scheme: .http)
                    }
                }
            } catch let error as PortsInUse {
                inUse += error.ports
            }
            do {
                if let https = wanted.https, let certificates {
                    ports.https = try await listen(https) { [state] channel in
                        try channel.pipeline.syncOperations.addHandler(
                            Self.nameReader(channel, state: state, certificates: certificates))
                    }
                }
            } catch let error as PortsInUse {
                inUse += error.ports
            }
            guard inUse.isEmpty else { throw PortsInUse(ports: inUse) }
            state.update { [ports] in $0.ports = ports }
        } catch {
            await close()
            throw error
        }
    }

    public func close() async {
        state.update { $0.ports = RouterPorts(http: nil, https: nil) }
        let channels = shared
        shared = []
        for channel in channels { try? await channel.close() }
    }

    private func listen(_ port: Int, setUp: @escaping @Sendable (any Channel) throws -> Void) async throws -> Int {
        let (channels, port) = try await Listener.open(port: port, loopbackOnly: false, halfClosure: false, group: group, setUp: setUp)
        shared += channels
        return port
    }

    /// Reads the name a browser asks for, before the certificate is chosen. A name without a route gets no certificate.
    private static func nameReader(_ channel: any Channel, state: RouterState,
                                   certificates: RouterCertificates) -> ByteToMessageHandler<SNIHandler> {
        ByteToMessageHandler(SNIHandler { result in
            channel.eventLoop.makeCompletedFuture {
                guard case .hostname(let given) = result else { throw ChannelError.inputClosed }
                let name = given.lowercased()
                let isList = RouteTable.hostKey(name) == LocalRoute.listHost
                guard isList || state.snapshot.table.serves(name) else { throw ChannelError.inputClosed }
                try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: certificates.context(for: name)))
                try channel.addRouterHandlers(state: state, scheme: .https)
            }.flatMapErrorThrowing { error in
                channel.close(promise: nil)
                throw error
            }
        })
    }

    // MARK: TCP routes

    /// Opens the port of a TCP route and gives its number. A route with the same name and port keeps its listener.
    public func openTCP(_ route: LocalRoute) async throws -> Int {
        let wanted = route.listenPort ?? 0
        if let open = tcp[route.host], wanted == 0 || open.port == wanted {
            open.connections.closeAll()
            return open.port
        }
        await closeTCP(host: route.host)
        let host = route.host
        let connections = TCPConnections()
        let (channels, port) = try await Listener.open(port: wanted, loopbackOnly: true, halfClosure: true, group: group) { [state] client in
            connections.add(client)
            guard let route = state.snapshot.table[host], route.kind == .tcp, let target = try? RouteTarget(route.target) else {
                throw ChannelError.ioOnClosedChannel
            }
            try Self.join(client, to: target)
        }
        tcp[host] = TCPListener(port: port, channels: channels, connections: connections)
        return port
    }

    private static func join(_ client: any Channel, to target: RouteTarget) throws {
        let (clientEnd, targetEnd) = ByteTunnel.pair()
        let connect = ActiveHandler {
            TargetConnector.connect(target, on: client.eventLoop, halfClosure: true) { _ in }.assumeIsolated().whenComplete { result in
                do {
                    try result.get().pipeline.syncOperations.addHandler(targetEnd)
                } catch {
                    client.close(promise: nil)
                }
            }
        }
        try client.pipeline.syncOperations.addHandler(clientEnd)
        try client.pipeline.syncOperations.addHandler(connect)
    }

    public func closeTCP(host: String) async {
        guard let listener = tcp.removeValue(forKey: host) else { return }
        for channel in listener.channels { try? await channel.close() }
        listener.connections.closeAll()
    }

    // MARK: whether a route answers

    /// Whether something listens at the route's target, or its folder is there.
    public nonisolated func answers(_ route: LocalRoute) async -> Bool {
        if let folder = route.folder {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder) && isFolder.boolValue
        }
        guard let target = try? RouteTarget(route.target) else { return false }
        // a plain connection is enough; a TLS handshake here would only fill the server's log
        let plain = (try? RouteTarget("tcp://\(target.host == "::1" ? "[::1]" : target.host):\(target.port)")) ?? target
        guard let channel = try? await TargetConnector.connect(plain, on: group.any(), timeout: .milliseconds(500), setUp: { _ in }).get() else {
            return false
        }
        channel.close(promise: nil)
        return true
    }
}

extension Channel {
    fileprivate func addRouterHandlers(state: RouterState, scheme: RouterHTTPHandler.Scheme) throws {
        try pipeline.syncOperations.configureHTTPServerPipeline(withErrorHandling: false, withOutboundHeaderValidation: false)
        try pipeline.syncOperations.addHandler(RouterHTTPHandler(state: state, scheme: scheme))
    }
}

/// Calls back once the channel is connected; a channel takes no bytes before that.
private final class ActiveHandler: ChannelInboundHandler {
    typealias InboundIn = NIOAny

    private let whenActive: () -> Void

    init(_ whenActive: @escaping () -> Void) {
        self.whenActive = whenActive
    }

    func channelActive(context: ChannelHandlerContext) {
        whenActive()
        context.fireChannelActive()
    }
}

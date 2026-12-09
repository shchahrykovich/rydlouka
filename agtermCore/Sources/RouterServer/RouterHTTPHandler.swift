import agtermCore
import NIOCore
import NIOHTTP1

/// Answers the requests of one client connection, one after another: it finds the route by name and path, and
/// forwards the request to the target, sends a file of the folder, or writes a page of its own.
final class RouterHTTPHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundIn = HTTPServerResponsePart
    typealias OutboundOut = HTTPServerResponsePart

    enum Scheme: String, Sendable { case http, https }

    /// What happens to the parts of the current request's body.
    private enum Body {
        /// The answer does not need the rest.
        case dropped
        case waiting([HTTPClientRequestPart])
        case forwarded(any Channel)
    }

    private let state: RouterState
    private let scheme: Scheme
    private var context: ChannelHandlerContext?
    private var body = Body.dropped
    private var upstream: UpstreamHandler?
    /// request numbers the exchange, so a late callback of an earlier one is ignored.
    private var request = 0
    private var requestHead = HTTPRequestHead(version: .http1_1, method: .GET, uri: "/")
    private var keepsConnection = true
    private var wantsWebSocket = false
    private var responseStarted = false
    private var hasPendingRead = false

    init(state: RouterState, scheme: Scheme) {
        self.state = state
        self.scheme = scheme
    }

    // MARK: the client's side

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head): start(head, context)
        case .body(let buffer): forward(.body(.byteBuffer(buffer)))
        case .end(let trailers): forward(.end(trailers))
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        if case .forwarded(let channel) = body { channel.flush() }
        context.fireChannelReadComplete()
    }

    /// Holds the client back while the target cannot take more.
    func read(context: ChannelHandlerContext) {
        switch body {
        case .waiting: hasPendingRead = true
        case .forwarded(let channel) where !channel.isWritable: hasPendingRead = true
        case .dropped, .forwarded: context.read()
        }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable { upstream?.resumeReading() }
        context.fireChannelWritabilityChanged()
    }

    func channelInactive(context: ChannelHandlerContext) {
        dropUpstream()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }

    private func start(_ head: HTTPRequestHead, _ context: ChannelHandlerContext) {
        request += 1
        requestHead = head
        responseStarted = false
        body = .dropped
        // the decoder stops after a request that offers another protocol, so such a connection ends with its answer
        keepsConnection = head.isKeepAlive && !head.isHTTP10 && !head.headers.contains(name: "upgrade")
        wantsWebSocket = head.offersWebSocket

        let snapshot = state.snapshot
        let host = head.headers.first(name: "host") ?? ""
        guard head.method != .CONNECT else {
            keepsConnection = false
            return respond(.notSupported())
        }
        if RouteTable.hostKey(host) == LocalRoute.listHost { return respond(.routes(snapshot.table, ports: snapshot.ports)) }
        guard let route = snapshot.table.lookup(host: host, path: head.requestPath) else {
            return respond(.noRoute(host: host, table: snapshot.table, ports: snapshot.ports))
        }
        if route.httpsOnly, scheme == .http, let port = snapshot.ports.https {
            return redirect(to: "https://\(host.withoutPort)\(port == 443 ? "" : ":\(port)")\(head.originURI)")
        }
        if let folder = route.folder {
            serve(folder, of: route, host: host, context)
        } else {
            forward(head, to: route, host: host, context)
        }
    }

    // MARK: answers of the router itself

    private func respond(_ page: RouterPage) {
        var headers = page.headers
        headers.replaceOrAdd(name: "content-length", value: "\(page.body.utf8.count)")
        respond(page.status, headers, text: page.body)
    }

    private func redirect(to location: String) {
        respond(.temporaryRedirect, ["location": location, "content-length": "0", "cache-control": "no-store"], text: "")
    }

    private func respond(_ status: HTTPResponseStatus, _ headers: HTTPHeaders, text: String) {
        guard let context else { return }
        body = .dropped
        writeHead(status, headers)
        if requestHead.method != .HEAD, !text.isEmpty {
            context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(string: text)))), promise: nil)
        }
        endResponse(nil)
    }

    private func writeHead(_ status: HTTPResponseStatus, _ given: HTTPHeaders) {
        guard let context else { return }
        var headers = given
        if !keepsConnection { headers.replaceOrAdd(name: "connection", value: "close") }
        responseStarted = true
        let version = requestHead.isHTTP10 ? HTTPVersion.http1_0 : .http1_1
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: version, status: status, headers: headers))), promise: nil)
    }

    private func endResponse(_ trailers: HTTPHeaders?) {
        // first, so the close of the target's connection is not taken for a broken answer
        request += 1
        body = .dropped
        dropUpstream()
        guard let context else { return }
        let written = context.eventLoop.makePromise(of: Void.self)
        if !keepsConnection {
            written.futureResult.assumeIsolated().whenComplete { _ in self.context?.close(promise: nil) }
        }
        context.writeAndFlush(wrapOutboundOut(.end(trailers)), promise: written)
        continueReading()
    }

    private func dropUpstream() {
        upstream?.close()
        upstream = nil
    }

    private func continueReading() {
        guard hasPendingRead else { return }
        hasPendingRead = false
        context?.read()
    }

    // MARK: folders

    private func serve(_ folder: String, of route: LocalRoute, host: String, _ context: ChannelHandlerContext) {
        guard [.GET, .HEAD].contains(requestHead.method) else { return respond(.onlyReading()) }
        let path = requestHead.requestPath
        let headers = requestHead.headers
        let current = request
        FolderReader.open(folder: folder, request: String(path.dropFirst(route.path?.count ?? 0)), headers: headers, on: context.eventLoop)
            .assumeIsolated().whenSuccess { opened in
                guard self.request == current, self.context != nil else {
                    if case .file(let file, _) = opened { file.close() }
                    return
                }
                let address = host + path
                switch opened {
                case .file(let file, let response): self.send(file, response)
                case .answer(.listing(let entries)):
                    let isTop = path == (route.path ?? "") + "/"
                    self.respond(.listing(path: path, entries: entries, isTop: isTop))
                case .answer(.addSlash): self.redirect(to: path + "/" + self.requestHead.query)
                case .answer(.denied(let reason)): self.respond(.refusedFile(address: address, folder: folder, reason: reason))
                case .answer(.folderGone(let reason)): self.respond(.noFolder(route: route, folder: folder, reason: reason))
                case .answer(.notFound), .answer(.file): self.respond(.noFile(address: address, folder: folder))
                }
            }
    }

    private func send(_ file: OpenFile, _ response: FileResponse) {
        writeHead(response.status, response.headers)
        sendNext(file, requestHead.method == .HEAD ? 0..<0 : response.range)
    }

    private func sendNext(_ file: OpenFile, _ range: Range<Int64>) {
        guard let context, !range.isEmpty else {
            file.close()
            return endResponse(nil)
        }
        file.read(range, on: context.eventLoop).assumeIsolated().whenComplete { result in
            guard let context = self.context, case .success(let buffer) = result, buffer.readableBytes > 0 else {
                // the file became shorter than the length already sent
                file.close()
                self.context?.close(promise: nil)
                return
            }
            let rest = (range.lowerBound + Int64(buffer.readableBytes))..<range.upperBound
            let written = context.eventLoop.makePromise(of: Void.self)
            written.futureResult.assumeIsolated().whenComplete { result in
                if case .success = result { self.sendNext(file, rest) } else { file.close() }
            }
            context.writeAndFlush(self.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: written)
        }
    }

    // MARK: targets

    private func forward(_ head: HTTPRequestHead, to route: LocalRoute, host: String, _ context: ChannelHandlerContext) {
        guard let target = try? RouteTarget(route.target) else { return }
        body = .waiting([.head(head.outgoing(to: route, host: host, scheme: scheme, isWebSocket: wantsWebSocket,
                                             client: context.remoteAddress?.ipAddress ?? "127.0.0.1"))])
        let current = request
        let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
        TargetConnector.connect(target, on: context.eventLoop) { channel in
            try channel.pipeline.syncOperations.addHandlers([
                HTTPRequestEncoder(),
                ByteToMessageHandler(HTTPResponseDecoder(leftOverBytesStrategy: .forwardBytes, informationalResponseStrategy: .forward)),
                UpstreamHandler(client: bound.value, request: current),
            ])
        }.assumeIsolated().whenComplete { result in
            switch result {
            case .success(let channel): self.connected(channel, current)
            case .failure(let error): self.failed(current, route, TargetConnector.reason(error, port: target.port))
            }
        }
        failure = { [weak self] error in
            self?.failed(current, route, error.map { TargetConnector.reason($0, port: target.port) }
                ?? "port \(target.port) closed the connection without an answer")
        }
    }

    /// failure answers for the current target when it breaks off before its response.
    private var failure: (((any Error)?) -> Void)?

    private func connected(_ channel: any Channel, _ current: Int) {
        guard request == current, context != nil, case .waiting(let parts) = body else {
            channel.close(promise: nil)
            return
        }
        upstream = try? channel.pipeline.syncOperations.handler(type: UpstreamHandler.self)
        body = .forwarded(channel)
        for part in parts { channel.write(part, promise: nil) }
        channel.flush()
        continueReading()
    }

    private func failed(_ current: Int, _ route: LocalRoute, _ reason: String) {
        guard request == current else { return }
        respond(.noAnswer(host: route.fullName, route: route, reason: reason))
    }

    private func forward(_ part: HTTPClientRequestPart) {
        switch body {
        case .dropped: break
        case .waiting(let parts): body = .waiting(parts + [part])
        case .forwarded(let channel):
            channel.write(part, promise: nil)
            if case .end = part { channel.flush() }
        }
    }

    // MARK: the target's side

    func canTake(from current: Int) -> Bool {
        request != current || context?.channel.isWritable ?? true
    }

    func targetIsWritable(_ current: Int) {
        if request == current { continueReading() }
    }

    func received(_ part: HTTPClientResponsePart, _ current: Int) {
        guard request == current, let context else { return }
        switch part {
        case .head(let head) where head.status == .switchingProtocols: switchingHead = head
        case .head(let head) where (100..<200).contains(head.status.code):
            guard !requestHead.isHTTP10 else { return }
            context.writeAndFlush(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: head.status, headers: head.headers))), promise: nil)
        case .head(let head):
            var headers = head.headers
            headers.removeHopByHop()
            if requestHead.isHTTP10 { headers.remove(name: "transfer-encoding") }
            writeHead(head.status, headers)
        case .body(let buffer): context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
        case .end(let trailers):
            if let head = switchingHead { startTunnel(head) } else { endResponse(trailers) }
        }
    }

    func receivedAll(_ current: Int) {
        if request == current { context?.flush() }
    }

    /// The target closed the connection before the end of its response.
    func targetClosed(_ current: Int, error: (any Error)?) {
        guard request == current else { return }
        guard !responseStarted else {
            context?.close(promise: nil)
            return
        }
        failure?(error)
    }

    private var switchingHead: HTTPResponseHead?

    /// The target accepted a WebSocket: from here on both connections only pass bytes.
    private func startTunnel(_ head: HTTPResponseHead) {
        guard wantsWebSocket, let context, let upstream, let target = upstream.channel else {
            switchingHead = nil
            failure?(nil)
            return
        }
        var headers = head.headers
        headers.removeHopByHop()
        headers.add(name: "connection", value: "upgrade")
        headers.add(name: "upgrade", value: "websocket")
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .switchingProtocols, headers: headers))), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        self.upstream = nil
        request += 1

        let client = context.channel
        let (clientEnd, targetEnd) = ByteTunnel.pair()
        do {
            try target.pipeline.syncOperations.addHandler(targetEnd)
            try client.pipeline.syncOperations.addHandler(clientEnd)
            client.removeHandlers(RouterHTTPHandler.self, HTTPServerPipelineHandler.self, HTTPResponseEncoder.self,
                                  ByteToMessageHandler<HTTPRequestDecoder>.self)
            target.removeHandlers(UpstreamHandler.self, HTTPRequestEncoder.self, ByteToMessageHandler<HTTPResponseDecoder>.self)
        } catch {
            client.close(promise: nil)
            target.close(promise: nil)
        }
        client.read()
        target.read()
        // the bytes that came with the target's answer are written after this read has ended
        client.eventLoop.execute { client.flush() }
    }
}

extension Channel {
    /// The last one is the decoder, which then gives the bytes it did not read to the handler after it.
    fileprivate func removeHandlers<each Handler: RemovableChannelHandler>(_ types: repeat (each Handler).Type) {
        func remove<H: RemovableChannelHandler>(_ type: H.Type) {
            guard let handler = try? pipeline.syncOperations.handler(type: type) else { return }
            pipeline.syncOperations.removeHandler(handler, promise: nil)
        }
        repeat remove(each types)
    }
}

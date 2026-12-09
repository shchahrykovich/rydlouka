import NIOCore
import NIOHTTP1

/// The target's side of one exchange: it gives the response to the client's handler, and reads only while the
/// client can take more.
final class UpstreamHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart
    typealias OutboundIn = HTTPClientRequestPart
    typealias OutboundOut = HTTPClientRequestPart

    private let client: RouterHTTPHandler
    private let request: Int
    private var context: ChannelHandlerContext?
    private var hasPendingRead = false
    private var error: (any Error)?

    init(client: RouterHTTPHandler, request: Int) {
        self.client = client
        self.request = request
    }

    var channel: (any Channel)? { context?.channel }

    func close() {
        context?.close(promise: nil)
    }

    func resumeReading() {
        guard hasPendingRead else { return }
        hasPendingRead = false
        context?.read()
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        client.received(unwrapInboundIn(data), request)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        client.receivedAll(request)
        context.fireChannelReadComplete()
    }

    func read(context: ChannelHandlerContext) {
        if client.canTake(from: request) {
            context.read()
        } else {
            hasPendingRead = true
        }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable { client.targetIsWritable(request) }
        context.fireChannelWritabilityChanged()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        self.error = error
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        client.targetClosed(request, error: error)
        context.fireChannelInactive()
    }
}

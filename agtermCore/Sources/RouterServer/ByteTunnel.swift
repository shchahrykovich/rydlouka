import NIOCore

/// Copies bytes between two channels on one event loop, for a WebSocket and for a TCP route.
/// Each side reads only while the other can take more, and a side that ends its output ends only that direction.
final class ByteTunnel: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private enum Output { case open, ending, ended }

    private var partner: ByteTunnel?
    private var context: ChannelHandlerContext?
    private var hasPendingRead = false
    private var output = Output.open
    private var partnerIsGone = false
    private var isAttached = false
    /// What the partner received before this side was in its channel. NIO reads everything once a client has ended
    /// its output, also when nobody asked for a read.
    private var early: [ByteBuffer] = []
    private var endsWhenAttached = false

    private init() {}

    static func pair() -> (ByteTunnel, ByteTunnel) {
        let pair = (ByteTunnel(), ByteTunnel())
        pair.0.partner = pair.1
        pair.1.partner = pair.0
        return pair
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        isAttached = true
        for buffer in early { context.write(wrapOutboundOut(buffer), promise: nil) }
        if !early.isEmpty { context.flush() }
        early = []
        if endsWhenAttached { endOutput() }
        partner?.resumeReading()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        partner = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard let partner else { return }
        if partner.isAttached {
            partner.context?.write(partner.wrapOutboundOut(unwrapInboundIn(data)), promise: nil)
        } else {
            partner.early.append(unwrapInboundIn(data))
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        partner?.context?.flush()
        context.fireChannelReadComplete()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case .some(.inputClosed) = event as? ChannelEvent { partner?.endOutput() }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        partner?.partnerIsGone = true
        partner?.endOutput()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable { partner?.resumeReading() }
        context.fireChannelWritabilityChanged()
    }

    func read(context: ChannelHandlerContext) {
        if partner?.canTakeMore ?? true {
            context.read()
        } else {
            hasPendingRead = true
        }
    }

    private var canTakeMore: Bool { isAttached && context?.channel.isWritable ?? true }

    /// Ends this side's output after what is already written. NIO turns an output close into a full one when the
    /// input has ended, and that drops the waiting bytes, so the last write has to finish first.
    private func endOutput() {
        guard let context else {
            endsWhenAttached = !isAttached
            return
        }
        switch output {
        case .open:
            output = .ending
            let written = context.eventLoop.makePromise(of: Void.self)
            written.futureResult.assumeIsolated().whenComplete { _ in
                self.output = .ended
                self.context?.close(mode: self.partnerIsGone ? .all : .output, promise: nil)
            }
            context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(capacity: 0)), promise: written)
        case .ending: break
        case .ended: if partnerIsGone { context.close(promise: nil) }
        }
    }

    private func resumeReading() {
        guard hasPendingRead else { return }
        hasPendingRead = false
        context?.read()
    }
}

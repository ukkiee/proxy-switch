import NIOCore

/// Moves raw bytes from its channel to `peer`, for a WebSocket after its 101. When the peer cannot take more, this side stops
/// reading until the peer drains; `partner` is the handler on the peer.
final class RelayHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    let peer: Channel
    weak var partner: RelayHandler?
    private var context: ChannelHandlerContext?
    private var paused = false
    private var readPending = false

    init(peer: Channel) {
        self.peer = peer
    }

    static func pair(_ first: Channel, _ second: Channel) -> (onFirst: RelayHandler, onSecond: RelayHandler) {
        let onFirst = RelayHandler(peer: second)
        let onSecond = RelayHandler(peer: first)
        onFirst.partner = onSecond
        onSecond.partner = onFirst
        return (onFirst, onSecond)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        peer.writeAndFlush(unwrapInboundIn(data), promise: nil)
        if !peer.isWritable { paused = true }
    }

    func read(context: ChannelHandlerContext) {
        if paused { readPending = true } else { context.read() }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable { partner?.resume() }
        context.fireChannelWritabilityChanged()
    }

    func resume() {
        paused = false
        if readPending, let context {
            readPending = false
            context.read()
        }
    }

    /// The peer closes once what was already written to it is out, so the
    /// last bytes of a socket are not dropped.
    func channelInactive(context: ChannelHandlerContext) {
        let peer = peer
        peer.writeAndFlush(context.channel.allocator.buffer(capacity: 0)).whenComplete { _ in peer.close(promise: nil) }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }
}

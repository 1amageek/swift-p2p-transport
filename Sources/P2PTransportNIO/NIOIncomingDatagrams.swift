// NIOIncomingDatagrams.swift
// Adapts NIO's `AsyncStream<IncomingDatagram>` to the core `Datagram` element
// type required by `DatagramTransport.Incoming`. Host-only adapter.
//
// Termination: this sequence finishes exactly when the wrapped
// `AsyncStream<IncomingDatagram>` finishes — i.e. when `NIOUDPTransport.shutdown`
// calls `incomingContinuation.finish()`. The adapter stores no continuation of
// its own, so it cannot leak one; it simply forwards `nil` from the underlying
// iterator.

import NIOCore
import NIOUDPTransport
import P2PCoreTransport

/// The async sequence of inbound datagrams for an `NIODatagramTransport`.
public struct NIOIncomingDatagrams: AsyncSequence {
    public typealias Element = Datagram

    private let base: AsyncStream<IncomingDatagram>

    init(base: AsyncStream<IncomingDatagram>) {
        self.base = base
    }

    public func makeAsyncIterator() -> Iterator {
        Iterator(base: base.makeAsyncIterator())
    }

    public struct Iterator: AsyncIteratorProtocol {
        private var base: AsyncStream<IncomingDatagram>.Iterator

        init(base: AsyncStream<IncomingDatagram>.Iterator) {
            self.base = base
        }

        public mutating func next() async -> Datagram? {
            while let incoming = await base.next() {
                // The remote address of a UDP datagram is always v4/v6; a
                // UNIX-domain address cannot arrive here. If decoding fails for
                // any reason, skip that one packet rather than fabricate a
                // source or tear down the stream.
                let source: SocketEndpoint
                do {
                    source = try NIOSocketEndpointBridge.endpoint(from: incoming.remoteAddress)
                } catch {
                    continue
                }
                let payload = [UInt8](buffer: incoming.buffer)
                return Datagram(payload: payload, source: source)
            }
            return nil
        }
    }
}

extension Array where Element == UInt8 {
    /// Copies a NIO `ByteBuffer`'s readable bytes into an owned `[UInt8]`.
    fileprivate init(buffer: ByteBuffer) {
        var buffer = buffer
        self = buffer.readBytes(length: buffer.readableBytes) ?? []
    }
}

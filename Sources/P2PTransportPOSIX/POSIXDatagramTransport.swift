// POSIXDatagramTransport.swift
// A connectionless UDP `DatagramTransport` over raw POSIX sockets. This is the
// Embedded-clean transport: no Foundation, no NIO, no `any`, typed throws. It
// satisfies the `swift-p2p-core` `DatagramTransport` protocol exactly (the
// associated `Incoming` is `POSIXIncomingDatagrams`).
//
// The underlying socket is created and bound at construction so that the bound
// endpoint (including a kernel-assigned ephemeral port) is observable
// immediately via ``localEndpoint``.

#if !canImport(WASILibc)

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import _Concurrency   // REQUIRED under Embedded for AsyncSequence/async (probe P10)
import P2PCoreTransport

/// A raw-POSIX UDP datagram transport.
///
/// Bind to a fixed port by passing a non-zero `port`, or request an ephemeral
/// port with port `0` and read the assignment back from ``localEndpoint``.
public final class POSIXDatagramTransport: DatagramTransport, @unchecked Sendable {
    // @unchecked Sendable: all mutable kernel state lives in `socket`, which is
    // itself internally synchronized; this type holds only immutable references.

    public typealias Incoming = POSIXIncomingDatagrams

    private let socket: POSIXDatagramSocket

    /// The largest payload `send` will accept, in bytes.
    public let maximumDatagramSize: Int

    /// The endpoint the socket is actually bound to, resolving ephemeral ports.
    /// Returns `nil` after `close()`.
    public var localEndpoint: SocketEndpoint? {
        socket.localEndpoint()
    }

    /// Creates and binds a UDP socket.
    ///
    /// - Parameters:
    ///   - endpoint: The local address/port to bind. Use port `0` for an
    ///     ephemeral port; bind to `0.0.0.0`/`::` to accept on all interfaces.
    ///   - maximumDatagramSize: The largest payload `send` accepts and the size
    ///     of each receive buffer. Defaults to the UDP-over-IPv4 theoretical max.
    /// - Throws: `.ioFailure` if the socket cannot be created or bound,
    ///   `.invalidEndpoint` if the endpoint is malformed.
    public init(
        bindingTo endpoint: SocketEndpoint,
        maximumDatagramSize: Int = 65507
    ) throws(TransportError) {
        self.maximumDatagramSize = maximumDatagramSize
        let socket = POSIXDatagramSocket(receiveBufferSize: maximumDatagramSize)
        try socket.bind(to: endpoint)
        self.socket = socket
    }

    /// Sends `payload` to `endpoint`.
    ///
    /// - Throws: `.closed` if closed, `.messageTooLarge` if the payload exceeds
    ///   ``maximumDatagramSize``, `.ioFailure` on a syscall failure.
    public func send(_ payload: Span<UInt8>, to endpoint: SocketEndpoint) async throws(TransportError) {
        guard payload.count <= maximumDatagramSize else {
            throw .messageTooLarge(size: payload.count, maximum: maximumDatagramSize)
        }
        try socket.send(payload, to: endpoint)
    }

    /// The stream of inbound datagrams. Finishes when the transport is closed.
    public var incoming: POSIXIncomingDatagrams {
        POSIXIncomingDatagrams(socket: socket)
    }

    /// Closes the transport, releasing the socket and terminating ``incoming``.
    public func close() async {
        socket.close()
    }
}

#endif

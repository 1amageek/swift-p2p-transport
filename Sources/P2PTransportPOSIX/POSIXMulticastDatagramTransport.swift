// POSIXMulticastDatagramTransport.swift
// A `MulticastDatagramTransport` over a raw POSIX UDP socket. Binds the wildcard
// address plus a fixed port with SO_REUSEADDR/SO_REUSEPORT so several listeners
// (multiple processes, or a same-host responder + browser) can share the mDNS
// port, then joins/leaves multicast groups and sends to them via the inherited
// unicast `send`. Embedded-clean: no Foundation, no NIO, no `any`, typed throws.
//
// The bind address must be the wildcard for the family (0.0.0.0 / ::) so the
// socket accepts datagrams delivered to a joined group; binding the group
// address directly is rejected on some platforms and prevents reuse. The caller
// passes the family and the fixed port (5353 for mDNS).

#if !canImport(WASILibc)

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import _Concurrency   // REQUIRED under Embedded for AsyncSequence/async
import P2PCoreTransport

/// A raw-POSIX UDP multicast datagram transport.
///
/// Bind to the wildcard address for the desired family and the mDNS port, then
/// ``joinGroup(_:)`` the link-local group. Inbound group traffic arrives through
/// ``incoming``; ``send(_:to:)`` with the group address sends to it.
public final class POSIXMulticastDatagramTransport: MulticastDatagramTransport, @unchecked Sendable {
    // @unchecked Sendable: identical rationale to POSIXDatagramTransport — all
    // mutable kernel state lives in the internally synchronized `socket`.

    public typealias Incoming = POSIXIncomingDatagrams

    private let socket: POSIXDatagramSocket

    /// The largest payload `send` will accept, in bytes.
    public let maximumDatagramSize: Int

    /// The endpoint the socket is actually bound to (the wildcard + the bound
    /// port). Returns `nil` after `close()`.
    public var localEndpoint: SocketEndpoint? {
        socket.localEndpoint()
    }

    /// Creates a UDP socket bound to the wildcard address of `bindAddress`'s
    /// family and its port, with the multicast reuse options enabled.
    ///
    /// - Parameters:
    ///   - bindAddress: The local bind endpoint. Use the wildcard address for the
    ///     family (`0.0.0.0` for IPv4, `::` for IPv6) and the fixed multicast port
    ///     (5353 for mDNS). A zero port still works (ephemeral) but loses the
    ///     fixed-port reuse that lets multiple listeners coexist.
    ///   - maximumDatagramSize: The largest payload `send` accepts and the size of
    ///     each receive buffer.
    /// - Throws: `.ioFailure` if the socket cannot be created/bound or the reuse
    ///   options cannot be set, `.invalidEndpoint` if the endpoint is malformed.
    public init(
        bindingTo bindAddress: SocketEndpoint,
        maximumDatagramSize: Int = 9000
    ) throws(TransportError) {
        self.maximumDatagramSize = maximumDatagramSize
        let socket = POSIXDatagramSocket(receiveBufferSize: maximumDatagramSize)
        try socket.bind(to: bindAddress, reuseForMulticast: true)
        self.socket = socket
    }

    /// Sends `payload` to `endpoint` (the multicast group or a unicast peer).
    ///
    /// - Throws: `.closed` if closed, `.messageTooLarge` if the payload exceeds
    ///   ``maximumDatagramSize``, `.ioFailure` on a syscall failure.
    public func send(_ payload: Span<UInt8>, to endpoint: SocketEndpoint) async throws(TransportError) {
        guard payload.count <= maximumDatagramSize else {
            throw .messageTooLarge(size: payload.count, maximum: maximumDatagramSize)
        }
        try socket.send(payload, to: endpoint)
    }

    /// Joins multicast group `group`.
    public func joinGroup(_ group: SocketEndpoint) async throws(TransportError) {
        try socket.joinGroup(group)
    }

    /// Leaves multicast group `group`.
    public func leaveGroup(_ group: SocketEndpoint) async throws(TransportError) {
        try socket.leaveGroup(group)
    }

    /// Sets the outbound multicast TTL/hop-limit and loopback for `family`.
    public func configureMulticast(
        ttl: UInt8,
        loopback: Bool,
        family: Int32
    ) async throws(TransportError) {
        try socket.setMulticastTimeToLive(ttl, family: family)
        try socket.setMulticastLoopback(loopback, family: family)
    }

    /// The stream of inbound datagrams (unicast and joined-group multicast).
    /// Finishes when the transport is closed.
    public var incoming: POSIXIncomingDatagrams {
        POSIXIncomingDatagrams(socket: socket)
    }

    /// Closes the transport, releasing the socket and terminating ``incoming``.
    public func close() async {
        socket.close()
    }
}

#endif

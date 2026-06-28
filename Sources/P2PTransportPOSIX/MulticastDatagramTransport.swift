// MulticastDatagramTransport.swift
// A `DatagramTransport` refinement that adds UDP multicast group membership and a
// multicast-aware send. Defined here (not in `swift-p2p-core`) because the only
// implementation is the raw-POSIX one and the only consumer (Embedded mDNS)
// already depends on this module; keeping the seam local avoids widening the
// core protocol surface. Embedded-clean: typed throws, `SocketEndpoint`/`Span`
// currency, no `any`, no Foundation.
//
// The refinement is the abstraction mDNS depends on: it joins/leaves the
// link-local mDNS groups and sends to them through this protocol, never through
// the `POSIXMulticastDatagramTransport` concrete type. A future non-POSIX
// multicast backend can satisfy the same seam without touching mDNS.

import _Concurrency   // REQUIRED under Embedded for AsyncSequence/async
import P2PCoreTransport

/// A `DatagramTransport` that can also join multicast groups and send to them.
///
/// Inbound multicast datagrams are delivered through the inherited
/// ``DatagramTransport/incoming`` sequence exactly like unicast traffic, once
/// the socket has joined the group with ``joinGroup(_:)``. Sending to a
/// multicast group uses the inherited ``DatagramTransport/send(_:to:)`` with the
/// group address as the destination; ``configureMulticast(ttl:loopback:family:)``
/// sets the outbound TTL/hop-limit and loopback for that family beforehand.
public protocol MulticastDatagramTransport: DatagramTransport {
    /// Joins multicast group `group` so ``DatagramTransport/incoming`` starts
    /// yielding datagrams addressed to it.
    ///
    /// - Throws:
    ///   - ``TransportError/closed`` if the transport is closed.
    ///   - ``TransportError/invalidEndpoint`` if `group` is not a joinable
    ///     multicast address.
    ///   - ``TransportError/unsupportedPlatform(_:)`` if multicast sockets are
    ///     not available on this platform.
    ///   - ``TransportError/ioFailure`` on a backend/syscall failure.
    func joinGroup(_ group: SocketEndpoint) async throws(TransportError)

    /// Leaves multicast group `group`.
    ///
    /// - Throws:
    ///   - ``TransportError/closed`` if the transport is closed.
    ///   - ``TransportError/unsupportedPlatform(_:)`` if multicast sockets are
    ///     not available on this platform.
    ///   - ``TransportError/ioFailure`` on a backend/syscall failure.
    func leaveGroup(_ group: SocketEndpoint) async throws(TransportError)

    /// Configures the outbound multicast socket options for address `family`
    /// (`AF_INET` / `AF_INET6`): the send TTL / hop limit and whether multicast
    /// loopback is enabled.
    ///
    /// - Parameters:
    ///   - ttl: The multicast TTL (IPv4) / hop limit (IPv6). mDNS uses 255.
    ///   - loopback: Whether locally sent multicast is looped back to local
    ///     listeners (so same-host responders/browsers see each other).
    ///   - family: The address family the options apply to (`AF_INET` /
    ///     `AF_INET6`).
    /// - Throws:
    ///   - ``TransportError/closed`` if the transport is closed.
    ///   - ``TransportError/unsupportedPlatform(_:)`` if multicast sockets are
    ///     not available on this platform.
    ///   - ``TransportError/ioFailure`` on a backend/syscall failure.
    func configureMulticast(
        ttl: UInt8,
        loopback: Bool,
        family: Int32
    ) async throws(TransportError)
}

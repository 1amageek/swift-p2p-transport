// POSIXDatagramSocket.swift
// Owns a connectionless UDP socket plus a self-pipe wakeup, and exposes the raw
// syscall surface (`bind`/`sendto`/`recvfrom`/`close`) the transport drives.
// Embedded-clean: only the platform C library + `P2PCoreTransport` value types,
// no Foundation, no NIO, no `any`. Typed throws everywhere.
//
// Receive blocks in `poll(2)` on { socket-fd, wakeup-read-fd }. `close()` writes
// one byte to the wakeup pipe, which makes the in-flight `poll` return at once
// so the receive loop observes the closed flag and finishes its iterator — this
// is how the inbound `AsyncSequence` terminates without a leaked task or a hung
// `for await` (no thread is left parked in a blocking `recvfrom`).

#if !canImport(WASILibc)

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import P2PCoreTransport
import Synchronization

/// The result of one receive attempt.
enum ReceiveOutcome {
    /// A datagram was received.
    case datagram(Datagram)
    /// The socket was closed (locally via `close()` or the fd became invalid);
    /// the receive loop must finish.
    case closed
    /// A non-fatal receive error (e.g. a malformed source address that could not
    /// be decoded). The loop should continue — UDP is connectionless and a
    /// single bad packet must not tear down the transport.
    case retry
    /// A fatal I/O failure on the socket.
    case ioFailure
}

/// A raw POSIX UDP socket with a self-pipe wakeup. Reference type because it owns
/// kernel file descriptors that must be released exactly once on `close()`.
final class POSIXDatagramSocket: Sendable {
    // `state` is the sole mutable socket state and every read or mutation uses
    // this same Mutex on Native and Embedded targets. Syscalls and blocking
    // poll operations occur outside the critical section.
    private let state: Mutex<SocketState>
    /// The maximum payload a single receive can deliver.
    private let receiveBufferSize: Int

    init(receiveBufferSize: Int) {
        state = Mutex(SocketState())
        self.receiveBufferSize = receiveBufferSize
    }

    /// Binds the socket to `endpoint`. A zero port requests an ephemeral port;
    /// the kernel-assigned port can be read back with ``localEndpoint()``.
    ///
    /// - Throws: `.ioFailure` on any syscall failure, `.invalidEndpoint` if the
    ///   address family cannot be created.
    func bind(to endpoint: SocketEndpoint) throws(TransportError) {
        try bind(to: endpoint, reuseForMulticast: false)
    }

    /// Binds the socket, optionally enabling the address/port reuse that lets
    /// multiple multicast listeners coexist on the same `(group, port)`.
    ///
    /// When `reuseForMulticast` is true, both `SO_REUSEADDR` and `SO_REUSEPORT`
    /// are set before `bind` so several processes/sockets on the same host can
    /// bind the fixed mDNS port (5353) at once. The setsockopt failures here are
    /// surfaced as `.ioFailure` (no silent fallback): if reuse cannot be enabled,
    /// a second listener would fail its bind anyway, so the caller must know.
    ///
    /// - Throws: `.ioFailure` on any syscall failure, `.invalidEndpoint` if the
    ///   address family cannot be created.
    func bind(to endpoint: SocketEndpoint, reuseForMulticast: Bool) throws(TransportError) {
        let family = SocketAddressCodec.family(of: endpoint)
        let fd = socket(family, datagramSocketType, 0)
        guard fd >= 0 else { throw .ioFailure }

        // SO_REUSEADDR so a quickly-recreated transport on a fixed port does not
        // hit a TIME_WAIT-style refusal. For a unicast bind this is best-effort
        // (the bind below is the real gate); for a multicast listener it is
        // mandatory, so the multicast path also sets SO_REUSEPORT and treats a
        // failure of either as fatal.
        var one: Int32 = 1
        if reuseForMulticast {
            let reuseAddr = systemSetsockopt(
                fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size)
            )
            guard reuseAddr == 0 else { _ = closeFD(fd); throw .ioFailure }
            let reusePort = systemSetsockopt(
                fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size)
            )
            guard reusePort == 0 else { _ = closeFD(fd); throw .ioFailure }
        } else {
            _ = systemSetsockopt(
                fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size)
            )
        }

        // Build a self-pipe used to wake a blocked poll() on close().
        var pipeFDs: (Int32, Int32) = (-1, -1)
        let pipeResult = withUnsafeMutablePointer(to: &pipeFDs) {
            $0.withMemoryRebound(to: Int32.self, capacity: 2) { ptr in
                pipe(ptr)
            }
        }
        guard pipeResult == 0 else {
            _ = closeFD(fd)
            throw .ioFailure
        }

        var address = SocketAddressCodec.encode(endpoint)
        let bindResult = withUnsafePointer(to: &address.storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                systemBind(fd, sa, address.length)
            }
        }
        guard bindResult == 0 else {
            _ = closeFD(fd)
            _ = closeFD(pipeFDs.0)
            _ = closeFD(pipeFDs.1)
            throw .ioFailure
        }

        state.withLock { socketState in
            socketState.socketFD = fd
            socketState.wakeupReadFD = pipeFDs.0
            socketState.wakeupWriteFD = pipeFDs.1
        }
    }

    /// The actual local endpoint the socket is bound to (resolves ephemeral
    /// ports). Returns `nil` if the socket is closed or the address is unknown.
    func localEndpoint() -> SocketEndpoint? {
        let fd: Int32 = state.withLock {
            $0.closed ? -1 : $0.socketFD
        }
        guard fd >= 0 else { return nil }
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let result = withUnsafeMutablePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &length)
            }
        }
        guard result == 0 else { return nil }
        return SocketAddressCodec.decode(storage)
    }

    /// Sends `payload` to `endpoint` with a single `sendto`.
    ///
    /// - Throws: `.closed` if the socket is closed, `.ioFailure` on a partial or
    ///   failed send (no silent truncation: a short write is reported).
    func send(_ payload: Span<UInt8>, to endpoint: SocketEndpoint) throws(TransportError) {
        let fd: Int32 = state.withLock {
            ($0.closed || $0.socketFD < 0) ? -1 : $0.socketFD
        }
        guard fd >= 0 else { throw .closed }

        var address = SocketAddressCodec.encode(endpoint)
        // Unsafe boundary invariants:
        // - `payload` owns or borrows at least `payload.count` initialized bytes.
        // - RawSpan keeps that storage alive for this synchronous `sendto` call.
        // - The pointer does not escape and sendto does not retain it.
        // - A nil base address is valid only for the zero-byte datagram case.
        let sent: Int = payload.bytes.withUnsafeBytes { raw -> Int in
            withUnsafePointer(to: &address.storage) { storagePointer in
                storagePointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                    systemSendto(
                        fd,
                        raw.baseAddress,
                        raw.count,
                        socketAddress,
                        address.length
                    )
                }
            }
        }

        guard sent >= 0 else {
            // A closed fd surfaces as an error after close(); report it as such
            // rather than a generic I/O failure if we are already closed.
            let isClosed = state.withLock { $0.closed }
            throw isClosed ? .closed : .ioFailure
        }
        guard sent == payload.count else { throw .ioFailure }   // datagrams are atomic
    }

    // MARK: - Multicast

    /// Joins the multicast group `group` so this socket receives datagrams sent
    /// to it. IPv4 uses `IP_ADD_MEMBERSHIP` with `ip_mreq`; IPv6 uses
    /// `IPV6_JOIN_GROUP` with `ipv6_mreq`. The interface is left as the default
    /// (`INADDR_ANY` / interface index 0) so the kernel selects the route.
    ///
    /// The `group` endpoint carries only the multicast address; its port is
    /// ignored (membership is per-address, the bind owns the port).
    ///
    /// - Throws: `.closed` if the socket is closed, `.invalidEndpoint` if the
    ///   address is not a multicast group the join can be built for,
    ///   `.ioFailure` on a setsockopt failure (no silent fallback).
    func joinGroup(_ group: SocketEndpoint) throws(TransportError) {
        try setMembership(group, join: true)
    }

    /// Leaves the multicast group `group`. IPv4 uses `IP_DROP_MEMBERSHIP`, IPv6
    /// uses `IPV6_LEAVE_GROUP`. Mirrors ``joinGroup(_:)``.
    ///
    /// - Throws: `.closed` if the socket is closed, `.ioFailure` on failure.
    func leaveGroup(_ group: SocketEndpoint) throws(TransportError) {
        try setMembership(group, join: false)
    }

    /// Adds or drops membership in `group` depending on `join`.
    private func setMembership(_ group: SocketEndpoint, join: Bool) throws(TransportError) {
        let fd: Int32 = state.withLock {
            ($0.closed || $0.socketFD < 0) ? -1 : $0.socketFD
        }
        guard fd >= 0 else { throw .closed }

        switch group.address {
        case let .v4(a, b, c, d):
            var mreq = ip_mreq()
            let packed = (UInt32(a) << 24) | (UInt32(b) << 16) | (UInt32(c) << 8) | UInt32(d)
            mreq.imr_multiaddr.s_addr = packed.bigEndian
            mreq.imr_interface.s_addr = INADDR_ANY   // default interface
            let option = join ? IP_ADD_MEMBERSHIP : IP_DROP_MEMBERSHIP
            let result = withUnsafePointer(to: &mreq) { ptr in
                systemSetsockopt(
                    fd, IPPROTO_IP, option, ptr, socklen_t(MemoryLayout<ip_mreq>.size)
                )
            }
            guard result == 0 else { throw .ioFailure }

        case let .v6(octets):
            var mreq6 = ipv6_mreq()
            withUnsafeMutableBytes(of: &mreq6.ipv6mr_multiaddr) { dst in
                dst[0]  = octets.b0;  dst[1]  = octets.b1;  dst[2]  = octets.b2;  dst[3]  = octets.b3
                dst[4]  = octets.b4;  dst[5]  = octets.b5;  dst[6]  = octets.b6;  dst[7]  = octets.b7
                dst[8]  = octets.b8;  dst[9]  = octets.b9;  dst[10] = octets.b10; dst[11] = octets.b11
                dst[12] = octets.b12; dst[13] = octets.b13; dst[14] = octets.b14; dst[15] = octets.b15
            }
            mreq6.ipv6mr_interface = 0   // default interface
            let option = join ? IPV6_JOIN_GROUP : IPV6_LEAVE_GROUP
            let result = withUnsafePointer(to: &mreq6) { ptr in
                systemSetsockopt(
                    fd, IPPROTO_IPV6, option, ptr, socklen_t(MemoryLayout<ipv6_mreq>.size)
                )
            }
            guard result == 0 else { throw .ioFailure }
        }
    }

    /// Sets the multicast send TTL (IPv4 `IP_MULTICAST_TTL`) / hop limit (IPv6
    /// `IPV6_MULTICAST_HOPS`) for `family`. mDNS uses 255 (RFC 6762 §11).
    ///
    /// - Throws: `.closed` if closed, `.ioFailure` on a setsockopt failure.
    func setMulticastTimeToLive(_ ttl: UInt8, family: Int32) throws(TransportError) {
        let fd: Int32 = state.withLock {
            ($0.closed || $0.socketFD < 0) ? -1 : $0.socketFD
        }
        guard fd >= 0 else { throw .closed }

        // Both options take an Int32 value on Darwin/Glibc/Musl.
        var value = Int32(ttl)
        let (level, option) = (family == AF_INET6)
            ? (IPPROTO_IPV6, IPV6_MULTICAST_HOPS)
            : (IPPROTO_IP, IP_MULTICAST_TTL)
        let result = systemSetsockopt(
            fd, level, option, &value, socklen_t(MemoryLayout<Int32>.size)
        )
        guard result == 0 else { throw .ioFailure }
    }

    /// Enables or disables multicast loopback (IPv4 `IP_MULTICAST_LOOP` / IPv6
    /// `IPV6_MULTICAST_LOOP`) for `family`. Loopback ON lets same-host responders
    /// and browsers observe each other.
    ///
    /// - Throws: `.closed` if closed, `.ioFailure` on a setsockopt failure.
    func setMulticastLoopback(_ enabled: Bool, family: Int32) throws(TransportError) {
        let fd: Int32 = state.withLock {
            ($0.closed || $0.socketFD < 0) ? -1 : $0.socketFD
        }
        guard fd >= 0 else { throw .closed }

        if family == AF_INET6 {
            // IPv6 loopback flag is a 4-byte int on every supported platform.
            var value: Int32 = enabled ? 1 : 0
            let result = systemSetsockopt(
                fd, IPPROTO_IPV6, IPV6_MULTICAST_LOOP, &value,
                socklen_t(MemoryLayout<Int32>.size)
            )
            guard result == 0 else { throw .ioFailure }
        } else {
            // IPv4 IP_MULTICAST_LOOP takes a single byte on Darwin/BSD and an int
            // on Linux; a 1-byte value is accepted by both, so use a UInt8.
            var value: UInt8 = enabled ? 1 : 0
            let result = systemSetsockopt(
                fd, IPPROTO_IP, IP_MULTICAST_LOOP, &value,
                socklen_t(MemoryLayout<UInt8>.size)
            )
            guard result == 0 else { throw .ioFailure }
        }
    }

    /// Blocks until one datagram arrives, the socket is closed, or an error
    /// occurs. Never parks forever: `close()` wakes the inner `poll`.
    func receiveOne() -> ReceiveOutcome {
        while true {
            let (sockFD, wakeFD, isClosed): (Int32, Int32, Bool) = state.withLock {
                ($0.socketFD, $0.wakeupReadFD, $0.closed)
            }
            if isClosed || sockFD < 0 { return .closed }

            var fds = [
                pollfd(fd: sockFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0),
            ]
            let pollResult = poll(&fds, 2, -1)   // -1: block until an fd is ready
            if pollResult < 0 {
                if currentErrno == EINTR { continue }   // interrupted: retry
                return .ioFailure
            }

            // Wakeup pipe readable → close() requested. Finish.
            if (fds[1].revents & Int16(POLLIN)) != 0 {
                return .closed
            }
            // Socket error/hup → treat as closed (fd torn down concurrently).
            if (fds[0].revents & Int16(POLLNVAL | POLLERR | POLLHUP)) != 0 {
                let stillClosed = state.withLock { $0.closed }
                if stillClosed { return .closed }
            }
            guard (fds[0].revents & Int16(POLLIN)) != 0 else { continue }

            return recvfromOnce(fd: sockFD)
        }
    }

    /// One `recvfrom` into a fresh buffer.
    private func recvfromOnce(fd: Int32) -> ReceiveOutcome {
        var buffer = [UInt8](repeating: 0, count: receiveBufferSize)
        var storage = sockaddr_storage()
        var addrLen = socklen_t(MemoryLayout<sockaddr_storage>.size)

        let received: Int = buffer.withUnsafeMutableBytes { raw -> Int in
            withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    systemRecvfrom(fd, raw.baseAddress, receiveBufferSize, 0, sa, &addrLen)
                }
            }
        }

        if received < 0 {
            let err = currentErrno
            if err == EINTR || err == EAGAIN || err == EWOULDBLOCK {
                return .retry
            }
            let isClosed = state.withLock { $0.closed }
            return isClosed ? .closed : .ioFailure
        }

        // received == 0 is a legitimate zero-length UDP datagram, not EOF.
        guard let source = SocketAddressCodec.decode(storage) else {
            // Unknown address family on an inbound packet: skip this one packet
            // (do not fail the whole transport), but never silently fabricate a
            // bogus source.
            return .retry
        }

        buffer.removeLast(buffer.count - received)
        return .datagram(Datagram(payload: buffer, source: source))
    }

    /// Marks the transport closed and wakes any in-flight `receiveOne`.
    /// Idempotent.
    ///
    /// Crucially this does NOT close the file descriptors: a `receiveOne` may be
    /// parked in `poll(2)` on them right now, and closing an fd out from under a
    /// blocked `poll` is a data race that can deadlock if the OS recycles the fd
    /// number into another resource (the parked `poll` would then wait on an
    /// unrelated, never-ready fd forever). Instead we leave a permanent readable
    /// byte in the wakeup pipe so every present and future `poll` returns at once
    /// with the wakeup fd ready; the receive loop then observes `closed` and
    /// returns `.closed`. The descriptors are released exactly once in `deinit`,
    /// by which point no reference — and therefore no in-flight `poll` — remains.
    func close() {
        let (wakeWrite, alreadyClosed): (Int32, Bool) = state.withLock {
            let wasClosed = $0.closed
            $0.closed = true
            return ($0.wakeupWriteFD, wasClosed)
        }
        guard !alreadyClosed else { return }
        // Write one byte to the self-pipe; it stays buffered (the read end is
        // never drained on the close path), so any concurrent or subsequent
        // poll() on the wakeup fd sees POLLIN immediately.
        if wakeWrite >= 0 {
            var byte: UInt8 = 1
            _ = withUnsafePointer(to: &byte) { p in
                systemWrite(wakeWrite, p, 1)
            }
        }
    }

    deinit {
        // Safe to release the descriptors now: deinit runs only when the last
        // reference is gone, so no receive loop can still be polling these fds.
        let (sockFD, wakeRead, wakeWrite): (Int32, Int32, Int32) = state.withLock {
            ($0.socketFD, $0.wakeupReadFD, $0.wakeupWriteFD)
        }
        if sockFD >= 0 { _ = closeFD(sockFD) }
        if wakeRead >= 0 { _ = closeFD(wakeRead) }
        if wakeWrite >= 0 { _ = closeFD(wakeWrite) }
    }
}

private struct SocketState: Sendable {
    /// The UDP socket fd. Set once by `bind`; -1 means unbound.
    var socketFD: Int32 = -1
    /// Self-pipe read end watched by `poll` alongside the socket.
    var wakeupReadFD: Int32 = -1
    /// Self-pipe write end used to unblock an in-flight `poll`.
    var wakeupWriteFD: Int32 = -1
    /// Set by `close()` and observed by send and receive paths.
    var closed = false
}

#endif

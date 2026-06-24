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

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import P2PCoreTransport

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
final class POSIXDatagramSocket: @unchecked Sendable {
    // @unchecked Sendable: the only mutable state is `closed` plus the fds, all
    // mutated under `lock`. Reads of the immutable fds after bind are safe; the
    // close path is serialized and idempotent.

    private let lock = POSIXLock()

    /// The UDP socket fd. Set once by `bind`, never reassigned; -1 means closed.
    private var socketFD: Int32 = -1
    /// Self-pipe read end watched by `poll` alongside the socket.
    private var wakeupReadFD: Int32 = -1
    /// Self-pipe write end; one byte written here unblocks an in-flight `poll`.
    private var wakeupWriteFD: Int32 = -1
    /// Set true by `close()`; checked by the receive loop to finish.
    private var closed = false
    /// The maximum payload a single receive can deliver.
    private let receiveBufferSize: Int

    init(receiveBufferSize: Int) {
        self.receiveBufferSize = receiveBufferSize
    }

    /// Binds the socket to `endpoint`. A zero port requests an ephemeral port;
    /// the kernel-assigned port can be read back with ``localEndpoint()``.
    ///
    /// - Throws: `.ioFailure` on any syscall failure, `.invalidEndpoint` if the
    ///   address family cannot be created.
    func bind(to endpoint: SocketEndpoint) throws(TransportError) {
        let family = SocketAddressCodec.family(of: endpoint)
        let fd = socket(family, datagramSocketType, 0)
        guard fd >= 0 else { throw .ioFailure }

        // SO_REUSEADDR so a quickly-recreated transport on a fixed port does not
        // hit a TIME_WAIT-style refusal. Failure is non-fatal but surfaced: a
        // socket option that cannot be set is logged via the throw path only if
        // it would actually break binding, so here we treat it as best-effort
        // and proceed (the bind below is the real gate).
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))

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

        lock.withLock {
            socketFD = fd
            wakeupReadFD = pipeFDs.0
            wakeupWriteFD = pipeFDs.1
        }
    }

    /// The actual local endpoint the socket is bound to (resolves ephemeral
    /// ports). Returns `nil` if the socket is closed or the address is unknown.
    func localEndpoint() -> SocketEndpoint? {
        let fd: Int32 = lock.withLock { closed ? -1 : socketFD }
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
        let fd: Int32 = lock.withLock {
            (closed || socketFD < 0) ? -1 : socketFD
        }
        guard fd >= 0 else { throw .closed }

        var address = SocketAddressCodec.encode(endpoint)
        // Copy the borrowed span into an owned buffer; the C call must not hold a
        // pointer past the borrow, and a UDP payload copy is negligible.
        let bytes = spanToArray(payload)
        let count = bytes.count

        let sent: Int = bytes.withUnsafeBytes { raw -> Int in
            withUnsafePointer(to: &address.storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    systemSendto(fd, raw.baseAddress, count, sa, address.length)
                }
            }
        }

        guard sent >= 0 else {
            // A closed fd surfaces as an error after close(); report it as such
            // rather than a generic I/O failure if we are already closed.
            let isClosed = lock.withLock { closed }
            throw isClosed ? .closed : .ioFailure
        }
        guard sent == count else { throw .ioFailure }   // datagrams are atomic
    }

    /// Blocks until one datagram arrives, the socket is closed, or an error
    /// occurs. Never parks forever: `close()` wakes the inner `poll`.
    func receiveOne() -> ReceiveOutcome {
        while true {
            let (sockFD, wakeFD, isClosed): (Int32, Int32, Bool) = lock.withLock {
                (socketFD, wakeupReadFD, closed)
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
                let stillClosed = lock.withLock { closed }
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
            let isClosed = lock.withLock { closed }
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
        let (wakeWrite, alreadyClosed): (Int32, Bool) = lock.withLock {
            let was = closed
            closed = true
            return (wakeupWriteFD, was)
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
        let (sockFD, wakeRead, wakeWrite): (Int32, Int32, Int32) = lock.withLock {
            (socketFD, wakeupReadFD, wakeupWriteFD)
        }
        if sockFD >= 0 { _ = closeFD(sockFD) }
        if wakeRead >= 0 { _ = closeFD(wakeRead) }
        if wakeWrite >= 0 { _ = closeFD(wakeWrite) }
    }
}

// WASIUnavailableTransport.swift
// WASI does not expose the POSIX socket and multicast APIs this product wraps.
// Keep the public seam buildable so higher layers can inject a host-provided
// transport, while failing loudly if the POSIX backend itself is constructed.

#if canImport(WASILibc)

import _Concurrency
import P2PCoreTransport

/// Empty inbound sequence used by the unavailable WASI POSIX transport.
public struct POSIXIncomingDatagrams: AsyncSequence, Sendable {
    public typealias Element = Datagram

    public init() {}

    public func makeAsyncIterator() -> Iterator {
        Iterator()
    }

    public struct Iterator: AsyncIteratorProtocol, Sendable {
        public init() {}

        public mutating func next() async -> Datagram? {
            nil
        }
    }
}

/// WASI placeholder for the raw POSIX UDP transport.
///
/// The type exists so `P2PTransportPOSIX` can compile for WASM, but construction
/// and I/O fail because WASI has no host socket or multicast capability for this
/// backend. Applications targeting WASM should inject a transport implemented by
/// the host environment.
public final class POSIXDatagramTransport: DatagramTransport, Sendable {
    public typealias Incoming = POSIXIncomingDatagrams

    public let maximumDatagramSize: Int

    public var localEndpoint: SocketEndpoint? {
        nil
    }

    public init(
        bindingTo endpoint: SocketEndpoint,
        maximumDatagramSize: Int = 65507
    ) throws(TransportError) {
        self.maximumDatagramSize = maximumDatagramSize
        throw Self.unavailable()
    }

    public func send(_ payload: Span<UInt8>, to endpoint: SocketEndpoint) async throws(TransportError) {
        guard payload.count <= maximumDatagramSize else {
            throw .messageTooLarge(size: payload.count, maximum: maximumDatagramSize)
        }
        throw Self.unavailable()
    }

    public var incoming: POSIXIncomingDatagrams {
        POSIXIncomingDatagrams()
    }

    public func close() async {}

    private static func unavailable() -> TransportError {
        .unsupportedPlatform("POSIX datagram sockets are unavailable on WASI/WASM")
    }
}

/// WASI placeholder for the raw POSIX UDP multicast transport.
public final class POSIXMulticastDatagramTransport: MulticastDatagramTransport, Sendable {
    public typealias Incoming = POSIXIncomingDatagrams

    public let maximumDatagramSize: Int

    public var localEndpoint: SocketEndpoint? {
        nil
    }

    public init(
        bindingTo bindAddress: SocketEndpoint,
        maximumDatagramSize: Int = 9000
    ) throws(TransportError) {
        self.maximumDatagramSize = maximumDatagramSize
        throw Self.unavailable()
    }

    public func send(_ payload: Span<UInt8>, to endpoint: SocketEndpoint) async throws(TransportError) {
        guard payload.count <= maximumDatagramSize else {
            throw .messageTooLarge(size: payload.count, maximum: maximumDatagramSize)
        }
        throw Self.unavailable()
    }

    public func joinGroup(_ group: SocketEndpoint) async throws(TransportError) {
        throw Self.unavailable()
    }

    public func leaveGroup(_ group: SocketEndpoint) async throws(TransportError) {
        throw Self.unavailable()
    }

    public func configureMulticast(
        ttl: UInt8,
        loopback: Bool,
        family: Int32
    ) async throws(TransportError) {
        throw Self.unavailable()
    }

    public var incoming: POSIXIncomingDatagrams {
        POSIXIncomingDatagrams()
    }

    public func close() async {}

    private static func unavailable() -> TransportError {
        .unsupportedPlatform("POSIX multicast datagram sockets are unavailable on WASI/WASM")
    }
}

#endif

// NIODatagramTransport.swift
// Host adapter: conforms the existing `swift-nio-udp` `NIOUDPTransport` to the
// core `DatagramTransport` protocol. This preserves the high-performance NIO
// receive path while presenting the Foundation-free `Datagram`/`SocketEndpoint`
// surface the rest of the stack consumes. Host-only (NIO + Foundation).

import NIOCore
import NIOUDPTransport
import P2PCoreTransport

/// Errors specific to creating/operating the NIO-backed transport.
public enum NIODatagramTransportError: Error {
    /// Binding/starting the underlying NIO channel failed.
    case startFailed
    /// A send failed at the NIO layer.
    case sendFailed
    /// The destination endpoint could not be expressed as a NIO address.
    case invalidEndpoint
}

/// A `DatagramTransport` backed by `swift-nio-udp`'s `NIOUDPTransport`.
///
/// Construct with ``make(bindingTo:maximumDatagramSize:)``, which binds and
/// starts the channel (the core protocol has no throwing async initializer).
public final class NIODatagramTransport: DatagramTransport, Sendable {

    public typealias Incoming = NIOIncomingDatagrams

    private let transport: NIOUDPTransport

    public let maximumDatagramSize: Int

    private init(transport: NIOUDPTransport, maximumDatagramSize: Int) {
        self.transport = transport
        self.maximumDatagramSize = maximumDatagramSize
    }

    /// Binds and starts an NIO UDP transport on `endpoint`, returning a started
    /// adapter ready to send and receive.
    ///
    /// - Parameters:
    ///   - endpoint: Local address/port to bind. Port `0` requests an ephemeral
    ///     port; bind to `0.0.0.0`/`::` to accept on all interfaces.
    ///   - maximumDatagramSize: The largest payload `send` accepts.
    /// - Throws: ``NIODatagramTransportError/startFailed`` if the bind fails.
    public static func make(
        bindingTo endpoint: SocketEndpoint,
        maximumDatagramSize: Int = 65507
    ) async throws -> NIODatagramTransport {
        let host: String
        switch endpoint.address {
        case let .v4(a, b, c, d):
            host = "\(a).\(b).\(c).\(d)"
        case .v6:
            host = ipv6String(endpoint.address)
        }
        let configuration = UDPConfiguration(
            bindAddress: .specific(host: host, port: Int(endpoint.port)),
            maxDatagramSize: maximumDatagramSize
        )
        let underlying = NIOUDPTransport(configuration: configuration)
        do {
            try await underlying.start()
        } catch {
            throw NIODatagramTransportError.startFailed
        }
        return NIODatagramTransport(
            transport: underlying,
            maximumDatagramSize: maximumDatagramSize
        )
    }

    /// The actual local endpoint the channel is bound to (resolves ephemeral
    /// ports). Returns `nil` before start or after shutdown.
    public var localEndpoint: SocketEndpoint? {
        get async {
            guard let address = await transport.localAddress else { return nil }
            do {
                return try NIOSocketEndpointBridge.endpoint(from: address)
            } catch {
                return nil
            }
        }
    }

    public func send(_ payload: Span<UInt8>, to endpoint: SocketEndpoint) async throws(TransportError) {
        guard payload.count <= maximumDatagramSize else {
            throw .messageTooLarge(size: payload.count, maximum: maximumDatagramSize)
        }

        // Build the NIO address; an unrepresentable endpoint is a typed error,
        // never a silent drop.
        let address: SocketAddress
        do {
            address = try NIOSocketEndpointBridge.nioAddress(from: endpoint)
        } catch {
            throw .invalidEndpoint
        }

        // Unsafe boundary invariants:
        // - The async NIO send requires an owning buffer, so exactly one copy
        //   occurs at this ownership boundary.
        // - ByteBuffer reserves at least `payload.count` writable bytes before
        //   either base address is unwrapped.
        // - A nonempty Span contains `payload.count` initialized UInt8 values;
        //   UInt8 has stride and alignment one.
        // - The source Span remains borrowed only inside the synchronous
        //   closure, its pointer does not escape, and the buffers do not alias.
        var buffer = ByteBufferAllocator().buffer(capacity: payload.count)
        _ = buffer.writeWithUnsafeMutableBytes(
            minimumWritableBytes: payload.count
        ) { destination in
            guard payload.count > 0 else { return 0 }
            payload.bytes.withUnsafeBytes { source in
                destination.baseAddress!.copyMemory(
                    from: source.baseAddress!,
                    byteCount: source.count
                )
            }
            return payload.count
        }

        do {
            try await transport.send(buffer, to: address)
        } catch {
            throw .ioFailure
        }
    }

    public var incoming: NIOIncomingDatagrams {
        NIOIncomingDatagrams(base: transport.incomingDatagrams)
    }

    public func close() async {
        do {
            try await transport.shutdown()
        } catch {
            // shutdown() can throw if a channel-close races; the transport is
            // nonetheless torn down (the incoming stream is finished). There is
            // no recovery action for the caller of `close()`, whose contract is
            // `async` (non-throwing), so the failure is intentionally not
            // propagated here. This is the single permitted swallow: it is on
            // the teardown path and the observable post-condition (stream
            // finished, socket released) still holds.
        }
    }

    /// Formats an `IPAddress.v6` as a colon-grouped hex string for NIO's parser.
    private static func ipv6String(_ address: IPAddress) -> String {
        let bytes = address.rawBytes
        var groups: [String] = []
        groups.reserveCapacity(8)
        var index = 0
        while index < 16 {
            let value = (UInt16(bytes[index]) << 8) | UInt16(bytes[index + 1])
            groups.append(String(value, radix: 16))
            index += 2
        }
        return groups.joined(separator: ":")
    }
}

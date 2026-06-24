// NIOSocketEndpointBridge.swift
// Maps the Foundation-free `SocketEndpoint`/`IPAddress` value model used across
// the p2p-core seam to and from NIO's `SocketAddress`. This is host-only adapter
// code, so `any`/Foundation are permitted; the conversions stay purely
// byte-level so they never depend on DNS or string parsing.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

import NIOCore
import P2PCoreTransport

/// Errors raised while bridging between `SocketEndpoint` and NIO addresses.
enum NIOEndpointBridgeError: Error {
    /// The endpoint could not be expressed as a NIO `SocketAddress`.
    case unrepresentable
    /// A NIO `SocketAddress` was a kind (e.g. UNIX domain) that has no
    /// `SocketEndpoint` representation.
    case unsupportedAddressKind
}

enum NIOSocketEndpointBridge {

    /// Builds a NIO `SocketAddress` from a `SocketEndpoint`, packing the raw IP
    /// octets directly (no string parse, no DNS).
    static func nioAddress(from endpoint: SocketEndpoint) throws -> SocketAddress {
        let raw = endpoint.address.rawBytes
        var buffer = ByteBufferAllocator().buffer(capacity: raw.count)
        buffer.writeBytes(raw)
        do {
            return try SocketAddress(packedIPAddress: buffer, port: Int(endpoint.port))
        } catch {
            throw NIOEndpointBridgeError.unrepresentable
        }
    }

    /// Decodes a NIO `SocketAddress` into a `SocketEndpoint`, reading the raw
    /// address bytes out of the underlying `sockaddr_in`/`sockaddr_in6`.
    static func endpoint(from address: SocketAddress) throws -> SocketEndpoint {
        switch address {
        case .v4(let v4):
            let sin = v4.address
            let host = UInt32(bigEndian: sin.sin_addr.s_addr)
            let a = UInt8((host >> 24) & 0xFF)
            let b = UInt8((host >> 16) & 0xFF)
            let c = UInt8((host >> 8) & 0xFF)
            let d = UInt8(host & 0xFF)
            let port = UInt16(bigEndian: sin.sin_port)
            return SocketEndpoint(address: .v4(a, b, c, d), port: port)

        case .v6(let v6):
            var sin6 = v6.address
            let port = UInt16(bigEndian: sin6.sin6_port)
            let octets = withUnsafeBytes(of: &sin6.sin6_addr) { raw -> InlineIPv6 in
                InlineIPv6(
                    raw[0],  raw[1],  raw[2],  raw[3],
                    raw[4],  raw[5],  raw[6],  raw[7],
                    raw[8],  raw[9],  raw[10], raw[11],
                    raw[12], raw[13], raw[14], raw[15]
                )
            }
            return SocketEndpoint(address: .v6(octets), port: port)

        case .unixDomainSocket:
            throw NIOEndpointBridgeError.unsupportedAddressKind

        @unknown default:
            throw NIOEndpointBridgeError.unsupportedAddressKind
        }
    }
}

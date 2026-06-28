// SocketAddressCodec.swift
// Translates `SocketEndpoint`/`IPAddress` to/from POSIX `sockaddr_in`/
// `sockaddr_in6` at the syscall boundary. Embedded-clean: only the platform
// C library (Darwin/Glibc) and `P2PCoreTransport` value types, no Foundation,
// no `any`. All ports cross the boundary in network byte order; the public
// `SocketEndpoint.port` stays in host byte order.

#if !canImport(WASILibc)

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import P2PCoreTransport

/// Stateless conversions between `SocketEndpoint` and POSIX socket addresses.
///
/// `sockaddr_storage` is used as the carrier because it is large enough for both
/// `sockaddr_in` and `sockaddr_in6`; callers pass its actual length explicitly
/// so the IPv4/IPv6 family is unambiguous.
enum SocketAddressCodec {

    /// Encodes `endpoint` into a freshly zeroed `sockaddr_storage`, returning the
    /// storage and the number of significant bytes (`socklen_t`) the kernel
    /// expects for that family.
    ///
    /// - Returns: `(storage, length)` ready to pass to `sendto`/`bind`.
    static func encode(_ endpoint: SocketEndpoint) -> (storage: sockaddr_storage, length: socklen_t) {
        var storage = sockaddr_storage()
        switch endpoint.address {
        case let .v4(a, b, c, d):
            var sin = sockaddr_in()
            #if canImport(Darwin)
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            sin.sin_family = sa_family_t(AF_INET)
            sin.sin_port = endpoint.port.bigEndian
            // s_addr is in network byte order; the four octets are already in
            // network order, so pack them MSB-first into the big-endian word.
            let packed = (UInt32(a) << 24) | (UInt32(b) << 16) | (UInt32(c) << 8) | UInt32(d)
            sin.sin_addr.s_addr = packed.bigEndian
            withUnsafeMutableBytes(of: &storage) { raw in
                withUnsafeBytes(of: sin) { src in
                    raw.copyMemory(from: src)
                }
            }
            return (storage, socklen_t(MemoryLayout<sockaddr_in>.size))

        case let .v6(octets):
            var sin6 = sockaddr_in6()
            #if canImport(Darwin)
            sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            #endif
            sin6.sin6_family = sa_family_t(AF_INET6)
            sin6.sin6_port = endpoint.port.bigEndian
            // sin6_addr is 16 bytes in network order; copy the octets directly.
            withUnsafeMutableBytes(of: &sin6.sin6_addr) { dst in
                dst[0]  = octets.b0;  dst[1]  = octets.b1;  dst[2]  = octets.b2;  dst[3]  = octets.b3
                dst[4]  = octets.b4;  dst[5]  = octets.b5;  dst[6]  = octets.b6;  dst[7]  = octets.b7
                dst[8]  = octets.b8;  dst[9]  = octets.b9;  dst[10] = octets.b10; dst[11] = octets.b11
                dst[12] = octets.b12; dst[13] = octets.b13; dst[14] = octets.b14; dst[15] = octets.b15
            }
            withUnsafeMutableBytes(of: &storage) { raw in
                withUnsafeBytes(of: sin6) { src in
                    raw.copyMemory(from: src)
                }
            }
            return (storage, socklen_t(MemoryLayout<sockaddr_in6>.size))
        }
    }

    /// Decodes a `sockaddr_storage` (as filled by `recvfrom`) into a
    /// `SocketEndpoint`.
    ///
    /// - Returns: The decoded endpoint, or `nil` if the address family is neither
    ///   `AF_INET` nor `AF_INET6` (no silent default: an unknown family is a real
    ///   signal the caller must handle, not coerce to a bogus address).
    static func decode(_ storage: sockaddr_storage) -> SocketEndpoint? {
        var storage = storage
        let family = Int32(storage.ss_family)
        if family == AF_INET {
            let sin = withUnsafeBytes(of: &storage) { raw -> sockaddr_in in
                raw.loadUnaligned(as: sockaddr_in.self)
            }
            let host = UInt32(bigEndian: sin.sin_addr.s_addr)
            let a = UInt8((host >> 24) & 0xFF)
            let b = UInt8((host >> 16) & 0xFF)
            let c = UInt8((host >> 8) & 0xFF)
            let d = UInt8(host & 0xFF)
            let port = UInt16(bigEndian: sin.sin_port)
            return SocketEndpoint(address: .v4(a, b, c, d), port: port)
        }
        if family == AF_INET6 {
            let sin6 = withUnsafeBytes(of: &storage) { raw -> sockaddr_in6 in
                raw.loadUnaligned(as: sockaddr_in6.self)
            }
            let port = UInt16(bigEndian: sin6.sin6_port)
            var addr = sin6.sin6_addr
            let octets = withUnsafeBytes(of: &addr) { raw -> InlineIPv6 in
                InlineIPv6(
                    raw[0],  raw[1],  raw[2],  raw[3],
                    raw[4],  raw[5],  raw[6],  raw[7],
                    raw[8],  raw[9],  raw[10], raw[11],
                    raw[12], raw[13], raw[14], raw[15]
                )
            }
            return SocketEndpoint(address: .v6(octets), port: port)
        }
        return nil
    }

    /// The address family (`AF_INET` / `AF_INET6`) a `SocketEndpoint` lives in.
    static func family(of endpoint: SocketEndpoint) -> Int32 {
        endpoint.address.isIPv4 ? AF_INET : AF_INET6
    }
}

#endif

// POSIXSyscalls.swift
// Thin cross-platform aliases over the platform C library so the transport body
// reads identically on Darwin and Glibc/Musl. The raw names (`socket`, `bind`,
// `sendto`, `recvfrom`, `close`, `write`) collide with Swift method names in a
// few contexts and have slightly different constant types per platform; these
// shims pin the spellings. Embedded-clean: only the platform C library.

#if !canImport(WASILibc)

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// `SOCK_DGRAM` typed as `Int32` regardless of platform (it is an `Int32` macro
/// on Darwin and a `__socket_type` enum on Glibc).
@inline(__always)
var datagramSocketType: Int32 {
    #if canImport(Darwin)
    return SOCK_DGRAM
    #else
    return Int32(SOCK_DGRAM.rawValue)
    #endif
}

/// `bind(2)`.
@inline(__always)
func systemBind(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
    bind(fd, addr, len)
}

/// `setsockopt(2)`. The option value is passed as a raw pointer + length so the
/// same wrapper serves `Int32` flags (`SO_REUSEADDR`, `IP_MULTICAST_TTL`) and
/// the `ip_mreq` / `ipv6_mreq` membership structs.
@inline(__always)
func systemSetsockopt(
    _ fd: Int32,
    _ level: Int32,
    _ option: Int32,
    _ value: UnsafeRawPointer?,
    _ length: socklen_t
) -> Int32 {
    setsockopt(fd, level, option, value, length)
}

/// `sendto(2)`.
@inline(__always)
func systemSendto(
    _ fd: Int32,
    _ buffer: UnsafeRawPointer?,
    _ length: Int,
    _ dest: UnsafePointer<sockaddr>,
    _ destLen: socklen_t
) -> Int {
    sendto(fd, buffer, length, 0, dest, destLen)
}

/// `recvfrom(2)`.
@inline(__always)
func systemRecvfrom(
    _ fd: Int32,
    _ buffer: UnsafeMutableRawPointer?,
    _ length: Int,
    _ flags: Int32,
    _ src: UnsafeMutablePointer<sockaddr>,
    _ srcLen: UnsafeMutablePointer<socklen_t>
) -> Int {
    recvfrom(fd, buffer, length, flags, src, srcLen)
}

/// `write(2)` for the self-pipe wakeup byte.
@inline(__always)
func systemWrite(_ fd: Int32, _ buffer: UnsafeRawPointer?, _ length: Int) -> Int {
    write(fd, buffer, length)
}

/// `close(2)`.
@inline(__always)
func closeFD(_ fd: Int32) -> Int32 {
    close(fd)
}

/// The current value of `errno`.
///
/// The `errno` macro (`(*__error())` on Darwin, `(*__errno_location())` on
/// Glibc) is not importable under Embedded Swift, so read the thread-local error
/// slot through the underlying accessor function directly.
@inline(__always)
var currentErrno: Int32 {
    #if canImport(Darwin)
    return __error().pointee
    #elseif canImport(Glibc)
    return __errno_location().pointee
    #elseif canImport(Musl)
    return __errno_location().pointee
    #else
    return 0
    #endif
}

#endif

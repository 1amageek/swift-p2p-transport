# swift-p2p-transport

Concrete datagram transports for the `DatagramTransport` seam defined in
[`swift-p2p-core`](../swift-p2p-core). Provides an Embedded-clean raw-socket
implementation and a host-only SwiftNIO adapter, plus the platform
`AsyncTimer` implementations the stack runs on. Bytes cross the seam as the
stack's `[UInt8]` / `Span<UInt8>` currency.

> **Release status.** Current release: `0.2.2`.

## Requirements

- Swift 6.4 development snapshot `swift-6.4.x-DEVELOPMENT-SNAPSHOT-2026-07-23-a`
- macOS 26+ / iOS 26+
- Matching normal and Embedded WASM SDKs from the same snapshot

## Installation

Add swift-p2p-transport to your `Package.swift`:

```swift
.package(url: "https://github.com/1amageek/swift-p2p-transport.git", from: "0.2.2")
```

## Products

| Product | Concrete type | Notes |
|---|---|---|
| `P2PTransportPOSIX` | `POSIXDatagramTransport` | Embedded-clean raw-socket UDP; on WASI it compiles as an unavailable backend |
| `P2PTransportNIO` | `NIODatagramTransport` | Host-only adapter wrapping `NIOUDPTransport` from swift-nio-udp |

Both concrete transports are `public final class … Sendable` and
conform to `DatagramTransport`.

## Architecture

### The DatagramTransport seam

`DatagramTransport` is defined in `swift-p2p-core` (`P2PCoreTransport`), so
the protocol does not depend on NIO — this package inverts the dependency:
NIO is adapted *to* the core seam rather than leaking into it. The POSIX
implementation is the Embedded path; the NIO implementation
(`NIODatagramTransport`) is a host adapter that wraps swift-nio-udp's
`NIOUDPTransport` and bridges `SocketEndpoint` ↔ NIO `SocketAddress` via
`NIOSocketEndpointBridge`.

### POSIX transport

`POSIXDatagramTransport` is built on raw sockets with no Foundation, so it
compiles under Embedded Swift on POSIX-like targets. Its socket (`POSIXDatagramSocket`) uses a
self-pipe wakeup so a clean shutdown does not leak a blocked thread:

- The receive loop blocks in `poll(2)` over `{ socket fd, wakeup-read fd }`.
- `close()` is idempotent (guarded by a `closed` flag): it sets the flag and
  writes one byte to the wakeup pipe, which makes the in-flight `poll`
  return immediately so the inbound `AsyncSequence` terminates without a
  parked task or a hung `for await`.
- File descriptors are *not* closed in `close()` (to avoid racing an
  in-flight `poll`); they are released in `deinit`, once the last reference
  is gone and no receive loop can still be polling them. Descriptors are
  never reused while the transport is live.

WASI/WASM is different from POSIX: the SDK does not expose the raw socket,
pipe, poll, pthread, or multicast APIs this backend owns. The `P2PTransportPOSIX`
product therefore still compiles for WASI, but the concrete POSIX transport
fails construction and send/join operations with `TransportError.unsupportedPlatform`.
Higher layers must use a host-provided transport when real WASM networking is
available through the embedding environment.

### AsyncTimer implementations

`AsyncTimer` is the time seam from `swift-p2p-core`. This package ships the
platform implementations plus a platform default:

| Type | Platform | Mechanism |
|---|---|---|
| `POSIXAsyncTimer` | Embedded-clean | `clock_gettime(CLOCK_MONOTONIC)` + sliced `nanosleep` on a detached thread |
| `HostAsyncTimer` | Host-only | `ContinuousClock` + `Task.sleep(until:clock:)` |
| `WASIAsyncTimer` | Embedded WASI | WASI monotonic clock + bounded `poll_oneoff` waits |

`DefaultAsyncTimer` selects between them:

```swift
#if hasFeature(Embedded) && canImport(WASILibc)
public typealias DefaultAsyncTimer = WASIAsyncTimer
#elseif hasFeature(Embedded)
public typealias DefaultAsyncTimer = POSIXAsyncTimer
#else
public typealias DefaultAsyncTimer = HostAsyncTimer
#endif
```

Reach it via `AsyncTimer.platformDefault`. `HostAsyncTimer` is excluded from
the Embedded build.

### Dependencies

| Dependency | Reference |
|---|---|
| `swift-p2p-core` | `from: "0.3.2"` |
| `swift-ssl` | `from: "0.1.1"` |
| `swift-nio-udp` | `from: "1.1.4"` |

`P2PTransportNIO` consumes `NIOUDPTransport`; `P2PTransportPOSIX` does not
depend on NIO.

## Embedded build

Only `P2PTransportPOSIX` is Embedded-capable; it is gated on the
`P2P_TRANSPORT_EMBEDDED` environment variable (the `Lifetimes` feature is
always on for the Span surface). `P2PTransportNIO` and all tests are
host-only.

```bash
# Host build (default)
swift build

# Embedded build of the POSIX transport
P2P_TRANSPORT_EMBEDDED=1 P2P_CORE_EMBEDDED=1 \
  swift build \
    --swift-sdk swift-6.4.x-DEVELOPMENT-SNAPSHOT-2026-07-23-a_wasm-embedded \
    --target P2PTransportPOSIX \
    -c release
```

## Testing

Host builds run the POSIX, NIO, and cross-implementation parity suites with
the default toolchain (`P2PTransportPOSIXTests`, `P2PTransportNIOTests`,
`TransportParityTests`). The parity suite asserts the two transports behave
identically across the shared `DatagramTransport` seam.

```bash
TOOLCHAINS=org.swift.64202607231a \
  xcodebuild test \
    -scheme swift-p2p-transport-Package \
    -destination 'platform=macOS' \
    -only-testing:P2PTransportPOSIXTests \
    -only-testing:P2PTransportNIOTests \
    -only-testing:TransportParityTests
```

Compile the WASM regression gate with:

```bash
./scripts/verify-wasm.sh
```

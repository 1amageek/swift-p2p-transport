# swift-p2p-transport

Concrete datagram transports for the `DatagramTransport` seam defined in
[`swift-p2p-core`](../swift-p2p-core). Provides an Embedded-clean raw-socket
implementation and a host-only SwiftNIO adapter, plus the platform
`AsyncTimer` implementations the stack runs on. Bytes cross the seam as the
stack's `[UInt8]` / `Span<UInt8>` currency.

> **Release status.** Current release: `0.2.0`.

## Requirements

- Swift 6.2+ (tools version `6.2`)
- macOS 26+ / iOS 26+
- Swift 6.3.1+ with the Swift WASM SDK for `wasm32-unknown-wasip1` compile checks

## Installation

Add swift-p2p-transport to your `Package.swift`:

```swift
.package(url: "https://github.com/1amageek/swift-p2p-transport.git", from: "0.2.0")
```

## Products

| Product | Concrete type | Notes |
|---|---|---|
| `P2PTransportPOSIX` | `POSIXDatagramTransport` | Embedded-clean raw-socket UDP; on WASI it compiles as an unavailable backend |
| `P2PTransportNIO` | `NIODatagramTransport` | Host-only adapter wrapping `NIOUDPTransport` from swift-nio-udp |

Both concrete transports are `public final class … @unchecked Sendable` and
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
| `WASIUnavailableAsyncTimer` | Embedded WASI | build-only no-op; real WASI networking must be supplied by the embedder |

`DefaultAsyncTimer` selects between them:

```swift
#if hasFeature(Embedded) && canImport(WASILibc)
public typealias DefaultAsyncTimer = WASIUnavailableAsyncTimer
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
| `swift-p2p-core` | local path `../swift-p2p-core` |
| `swift-nio-udp` | local path `../swift-nio-udp` |

The swift-nio-udp dependency is a local path during development; for release
it switches to the published `1.1.2` tag (per milestone M8). `P2PTransportNIO`
consumes its `NIOUDPTransport` product; `P2PTransportPOSIX` does not depend
on NIO.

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
  swift build --target P2PTransportPOSIX -c release
```

## Testing

Host builds run the POSIX, NIO, and cross-implementation parity suites with
the default toolchain (`P2PTransportPOSIXTests`, `P2PTransportNIOTests`,
`TransportParityTests`). The parity suite asserts the two transports behave
identically across the shared `DatagramTransport` seam.

```bash
swift test
```

Compile the WASM regression gate with:

```bash
./scripts/verify-wasm.sh
```

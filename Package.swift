// swift-tools-version: 6.4
// REQUIRED: platforms .v26 needs PackageDescription 6.2 (Span availability on host;
// the protocol surface passes Span<UInt8> in/out via P2PCoreTransport).
import PackageDescription

// Embedded toggle controls the experimental Embedded feature + WMO for the
// POSIX transport target only. The NIO adapter and all test targets are NEVER
// built Embedded (NIO/Foundation are host-only).
//
// The Embedded compile gate is run with BOTH toggles set so the transitive
// P2PCoreTransport dependency is also compiled Embedded:
//   P2P_TRANSPORT_EMBEDDED=1 P2P_CORE_EMBEDDED=1 \
//     swift build --target P2PTransportPOSIX -c release
//
// `P2P_CORE_EMBEDDED` ALSO activates Embedded here: a downstream package that
// composes this transport into an Embedded module graph (swift-mDNS's Embedded
// multicast transport) sets only `P2P_CORE_EMBEDDED=1`, and an Embedded graph
// cannot import a non-Embedded module — so this target must build Embedded under
// either flag. The host build (neither flag set) is unaffected: Embedded stays
// off, the NIO adapter and tests build normally.
let embeddedEnabled = Context.environment["P2P_TRANSPORT_EMBEDDED"] == "1"
    || Context.environment["P2P_CORE_EMBEDDED"] == "1"

// Lifetimes is enabled in BOTH modes because the protocol surface passes
// Span<UInt8> in/out (P2PCoreTransport enables it; matched here).
let embeddedSettings: [SwiftSetting] = {
    var s: [SwiftSetting] = [.enableExperimentalFeature("Lifetimes")]
    if embeddedEnabled {
        s += [.enableExperimentalFeature("Embedded"), .unsafeFlags(["-wmo"])]
    }
    return s
}()

let package = Package(
    name: "swift-p2p-transport",
    platforms: [
        .macOS(.v26),   // Span/RawSpan are @available(macOS 26+) for the host build.
        .iOS(.v26),
    ],
    products: [
        .library(name: "P2PTransportPOSIX", targets: ["P2PTransportPOSIX"]),
        .library(name: "P2PTransportNIO",   targets: ["P2PTransportNIO"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/1amageek/swift-p2p-core.git",
            from: "0.3.2"
        ),
        .package(
            url: "https://github.com/1amageek/swift-ssl.git",
            from: "0.1.1"
        ),
        .package(url: "https://github.com/1amageek/swift-nio-udp.git", from: "1.1.4"),
    ],
    targets: [
        // ---- Embedded-clean POSIX transport: raw sockets, no Foundation/NIO/`any` ----
        .target(
            name: "P2PTransportPOSIX",
            dependencies: [
                .product(name: "P2PCoreTransport", package: "swift-p2p-core"),
                .product(name: "P2PCoreBytes",     package: "swift-ssl"),
                // AsyncTimer (the time+sleep seam) refines MonotonicClock, both
                // declared in P2PCoreCrypto; the POSIX/host timer impls conform it.
                .product(name: "P2PCoreCrypto",    package: "swift-ssl"),
            ],
            swiftSettings: embeddedSettings
        ),
        // ---- Host-only NIO adapter: conforms NIOUDPTransport to DatagramTransport ----
        .target(
            name: "P2PTransportNIO",
            dependencies: [
                .product(name: "P2PCoreTransport", package: "swift-p2p-core"),
                .product(name: "P2PCoreBytes",     package: "swift-ssl"),
                .product(name: "NIOUDPTransport",  package: "swift-nio-udp"),
            ]
        ),
        // ---- Tests (host-only, default toolchain) ----
        .testTarget(
            name: "P2PTransportPOSIXTests",
            dependencies: ["P2PTransportPOSIX"]
        ),
        .testTarget(
            name: "P2PTransportNIOTests",
            dependencies: ["P2PTransportNIO"]
        ),
        .testTarget(
            name: "TransportParityTests",
            dependencies: ["P2PTransportPOSIX", "P2PTransportNIO"]
        ),
    ]
)

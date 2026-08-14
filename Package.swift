// swift-tools-version: 6.4

import PackageDescription

// This package is intentionally empty. Datagram contracts and the POSIX
// backend moved to swift-networking. The canonical NIO-native UDP transport
// remains swift-nio-udp. Existing release tags remain available for historical
// builds. No compatibility products are published from main.
let package = Package(name: "swift-p2p-transport")

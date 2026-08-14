# swift-p2p-transport (retired)

This package has been retired. It no longer publishes products from `main`.
Historical releases remain available through existing Git tags.

```text
Former swift-p2p-transport responsibility
├── DatagramTransport contract -> swift-networking/NetworkingDatagram
├── POSIX UDP and multicast    -> swift-networking/NetworkingPOSIX
├── clocks and timers          -> swift-networking/NetworkingTime
└── NIO-native UDP             -> swift-nio-udp/NIOUDPTransport
```

There is no compatibility product or runtime fallback. `swift-nio-udp` remains
an active package and is not replaced by another NIO adapter package. Source
retained in this checkout is historical and is not part of the package graph.

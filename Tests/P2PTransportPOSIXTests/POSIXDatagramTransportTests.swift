// POSIXDatagramTransportTests.swift
// Host loopback tests for the raw-POSIX datagram transport: round-trip on v4 and
// v6, large/zero-length payloads, source-endpoint correctness, ephemeral-port
// binding, and close() terminating the incoming sequence without hanging.

import Testing
import P2PCoreTransport
@testable import P2PTransportPOSIX

@Suite("POSIXDatagramTransport loopback")
struct POSIXDatagramTransportTests {

    // MARK: - Helpers

    /// Awaits `operation`, failing if it does not complete within `seconds`.
    /// Guards every receive-based test against an indefinite hang.
    private func withTimeout<T: Sendable>(
        _ seconds: Double = 5.0,
        _ operation: @escaping @Sendable () async -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    struct TimeoutError: Error {}

    /// Sends `bytes` from `transport`. Constructs the borrowed span at the call
    /// boundary so the borrow never has to cross a suspension point.
    private func send(
        _ bytes: [UInt8],
        from transport: POSIXDatagramTransport,
        to endpoint: SocketEndpoint
    ) async throws {
        try await transport.send(bytes.span, to: endpoint)
    }

    /// Receives one datagram from `transport`, or returns nil on close.
    private func receiveOne(from transport: POSIXDatagramTransport) async -> Datagram? {
        var iterator = transport.incoming.makeAsyncIterator()
        return await iterator.next()
    }

    /// Drives a single send→receive exchange under a hang guard.
    private func exchange(
        receiver: POSIXDatagramTransport,
        sender: POSIXDatagramTransport,
        to receiverEndpoint: SocketEndpoint,
        payload: [UInt8]
    ) async throws -> Datagram? {
        try await withTimeout {
            async let incoming = self.receiveOne(from: receiver)
            // Give the receive loop a moment to enter poll().
            try? await Task.sleep(nanoseconds: 50_000_000)
            try? await self.send(payload, from: sender, to: receiverEndpoint)
            return await incoming
        }
    }

    private func loopbackV4(port: UInt16) -> SocketEndpoint {
        SocketEndpoint(v4: 127, 0, 0, 1, port: port)
    }

    private func loopbackV6(port: UInt16) -> SocketEndpoint {
        // ::1
        let addr = InlineIPv6(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)
        return SocketEndpoint(address: .v6(addr), port: port)
    }

    // MARK: - Round-trip v4

    @Test("IPv4 loopback round-trip delivers payload and correct source")
    func roundTripV4() async throws {
        let receiver = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))
        let sender = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))
        defer { Task { await receiver.close(); await sender.close() } }

        let receiverEndpoint = try #require(receiver.localEndpoint)
        let senderEndpoint = try #require(sender.localEndpoint)
        #expect(receiverEndpoint.port != 0)
        #expect(senderEndpoint.port != 0)

        let payload: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02]
        let datagram = try #require(try await exchange(
            receiver: receiver, sender: sender, to: receiverEndpoint, payload: payload
        ))

        #expect(datagram.payload == payload)
        #expect(datagram.source.port == senderEndpoint.port)
        #expect(datagram.source.address == loopbackV4(port: 0).address)
    }

    // MARK: - Round-trip v6

    @Test("IPv6 loopback round-trip delivers payload and correct source")
    func roundTripV6() async throws {
        let receiver = try POSIXDatagramTransport(bindingTo: loopbackV6(port: 0))
        let sender = try POSIXDatagramTransport(bindingTo: loopbackV6(port: 0))
        defer { Task { await receiver.close(); await sender.close() } }

        let receiverEndpoint = try #require(receiver.localEndpoint)
        let senderEndpoint = try #require(sender.localEndpoint)

        let payload: [UInt8] = Array("hello-v6".utf8)
        let datagram = try #require(try await exchange(
            receiver: receiver, sender: sender, to: receiverEndpoint, payload: payload
        ))

        #expect(datagram.payload == payload)
        #expect(datagram.source.port == senderEndpoint.port)
        #expect(datagram.source.address == loopbackV6(port: 0).address)
    }

    // MARK: - Large payload

    @Test("Large datagram (8 KiB) round-trips intact")
    func largeDatagram() async throws {
        let receiver = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))
        let sender = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))
        defer { Task { await receiver.close(); await sender.close() } }

        let receiverEndpoint = try #require(receiver.localEndpoint)
        var payload = [UInt8](repeating: 0, count: 8192)
        for index in payload.indices { payload[index] = UInt8(index & 0xFF) }

        let datagram = try #require(try await exchange(
            receiver: receiver, sender: sender, to: receiverEndpoint, payload: payload
        ))
        #expect(datagram.payload == payload)
    }

    // MARK: - Zero-length payload

    @Test("Zero-length datagram is delivered (not treated as EOF)")
    func zeroLengthDatagram() async throws {
        let receiver = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))
        let sender = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))
        defer { Task { await receiver.close(); await sender.close() } }

        let receiverEndpoint = try #require(receiver.localEndpoint)
        let datagram = try #require(try await exchange(
            receiver: receiver, sender: sender, to: receiverEndpoint, payload: []
        ))
        #expect(datagram.payload.isEmpty)
    }

    // MARK: - close() finishes incoming

    @Test("close() finishes the incoming sequence without hanging")
    func closeFinishesIncoming() async throws {
        let transport = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))

        let result = try await withTimeout {
            async let incoming = self.receiveOne(from: transport)
            // Let the receive loop enter poll(), then close.
            try? await Task.sleep(nanoseconds: 100_000_000)
            await transport.close()
            return await incoming
        }
        // A closed transport yields nil (loop ends), never hangs.
        #expect(result == nil)
    }

    // MARK: - messageTooLarge

    @Test("send rejects payloads above maximumDatagramSize")
    func sendRejectsOversize() async throws {
        let transport = try POSIXDatagramTransport(
            bindingTo: loopbackV4(port: 0),
            maximumDatagramSize: 16
        )
        defer { Task { await transport.close() } }

        let payload = [UInt8](repeating: 0xAA, count: 32)
        let target = loopbackV4(port: 9)
        await #expect(throws: TransportError.self) {
            try await self.send(payload, from: transport, to: target)
        }
    }

    // MARK: - send after close

    @Test("send after close throws .closed")
    func sendAfterClose() async throws {
        let transport = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))
        await transport.close()
        let target = loopbackV4(port: 9)
        await #expect(throws: TransportError.closed) {
            try await self.send([1, 2, 3], from: transport, to: target)
        }
    }
}

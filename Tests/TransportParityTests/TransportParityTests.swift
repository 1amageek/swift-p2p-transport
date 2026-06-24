// TransportParityTests.swift
// Behavioral parity between the raw-POSIX and NIO transports on loopback. Both
// are real UDP sockets, so they must be wire-compatible and present identical
// observable behavior: same payload delivered, same source endpoint shape.
// Cross-transport exchanges (POSIX↔NIO) prove they speak the same UDP.

import Testing
import P2PCoreTransport
import P2PTransportPOSIX
import P2PTransportNIO

@Suite("POSIX/NIO transport parity")
struct TransportParityTests {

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

    private func loopbackV4(port: UInt16) -> SocketEndpoint {
        SocketEndpoint(v4: 127, 0, 0, 1, port: port)
    }

    // MARK: - POSIX sender → NIO receiver

    @Test("POSIX → NIO: payload and source endpoint match")
    func posixToNIO() async throws {
        let receiver = try await NIODatagramTransport.make(bindingTo: loopbackV4(port: 0))
        let sender = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))
        defer { Task { await receiver.close(); await sender.close() } }

        let receiverEndpoint = try #require(await receiver.localEndpoint)
        let senderEndpoint = try #require(sender.localEndpoint)
        let payload: [UInt8] = [0x11, 0x22, 0x33, 0x44, 0x55]

        let datagram = try await withTimeout { () -> Datagram? in
            var iterator = receiver.incoming.makeAsyncIterator()
            async let incoming = iterator.next()
            try? await Task.sleep(nanoseconds: 50_000_000)
            try? await sender.send(payload.span, to: receiverEndpoint)
            return await incoming
        }

        let received = try #require(datagram)
        #expect(received.payload == payload)
        #expect(received.source.port == senderEndpoint.port)
        #expect(received.source.address == loopbackV4(port: 0).address)
    }

    // MARK: - NIO sender → POSIX receiver

    @Test("NIO → POSIX: payload and source endpoint match")
    func nioToPOSIX() async throws {
        let receiver = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))
        let sender = try await NIODatagramTransport.make(bindingTo: loopbackV4(port: 0))
        defer { Task { await receiver.close(); await sender.close() } }

        let receiverEndpoint = try #require(receiver.localEndpoint)
        let senderEndpoint = try #require(await sender.localEndpoint)
        let payload: [UInt8] = [0xAA, 0xBB, 0xCC]

        let datagram = try await withTimeout { () -> Datagram? in
            var iterator = receiver.incoming.makeAsyncIterator()
            async let incoming = iterator.next()
            try? await Task.sleep(nanoseconds: 50_000_000)
            try? await sender.send(payload.span, to: receiverEndpoint)
            return await incoming
        }

        let received = try #require(datagram)
        #expect(received.payload == payload)
        #expect(received.source.port == senderEndpoint.port)
        #expect(received.source.address == loopbackV4(port: 0).address)
    }

    // MARK: - Identical close() behavior

    @Test("close() finishes incoming identically for both transports")
    func closeParity() async throws {
        let posix = try POSIXDatagramTransport(bindingTo: loopbackV4(port: 0))
        let nio = try await NIODatagramTransport.make(bindingTo: loopbackV4(port: 0))

        let posixResult = try await withTimeout { () -> Datagram? in
            var iterator = posix.incoming.makeAsyncIterator()
            async let incoming = iterator.next()
            try? await Task.sleep(nanoseconds: 100_000_000)
            await posix.close()
            return await incoming
        }

        let nioResult = try await withTimeout { () -> Datagram? in
            var iterator = nio.incoming.makeAsyncIterator()
            async let incoming = iterator.next()
            try? await Task.sleep(nanoseconds: 100_000_000)
            await nio.close()
            return await incoming
        }

        // Both finish the stream (nil) on close — identical termination semantics.
        #expect(posixResult == nil)
        #expect(nioResult == nil)
    }
}

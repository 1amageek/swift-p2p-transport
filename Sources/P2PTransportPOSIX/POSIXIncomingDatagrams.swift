// POSIXIncomingDatagrams.swift
// The inbound side of `POSIXDatagramTransport`, exposed as a custom
// `AsyncSequence` (not `AsyncStream`). Probe P8 confirmed this exact shape —
// `associatedtype Incoming: AsyncSequence` satisfied by a hand-written
// `AsyncSequence` + `AsyncIteratorProtocol` — compiles under Embedded as a
// library target. Embedded-clean: no Foundation, no `any`, typed element.
//
// Termination / leak-freedom: the iterator drives the socket's blocking
// `receiveOne()`, which returns `.closed` as soon as `close()` writes the
// wakeup byte. There is no stored continuation and no detached task, so there
// is nothing to leak; `next()` simply returns `nil` once the socket is closed,
// ending every `for await` loop deterministically.

#if !canImport(WASILibc)

import _Concurrency   // REQUIRED under Embedded for AsyncSequence/AsyncIterator/Task (probe P10)
import P2PCoreTransport

/// The async sequence of inbound datagrams for a `POSIXDatagramTransport`.
///
/// Each `makeAsyncIterator()` shares the same underlying socket; a transport is
/// expected to be drained by a single consumer loop (the QUIC/SWIM engine).
public struct POSIXIncomingDatagrams: AsyncSequence {
    public typealias Element = Datagram

    private let socket: POSIXDatagramSocket

    init(socket: POSIXDatagramSocket) {
        self.socket = socket
    }

    public func makeAsyncIterator() -> Iterator {
        Iterator(socket: socket)
    }

    /// The iterator. Holds only a reference to the shared socket; all state lives
    /// in the socket itself, so dropping the iterator leaks nothing.
    public struct Iterator: AsyncIteratorProtocol {
        private let socket: POSIXDatagramSocket

        init(socket: POSIXDatagramSocket) {
            self.socket = socket
        }

        /// Returns the next datagram, or `nil` once the socket is closed.
        ///
        /// Honors task cancellation: a cancelled consumer stops iterating
        /// (the socket is closed by the transport's `close()`, which is the
        /// authoritative termination signal).
        public mutating func next() async -> Datagram? {
            while true {
                if Task.isCancelled { return nil }
                let outcome = socket.receiveOne()
                switch outcome {
                case let .datagram(datagram):
                    return datagram
                case .closed:
                    return nil
                case .retry:
                    continue
                case .ioFailure:
                    // A fatal socket error ends the stream. The send path
                    // surfaces I/O errors as typed throws; the inbound sequence
                    // cannot throw a typed error through `AsyncIteratorProtocol`
                    // here without erasing it, so it terminates the loop. The
                    // transport is left closed-equivalent for the consumer.
                    return nil
                }
            }
        }
    }
}

#endif

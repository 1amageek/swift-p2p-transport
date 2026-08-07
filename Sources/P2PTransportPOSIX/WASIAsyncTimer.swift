// WASIAsyncTimer.swift
// Embedded WASI monotonic time and deadline sleep backed directly by WASI libc.

#if hasFeature(Embedded) && canImport(WASILibc)

import _Concurrency
import P2PCoreCrypto
import WASILibc

/// A monotonic `AsyncTimer` for Embedded WASI.
///
/// `monotonicNanos()` reads the WASI monotonic clock. Deadline waits use short
/// `poll_oneoff` clock subscriptions so cancellation is observed without
/// returning a false success before the requested deadline.
public struct WASIAsyncTimer: AsyncTimer {
    private static let sliceNanos: UInt64 = 5_000_000

    public init() {}

    public func monotonicNanos() -> UInt64 {
        Self.nowNanos()
    }

    public func monotonicMillis() -> UInt64 {
        Self.nowNanos() / 1_000_000
    }

    public func sleep(untilNanos deadlineNanos: UInt64) async throws(CancellationError) {
        while true {
            if Task.isCancelled { throw CancellationError() }
            let now = Self.nowNanos()
            guard now < deadlineNanos else { return }
            Self.sleepSlice(min(deadlineNanos - now, Self.sliceNanos))
            await Task.yield()
        }
    }

    @inline(__always)
    private static func nowNanos() -> UInt64 {
        var ticks: __wasi_timestamp_t = 0
        let result = __wasi_clock_time_get(
            __wasi_clockid_t(1),
            1,
            &ticks
        )
        precondition(result == 0, "WASI monotonic clock read failed")
        return UInt64(ticks)
    }

    @inline(__always)
    private static func sleepSlice(_ nanoseconds: UInt64) {
        var subscription = __wasi_subscription_t()
        subscription.userdata = 0
        subscription.u.tag = __wasi_eventtype_t(0)
        subscription.u.u.clock.id = __wasi_clockid_t(1)
        subscription.u.u.clock.timeout = __wasi_timestamp_t(nanoseconds)
        subscription.u.u.clock.precision = 1
        subscription.u.u.clock.flags = 0

        var event = __wasi_event_t()
        var eventCount: __wasi_size_t = 0
        let result = __wasi_poll_oneoff(&subscription, &event, 1, &eventCount)
        precondition(result == 0, "WASI clock sleep failed")
        precondition(eventCount == 1, "WASI clock sleep produced no event")
        precondition(event.error == 0, "WASI clock event failed")
    }
}

#endif

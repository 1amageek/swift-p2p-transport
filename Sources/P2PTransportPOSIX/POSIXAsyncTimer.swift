// POSIXAsyncTimer.swift
// The Embedded-clean reference `AsyncTimer`: a monotonic time source backed by
// `clock_gettime(CLOCK_MONOTONIC)` plus a `sleep` that suspends to a deadline.
// Embedded-clean: only the platform C library + `_Concurrency`; no Foundation,
// no NIO, no `any`, no `ContinuousClock`, no `Task.sleep`. Typed throws.
//
// REFERENCE STATUS: `sleep(untilNanos:)` here parks via a POSIX `nanosleep`
// running on a detached thread, then resumes a `Never`-failure continuation.
// This compiles and runs on host, and COMPILES under Embedded `-c release`, but
// a real embedded deployment is expected to inject its OWN `AsyncTimer` whose
// `sleep` parks the task on the platform's actual timer/executor instead of
// occupying a thread. The Embedded concurrency runtime is the embedder's job
// (see `AsyncTimer`'s documentation); this type is the compile gate + a working
// host fallback, NOT a claim about the embedder's scheduler.

#if !canImport(WASILibc)

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import _Concurrency   // REQUIRED under Embedded for `async`/continuations (probe P10)
import P2PCoreCrypto

/// A monotonic `AsyncTimer` over the POSIX C library.
///
/// `monotonicNanos()` / `monotonicMillis()` read `CLOCK_MONOTONIC`;
/// `sleep(untilNanos:)` parks until the deadline. The deadline is interpreted on
/// the same `CLOCK_MONOTONIC` timeline `monotonicNanos()` reports.
public struct POSIXAsyncTimer: AsyncTimer {

    public init() {}

    // MARK: - MonotonicClock (time source)

    /// Monotonic nanoseconds since an arbitrary fixed epoch (`CLOCK_MONOTONIC`).
    public func monotonicNanos() -> UInt64 {
        Self.nowNanos()
    }

    /// Monotonic milliseconds since an arbitrary fixed epoch.
    public func monotonicMillis() -> UInt64 {
        Self.nowNanos() / 1_000_000
    }

    // MARK: - AsyncTimer (deadline sleep)

    /// Suspends until `CLOCK_MONOTONIC` reaches `deadlineNanos`.
    ///
    /// Returns promptly if the deadline is already in the past. Honors task
    /// cancellation: cancelling the task unblocks the wait within one slice and
    /// throws ``CancellationError`` instead of completing the sleep. The wait
    /// itself runs a sliced `nanosleep` on a detached thread (see the
    /// reference-status note at the top of the file).
    public func sleep(untilNanos deadlineNanos: UInt64) async throws(CancellationError) {
        // Fast paths: already cancelled, or nothing to wait for.
        if Task.isCancelled { throw CancellationError() }
        if deadlineNanos <= Self.nowNanos() { return }

        // A control handle the cancellation handler can signal without capturing
        // the (non-Sendable-by-spelling) continuation. The resumer is created
        // here, started inside the continuation, and signalled by `onCancel`.
        let control = SleepControl()

        // Park on a detached thread (sliced `nanosleep`), resuming a Never-failure
        // continuation when the deadline elapses OR cancellation is observed. A
        // throwing continuation (`any Error`) is forbidden under Embedded (probe
        // #12), so cancellation is modeled as a resumed `Bool`, not a thrown
        // error across the continuation boundary.
        let cancelled = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let resumer = SleepResumer(continuation: continuation)
                control.attach(resumer)
                // If cancellation already fired (between the early check and now),
                // `attach` will have recorded it; start the wait regardless — the
                // resumer observes the cancelled flag on its first slice.
                resumer.start(deadlineNanos: deadlineNanos)
            }
        } onCancel: {
            control.signalCancellation()
        }

        if cancelled || Task.isCancelled { throw CancellationError() }
    }

    // MARK: - Time read

    /// Reads `CLOCK_MONOTONIC` as nanoseconds.
    @inline(__always)
    static func nowNanos() -> UInt64 {
        var ts = timespec()
        // CLOCK_MONOTONIC is available on Darwin and Glibc/Musl; a non-zero
        // return is an unrecoverable kernel fault for a clock read, so trapping
        // is correct (no caller could do anything useful with a "no time"
        // error, and silently returning 0 would corrupt every deadline).
        let result = clock_gettime(CLOCK_MONOTONIC, &ts)
        precondition(result == 0, "clock_gettime(CLOCK_MONOTONIC) failed")
        let seconds = UInt64(ts.tv_sec)
        let nanos = UInt64(ts.tv_nsec)
        return seconds &* 1_000_000_000 &+ nanos
    }
}

#endif

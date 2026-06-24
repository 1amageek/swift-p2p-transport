// HostAsyncTimer.swift
// The host `AsyncTimer`: `ContinuousClock` for the monotonic time source and
// `Task.sleep(until:clock:)` for the deadline sleep. HOST-ONLY — the entire file
// is excluded from the Embedded build (`#if !hasFeature(Embedded)`), because
// `ContinuousClock` and `Task.sleep` are `@available(*, unavailable)` under
// Embedded Swift. This mirrors the existing host-only-file convention (the
// `#if`-gated seam impls): the Embedded path uses `POSIXAsyncTimer` instead.
//
// Keeping this in the same target as `POSIXAsyncTimer` lets `platformDefault`
// (see `AsyncTimerPlatformDefault.swift`) select between the two without the
// Embedded-clean POSIX target taking a host-only dependency.

#if !hasFeature(Embedded)

import _Concurrency
import P2PCoreCrypto

/// A host `AsyncTimer` backed by the standard-library `ContinuousClock`.
///
/// `monotonicNanos()` reports nanoseconds since the timer's construction;
/// `sleep(untilNanos:)` suspends via `Task.sleep(until:clock:)`, which is fully
/// cancellation-aware (a cancelled wait throws `CancellationError`).
public struct HostAsyncTimer: AsyncTimer {
    private let origin: ContinuousClock.Instant
    private let clock = ContinuousClock()

    public init() {
        self.origin = ContinuousClock.now
    }

    // MARK: - MonotonicClock (time source)

    /// Monotonic nanoseconds since this timer was created.
    public func monotonicNanos() -> UInt64 {
        let elapsed = ContinuousClock.now - origin
        let (seconds, attoseconds) = elapsed.components
        return UInt64(max(0, seconds)) &* 1_000_000_000
            &+ UInt64(max(0, attoseconds) / 1_000_000_000)
    }

    /// Monotonic milliseconds since this timer was created.
    public func monotonicMillis() -> UInt64 {
        monotonicNanos() / 1_000_000
    }

    // MARK: - AsyncTimer (deadline sleep)

    /// Suspends until `monotonicNanos()` reaches `deadlineNanos`.
    ///
    /// Returns promptly if the deadline is already in the past. Translates the
    /// absolute monotonic deadline into a `ContinuousClock.Instant` relative to
    /// the timer's origin and sleeps to it.
    ///
    /// - Throws: `CancellationError` if the task is cancelled while suspended.
    public func sleep(untilNanos deadlineNanos: UInt64) async throws(CancellationError) {
        let now = monotonicNanos()
        if deadlineNanos <= now { return }
        let waitNanos = deadlineNanos - now
        let instant = ContinuousClock.now.advanced(by: .nanoseconds(waitNanos))
        do {
            try await Task.sleep(until: instant, clock: clock)
        } catch {
            // `Task.sleep` throws only `CancellationError`; re-surface it as the
            // protocol's typed error. No other error type can reach here.
            throw CancellationError()
        }
    }
}

#endif

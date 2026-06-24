// AsyncTimerTests.swift
// Host tests for the `AsyncTimer` timer seam: monotonic `monotonicNanos()`,
// `sleep(untilNanos:)` actually waiting ~the requested duration, and
// cancellation throwing `CancellationError`. Both concrete timers are exercised
// (the host `HostAsyncTimer` and the Embedded/POSIX reference `POSIXAsyncTimer`,
// which also runs on host). These tests inject the timer directly, so they never
// depend on a particular driver.

import Testing
import P2PCoreCrypto
@testable import P2PTransportPOSIX

@Suite("AsyncTimer seam")
struct AsyncTimerTests {

    // MARK: - Monotonicity

    @Test("HostAsyncTimer.monotonicNanos is non-decreasing")
    func hostMonotonic() async throws {
        let timer = HostAsyncTimer()
        var previous = timer.monotonicNanos()
        for _ in 0..<1_000 {
            let current = timer.monotonicNanos()
            #expect(current >= previous)
            previous = current
        }
    }

    @Test("POSIXAsyncTimer.monotonicNanos is non-decreasing")
    func posixMonotonic() async throws {
        let timer = POSIXAsyncTimer()
        var previous = timer.monotonicNanos()
        for _ in 0..<1_000 {
            let current = timer.monotonicNanos()
            #expect(current >= previous)
            previous = current
        }
    }

    @Test("monotonicNanos advances across a real sleep")
    func advancesAcrossSleep() async throws {
        let timer = HostAsyncTimer()
        let before = timer.monotonicNanos()
        try await timer.sleep(untilNanos: before + 20_000_000)   // +20ms
        let after = timer.monotonicNanos()
        #expect(after > before)
    }

    // MARK: - Sleep duration

    @Test("HostAsyncTimer.sleep waits approximately the requested duration")
    func hostSleepWaits() async throws {
        let timer = HostAsyncTimer()
        let waitNanos: UInt64 = 50_000_000   // 50 ms
        let start = timer.monotonicNanos()
        try await timer.sleep(untilNanos: start + waitNanos)
        let elapsed = timer.monotonicNanos() - start
        // At least the requested duration (allow scheduler slop on the upper end).
        #expect(elapsed >= waitNanos)
        #expect(elapsed < waitNanos + 500_000_000)
    }

    @Test("POSIXAsyncTimer.sleep waits approximately the requested duration")
    func posixSleepWaits() async throws {
        let timer = POSIXAsyncTimer()
        let waitNanos: UInt64 = 50_000_000   // 50 ms
        let start = timer.monotonicNanos()
        try await timer.sleep(untilNanos: start + waitNanos)
        let elapsed = timer.monotonicNanos() - start
        #expect(elapsed >= waitNanos)
        #expect(elapsed < waitNanos + 500_000_000)
    }

    @Test("sleep to a past deadline returns promptly")
    func pastDeadlineReturnsPromptly() async throws {
        let timer = HostAsyncTimer()
        let now = timer.monotonicNanos()
        let deadline = now > 1_000_000 ? now - 1_000_000 : 0
        let start = timer.monotonicNanos()
        try await timer.sleep(untilNanos: deadline)
        let elapsed = timer.monotonicNanos() - start
        // Should not have waited any meaningful time.
        #expect(elapsed < 50_000_000)
    }

    // MARK: - Cancellation

    @Test("HostAsyncTimer.sleep throws CancellationError when cancelled")
    func hostSleepCancellation() async throws {
        let timer = HostAsyncTimer()
        let task = Task { () -> Bool in
            do {
                // A long deadline so cancellation, not elapse, ends the wait.
                try await timer.sleep(untilNanos: timer.monotonicNanos() + 60_000_000_000)
                return false   // completed without cancellation: unexpected
            } catch {
                // `sleep` is typed `throws(CancellationError)`, so `error` is
                // statically `CancellationError` here — reaching this branch IS
                // the cancellation observation.
                _ = error
                return true
            }
        }
        // Give the task a moment to enter the sleep, then cancel.
        try await timer.sleep(untilNanos: timer.monotonicNanos() + 50_000_000)
        task.cancel()
        let threwCancellation = await task.value
        #expect(threwCancellation)
    }

    @Test("POSIXAsyncTimer.sleep throws CancellationError when cancelled")
    func posixSleepCancellation() async throws {
        let timer = POSIXAsyncTimer()
        let task = Task { () -> Bool in
            do {
                try await timer.sleep(untilNanos: timer.monotonicNanos() + 60_000_000_000)
                return false
            } catch {
                _ = error
                return true
            }
        }
        try await timer.sleep(untilNanos: timer.monotonicNanos() + 50_000_000)
        task.cancel()
        let threwCancellation = await task.value
        #expect(threwCancellation)
    }

    // MARK: - platformDefault

    @Test("platformDefault yields a usable timer")
    func platformDefaultUsable() async throws {
        let timer = DefaultAsyncTimer.platformDefault
        let before = timer.monotonicNanos()
        try await timer.sleep(untilNanos: before + 10_000_000)   // +10ms
        #expect(timer.monotonicNanos() >= before)
    }
}

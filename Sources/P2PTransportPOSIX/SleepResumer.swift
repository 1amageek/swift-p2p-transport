// SleepResumer.swift
// The detached-thread backing for `POSIXAsyncTimer.sleep(untilNanos:)`: it runs a
// blocking `nanosleep` on a fresh pthread, sliced so task cancellation is
// observed promptly, and resumes a `Never`-failure continuation when the wait
// elapses or is cancelled. Embedded-clean: only the platform C library +
// `_Concurrency`; no Foundation, no `any` in the public surface.
//
// REFERENCE STATUS: occupying a thread per outstanding sleep is fine for the
// host fallback and the Embedded compile gate, but a production embedder is
// expected to inject its own `AsyncTimer` that parks the task on its real
// timer/executor (see `POSIXAsyncTimer`'s reference note). This type exists so
// the seam has a working, compiling `sleep` on every POSIX platform.
//
// Cancellation: the helper thread sleeps in short slices and re-checks a shared
// `cancelled` flag between slices, so `cancel()` unblocks the wait within one
// slice instead of after the full deadline. The flag is guarded by the same
// `Synchronization.Mutex` on Native and Embedded targets (no `await` held).

#if !canImport(WASILibc)

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import _Concurrency
import Synchronization

/// Parks a `Never`-failure continuation until a relative deadline elapses or the
/// resumer is cancelled, using a sliced detached `nanosleep` thread.
///
/// A class (not a struct) because it must outlive the `start` call: the spawned
/// thread owns it via an unmanaged reference until the wait completes and the
/// continuation is resumed, at which point the reference is released.
final class SleepResumer: Sendable {

    /// Per-slice cap so cancellation is observed within ~5 ms.
    private static let sliceNanos: UInt64 = 5_000_000

    private let continuation: CheckedContinuation<Bool, Never>
    private let state = Mutex(SleepResumerState())

    init(continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    /// Spawns a detached thread that waits until `deadlineNanos` (absolute
    /// `CLOCK_MONOTONIC` nanos) or cancellation, then resumes the continuation.
    /// If the thread cannot be created, resumes immediately so the caller never
    /// hangs — an explicit, reported degradation path (the caller re-checks
    /// `Task.isCancelled` after resuming).
    func start(deadlineNanos: UInt64) {
        state.withLock { $0.deadlineNanos = deadlineNanos }

        let unmanaged = Unmanaged.passRetained(self)

        // `pthread_t` is a bare integer handle on Glibc/Musl but an
        // `OpaquePointer?` on Darwin (no zero-arg initializer), so the handle
        // storage and the detach call are spelled per-platform.
        #if canImport(Glibc) || canImport(Musl)
        var thread = pthread_t()
        let created = pthread_create(
            &thread,
            nil,
            { rawArgument in
                SleepResumer.run(rawArgument)
                return nil
            },
            unmanaged.toOpaque()
        )
        guard created == 0 else {
            unmanaged.release()
            resumeOnce(cancelled: false)
            return
        }
        pthread_detach(thread)
        #else
        var thread: pthread_t? = nil
        let created = pthread_create(
            &thread,
            nil,
            { rawArgument in
                SleepResumer.run(rawArgument)
                return nil
            },
            unmanaged.toOpaque()
        )
        guard created == 0, let thread else {
            unmanaged.release()
            resumeOnce(cancelled: false)
            return
        }
        pthread_detach(thread)
        #endif
    }

    /// Requests prompt termination of an in-flight wait. The helper thread
    /// observes the flag within one slice and resumes with `cancelled == true`.
    func cancel() {
        state.withLock { $0.cancelled = true }
    }

    /// The thread entry point: reconstruct the owning reference and run the wait.
    private static func run(_ rawArgument: UnsafeMutableRawPointer?) {
        guard let rawArgument else { return }
        let resumer = Unmanaged<SleepResumer>.fromOpaque(rawArgument).takeRetainedValue()
        resumer.waitLoop()
    }

    /// Sleeps in slices until the deadline passes or cancellation is observed.
    private func waitLoop() {
        while true {
            let snapshot: (cancelled: Bool, deadlineNanos: UInt64) = state.withLock {
                ($0.cancelled, $0.deadlineNanos)
            }
            if snapshot.cancelled {
                resumeOnce(cancelled: true)
                return
            }
            let now = POSIXAsyncTimer.nowNanos()
            if now >= snapshot.deadlineNanos {
                resumeOnce(cancelled: false)
                return
            }
            let remaining = snapshot.deadlineNanos - now
            let slice = remaining < Self.sliceNanos ? remaining : Self.sliceNanos
            sleepSlice(slice)
        }
    }

    /// Blocks in `nanosleep` for `nanoseconds`, retrying across signal
    /// interruptions.
    private func sleepSlice(_ nanoseconds: UInt64) {
        var request = timespec(
            tv_sec: Int(nanoseconds / 1_000_000_000),
            tv_nsec: Int(nanoseconds % 1_000_000_000)
        )
        var remaining = timespec()
        while nanosleep(&request, &remaining) != 0 {
            if currentErrno == EINTR {
                request = remaining
                continue
            }
            // Any other error: stop this slice; the outer loop re-evaluates the
            // deadline and cancellation.
            break
        }
    }

    /// Resumes the continuation exactly once.
    private func resumeOnce(cancelled: Bool) {
        let shouldResume: Bool = state.withLock {
            if $0.resumed { return false }
            $0.resumed = true
            return true
        }
        guard shouldResume else { return }
        continuation.resume(returning: cancelled)
    }
}

private struct SleepResumerState: Sendable {
    var deadlineNanos: UInt64 = 0
    var cancelled = false
    var resumed = false
}

#endif

// SleepControl.swift
// A tiny cancellation bridge for `POSIXAsyncTimer.sleep(untilNanos:)`. The task
// cancellation handler may fire BEFORE the `SleepResumer` is attached (there is
// a window between installing the handler and creating the resumer inside the
// continuation), so a raw `onCancel` that forwarded straight to the resumer
// could lose an early cancel. `SleepControl` records cancellation if it arrives
// first, then delivers it the moment the resumer attaches. Embedded-clean: the
// shared state uses `Synchronization.Mutex`; no Foundation or existential state.

#if !canImport(WASILibc)

import Synchronization

/// Bridges a task cancellation signal to a (possibly not-yet-attached)
/// ``SleepResumer``.
///
/// The captured `onCancel` closure must be `Sendable`; this handle is the value
/// it captures, while the continuation remains owned by `SleepResumer`.
final class SleepControl: Sendable {
    private let state = Mutex(SleepControlState())

    init() {}

    /// Records the resumer and, if cancellation already arrived, signals it now.
    func attach(_ resumer: SleepResumer) {
        let alreadyCancelled: Bool = state.withLock {
            $0.resumer = resumer
            return $0.cancelledEarly
        }
        if alreadyCancelled { resumer.cancel() }
    }

    /// Signals cancellation: forwards to the resumer if attached, otherwise
    /// records it so `attach` delivers it.
    func signalCancellation() {
        let target: SleepResumer? = state.withLock {
            $0.cancelledEarly = true
            return $0.resumer
        }
        target?.cancel()
    }
}

private struct SleepControlState: Sendable {
    var resumer: SleepResumer?
    var cancelledEarly = false
}

#endif

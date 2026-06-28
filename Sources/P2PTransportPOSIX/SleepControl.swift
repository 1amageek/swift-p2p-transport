// SleepControl.swift
// A tiny cancellation bridge for `POSIXAsyncTimer.sleep(untilNanos:)`. The task
// cancellation handler may fire BEFORE the `SleepResumer` is attached (there is
// a window between installing the handler and creating the resumer inside the
// continuation), so a raw `onCancel` that forwarded straight to the resumer
// could lose an early cancel. `SleepControl` records cancellation if it arrives
// first, then delivers it the moment the resumer attaches. Embedded-clean: only
// `POSIXLock`; no Foundation, no `any` in the public surface.

#if !canImport(WASILibc)

/// Bridges a task cancellation signal to a (possibly not-yet-attached)
/// ``SleepResumer``.
///
/// `@unchecked Sendable`: the two fields are mutated only under `lock`, and the
/// captured `onCancel` closure must be `Sendable` — this handle is the Sendable
/// thing it captures (not the continuation).
final class SleepControl: @unchecked Sendable {
    private let lock = POSIXLock()
    private var resumer: SleepResumer?
    private var cancelledEarly = false

    init() {}

    /// Records the resumer and, if cancellation already arrived, signals it now.
    func attach(_ resumer: SleepResumer) {
        let alreadyCancelled: Bool = lock.withLock {
            self.resumer = resumer
            return cancelledEarly
        }
        if alreadyCancelled { resumer.cancel() }
    }

    /// Signals cancellation: forwards to the resumer if attached, otherwise
    /// records it so `attach` delivers it.
    func signalCancellation() {
        let target: SleepResumer? = lock.withLock {
            cancelledEarly = true
            return resumer
        }
        target?.cancel()
    }
}

#endif

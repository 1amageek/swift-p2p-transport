// WASIUnavailableAsyncTimer.swift
// Embedded WASI has no POSIX monotonic clock in this target. The POSIX transport
// is unavailable there, so this timer only keeps the shared API buildable.

#if hasFeature(Embedded) && canImport(WASILibc)

import _Concurrency
import P2PCoreCrypto

public struct WASIUnavailableAsyncTimer: AsyncTimer {
    public init() {}

    public func monotonicNanos() -> UInt64 {
        0
    }

    public func monotonicMillis() -> UInt64 {
        0
    }

    public func sleep(untilNanos deadlineNanos: UInt64) async throws(CancellationError) {
        if Task.isCancelled {
            throw CancellationError()
        }
    }
}

#endif

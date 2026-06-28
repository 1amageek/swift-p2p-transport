// POSIXLock.swift
// A minimal `pthread_mutex`-backed lock. The POSIX C library is available
// everywhere this transport runs (Darwin / Glibc / Musl, host and Embedded),
// so it is the most portable mutual-exclusion primitive for guarding the small
// amount of shared state (closed flag, fds) the transport mutates from both the
// `close()` path and the receive loop. Embedded-clean: no Foundation, no
// Synchronization-module dependency, no `any`.

#if !canImport(WASILibc)

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A non-recursive mutex over `pthread_mutex_t`.
///
/// Held only for the microsecond-scale critical sections that read/flip the
/// transport's `closed` flag and snapshot file descriptors; no `await` ever
/// occurs while the lock is held (rule: locks guard memory, actors guard I/O).
final class POSIXLock: @unchecked Sendable {
    private let mutex: UnsafeMutablePointer<pthread_mutex_t>

    init() {
        mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
        mutex.initialize(to: pthread_mutex_t())
        let result = pthread_mutex_init(mutex, nil)
        // A failed mutex init is unrecoverable and means the process is out of
        // kernel resources; trapping is correct (there is no caller that could
        // do anything useful with the error, and silently continuing would let
        // unsynchronized access through).
        precondition(result == 0, "pthread_mutex_init failed")
    }

    deinit {
        pthread_mutex_destroy(mutex)
        mutex.deinitialize(count: 1)
        mutex.deallocate()
    }

    /// Runs `body` with the lock held, releasing it on every exit path.
    ///
    /// Typed-throws-generic over the body's error so it stays Embedded-clean
    /// (untyped `rethrows` is rejected under Embedded Swift).
    @inline(__always)
    func withLock<R, E: Error>(_ body: () throws(E) -> R) throws(E) -> R {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return try body()
    }
}

#endif

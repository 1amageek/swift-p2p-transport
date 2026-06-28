// AsyncTimerPlatformDefault.swift
// The per-build selection of the default concrete `AsyncTimer`. This is the ONLY
// file that decides which timer the facade/driver gets by default; the `#if`
// lives here (and in `HostAsyncTimer.swift`'s guard), never in driver logic.
//
//   host  (default):     DefaultAsyncTimer = HostAsyncTimer          (ContinuousClock)
//   Embedded POSIX:      DefaultAsyncTimer = POSIXAsyncTimer         (clock_gettime)
//   Embedded WASI:       DefaultAsyncTimer = WASIUnavailableAsyncTimer
//
// A driver takes a concrete `T: AsyncTimer` (no `any`); the facade constructs
// `AsyncTimer.platformDefault` and passes it down. Tests inject a fake timer,
// which removes `Task.sleep`/`ContinuousClock` from unit tests entirely.

import P2PCoreCrypto

#if hasFeature(Embedded) && canImport(WASILibc)
/// The default concrete `AsyncTimer` for Embedded WASI. POSIX clocks are not
/// available there, and the POSIX transport itself is an unavailable backend.
public typealias DefaultAsyncTimer = WASIUnavailableAsyncTimer
#elseif hasFeature(Embedded)
/// The default concrete `AsyncTimer` for this build: the Embedded/POSIX timer.
public typealias DefaultAsyncTimer = POSIXAsyncTimer
#else
/// The default concrete `AsyncTimer` for this build: the host timer.
public typealias DefaultAsyncTimer = HostAsyncTimer
#endif

extension AsyncTimer where Self == DefaultAsyncTimer {
    /// The platform's default `AsyncTimer`.
    ///
    /// On host this is ``HostAsyncTimer`` (`ContinuousClock` + `Task.sleep`); on
    /// Embedded it is ``POSIXAsyncTimer`` (`clock_gettime` + the reference
    /// `nanosleep` wait). The facade constructs this and injects it into the
    /// generic driver, so the driver source never names a platform type.
    public static var platformDefault: DefaultAsyncTimer {
        DefaultAsyncTimer()
    }
}

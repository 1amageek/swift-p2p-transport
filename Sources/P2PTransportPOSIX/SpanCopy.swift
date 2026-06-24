// SpanCopy.swift
// Copies a borrowed `Span<UInt8>` into an owned `[UInt8]`. The only safe way to
// hand a span's bytes to a syscall whose pointer must not outlive the borrow's
// closure nesting; the copy is negligible against the I/O. Embedded-clean.

import P2PCoreTransport

/// Returns an owned copy of `span`'s bytes.
@inline(__always)
func spanToArray(_ span: Span<UInt8>) -> [UInt8] {
    var array = [UInt8]()
    array.reserveCapacity(span.count)
    for index in 0..<span.count {
        array.append(span[index])
    }
    return array
}

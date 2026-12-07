// ZipInflate.swift
//
// BrewStore — native inflate for ZIP entries (method 8, deflate).
// Thin Swift wrapper over the CZlib C target (system zlib), adapted from
// CookieScript's ZipExtractor (v1.0.4). Kept in its own file so the ZIP
// central-directory parser (ZipArchive.swift) stays Foundation-only and
// host-testable.
//
// BrewStore v1.0.1 — GPL-3.0.

import CZlib
import Foundation

/// Native inflate helpers. Never traps: any bad input returns nil.
enum ZipInflate {
    /// Inflate one raw-deflate stream (ZIP method 8, RFC 1951). Returns nil
    /// on any failure, including a size mismatch.
    /// `maxFileBytes` defaults to the legacy 50 MB cap; callers
    /// handling real .ipa files pass `ZipArchive.ZipLimits.ipa.perFile`.
    static func inflateRaw(_ compressed: Data, expectedSize: Int, maxFileBytes: Int = ZipArchive.maxFileBytes) -> Data? {
        inflate(compressed, expectedSize: expectedSize, raw: true, maxFileBytes: maxFileBytes)
    }

    /// Inflate one zlib-wrapped deflate stream (RFC 1950). Fallback for
    /// odd zlib-wrapped entries.
    static func inflateZlib(_ compressed: Data, expectedSize: Int, maxFileBytes: Int = ZipArchive.maxFileBytes) -> Data? {
        inflate(compressed, expectedSize: expectedSize, raw: false, maxFileBytes: maxFileBytes)
    }

    private static func inflate(_ compressed: Data, expectedSize: Int, raw: Bool, maxFileBytes: Int) -> Data? {
        guard expectedSize >= 0, expectedSize <= maxFileBytes else { return nil }
        if expectedSize == 0 { return Data() }
        guard !compressed.isEmpty else { return nil }
        var out = Data(count: expectedSize)
        var produced = 0
        let ok: Int32 = out.withUnsafeMutableBytes { dst in
            compressed.withUnsafeBytes { src in
                guard let s = src.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let d = dst.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return Int32(0) }
                var n = 0
                let r = raw
                    ? ck_inflate_raw(s, compressed.count, d, expectedSize, &n)
                    : ck_inflate_zlib(s, compressed.count, d, expectedSize, &n)
                produced = n
                return r
            }
        }
        guard ok == 1, produced == expectedSize else { return nil }
        return out
    }
}

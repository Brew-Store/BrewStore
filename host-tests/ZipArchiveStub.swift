// ZipArchiveStub.swift
//
// TEST-ONLY stand-in for the shared ZipArchive zip reader.
//
// The signing code (BruSigningModels, BruSigningEngine,
// BruTweakExtractor) reads .ipa/.zip files through ZipArchive
// (`parse(zipData:)` / `decode(_:)` / `Entry.path`) — the shared
// utility another worker owns, which is not in the BrewStore tree
// yet. The host tests do not exercise zip parsing (they test the
// options wiring and the pure helpers), so this stub provides the
// exact API shape with no-op behaviour: `parse` returns no entries,
// so `BruIpaInfo.read` falls back to the file-name info. When the
// real ZipArchive lands, delete this file and compile the real one
// instead — the call sites already match its API.
//
// It is NOT part of the app and must never be added to Package.swift.

import Foundation

enum ZipArchive {
    struct Entry {
        var path: String
        init(path: String) { self.path = path }
    }

    /// Mirrors the real ZipArchive.ZipLimits shape (v1.0.1) so call
    /// sites that pass `.ipa` / `.strict` compile against the stub.
    struct ZipLimits {
        var perFile: Int
        var total: Int
        static let strict = ZipLimits(perFile: 50_000_000, total: 100_000_000)
        static let ipa = ZipLimits(perFile: 500_000_000, total: 2_000_000_000)
    }

    static let maxFileBytes = 50_000_000
    static let maxTotalBytes = 100_000_000

    static func parse(zipData: Data, limits: ZipLimits = .strict) throws -> [Entry] {
        // Test-only stand-in: no entries. Real implementation is the
        // shared utility (PeakBrowser's Extensions/ZipArchive.swift
        // shape: stored + deflate, CZlib inflate).
        return []
    }

    static func decode(_ entry: Entry, maxFileBytes: Int = maxFileBytes) throws -> Data {
        return Data()
    }
}

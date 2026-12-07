// BrewScopedFile.swift — v1.0.7.
//
// Staging for security-scoped picked files.
//
// SwiftUI `.fileImporter` hands back security-scoped URLs (Apple's
// docs: call `startAccessingSecurityScopedResource()` to access them).
// The scope must wrap the actual read, on the same execution context:
// starting the scope on the main actor and reading later inside a
// `Task.detached` is a documented broken pattern — the detached task
// runs on a thread that does not hold the scope, so the copy fails
// with a permission error and the import looks like "the file picker
// doesn't work". Every staged copy here does start + copy + stop
// inside ONE synchronous operation, and callers never hold a scoped
// URL across an await.

import Foundation

enum BrewScopedFile {
    /// Copies `url` into `directory/<prefix>-<uuid>-<lastPathComponent>`
    /// and returns the staged (in-sandbox) URL. The whole copy runs
    /// inside one detached task with no suspension between
    /// startAccessing and the copy, so the scope and the read share a
    /// thread. Throws if the copy fails. The caller owns the staged
    /// file and must remove it when done.
    static func stage(_ url: URL, into directory: URL, prefix: String) async throws -> URL {
        try await Task.detached {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let dest = directory.appendingPathComponent("\(prefix)-\(UUID().uuidString)-\(url.lastPathComponent)")
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        }.value
    }

    /// Synchronous variant for call sites that already run on the
    /// thread holding the scope (the certificate / pairing / edit
    /// pickers copy inline). Same contract: start + copy + stop, no
    /// await in between.
    static func stageSync(_ url: URL, into directory: URL, prefix: String) throws -> URL {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let dest = directory.appendingPathComponent("\(prefix)-\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }
}

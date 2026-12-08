// BruSourceBackup.swift
//
// BrewStore — source list backup: export all source URLs to one
// plain-text file, import them back one by one (v1.3.1 build 30).
//
// Pure Foundation logic — no SwiftUI / UIKit — so the host suite
// can exercise it directly. The Sources tab wires it up:
// SourcesView's Add Source sheet has Export / Import buttons that
// call render / parse here and run the adds through the normal
// store flow (BruSourceStore.addSources, one URL at a time, in
// order). Nothing here touches the store, the disk, or the UI.
//
// Backup file format (v1.3.1 build 30):
//   - plain UTF-8 text, one source URL per line, in list order.
//   - only http:// and https:// URLs are written — a local file://
//     source (an imported repo JSON) has no URL another device
//     could re-add, so it is skipped, as is any source with an
//     empty or unparseable URL.
//   - the file is written back by parse() in order, top to bottom.

import Foundation

/// Source backup export / import logic (v1.3.1 build 30).
enum BruSourceBackup {

    /// The backup file's name, as offered by the share sheet.
    static let fileName = "BrewStore-sources-backup.txt"

    /// True when the string is a URL the backup can carry and the
    /// import can re-add: http:// or https:// with a host.
    static func isBackupableURL(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// Render the backup text from source URLs in list order: one
    /// URL per line, unusable URLs skipped. Returns the text and
    /// how many URLs were written. An empty list renders as empty
    /// text with 0 written.
    static func render(urlStrings: [String]) -> (text: String, written: Int) {
        let kept = urlStrings
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { isBackupableURL($0) }
        guard !kept.isEmpty else { return ("", 0) }
        return (kept.joined(separator: "\n") + "\n", kept.count)
    }

    /// What one backup file parses into. `toAdd` is in file order;
    /// `duplicates` counts lines whose URL is already known
    /// (already in the list, or an earlier line in this same file);
    /// `invalid` counts lines that are not a usable source URL.
    /// Blank lines are skipped silently (they count as neither).
    struct ParsedBackup {
        let toAdd: [String]
        let duplicates: Int
        let invalid: Int
    }

    /// Parse backup text into the ordered add-list. Blank lines are
    /// skipped; a line that is already a known URL counts as a
    /// duplicate; a line that is not an http(s) URL counts as
    /// invalid. Neither duplicates nor invalid lines are fatal.
    /// Handles CRLF line endings and a leading UTF-8 BOM.
    static func parse(text: String, existingURLs: Set<String>) -> ParsedBackup {
        var seen = existingURLs
        var toAdd: [String] = []
        var duplicates = 0
        var invalid = 0
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        for rawLine in body.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard isBackupableURL(line) else {
                invalid += 1
                continue
            }
            if seen.contains(line) {
                duplicates += 1
            } else {
                seen.insert(line)
                toAdd.append(line)
            }
        }
        return ParsedBackup(toAdd: toAdd, duplicates: duplicates, invalid: invalid)
    }

    /// Decode backup file bytes as text: UTF-8 first, UTF-16 as a
    /// fallback (a hand-edited file may have been saved as UTF-16).
    /// Returns nil when the bytes are not decodable text either way.
    static func decode(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .utf16) { return text }
        return nil
    }

    /// Plain-language report for when an import finishes. Always
    /// says what happened — added, duplicates skipped, invalid
    /// lines — and never claims success when nothing was added.
    static func summary(added: Int, duplicates: Int, invalid: Int) -> String {
        var parts: [String] = []
        if added > 0 {
            parts.append(added == 1 ? "Added 1 source." : "Added \(added) sources.")
        }
        if duplicates > 0 {
            parts.append(duplicates == 1
                ? "Skipped 1 duplicate."
                : "Skipped \(duplicates) duplicates.")
        }
        if invalid > 0 {
            parts.append(invalid == 1
                ? "1 line was not a valid source URL."
                : "\(invalid) lines were not valid source URLs.")
        }
        if parts.isEmpty {
            return "Nothing was added — the backup had no new source URLs."
        }
        return parts.joined(separator: " ")
    }
}

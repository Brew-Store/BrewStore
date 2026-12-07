// BruAPTParser.swift
//
// BrewStore v1.0.0 — Cydia / Sileo APT repository parsing (Release +
// Packages). Written for BrewStore. Foundation only, no UIKit: this file
// must compile under plain swiftc on Linux so host tests can run it.
//
// Gzip note: Packages.gz inflation lives in the store (BrewStores.swift,
// CZlib), not here. This file parses plain Packages text only — the
// store inflates first, then hands the text here.

import Foundation

enum BruAPTParser {

    // MARK: - Release

    /// Parse a Debian Release file: Origin, Label, Description.
    /// Keys are matched case-insensitively; missing keys yield "".
    static func parseRelease(_ text: String) -> (origin: String, label: String, description: String) {
        var origin = ""
        var label = ""
        var description = ""
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix(" ") else { continue }
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[trimmed.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "origin": origin = value
            case "label": label = value
            case "description": description = value
            default: break
            }
        }
        return (origin, label, description)
    }

    // MARK: - Packages

    /// Parse a Debian Packages file into normalised apps and tweaks.
    /// Each blank-line-separated stanza is one package:
    ///   Package, Name, Version, Description, Filename, Size, Icon,
    ///   Section, Author / Maintainer, Depends.
    /// Download URL = baseURL + Filename. A Filename ending in .ipa
    /// or .tipa becomes a BruApp; everything else becomes a BruTweak (Cydia debs
    /// dominate APT repos, so the default tweak type is .deb).
    /// Stanzas without a Filename are skipped. Multi-line continuation
    /// values (lines starting with a space or tab) are folded into the
    /// previous key, joined with "\n".
    static func parsePackages(_ text: String, baseURL: URL, sourceID: String, sourceName: String)
        -> (apps: [BruApp], tweaks: [BruTweak])
    {
        var apps: [BruApp] = []
        var tweaks: [BruTweak] = []
        for stanza in splitStanzas(text) {
            let fields = parseStanza(stanza)
            guard let filename = fields["filename"], !filename.isEmpty else {
                continue // No downloadable file: nothing to list.
            }
            let package = fields["package"] ?? ""
            let name = fields["name"] ?? (package.isEmpty ? "Unknown Package" : package)
            let downloadURL = URL(string: filename, relativeTo: baseURL)?.absoluteURL
                ?? baseURL.appendingPathComponent(filename)
            let iconURL = iconURL(from: fields["icon"], baseURL: baseURL)
            // v1.1.1: the APT `Description:` field is the app's
            // long-form description (new `BruApp.description`,
            // shown in the detail Description section). Before
            // v1.1.1 it landed in `versionDescription` instead, so
            // the About section showed it as version notes.
            // `versionDescription` is now "" for APT entries — APT
            // has no per-version notes — and the text is not lost,
            // it moved to `description`. (Tweaks are unchanged:
            // their `Description:` still lands in
            // `BruTweak.description`, as before.)
            let appDescription = fields["description"] ?? ""
            let lower = filename.lowercased()
            // v1.1.3: minimum iOS from Depends. Cydia/Sileo
            // packages declare the firmware floor as e.g.
            // "firmware (>= 15.0)" among comma-separated
            // dependencies. No firmware dependency (or a bare
            // "firmware" with no version, or a ceiling like
            // "<=") means no known floor: "" — never invented.
            let appMinimumOSVersion = minimumOSVersion(fromDepends: fields["depends"])
            // v1.1.2: .tipa is a package exactly like .ipa — one
            // central check (BruInstallablePackage), not a second
            // hasSuffix here.
            if BruInstallablePackage.isInstallablePackage(filename) {
                apps.append(BruApp(
                    name: name,
                    bundleID: package,
                    developerName: fields["author"] ?? fields["maintainer"] ?? "",
                    version: fields["version"] ?? "",
                    versionDate: nil,
                    versionDescription: "",
                    description: appDescription,
                    downloadURL: downloadURL,
                    iconURL: iconURL,
                    screenshots: [],
                    subtitle: "",
                    category: fields["section"] ?? "",
                    size: intValue(fields["size"]),
                    minimumOSVersion: appMinimumOSVersion,
                    sourceID: sourceID,
                    sourceName: sourceName
                ))
            } else {
                let type: BruTweakType
                if lower.hasSuffix(".dylib") {
                    type = .dylib
                } else if lower.hasSuffix(".deb") {
                    type = .deb
                } else {
                    // APT entries are overwhelmingly .deb packages.
                    type = .deb
                }
                tweaks.append(BruTweak(
                    id: UUID().uuidString,
                    name: name,
                    bundleID: package,
                    version: fields["version"] ?? "",
                    downloadURL: downloadURL,
                    iconURL: iconURL,
                    description: fields["description"] ?? "",
                    tweakType: type,
                    category: fields["section"] ?? "",
                    sourceID: sourceID,
                    sourceName: sourceName,
                    localFileName: nil,
                    size: intValue(fields["size"]),
                    isEnabled: true
                ))
            }
        }
        return (apps, tweaks)
    }

    // MARK: - Stanza splitting / parsing

    /// Split Packages text into stanzas on blank lines. A line that is
    /// empty (or whitespace-only) ends a stanza.
    static func splitStanzas(_ text: String) -> [String] {
        var stanzas: [String] = []
        var current: [String] = []
        for line in text.components(separatedBy: .newlines) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty {
                    stanzas.append(current.joined(separator: "\n"))
                    current = []
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty {
            stanzas.append(current.joined(separator: "\n"))
        }
        return stanzas
    }

    /// Parse one stanza into lowercase keys -> values, folding
    /// continuation lines (leading space/tab) into the previous key.
    static func parseStanza(_ stanza: String) -> [String: String] {
        var fields: [String: String] = [:]
        var lastKey: String?
        for rawLine in stanza.components(separatedBy: .newlines) {
            if rawLine.hasPrefix(" ") || rawLine.hasPrefix("\t") {
                // Continuation of the previous value.
                if let key = lastKey, let existing = fields[key] {
                    let continuation = rawLine.trimmingCharacters(in: .whitespaces)
                    fields[key] = existing + "\n" + continuation
                }
                continue
            }
            guard let colon = rawLine.firstIndex(of: ":") else { continue }
            let key = rawLine[rawLine.startIndex..<colon]
                .trimmingCharacters(in: .whitespaces).lowercased()
            let value = rawLine[rawLine.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            fields[key] = value
            lastKey = key
        }
        return fields
    }

    // MARK: - Helpers

    private static func iconURL(from raw: String?, baseURL: URL) -> URL? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        if let url = URL(string: raw), url.scheme != nil { return url }
        return URL(string: raw, relativeTo: baseURL)?.absoluteURL
    }

    /// v1.1.3: minimum iOS version from a Debian `Depends:`
    /// value. The firmware floor is declared as e.g.
    /// `firmware (>= 15.0)` among comma-separated dependencies
    /// (alternatives separated by `|` are tried in order).
    /// Only a floor relation (`>=`, `>>`, `=`) yields a value;
    /// a ceiling (`<=`, `<<`), a bare `firmware` with no
    /// version, and no firmware dependency at all yield "".
    /// Never throws; matching is case-insensitive on the
    /// package name ("Firmware" counts).
    static func minimumOSVersion(fromDepends depends: String?) -> String {
        guard let depends = depends, !depends.isEmpty else { return "" }
        for rawDep in depends.split(separator: ",") {
            for rawAlt in rawDep.split(separator: "|") {
                let dep = rawAlt.trimmingCharacters(in: .whitespaces)
                guard dep.lowercased().hasPrefix("firmware") else { continue }
                guard let open = dep.firstIndex(of: "("),
                      let close = dep.firstIndex(of: ")"),
                      open < close else { continue }
                let inner = dep[dep.index(after: open)..<close]
                    .trimmingCharacters(in: .whitespaces)
                let parts = inner.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 2 else { continue }
                let relation = String(parts[0])
                guard relation == ">=" || relation == ">>" || relation == "=" else { continue }
                return String(parts[1])
            }
        }
        return ""
    }

    private static func intValue(_ raw: String?) -> Int64? {
        guard let raw = raw else { return nil }
        return Int64(raw.trimmingCharacters(in: .whitespaces))
    }
}

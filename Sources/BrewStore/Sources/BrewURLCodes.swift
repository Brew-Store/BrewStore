// BruURLCodes.swift
//
// BrewStore v1.0.0 — deep-link / URL-code handling for adding sources.
// Written for BrewStore. Foundation only, no UIKit: this file must
// compile under plain swiftc on Linux so host tests can run it.
//
// No AltSign, no Apple ID, no anisette — never add those here.

import Foundation

enum BruURLCode {

    /// Extract the repo URL from a deep link. Handles:
    ///   brewstore://addsource?url=<enc>   brewstore://source?url=
    ///   scarlet://addsource?url=         scarlet://...?url=
    ///   esign://addsource?url=           esign://...?url=
    ///   altstore://source?url=
    /// Query params tried in order: `url`, `source`, `repo` (first
    /// present, URL-decoded, must be http/https). A bare http(s) URL
    /// ending in .json is returned as-is. Anything else yields nil.
    static func sourceURL(from url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "http" || scheme == "https" {
            if url.path.lowercased().hasSuffix(".json") { return url }
            return nil
        }
        guard isDeepLinkScheme(scheme) else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else { return nil }
        for param in ["url", "source", "repo"] {
            if let raw = items.first(where: { $0.name == param })?.value,
               let target = URL(string: raw),
               let targetScheme = target.scheme?.lowercased(),
               targetScheme == "http" || targetScheme == "https" {
                return target
            }
        }
        return nil
    }

    /// True when the URL could be a source: a known deep-link scheme,
    /// or any URL whose path ends in .json.
    static func isSourceURL(_ url: URL) -> Bool {
        if let scheme = url.scheme?.lowercased(), isDeepLinkScheme(scheme) {
            return true
        }
        return url.path.lowercased().hasSuffix(".json")
    }

    /// Split pasted add-source input into candidate URLs (v1.0.5).
    /// Pasting 2+ repo URLs crashed the add sheet (see
    /// BUILD-NOTES.md v1.0.5 §7b); the sheet now splits on
    /// whitespace, newlines and commas and adds each entry, so a
    /// paste can never reach the single-URL path as one string.
    /// Returns the candidates in order, empties dropped.
    static func splitSourceInput(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: " \t\n\r,"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Private

    /// The deep-link schemes BrewStore answers to. Built at runtime
    /// (see the linker note in BrewStores.swift — no constant static
    /// string arrays in SwiftUI-adjacent code).
    private static func isDeepLinkScheme(_ scheme: String) -> Bool {
        var schemes: [String] = []
        schemes.append("brewstore")
        schemes.append("brustore") // legacy alias — old links keep working
        schemes.append("scarlet")
        schemes.append("esign")
        schemes.append("altstore")
        return schemes.contains(scheme)
    }
}

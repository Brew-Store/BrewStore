// BruAppUpdates.swift
//
// BrewStore — update-apps feature: which library apps have a newer
// version in an enabled source, and the record swap that applies
// an update (v1.3.1 build 31).
//
// Pure Foundation logic — no SwiftUI / UIKit / Combine — so the
// host suite can exercise it directly. The Apps tab wires it up:
// an "Updates" section lists what this computes, and the Update /
// Update All buttons download through the normal downloader and
// hand the finished file to BruLibraryStore.updateAppFile. Nothing
// here touches the store, the disk, the network, or the UI.
//
// Rules:
//   - Detection compares each library app's installed version
//     against the NEWEST listing of the same bundle ID across the
//     source apps the caller passes in. The caller passes
//     `BruSourceStore.allApps`, which is enabled-sources-only — a
//     disabled source's listing never reaches this function.
//   - Version comparison is numeric per component ("1.10" > "1.9",
//     "2.0" > "1.9.9", "1.0" == "1.0.0"). A version that is not
//     plain dot-separated numbers ("1.0-beta", "v1.2", "") is
//     unparseable and can never produce an update.
//   - An update lands UNSIGNED in the library, ready to sign and
//     install from its row through the normal Sign/Edit flow.
//     Nothing here auto-signs or auto-installs.
//   - A paid app that was already purchased (a record in
//     purchases.json) updates free — the Pay / unlock-code /
//     Patreon checks apply only to apps never purchased.

import Foundation

/// Errors from the update record swap (BruLibraryStore.
/// updateAppFile). `userMessage` is the plain-language text the
/// Apps tab shows — never a raw error string.
enum BruAppUpdateError: Error, Equatable {
    /// The library record the update was for is gone (deleted
    /// while the download was running).
    case recordNotFound
    /// The downloaded file could not be read as an app package
    /// (corrupt download, or an HTML error page saved as .ipa):
    /// the old version is left untouched.
    case unreadablePackage

    var userMessage: String {
        switch self {
        case .recordNotFound:
            return "This app is no longer in your library."
        case .unreadablePackage:
            return "The downloaded file could not be read as an app."
        }
    }
}

extension BruAppUpdateError: LocalizedError {
    var errorDescription: String? { userMessage }
}

/// App-update detection, record swap, and outcome reporting
/// (v1.3.1 build 31).
enum BruAppUpdates {

    // MARK: - Version comparison

    /// A version string as its numeric components, each stripped
    /// of leading zeros ("01" -> "1", "000" -> "0"). Nil when the
    /// string is not plain dot-separated numbers: empty, a
    /// component that is empty ("1..2") or holds anything but
    /// ASCII digits ("1.0-beta", "v1.2").
    static func parseVersion(_ version: String) -> [String]? {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var out: [String] = []
        for component in trimmed.split(separator: ".", omittingEmptySubsequences: false) {
            guard !component.isEmpty,
                  component.allSatisfy({ $0.isNumber && $0.isASCII }) else { return nil }
            let stripped = component.drop(while: { $0 == "0" })
            out.append(stripped.isEmpty ? "0" : String(stripped))
        }
        return out
    }

    /// Numeric per-component comparison. Returns nil when either
    /// side is unparseable (see parseVersion). Missing trailing
    /// components count as zero, so "1.0" == "1.0.0". Components
    /// are compared by digit-length first, then lexicographically,
    /// so no Int conversion ever runs — a 30-digit component
    /// cannot overflow (Int("999…") traps on Linux).
    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult? {
        guard var left = parseVersion(lhs), var right = parseVersion(rhs) else { return nil }
        while left.last == "0" { left.removeLast() }
        while right.last == "0" { right.removeLast() }
        for i in 0..<max(left.count, right.count) {
            let a = i < left.count ? left[i] : "0"
            let b = i < right.count ? right[i] : "0"
            if a.count != b.count { return a.count < b.count ? .orderedAscending : .orderedDescending }
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    // MARK: - Detection

    /// One updatable library app: the installed record plus the
    /// newest source listing for the same bundle ID. `id` is the
    /// library record's id (the Apps tab uses it for the row, the
    /// in-flight download state, and the payment sheet).
    struct AppUpdate: Equatable, Identifiable {
        var id: String { libraryAppID }
        let libraryAppID: String
        let bundleID: String
        let name: String
        let installedVersion: String
        let availableVersion: String
        let sourceApp: BruApp
    }

    /// The updatable library apps, in library order. A library app
    /// counts only when: its bundle ID is non-empty, a listing for
    /// that bundle ID exists among `sourceApps`, the listing has a
    /// download URL (without one the Update button could never
    /// download), and the listing's version is strictly newer than
    /// the installed version. When several listings share a bundle
    /// ID the newest parseable version wins (first wins on a tie);
    /// a listing with an unparseable version is skipped, never
    /// treated as newer. A library app whose bundle ID appears in
    /// no listing, whose installed version is unparseable, or whose
    /// installed version is equal to or newer than every listing
    /// is not listed.
    static func availableUpdates(libraryApps: [BruLibraryApp], sourceApps: [BruApp]) -> [AppUpdate] {
        var newest: [String: BruApp] = [:]
        for app in sourceApps {
            guard !app.bundleID.isEmpty, app.downloadURL != nil,
                  parseVersion(app.version) != nil else { continue }
            if let existing = newest[app.bundleID] {
                if compareVersions(app.version, existing.version) == .orderedDescending {
                    newest[app.bundleID] = app
                }
            } else {
                newest[app.bundleID] = app
            }
        }
        var out: [AppUpdate] = []
        for installed in libraryApps {
            guard !installed.bundleID.isEmpty,
                  let candidate = newest[installed.bundleID],
                  compareVersions(installed.version, candidate.version) == .orderedAscending else { continue }
            out.append(AppUpdate(
                libraryAppID: installed.id,
                bundleID: installed.bundleID,
                name: installed.name,
                installedVersion: installed.version,
                availableVersion: candidate.version,
                sourceApp: candidate))
        }
        return out
    }

    // MARK: - Payment gate

    /// True when updating this source listing must go through the
    /// payment flow first: the listing is paid AND no purchase
    /// record exists for its bundle ID. An already-purchased app
    /// updates free — the update never asks to pay again.
    static func needsPayment(for sourceApp: BruApp, purchasedBundleIDs: Set<String>) -> Bool {
        sourceApp.isPaid && !purchasedBundleIDs.contains(sourceApp.bundleID)
    }

    // MARK: - Record swap

    /// The resolved identity of the downloaded file: the file's
    /// own Info.plist values win; when a value is missing, the
    /// source listing's value is used; when that is missing too,
    /// the old record's value is kept — an update never blanks a
    /// field the old record had.
    struct ResolvedUpdateInfo: Equatable {
        let name: String
        let bundleID: String
        let version: String
    }

    static func resolveUpdateInfo(fileDisplayName: String, fileBundleID: String, fileVersion: String,
                                 sourceApp: BruApp,
                                 oldName: String, oldBundleID: String, oldVersion: String) -> ResolvedUpdateInfo {
        let name = fileDisplayName.isEmpty
            ? (sourceApp.name.isEmpty ? oldName : sourceApp.name) : fileDisplayName
        let bundleID = fileBundleID.isEmpty
            ? (sourceApp.bundleID.isEmpty ? oldBundleID : sourceApp.bundleID) : fileBundleID
        let version = fileVersion.isEmpty
            ? (sourceApp.version.isEmpty ? oldVersion : sourceApp.version) : fileVersion
        return ResolvedUpdateInfo(name: name, bundleID: bundleID, version: version)
    }

    /// The updated record, in place: same id, same dateAdded, same
    /// chosen tweaks and signing options (they carry over to the
    /// new version — they are applied when the new version is
    /// signed), new file name, new identity, unsigned, expiry
    /// cleared. The caller deletes the old file after this returns.
    /// The new file's name must differ from the old one (the store
    /// gives it a fresh unique name) so the swap can never clobber
    /// the file it is replacing.
    static func applyUpdate(to record: BruLibraryApp, newFileName: String, info: ResolvedUpdateInfo,
                            newSourceName: String, newIconFileName: String?) -> BruLibraryApp {
        var updated = record
        updated.name = info.name
        updated.bundleID = info.bundleID
        updated.version = info.version
        updated.fileName = newFileName
        updated.isSigned = false
        updated.expiryDate = nil
        updated.sourceName = newSourceName
        if let iconFileName = newIconFileName {
            updated.iconFileName = iconFileName
        }
        return updated
    }

    // MARK: - Outcome reporting

    /// Plain-language report for when Update All finishes. Always
    /// says what happened — updated, failed (with each app's
    /// reason), skipped for payment, stopped early — and never
    /// claims success when nothing was updated.
    static func summary(updated: Int, failed: [(name: String, reason: String)],
                        skippedPayment: Int, cancelled: Bool) -> String {
        var parts: [String] = []
        if updated > 0 {
            parts.append(updated == 1 ? "Updated 1 app." : "Updated \(updated) apps.")
        }
        if !failed.isEmpty {
            let detail = failed.map { "\($0.name) (\($0.reason))" }.joined(separator: ", ")
            parts.append("Could not update \(detail).")
        }
        if skippedPayment > 0 {
            parts.append(skippedPayment == 1
                ? "1 app needs payment — tap Update on it to pay."
                : "\(skippedPayment) apps need payment — tap Update on each to pay.")
        }
        if cancelled {
            parts.append("Stopped — the remaining updates were not tried.")
        }
        if parts.isEmpty {
            return "Nothing was updated."
        }
        return parts.joined(separator: " ")
    }
}

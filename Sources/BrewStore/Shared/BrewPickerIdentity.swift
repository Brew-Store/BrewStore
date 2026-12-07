// BrewPickerIdentity.swift — v1.0.7.
//
// The host-identity half of the file-picker fix, as a pure function.
// The ObjC implementation (FilePickerFix/HostIdentityFix.m) implements
// this same rule; this file is the tested spec. If the two ever
// disagree, this function + its host test are the spec.
//
// When an app is re-signed with an explicit provisioning profile while
// keeping its bundle ID, the signed `application-identifier`
// (`<TEAMID>.<appID>`) disagrees with the bundle ID, and UIKit fills
// the document picker's host identity from the bundle ID — the picker
// service then rejects it (picker opens empty / returns nothing). The
// fix rewrites the host identifier to the signed app ID, but only when
// there is a real mismatch: a missing entitlement, a wildcard
// entitlement, or an app ID that already equals the bundle ID all mean
// "do nothing".

import Foundation

enum BrewPickerIdentity {
    /// Returns the host identifier the picker must use, or nil when no
    /// rewrite is needed. `applicationIdentifier` is the raw
    /// `application-identifier` entitlement value (`<TEAMID>.<appID>`)
    /// or nil when the app has none.
    static func correctedHostIdentifier(bundleID: String, applicationIdentifier: String?) -> String? {
        guard let entitlement = applicationIdentifier, !entitlement.isEmpty else { return nil }
        guard let dot = entitlement.firstIndex(of: ".") else { return nil }
        let appID = String(entitlement[entitlement.index(after: dot)...])
        guard !appID.isEmpty, !appID.contains("*") else { return nil }
        guard appID != bundleID else { return nil }
        return appID
    }
}

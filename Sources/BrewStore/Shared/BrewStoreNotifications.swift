// BrewStoreNotifications.swift
//
// BrewStore — notification names. Written for BrewStore v1.0.0.
// Observed by SigningCoordinator (Signing/SigningCoordinator.swift).

import Foundation

enum BrewStoreNotifications {
    /// A .ipa was opened (Files / Mail / Safari hand-off).
    /// userInfo["url"] is the .ipa file URL.
    static let openIPA = Notification.Name("BrewStoreOpenIPA")
    /// Show the signing sheet with no .ipa pre-selected.
    static let showSigning = Notification.Name("BrewStoreShowSigning")
}

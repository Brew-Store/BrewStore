// SigningCoordinator.swift
//
// BrewStore — signing entry point. Written for BrewStore v1.0.0
// (not a copy; specified by SIGNING-PLAN.md §8).
//
// Observes the notifications the rest of the app already posts:
//   - "BrewStoreOpenIPA" (userInfo["url"]) — a .ipa tapped in Files,
//     in Downloads, or opened from another app (Files / Mail / Safari
//     hand-off is routed through BrewStoreApp first).
//   - "BrewStoreShowSigning" — the "Open IPA Installer" button in
//     Settings → About.
// Either one presents the signing sheet. The coordinator owns the
// sheet state; ContentView renders the .sheet from it. If no
// certificate is added yet, the sheet says so plainly and offers
// Add Certificate — it never silently does nothing.

import Foundation
import SwiftUI

@MainActor
final class SigningCoordinator: ObservableObject {
    /// The .ipa the sheet is signing, if the sheet was opened for one.
    @Published var pendingIPAURL: URL?
    /// Info read out of the pending .ipa (name, bundle ID, icon).
    @Published var pendingIPAInfo: BruIpaInfo?
    /// True while the signing sheet is presented.
    @Published var isPresentingSigning = false

    init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(openIPA(_:)),
            name: BrewStoreNotifications.openIPA,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(showSigning),
            name: BrewStoreNotifications.showSigning,
            object: nil
        )
    }

    /// Open the signing sheet for a specific .ipa file.
    /// v1.0.2: presents INSTANTLY — the sheet opens with a loading
    /// state and the name/icon/bundle ID fill in when the
    /// background read finishes. The old version read the whole
    /// .ipa synchronously here, freezing the UI for seconds on a
    /// big app before anything appeared.
    func presentSigning(for ipaURL: URL) {
        pendingIPAURL = ipaURL
        pendingIPAInfo = nil
        isPresentingSigning = true
        Task.detached { [weak self] in
            let info = BruIpaInfo.read(from: ipaURL)
            await MainActor.run { [weak self] in
                guard let self, self.pendingIPAURL == ipaURL else { return }
                self.pendingIPAInfo = info
            }
        }
    }

    /// Open the signing sheet with no .ipa pre-selected (certificates
    /// + signed-apps library; the user picks an .ipa from there).
    func presentSigningFlow() {
        pendingIPAURL = nil
        pendingIPAInfo = nil
        isPresentingSigning = true
    }

    func dismiss() {
        isPresentingSigning = false
    }

    @objc private func openIPA(_ note: Notification) {
        guard let url = note.userInfo?["url"] as? URL else { return }
        presentSigning(for: url)
    }

    @objc private func showSigning() {
        presentSigningFlow()
    }
}

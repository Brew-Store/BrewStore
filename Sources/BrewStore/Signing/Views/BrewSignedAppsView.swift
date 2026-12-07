// BruSignedAppsView.swift
//
// BrewStore — signed-apps library. Written for BrewStore v1.0.0
// (not a copy; adapted in spirit from Feather's LibraryView, rebuilt
// on BruCertificateStore instead of Feather's Core Data).
//
// Lists every IPA BrewStore has signed, with the certificate and
// profile expiry, re-sign (opens the signing sheet for the original
// .ipa when it is still in Downloads), Share, and delete.

import SwiftUI

struct BruSignedAppsView: View {
    @ObservedObject var store: BruCertificateStore
    @EnvironmentObject var coordinator: SigningCoordinator
    @EnvironmentObject private var state: BrewStoreState
    @State private var resignError: String?
    /// v1.1.5: the share sheet's input — a BruPairingExportItem
    /// (the pairing export's Identifiable URL wrapper, reused
    /// here) so the sheet presents via `.sheet(item:)`, the
    /// proven pattern. A ShareLink inside `.swipeActions` has
    /// no presentation context and silently shows nothing.
    @State private var shareItem: BruPairingExportItem?
    /// v1.1.5: the app whose signed file was gone when Share was
    /// tapped — drives the "signed file is gone" alert below.
    @State private var missingShareApp: BruSignedApp?

    var body: some View {
        List {
            if store.signedApps.isEmpty {
                Text("No signed apps yet. Sign an .ipa and it appears here.")
                    .foregroundColor(.secondary)
            }
            ForEach(store.signedApps) { app in
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.displayName).font(.headline)
                    if !app.bundleID.isEmpty {
                        Text(app.bundleID).font(.caption).foregroundColor(.secondary)
                    }
                    Text("Signed \(app.signedDate.formatted(date: .abbreviated, time: .shortened)) · \(app.engineUsed)")
                        .font(.caption).foregroundColor(.secondary)
                    if let cert = app.certificateName {
                        Text("Certificate: \(cert)").font(.caption).foregroundColor(.secondary)
                    }
                    if let exp = app.profileExpirationDate {
                        Text("Profile expires \(exp.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundColor(app.isProfileExpired ? .red : .secondary)
                    }
                }
                .swipeActions {
                    // v1.1.5: ShareLink is deliberately NOT used
                    // here — inside .swipeActions it has no
                    // presentation context and the share sheet
                    // silently never appears (Devon, 2026-12-06).
                    // A plain Button checks the file exists first
                    // (store.signedAppExists / shareURL) and
                    // presents the proven BruActivityView via
                    // .sheet(item:), the pairing export's
                    // mechanism; a missing file shows the alert
                    // below instead of a silent nothing.
                    Button {
                        shareSignedApp(app)
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }.tint(.blue)
                    // v1.0.3: deleteSignedApp removes the file but
                    // the Apps tab only learns about it at the next
                    // reconcile — throttled to 30 s, so the deleted
                    // app sat in the library as a stale "Signed"
                    // row. Force a reconcile at once so the row
                    // disappears with the delete.
                    Button("Delete", role: .destructive) {
                        store.deleteSignedApp(app)
                        Task { await state.reconcileLibrary(force: true) }
                    }
                }
            }
        }
        .navigationTitle("Signed Apps")
        // v1.1.5: the share sheet — item-driven, exactly like
        // the pairing export (BrewSigningFlowView).
        .sheet(item: $shareItem) { item in
            BruActivityView(activityItems: [item.url])
        }
        // v1.1.5: Share tapped on a signed app whose file is
        // gone (deleted outside the app, reinstall, stale
        // record) — a plain alert naming the app, never a
        // silent nothing. Delete removes the stale record
        // (same immediate reconcile as the Delete swipe
        // action); Cancel keeps it.
        .alert("Signed file is gone", isPresented: Binding(
            get: { missingShareApp != nil },
            set: { if !$0 { missingShareApp = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let app = missingShareApp {
                    store.deleteSignedApp(app)
                    Task { await state.reconcileLibrary(force: true) }
                }
                missingShareApp = nil
            }
            Button("Cancel", role: .cancel) { missingShareApp = nil }
        } message: {
            Text("\(missingShareApp?.displayName ?? "This app")'s signed file is gone — it may have been deleted outside BrewStore. Delete the stale record, or cancel to keep it.")
        }
        // v1.1.0: real binding — nils resignError on any
        // dismissal; `.constant` left it set if the view went
        // away while the alert was up, re-showing it.
        .alert("Could not re-sign", isPresented: Binding(
            get: { resignError != nil },
            set: { if !$0 { resignError = nil } }
        )) {
            Button("OK", role: .cancel) { resignError = nil }
        } message: {
            Text(resignError ?? "")
        }
    }

    /// v1.1.5: Share for one signed app. The file is checked
    /// FIRST via the store — a present file presents the share
    /// sheet; a missing file arms the "signed file is gone"
    /// alert instead of handing a dead URL to a sheet.
    /// `shareURL(for:)` returns URL? (nil when the file is
    /// gone), so the guard unwraps it as well — the existence
    /// check and the unwrap agree, and a nil can only land in
    /// the alert path.
    private func shareSignedApp(_ app: BruSignedApp) {
        guard store.signedAppExists(app),
              let url = store.shareURL(for: app) else {
            missingShareApp = app
            return
        }
        shareItem = BruPairingExportItem(url: url)
    }
}

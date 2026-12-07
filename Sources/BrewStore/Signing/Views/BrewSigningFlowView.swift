// BruSigningFlowView.swift
//
// BrewStore — the signing sheet. Written for BrewStore v1.0.0
// (not a copy; adapted in spirit from Feather's SigningView, rebuilt
// on BrewStore's own store/engine instead of Feather's Core Data).
//
// Flow: pick certificate → Sign (upstream zsign, Swift-signer
// fallback) → live log → signed IPA saved → Install (straight to
// the iOS system install prompt via OTA, v1.0.5 — no progress
// screen, no pairing file needed) or Share. If no certificate is
// added yet, the sheet says so plainly and offers Add Certificate
// — it never silently does nothing.

import SwiftUI
import UniformTypeIdentifiers

/// The signing sheet.
///
/// - `libraryApp`: the Apps-tab library entry being signed, when
///   the sheet was opened from the library. Nil when opened for a
///   bare .ipa (Files / Downloads / share): the sheet still signs,
///   but there is no per-app options record and no Edit button.
/// - `tweaks`: all tweaks (from the tweak store). The library app's
///   selectedTweakIDs pick from this list; only enabled + local
///   ones resolve to paths at sign time.
/// - `signingOptions`: Settings defaults used when the library app
///   has no per-app options of its own.
/// - `onSigned`: called after a successful sign with the (updated)
///   library app (nil when the sheet was opened for a bare .ipa)
///   and the result, so the Apps tab can upsert the signed record
///   (v1.0.2: signed apps appear in the Apps tab; v1.1.0: the Apps
///   tab re-renders because BrewStoreState forwards the library
///   store's change) and, when post_deleteAppAfterSigned is on,
///   drop the unsigned entry.
///   Nil when the sheet was not opened from the library.
/// - `onLibraryAppChanged`: called whenever the Edit sheet saves,
///   with the updated library app (options, selected tweaks, icon
///   file name), so the Apps tab can persist the edit even when the
///   user saves without signing. Nil when not opened from the library.
///
/// Flow: pick certificate → Sign (upstream zsign, Swift-signer
/// fallback) → live log → signed IPA saved → Install (straight to
/// the iOS system install prompt via OTA — no progress screen, no
/// pairing file needed) or Share. If no certificate is added yet,
/// the sheet says so plainly and offers Add Certificate — it never
/// silently does nothing. Heartbeat-at-launch is the app worker's
/// job; this view does not start it.
struct BruSigningFlowView: View {
    var libraryApp: BruLibraryApp?
    var tweaks: [BruTweak]
    var signingOptions: BruSigningOptions
    var onSigned: ((BruLibraryApp?, BruSignEngine.Result) -> Void)?
    var onLibraryAppChanged: ((BruLibraryApp) -> Void)?

    @EnvironmentObject var coordinator: SigningCoordinator
    @EnvironmentObject private var state: BrewStoreState
    /// v1.1.0: the certificate store, read through `state`
    /// (state.certificates IS BruCertificateStore.shared) so a
    /// certificate add/remove re-renders this sheet via the
    /// parent's forwarded objectWillChange. It was a @StateObject
    /// on the singleton directly, which subscribed the sheet to
    /// the store itself; routing it through `state` keeps every
    /// view on the single parent-forwarding path.
    private var store: BruCertificateStore { state.certificates }
    @StateObject private var logStore = SigningLogStore()

    @State private var selectedCertificateID: String?
    @State private var isSigning = false
    @State private var signError: String?
    @State private var signedResult: BruSignEngine.Result?
    /// Install goes straight to the system prompt — the progress-bar
    /// popup is deleted. The direct installer owns the OTA server
    /// for the tap; a failed tap reports a plain alert
    /// (installFailure) instead of any progress screen.
    @StateObject private var directInstaller = BruDirectOTAInstaller()
    @State private var installFailure: BruDirectOTAInstallFailure?
    @State private var showingAddCertificate = false
    @State private var showingCertificates = false
    @State private var showingSignedApps = false
    @State private var showingPairingPicker = false
    @State private var pairingMessage: String?
    @State private var hasPairingFile = BruInstaller.pairingFileExists
    /// v1.0.4: pairing-file export — confirmation first, then the
    /// share sheet. `exportItem` drives the sheet; `exportRefusal`
    /// is the no-pairing-file alert.
    @State private var showingExportConfirm = false
    @State private var exportItem: BruPairingExportItem?
    @State private var exportRefusal = false
    @State private var options: BruSigningOptions
    @State private var editableApp: BruLibraryApp?

    /// Belt-and-braces for the Edit sheet: the button is gated on
    /// `libraryApp != nil`, but if the app is ever missing, resolve
    /// it from the pending .ipa against the library the way
    /// ContentView's `pendingLibraryApp` does — and only present
    /// when it resolves, so the Edit sheet can never open empty.
    private var resolvedLibraryApp: BruLibraryApp? {
        if let libraryApp { return libraryApp }
        guard let url = coordinator.pendingIPAURL else { return nil }
        return state.library.apps.first { $0.fileURL == url }
    }

    init(
        libraryApp: BruLibraryApp? = nil,
        tweaks: [BruTweak] = [],
        signingOptions: BruSigningOptions = .default,
        onSigned: ((BruLibraryApp?, BruSignEngine.Result) -> Void)? = nil,
        onLibraryAppChanged: ((BruLibraryApp) -> Void)? = nil
    ) {
        self.libraryApp = libraryApp
        self.tweaks = tweaks
        self.signingOptions = signingOptions
        self.onSigned = onSigned
        self.onLibraryAppChanged = onLibraryAppChanged
        let seeded: BruSigningOptions
        if let libraryApp {
            seeded = BruSigningOptions.fromLibraryApp(libraryApp, defaults: signingOptions)
        } else {
            seeded = signingOptions
        }
        self._options = State(initialValue: seeded)
    }

    var body: some View {
        NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ipaSection
                        certificateSection
                        signSection
                        if !logStore.lines.isEmpty { logSection }
                        if let result = signedResult { resultSection(result) }
                        manageSection
                    }
                    .padding()
                }
                .navigationTitle("Install IPA")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { coordinator.dismiss() }
                    }
                }
                .sheet(isPresented: $showingAddCertificate) {
                    BruAddCertificateView(store: store)
                }
                // v1.0.3: item-driven, exactly like the working
                // Apps-tab Edit button — the item IS the sheet's
                // input, so it can never present with a nil/empty
                // app. (The old boolean sheet + `if let draft`
                // could evaluate with a stale/nil editableApp and
                // come up blank — "no options".)
                .sheet(item: $editableApp) { app in
                    BruEditAppView(
                        app: Binding(
                            get: { app },
                            set: { editableApp = $0 }
                        ),
                        tweaks: tweaks,
                        defaults: signingOptions,
                        onSave: { updated in
                            options = updated.signingOptions ?? options
                            editableApp = updated
                            onLibraryAppChanged?(updated)
                        },
                        onSign: { _ in
                            Task { await sign() }
                        }
                    )
                }
                .navigationDestination(isPresented: $showingCertificates) {
                    BruCertificatesView(store: store)
                }
                .navigationDestination(isPresented: $showingSignedApps) {
                    BruSignedAppsView(store: store)
                }
                .fileImporter(
                    isPresented: $showingPairingPicker,
                    allowedContentTypes: Self.pairingTypes,
                    allowsMultipleSelection: false
                ) { result in
                    if case .success(let urls) = result, let url = urls.first {
                        let ok = importPairingFile(url)
                        pairingMessage = ok
                            ? "Pairing file imported."
                            : "Could not import that pairing file."
                        hasPairingFile = BruInstaller.pairingFileExists
                    }
                }
                .sheet(item: $exportItem) { item in
                    BruActivityView(activityItems: [item.url])
                }
                .alert("Export pairing file?", isPresented: $showingExportConfirm) {
                    Button("Export", role: .destructive) {
                        exportPairingFile()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This file lets any app or computer pair with this iPhone as a trusted device. Only share it with apps you trust, and never post it publicly.")
                }
                .alert("No pairing file", isPresented: $exportRefusal) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("No pairing file to export — import or pair first")
                }
                // v1.1.0: real binding — nils signError on any
                // dismissal; `.constant` left it set if the view
                // went away while the alert was up, re-showing it.
                .alert("Signing failed", isPresented: Binding(
                    get: { signError != nil },
                    set: { if !$0 { signError = nil } }
                )) {
                    Button("OK", role: .cancel) { signError = nil }
                } message: {
                    Text(signError ?? "")
                }
                // v1.0.5: a failed Install tap is a plain alert —
                // the reason in plain words plus the manifest /
                // payload URL when known. There is no progress
                // screen to show it on any more.
                // v1.1.0: real binding — nils installFailure on
                // any dismissal (see the alert above).
                .alert("Could not install", isPresented: Binding(
                    get: { installFailure != nil },
                    set: { if !$0 { installFailure = nil } }
                )) {
                    Button("OK", role: .cancel) { installFailure = nil }
                } message: {
                    Text(installFailure?.alertText ?? "")
                }
                .onAppear {
                    hasPairingFile = BruInstaller.pairingFileExists
                    if selectedCertificateID == nil {
                        selectedCertificateID = store.defaultCertificate?.id
                    }
                }
                // v1.0.3: the sheet used to pick a certificate only
                // in onAppear — a certificate added while the sheet
                // was open (Add Certificate, or Settings) left the
                // picker with no selection until the sheet was
                // reopened. Re-select the default whenever the list
                // changes and the current selection is empty or
                // gone (e.g. the selected certificate was deleted).
                .onChange(of: store.certificates.map(\.id)) { _, _ in
                    if selectedCertificateID == nil
                        || !store.certificates.contains(where: { $0.id == selectedCertificateID }) {
                        selectedCertificateID = store.defaultCertificate?.id
                    }
                }
        }
    }

    // MARK: - IPA

    private var ipaSection: some View {
        Group {
            if let info = coordinator.pendingIPAInfo, let url = coordinator.pendingIPAURL {
                HStack(spacing: 12) {
                    if let icon = info.icon {
                        Image(uiImage: icon)
                            .resizable()
                            .frame(width: 56, height: 56)
                            .cornerRadius(12)
                    } else {
                        Image(systemName: "app.badge")
                            .font(.largeTitle)
                            .frame(width: 56, height: 56)
                            .background(Color.secondary.opacity(0.15))
                            .cornerRadius(12)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.displayName).font(.headline)
                        if !info.bundleID.isEmpty {
                            Text(info.bundleID).font(.caption).foregroundColor(.secondary)
                        }
                        if !info.version.isEmpty {
                            Text("Version \(info.version)").font(.caption).foregroundColor(.secondary)
                        }
                        Text(url.lastPathComponent).font(.caption2).foregroundColor(.secondary)
                    }
                }
            } else if let url = coordinator.pendingIPAURL {
                // v1.0.2: the sheet presents instantly and the info
                // loads in the background — show the file name +
                // a spinner instead of a blank "No .ipa selected".
                HStack(spacing: 12) {
                    ProgressView()
                        .frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reading app…").font(.headline)
                        Text(url.lastPathComponent).font(.caption2).foregroundColor(.secondary)
                    }
                }
            } else {
                Text("No .ipa selected. Tap an .ipa in Files or Downloads to sign it, or sign a previously signed app again from the library below.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - Certificate

    private var selectedCertificate: BruCertificate? {
        guard let id = selectedCertificateID else { return nil }
        return store.certificate(id: id)
    }

    private var certificateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Signing certificate").font(.headline)
            if store.certificates.isEmpty {
                Text("No certificate added yet. Signing needs a .p12 signing certificate and a .mobileprovision provisioning profile — add them first.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Button {
                    showingAddCertificate = true
                } label: {
                    Label("Add Certificate", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Picker("Certificate", selection: $selectedCertificateID) {
                    ForEach(store.certificates) { cert in
                        Text(certLabel(cert)).tag(Optional(cert.id))
                    }
                }
                .pickerStyle(.menu)
                if let cert = selectedCertificate, let exp = cert.expirationDate {
                    Text("Expires \(exp.formatted(date: .abbreviated, time: .omitted))\(cert.isExpired ? " — expired, pick another certificate" : "")")
                        .font(.caption)
                        .foregroundColor(cert.isExpired ? .red : .secondary)
                }
            }
        }
    }

    private func certLabel(_ cert: BruCertificate) -> String {
        var label = cert.displayName
        if !cert.teamName.isEmpty { label += " (\(cert.teamName))" }
        return label
    }

    // MARK: - Sign

    private var signSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task { await sign() }
            } label: {
                if isSigning {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Label("Sign IPA", systemImage: "signature")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(BrewStore.red)
            .disabled(isSigning || coordinator.pendingIPAURL == nil || selectedCertificate == nil || selectedCertificate?.isExpired == true)
            if libraryApp != nil {
                Button {
                    editableApp = resolvedLibraryApp
                } label: {
                    Label("Edit Signing Options", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isSigning)
            }
            if coordinator.pendingIPAURL == nil {
                Text("Pick an .ipa first (tap one in Files or Downloads).")
                    .font(.caption).foregroundColor(.secondary)
            } else if selectedCertificate == nil && !store.certificates.isEmpty {
                Text("Pick a certificate above.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    /// The request for one sign: the library app's options (or the
    /// Settings defaults), its selected tweaks resolved to local
    /// paths, and the replacement icon when the Edit sheet stored one.
    private func buildRequest(ipaURL: URL, cert: BruCertificate, password: String) -> BruSignRequest {
        var requestOptions = options
        if let libraryApp {
            requestOptions = BruSigningOptions.fromLibraryApp(
                libraryAppWithCurrentOptions(libraryApp), defaults: options)
        }
        // v1.0.3: the two flow-level flags are global Settings
        // behaviour, not per-app options — the Edit sheet never
        // exposes them, so a per-app options blob saved by an old
        // Edit (seeded from stale defaults) must not pin them.
        // The live Settings defaults win on every sign, so the
        // toggles take effect on the very next sign.
        requestOptions.post_installAppAfterSigned = signingOptions.post_installAppAfterSigned
        requestOptions.post_deleteAppAfterSigned = signingOptions.post_deleteAppAfterSigned
        let selected = tweaks.filter {
            (libraryApp?.selectedTweakIDs ?? []).contains($0.id)
        }
        let tweakPaths = requestOptions.resolvedTweakPaths(tweaks: selected)
        var iconURL: URL?
        // v1.0.2: icons live in Cache/Icons/ (extracted) or Apps/
        // (custom, picked in Edit) — iconFileURL checks both.
        if let iconFileURL = libraryApp?.iconFileURL {
            iconURL = iconFileURL
        }
        return BruSignRequest(
            ipaURL: ipaURL,
            certificate: cert,
            p12URL: store.p12URL(for: cert),
            provisionURL: store.provisionURL(for: cert),
            p12Password: password,
            options: requestOptions,
            tweakPaths: tweakPaths,
            iconURL: iconURL
        )
    }

    /// The library app with this sheet's current options applied,
    /// so an Edit-sheet save that has not gone through onSave yet
    /// still signs with what the sheet shows.
    private func libraryAppWithCurrentOptions(_ libraryApp: BruLibraryApp) -> BruLibraryApp {
        var updated = libraryApp
        updated.signingOptions = options
        if let editableApp, editableApp.id == libraryApp.id {
            updated = editableApp
            updated.signingOptions = options
        }
        return updated
    }

    private func sign() async {
        guard let ipaURL = coordinator.pendingIPAURL,
              let cert = selectedCertificate else { return }
        let password = await store.password(for: cert)
        guard let password = password else {
            signError = "The .p12 password is missing from the Keychain — re-import the certificate."
            return
        }
        isSigning = true
        signError = nil
        signedResult = nil
        SigningLog.shared.clear()
        let request = buildRequest(ipaURL: ipaURL, cert: cert, password: password)
        do {
            let result = try await BruSignEngine.sign(request: request)
            await MainActor.run {
                store.addSignedApp(result.signedApp)
                signedResult = result
                isSigning = false
            }
            // Flow-level post-sign options (see
            // BruSigningOptions.flowLevelOptions): auto-install, then
            // delete the unsigned original, then tell the Apps tab
            // so it can mark the library entry signed.
            if request.options.post_installAppAfterSigned {
                await install(result: result)
            }
            if request.options.post_deleteAppAfterSigned, let libraryApp, !libraryApp.isSigned {
                try? FileManager.default.removeItem(at: libraryApp.fileURL)
                if let iconURL = libraryApp.iconFileURL {
                    try? FileManager.default.removeItem(at: iconURL)
                }
            }
            // v1.0.2: always report the sign — a bare-.ipa sign
            // inserts a new signed library record, a library sign
            // flips the unsigned record to signed. Either way the
            // Apps tab picks the change up: onSigned upserts the
            // library record and BrewStoreState forwards the
            // library store's change, so the tab re-renders
            // (v1.1.0). Current sheet options ride along so an
            // unsaved Edit still signs with what the sheet shows.
            onSigned?(libraryApp.map { libraryAppWithCurrentOptions($0) }, result)
        } catch {
            await MainActor.run {
                signError = error.localizedDescription
                isSigning = false
            }
        }
    }

    // MARK: - Log

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Signing log").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(logStore.lines, id: \.self) { line in
                        Text(line).font(.caption).fontDesign(.monospaced)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            .padding(8)
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(8)
        }
    }

    // MARK: - Result / install

    private func resultSection(_ result: BruSignEngine.Result) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Signed").font(.headline)
            Text("Signed with \(result.engineUsed). Saved as \(result.signedApp.signedFileName).")
                .font(.subheadline)
                .foregroundColor(.secondary)
            // Install goes STRAIGHT to the iOS system install prompt
            // — no progress screen, no popup, no pairing file needed.
            // The tap starts the OTA server, resolves the public
            // manifest URL, and opens itms-services at once. A failed
            // tap shows a plain alert (installFailure) with the
            // reason and the URLs. Keep BrewStore open until the app
            // appears on the Home Screen so installd can fetch the
            // .ipa from it.
            Button {
                Task { await install(result: result) }
            } label: {
                Label("Install on This iPhone", systemImage: "iphone.and.arrow.forward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            ShareLink(item: result.signedIPAURL) {
                Label("Share Signed IPA", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Text("Install opens the iOS system install prompt straight away — no pairing file needed. Keep BrewStore open until the app appears on the Home Screen.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    /// Install tap: start the OTA server, resolve the PUBLIC
    /// manifest URL, open itms-services straight away. A failed tap
    /// sets installFailure (plain alert), never a progress screen.
    /// Also used for the post_installAppAfterSigned auto-install.
    /// v1.0.2: the IPA info read runs off-main (it reads the whole
    /// signed .ipa) — the old call froze the UI on the tap.
    private func install(result: BruSignEngine.Result) async {
        let info = await Task.detached { BruIpaInfo.read(from: result.signedIPAURL) }.value
        let outcome = await directInstaller.install(
            signedIPAURL: result.signedIPAURL,
            appName: info.displayName,
            bundleID: info.bundleID,
            version: info.version
        )
        if case .failure(let failure) = outcome {
            await MainActor.run { installFailure = failure }
        }
    }

    // MARK: - Manage

    private var manageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Manage").font(.headline)
            Button {
                showingCertificates = true
            } label: {
                Label("Certificates (\(store.certificates.count))", systemImage: "key.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            Button {
                showingSignedApps = true
            } label: {
                Label("Signed apps (\(store.signedApps.count))", systemImage: "apps.iphone")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            pairingSection
        }
    }

    /// The pairing file (see BruInstaller). v1.0.5: BrewStore's
    /// own Install no longer uses the pairing channel — it goes
    /// straight to the system prompt via OTA — so this section is
    /// kept for the pairing file itself (used by computer-based
    /// installs and by Feather), not as a gate on Install.
    ///
    /// iOS 27+: "Pair on This iPhone" pairs on-device, no computer.
    /// Below iOS 27 the on-device button is NOT shown at all — only
    /// Import Pairing File, with the computer route explained.
    private var pairingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This iPhone: iOS \(UIDevice.current.systemVersion)")
                .font(.subheadline)
            Text("Pairing file: \(hasPairingFile ? "imported" : "not imported")")
                .font(.subheadline)
                .foregroundColor(hasPairingFile ? .secondary : .orange)
            if #available(iOS 27.0, *) {
                BruOnDevicePairingView(hasPairingFile: $hasPairingFile)
            } else {
                Text("A pairing file is used by computer-based installs (e.g. Feather). On-device pairing needs iOS 27+, so make the pairing file once on a computer — a computer pairing tool (e.g. JitterbugPair or idevice_pair Remote Pairing) — then send the .mobiledevicepairing file to this iPhone and import it here.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Button {
                showingPairingPicker = true
            } label: {
                Label("Import Pairing File", systemImage: "cable.connector")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            Button {
                // v1.0.4: export needs the trust warning first —
                // the file is a device trust credential. No pairing
                // file → the refusal alert, never a crash.
                if hasPairingFile {
                    showingExportConfirm = true
                } else {
                    exportRefusal = true
                }
            } label: {
                Label("Export Pairing File", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            if let pairingMessage {
                Text(pairingMessage).font(.caption).foregroundColor(.secondary)
            }
        }
    }

    /// v1.0.4: after the trust-warning confirmation, hand a COPY of
    /// the live pairing file to the share sheet. A nil URL (file
    /// vanished between the check and the tap) shows the refusal.
    private func exportPairingFile() {
        guard let url = BruInstaller.exportPairingFileURL() else {
            hasPairingFile = BruInstaller.pairingFileExists
            exportRefusal = true
            return
        }
        exportItem = BruPairingExportItem(url: url)
    }

    /// Copy a security-scoped picked pairing file into a temp file we
    /// own, then hand it to the installer (same pattern as the
    /// certificate picker).
    private func importPairingFile(_ url: URL) -> Bool {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pairingFile-\(UUID().uuidString).plist")
        do {
            try FileManager.default.copyItem(at: url, to: temp)
        } catch {
            return false
        }
        return BruInstaller.importPairingFile(from: temp)
    }

    /// v1.0.4: the pairing fileImporter accepts computer-made
    /// `.mobiledevicepairing` files as well as plain .plist.
    /// v1.1.7: resolved through the shared 3-step fallback
    /// (BruUTTypeDeclarations.resolvePickerTypes), same fix as
    /// SettingsView — the old `UTType(filenameExtension:) ??
    /// .data` never consulted the declared imported type for
    /// mobiledevicepairing, an extension the system does not
    /// declare.
    private static var pairingTypes: [UTType] {
        BruUTTypeDeclarations.resolvePickerTypes(
            forExtensions: BruUTTypeDeclarations.pairingPickerExtensions,
            data: .data,
            resolveExtension: { UTType(filenameExtension: $0) },
            resolveIdentifier: { ext in
                BruUTTypeDeclarations.importedTypeIdentifier(forExtension: ext)
                    .flatMap { UTType($0) }
            }
        )
    }
}

// MARK: - Pairing-file export share sheet (v1.0.4)

/// Identifiable wrapper so the export share sheet presents via
/// `.sheet(item:)` on the exported file URL.
struct BruPairingExportItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// Minimal UIActivityViewController wrapper. Used for the pairing
/// file export (confirmation alert first — see the callers), so
/// ShareLink is deliberately NOT used here.
struct BruActivityView: UIViewControllerRepresentable {
    var activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

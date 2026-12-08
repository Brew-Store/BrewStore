// SettingsView.swift
//
// BrewStore — Settings tab: certificates, signing defaults, app
// behaviour, appearance, storage, logs, and About.

import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var state: BrewStoreState

    @State private var cacheSizeText = "Calculating…"
    @State private var showingClearCacheAlert = false
    @State private var clearError: String?

    /// v1.0.4: JIT section state. `jitStatus` is the live readiness
    /// snapshot from `BruJITManager.refreshStatus()`; the prepare /
    /// reset flows report through their own state below.
    @State private var jitStatus: BruJITStatus?
    @State private var jitPreparing = false
    @State private var jitPrepareStage = ""
    @State private var jitPrepareFailure: BruJITFailure?
    @State private var jitPrepareReady = false
    @State private var jitResettingDDI = false
    @State private var jitResetMessage: String?
    @State private var showingJITPairingPicker = false
    @State private var jitPairingMessage: String?
    @State private var showingJITExportConfirm = false
    @State private var jitExportItem: BruPairingExportItem?
    @State private var jitExportRefusal = false

    /// v1.3.0: self-update state. The installer owns the OTA
    /// server for the update install (same direct path as the
    /// signing sheet — genPlist → itms-services).
    @StateObject private var updateInstaller = BruDirectOTAInstaller()
    @State private var updateBusy = false
    @State private var updateStatus: String?

    /// v1.3.1: Patreon login state (shared singleton — the
    /// payment sheet observes the same instance).
    @StateObject private var patreon = BruPatreonAuth.shared

    var body: some View {
        NavigationStack {
            List {
                certificatesSection
                updateSection
                patreonSection
                signingDefaultsSection
                jitSection
                behaviourSection
                appearanceSection
                storageSection
                logsSection
                aboutSection
            }
            .navigationTitle("Settings")
            .task {
                cacheSizeText = BruCacheSize.formattedSize
                await refreshJITStatus()
            }
            .alert("Clear cache and downloads?", isPresented: $showingClearCacheAlert) {
                Button("Clear", role: .destructive) {
                    do {
                        try BruCacheSize.clear()
                        cacheSizeText = BruCacheSize.formattedSize
                    } catch {
                        clearError = error.localizedDescription
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This deletes cached files and downloaded .ipas in Documents/BrewStore/Cache and Downloads. Apps in your library are kept.")
            }
            // v1.1.0: real binding — nils clearError on any
            // dismissal; `.constant` left it set if the view
            // went away while the alert was up, re-showing it.
            .alert("Could not clear cache", isPresented: Binding(
                get: { clearError != nil },
                set: { if !$0 { clearError = nil } }
            )) {
                Button("OK", role: .cancel) { clearError = nil }
            } message: {
                Text(clearError ?? "")
            }
            .fileImporter(
                isPresented: $showingJITPairingPicker,
                allowedContentTypes: Self.pairingTypes,
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    switch importJITPairingFile(url) {
                    case .success:
                        jitPairingMessage = "Pairing file imported."
                    case .copyFailed:
                        jitPairingMessage = "Could not read that pairing file."
                    case .installFailed:
                        jitPairingMessage = "Could not save that pairing file."
                    }
                    // v1.1.7: flip the Present/Missing row from the
                    // on-disk file RIGHT NOW. The full refresh
                    // below waits on the LocalDevVPN tunnel probe
                    // + DDI check, which can stall for seconds
                    // when the VPN is off — the old code left the
                    // row on "Missing" until that refresh landed,
                    // so a successful import looked dead. (The
                    // signing sheet already does this
                    // synchronously; jitStatus == nil falls back
                    // to the live disk check anyway.)
                    if var status = jitStatus {
                        status.pairingFilePresent = BruInstaller.pairingFileExists
                        jitStatus = status
                    }
                    Task { await refreshJITStatus() }
                }
            }
            .sheet(isPresented: $jitPreparing) {
                BruJITProgressView(title: "Preparing JIT", stageText: jitPrepareStage)
                    .interactiveDismissDisabled()
            }
            .sheet(item: $jitExportItem) { item in
                BruActivityView(activityItems: [item.url])
            }
            // v1.1.0: real binding — nils jitPrepareFailure on
            // any dismissal (see the alert above).
            .alert("Couldn't prepare JIT", isPresented: Binding(
                get: { jitPrepareFailure != nil },
                set: { if !$0 { jitPrepareFailure = nil } }
            )) {
                Button("OK", role: .cancel) { jitPrepareFailure = nil }
            } message: {
                Text(jitPrepareFailure?.message ?? "")
            }
            .alert("Export pairing file?", isPresented: $showingJITExportConfirm) {
                Button("Export", role: .destructive) {
                    exportJITPairingFile()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This file lets any app or computer pair with this iPhone as a trusted device. Only share it with apps you trust, and never post it publicly.")
            }
            .alert("No pairing file", isPresented: $jitExportRefusal) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("No pairing file to export — import or pair first")
            }
        }
    }

    // MARK: - Certificates

    private var certificatesSection: some View {
        Section(header: Text("Certificates")) {
            NavigationLink {
                // v1.1.0: through `state` (state.certificates IS
                // BruCertificateStore.shared) so the list re-renders
                // via the parent's forwarded objectWillChange.
                BruCertificatesView(store: state.certificates)
            } label: {
                Label("Certificates", systemImage: "key.fill")
            }
            NavigationLink {
                BruSignedAppsView(store: state.certificates)
            } label: {
                Label("Signed apps", systemImage: "apps.iphone")
            }
        }
    }

    // MARK: - BrewStore update (v1.3.0)

    /// Self-update: fetch the latest GitHub release, sign it with
    /// the stored certificate, install it via the existing genPlist
    /// → itms-services flow, then delete the downloaded unsigned
    /// IPA. The 3-2-1 countdown + suspend for the self-install
    /// live in BruSelfInstallCountdown — triggered from the
    /// installer when the installed bundle ID is BrewStore's own.
    private var updateSection: some View {
        Section(header: Text("BrewStore update"), footer: Text("Checks the public BrewStore GitHub releases for a newer version. The update is signed with your stored certificate and installs over this copy.")) {
            HStack {
                Text("Current version")
                Spacer()
                Text("BrewStore \(BrewStore.version) (build \(BrewStore.build))")
                    .foregroundColor(.secondary)
            }
            Button {
                startSelfUpdate()
            } label: {
                Label(updateBusy ? "Updating…" : "Update BrewStore", systemImage: "arrow.down.circle")
            }
            .disabled(updateBusy)
            if let updateStatus {
                Text(updateStatus)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func startSelfUpdate() {
        guard !updateBusy else { return }
        updateBusy = true
        updateStatus = "Checking for updates…"
        Task {
            let result = await runSelfUpdate()
            await MainActor.run {
                updateBusy = false
                updateStatus = result
            }
        }
    }

    /// The update flow, step by step. Returns the plain-words
    /// status line for the section. The downloaded UNSIGNED .ipa
    /// is deleted after the install handoff (or after any failure
    /// past the download) — never the signed file, never the
    /// running app.
    private func runSelfUpdate() async -> String {
        // 1. Latest release + pre-flight: no certificate is a
        // plain message, already-latest never downloads, a failed
        // check reports the connection (never a silent nothing).
        let check = await BruSelfUpdate.checkForUpdate(currentVersion: BrewStore.version)
        guard let pre = BruSelfUpdate.precheck(
            hasCertificate: state.certificates.defaultCertificate != nil,
            check: check,
            currentVersion: BrewStore.version
        ) else {
            return "Could not check for updates — check your connection and try again."
        }
        let version: String
        let downloadURL: URL
        switch pre {
        case .noCertificate:
            return "No certificate configured — add a certificate in Settings → Certificates first."
        case .upToDate(let current):
            return "You're on the latest version (BrewStore \(current))."
        case .ready(let latestVersion, let url):
            version = latestVersion
            downloadURL = url
        }
        // 2. Certificate + .p12 password (Keychain) first, so a
        // missing password fails before any download starts.
        guard let cert = state.certificates.defaultCertificate else {
            return "No certificate configured — add a certificate in Settings → Certificates first."
        }
        guard let password = state.certificates.password(for: cert) else {
            return "The .p12 password is missing from the Keychain — re-import the certificate."
        }
        // 3. Download the release IPA (browser_download_url, NOT
        // the source zip) into Downloads/.
        await MainActor.run { updateStatus = "Downloading BrewStore \(version)…" }
        let unsignedURL = BruPaths.downloadsURL.appendingPathComponent("BrewStore-\(version).ipa")
        do {
            let (tmp, _) = try await URLSession.shared.download(from: downloadURL)
            try? FileManager.default.removeItem(at: unsignedURL)
            try FileManager.default.moveItem(at: tmp, to: unsignedURL)
        } catch {
            return "Could not download the update: \(error.localizedDescription)"
        }
        // 4. Defensive: the release IPA must BE BrewStore. A
        // wrong file is deleted and the update cancelled, never
        // signed or installed.
        let info = await Task.detached { BruIpaInfo.read(from: unsignedURL) }.value
        guard info.bundleID == BrewStore.bundleID else {
            try? FileManager.default.removeItem(at: unsignedURL)
            return "The downloaded file is not BrewStore — update cancelled."
        }
        // 5. Sign with the stored certificate (Settings defaults,
        // no tweaks — same engine as the signing sheet).
        await MainActor.run { updateStatus = "Signing BrewStore \(version)…" }
        let request = BruSignRequest(
            ipaURL: unsignedURL,
            certificate: cert,
            p12URL: state.certificates.p12URL(for: cert),
            provisionURL: state.certificates.provisionURL(for: cert),
            p12Password: password,
            options: state.settings.defaultSigningOptions,
            tweakPaths: []
        )
        let signed: BruSignEngine.Result
        do {
            signed = try await BruSignEngine.sign(request: request)
        } catch {
            try? FileManager.default.removeItem(at: unsignedURL)
            return "Signing the update failed: \(error.localizedDescription)"
        }
        await MainActor.run { state.certificates.addSignedApp(signed.signedApp) }
        state.handleSigned(libraryApp: nil, result: signed)
        // 6. Install via the direct OTA path. The countdown hook
        // inside install() fires for BrewStore's own bundle ID:
        // the 3-2-1 popup shows, then the app suspends so the
        // replacement can carry on.
        await MainActor.run { updateStatus = "Installing BrewStore \(version)…" }
        let outcome = await updateInstaller.install(
            signedIPAURL: signed.signedIPAURL,
            appName: signed.signedApp.displayName,
            bundleID: signed.signedApp.bundleID,
            version: signed.signedApp.version
        )
        // 7. Delete the downloaded UNSIGNED .ipa afterwards —
        // never the signed file the OTA server is serving, never
        // the running app.
        try? FileManager.default.removeItem(at: unsignedURL)
        switch outcome {
        case .systemPromptOpened:
            return "Update \(version) is installing — the app will close in a moment."
        case .failure(let failure):
            return failure.message
        }
    }


    // MARK: - Patreon (v1.3.1)

    /// Patreon login: verifies pledges with Patreon, so
    /// Patreon apps unlock only for a real active pledge.
    /// Login is MANDATORY for Patreon payments — there is no
    /// pay-on-trust option for them. The Client ID + Client
    /// Secret come from the user's own Patreon OAuth app and
    /// live in the Keychain only; BrewStore ships no Patreon
    /// secret. The redirect URI must match exactly what the
    /// OAuth app registers.
    private var patreonSection: some View {
        Section(header: Text("Patreon"), footer: Text("Patreon login checks your pledges with Patreon, so a Patreon app unlocks only when you actually pledge to its creator. The Client ID and Client Secret come from your own Patreon OAuth app — create one at patreon.com/portal/registration/register-clients and register this exact redirect URI: https://brew-store.github.io/patreon-callback.html — and are stored in the Keychain only. The download link is still public in the source, so this verifies the payment; it isn't copy protection.")) {
            HStack {
                Text("Status")
                Spacer()
                Text(patreonStatusText)
                    .foregroundColor(.secondary)
            }
            TextField("Client ID", text: $patreon.clientID)
                .autocapitalization(.none)
                .disableAutocorrection(true)
            SecureField("Client Secret", text: $patreon.clientSecret)
            Link("Create an OAuth app at patreon.com/portal/registration/register-clients",
                 destination: URL(string: "https://www.patreon.com/portal/registration/register-clients")!)
            if patreon.isLoggedIn {
                Button {
                    patreon.logOut()
                } label: {
                    Label("Log out of Patreon", systemImage: "person.crop.circle.badge.xmark")
                }
            } else {
                Button {
                    patreon.beginLogin()
                } label: {
                    Label(patreon.isBusy ? "Logging in…" : "Log in with Patreon",
                          systemImage: "person.crop.circle.badge.checkmark")
                }
                .disabled(!patreon.hasCredentials || patreon.isBusy)
                if !patreon.hasCredentials {
                    Text("Enter your Client ID and Client Secret above to log in.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            if let message = patreon.statusMessage {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var patreonStatusText: String {
        guard patreon.isLoggedIn else { return "Not logged in" }
        return patreon.displayName.isEmpty
            ? "Logged in"
            : "Logged in as \(patreon.displayName)"
    }

    // MARK: - Signing defaults

    private var signingDefaultsSection: some View {
        Section(header: Text("Signing defaults"), footer: Text("These are used when you sign an app, unless you change them for that app in Edit.")) {
            Picker("PPQ protection", selection: $state.settings.defaultSigningOptions.ppqProtection) {
                ForEach(BruPPQProtection.allCases, id: \.self) { protection in
                    Text(protection.rawValue).tag(protection)
                }
            }
            Toggle("Install after signing", isOn: installAfterSigningBinding)
            Toggle("Delete unsigned after signing", isOn: deleteUnsignedBinding)
            Toggle("Keep signed IPA backup", isOn: $state.settings.keepSignedBackup)
            Toggle("JIT-ready (adds get-task-allow)", isOn: $state.settings.defaultSigningOptions.jitReady)
        }
    }

    // MARK: - JIT (v1.0.4)

    /// One-time JIT setup + live readiness. Status comes from
    /// `BruJITManager.refreshStatus()` (`.task` + Refresh button,
    /// and after any pairing-file import/export — changing the
    /// pairing file invalidates the displayed readiness).
    private var jitSection: some View {
        Section(header: Text("JIT"), footer: Text("JIT needs iOS 17.4+, a development profile with get-task-allow, Developer Mode on, a pairing file, and LocalDevVPN connected. Enable JIT is for emulators and other apps that need JIT — only if the app supports StikDebug-style JIT. JIT lasts until the app closes or the phone restarts.")) {
            HStack {
                Text("Pairing file")
                Spacer()
                Text(jitPairingPresent ? "Present" : "Missing")
                    .foregroundColor(jitPairingPresent ? .secondary : .orange)
            }
            // v1.1.7: TWO SEPARATE buttons, each on its own row
            // like the other buttons in this section. The old
            // layout crammed a plain-text "Import", a plain-text
            // "Export" AND the status message into one HStack
            // under the Pairing file row — Import read as dead
            // text, its tap target was a bare label, and a failed
            // import's message was squeezed out of the row, so
            // tapping Import visibly did nothing.
            Button {
                showingJITPairingPicker = true
            } label: {
                Label("Import pairing file", systemImage: "square.and.arrow.down")
            }
            Button {
                if jitPairingPresent {
                    showingJITExportConfirm = true
                } else {
                    jitExportRefusal = true
                }
            } label: {
                Label("Export pairing file", systemImage: "square.and.arrow.up")
            }
            if let jitPairingMessage {
                Text(jitPairingMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            HStack {
                Text("LocalDevVPN")
                Spacer()
                Text(jitVPNText)
                    .foregroundColor(jitStatus?.vpnReachable == true ? .secondary : .orange)
            }
            Link("Get LocalDevVPN", destination: URL(string: "https://apps.apple.com/app/id6755608044")!)
            HStack {
                Text("Developer Disk Image")
                Spacer()
                Text(jitDDIText)
                    .foregroundColor(.secondary)
            }
            Button {
                Task { await resetDDI() }
            } label: {
                Label(jitResettingDDI ? "Resetting…" : "Reset Developer Disk Image", systemImage: "arrow.counterclockwise")
            }
            .disabled(jitResettingDDI)
            if let jitResetMessage {
                Text(jitResetMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            HStack {
                Text("iOS version")
                Spacer()
                Text("iOS \(UIDevice.current.systemVersion)")
                    .foregroundColor(.secondary)
            }
            HStack {
                Text("TXM")
                Spacer()
                Text(jitTXMText)
                    .foregroundColor(.secondary)
            }
            if jitStatus?.osSupported == false {
                Text("This iPhone is on iOS \(UIDevice.current.systemVersion) — JIT needs iOS 17.4 or later.")
                    .font(.caption)
                    .foregroundColor(.red)
            }
            Button {
                startPrepareJIT()
            } label: {
                Label("Prepare JIT", systemImage: "bolt.fill")
            }
            .disabled(jitPreparing)
            if jitPrepareReady {
                Text("Ready")
                    .font(.subheadline)
                    .foregroundColor(.green)
            }
            Button {
                openStikDebugMain()
            } label: {
                Label("Open in StikDebug", systemImage: "arrow.up.forward.app")
            }
            Button {
                Task { await refreshJITStatus() }
            } label: {
                Label("Refresh status", systemImage: "arrow.clockwise")
            }
        }
    }

    /// Pairing-file presence: the live status when known, else the
    /// on-disk check (before the first refresh).
    private var jitPairingPresent: Bool {
        jitStatus?.pairingFilePresent ?? BruInstaller.pairingFileExists
    }

    private var jitVPNText: String {
        switch jitStatus?.vpnReachable {
        case .some(true): return "Connected"
        case .some(false): return "Not connected"
        case .none: return "Unknown"
        }
    }

    /// DDI state from the status snapshot. The status only reports
    /// mounted / not mounted / not checked — there is no
    /// "downloaded but not mounted" state in BruJITStatus.
    private var jitDDIText: String {
        switch jitStatus?.ddiMounted {
        case .some(true): return "Mounted"
        case .some(false): return "Not mounted"
        case .none: return "Not checked"
        }
    }

    private var jitTXMText: String {
        switch jitStatus?.txmPresent {
        case .some(true): return "Present"
        case .some(false): return "Not present"
        case .none: return "Unknown"
        }
    }

    private func refreshJITStatus() async {
        let status = await BruJITManager.shared.refreshStatus()
        await MainActor.run { jitStatus = status }
    }

    /// Runs `prepareDevice` (reachability + DDI download/mount +
    /// TXM check) with the same progress sheet as the Apps tab.
    /// Success shows "Ready"; failure shows the exact message.
    private func startPrepareJIT() {
        jitPrepareReady = false
        jitPrepareFailure = nil
        jitPrepareStage = BruJITStage.checkingReachability.label
        jitPreparing = true
        Task {
            let result = await BruJITManager.shared.prepareDevice { stage in
                Task { @MainActor in jitPrepareStage = stage.label }
            }
            await MainActor.run {
                jitPreparing = false
                switch result {
                case .success:
                    jitPrepareReady = true
                case .failure(let failure):
                    jitPrepareFailure = failure
                }
            }
            await refreshJITStatus()
        }
    }

    private func resetDDI() async {
        jitResettingDDI = true
        jitResetMessage = nil
        let result = await BruJITManager.shared.resetDDI()
        await MainActor.run {
            jitResettingDDI = false
            switch result {
            case .success:
                jitResetMessage = "Developer Disk Image reset. It will download again on the next Prepare JIT or Enable JIT."
            case .failure(let failure):
                jitResetMessage = failure.message
            }
        }
        await refreshJITStatus()
    }

    /// Settings fallback: no target app here, so this opens
    /// StikDebug's main screen when installed, else its GitHub page.
    private func openStikDebugMain() {
        if let appURL = URL(string: "stikdebug://"),
           UIApplication.shared.canOpenURL(appURL) {
            UIApplication.shared.open(appURL)
        } else if let webURL = URL(string: "https://github.com/StikDebug/StikDebug") {
            UIApplication.shared.open(webURL)
        }
    }

    /// v1.1.7: import outcome with the step that failed, so the
    /// message can say which half broke instead of a bare Bool
    /// ("Could not import that pairing file." told Devon nothing).
    private enum JITPairingImportResult {
        case success
        case copyFailed
        case installFailed
    }

    /// Copy a security-scoped picked pairing file into a temp file
    /// we own, then hand it to the installer (same pattern as the
    /// signing sheet's picker). The temp staging file is removed
    /// afterwards (v1.1.7: the old code leaked one per import).
    private func importJITPairingFile(_ url: URL) -> JITPairingImportResult {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pairingFile-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            try FileManager.default.copyItem(at: url, to: temp)
        } catch {
            return .copyFailed
        }
        return BruInstaller.importPairingFile(from: temp) ? .success : .installFailed
    }

    /// After the trust-warning confirmation, hand a COPY of the live
    /// pairing file to the share sheet. A nil URL shows the refusal.
    private func exportJITPairingFile() {
        guard let url = BruInstaller.exportPairingFileURL() else {
            jitExportRefusal = true
            return
        }
        jitExportItem = BruPairingExportItem(url: url)
        Task { await refreshJITStatus() }
    }

    /// The JIT pairing fileImporter accepts computer-made
    /// `.mobiledevicepairing` files as well as plain .plist.
    /// v1.1.7: resolved through the shared 3-step fallback
    /// (BruUTTypeDeclarations.resolvePickerTypes — system type,
    /// then the app's declared imported type, then .data), the
    /// v1.0.8 pattern the Tweaks/Apps pickers already use. The
    /// old `UTType(filenameExtension:) ?? .data` never consulted
    /// the declared imported type for mobiledevicepairing, an
    /// extension the system does not declare.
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

    /// Install-after-signing lives in two places: the top-level
    /// setting and the signing options. Keep them in sync.
    private var installAfterSigningBinding: Binding<Bool> {
        Binding(
            get: { state.settings.installAfterSigning },
            set: { newValue in
                state.settings.installAfterSigning = newValue
                state.settings.defaultSigningOptions.post_installAppAfterSigned = newValue
            }
        )
    }

    private var deleteUnsignedBinding: Binding<Bool> {
        Binding(
            get: { state.settings.deleteUnsignedAfterSigning },
            set: { newValue in
                state.settings.deleteUnsignedAfterSigning = newValue
                state.settings.defaultSigningOptions.post_deleteAppAfterSigned = newValue
            }
        )
    }

    // MARK: - App behaviour

    private var behaviourSection: some View {
        Section(header: Text("App behaviour")) {
            Toggle("Sign immediately after importing", isOn: $state.settings.signImmediatelyAfterImport)
            Toggle("Install after signing", isOn: installAfterSigningBinding)
            Toggle("Delete unsigned after signing", isOn: deleteUnsignedBinding)
            Toggle("Keep signed IPA backup", isOn: $state.settings.keepSignedBackup)
            Toggle("Auto-refresh sources on launch", isOn: $state.settings.autoRefreshSourcesOnLaunch)
            Toggle("Show beta / pre-release apps", isOn: $state.settings.showBetaApps)
        }
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        Section(header: Text("Appearance")) {
            Picker("Appearance", selection: $state.settings.appearance) {
                ForEach(BruAppearanceMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - Storage

    private var storageSection: some View {
        Section(header: Text("Storage")) {
            HStack {
                Text("Cache and downloads")
                Spacer()
                Text(cacheSizeText)
                    .foregroundColor(.secondary)
            }
            Button(role: .destructive) {
                showingClearCacheAlert = true
            } label: {
                Label("Clear Cache", systemImage: "trash")
            }
        }
    }

    // MARK: - Logs / About

    private var logsSection: some View {
        Section(header: Text("Logs")) {
            NavigationLink {
                BruSigningLogView()
            } label: {
                Label("Signing log", systemImage: "doc.text.fill")
            }
        }
    }

    private var aboutSection: some View {
        Section(header: Text("About")) {
            NavigationLink {
                AboutView()
            } label: {
                Label("About BrewStore", systemImage: "info.circle.fill")
            }
        }
    }
}

// MARK: - Signing log

struct BruSigningLogView: View {
    @StateObject private var logStore = SigningLogStore()

    var body: some View {
        Group {
            if logStore.lines.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text.fill")
                        .font(.largeTitle)
                        .foregroundColor(BrewStore.orange)
                    Text("No signing log yet")
                        .font(.title3).bold()
                    Text("The log fills in while an app is being signed. Sign an app from the Apps tab to see it here.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(logStore.lines, id: \.self) { line in
                        Text(line)
                            .font(.caption)
                            .fontDesign(.monospaced)
                    }
                }
            }
        }
        .navigationTitle("Signing Log")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Clear") { logStore.clear() }
                    .disabled(logStore.lines.isEmpty)
            }
        }
    }
}

// MARK: - Cache size helper

enum BruCacheSize {
    static var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    static var totalBytes: Int64 {
        var total: Int64 = 0
        for url in [BruPaths.cacheURL, BruPaths.downloadsURL] {
            total += size(of: url)
        }
        return total
    }

    private static func size(of url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    static func clear() throws {
        let fm = FileManager.default
        for url in [BruPaths.cacheURL, BruPaths.downloadsURL] {
            let contents = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            for item in contents {
                try fm.removeItem(at: item)
            }
        }
    }
}

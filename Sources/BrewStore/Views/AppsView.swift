// AppsView.swift
//
// BrewStore — Apps tab: the library of imported .ipas/.tipas.
// Import, edit, sign, install, duplicate, share, delete.

import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    @EnvironmentObject private var state: BrewStoreState
    @EnvironmentObject private var signingCoordinator: SigningCoordinator

    @State private var showingImporter = false
    @State private var editingApp: BruLibraryApp?
    @State private var actionApp: BruLibraryApp?
    @State private var deleteApp: BruLibraryApp?
    @State private var importError: String?
    /// Direct install for signed rows (own OTA server, same as
    /// the signing sheet's — no sign sheet, no progress screen).
    @StateObject private var directInstaller = BruDirectOTAInstaller()
    @State private var installingAppID: String?
    @State private var installFailure: BruDirectOTAInstallFailure?
    /// v1.0.4: Enable JIT — `jitTarget` drives the progress sheet
    /// while the manager runs; `jitOutcome` drives the
    /// success/failure alert once it finishes.
    @StateObject private var jitManager = BruJITManager.shared
    @State private var jitTarget: BruLibraryApp?
    @State private var jitStageText = ""
    @State private var jitOutcome: BruJITOutcome?
    @State private var stikDebugNotInstalled = false

    /// v1.1.2: the package types the importer accepts — .ipa and
    /// .tipa. A .tipa is a TrollStore package: a zip with exactly
    /// the same structure as an .ipa, distinguished only by the
    /// extension, and it is kept as-is everywhere (never renamed
    /// to .ipa). Resolution is the same three-layer pattern as
    /// the Tweaks picker (v1.0.8): UTType(filenameExtension:)
    /// returns nil for an extension the system does not declare,
    /// and neither "ipa" nor "tipa" appears in the iOS 18.6 SDK's
    /// UTCoreTypes.h — .tipa resolves on device via the imported
    /// declaration in Info.plist (com.speakthepeak.brewstore.tipa);
    /// if it ever still returns nil, fall back to that declared
    /// imported type, and finally to .data. A requested file type
    /// must never be silently dropped from the picker again.
    /// ("ipa" has no imported declaration of its own — the system
    /// document type com.apple.itunes.ipa owns it — so for .ipa
    /// the middle layer is a no-op and the .data fallback is what
    /// keeps it selectable; see BruUTTypeDeclarations.)
    private static var packageTypes: [UTType] {
        var out: [UTType] = []
        for ext in BruUTTypeDeclarations.appPickerExtensions {
            if let type = UTType(filenameExtension: ext) {
                out.append(type)
            } else if let identifier = BruUTTypeDeclarations.importedTypeIdentifier(forExtension: ext),
                      let type = UTType(identifier) {
                out.append(type)
            } else if !out.contains(.data) {
                out.append(.data)
            }
        }
        return out
    }

    /// The list itself, typed separately from `body`: with the
    /// v1.0.4 JIT sheet + alerts the single `body` expression grew
    /// past what the type checker handles in reasonable time.
    private var libraryContent: some View {
        Group {
            if state.library.apps.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(state.library.importing) { item in
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Importing \(item.name)…")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                    }
                    ForEach(state.library.apps) { app in
                        appRow(app)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
    }

    var body: some View {
        NavigationStack {
            libraryContent
            .navigationTitle("Apps")
            .task {
                // v1.0.2: signed apps + orphans merge into the
                // library here too (throttled inside reconcile).
                await state.reconcileLibrary()
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingImporter = true } label: {
                        Label("Import IPA", systemImage: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: Self.packageTypes,
                allowsMultipleSelection: false
            ) { result in
                importResult(result)
            }
            .sheet(item: $editingApp) { app in
                editSheet(app: app)
            }
            .confirmationDialog(
                "App options",
                // v1.1.0: a REAL binding, not a constant one —
                // the setter nils actionApp on ANY dismissal
                // (button, system dismiss, tab switch), so a
                // stale value can never re-present the dialog
                // when the view re-appears. A constant binding
                // left actionApp set after Sign/Edit, and the
                // dialog re-showed on tab return (Devon, 2026-12-06).
                isPresented: Binding(
                    get: { actionApp != nil },
                    set: { if !$0 { actionApp = nil } }
                ),
                presenting: actionApp
            ) { app in
                appOptionsButtons(app: app)
            } message: { app in
                Text(app.name)
            }
            // v1.1.0: real binding — nils deleteApp on any
            // dismissal, same stale-state pattern as the dialog.
            .alert("Delete app?", isPresented: Binding(
                get: { deleteApp != nil },
                set: { if !$0 { deleteApp = nil } }
            )) {
                Button("Delete", role: .destructive) {
                    if let app = deleteApp {
                        // v1.0.4: a removed app is no longer
                        // JIT-enabled — drop its mark with it.
                        BruJITManager.shared.clearEnabled(bundleID: app.bundleID)
                        state.library.removeApp(id: app.id)
                    }
                    deleteApp = nil
                }
                Button("Cancel", role: .cancel) { deleteApp = nil }
            } message: {
                Text("This removes \(deleteApp?.name ?? "the app") from your library and deletes its file.")
            }
            .sheet(item: $jitTarget) { app in
                BruJITProgressView(title: "Enabling JIT for \(app.name)", stageText: jitStageText)
                    .interactiveDismissDisabled()
            }
            // v1.1.0: real binding — nils jitOutcome on any
            // dismissal, same stale-state pattern as the dialog.
            .alert("JIT enabled", isPresented: Binding(
                get: { jitOutcome?.isSuccess == true },
                set: { if !$0 { jitOutcome = nil } }
            ), presenting: jitOutcome) { _ in
                Button("OK", role: .cancel) { jitOutcome = nil }
            } message: { outcome in
                if case .success(let appName) = outcome {
                    Text(bruJITSuccessMessage(appName: appName))
                }
            }
            // v1.1.0: real binding — nils jitOutcome on any
            // dismissal, same stale-state pattern as the dialog.
            .alert("Couldn't enable JIT", isPresented: Binding(
                get: { jitOutcome?.isFailure == true },
                set: { if !$0 { jitOutcome = nil } }
            ), presenting: jitOutcome) { outcome in
                if case .failure(let app, let failure) = outcome, case .deviceRefused = failure {
                    Button("Try in StikDebug") {
                        jitOutcome = nil
                        tryStikDebugFallback(for: app)
                    }
                }
                Button("OK", role: .cancel) { jitOutcome = nil }
            } message: { outcome in
                if case .failure(_, let failure) = outcome {
                    Text(failure.message)
                }
            }
            .alert("StikDebug isn't installed", isPresented: $stikDebugNotInstalled) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Get it from github.com/StikDebug/StikDebug")
            }
            // v1.1.0: real binding — nils importError on any
            // dismissal, same stale-state pattern as the dialog.
            .alert("Could not import", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button("OK", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            // v1.1.0: real binding — nils installFailure on any
            // dismissal, same stale-state pattern as the dialog.
            .alert("Could not install", isPresented: Binding(
                get: { installFailure != nil },
                set: { if !$0 { installFailure = nil } }
            )) {
                Button("OK", role: .cancel) { installFailure = nil }
            } message: {
                Text(installFailure?.alertText ?? "")
            }
        }
    }

    /// Edit sheet content, typed separately from `body` (see
    /// `libraryContent` — the type checker times out otherwise).
    private func editSheet(app: BruLibraryApp) -> some View {
        BruEditAppView(
            app: Binding(
                get: { app },
                set: { editingApp = $0 }
            ),
            tweaks: state.tweaks.tweaks,
            defaults: state.settings.defaultSigningOptions,
            onSave: { updated in
                state.library.updateApp(updated)
                editingApp = nil
            },
            onSign: { updated in
                state.library.updateApp(updated)
                editingApp = nil
                signingCoordinator.presentSigning(for: updated.fileURL)
            }
        )
    }

    /// Long-press "App options" buttons, typed separately from
    /// `body` for the same reason.
    @ViewBuilder
    private func appOptionsButtons(app: BruLibraryApp) -> some View {
        if app.isSigned {
            // v1.0.2: install goes DIRECTLY to the iOS system
            // prompt for the already-signed .ipa/.tipa — it no longer
            // re-opens the signing sheet.
            Button("Install") {
                // v1.1.0: clear actionApp first — every button
                // here must, or the dialog re-presents on tab
                // return (same bug as Sign/Edit, Devon 2026-12-06).
                actionApp = nil
                Task { await installSigned(app) }
            }
        } else {
            Button("Sign") {
                // v1.1.0: clear actionApp first — presenting
                // the signing sheet left it set, so the dialog
                // re-showed when the Apps tab re-appeared.
                actionApp = nil
                signingCoordinator.presentSigning(for: app.fileURL)
            }
        }
        Button("Edit") {
            // v1.1.0: clear actionApp first — setting
            // editingApp alone left it set, same re-show.
            actionApp = nil
            editingApp = app
        }
        Button("Cancel", role: .cancel) { actionApp = nil }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.largeTitle)
                .foregroundColor(BrewStore.orange)
            Text("No apps yet")
                .font(.title3).bold()
            Text("Tap + to import an .ipa or .tipa file, or get an app from the Today tab.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button { showingImporter = true } label: {
                Label("Import IPA", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .tint(BrewStore.orange)
            // v1.0.9: same explicit centering as the Sources empty
            // state — same pattern, same off-center risk on device.
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Rows

    private func appRow(_ app: BruLibraryApp) -> some View {
        Button { actionApp = app } label: {
            HStack(spacing: 12) {
                BruAppIconView(localIconURL: app.iconFileURL, name: app.name, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.headline).lineLimit(1)
                    Text(app.bundleID).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    HStack(spacing: 6) {
                        if !app.version.isEmpty {
                            Text("Version \(app.version)").font(.caption).foregroundColor(.secondary)
                        }
                        if !app.selectedTweakIDs.isEmpty {
                            Text(app.selectedTweakIDs.count == 1 ? "1 tweak" : "\(app.selectedTweakIDs.count) tweaks")
                                .font(.caption)
                                .foregroundColor(BrewStore.orange)
                        }
                    }
                    statusPills(app)
                    if app.isSigned, let enabledAt = jitManager.enabledApps[app.bundleID] {
                        Text("JIT on — until the app closes · \(enabledAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2)
                            .foregroundColor(.purple)
                    }
                }
                Spacer()
                if installingAppID == app.id {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        // v1.2.0: the whole row must open the Sign/Edit dialog —
        // without an explicit content shape, a plain-style Button
        // in a List only registers taps on the text, not on the
        // icon or the empty space (Devon, 2026-12-06: only the
        // title opened the menu). The rectangle makes the full
        // row rect tappable, signed and unsigned alike; the
        // long-press contextMenu below is untouched.
        .contentShape(Rectangle())
        .contextMenu {
            Button { editingApp = app } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button {
                signingCoordinator.presentSigning(for: app.fileURL)
            } label: {
                Label("Sign", systemImage: "signature")
            }
            if app.isSigned {
                // v1.0.4: Enable JIT is signed-rows only — unsigned
                // rows never get a dead entry.
                Button {
                    startEnableJIT(app)
                } label: {
                    Label("Enable JIT", systemImage: "bolt.fill")
                }
                Button {
                    Task { await installSigned(app) }
                } label: {
                    Label("Install", systemImage: "iphone.and.arrow.forward")
                }
            }
            Button { duplicate(app) } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
            }
            ShareLink(item: app.fileURL) {
                Label("Share / Export", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) { deleteApp = app } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func statusPills(_ app: BruLibraryApp) -> some View {
        HStack(spacing: 6) {
            if app.isSigned {
                Text("Signed")
                    .font(.caption2).bold()
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color.green.opacity(0.15))
                    .foregroundColor(.green)
                    .cornerRadius(8)
                if let expiry = app.expiryDate {
                    Text("Expires \(expiry.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption2)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(expiry < Date() ? Color.red.opacity(0.15) : Color.secondary.opacity(0.15))
                        .foregroundColor(expiry < Date() ? .red : .secondary)
                        .cornerRadius(8)
                }
            } else {
                Text("Unsigned")
                    .font(.caption2).bold()
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color.orange.opacity(0.15))
                    .foregroundColor(.orange)
                    .cornerRadius(8)
            }
        }
    }

    // MARK: - Import

    private func importResult(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result {
                importError = error.localizedDescription
            }
            return
        }
        Task {
            do {
                BruPaths.ensureDirectories()
                // v1.0.7: stage the scoped file with the scope held
                // around the copy (BrewScopedFile). Starting the scope
                // on MainActor and copying inside Task.detached read
                // on a thread that did not hold the scope, so the copy
                // failed with a permission error and the import looked
                // like a broken picker. The staged file is in-sandbox,
                // so importIPA's own detached copy is fine.
                let staged = try await BrewScopedFile.stage(url, into: BruPaths.downloadsURL, prefix: "import")
                let imported = try await state.library.importIPA(fileURL: staged, sourceName: "")
                try? FileManager.default.removeItem(at: staged)
                if state.settings.signImmediatelyAfterImport {
                    signingCoordinator.presentSigning(for: imported.fileURL)
                }
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    /// Install an already-signed library app straight to the iOS
    /// system prompt — same direct OTA path as the signing sheet's
    /// Install button, no sign sheet in between. The info read
    /// runs off-main; the tap responds at once.
    private func installSigned(_ app: BruLibraryApp) async {
        installingAppID = app.id
        defer { installingAppID = nil }
        let info = await Task.detached { BruIpaInfo.read(from: app.fileURL) }.value
        let outcome = await directInstaller.install(
            signedIPAURL: app.fileURL,
            appName: info.displayName.isEmpty ? app.name : info.displayName,
            bundleID: info.bundleID.isEmpty ? app.bundleID : info.bundleID,
            version: info.version.isEmpty ? app.version : info.version
        )
        if case .failure(let failure) = outcome {
            installFailure = failure
        }
    }

    // MARK: - Enable JIT (v1.0.4)

    /// Runs Enable JIT with a progress sheet: the manager reports
    /// each stage through the progress closure, then the sheet
    /// closes and the success/failure alert shows. Failure text
    /// comes from `failure.message` — never a raw error string.
    private func startEnableJIT(_ app: BruLibraryApp) {
        jitStageText = BruJITStage.checkingReachability.label
        jitTarget = app
        Task {
            let result = await BruJITManager.shared.enableJIT(for: app) { stage in
                Task { @MainActor in jitStageText = stage.label }
            }
            await MainActor.run {
                jitTarget = nil
                switch result {
                case .success:
                    jitOutcome = .success(appName: app.name)
                case .failure(let failure):
                    jitOutcome = .failure(app: app, failure: failure)
                }
            }
        }
    }

    /// StikDebug fallback for a `.deviceRefused` failure: opens
    /// StikDebug's enable-JIT deep link for this app (with the
    /// launched PID and the TXM script when one applies). Opening
    /// StikDebug is NOT JIT success — after returning, the app must
    /// be re-enabled / re-checked. StikDebug missing → the
    /// not-installed alert instead of opening anything.
    private func tryStikDebugFallback(for app: BruLibraryApp) {
        guard let url = stikDebugEnableJITURL(for: app),
              UIApplication.shared.canOpenURL(url) else {
            stikDebugNotInstalled = true
            return
        }
        UIApplication.shared.open(url)
    }

    private func stikDebugEnableJITURL(for app: BruLibraryApp) -> URL? {
        var components = URLComponents()
        components.scheme = "stikdebug"
        components.host = "enable-jit"
        var items = [URLQueryItem(name: "bundle-id", value: app.bundleID)]
        if let pid = BruJITManager.shared.lastLaunchedPID {
            items.append(URLQueryItem(name: "pid", value: "\(pid)"))
        }
        // Script params only when TXM is present (bruJITScript
        // returns .none otherwise) — omit them when TXM is absent.
        switch bruJITScript(forBundleID: app.bundleID, txmPresent: BruJITManager.shared.txmPresent) {
        case .universal:
            items.append(URLQueryItem(name: "script-name", value: "universal"))
        case .legacy:
            items.append(URLQueryItem(name: "script-name", value: "legacy"))
        case .none:
            break
        }
        components.queryItems = items
        return components.url
    }

    // MARK: - Duplicate

    /// Copies the .ipa/.tipa file and its library record under a
    /// new id.
    /// importIPA creates the new record (updateApp only updates an
    /// existing id, it does not insert), then the copy's name and
    /// chosen tweaks are restored onto it. A duplicate is always
    /// unsigned, even when the original was signed.
    /// v1.1.2: the staged copy keeps the original's extension —
    /// importIPA names the library file from the staged filename,
    /// so staging a .tipa as ".ipa" would silently convert it.
    /// v1.0.2: async — the file copy runs off-main.
    private func duplicate(_ app: BruLibraryApp) {
        Task {
            let ext = app.fileURL.pathExtension.isEmpty ? "ipa" : app.fileURL.pathExtension
            let staged = BruPaths.downloadsURL
                .appendingPathComponent("duplicate-\(UUID().uuidString).\(ext)")
            do {
                BruPaths.ensureDirectories()
                try await Task.detached {
                    try FileManager.default.copyItem(at: app.fileURL, to: staged)
                }.value
                let imported = try await state.library.importIPA(fileURL: staged, sourceName: app.sourceName)
                try? FileManager.default.removeItem(at: staged)
                var copy = imported
                copy.name = "\(app.name) copy"
                copy.selectedTweakIDs = app.selectedTweakIDs
                state.library.updateApp(copy)
            } catch {
                try? FileManager.default.removeItem(at: staged)
                importError = error.localizedDescription
            }
        }
    }
}

// MARK: - Enable JIT outcome + progress sheet (v1.0.4, shared with Settings)

/// The result of one Enable JIT run, for the Apps-tab alert.
/// Success carries only the app name (the message comes from
/// `bruJITSuccessMessage`); failure keeps the app so the
/// `.deviceRefused` alert can offer the StikDebug fallback.
enum BruJITOutcome {
    case success(appName: String)
    case failure(app: BruLibraryApp, failure: BruJITFailure)

    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

/// Shared JIT progress sheet content (Apps tab Enable JIT and
/// Settings Prepare JIT): a spinner plus the live stage label.
/// The caller owns the sheet and the stage text state.
struct BruJITProgressView: View {
    var title: String
    var stageText: String

    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(stageText)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

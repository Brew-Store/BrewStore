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

    // v1.3.1 build 31 (Updates): the in-flight update download
    // state. `updateTasks` holds the cancellable Task for a per-row
    // update; `updateAllTask` holds the Update All run (cancelling
    // it stops the whole run, which is sequential). The Updates
    // section recomputes from the live library + sources stores,
    // so it refreshes whenever sources refresh and whenever the
    // tab appears (onAppear -> reconcile) — no separate polling.
    @State private var updatingIDs: Set<String> = []
    @State private var updateProgress: [String: BruDownloadProgress] = [:]
    @State private var updateTasks: [String: Task<Void, Never>] = [:]
    @State private var updateAllTask: Task<Void, Never>?
    @State private var updateAllRunning = false
    @State private var updateError: String?
    @State private var updateAllSummary: String?
    @State private var paymentUpdate: BruAppUpdates.AppUpdate?

    /// The updatable library apps (v1.3.1 build 31): strictly
    /// newer version of the same bundle ID in an ENABLED source
    /// (`allApps` is enabled-sources-only), numeric version
    /// comparison, unparseable versions never listed.
    /// v1.3.2 build 36: computed ONCE per render pass in
    /// appsNavigationContent and passed down — this used to be
    /// a computed property the section read three times per
    /// render, each one a full scan of the 14,000-app catalogue.
    private var updates: [BruAppUpdates.AppUpdate] {
        BruAppUpdates.availableUpdates(libraryApps: state.library.apps, sourceApps: state.sources.allApps)
    }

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
    private func libraryContent(updates: [BruAppUpdates.AppUpdate]) -> some View {
        Group {
            if state.library.apps.isEmpty {
                emptyState
            } else {
                List {
                    updatesSection(updates: updates)
                    ForEach(state.library.importing) { item in
                        importingRow(item)
                    }
                    ForEach(state.library.apps) { app in
                        appRow(app)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
    }

    /// One in-flight import row, typed separately from
    /// `libraryContent` — the List expression is already at the
    /// type checker's limit (see `updatesSection`).
    private func importingRow(_ item: BruImportingFile) -> some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("Importing \(item.name)…")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer()
        }
    }

    var body: some View {
        appsNavigationContent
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
            // v1.3.1 build 31 (Updates): a failed per-row update —
            // plain text naming the app and the reason; the old
            // version is left untouched (see updateAppFile).
            // Real binding — nils updateError on any dismissal.
            .alert("Could not update", isPresented: Binding(
                get: { updateError != nil },
                set: { if !$0 { updateError = nil } }
            )) {
                Button("OK", role: .cancel) { updateError = nil }
            } message: {
                Text(updateError ?? "")
            }
            // v1.3.1 build 31 (Updates): Update All's outcome
            // report — how many updated, which failed and why,
            // which need payment. Real binding, same pattern.
            .alert("Updates finished", isPresented: Binding(
                get: { updateAllSummary != nil },
                set: { if !$0 { updateAllSummary = nil } }
            )) {
                Button("OK", role: .cancel) { updateAllSummary = nil }
            } message: {
                Text(updateAllSummary ?? "")
            }
            // v1.3.1 build 31 (Updates): a paid update that was
            // never purchased opens the payment sheet — the same
            // sheet Get uses (Pay / unlock code / Patreon) — and
            // the update starts only after a successful payment
            // (onPaid fires after the purchase is recorded, so the
            // download itself never asks again). Cancelling leaves
            // the old version in place.
            .sheet(item: $paymentUpdate) { update in
                BruPaymentSheet(app: update.sourceApp, onPaid: {
                    startUpdate(update)
                }, onCancel: {})
            }
    }

    /// The navigation stack + list + the first presentations
    /// (edit sheet, App options dialog, Delete alert), typed
    /// separately from `body` — the full modifier chain grew past
    /// what the type checker handles in reasonable time once the
    /// Updates alerts + payment sheet were added (v1.3.1 build 31).
    /// The remaining sheets/alerts chain onto this in `body`;
    /// attaching a sheet/alert to an ancestor works the same.
    private var appsNavigationContent: some View {
        // v1.3.2 build 36: update detection once per render
        // pass (see `updates`).
        let updates = self.updates
        return NavigationStack {
            libraryContent(updates: updates)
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

    // MARK: - Updates (v1.3.1 build 31)

    /// The Updates section, typed separately from `libraryContent`
    /// — the type checker times out on the list expression
    /// otherwise (same reason `libraryContent` itself is separate
    /// from `body`). Only when updates exist — no section at all
    /// when nothing is updatable, so the tab stays uncluttered.
    /// Detection is numeric per component against ENABLED sources
    /// only (see BruAppUpdates).
    @ViewBuilder
    private func updatesSection(updates: [BruAppUpdates.AppUpdate]) -> some View {
        if !updates.isEmpty {
            Section {
                ForEach(updates) { update in
                    updateRow(update)
                }
            } header: {
                HStack {
                    Text("Updates")
                    Spacer()
                    Text(updates.count == 1 ? "1 update" : "\(updates.count) updates")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Button("Update All") { startUpdateAll() }
                        .font(.subheadline)
                        .bold()
                        .disabled(updateAllRunning || !updatingIDs.isEmpty)
                }
            }
        }
    }

    /// One row of the Updates section: the installed app's icon
    /// (the library row's own icon when it has one, else the
    /// source listing's remote icon), name, bundle ID, installed
    /// version -> available version, and the Update button.
    private func updateRow(_ update: BruAppUpdates.AppUpdate) -> some View {
        HStack(spacing: 12) {
            if let local = state.library.app(id: update.libraryAppID)?.iconFileURL {
                BruAppIconView(localIconURL: local, name: update.name, size: 56)
            } else {
                BruAppIconView(remoteIconURL: update.sourceApp.iconURL, name: update.name, size: 56)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(update.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(update.bundleID)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text("\(update.installedVersion) → \(update.availableVersion)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            updateButton(for: update)
        }
    }

    /// The row's action: live progress + Cancel while the update
    /// is downloading; the payment label (price or "Pay") when the
    /// listing is paid and never purchased — tapping it opens the
    /// payment sheet, and the update starts only after a
    /// successful payment; otherwise a plain Update button. No
    /// download URL means no button (the listing could not be
    /// listed without one, so this is a belt-and-braces guard).
    /// While Update All is running, per-row buttons are disabled
    /// (the run owns the queue); while any per-row update is
    /// running, Update All is disabled.
    @ViewBuilder
    private func updateButton(for update: BruAppUpdates.AppUpdate) -> some View {
        if updatingIDs.contains(update.libraryAppID) {
            updateProgressView(for: update)
        } else if let payLabel = payButtonLabel(for: update.sourceApp, isPurchased: state.purchases.isPurchased(bundleID: update.bundleID)) {
            Button(payLabel) { paymentUpdate = update }
                .font(.subheadline)
                .bold()
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background(BrewStore.gradient)
                .foregroundColor(.white)
                .cornerRadius(16)
                .disabled(updateAllRunning || update.sourceApp.downloadURL == nil)
        } else {
            Button("Update") { startUpdate(update) }
                .font(.subheadline)
                .bold()
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background(BrewStore.gradient)
                .foregroundColor(.white)
                .cornerRadius(16)
                .disabled(updateAllRunning || update.sourceApp.downloadURL == nil)
        }
    }

    /// Live download progress for an in-flight update, same shape
    /// as TodayView's Get progress: a bar when the total is known,
    /// a spinner otherwise, the downloaded/total text, and Cancel.
    private func updateProgressView(for update: BruAppUpdates.AppUpdate) -> some View {
        HStack(spacing: 8) {
            if let progress = updateProgress[update.libraryAppID] {
                switch progress {
                case .progress(let downloaded, let total):
                    if let fraction = BruDownloader.progressFraction(downloaded: downloaded, total: total) {
                        ProgressView(value: fraction).frame(width: 44)
                    } else {
                        ProgressView().frame(width: 44)
                    }
                    Text(BruDownloader.progressText(downloaded: downloaded, total: total))
                        .font(.caption)
                        .foregroundColor(.secondary)
                case .retrying(_, let message):
                    ProgressView()
                    Text(message)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else {
                ProgressView()
                Text("Starting…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Button("Cancel") {
                // Per-row updates cancel through their own Task;
                // an Update All run cancels through the run Task
                // (which stops the whole sequential run).
                if let task = updateTasks[update.libraryAppID] {
                    task.cancel()
                } else {
                    updateAllTask?.cancel()
                }
            }
            .font(.caption)
            .bold()
        }
    }

    /// Start one update: download the new version, then swap it
    /// into the library record. A download failure (or a package
    /// the store refuses) shows a plain alert naming the app and
    /// the reason — and the old version is left untouched (the
    /// store only replaces after the new file is in place).
    /// Cancellation (the Cancel button) is silent: the row just
    /// goes back to Update.
    private func startUpdate(_ update: BruAppUpdates.AppUpdate) {
        guard update.sourceApp.downloadURL != nil else { return }
        let task = Task {
            do {
                try await updateOne(update)
            } catch is CancellationError {
                // Cancelled by the user — no alert.
            } catch {
                await MainActor.run {
                    updateError = "Could not update \(update.name): \((error as? BruDownloadError)?.userMessage ?? error.localizedDescription)"
                }
            }
        }
        updateTasks[update.libraryAppID] = task
    }

    /// Download one update and swap it into the library record.
    /// Throws on download failure, cancellation, or an unreadable
    /// package — the old record and file are untouched on any
    /// throw (see BruLibraryStore.updateAppFile). The updated app
    /// lands UNSIGNED: it is ready to sign/install from its row
    /// through the normal Sign/Edit flow — never auto-signed,
    /// never auto-installed.
    private func updateOne(_ update: BruAppUpdates.AppUpdate) async throws {
        guard let url = update.sourceApp.downloadURL else { return }
        updatingIDs.insert(update.libraryAppID)
        defer {
            updatingIDs.remove(update.libraryAppID)
            updateProgress.removeValue(forKey: update.libraryAppID)
            updateTasks.removeValue(forKey: update.libraryAppID)
        }
        BruPaths.ensureDirectories()
        // Same downloader as Get (retry + Range resume + live
        // progress + Cancel), same destination folder, same file
        // name rule — a .tipa keeps its extension.
        let fileName = BruInstallablePackage.downloadFileName(for: url, bundleID: update.bundleID, version: update.availableVersion)
        let dest = try await BruDownloader.shared.download(from: url, fileName: fileName, directory: BruPaths.downloadsURL) { event in
            updateProgress[update.libraryAppID] = event
        }
        _ = try await state.library.updateAppFile(recordID: update.libraryAppID, fileURL: dest, sourceApp: update.sourceApp)
    }

    /// Update All: every currently-listed update, one by one in
    /// order, sequentially (parallel downloads would fight over
    /// the same downloader state and the same record). Apps that
    /// need payment are SKIPPED — Update All never opens a payment
    /// sheet mid-run; their rows keep their Pay button so the user
    /// can pay for them one by one. When it finishes, a plain
    /// alert reports the outcome: how many updated, which failed
    /// (with the reason), which need payment. A cancellation stops
    /// the run and says so; apps already updated stay updated.
    private func startUpdateAll() {
        guard !updateAllRunning else { return }
        updateAllRunning = true
        let task = Task {
            let pending = updates
            let purchased = Set(state.purchases.purchases.map { $0.bundleID })
            var updated = 0
            var failed: [(name: String, reason: String)] = []
            var skippedPayment = 0
            var cancelled = false
            for update in pending {
                // The list changes as updates land (an updated app
                // drops off) — skip anything whose record is gone
                // or that is already being updated from its row.
                guard state.library.app(id: update.libraryAppID) != nil,
                      !updatingIDs.contains(update.libraryAppID) else { continue }
                if BruAppUpdates.needsPayment(for: update.sourceApp, purchasedBundleIDs: purchased) {
                    skippedPayment += 1
                    continue
                }
                do {
                    try await updateOne(update)
                    updated += 1
                } catch is CancellationError {
                    cancelled = true
                    break
                } catch {
                    failed.append((name: update.name, reason: (error as? BruDownloadError)?.userMessage ?? error.localizedDescription))
                }
            }
            await MainActor.run {
                updateAllRunning = false
                updateAllTask = nil
                updateAllSummary = BruAppUpdates.summary(updated: updated, failed: failed, skippedPayment: skippedPayment, cancelled: cancelled)
            }
        }
        updateAllTask = task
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

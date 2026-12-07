// BrewSourceDetailView.swift
//
// BrewStore — detail page for one source (v1.0.5): its apps and
// tweaks, with search, Refresh, enable/disable, and Delete.
// Get / Download reuse the exact patterns TodayView and
// TweaksView already use — BruDownloader.shared + the library /
// tweak store — no new download path is invented here.

import SwiftUI

struct BrewSourceDetailView: View {
    @EnvironmentObject private var state: BrewStoreState
    @EnvironmentObject private var signingCoordinator: SigningCoordinator
    @Environment(\.dismiss) private var dismiss

    let sourceID: String

    @State private var searchText = ""
    @State private var detailApp: BruApp?
    @State private var detailTweak: BruTweak?
    @State private var showingDeleteConfirm = false
    @State private var downloadingIDs: Set<String> = []
    /// Live progress per download, by app/tweak id.
    @State private var downloadProgress: [String: BruDownloadProgress] = [:]
    /// Running download tasks, by app/tweak id, so Cancel can stop them.
    @State private var downloadTasks: [String: Task<Void, Never>] = [:]
    @State private var downloadError: String?

    /// Live lookup (v1.1.0): the toggle, refresh and delete all
    /// act on the store through `state`, and the page re-reads
    /// the source from the store on every render — so it follows
    /// the source as it changes, because BrewStoreState forwards
    /// the source store's objectWillChange. Before v1.1.0 this
    /// read the store live but the page never re-rendered on a
    /// change made elsewhere.
    private var source: BruSource? {
        state.sources.source(id: sourceID)
    }

    private var filteredApps: [BruApp] {
        guard let source else { return [] }
        return filterApps(source.apps)
    }

    private var filteredTweaks: [BruTweak] {
        guard let source else { return [] }
        return filterTweaks(source.tweaks)
    }

    private func filterApps(_ apps: [BruApp]) -> [BruApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return apps }
        let lower = query.lowercased()
        return apps.filter {
            $0.name.lowercased().contains(lower)
                || $0.developerName.lowercased().contains(lower)
                || $0.category.lowercased().contains(lower)
        }
    }

    private func filterTweaks(_ tweaks: [BruTweak]) -> [BruTweak] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return tweaks }
        let lower = query.lowercased()
        return tweaks.filter {
            $0.name.lowercased().contains(lower)
                || $0.description.lowercased().contains(lower)
                || $0.category.lowercased().contains(lower)
        }
    }

    var body: some View {
        Group {
            if let source {
                detailList(source)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "globe")
                        .font(.largeTitle)
                        .foregroundColor(BrewStore.orange)
                    Text("This source was removed.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(source?.name ?? "Source")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search this source")
        .toolbar {
            if source != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await state.sources.refreshSource(id: sourceID) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button(role: .destructive) {
                        showingDeleteConfirm = true
                    } label: {
                        Label("Delete Source", systemImage: "trash")
                    }
                }
            }
        }
        .sheet(item: $detailApp) { app in
            BruAppDetailView(app: app)
        }
        .sheet(item: $detailTweak) { tweak in
            BruTweakDetailView(tweak: tweak)
        }
        .alert("Delete source?", isPresented: $showingDeleteConfirm) {
            Button("Delete", role: .destructive) {
                state.sources.removeSource(id: sourceID)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes \(source?.name ?? "the source") and its apps and tweaks from BrewStore.")
        }
        // v1.1.0: real binding — nils downloadError on any
        // dismissal; `.constant` left it set if the view went
        // away while the alert was up, re-showing it.
        .alert("Could not download", isPresented: Binding(
            get: { downloadError != nil },
            set: { if !$0 { downloadError = nil } }
        )) {
            Button("OK", role: .cancel) { downloadError = nil }
        } message: {
            Text(downloadError ?? "")
        }
    }

    // MARK: - List

    private func detailList(_ source: BruSource) -> some View {
        List {
            Section {
                HStack(spacing: 12) {
                    BruAppIconView(remoteIconURL: source.iconURL, name: source.name, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(source.name).font(.headline).lineLimit(1)
                            Text(source.format.rawValue)
                                .font(.caption2).bold()
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(BrewStore.orange.opacity(0.15))
                                .foregroundColor(BrewStore.orange)
                                .cornerRadius(6)
                        }
                        Text(source.urlString)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        if !source.subtitle.isEmpty {
                            Text(source.subtitle)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                if source.isHTTP {
                    Text("HTTP — not encrypted. Anyone on the same network can see what you download from this source.")
                        .font(.subheadline)
                        .foregroundColor(.orange)
                }
                if let last = source.lastRefresh {
                    HStack {
                        Text("Last updated")
                        Spacer()
                        Text(last.formatted(date: .abbreviated, time: .shortened))
                            .foregroundColor(.secondary)
                    }
                    .font(.subheadline)
                }
                if let error = source.errorMessage, !error.isEmpty {
                    Text(error)
                        .font(.subheadline)
                        .foregroundColor(.red)
                }
                if state.sources.refreshingIDs.contains(source.id) {
                    HStack {
                        ProgressView()
                        Text("Refreshing…")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
                Toggle("Enabled", isOn: Binding(
                    get: { source.isEnabled },
                    set: { state.sources.setEnabled(id: source.id, isEnabled: $0) }
                ))
                // v1.0.9: same first-tap swallow as the Sources row —
                // a Toggle in a List row needs the borderless style.
                .buttonStyle(.borderless)
            }
            if filteredApps.isEmpty && filteredTweaks.isEmpty {
                Section {
                    Text(searchText.isEmpty
                         ? "No apps or tweaks in this source yet. Tap Refresh to fetch it again."
                         : "No apps or tweaks match that search.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } else {
                if !filteredApps.isEmpty {
                    Section(header: Text("Apps (\(filteredApps.count))")) {
                        ForEach(filteredApps) { app in
                            appRow(app)
                        }
                    }
                }
                if !filteredTweaks.isEmpty {
                    Section(header: Text("Tweaks (\(filteredTweaks.count))")) {
                        ForEach(filteredTweaks) { tweak in
                            repoTweakRow(tweak)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await state.sources.refreshSource(id: sourceID)
        }
    }

    // MARK: - App rows (TodayView pattern)

    private func appRow(_ app: BruApp) -> some View {
        HStack(spacing: 12) {
            Button { detailApp = app } label: {
                HStack(spacing: 12) {
                    BruAppIconView(remoteIconURL: app.iconURL, name: app.name, size: 60)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).font(.headline).lineLimit(1)
                        Text(app.developerName).font(.subheadline).foregroundColor(.secondary).lineLimit(1)
                        if !app.version.isEmpty {
                            Text("Version \(app.version)").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            getButton(for: app)
        }
        .padding(.vertical, 4)
    }

    private func libraryApp(for app: BruApp) -> BruLibraryApp? {
        state.library.apps.first { $0.bundleID == app.bundleID }
    }

    @ViewBuilder
    private func getButton(for app: BruApp) -> some View {
        if downloadingIDs.contains(app.id) {
            downloadProgressView(for: app.id)
        } else if let existing = libraryApp(for: app) {
            if existing.isSigned {
                Text("Signed")
                    .font(.subheadline).bold()
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Color.green.opacity(0.15))
                    .foregroundColor(.green)
                    .cornerRadius(16)
            } else {
                Button("Sign") {
                    signingCoordinator.presentSigning(for: existing.fileURL)
                }
                .font(.subheadline).bold()
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(BrewStore.orange)
                .foregroundColor(.white)
                .cornerRadius(16)
            }
        } else {
            // v1.0.6: one shared Get / Pay button — paid apps show
            // the price (or "Pay") and open the payment sheet;
            // free or already-purchased apps show Get.
            BruGetPayButton(app: app,
                            isPurchased: state.purchases.isPurchased(bundleID: app.bundleID)) {
                let task = Task { await download(app) }
                downloadTasks[app.id] = task
            }
        }
    }

    /// Real progress + Cancel while a row download runs. The task
    /// is stored so Cancel can stop it cleanly; the partial file is
    /// kept for a later resume. (Same as TodayView.)
    private func downloadProgressView(for id: String) -> some View {
        HStack(spacing: 8) {
            if let progress = downloadProgress[id] {
                switch progress {
                case .progress(let downloaded, let total):
                    if let fraction = BruDownloader.progressFraction(downloaded: downloaded, total: total) {
                        ProgressView(value: fraction).frame(width: 44)
                    } else {
                        ProgressView().frame(width: 44)
                    }
                    Text(BruDownloader.progressText(downloaded: downloaded, total: total))
                        .font(.caption).foregroundColor(.secondary)
                case .retrying(_, let message):
                    ProgressView()
                    Text(message).font(.caption).foregroundColor(.secondary)
                }
            } else {
                ProgressView()
                Text("Starting…").font(.caption).foregroundColor(.secondary)
            }
            Button("Cancel") { downloadTasks[id]?.cancel() }
                .font(.caption).bold()
        }
    }

    /// Same download as TodayView: BruDownloader.shared into
    /// Downloads, then library.importIPA.
    private func download(_ app: BruApp) async {
        guard let url = app.downloadURL else { return }
        downloadingIDs.insert(app.id)
        defer {
            downloadingIDs.remove(app.id)
            downloadProgress.removeValue(forKey: app.id)
            downloadTasks.removeValue(forKey: app.id)
        }
        do {
            BruPaths.ensureDirectories()
            // v1.1.2: the name decision lives in BruInstallablePackage —
            // a .tipa URL keeps its .tipa name, anything else gets the
            // "<bundleID>-<version>.ipa" default.
            let fileName = BruInstallablePackage.downloadFileName(for: url, bundleID: app.bundleID, version: app.version)
            let dest = try await BruDownloader.shared.download(
                from: url, fileName: fileName, directory: BruPaths.downloadsURL
            ) { event in
                downloadProgress[app.id] = event
            }
            _ = try await state.library.importIPA(fileURL: dest, sourceName: app.sourceName)
        } catch {
            // Cancelled by the user: back to Get, no alert — the
            // partial file is kept for a later resume.
            if error is CancellationError { return }
            downloadError = (error as? BruDownloadError)?.userMessage
                ?? "Download failed. Check your connection and tap Retry."
        }
    }

    // MARK: - Tweak rows (TweaksView pattern)

    private func repoTweakRow(_ tweak: BruTweak) -> some View {
        HStack(spacing: 12) {
            Button { detailTweak = tweak } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(tweak.name).font(.headline).lineLimit(1)
                        Text(tweak.tweakType.badge)
                            .font(.caption2).bold()
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(BrewStore.orange.opacity(0.15))
                            .foregroundColor(BrewStore.orange)
                            .cornerRadius(6)
                    }
                    if !tweak.version.isEmpty {
                        Text(tweak.version).font(.caption).foregroundColor(.secondary)
                    }
                    if !tweak.description.isEmpty {
                        Text(tweak.description).font(.caption).foregroundColor(.secondary).lineLimit(2)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            if tweak.isLocal {
                Text("Downloaded")
                    .font(.caption).bold()
                    .foregroundColor(.green)
            } else if tweak.downloadURL == nil {
                Text("No download")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if downloadingIDs.contains(tweak.id) {
                downloadProgressView(for: tweak.id)
            } else {
                Button("Download") {
                    let task = Task { await downloadRepoTweak(tweak) }
                    downloadTasks[tweak.id] = task
                }
                .font(.subheadline).bold()
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(BrewStore.gradient)
                .foregroundColor(.white)
                .cornerRadius(14)
            }
        }
        .padding(.vertical, 4)
    }

    /// Same download as TweaksView: BruDownloader.shared into
    /// Tweaks/<id>/, then tweaks.addLocalTweak.
    private func downloadRepoTweak(_ tweak: BruTweak) async {
        guard let url = tweak.downloadURL else { return }
        downloadingIDs.insert(tweak.id)
        defer {
            downloadingIDs.remove(tweak.id)
            downloadProgress.removeValue(forKey: tweak.id)
            downloadTasks.removeValue(forKey: tweak.id)
        }
        do {
            BruPaths.ensureDirectories()
            let dir = BruPaths.tweaksURL.appendingPathComponent(tweak.id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileName = url.lastPathComponent.isEmpty ? tweak.id : url.lastPathComponent
            let dest = try await BruDownloader.shared.download(
                from: url, fileName: fileName, directory: dir
            ) { event in
                downloadProgress[tweak.id] = event
            }
            // Register the downloaded file with the tweak store so it
            // shows as a local tweak.
            try await state.tweaks.addLocalTweak(fileURL: dest)
            // v1.0.11: addLocalTweak COPIES dest into its own
            // Tweaks/<uuid>/ folder — the downloaded file left
            // behind in Tweaks/<repo-tweak-id>/ was a second full
            // copy of every downloaded tweak, kept forever (same
            // orphan as the TweaksView path). Remove it and the
            // empty folder now that the store owns its copy.
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.removeItem(at: dir)
        } catch {
            // Cancelled by the user: back to Download, no alert —
            // the partial file is kept for a later resume.
            if error is CancellationError { return }
            downloadError = (error as? BruDownloadError)?.userMessage
                ?? "Download failed. Check your connection and tap Retry."
        }
    }
}

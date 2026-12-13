// TodayView.swift
//
// BrewStore — Today tab: featured apps, categories, and the full
// catalogue from every enabled source, with a Get button that
// downloads the .ipa and adds it to the Apps library.

import SwiftUI

struct TodayView: View {
    @EnvironmentObject private var state: BrewStoreState
    @EnvironmentObject private var signingCoordinator: SigningCoordinator

    @State private var searchText = ""
    @State private var selectedCategory = "All"
    @State private var detailApp: BruApp?
    @State private var downloadingIDs: Set<String> = []
    /// Live progress per download, by app id.
    @State private var downloadProgress: [String: BruDownloadProgress] = [:]
    /// Running download tasks, by app id, so Cancel can stop them.
    @State private var downloadTasks: [String: Task<Void, Never>] = [:]
    @State private var downloadError: String?

    /// Enabled sources only: the store's cached catalogue
    /// (v1.3.2 build 36) already filters on isEnabled, dedupes,
    /// and precomputes search text + categories, rebuilding
    /// once per sources change. Before this, `allApps` re-ran
    /// the flatMap + dedupe on every access — this body reached
    /// it ~4 times per render — and every refresh publish
    /// during a 70-source launch refresh re-rendered Today
    /// through all of it. The body now reads the catalogue
    /// ONCE and passes the derived lists down.
    private func filteredApps(from catalogue: BruCatalogue) -> [BruApp] {
        var apps = catalogue.apps
        if selectedCategory != "All" {
            apps = apps.filter { $0.category == selectedCategory }
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            // Precomputed lowercase search text, parallel to
            // catalogue.apps — no per-keystroke lowercasing of
            // every app's name/developer/category. The category
            // filter above may already have narrowed `apps`, so
            // filter by index against the full catalogue.
            let lower = query.lowercased()
            let category = selectedCategory
            apps = catalogue.apps.indices.compactMap { index in
                let app = catalogue.apps[index]
                if category != "All" && app.category != category { return nil }
                return catalogue.searchText[index].contains(lower) ? app : nil
            }
        }
        return apps
    }

    var body: some View {
        let catalogue = state.sources.catalogue
        let filtered = filteredApps(from: catalogue)
        return NavigationStack {
            Group {
                if catalogue.apps.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            if searchText.isEmpty && selectedCategory == "All" {
                                featuredSection(apps: Array(filtered.prefix(3)))
                            }
                            categoryChips(categories: catalogue.categories)
                            appList(apps: filtered)
                        }
                        .padding(.vertical)
                    }
                }
            }
            .navigationTitle("Today")
            .toolbar {
                // v1.3.2 build 36: the refresh spinning wheel —
                // visible while sources refresh (launch,
                // foreground, or manual), gone when done.
                // Driven by the store's real refresh activity,
                // never a timer. Non-blocking: the list stays
                // fully interactive under it.
                if state.sources.isRefreshing {
                    ToolbarItem(placement: .topBarTrailing) {
                        ProgressView()
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search apps")
            .sheet(item: $detailApp) { app in
                BruAppDetailView(app: app)
            }
            // v1.1.0: real binding — nils downloadError on any
            // dismissal; `.constant` left it set if the view
            // went away while the alert was up, re-showing it.
            .alert("Could not download", isPresented: Binding(
                get: { downloadError != nil },
                set: { if !$0 { downloadError = nil } }
            )) {
                Button("OK", role: .cancel) { downloadError = nil }
            } message: {
                Text(downloadError ?? "")
            }
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "star.fill")
                .font(.largeTitle)
                .foregroundColor(BrewStore.orange)
            Text("No sources yet")
                .font(.title3).bold()
            Text("Add a source in the Sources tab to see apps here. Open the Sources tab, tap +, and paste a repo URL.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Featured

    private func featuredSection(apps: [BruApp]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Featured")
                .font(.title2).bold()
                .padding(.horizontal)
            ForEach(apps) { app in
                Button { detailApp = app } label: {
                    featuredCard(app)
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
            }
        }
    }

    private func featuredCard(_ app: BruApp) -> some View {
        HStack(spacing: 14) {
            BruAppIconView(remoteIconURL: app.iconURL, name: app.name, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name)
                    .font(.headline)
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(app.subtitle.isEmpty ? app.developerName : app.subtitle)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(2)
                if !app.version.isEmpty {
                    Text("Version \(app.version)")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.75))
                }
            }
            Spacer()
        }
        .padding()
        .background(BrewStore.gradient)
        .cornerRadius(20)
    }

    // MARK: - Categories

    private func categoryChips(categories: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories, id: \.self) { category in
                    Button { selectedCategory = category } label: {
                        Text(category)
                            .font(.subheadline).bold(selectedCategory == category)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(selectedCategory == category ? BrewStore.orange : Color.secondary.opacity(0.15))
                            .foregroundColor(selectedCategory == category ? .white : .primary)
                            .cornerRadius(16)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: - App list

    private func appList(apps: [BruApp]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if apps.isEmpty {
                Text("No apps match that search.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.horizontal)
            } else {
                ForEach(apps) { app in
                    appRow(app)
                    Divider().padding(.leading, 92)
                }
            }
        }
    }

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
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: - Get / library state

    private func libraryApp(for app: BruApp) -> BruLibraryApp? {
        state.library.apps.first { $0.bundleID == app.bundleID }
    }

    @ViewBuilder
    private func getButton(for app: BruApp) -> some View {
        if downloadingIDs.contains(app.id) {
            downloadProgressView(for: app)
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
    /// kept for a later resume.
    private func downloadProgressView(for app: BruApp) -> some View {
        HStack(spacing: 8) {
            if let progress = downloadProgress[app.id] {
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
            Button("Cancel") { downloadTasks[app.id]?.cancel() }
                .font(.caption).bold()
        }
    }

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
}

// MARK: - App detail sheet

struct BruAppDetailView: View {
    @EnvironmentObject private var state: BrewStoreState
    @EnvironmentObject private var signingCoordinator: SigningCoordinator
    @Environment(\.dismiss) private var dismiss

    let app: BruApp

    @State private var isDownloading = false
    @State private var downloadProgress: BruDownloadProgress?
    /// Running download task, so Cancel can stop it.
    @State private var downloadTask: Task<Void, Never>?
    @State private var downloadError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    // v1.1.1 — section order: header → Description →
                    // Screenshots → About (versionDescription) → info
                    // rows → Get. Description comes first because it
                    // is the app's own words about what it does; the
                    // gallery follows as visual proof; About stays
                    // the per-version changelog, unchanged below it.
                    if !app.description.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Description").font(.headline)
                            Text(app.description).font(.subheadline).foregroundColor(.secondary)
                        }
                    }
                    if !app.screenshots.isEmpty {
                        screenshotsGallery
                    }
                    if !app.versionDescription.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("About").font(.headline)
                            Text(app.versionDescription).font(.subheadline).foregroundColor(.secondary)
                        }
                    }
                    infoRows
                    getButton
                }
                .padding()
            }
            .navigationTitle(app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            // v1.1.0: real binding — nils downloadError on any
            // dismissal (see the Today-tab alert above).
            .alert("Could not download", isPresented: Binding(
                get: { downloadError != nil },
                set: { if !$0 { downloadError = nil } }
            )) {
                Button("OK", role: .cancel) { downloadError = nil }
            } message: {
                Text(downloadError ?? "")
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            BruAppIconView(remoteIconURL: app.iconURL, name: app.name, size: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.title3).bold().lineLimit(2)
                Text(app.developerName).font(.subheadline).foregroundColor(.secondary)
                if !app.version.isEmpty {
                    Text("Version \(app.version)").font(.caption).foregroundColor(.secondary)
                }
            }
            Spacer()
        }
    }

    // v1.1.1 — screenshot gallery. Shown only when the app has
    // ≥1 screenshot URL (the body gates on `!app.screenshots.isEmpty`);
    // the old "Screenshots: N" info row is gone — the count is now
    // visible as the gallery itself. Caching: AsyncImage loads
    // through URLSession.shared, whose shared URLCache caches the
    // responses in memory and on disk, so no second cache is
    // invented here. The icon disk cache (BruIconCache, Cache/Icons/)
    // is deliberately NOT reused: it is a UIImage loader keyed for
    // square icons, and routing screenshots through it would store
    // the same URLs a second time under icon filenames.
    private var screenshotsGallery: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Screenshots").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    // Enumerated by index, not `id: \.self`: a repo
                    // may list the same screenshot URL twice, and
                    // duplicate ForEach ids drop the second cell.
                    ForEach(Array(app.screenshots.enumerated()), id: \.offset) { _, url in
                        BruScreenshotView(url: url)
                    }
                }
            }
        }
    }

    private var infoRows: some View {
        VStack(spacing: 0) {
            infoRow("Category", app.category.isEmpty ? "—" : app.category)
            infoRow("Source", app.sourceName.isEmpty ? "—" : app.sourceName)
            infoRow("Size", app.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
            infoRow("Minimum iOS", app.minimumOSVersion.isEmpty ? "—" : app.minimumOSVersion)
            infoRow("Bundle ID", app.bundleID.isEmpty ? "—" : app.bundleID)
        }
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(12)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundColor(.secondary)
            Spacer()
            Text(value).lineLimit(1)
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var getButton: some View {
        if let existing = state.library.apps.first(where: { $0.bundleID == app.bundleID }) {
            if existing.isSigned {
                Label("In your library — signed", systemImage: "checkmark.seal.fill")
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color.green.opacity(0.15))
                    .foregroundColor(.green)
                    .cornerRadius(12)
            } else {
                Button {
                    dismiss()
                    signingCoordinator.presentSigning(for: existing.fileURL)
                } label: {
                    Label("Sign this app", systemImage: "signature")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(BrewStore.orange)
            }
        } else if isDownloading {
            HStack(spacing: 10) {
                downloadProgressLabel
                Button("Cancel") { downloadTask?.cancel() }
                    .font(.subheadline).bold()
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(BrewStore.orange.opacity(0.12))
            .cornerRadius(12)
        } else {
            // v1.0.6: shared Get / Pay button (prominent style) —
            // same behaviour as the row: paid shows the price (or
            // "Pay") + payment sheet, free/purchased shows Get.
            BruGetPayButton(app: app,
                            isPurchased: state.purchases.isPurchased(bundleID: app.bundleID),
                            prominent: true) {
                let task = Task { await download() }
                downloadTask = task
            }
        }
    }

    @ViewBuilder
    private var downloadProgressLabel: some View {
        if let progress = downloadProgress {
            switch progress {
            case .progress(let downloaded, let total):
                if let fraction = BruDownloader.progressFraction(downloaded: downloaded, total: total) {
                    ProgressView(value: fraction)
                } else {
                    ProgressView()
                }
                Text(BruDownloader.progressText(downloaded: downloaded, total: total))
                    .font(.subheadline).foregroundColor(.secondary)
            case .retrying(_, let message):
                ProgressView()
                Text(message).font(.subheadline).foregroundColor(.secondary)
            }
        } else {
            ProgressView()
            Text("Starting…").font(.subheadline).foregroundColor(.secondary)
        }
    }

    private func download() async {
        guard let url = app.downloadURL else { return }
        isDownloading = true
        defer { isDownloading = false; downloadProgress = nil; downloadTask = nil }
        do {
            BruPaths.ensureDirectories()
            // v1.1.2: the name decision lives in BruInstallablePackage —
            // a .tipa URL keeps its .tipa name, anything else gets the
            // "<bundleID>-<version>.ipa" default.
            let fileName = BruInstallablePackage.downloadFileName(for: url, bundleID: app.bundleID, version: app.version)
            let dest = try await BruDownloader.shared.download(
                from: url, fileName: fileName, directory: BruPaths.downloadsURL
            ) { event in
                downloadProgress = event
            }
            _ = try await state.library.importIPA(fileURL: dest, sourceName: app.sourceName)
            dismiss()
        } catch {
            // Cancelled by the user: back to Get, no alert — the
            // partial file is kept for a later resume.
            if error is CancellationError { return }
            downloadError = (error as? BruDownloadError)?.userMessage
                ?? "Download failed. Check your connection and tap Retry."
        }
    }
}

// MARK: - Screenshot cell (v1.1.1)

/// One screenshot in the detail sheet's horizontal gallery.
/// AsyncImage with explicit phase handling: a loading tile while
/// fetching, the image at a fixed 320 pt height once it lands
/// (width follows the image's own aspect, so portrait and
/// landscape shots are never cropped), and — on failure — the same
/// tile with a photo icon instead of a blank hole, so one dead URL
/// never collapses the row or takes the other screenshots with it.
/// No crash path: every phase renders a view.
struct BruScreenshotView: View {
    let url: URL

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .frame(height: 320)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(12)
            case .failure:
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundColor(.secondary)
                    Text("Couldn't load")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(width: 180, height: 320)
                .background(Color.secondary.opacity(0.08))
                .cornerRadius(12)
            case .empty:
                ProgressView()
                    .frame(width: 180, height: 320)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(12)
            @unknown default:
                ProgressView()
                    .frame(width: 180, height: 320)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(12)
            }
        }
    }
}

// TweaksView.swift
//
// BrewStore — Tweaks tab.
//
// Tweaks only inject into apps you choose. Nothing is injected
// system-wide.

import SwiftUI
import UniformTypeIdentifiers

struct TweaksView: View {
    @EnvironmentObject private var state: BrewStoreState

    @State private var showingImporter = false
    @State private var detailTweak: BruTweak?
    @State private var downloadingIDs: Set<String> = []
    /// Live progress per download, by tweak id.
    @State private var downloadProgress: [String: BruDownloadProgress] = [:]
    /// Running download tasks, by tweak id, so Cancel can stop them.
    @State private var downloadTasks: [String: Task<Void, Never>] = [:]
    @State private var tweakError: String?

    private static var tweakTypes: [UTType] {
        var out: [UTType] = []
        for ext in BruUTTypeDeclarations.tweakPickerExtensions {
            // v1.0.8: UTType(filenameExtension:) returns nil for an
            // extension the system does not declare (deb and dylib
            // on stock iOS — see BruUTTypeDeclarations). The old
            // `if let` silently dropped those types, so .deb/.dylib
            // files were greyed out in this picker. Our Info.plist
            // declares them as imported types, so the lookup
            // resolves on device; if it ever still returns nil,
            // fall back to the declared imported type, and finally
            // to .data — a requested file type must never be
            // silently dropped from the picker again.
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

    private var repoTweaks: [BruTweak] {
        state.sources.allTweaks
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Tweaks only inject into apps you choose. Nothing is injected system-wide.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                if state.tweaks.tweaks.isEmpty {
                    Section {
                        Text("No tweaks yet. Add one with + or download one from a source below.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                } else {
                    ForEach(BruTweakType.allCases, id: \.self) { type in
                        let group = state.tweaks.tweaks.filter { $0.tweakType == type }
                        if !group.isEmpty {
                            Section(header: Text(type.badge)) {
                                ForEach(group) { tweak in
                                    tweakRow(tweak)
                                }
                                .onDelete { offsets in
                                    for index in offsets {
                                        state.tweaks.removeTweak(id: group[index].id)
                                    }
                                }
                            }
                        }
                    }
                }
                if !repoTweaks.isEmpty {
                    Section(header: Text("From Sources")) {
                        ForEach(repoTweaks) { tweak in
                            repoTweakRow(tweak)
                        }
                    }
                }
            }
            .navigationTitle("Tweaks")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingImporter = true } label: {
                        Label("Add Tweak", systemImage: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: Self.tweakTypes,
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else {
                    if case .failure(let error) = result { tweakError = error.localizedDescription }
                    return
                }
                // v1.0.7: stage the scoped file first (scope held
                // around the copy inside BrewScopedFile) — addLocalTweak
                // copies on a detached task, which does not hold this
                // scope. The staged file is in-sandbox.
                Task {
                    do {
                        let staged = try await BrewScopedFile.stage(url, into: FileManager.default.temporaryDirectory, prefix: "brew-pick")
                        defer { try? FileManager.default.removeItem(at: staged) }
                        try await state.tweaks.addLocalTweak(fileURL: staged)
                    } catch {
                        tweakError = error.localizedDescription
                    }
                }
            }
            .sheet(item: $detailTweak) { tweak in
                BruTweakDetailView(tweak: tweak)
            }
            // v1.1.0: real binding — nils tweakError on any
            // dismissal; `.constant` left it set if the view
            // went away while the alert was up, re-showing it.
            .alert("Tweak problem", isPresented: Binding(
                get: { tweakError != nil },
                set: { if !$0 { tweakError = nil } }
            )) {
                Button("OK", role: .cancel) { tweakError = nil }
            } message: {
                Text(tweakError ?? "")
            }
        }
    }

    // MARK: - Rows

    private func tweakRow(_ tweak: BruTweak) -> some View {
        Button { detailTweak = tweak } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(tweak.name).font(.headline).lineLimit(1)
                        typeBadge(tweak.tweakType)
                    }
                    HStack(spacing: 6) {
                        if !tweak.version.isEmpty {
                            Text(tweak.version).font(.caption).foregroundColor(.secondary)
                        }
                        if !tweak.sourceName.isEmpty {
                            Text(tweak.sourceName).font(.caption).foregroundColor(.secondary)
                        }
                        if let size = tweak.size {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Text(tweak.isLocal ? "On this iPhone" : "From source")
                        .font(.caption2)
                        .foregroundColor(tweak.isLocal ? .green : .secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { tweak.isEnabled },
                    set: { state.tweaks.setEnabled(id: tweak.id, isEnabled: $0) }
                ))
                .labelsHidden()
            }
        }
        .buttonStyle(.plain)
    }

    private func repoTweakRow(_ tweak: BruTweak) -> some View {
        HStack(spacing: 12) {
            Button { detailTweak = tweak } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(tweak.name).font(.headline).lineLimit(1)
                        typeBadge(tweak.tweakType)
                    }
                    if !tweak.sourceName.isEmpty {
                        Text(tweak.sourceName).font(.caption).foregroundColor(.secondary)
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
                tweakDownloadProgressView(for: tweak)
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
    }

    private func typeBadge(_ type: BruTweakType) -> some View {
        Text(type.badge)
            .font(.caption2).bold()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(BrewStore.orange.opacity(0.15))
            .foregroundColor(BrewStore.orange)
            .cornerRadius(6)
    }

    // MARK: - Repo download

    /// Real progress + Cancel while a row download runs. The task
    /// is stored so Cancel can stop it cleanly; the partial file is
    /// kept for a later resume.
    private func tweakDownloadProgressView(for tweak: BruTweak) -> some View {
        HStack(spacing: 8) {
            if let progress = downloadProgress[tweak.id] {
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
            Button("Cancel") { downloadTasks[tweak.id]?.cancel() }
                .font(.caption).bold()
        }
    }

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
            // copy of every downloaded tweak, kept forever (nothing
            // ever cleaned it). Remove the original now that the
            // store owns its copy, and the empty folder with it.
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.removeItem(at: dir)
        } catch {
            // Cancelled by the user: back to Download, no alert —
            // the partial file is kept for a later resume.
            if error is CancellationError { return }
            tweakError = (error as? BruDownloadError)?.userMessage
                ?? "Download failed. Check your connection and tap Retry."
        }
    }
}

// MARK: - Tweak detail sheet

struct BruTweakDetailView: View {
    @EnvironmentObject private var state: BrewStoreState
    @Environment(\.dismiss) private var dismiss

    let tweak: BruTweak

    @State private var isDownloading = false
    @State private var downloadProgress: BruDownloadProgress?
    /// Running download task, so Cancel can stop it.
    @State private var downloadTask: Task<Void, Never>?
    @State private var downloadError: String?
    /// v1.0.2: was a computed property doing contentsOfDirectory
    /// inside the body — now loaded once, off-main, in .task.
    @State private var containedFiles: [String] = []

    private func loadContainedFiles() async {
        guard tweak.isLocal, let localURL = tweak.localURL else { return }
        let dir = localURL.deletingLastPathComponent()
        let files = await Task.detached {
            (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        }.value
        containedFiles = files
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

    private func download(url: URL) async {
        isDownloading = true
        defer { isDownloading = false; downloadProgress = nil; downloadTask = nil }
        BruPaths.ensureDirectories()
        do {
            let dir = BruPaths.tweaksURL.appendingPathComponent(tweak.id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileName = url.lastPathComponent.isEmpty ? tweak.id : url.lastPathComponent
            let dest = try await BruDownloader.shared.download(
                from: url, fileName: fileName, directory: dir
            ) { event in
                downloadProgress = event
            }
            try await state.tweaks.addLocalTweak(fileURL: dest)
            dismiss()
        } catch {
            // Cancelled by the user: back to Download, no alert —
            // the partial file is kept for a later resume.
            if error is CancellationError { return }
            downloadError = (error as? BruDownloadError)?.userMessage
                ?? "Download failed. Check your connection and tap Retry."
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(tweak.name).font(.title3).bold()
                            Text(tweak.tweakType.badge)
                                .font(.caption2).bold()
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(BrewStore.orange.opacity(0.15))
                                .foregroundColor(BrewStore.orange)
                                .cornerRadius(6)
                        }
                        if !tweak.version.isEmpty {
                            Text("Version \(tweak.version)").font(.subheadline).foregroundColor(.secondary)
                        }
                        if !tweak.sourceName.isEmpty {
                            Text("From \(tweak.sourceName)").font(.subheadline).foregroundColor(.secondary)
                        }
                        if let size = tweak.size {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                .font(.subheadline).foregroundColor(.secondary)
                        }
                    }
                    if !tweak.description.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("About").font(.headline)
                            Text(tweak.description).font(.subheadline).foregroundColor(.secondary)
                        }
                    }
                    if tweak.isLocal {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Files on this iPhone").font(.headline)
                            if containedFiles.isEmpty {
                                Text("No files listed.")
                                    .font(.subheadline).foregroundColor(.secondary)
                            } else {
                                ForEach(containedFiles, id: \.self) { file in
                                    Label(file, systemImage: "doc.fill")
                                        .font(.subheadline)
                                }
                            }
                        }
                    }
                    if let url = tweak.downloadURL, !tweak.isLocal {
                        if isDownloading {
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
                            Button {
                                let task = Task { await download(url: url) }
                                downloadTask = task
                            } label: {
                                Label("Download", systemImage: "arrow.down.circle.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(BrewStore.orange)
                        }
                    }
                    if tweak.isLocal {
                        // v1.1.0: read the toggle state LIVE from
                        // the store, not from the `tweak` snapshot
                        // this sheet was opened with — the sheet's
                        // input never changes, so the captured value
                        // would stay stale after a flip until the
                        // sheet was reopened.
                        Toggle("Enabled", isOn: Binding(
                            get: { state.tweaks.tweaks.first(where: { $0.id == tweak.id })?.isEnabled ?? tweak.isEnabled },
                            set: { state.tweaks.setEnabled(id: tweak.id, isEnabled: $0) }
                        ))
                    }
                }
                .padding()
            }
            .navigationTitle("Tweak")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .task { await loadContainedFiles() }
            // v1.1.0: real binding — nils downloadError on any
            // dismissal (see the Tweaks-tab alert above).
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
}

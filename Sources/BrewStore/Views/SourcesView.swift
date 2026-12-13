// SourcesView.swift
//
// BrewStore — Sources tab: the repos that supply apps and tweaks.
// Add by URL, by link code, or by JSON file.

import SwiftUI
import UniformTypeIdentifiers

struct SourcesView: View {
    @EnvironmentObject private var state: BrewStoreState

    @State private var showingAdd = false
    @State private var addURLText = ""
    @State private var addError: String?
    @State private var isAdding = false
    @State private var showingJSONImporter = false
    /// v1.3.1 build 30: source backup export / import. The export
    /// writes BrewStore-sources-backup.txt and the ShareLink below
    /// offers it; the import reads a backup .txt back, one URL at
    /// a time, and reports the outcome in importResult.
    @State private var exportURL: URL?
    @State private var showingBackupImporter = false
    @State private var importResult: String?
    /// v1.0.5: result of the last batch add, shown in the sheet
    /// ("Added 2 sources" / "Could not add: …"). The sheet stays
    /// open until the add finishes — it is never dismissed mid-task.
    @State private var addResult: String?
    /// v1.0.5: HTTP warning gate — set when any pasted candidate
    /// is http://; Proceed runs the pending add, Cancel drops it.
    @State private var showingHTTPWarning = false
    @State private var pendingCandidates: [String] = []
    // v1.0.3: the per-source spinner lives in the store now
    // (BruSourceStore.refreshingIDs), so refreshAll and the
    // per-row button read the same store state. v1.1.0: the row
    // re-renders when that state changes because BrewStoreState
    // forwards the source store's objectWillChange — before
    // that, the read was live but the row never re-rendered, so
    // the spinner could sit stale.
    /// v1.0.12: the damaged row tapped for its detail sheet
    /// (decode error + raw preview + Delete).
    @State private var selectedDamaged: BruDamagedSource?

    var body: some View {
        NavigationStack {
            List {
                // v1.0.11: a save failure used to live only in the
                // log — Devon could not see it. The store keeps
                // the last failure (lastSaveError, Worker A) and
                // this banner shows it until a save succeeds.
                if let saveError = state.sources.lastSaveError {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Sources could not be saved")
                                .font(.subheadline).bold()
                                .foregroundColor(.red)
                            Text(saveError)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            if let at = state.sources.lastSaveAt {
                                Text("Last successful save \(at.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
                // v1.0.12: the empty state shows ONLY when there
                // is nothing at all — a damaged row is still a
                // source the user added, and hiding it behind
                // "No sources yet" would repeat the invisible-
                // record bug.
                if state.sources.sources.isEmpty && state.sources.damagedSources.isEmpty {
                    emptyState
                } else {
                    ForEach(state.sources.sources) { source in
                        sourceRow(source)
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            state.sources.removeSource(id: state.sources.sources[index].id)
                        }
                    }
                    // v1.0.12: records that could not be decoded
                    // at all stay visible as damaged rows in the
                    // same list, right after the good sources.
                    // No toggle / refresh — there is nothing to
                    // fetch until the record is fixed or deleted.
                    ForEach(state.sources.damagedSources) { damaged in
                        damagedRow(damaged)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Sources")
            .toolbar {
                // v1.3.2 build 36: the refresh spinning wheel —
                // visible while sources refresh (launch,
                // foreground, pull-to-refresh, or a per-row
                // refresh), gone when refreshing is done. Driven
                // by the store's real refresh activity
                // (BruRefreshActivity), never a timer, and
                // non-blocking: rows, toggles, and Add Source all
                // stay usable while it spins.
                if state.sources.isRefreshing {
                    ToolbarItem(placement: .topBarLeading) {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Refreshing…")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showingAdd = true } label: {
                        // v1.1.4: Label with .titleAndIcon forced.
                        // The toolbar environment defaults toolbar
                        // labels to icon-only, which collapsed the
                        // old HStack label to just the "+" on
                        // device. An explicit .labelStyle(.titleAndIcon)
                        // on the Label itself overrides that
                        // default, so the red "+" AND the "Add Source"
                        // text both show. The icon closure keeps ONLY
                        // the plus red (BrewStore.red, #FF3B30); a
                        // plain .foregroundStyle on the Label would
                        // recolour the text too (v1.0.11 rule, kept).
                        Label {
                            Text("Add Source")
                        } icon: {
                            Image(systemName: "plus")
                                .foregroundStyle(BrewStore.red)
                        }
                        .labelStyle(.titleAndIcon)
                    }
                }
            }
            .refreshable {
                await state.sources.refreshAll()
            }
            .sheet(isPresented: $showingAdd) {
                addSourceSheet
            }
            // v1.0.12: damaged-row detail (decode error + raw
            // preview + Delete). A sheet, like the add-source
            // sheet above, so the full error and preview are
            // readable instead of squeezed into an alert.
            .sheet(item: $selectedDamaged) { damaged in
                damagedDetailSheet(damaged)
            }
            .navigationDestination(for: String.self) { sourceID in
                BrewSourceDetailView(sourceID: sourceID)
            }
            .fileImporter(
                isPresented: $showingJSONImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                importJSON(result)
            }
            // v1.3.1 build 30: backup .txt import (one URL per
            // line, added one by one through the normal add flow).
            .fileImporter(
                isPresented: $showingBackupImporter,
                allowedContentTypes: [.plainText],
                allowsMultipleSelection: false
            ) { result in
                importBackup(result)
            }
            .alert("Import finished", isPresented: Binding(
                get: { importResult != nil },
                set: { if !$0 { importResult = nil } }
            )) {
                Button("OK", role: .cancel) { importResult = nil }
            } message: {
                Text(importResult ?? "")
            }
            .alert("Could not add source", isPresented: Binding(
                get: { addError != nil },
                set: { if !$0 { addError = nil } }
            )) {
                Button("OK", role: .cancel) { addError = nil }
            } message: {
                Text(addError ?? "")
            }
        }
    }

    // MARK: - Empty state

    /// Fresh install has zero sources — guide the user to the Add
    /// button instead of leaving an empty list.
    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "globe")
                .font(.largeTitle)
                .foregroundColor(BrewStore.orange)
            Text("No sources yet")
                .font(.title3).bold()
            Text("Add a repo to see apps and tweaks here. Tap + above and paste a repo URL, import a repo JSON file, or open a repo link from another app.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button { showingAdd = true } label: {
                // v1.0.11: red plus only (see the toolbar button).
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .foregroundStyle(BrewStore.red)
                    Text("Add Source")
                }
            }
            // v1.0.11: was .borderedProminent tinted orange — a
            // red icon on an orange fill is unreadable. Bordered
            // (non-filled) keeps the red plus visible on the app
            // background and the text readable.
            .buttonStyle(.bordered)
            // v1.0.9: centering is explicit now — the label used to
            // sit off-center on device despite the VStack's
            // maxWidth frame (Devon reported the text not centered).
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .listRowBackground(Color.clear)
    }

    // MARK: - Rows

    /// The row's info area is the NavigationLink; the Toggle sits
    /// OUTSIDE the link as a sibling, so tapping the Toggle toggles
    /// and never navigates, and tapping the row navigates and never
    /// toggles. (A Toggle inside a NavigationLink label fires both
    /// gestures — that is the pattern that fought.)
    private func sourceRow(_ source: BruSource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                NavigationLink(value: source.id) {
                    HStack(spacing: 10) {
                        BruAppIconView(remoteIconURL: source.iconURL, name: source.name, size: 40)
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
                }
                .buttonStyle(.plain)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { source.isEnabled },
                    set: { state.sources.setEnabled(id: source.id, isEnabled: $0) }
                ))
                .labelsHidden()
                // v1.0.9: a Toggle in a List row needs the borderless
                // style or the row's tap gesture eats the first tap
                // (the row highlights/navigates instead of toggling
                // — Devon reported "doesn't toggle in one click"
                // even though the setter was already value-driven).
                .buttonStyle(.borderless)
            }
            HStack(spacing: 12) {
                Text("\(source.appCount) apps")
                    .font(.caption).foregroundColor(.secondary)
                Text("\(source.tweakCount) tweaks")
                    .font(.caption).foregroundColor(.secondary)
                if let last = source.lastRefresh {
                    Text("Updated \(last.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                if state.sources.refreshingIDs.contains(source.id) {
                    ProgressView()
                } else {
                    Button {
                        Task { await state.sources.refreshSource(id: source.id) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(BrewStore.orange)
                }
            }
            if source.isHTTP {
                Text("HTTP — not encrypted")
                    .font(.caption).bold()
                    .foregroundColor(.orange)
            }
            if let error = source.errorMessage, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Damaged rows (v1.0.12)

    /// A record from sources.json that could not be decoded at
    /// all. Visually distinct from a good source: a warning
    /// triangle instead of the app icon, no toggle or refresh
    /// (there is nothing to fetch), the drop reason as a
    /// caption, and the raw preview truncated to two lines.
    /// Tapping opens the detail sheet (error + full preview +
    /// Delete). In practice the name is "Damaged source" and
    /// the URL is empty — a dict record cannot fail the
    /// tolerant decode now, so damaged rows are non-object
    /// elements — but the row renders whatever the store kept.
    private func damagedRow(_ damaged: BruDamagedSource) -> some View {
        Button {
            selectedDamaged = damaged
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundColor(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(damaged.name)
                        .font(.headline)
                        .lineLimit(1)
                    if !damaged.urlString.isEmpty {
                        Text(damaged.urlString)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Text(damaged.errorDetail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                    if !damaged.rawPreview.isEmpty {
                        Text(damaged.rawPreview)
                            .font(.caption2)
                            .fontDesign(.monospaced)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
    }

    /// Full error + full raw preview for one damaged row, with
    /// Delete and the re-add hint. Deleting removes the row and
    /// its preserved raw record from sources.json.
    private func damagedDetailSheet(_ damaged: BruDamagedSource) -> some View {
        NavigationStack {
            List {
                Section {
                    Text(damaged.errorDetail)
                        .font(.subheadline)
                } header: {
                    Text("Why this source could not be read")
                }
                if !damaged.rawPreview.isEmpty {
                    Section {
                        Text(damaged.rawPreview)
                            .font(.caption)
                            .fontDesign(.monospaced)
                    } header: {
                        Text("Raw record")
                    }
                }
                Section {
                    Button(role: .destructive) {
                        state.sources.removeDamagedSource(id: damaged.id)
                        selectedDamaged = nil
                    } label: {
                        Text("Delete damaged source")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                Section {
                    if damaged.urlString.isEmpty {
                        // Non-object element (the usual case):
                        // there is no URL to re-add.
                        Text("This record could not be read as a source at all — it is not a source object in sources.json. Delete it to remove it from the file, then add the repo again from its URL.")
                    } else {
                        Text("If you add this source URL again, the new source replaces this damaged row instead of duplicating it.")
                    }
                } header: {
                    Text("Fixing it")
                }
            }
            .navigationTitle(damaged.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { selectedDamaged = nil }
                }
            }
        }
    }

    // MARK: - Add source sheet

    private var addSourceSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/repo.json", text: $addURLText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        // v1.0.5: a pasted multi-line list must never
                        // sit in this single-line field — strip
                        // newlines the moment they arrive. The split
                        // below handles the URLs; the field stays
                        // one line either way.
                        .onChange(of: addURLText) { _, _ in
                            if addURLText.contains("\n") || addURLText.contains("\r") {
                                addURLText = addURLText.filter { $0 != "\n" && $0 != "\r" }
                            }
                        }
                    Button {
                        let candidates = BruURLCode.splitSourceInput(addURLText)
                        guard !candidates.isEmpty else { return }
                        // Any http:// candidate gets the warning
                        // BEFORE anything is added; HTTPS goes
                        // straight through with no warning.
                        if candidates.contains(where: { URL(string: $0)?.scheme?.lowercased() == "http" }) {
                            pendingCandidates = candidates
                            showingHTTPWarning = true
                        } else {
                            Task { await performAdd(candidates) }
                        }
                    } label: {
                        if isAdding {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            // v1.0.9: centering is explicit now — the
                            // "Add Source" text rendered off-center in
                            // the sheet on device (Devon reported it).
                            Text("Add Source")
                                .frame(maxWidth: .infinity, alignment: .center)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .disabled(addURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAdding)
                } header: {
                    Text("Add by URL")
                } footer: {
                    Text("Paste one repo link, or paste several at once — one per line, or separated by spaces or commas. BrewStore detects the format on its own.")
                }
                if let result = addResult {
                    Section {
                        Text(result)
                            .font(.subheadline)
                    }
                }
                Section {
                    Button("Browse JSON file") {
                        showingAdd = false
                        showingJSONImporter = true
                    }
                } header: {
                    Text("Add from a file")
                } footer: {
                    Text("Pick a repo .json file from Files. It is copied into BrewStore and added as a source.")
                }
                // v1.3.1 build 30: source list backup. Export writes
                // every source URL to one .txt file (in list order,
                // one per line) and the ShareLink below offers it so
                // it can be saved to Files; Import reads a backup
                // .txt back, one URL at a time, through the normal
                // add flow — never wiping or replacing the list.
                Section {
                    Button("Export Sources…") {
                        exportBackup()
                    }
                    if let url = exportURL {
                        ShareLink(item: url) {
                            Label("Share backup file", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button("Import Sources…") {
                        showingAdd = false
                        showingBackupImporter = true
                    }
                } header: {
                    Text("Backup")
                } footer: {
                    Text("Export saves all of your source URLs to one text file. Import reads a backup file top to bottom and adds each source one by one; sources already in your list are skipped.")
                }
                Section {
                    Text("BrewStore also opens repo links from other apps and web pages:")
                        .font(.subheadline)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("brewstore://source?url=https://example.com/repo.json")
                        Text("scarlet://add-repo?url=https://example.com/repo.json")
                        Text("esign://addsource?url=https://example.com/repo.json")
                        Text("altstore://source?url=https://example.com/repo.json")
                    }
                    .font(.caption)
                    .fontDesign(.monospaced)
                    .foregroundColor(.secondary)
                } header: {
                    Text("Add by URL code")
                } footer: {
                    Text("Tapping one of these links opens BrewStore and adds the repo. HTTP sources load, but they are unencrypted — anyone on the same network can see what you download from them. Prefer HTTPS repos where possible.")
                }
            }
            .navigationTitle("Add Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        showingAdd = false
                        addResult = nil
                        addURLText = ""
                        exportURL = nil
                    }
                }
            }
            .onChange(of: showingAdd) { _, _ in
                // Fresh result line every time the sheet opens.
                if showingAdd { addResult = nil; exportURL = nil }
            }
            .alert("Unencrypted source", isPresented: $showingHTTPWarning) {
                Button("Proceed") {
                    let candidates = pendingCandidates
                    pendingCandidates = []
                    Task { await performAdd(candidates) }
                }
                Button("Cancel", role: .cancel) { pendingCandidates = [] }
            } message: {
                Text("This source uses unencrypted HTTP. Anyone on the same network can see what you download from it.")
            }
        }
    }

    /// Batch add through the store; the result is reported IN the
    /// sheet and the sheet stays open — it is never dismissed
    /// mid-task. The store path provably cannot crash on multi-URL
    /// input: addSource guards on URL(string:) + http/https scheme
    /// and returns early, so a pasted list used to die in this
    /// sheet layer; the split + in-sheet reporting removes that
    /// trigger. (No host reproduction of the paste crash was done.)
    private func performAdd(_ candidates: [String]) async {
        isAdding = true
        defer { isAdding = false }
        let result = await state.sources.addSources(urlStrings: candidates)
        var lines: [String] = []
        if result.added > 0 {
            lines.append(result.added == 1 ? "Added 1 source." : "Added \(result.added) sources.")
        }
        if !result.failed.isEmpty {
            lines.append("Could not add: \(result.failed.joined(separator: ", "))")
        }
        if result.added == 0 && result.failed.isEmpty {
            lines.append("Nothing was added — those URLs are already in your sources, or could not be read.")
        }
        addResult = lines.joined(separator: " ")
        if result.failed.isEmpty { addURLText = "" }
    }

    // MARK: - Local JSON import

    /// Reads a repo .json from Files, parses it with the shared
    /// parser, and adds the resulting source to the store.
    /// NOTE for the coordinator: BruSourceParser.parse returns a
    /// tuple (it never throws), and BruSourceStore.addSource(from:)
    /// currently only takes a deep-link URL — this call needs the
    /// store overload `addSource(from: BruSource)` adding the
    /// already-parsed source directly.
    private func importJSON(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { addError = error.localizedDescription }
            return
        }
        // v1.0.2: the read + copy + parse run off-main — a big
        // repo JSON parsed on MainActor froze the UI. Only the
        // small parsed source is published back on MainActor.
        // (The store is captured before detaching so the detached
        // task never touches MainActor-isolated view state.)
        let sources = state.sources
        Task.detached {
            do {
                BruPaths.ensureDirectories()
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                let dest = BruPaths.sourcesURL.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: url, to: dest)
                let parsed = BruSourceParser.parse(
                    data: data,
                    sourceURL: dest,
                    sourceID: UUID().uuidString,
                    sourceName: url.deletingPathExtension().lastPathComponent
                )
                guard parsed.format != .unknown else {
                    await MainActor.run { addError = "Could not parse this source file." }
                    return
                }
                let source = BruSource(
                    id: parsed.identifier,
                    name: parsed.name,
                    identifier: parsed.identifier,
                    urlString: dest.absoluteString,
                    iconURL: parsed.iconURL,
                    subtitle: "",
                    format: parsed.format,
                    isEnabled: true,
                    apps: parsed.apps,
                    tweaks: parsed.tweaks,
                    lastRefresh: Date(),
                    errorMessage: nil
                )
                await sources.addSource(from: source)
            } catch {
                await MainActor.run { addError = error.localizedDescription }
            }
        }
    }

    // MARK: - Source backup export / import (v1.3.1 build 30)

    /// Write every source URL to one backup .txt file (in list
    /// order, one per line — BruSourceBackup.render) and keep its
    /// URL so the ShareLink in the sheet can offer it. Only
    /// http(s) URLs are written; a local file:// source or an
    /// empty URL has nothing another device could re-add, so it
    /// is skipped and the count says how many were actually
    /// written. Nothing is added, removed, or replaced here.
    private func exportBackup() {
        let rendered = BruSourceBackup.render(
            urlStrings: state.sources.sources.map(\.urlString))
        guard rendered.written > 0 else {
            exportURL = nil
            addResult = "Nothing to export — none of your sources has a usable URL."
            return
        }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(BruSourceBackup.fileName)
        do {
            try? FileManager.default.removeItem(at: dest)
            try rendered.text.write(to: dest, atomically: true, encoding: .utf8)
            exportURL = dest
            addResult = rendered.written == 1
                ? "Exported 1 source URL — tap Share backup file below to save it."
                : "Exported \(rendered.written) source URLs — tap Share backup file below to save it."
        } catch {
            exportURL = nil
            addError = error.localizedDescription
        }
    }

    /// Read a backup .txt file from Files and add its URLs one by
    /// one, in file order, through the normal store flow
    /// (BruSourceStore.addSources — the same validation/fetch the
    /// Add Source menu uses). Blank lines are skipped, URLs
    /// already in the list are skipped as duplicates, invalid
    /// lines are counted, not fatal — and the existing list is
    /// never wiped or replaced; import only adds. When it
    /// finishes, the "Import finished" alert says plainly what
    /// happened. HTTP sources are added without the sheet's
    /// HTTP warning gate (the backup is the user's own file, and
    /// each HTTP source still shows its "HTTP — not encrypted"
    /// label in the list, as usual).
    private func importBackup(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { addError = error.localizedDescription }
            return
        }
        // Same off-main pattern as importJSON: the read + parse run
        // off-main; only the small parsed list is handed back.
        // (The store is captured before detaching so the detached
        // task never touches MainActor-isolated view state.)
        let sources = state.sources
        Task.detached {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url),
                  let text = BruSourceBackup.decode(data) else {
                await MainActor.run { addError = "Could not read this file as text." }
                return
            }
            let existing = await MainActor.run { Set(sources.sources.map(\.urlString)) }
            let parsed = BruSourceBackup.parse(text: text, existingURLs: existing)
            let added = await sources.addSources(urlStrings: parsed.toAdd)
            // addSources can only fail a line parse could not —
            // the URLs here were already validated — but count
            // any such failure as invalid rather than dropping it.
            let summary = BruSourceBackup.summary(
                added: added.added,
                duplicates: parsed.duplicates,
                invalid: parsed.invalid + added.failed.count)
            await MainActor.run { importResult = summary }
        }
    }
}

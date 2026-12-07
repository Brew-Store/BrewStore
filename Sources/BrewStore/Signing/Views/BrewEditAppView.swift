// BruEditAppView.swift
//
// BrewStore — per-app edit sheet (Apps tab). Written for BrewStore
// v1.0.0 (not a copy; adapted in spirit from Feather's
// SigningPropertiesView / SigningTweaksView / SigningOptionsView /
// SigningPresetsMenu, rebuilt on BruLibraryApp + BruSigningOptions
// instead of Feather's Core Data Options).
//
// Edits one library app's signing options + selected tweaks. The
// sheet edits the OPTIONS (identity, injection, capabilities,
// entitlements, Info.plist, experiments) and the app's
// selectedTweakIDs / iconFileName — the library app's own
// name/version/bundleID stay the original values; the signed
// output uses the options. Save writes back through onSave; Sign
// saves first, then calls onSign with the updated app.
//
// Picked files (.png icon, .dylib/.deb injection files,
// .entitlements) are COPIED into Documents/BrewStore/Apps/ under
// the app's id, because a document-picker grant does not survive
// to sign time — the stored paths are the copies, never the
// security-scoped originals.

import SwiftUI
import UniformTypeIdentifiers

struct BruEditAppView: View {
    @Binding var app: BruLibraryApp
    var tweaks: [BruTweak]
    var onSave: (BruLibraryApp) -> Void
    var onSign: (BruLibraryApp) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var presetStore = BruPresetStore.shared

    @State private var options: BruSigningOptions
    @State private var selectedTweakIDs: [String]
    @State private var showingTweakPicker = false
    @State private var showingIconPicker = false
    @State private var showingInjectionPicker = false
    @State private var showingEntitlementsPicker = false
    @State private var newPresetName = ""
    @State private var selectedPresetID: String?
    @State private var newOverrideKey = ""
    @State private var newOverrideValue = ""
    @State private var newRemovalKey = ""
    @State private var newDisInjectPath = ""
    @State private var newRemoveFile = ""
    @State private var iconError: String?

    init(app: Binding<BruLibraryApp>, tweaks: [BruTweak], defaults: BruSigningOptions = .default, onSave: @escaping (BruLibraryApp) -> Void, onSign: @escaping (BruLibraryApp) -> Void) {
        self._app = app
        self.tweaks = tweaks
        self.onSave = onSave
        self.onSign = onSign
        // Seed from the app's own options (or the defaults), with
        // identity filled from the library app when blank.
        // v1.0.3: defaults is the live Settings defaults (callers
        // pass state.settings.defaultSigningOptions), not the
        // hard-coded .default — the old seeding pinned a fresh
        // app's PPQ/post-sign flags to .default on the
        // first Edit save, so later Settings changes never
        // reached that app.
        let seeded = BruSigningOptions.fromLibraryApp(app.wrappedValue, defaults: defaults)
        self._options = State(initialValue: seeded)
        self._selectedTweakIDs = State(initialValue: app.wrappedValue.selectedTweakIDs)
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Form {
                identitySection
                signingSection
                injectionSection
                capabilitiesSection
                appearanceSection
                entitlementsSection
                infoPlistSection
                experimentsSection
                presetsSection
                actionsSection
            }
            .navigationTitle("Edit App")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .sheet(isPresented: $showingTweakPicker) {
                BruTweakPickerView(
                    tweaks: tweaks,
                    selectedTweakIDs: $selectedTweakIDs
                )
            }
            .fileImporter(
                isPresented: $showingIconPicker,
                allowedContentTypes: [.png],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    importIcon(url)
                }
            }
            .fileImporter(
                isPresented: $showingInjectionPicker,
                allowedContentTypes: [Self.dylibType, Self.debType],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    importInjectionFile(url)
                }
            }
            .fileImporter(
                isPresented: $showingEntitlementsPicker,
                allowedContentTypes: [Self.entitlementsType, .propertyList],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    importEntitlementsFile(url)
                }
            }
        }
    }

    // MARK: - Identity

    private var identitySection: some View {
        Section("Identity") {
            TextField("App name", text: $options.appName)
            TextField("Version", text: $options.appVersion)
            TextField("Bundle ID", text: $options.appIdentifier)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack {
                Text("App icon")
                Spacer()
                if let iconFileName = app.iconFileName {
                    Text(iconFileName).font(.caption).foregroundColor(.secondary)
                }
                Button(app.iconFileName == nil ? "Choose .png" : "Replace") {
                    showingIconPicker = true
                }
            }
            if app.iconFileName != nil {
                Button("Remove custom icon", role: .destructive) {
                    removeStoredIcon()
                }
            }
            if let iconError {
                Text(iconError).font(.caption).foregroundColor(.red)
            }
            Text("Name, version and bundle ID are what the signed app is built as. The library entry keeps the original values.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Signing

    private var signingSection: some View {
        Section("Signing") {
            Picker("Signing option", selection: $options.signingOption) {
                ForEach(BruSigningOption.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            Text("Modify only: apply the edits below and re-pack without signing.")
                .font(.caption)
                .foregroundColor(.secondary)
            Picker("PPQ protection", selection: $options.ppqProtection) {
                ForEach(BruPPQProtection.allCases, id: \.self) { ppq in
                    Text(ppq.rawValue).tag(ppq)
                }
            }
            TextField("PPQ string", text: $options.ppqString)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Toggle("JIT-ready (adds get-task-allow)", isOn: $options.jitReady)
            Text("Signs the app debuggable so Enable JIT can attach. Needs a development provisioning profile — with a distribution profile, iOS may refuse the install.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Injection

    private var injectionSection: some View {
        Section("Injection") {
            // Selected tweaks
            HStack {
                Text("Tweaks")
                Spacer()
                Button {
                    showingTweakPicker = true
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
            if selectedTweaks.isEmpty {
                Text("No tweaks selected. Tweaks only inject into this app — never system-wide.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            ForEach(selectedTweaks) { tweak in
                HStack {
                    Text(tweak.tweakType.badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15))
                        .cornerRadius(4)
                    VStack(alignment: .leading) {
                        Text(tweak.name)
                        if !tweak.isEnabled {
                            Text("Disabled — will not inject").font(.caption).foregroundColor(.orange)
                        } else if !tweak.isLocal {
                            Text("Not downloaded yet — will not inject").font(.caption).foregroundColor(.orange)
                        }
                    }
                    Spacer()
                    Button(role: .destructive) {
                        selectedTweakIDs.removeAll { $0 == tweak.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                }
            }

            // Extra injection files — v1.1.9: one clean line. The
            // old long Add label crowded/truncated against the row
            // text on a narrow iPhone (Devon, 2026-12-06); the add
            // control is now the same compact "Add" button as the
            // Tweaks row above, lineLimit 1.
            // Picker behaviour unchanged (same fileImporter).
            HStack {
                Text("Extra injection files")
                    .lineLimit(1)
                Spacer()
                Button {
                    showingInjectionPicker = true
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .lineLimit(1)
            }
            if options.injectionFiles.isEmpty {
                Text("No extra files. Picked files are copied into BrewStore's Documents so they are still there at sign time.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            ForEach(options.injectionFiles, id: \.self) { path in
                HStack {
                    Text(URL(fileURLWithPath: path).lastPathComponent)
                        .font(.caption)
                    Spacer()
                    Button(role: .destructive) {
                        options.injectionFiles.removeAll { $0 == path }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                }
            }

            // Remove load paths
            Text("Remove load paths").font(.subheadline)
            ForEach(options.disInjectionFiles, id: \.self) { path in
                HStack {
                    Text(path).font(.caption)
                    Spacer()
                    Button(role: .destructive) {
                        options.disInjectionFiles.removeAll { $0 == path }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                TextField("Load path to remove, e.g. @rpath/Foo.dylib", text: $newDisInjectPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add") {
                    let value = newDisInjectPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty, !options.disInjectionFiles.contains(value) else { return }
                    options.disInjectionFiles.append(value)
                    newDisInjectPath = ""
                }
                .disabled(newDisInjectPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            // Remove files
            Text("Remove files").font(.subheadline)
            ForEach(options.removeFiles, id: \.self) { path in
                HStack {
                    Text(path).font(.caption)
                    Spacer()
                    Button(role: .destructive) {
                        options.removeFiles.removeAll { $0 == path }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                TextField("File inside the .app to remove, e.g. Watch/", text: $newRemoveFile)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add") {
                    let value = newRemoveFile.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty, !options.removeFiles.contains(value) else { return }
                    options.removeFiles.append(value)
                    newRemoveFile = ""
                }
                .disabled(newRemoveFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Picker("Inject path", selection: $options.injectPath) {
                ForEach(BruInjectPath.allCases, id: \.self) { path in
                    Text(path.rawValue).tag(path)
                }
            }
            Picker("Inject folder", selection: $options.injectFolder) {
                ForEach(BruInjectFolder.allCases, id: \.self) { folder in
                    Text(folder.rawValue).tag(folder)
                }
            }
            Toggle("Inject into extensions", isOn: $options.injectIntoExtensions)
            Text("When on, dylibs are also injected into the app's .appex executables under PlugIns/ and Extensions/.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Capabilities

    private var capabilitiesSection: some View {
        Section("Capabilities") {
            Toggle("File sharing", isOn: $options.fileSharing)
            Toggle("iTunes file sharing", isOn: $options.itunesFileSharing)
            Toggle("ProMotion", isOn: $options.proMotion)
            Toggle("Game Mode", isOn: $options.gameMode)
            Toggle("iPad fullscreen", isOn: $options.ipadFullscreen)
            Toggle("Remove URL scheme", isOn: $options.removeURLScheme)
            Toggle("Remove provisioning", isOn: $options.removeProvisioning)
            Toggle("Keychain isolation", isOn: $options.keychainIsolation)
            Toggle("Fix file picker", isOn: $options.fixFilePicker)
            Toggle("Block sandbox escape", isOn: $options.blockSandboxEscape)
            Toggle("Remove app groups", isOn: $options.removeAppGroups)
            Toggle("Change display-name language files", isOn: $options.changeLanguageFilesForCustomDisplayName)
            Text("Fix file picker injects the bundled FilePickerFix.dylib into the app; Block sandbox escape injects the bundled SandboxEscapeBlock.dylib into the app and its extensions. Both are applied at sign time and the sign log says what was injected.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Appearance & minimum iOS

    private var appearanceSection: some View {
        Section("Appearance & Minimum iOS") {
            Picker("Appearance", selection: $options.appAppearance) {
                ForEach(BruAppAppearance.allCases, id: \.self) { appearance in
                    Text(appearance.rawValue).tag(appearance)
                }
            }
            Picker("Minimum iOS", selection: $options.minimumAppRequirement) {
                ForEach(BruMinimumOS.allCases, id: \.self) { minimum in
                    Text(minimum.rawValue).tag(minimum)
                }
            }
        }
    }

    // MARK: - Entitlements

    private var entitlementsSection: some View {
        Section("Entitlements") {
            HStack {
                Text(options.appEntitlementsFile.isEmpty
                     ? "No entitlements file — the profile's entitlements are used."
                     : URL(fileURLWithPath: options.appEntitlementsFile).lastPathComponent)
                    .font(.subheadline)
                Spacer()
                Button(options.appEntitlementsFile.isEmpty ? "Choose file" : "Replace") {
                    showingEntitlementsPicker = true
                }
            }
            if !options.appEntitlementsFile.isEmpty {
                Button("Clear entitlements file", role: .destructive) {
                    options.appEntitlementsFile = ""
                }
                Text("The file is copied into BrewStore's Documents so it is still there at sign time.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - Info.plist

    private var infoPlistSection: some View {
        Section("Info.plist") {
            Text("Key overrides").font(.subheadline)
            ForEach(options.infoPlistOverrides.keys.sorted(), id: \.self) { key in
                HStack {
                    Text(key).font(.caption)
                    Spacer()
                    Text(options.infoPlistOverrides[key] ?? "")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button(role: .destructive) {
                        options.infoPlistOverrides.removeValue(forKey: key)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                TextField("Key", text: $newOverrideKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Value", text: $newOverrideValue)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add") {
                    let key = newOverrideKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty else { return }
                    options.infoPlistOverrides[key] = newOverrideValue
                    newOverrideKey = ""
                    newOverrideValue = ""
                }
                .disabled(newOverrideKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("Overrides are applied last, so they win over the managed changes above.")
                .font(.caption)
                .foregroundColor(.secondary)

            Text("Key removals").font(.subheadline)
            ForEach(options.infoPlistRemovals, id: \.self) { key in
                HStack {
                    Text(key).font(.caption)
                    Spacer()
                    Button(role: .destructive) {
                        options.infoPlistRemovals.removeAll { $0 == key }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                TextField("Key to remove", text: $newRemovalKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add") {
                    let key = newRemovalKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty, !options.infoPlistRemovals.contains(key) else { return }
                    options.infoPlistRemovals.append(key)
                    newRemovalKey = ""
                }
                .disabled(newRemovalKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    // MARK: - Experiments

    private var experimentsSection: some View {
        Section("Experiments") {
            Toggle("Support Liquid Glass", isOn: $options.supportLiquidGlass)
            Toggle("Disable Liquid Glass", isOn: $options.disableLiquidGlass)
                .disabled(options.supportLiquidGlass) // v1.0.8: Support wins when both are on (sequential assignment) — like Feather, grey the Disable toggle out instead of silently ignoring it
            Toggle("Support iPhone Duo", isOn: $options.supportIPhoneDuo)
            Toggle("Replace Substrate with ElleKit", isOn: $options.replaceSubstrateWithEllekit)
            Text("Support Liquid Glass sets the Info.plist flag and rewrites the app binary's SDK to 26.0. Support iPhone Duo raises the binary's SDK to 27.1 when it is lower. Replace Substrate with ElleKit swaps the app's CydiaSubstrate.framework for the bundled ElleKit (or adds ElleKit when tweaks link Substrate and the app has none) — the sign log names which tweaks were swapped.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Presets

    private var presetsSection: some View {
        Section("Presets") {
            HStack {
                TextField("Preset name", text: $newPresetName)
                Button("Save") {
                    let name = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    presetStore.savePreset(name: name, options: options)
                    newPresetName = ""
                }
                .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("Presets save everything except the identity (name, version, bundle ID, entitlements file) — one preset cannot hand every app the same bundle ID.")
                .font(.caption)
                .foregroundColor(.secondary)
            if !presetStore.presets.isEmpty {
                Picker("Apply preset", selection: $selectedPresetID) {
                    Text("None").tag(nil as String?)
                    ForEach(presetStore.presets) { preset in
                        Text(preset.name).tag(Optional(preset.id))
                    }
                }
                .onChange(of: selectedPresetID) { _, id in
                    guard let id, let preset = presetStore.preset(id: id) else { return }
                    applyPreset(preset)
                }
            }
        }
    }

    // MARK: - Actions

    private var actionsSection: some View {
        Section {
            Button {
                sign()
            } label: {
                Label("Sign", systemImage: "signature")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(BrewStore.red)
            Button {
                save()
            } label: {
                Text("Save")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Text("Sign saves these options first, then signs this app.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Helpers

    private var selectedTweaks: [BruTweak] {
        tweaks.filter { selectedTweakIDs.contains($0.id) }
    }

    /// The app with this sheet's edits applied (options, selected
    /// tweaks, icon file name). The library entry's own
    /// name/version/bundleID are left as the originals.
    private func updatedApp() -> BruLibraryApp {
        var updated = app
        updated.signingOptions = options
        updated.selectedTweakIDs = selectedTweakIDs
        return updated
    }

    private func save() {
        onSave(updatedApp())
        dismiss()
    }

    private func sign() {
        let updated = updatedApp()
        onSave(updated)
        onSign(updated)
        dismiss()
    }

    /// Apply a preset without clobbering identity the user already
    /// typed in this sheet: presets are saved identity-free, and
    /// the store fills identity from the library app — the sheet's
    /// current non-empty identity wins over both.
    private func applyPreset(_ preset: BruSigningPreset) {
        let currentName = options.appName
        let currentVersion = options.appVersion
        let currentIdentifier = options.appIdentifier
        options = presetStore.options(for: preset, app: app)
        if !currentName.isEmpty { options.appName = currentName }
        if !currentVersion.isEmpty { options.appVersion = currentVersion }
        if !currentIdentifier.isEmpty { options.appIdentifier = currentIdentifier }
    }

    // MARK: - Picked-file imports (copied into Documents/BrewStore/Apps/)

    private static var dylibType: UTType {
        UTType(tag: "dylib", tagClass: .filenameExtension, conformingTo: .data) ?? .data
    }

    private static var debType: UTType {
        UTType(tag: "deb", tagClass: .filenameExtension, conformingTo: .data) ?? .data
    }

    private static var entitlementsType: UTType {
        UTType(tag: "entitlements", tagClass: .filenameExtension, conformingTo: .data) ?? .data
    }

    /// Copy a security-scoped picked file into Documents/BrewStore/Apps/
    /// under the app's id. Returns the stored path, or nil on failure.
    private func copyPickedFile(_ url: URL, named name: String) -> String? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        BruPaths.ensureDirectories()
        let dest = BruPaths.appsURL.appendingPathComponent(name)
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
            return dest.path
        } catch {
            return nil
        }
    }

    private func importIcon(_ url: URL) {
        iconError = nil
        // v1.0.3: a replaced icon gets a unique file name. The old
        // fixed name meant the icon file changed in place under
        // the same path, so the cached icon view kept showing the
        // old image until the row was rebuilt (restart). The
        // previous icon file is removed so no orphans pile up.
        let oldIconURL = app.iconFileURL
        let name = "\(app.id)-icon-\(UUID().uuidString.prefix(8)).png"
        guard let path = copyPickedFile(url, named: name) else {
            iconError = "Could not copy that icon file."
            return
        }
        _ = path
        app.iconFileName = name
        if let oldIconURL, oldIconURL.lastPathComponent != name {
            try? FileManager.default.removeItem(at: oldIconURL)
        }
    }

    private func removeStoredIcon() {
        if let iconURL = app.iconFileURL {
            try? FileManager.default.removeItem(at: iconURL)
        }
        app.iconFileName = nil
    }

    private func importInjectionFile(_ url: URL) {
        let name = "\(app.id)-inject-\(url.lastPathComponent)"
        guard let path = copyPickedFile(url, named: name) else { return }
        if !options.injectionFiles.contains(path) {
            options.injectionFiles.append(path)
        }
    }

    private func importEntitlementsFile(_ url: URL) {
        let name = "\(app.id)-entitlements.plist"
        guard let path = copyPickedFile(url, named: name) else { return }
        options.appEntitlementsFile = path
    }
}

// MARK: - Tweak picker sheet

/// Multi-select picker for the Edit sheet: every tweak passed in,
/// with its type badge + enabled state, checkmarks for the selected
/// ones. Disabled tweaks cannot be selected (they would not inject
/// anyway — resolvedTweakPaths filters them out).
struct BruTweakPickerView: View {
    var tweaks: [BruTweak]
    @Binding var selectedTweakIDs: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if tweaks.isEmpty {
                    Text("No tweaks yet. Add tweaks from a source or import a .dylib / .deb first.")
                        .foregroundColor(.secondary)
                }
                ForEach(tweaks) { tweak in
                    Button {
                        guard tweak.isEnabled else { return }
                        if selectedTweakIDs.contains(tweak.id) {
                            selectedTweakIDs.removeAll { $0 == tweak.id }
                        } else {
                            selectedTweakIDs.append(tweak.id)
                        }
                    } label: {
                        HStack {
                            Text(tweak.tweakType.badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15))
                                .cornerRadius(4)
                            VStack(alignment: .leading) {
                                Text(tweak.name)
                                    .foregroundColor(.primary)
                                if !tweak.isEnabled {
                                    Text("Disabled")
                                        .font(.caption)
                                        .foregroundColor(.orange)
                                } else if !tweak.isLocal {
                                    Text("Not downloaded yet")
                                        .font(.caption)
                                        .foregroundColor(.orange)
                                }
                            }
                            Spacer()
                            if selectedTweakIDs.contains(tweak.id) {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.accentColor)
                            }
                        }
                    }
                    .disabled(!tweak.isEnabled)
                }
            }
            .navigationTitle("Choose Tweaks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

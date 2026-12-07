// BruPresetStore.swift
//
// BrewStore — saved signing presets. Written for BrewStore v1.0.0
// (not a copy).
//
// Named BruSigningOptions, persisted to
// Documents/BrewStore/signing-presets.json. Lives in its own file
// (not BruSigningOptions.swift) because it needs ObservableObject —
// the host test compiles BruSigningOptions.swift standalone with
// Foundation only, and must not drag Combine in.

import Foundation
import Combine

/// Saved signing presets (BruSigningPreset = named BruSigningOptions).
/// Presets are templates: applying one copies its options, never the
/// per-app identity — BruSigningOptions.fromLibraryApp re-fills the
/// identity from the library app afterwards, so one preset cannot
/// hand every app the same bundle ID (Feather's batchBase rule).
final class BruPresetStore: ObservableObject {
    @Published private(set) var presets: [BruSigningPreset] = []

    static let shared = BruPresetStore()

    static var presetsURL: URL {
        BruPaths.rootURL.appendingPathComponent("signing-presets.json")
    }

    init() {
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: Self.presetsURL),
              let decoded = try? JSONDecoder().decode([BruSigningPreset].self, from: data) else {
            presets = []
            return
        }
        presets = decoded
    }

    private func save() {
        BruPaths.ensureDirectories()
        guard let data = try? JSONEncoder().encode(presets) else { return }
        try? data.write(to: Self.presetsURL, options: .atomic)
    }

    func preset(id: String) -> BruSigningPreset? {
        presets.first(where: { $0.id == id })
    }

    /// Save the given options under `name` (replaces a preset with
    /// the same name). Identity fields are stripped on save so a
    /// preset never carries one app's bundle ID / name / version.
    @discardableResult
    func savePreset(name: String, options: BruSigningOptions) -> BruSigningPreset {
        var clean = options
        clean.appName = ""
        clean.appVersion = ""
        clean.appIdentifier = ""
        clean.appEntitlementsFile = ""
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = BruSigningPreset(
            id: presets.first(where: { $0.name == trimmed })?.id ?? UUID().uuidString,
            name: trimmed.isEmpty ? "Preset" : trimmed,
            options: clean
        )
        presets.removeAll { $0.id == preset.id }
        presets.append(preset)
        presets.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        save()
        return preset
    }

    func deletePreset(_ preset: BruSigningPreset) {
        presets.removeAll { $0.id == preset.id }
        save()
    }

    /// Options from a preset, with the identity re-filled from the
    /// library app (or left blank when there is no app).
    func options(for preset: BruSigningPreset, app: BruLibraryApp?) -> BruSigningOptions {
        var options = preset.options
        if let app {
            if options.appName.isEmpty { options.appName = app.name }
            if options.appVersion.isEmpty { options.appVersion = app.version }
            if options.appIdentifier.isEmpty { options.appIdentifier = app.bundleID }
        }
        return options
    }
}

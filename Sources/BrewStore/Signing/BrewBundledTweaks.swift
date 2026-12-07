// BrewBundledTweaks.swift
//
// BrewStore — bundled helper dylibs / ElleKit swap decisions (v1.0.8).
// Foundation only, so the host test compiles this file standalone.
//
// The pure decisions behind BruTweakHandler's bundled-helper injection:
//   - which tweaks link CydiaSubstrate (so the sign log can say WHICH
//     tweaks were swapped to ElleKit, not just that a swap happened);
//   - when the ElleKit .deb is added to a sign at all (Feather's
//     TweakHandler._checkEllekit rules, restated as a pure function);
//   - where the bundled files live in the app bundle
//     (Sources/BrewStore/Signing/BundledTweaks/, shipped as a resource
//     — see BundledTweaks/VENDORED-FROM.txt for provenance + checksums).

import Foundation

/// What the sign does with ElleKit, given the toggle and what is on disk.
enum BruElleKitDecision: Equatable {
    /// Toggle off, or toggle on with nothing to serve: no ElleKit.
    case notNeeded
    /// Toggle on, app has no CydiaSubstrate.framework, but tweaks are
    /// being injected: add ellekit.deb so the tweaks have a Substrate
    /// to link against (Feather: "just add ellekit").
    case injectElleKit
    /// Toggle on and the app already ships CydiaSubstrate.framework:
    /// remove that framework and inject ellekit.deb in its place.
    case swapAndInject
    /// Toggle on but ellekit.deb is not in the app bundle: the tweaks
    /// are injected as-is and the log says so (defensive — the .deb
    /// IS bundled in practice; this is the honest fallback).
    case missingDeb
}

enum BruBundledTweaks {
    /// Substrate identifiers a tweak can link against — the same
    /// needles BruTweakAnalyzer uses, so the handler and the analyzer
    /// agree on which tweaks "hook via CydiaSubstrate".
    private static let _substrateNeedles = [
        "cydiasubstrate", "libsubstrate", "/library/frameworks/cydiasubstrate",
    ]

    /// True when any of the Mach-O's load-command paths is a
    /// CydiaSubstrate / libsubstrate reference.
    static func linksSubstrate(loadCommands: [String]) -> Bool {
        loadCommands.contains { load in
            let lowered = load.lowercased()
            return _substrateNeedles.contains { lowered.contains($0) }
        }
    }

    /// Feather's TweakHandler._checkEllekit, as a pure decision:
    /// - toggle off → notNeeded (whatever the app ships stays).
    /// - toggle on + app already has CydiaSubstrate.framework →
    ///   swapAndInject (remove it, add ellekit.deb).
    /// - toggle on + no framework + tweaks being injected →
    ///   injectElleKit (add ellekit.deb so the tweaks resolve).
    /// - toggle on + no framework + nothing being injected →
    ///   notNeeded (nothing needs a Substrate; Feather returns early
    ///   from _checkEllekit in exactly this case).
    /// - toggle on + ellekit.deb missing from the bundle → missingDeb
    ///   (tweaks injected as-is, logged — never faked).
    static func elleKitDecision(
        replaceSubstrate: Bool,
        appHasSubstrateFramework: Bool,
        hasAnyInjection: Bool,
        elleKitBundled: Bool
    ) -> BruElleKitDecision {
        guard replaceSubstrate else { return .notNeeded }
        guard elleKitBundled else { return .missingDeb }
        if appHasSubstrateFramework { return .swapAndInject }
        if hasAnyInjection { return .injectElleKit }
        return .notNeeded
    }

    /// A bundled helper in the app bundle (FilePickerFix.dylib,
    /// SandboxEscapeBlock.dylib, ellekit.deb). Nil when the file is
    /// not in the bundle — the caller logs that plainly instead of
    /// pretending the helper was injected.
    ///
    /// NOTE: SwiftPM puts an executable target's resources in a
    /// `<Target>_<Target>.bundle` sub-bundle, NOT at the app bundle
    /// root — so `Bundle.main.url(forResource:)` does NOT find them
    /// (verified in the v1.0.8 ipeddle build: the files land in
    /// `BrewStore.app/BrewStore_BrewStore.bundle/BundledTweaks/`).
    /// This resolves by file path instead, trying the resource-bundle
    /// layout first, then the flattened layouts (bundle root, or a
    /// BundledTweaks/ dir at the root) so a future build that ships
    /// them differently still resolves.
    static func bundledURL(name: String, extension ext: String) -> URL? {
        bundledURL(name: name, extension: ext, bundleURL: Bundle.main.bundleURL)
    }

    /// Same lookup against an explicit bundle URL (the host test
    /// passes a temp dir laid out like the built .app).
    static func bundledURL(name: String, extension ext: String, bundleURL: URL) -> URL? {
        let file = "\(name).\(ext)"
        let candidates = [
            bundleURL
                .appendingPathComponent("BrewStore_BrewStore.bundle")
                .appendingPathComponent("BundledTweaks")
                .appendingPathComponent(file),
            bundleURL.appendingPathComponent("BundledTweaks").appendingPathComponent(file),
            bundleURL.appendingPathComponent(file),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

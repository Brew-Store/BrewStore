// BruSigningOptions.swift
//
// BrewStore — signing-options wiring. Written for BrewStore v1.0.0
// (not a copy).
//
// Connects the contract types in BruModels.swift (BruSigningOptions,
// BruLibraryApp, BruTweak) to the signing engine in
// BruSigningEngine.swift. Foundation only — no SwiftUI, no Combine,
// no Zsign — so the host test compiles this file standalone with
// BruModels.swift.
//
// How each option is honoured (honest map — see also
// `unappliedOptions` below and BruInfoPlistPlan.swift):
//   Applied by the engine before signing (BruSignEngine in
//   BruSigningEngine.swift):
//     appName / appVersion / appIdentifier — Info.plist patch +
//       engine rename params (zsign custom*).
//       identifiers[] overrides the bundle ID
//       per original ID; displayNames[] renames by current display
//       name; ppqProtection transforms the bundle ID when no
//       explicit identifier is set (see resolvedBundleID).
//     appEntitlementsFile — passed to zsign.
//     appAppearance / minimumAppRequirement / fileSharing /
//       itunesFileSharing / proMotion / gameMode / ipadFullscreen /
//       removeURLScheme / supportLiquidGlass + disableLiquidGlass
//       (plist half) — Info.plist keys, see BruInfoPlistPlan.
//     injectionFiles / tweakInjections — BruTweakHandler (real
//       dylib injection via Zsign.injectDyLib, same calls Feather
//       makes; .deb via BruDebExtractor + gzip/tar extraction).
//     fixFilePicker / blockSandboxEscape /
//       replaceSubstrateWithEllekit — BruTweakHandler (v1.0.8):
//       the bundled FilePickerFix.dylib / SandboxEscapeBlock.dylib
//       / ellekit.deb (Sources/BrewStore/Signing/BundledTweaks/)
//       are injected like any other tweak; ElleKit swaps the
//       app's CydiaSubstrate.framework when present, and the sign
//       log names which tweaks were swapped.
//     supportLiquidGlass — Info.plist half (BruInfoPlistPlan) +
//       Mach-O half (BruMachOPatch, v1.0.8): the main executable's
//       SDK is rewritten to 26.0 before signing, both engines.
//     supportIPhoneDuo — Mach-O half (BruMachOPatch, v1.0.8): the
//       main executable's SDK is raised to 27.1 when lower.
//     dynamicProtection — REMOVED in v1.0.8: Feather stores it but
//       never applies it (no use in its signing handlers), and no
//       on-device mechanism exists. The toggle is gone from the
//       Edit sheet; old JSON carrying the key still decodes (the
//       key is simply ignored — see the v1.0.8 host test).
//     disInjectionFiles — Zsign.removeDylibs on the main executable.
//     removeFiles — deleted from the extracted .app.
//     removeProvisioning — embedded.mobileprovision stripped
//       (zsign removeProvision flag, v1.0.8).
//     changeLanguageFilesForCustomDisplayName — .lproj
//       InfoPlist.strings CFBundleDisplayName rewritten.
//     injectIntoExtensions — dylibs also injected into .appex
//       executables under PlugIns/ + Extensions/.
//     keychainIsolation / removeAppGroups — applied to the
//       entitlements handed to the signers (profile entitlements
//       or the user's entitlements file as the base).
//     infoPlistOverrides / infoPlistRemovals — applied last to the
//       extracted Info.plist, so they win over managed changes.
//     signingOption .modifyOnly — modify + repack, no signing.
//   Honoured by the caller, not the engine:
//     post_installAppAfterSigned / post_deleteAppAfterSigned —
//       BruSigningFlowView auto-installs / deletes the unsigned
//       original after a successful sign (see flowLevelOptions).

import Foundation

extension BruSigningOptions {
    /// Per-app options for one library app: the app's own
    /// signingOptions when present, else the Settings defaults.
    /// Identity fields are filled from the library app when blank,
    /// and displayNames[] renames by the app's current display name
    /// (Feather's Options.resolved behaviour).
    static func fromLibraryApp(_ app: BruLibraryApp, defaults: BruSigningOptions) -> BruSigningOptions {
        var options = app.signingOptions ?? defaults
        if options.appName.isEmpty { options.appName = app.name }
        if options.appVersion.isEmpty { options.appVersion = app.version }
        if options.appIdentifier.isEmpty { options.appIdentifier = app.bundleID }
        if let renamed = options.displayNames[app.name], !renamed.isEmpty {
            options.appName = renamed
        }
        return options
    }

    /// Local tweak file paths for the given tweaks. The caller passes
    /// the SELECTED tweaks (filtered by the library app's
    /// selectedTweakIDs); this returns the on-disk paths of the ones
    /// that are enabled and already downloaded/imported. A tweak
    /// with no local file (not downloaded yet) is skipped, never
    /// faked — the engine only ever signs with files on disk.
    func resolvedTweakPaths(tweaks: [BruTweak]) -> [String] {
        var out: [String] = []
        for tweak in tweaks where tweak.isEnabled {
            guard let url = tweak.localURL else { continue }
            out.append(url.path)
        }
        return out
    }

    /// The bundle ID the sign actually uses, from the app's original
    /// bundle ID. Precedence (Feather's Options._resolvedIdentifier):
    /// identifiers[] mapping first, then an explicit appIdentifier,
    /// then the PPQ transform when protection is on, else the
    /// original ID unchanged.
    func resolvedBundleID(original: String) -> String {
        if let mapped = identifiers[original], !mapped.isEmpty { return mapped }
        if !appIdentifier.isEmpty { return appIdentifier }
        switch ppqProtection {
        case .disabled:
            return original
        case .feather:
            return "\(original).\(ppqString)"
        case .bruStore:
            return "\(Self.ppqTransform(original)).\(ppqString)"
        }
    }

    /// Feather's PPQ identifier transform (Options._ppqTransform),
    /// with the brand word swapped for BrewStore. It rewrites
    /// well-known vendor substrings and re-roots the identifier so
    /// the resulting ID does not match the original app's.
    static func ppqTransform(_ identifier: String) -> String {
        let modified = identifier
            .replacingOccurrences(of: "google", with: "bru", options: .caseInsensitive)
            .replacingOccurrences(of: "facebook", with: "bru", options: .caseInsensitive)
            .replacingOccurrences(of: "ios", with: "brux", options: .caseInsensitive)
        switch modified.filter({ $0 == "." }).count {
        case 2...:
            guard let firstDot = modified.firstIndex(of: ".") else { return "bru." + modified }
            return "bru" + modified[firstDot...]
        case 1:
            return "bru." + modified
        default:
            return "bru.app." + modified
        }
    }

    /// Options that are accepted (stored, shown in the Edit sheet)
    /// but NOT honoured by the signing pipeline — stated plainly so
    /// nothing looks applied when it is only stored. Each entry
    /// names the option and why it is not applied.
    ///
    /// v1.0.8: this list is EMPTY. All six options that used to be
    /// here are now applied or removed:
    /// - fixFilePicker, blockSandboxEscape,
    ///   replaceSubstrateWithEllekit — the bundled dylib/.deb are
    ///   injected by BruTweakHandler (see BundledTweaks/VENDORED-FROM.txt).
    /// - supportLiquidGlass (Mach-O half), supportIPhoneDuo — the
    ///   SDK patches are applied by BruMachOPatch in the engine.
    /// - dynamicProtection — removed outright (Feather never applies
    ///   it either; no on-device mechanism exists).
    /// The list is kept (rather than deleted) as the honesty hook
    /// for any future option that can only be stored: if an entry
    /// ever returns here, the Edit sheet must say so next to its
    /// toggle and the sign log must say so at sign time.
    static let unappliedOptions: [String] = []

    /// Options the ENGINE does not apply because they belong to the
    /// flow around the sign, not the sign itself. BruSigningFlowView
    /// honours both after a successful sign: it auto-installs when
    /// post_installAppAfterSigned is true, and deletes the unsigned
    /// original when post_deleteAppAfterSigned is true.
    static let flowLevelOptions: [String] = {
        var out: [String] = []
        out.append("post_installAppAfterSigned — honoured by BruSigningFlowView (auto-install after a successful sign), not by the engine")
        out.append("post_deleteAppAfterSigned — honoured by BruSigningFlowView (deletes the unsigned original after a successful sign), not by the engine")
        return out
    }()
}

// MARK: - Sign request (what the UI hands the engine)

/// Everything one sign needs, as plain values. The flow view reads
/// the certificate's file URLs and the .p12 password (Keychain) on
/// the main actor first and passes them in — the engine itself is
/// MainActor-free and runs on a background task.
struct BruSignRequest {
    var ipaURL: URL
    var certificate: BruCertificate
    var p12URL: URL
    var provisionURL: URL
    var p12Password: String
    var options: BruSigningOptions
    /// Resolved local tweak file paths (see resolvedTweakPaths).
    /// Extra injection files live in options.injectionFiles.
    var tweakPaths: [String]
    /// Optional replacement app icon (.png). When set, the engine
    /// writes resized copies over the app's loose AppIcon PNGs and
    /// points CFBundleIcons at them; asset-catalog (.car) icons
    /// cannot be replaced and are left alone (logged).
    var iconURL: URL?

    init(
        ipaURL: URL,
        certificate: BruCertificate,
        p12URL: URL,
        provisionURL: URL,
        p12Password: String,
        options: BruSigningOptions,
        tweakPaths: [String] = [],
        iconURL: URL? = nil
    ) {
        self.ipaURL = ipaURL
        self.certificate = certificate
        self.p12URL = p12URL
        self.provisionURL = provisionURL
        self.p12Password = p12Password
        self.options = options
        self.tweakPaths = tweakPaths
        self.iconURL = iconURL
    }
}

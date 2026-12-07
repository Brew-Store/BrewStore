// BruTweakAnalyzer.swift
//
// BrewStore — tweak inspection. Adapted from Feather's
// TweakAnalyzer.swift (GPL-3.0, credit Feather / Ryuk), rewritten
// onto BrewStore types: BruTweakType (from BruModels.swift) instead
// of Feather's TweakFileType, BruInjectPath / BruInjectFolder
// instead of Options.InjectPath / InjectFolder, BruMachOReader
// instead of Feather's MachOReader (same reads, renamed), plain
// strings instead of .localized(...), and BruDebExtractor instead
// of Feather's AR + SWCompression decompression.
//
// Inspects a tweak file (.dylib/.framework/.deb/.bundle/.appex)
// and reports what it is, what it links against, where it should
// be injected, and whether anything it needs (e.g. CydiaSubstrate)
// is missing — so the user knows if an app will work or crash,
// and BrewStore can auto-pick a sensible injection path.
//
// Honest difference from Feather: Feather auto-adds ElleKit when
// a tweak needs Substrate and the app lacks it. BrewStore does the
// same since v1.0.8 (the bundled ellekit.deb — see
// BruSigningOptions.unappliedOptions, which no longer lists it),
// but ONLY when the replaceSubstrateWithEllekit signing option is
// ON for that sign. The analyzer reports needsSubstrate so the
// user can see it before signing, and says whether the option
// would cover it.

import Foundation
import OSLog

// MARK: - Model

/// One thing a tweak links against / requires.
struct BruTweakDependency: Identifiable, Equatable {
    let id = UUID()
    let name: String
    /// `true`/`false` when we can check against the target app, `nil` at library level.
    let satisfiedByApp: Bool?
    /// Missing this likely crashes the app.
    let critical: Bool

    static func == (lhs: BruTweakDependency, rhs: BruTweakDependency) -> Bool {
        lhs.name == rhs.name && lhs.satisfiedByApp == rhs.satisfiedByApp && lhs.critical == rhs.critical
    }
}

/// The result of inspecting one tweak file.
struct BruTweakAnalysis: Equatable {
    var fileType: BruTweakType
    /// One-line plain-English description of what this is.
    var summary: String
    /// Where it lands inside the signed `.app`.
    var placement: String
    /// Raw load-command names (dylib/framework binaries).
    var linkedLibraries: [String]
    /// Notable dependencies worth surfacing.
    var dependencies: [BruTweakDependency]
    /// File install paths discovered inside a `.deb`.
    var debInstallPaths: [String]
    var needsSubstrate: Bool
    var usesRpath: Bool
    /// Suggested injection settings BrewStore can apply (nil for non-injectable types).
    var recommendedPath: BruInjectPath?
    var recommendedFolder: BruInjectFolder?
    /// Hard problems ("will likely crash").
    var warnings: [String]
    /// Soft hints ("good to know").
    var notes: [String]

    /// True when there's a recommended path/folder the user can one-tap apply.
    var hasRecommendation: Bool { recommendedPath != nil && recommendedFolder != nil }
}

// MARK: - Analyzer

enum BruTweakAnalyzer {
    private static let _fm = FileManager.default

    /// Substrate identifiers a tweak can link against.
    private static let _substrateNeedles = ["cydiasubstrate", "libsubstrate", "/library/frameworks/cydiasubstrate"]

    /// Inspects a tweak file. `appURL` (the `.app` being signed) lets us tell whether a
    /// dependency like CydiaSubstrate is already present; pass nil for a library-level look.
    static func analyze(fileURL: URL, type: BruTweakType, appURL: URL? = nil) async -> BruTweakAnalysis {
        switch type {
        case .dylib: return _analyzeMacho(at: fileURL, type: .dylib, placement: nil, appURL: appURL)
        case .framework: return _analyzeFramework(at: fileURL, appURL: appURL)
        case .bundle: return _analyzeBundle(at: fileURL)
        case .appex: return _analyzeAppex(at: fileURL)
        case .deb: return await _analyzeDeb(at: fileURL, appURL: appURL)
        case .zip, .unknown:
            return BruTweakAnalysis(
                fileType: .unknown, summary: "Unknown file.", placement: "",
                linkedLibraries: [], dependencies: [], debInstallPaths: [],
                needsSubstrate: false, usesRpath: false,
                recommendedPath: nil, recommendedFolder: nil, warnings: [], notes: []
            )
        }
    }

    // MARK: dylib / framework

    private static func _analyzeMacho(at machoURL: URL, type: BruTweakType, placement: String?, appURL: URL?) -> BruTweakAnalysis {
        let loads = BruMachOReader.dylibs(forExecutableAt: machoURL)
        let lowered = loads.map { $0.lowercased() }

        let needsSubstrate = lowered.contains { l in _substrateNeedles.contains { l.contains($0) } }
        let usesRpath = lowered.contains { $0.hasPrefix("@rpath") }

        var deps: [BruTweakDependency] = []
        // Surface any other framework it loads (Orion, etc.) — these the user may need to add.
        for load in loads {
            guard load.lowercased().contains(".framework/") else { continue }
            let fwName = _frameworkName(fromLoad: load)
            guard !fwName.isEmpty, fwName.lowercased() != "cydiasubstrate" else { continue }
            deps.append(BruTweakDependency(
                name: fwName,
                satisfiedByApp: appURL.map { _appHasFramework($0, named: fwName) },
                critical: false
            ))
        }

        // Recommended injection: rpath tweaks live in Frameworks; plain dylibs at the executable.
        let recPath: BruInjectPath = usesRpath ? .rpath : .executablePath
        let recFolder: BruInjectFolder = usesRpath ? .frameworks : .root

        var warnings: [String] = []
        var notes: [String] = []
        if needsSubstrate {
            if let app = appURL, _appHasSubstrate(app) {
                notes.append("Hooks via CydiaSubstrate — the app already includes it.")
            } else {
                // v1.0.8: the bundled ellekit.deb covers this, but
                // only when the replaceSubstrateWithEllekit signing
                // option is ON for the sign — otherwise the tweak is
                // injected as-is and may crash if Substrate is missing.
                notes.append("Hooks via CydiaSubstrate. The app doesn't include it — turn on \"Replace Substrate with ElleKit\" when signing and BrewStore injects the bundled ElleKit instead; otherwise the tweak is injected as-is and may crash if Substrate is missing.")
            }
        }
        if loads.isEmpty {
            warnings.append("Couldn't read this binary's load commands (it may be encrypted or not a Mach-O).")
        }

        let kind = type == .framework ? "Framework" : "Dynamic library"
        let summary = needsSubstrate
            ? "\(kind) that hooks via CydiaSubstrate."
            : "\(kind)."

        return BruTweakAnalysis(
            fileType: type,
            summary: summary,
            placement: placement ?? (recFolder == .frameworks
                ? "Injected into the app binary; file copied to Frameworks/."
                : "Injected into the app binary; file copied to the app root."),
            linkedLibraries: loads,
            dependencies: deps,
            debInstallPaths: [],
            needsSubstrate: needsSubstrate,
            usesRpath: usesRpath,
            recommendedPath: recPath,
            recommendedFolder: recFolder,
            warnings: warnings,
            notes: notes
        )
    }

    private static func _analyzeFramework(at frameworkURL: URL, appURL: URL?) -> BruTweakAnalysis {
        guard let exe = Bundle(url: frameworkURL)?.executableURL else {
            return BruTweakAnalysis(
                fileType: .framework,
                summary: "Framework (couldn't read its executable).",
                placement: "Copied to Frameworks/ and injected into the app binary.",
                linkedLibraries: [], dependencies: [], debInstallPaths: [],
                needsSubstrate: false, usesRpath: false,
                recommendedPath: .rpath, recommendedFolder: .frameworks,
                warnings: ["This framework has no readable executable."], notes: []
            )
        }
        var analysis = _analyzeMacho(at: exe, type: .framework, placement: "Copied to Frameworks/ and injected into the app binary.", appURL: appURL)
        // Frameworks always resolve from Frameworks/ via rpath.
        analysis.recommendedPath = .rpath
        analysis.recommendedFolder = .frameworks
        return analysis
    }

    // MARK: bundle

    private static func _analyzeBundle(at url: URL) -> BruTweakAnalysis {
        BruTweakAnalysis(
            fileType: .bundle,
            summary: "Resource bundle (images, prefs, assets).",
            placement: "Copied to the app root. Not injected — it's loaded by a dylib/framework.",
            linkedLibraries: [],
            dependencies: [],
            debInstallPaths: [],
            needsSubstrate: false,
            usesRpath: false,
            recommendedPath: nil,
            recommendedFolder: nil,
            warnings: [],
            notes: ["Pair this with the tweak that reads it — a bundle alone does nothing."]
        )
    }

    // MARK: appex

    private static func _analyzeAppex(at url: URL) -> BruTweakAnalysis {
        var summary = "App extension."
        var notes: [String] = [
            "Placed in PlugIns/ and re-signed as an extension of the host app (its bundle id becomes a child of the app's).",
        ]

        if
            let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist")),
            let ext = info["NSExtension"] as? [String: Any],
            let pointId = ext["NSExtensionPointIdentifier"] as? String
        {
            summary = "\(_extensionKind(pointId)) app extension."
            notes.append("Extension point: \(pointId)")
        }

        return BruTweakAnalysis(
            fileType: .appex,
            summary: summary,
            placement: "PlugIns/ — bundled and signed with the app.",
            linkedLibraries: [],
            dependencies: [],
            debInstallPaths: [],
            needsSubstrate: false,
            usesRpath: false,
            recommendedPath: nil,
            recommendedFolder: nil,
            warnings: [],
            notes: notes
        )
    }

    // MARK: deb

    private static func _analyzeDeb(at url: URL, appURL: URL?) async -> BruTweakAnalysis {
        let workDir = _fm.temporaryDirectory.appendingPathComponent("BrewStoreTweakAnalyze-\(UUID().uuidString)", isDirectory: true)
        defer { try? _fm.removeItem(at: workDir) }

        var depends: [String] = []
        var packageDesc = ""
        var installPaths: [String] = []
        var dylibCount = 0, frameworkCount = 0, bundleCount = 0
        var needsSubstrate = false

        do {
            try _fm.createDirectory(at: workDir, withIntermediateDirectories: true)
            if let control = await BruDebExtractor.readControl(debURL: url, workDir: workDir) {
                depends = _parseList(control["depends"])
                packageDesc = control["description"] ?? control["package"] ?? ""
            }
            let tree = try await BruDebExtractor.extractDataTree(debURL: url, workDir: workDir)
            let found = BruDebExtractor.scanDataTree(tree)
            installPaths = found.paths
            dylibCount = found.dylibs
            frameworkCount = found.frameworks
            bundleCount = found.bundles
            needsSubstrate = found.substrate
        } catch {
            Logger(subsystem: "com.speakthepeak.brewstore", category: "Signing").error("Analyze deb \(url.lastPathComponent) failed: \(error.localizedDescription)")
        }

        needsSubstrate = needsSubstrate || depends.contains { d in
            let l = d.lowercased()
            return l.contains("substrate") || l.contains("substitute") || l.contains("libhooker") || l.contains("ellekit")
        }

        var deps: [BruTweakDependency] = []
        if needsSubstrate {
            deps.append(BruTweakDependency(name: "CydiaSubstrate", satisfiedByApp: appURL.map { _appHasSubstrate($0) }, critical: true))
        }
        for dep in depends where !dep.lowercased().contains("substrate") && !dep.lowercased().contains("firmware") {
            deps.append(BruTweakDependency(name: dep, satisfiedByApp: nil, critical: false))
        }

        var parts: [String] = []
        if dylibCount > 0 { parts.append("\(dylibCount) dylibs") }
        if frameworkCount > 0 { parts.append("\(frameworkCount) frameworks") }
        if bundleCount > 0 { parts.append("\(bundleCount) bundles") }
        let contents = parts.isEmpty ? "no injectable contents found" : parts.joined(separator: ", ")
        let summary = packageDesc.isEmpty
            ? "Debian package (\(contents))."
            : packageDesc

        var notes: [String] = ["BrewStore unpacks the .deb and injects each dylib/framework and copies bundles automatically."]
        if needsSubstrate {
            if let app = appURL, _appHasSubstrate(app) {
                notes.append("Needs CydiaSubstrate — the app already includes it.")
            } else {
                notes.append("Needs CydiaSubstrate. The app doesn't include it — turn on \"Replace Substrate with ElleKit\" when signing and BrewStore injects the bundled ElleKit instead; otherwise the tweak is injected as-is and may crash if Substrate is missing.")
            }
        }

        return BruTweakAnalysis(
            fileType: .deb,
            summary: summary,
            placement: "Contents: \(contents)",
            linkedLibraries: [],
            dependencies: deps,
            debInstallPaths: installPaths,
            needsSubstrate: needsSubstrate,
            usesRpath: false,
            recommendedPath: nil,
            recommendedFolder: nil,
            warnings: dylibCount + frameworkCount + bundleCount == 0
                ? ["No dylibs/frameworks/bundles found inside — this may not be an injectable tweak."]
                : [],
            notes: notes
        )
    }

    // MARK: - Helpers

    private static func _appHasSubstrate(_ appURL: URL) -> Bool {
        _fm.fileExists(atPath: appURL.appendingPathComponent("Frameworks/CydiaSubstrate.framework").path)
    }

    private static func _appHasFramework(_ appURL: URL, named name: String) -> Bool {
        let n = name.hasSuffix(".framework") ? name : "\(name).framework"
        return _fm.fileExists(atPath: appURL.appendingPathComponent("Frameworks/\(n)").path)
    }

    /// "@rpath/Orion.framework/Orion" → "Orion".
    private static func _frameworkName(fromLoad load: String) -> String {
        guard let range = load.range(of: ".framework/") else { return "" }
        let before = String(load[..<range.lowerBound])
        return before.split(separator: "/").last.map(String.init) ?? ""
    }

    /// "mobilesubstrate, firmware (>= 1.0), preferenceloader" → ["mobilesubstrate", "firmware", "preferenceloader"]
    private static func _parseList(_ value: String?) -> [String] {
        guard let value, !value.isEmpty else { return [] }
        return value.split(separator: ",").map {
            var s = $0.trimmingCharacters(in: .whitespaces)
            if let paren = s.firstIndex(of: "(") { s = String(s[..<paren]).trimmingCharacters(in: .whitespaces) }
            return s
        }.filter { !$0.isEmpty }
    }

    /// Maps an NSExtensionPointIdentifier to a friendly name.
    private static func _extensionKind(_ pointId: String) -> String {
        switch pointId {
        case "com.apple.Safari.web-extension", "com.apple.Safari.extension": return "Safari"
        case "com.apple.Safari.content-blocker": return "Safari content blocker"
        case "com.apple.share-services": return "Share"
        case "com.apple.widget-extension", "com.apple.widgetkit-extension": return "Widget"
        case "com.apple.intents-service", "com.apple.intents-ui-service": return "Siri/Intents"
        case "com.apple.usernotifications.content-extension": return "Notification"
        case "com.apple.keyboard-service": return "Keyboard"
        case "com.apple.fileprovider-nonui", "com.apple.fileprovider-actionsui": return "File Provider"
        case "com.apple.networkextension.packet-tunnel": return "Network (VPN)"
        default: return "App"
        }
    }
}

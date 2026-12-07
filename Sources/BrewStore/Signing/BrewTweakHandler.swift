// BruTweakHandler.swift
//
// BrewStore — tweak injection into an extracted .app. Adapted from
// Feather's TweakHandler.swift (GPL-3.0, credit Feather / Samara M),
// rewritten onto BrewStore types: BruSigningOptions instead of
// Feather's Options/OptionsManager, [String] tweak paths instead of
// TweakInjectionSpec, SigningLog.shared.info instead of
// .localized(...) + SigningLog.error, BruDebExtractor instead of
// Feather's AR + SWCompression decompression, plain FileManager
// calls instead of Feather's FileManager extensions.
//
// Feather's TweakHandler was NOT copied verbatim: it depends on
// Feather types BrewStore does not have (OptionsManager,
// TweakInjectionSpec, Storage, StdoutCapture). The pipeline is
// the same shape, and the Mach-O work is the SAME calls Feather
// makes — Zsign.injectDyLib / changeDylibPath / removeDylibs from
// the vendored Zsign Swift target. No Mach-O editor was invented
// here; Zsign's own InjectDyLib does the load-command edit.
// v1.0.8: the bundled helpers Feather ships (FilePickerFix.dylib,
// SandboxEscapeBlock.dylib, ellekit.deb) are bundled in BrewStore
// too — see Sources/BrewStore/Signing/BundledTweaks/VENDORED-FROM.txt.
//
// Pipeline (getInputFiles):
//   .dylib → copy into the app (root or Frameworks/ per
//     injectFolder) + LC_LOAD_DYLIB into the main executable
//     (and into .appex executables when injectIntoExtensions).
//   .framework → copy into Frameworks/ + load command.
//   .bundle → copy into the app root (resource bundle, no inject).
//   .appex → place in PlugIns/ + rewrite its bundle ID under the
//     host app's (resolved) ID, so iOS accepts it and the signer
//     signs it with the bundle.
//   .deb → unpack with BruDebExtractor (ar + gzip/tar) and inject
//     each dylib/framework/bundle found under
//     Library/MobileSubstrate/DynamicLibraries, Library/Frameworks,
//     Library/Application Support (+ var/jb/ variants).
//   .zip → extract with BruTweakExtractor, then process contents.
//   disInjectionFiles → Zsign.removeDylibs on the main executable.
//
// Honest limits (v1.0.8 — the three bundled helpers below are real now;
// see BruSigningOptions.unappliedOptions, which is empty for these):
//   - fixFilePicker injects the bundled FilePickerFix.dylib
//     (Sources/BrewStore/Signing/BundledTweaks/, built by
//     scripts/build-bundled-dylibs.sh from the vendored FilePickerFix.m
//     + HostIdentityFix.m). Missing from the bundle → logged, not faked.
//   - blockSandboxEscape injects the bundled SandboxEscapeBlock.dylib
//     into the main executable AND every .appex (extensions run their
//     own code). Same missing-bundle fallback.
//   - replaceSubstrateWithEllekit: Feather's _checkEllekit rules —
//     when the app ships CydiaSubstrate.framework it is removed and
//     the bundled ellekit.deb is injected in its place; when the app
//     has no framework but tweaks are injected, ellekit.deb is added
//     so the tweaks resolve. The sign log names WHICH tweaks link
//     CydiaSubstrate (and so were swapped to ElleKit).
//   - Without the Zsign module linked (canImport(Zsign) false),
//     a dylib is copied in but no load command is added, and the
//     log line "tweak copied but load command not added —
//     injection unverified" is written. In the real app Zsign is
//     always linked, so this is a fallback, not the normal path.

import Foundation
#if canImport(Zsign)
import Zsign
#endif

final class BruTweakHandler {
    private let _fm = FileManager.default

    private let _app: URL
    private var _options: BruSigningOptions
    /// Resolved tweak file paths (dylib/deb/framework/bundle/appex/zip).
    private var _urls: [URL]
    /// The bundle ID the sign uses (post-PPQ / identifiers mapping).
    private let _resolvedBundleID: String

    init(app: URL, options: BruSigningOptions, tweakPaths: [String], resolvedBundleID: String) {
        self._app = app
        self._options = options
        self._urls = options.injectionFiles.map { URL(fileURLWithPath: $0) }
            + tweakPaths.map { URL(fileURLWithPath: $0) }
        self._resolvedBundleID = resolvedBundleID
    }

    /// Enabled tweak specs for this sign (tweakPaths are already
    /// resolved to enabled + local files by the caller).
    private var _hasAnyInjection: Bool {
        !_urls.isEmpty
    }

    func getInputFiles() async throws {
        SigningLog.shared.info("Attempting to inject")

        // Bundled helpers (v1.0.8): resolved here, staged below.
        // A helper that is ON but missing from the bundle is logged
        // plainly and skipped — never pretended to be injected.
        let filePickerFix = _bundledHelper(name: "FilePickerFix", enabled: _options.fixFilePicker)
        let sandboxEscapeBlock = _bundledHelper(name: "SandboxEscapeBlock", enabled: _options.blockSandboxEscape)

        // ElleKit (v1.0.8): Feather's TweakHandler._checkEllekit
        // rules, via the pure BruBundledTweaks.elleKitDecision.
        let elleKitURL = BruBundledTweaks.bundledURL(name: "ellekit", extension: "deb")
        let elleKitDecision = BruBundledTweaks.elleKitDecision(
            replaceSubstrate: _options.replaceSubstrateWithEllekit,
            appHasSubstrateFramework: _fm.fileExists(atPath: _app.appendingPathComponent("Frameworks/CydiaSubstrate.framework").path),
            hasAnyInjection: _hasAnyInjection,
            elleKitBundled: elleKitURL != nil)
        var elleKitInjected = false
        switch elleKitDecision {
        case .notNeeded:
            break
        case .missingDeb:
            SigningLog.shared.info("ElleKit (ellekit.deb) is not bundled in BrewStore — replaceSubstrateWithEllekit is stored but not applied; tweaks linking CydiaSubstrate are injected as-is.")
        case .swapAndInject:
            try? _fm.removeItem(at: _app.appendingPathComponent("Frameworks/CydiaSubstrate.framework"))
            SigningLog.shared.info("Removed CydiaSubstrate.framework — replacing it with ElleKit.")
            elleKitInjected = true
        case .injectElleKit:
            SigningLog.shared.info("Adding ElleKit (ellekit.deb) so tweaks linking CydiaSubstrate have a Substrate to resolve against.")
            elleKitInjected = true
        }

        guard _hasAnyInjection || filePickerFix != nil || sandboxEscapeBlock != nil || elleKitInjected else { return }

        let baseTmpDir = _fm.temporaryDirectory
            .appendingPathComponent("BrewStoreTweak-\(UUID().uuidString)", isDirectory: true)
        try _fm.createDirectory(at: baseTmpDir, withIntermediateDirectories: true)
        defer { try? _fm.removeItem(at: baseTmpDir) }

        // Stage every input into the temp dir first so the persistent
        // library file is never moved away (Feather's spec-file path).
        var staged: [URL] = []
        for url in _urls {
            let dest = baseTmpDir.appendingPathComponent(url.lastPathComponent)
            if _fm.fileExists(atPath: dest.path) {
                // Same name twice — suffix it, like Feather's -2/-3 rule.
                var n = 2
                var candidate = dest
                while _fm.fileExists(atPath: candidate.path) {
                    candidate = baseTmpDir.appendingPathComponent(
                        "\(url.deletingPathExtension().lastPathComponent)-\(n).\(url.pathExtension)")
                    n += 1
                }
                try _fm.copyItem(at: url, to: candidate)
                staged.append(candidate)
            } else {
                try _fm.copyItem(at: url, to: dest)
                staged.append(dest)
            }
        }

        // A .zip tweak unpacks first; its contents join the job.
        var jobURLs: [URL] = []
        for url in staged {
            if url.pathExtension.lowercased() == "zip" {
                let zipDir = baseTmpDir.appendingPathComponent("zip-\(UUID().uuidString)", isDirectory: true)
                let found = try BruTweakExtractor.candidates(inArchive: url, workDir: zipDir)
                jobURLs.append(contentsOf: found.map { $0.url })
                if found.isEmpty {
                    SigningLog.shared.info("Skipped \(url.lastPathComponent): no injectable files inside the .zip.")
                }
            } else {
                jobURLs.append(url)
            }
        }

        // Bundled helpers join the job: ElleKit first (so its
        // CydiaSubstrate.framework is in place before the tweaks
        // that link it), then the file picker fix alongside the
        // user's tweaks (Feather appends it to the same job).
        if elleKitInjected, let elleKitURL {
            jobURLs.insert(try _stage(elleKitURL, in: baseTmpDir), at: 0)
        }
        if let filePickerFix {
            jobURLs.append(try _stage(filePickerFix, in: baseTmpDir))
            SigningLog.shared.info("Injecting the bundled file picker fix (FilePickerFix.dylib).")
        }

        if !jobURLs.isEmpty {
            let names = try await _runJob(
                urls: jobURLs,
                baseTmpDir: baseTmpDir,
                path: _options.injectPath,
                folder: _options.injectFolder
            )
            _injectIntoTargets(
                dylibNames: names,
                targeting: _options.injectIntoExtensions ? .all : .mainOnly,
                path: _options.injectPath,
                folder: _options.injectFolder
            )
            for name in names {
                SigningLog.shared.info("Injected \(name)")
            }
            if elleKitInjected {
                let swapped = _substrateLinkedNames(names, inApp: _app)
                for name in swapped {
                    SigningLog.shared.info("Swapped \(name) to ElleKit (links CydiaSubstrate — now resolves to ElleKit's CydiaSubstrate.framework).")
                }
                if swapped.isEmpty {
                    SigningLog.shared.info("No injected tweak links CydiaSubstrate — ElleKit is present but nothing needed swapping.")
                }
            }
        }

        // Extensions run their own code, so the sandbox-escape guard
        // goes into every executable: the main binary (via _runJob)
        // and all .appex executables (Feather's targeting: .all).
        if let sandboxEscapeBlock {
            let names = try await _runJob(
                urls: [try _stage(sandboxEscapeBlock, in: baseTmpDir)],
                baseTmpDir: baseTmpDir,
                path: _options.injectPath,
                folder: _options.injectFolder
            )
            _injectIntoTargets(
                dylibNames: names,
                targeting: .all,
                path: _options.injectPath,
                folder: _options.injectFolder
            )
            SigningLog.shared.info("Injected the sandbox escape guard (SandboxEscapeBlock.dylib) into the app and its extensions.")
        }
    }

    /// A bundled helper dylib, or nil when the option is off (or the
    /// file is missing from the bundle — logged, never faked).
    private func _bundledHelper(name: String, enabled: Bool) -> URL? {
        guard enabled else { return nil }
        guard let url = BruBundledTweaks.bundledURL(name: name, extension: "dylib") else {
            SigningLog.shared.info("\(name).dylib is not bundled in BrewStore — the option is stored but not applied.")
            return nil
        }
        return url
    }

    /// Copy a bundled helper into the temp dir (Feather's _stage):
    /// the persistent bundle file is never moved away.
    private func _stage(_ bundled: URL, in directory: URL) throws -> URL {
        let staged = directory.appendingPathComponent(bundled.lastPathComponent)
        try _fm.copyItem(at: bundled, to: staged)
        return staged
    }

    /// Injected dylib/framework names whose binaries link
    /// CydiaSubstrate — the tweaks ElleKit actually serves. A name
    /// is resolved against the app root and Frameworks/ (injection
    /// folder decides which); an unreadable binary reads as no
    /// Substrate link, never a crash.
    private func _substrateLinkedNames(_ names: [String], inApp app: URL) -> [String] {
        names.filter { name in
            let candidates = [
                app.appendingPathComponent(name),
                app.appendingPathComponent("Frameworks").appendingPathComponent(name),
            ]
            return candidates.contains {
                BruBundledTweaks.linksSubstrate(loadCommands: BruMachOReader.dylibs(forExecutableAt: $0))
            }
        }
    }

    /// Remove the load commands listed in disInjectionFiles from the
    /// main executable (Feather's ZsignHandler.disinject).
    func disinject() throws {
        guard !_options.disInjectionFiles.isEmpty else { return }
        SigningLog.shared.info("Removing injected dylibs")
        guard let execPath = Bundle(url: _app)?.executableURL?.path else { return }
        #if canImport(Zsign)
        if !Zsign.removeDylibs(appExecutable: execPath, using: _options.disInjectionFiles) {
            SigningLog.shared.info("Could not remove one or more load commands listed in remove-load-paths — they may not have been present.")
        }
        #else
        SigningLog.shared.info("Zsign is not linked in this build — remove-load-paths could not be applied.")
        #endif
    }

    // MARK: - App extensions (.appex)

    /// Drops an appex into PlugIns/ and rewrites its bundle id under the host app id so iOS
    /// accepts it and the signer signs it with the bundle (same path as an in-IPA appex).
    private func _handleAppex(at url: URL) throws {
        let pluginsDir = _app.appendingPathComponent("PlugIns")
        try _fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)

        var destination = pluginsDir.appendingPathComponent(url.lastPathComponent)
        // Avoid clobbering an extension the app already ships with that exact name.
        if _fm.fileExists(atPath: destination.path) {
            let base = url.deletingPathExtension().lastPathComponent
            destination = pluginsDir.appendingPathComponent("\(base)-\(UUID().uuidString.prefix(6)).appex")
        }
        try _fm.moveItem(at: url, to: destination)
        _rewriteAppexBundleId(at: destination)
    }

    /// Sets the appex `CFBundleIdentifier` to `<hostId>.<suffix>` (required parent/child);
    /// host id is the app's resolved Info.plist id, already written by the engine.
    private func _rewriteAppexBundleId(at appex: URL) {
        let infoURL = appex.appendingPathComponent("Info.plist")
        guard
            let info = NSDictionary(contentsOf: infoURL)?.mutableCopy() as? NSMutableDictionary
        else { return }

        let hostId = _resolvedBundleID.isEmpty
            ? (NSDictionary(contentsOf: _app.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String)
            : _resolvedBundleID
        guard let hostId, !hostId.isEmpty else { return }

        let rawSuffix = appex.deletingPathExtension().lastPathComponent
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-")
        var suffix = String(rawSuffix.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        while suffix.contains("--") { suffix = suffix.replacingOccurrences(of: "--", with: "-") }
        suffix = suffix.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if suffix.isEmpty { suffix = "extension" }

        info["CFBundleIdentifier"] = "\(hostId).\(suffix)"
        _ = info.write(to: infoURL, atomically: true)
        SigningLog.shared.info("Placed app extension \(appex.lastPathComponent) as \(hostId).\(suffix)")
    }

    // MARK: - Job pipeline

    /// Injects each input (dylib/deb) into the MAIN binary; returns injected dylib names for targeting.
    private func _runJob(
        urls: [URL],
        baseTmpDir: URL,
        path: BruInjectPath,
        folder: BruInjectFolder
    ) async throws -> [String] {
        var collected: [String] = []
        var directoriesToCheck: [URL] = []

        for url in urls {
            switch url.pathExtension.lowercased() {
            case "dylib":
                if let name = try await _handleDylib(at: url, path: path, folder: folder) {
                    collected.append(name)
                }
            case "deb":
                directoriesToCheck.append(contentsOf: try await _handleDeb(at: url, baseTmpDir: baseTmpDir))
            case "framework":
                // Drop into Frameworks/, add load command; return load name for targeting.
                let destinationURL = _app.appendingPathComponent("Frameworks").appendingPathComponent(url.lastPathComponent)
                try _place(url, at: destinationURL)
                let injected = try await _handleDylib(framework: destinationURL)
                if injected, let fexe = Bundle(url: destinationURL)?.executableURL?.lastPathComponent {
                    collected.append("\(destinationURL.lastPathComponent)/\(fexe)")
                }
            case "bundle":
                // Resource bundle — copy into the app root, nothing to inject.
                let destinationURL = _app.appendingPathComponent(url.lastPathComponent)
                try _moveIfNeeded(from: url, to: destinationURL)
            case "appex":
                try _handleAppex(at: url)
            default:
                SigningLog.shared.info("Unsupported file type: \(url.lastPathComponent), skipping.")
            }
        }

        if !directoriesToCheck.isEmpty {
            let toInject = try await _collectFromDirectories(directoriesToCheck)
            if !toInject.isEmpty {
                collected.append(contentsOf: try await _handleExtractedContents(at: toInject, path: path, folder: folder))
            }
        }

        return collected
    }

    // MARK: - Inject (main binary)

    // Inject imported dylib into the main binary; returns the injected
    // name, or nil when the load command was not added (v1.0.8: the
    // name used to be returned regardless, so the caller logged
    // "Injected <name>" even on failure — the log lied).
    @discardableResult
    private func _handleDylib(
        at url: URL,
        path: BruInjectPath,
        folder: BruInjectFolder
    ) async throws -> String? {
        var destinationURL = _app
        var injectFolder = folder

        // check for "/Frameworks/", then append the destinationUrl
        if folder == .frameworks {
            destinationURL = destinationURL.appendingPathComponent("Frameworks")
        }

        // We check for "@rpath" and "/Frameworks/", if they're both enabled force
        // the inject folder to be root "/" instead, as the @rpath is already in
        // frameworks
        if path == .rpath && folder == .frameworks {
            injectFolder = .root
        }

        destinationURL = _uniqueDylibDestination(destinationURL.appendingPathComponent(url.lastPathComponent))

        try _place(url, at: destinationURL)

        guard let appexe = Bundle(url: _app)?.executableURL else {
            return nil
        }

        // change paths because some tweaks hardlink, which is not ideal.
        #if canImport(Zsign)
        _ = Zsign.changeDylibPath(
            appExecutable: destinationURL.path,
            for: "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            with: "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
        )
        // inject if there's a valid app main executable
        let injected = Zsign.injectDyLib(
            appExecutable: appexe.path,
            with: "\(path.rawValue)\(injectFolder.rawValue)\(destinationURL.lastPathComponent)"
        )
        if !injected {
            SigningLog.shared.info("tweak copied but load command not added — injection unverified (\(destinationURL.lastPathComponent))")
        }
        #else
        let injected = false
        SigningLog.shared.info("tweak copied but load command not added — injection unverified (\(destinationURL.lastPathComponent))")
        #endif

        return injected ? destinationURL.lastPathComponent : nil
    }

    // Inject imported framework dir (main binary only). Returns true
    // when the load command was added (v1.0.8: callers used to
    // collect the name regardless, so "Injected" was logged even
    // when injection failed).
    private func _handleDylib(framework: URL) async throws -> Bool {
        guard
            let fexe = Bundle(url: framework)?.executableURL,
            let appexe = Bundle(url: _app)?.executableURL
        else {
            return false
        }

        #if canImport(Zsign)
        _ = Zsign.changeDylibPath(
            appExecutable: fexe.path,
            for: "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            with: "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
        )
        let injected = Zsign.injectDyLib(
            appExecutable: appexe.path,
            with: "@executable_path/Frameworks/\(framework.lastPathComponent)/\(fexe.lastPathComponent)"
        )
        if !injected {
            SigningLog.shared.info("tweak copied but load command not added — injection unverified (\(framework.lastPathComponent))")
        }
        #else
        let injected = false
        SigningLog.shared.info("tweak copied but load command not added — injection unverified (\(framework.lastPathComponent))")
        #endif
        return injected
    }

    // Handle extracted deb contents (dylibs, frameworks, bundles). Returns injected dylib names.
    private func _handleExtractedContents(
        at urls: [URL],
        path: BruInjectPath,
        folder: BruInjectFolder
    ) async throws -> [String] {
        var collected: [String] = []
        for url in urls {
            switch url.pathExtension.lowercased() {
            case "dylib":
                if let name = try await _handleDylib(at: url, path: path, folder: folder) {
                    collected.append(name)
                }
            case "framework":
                let destinationURL = _app.appendingPathComponent("Frameworks").appendingPathComponent(url.lastPathComponent)
                try _place(url, at: destinationURL)
                let injected = try await _handleDylib(framework: destinationURL)
                if injected, let fexe = Bundle(url: destinationURL)?.executableURL?.lastPathComponent {
                    collected.append("\(destinationURL.lastPathComponent)/\(fexe)")
                }
            case "bundle":
                let destinationURL = _app.appendingPathComponent(url.lastPathComponent)
                try _moveIfNeeded(from: url, to: destinationURL)
            default:
                SigningLog.shared.info("Unsupported file type in .deb: \(url.lastPathComponent), skipping.")
            }
        }
        return collected
    }

    // MARK: - deb extraction

    // Extract imported deb file, returns the extracted data directories to scan.
    private func _handleDeb(at url: URL, baseTmpDir: URL) async throws -> [URL] {
        let tree: URL
        do {
            tree = try await BruDebExtractor.extractDataTree(debURL: url, workDir: baseTmpDir)
        } catch {
            SigningLog.shared.info("Could not unpack .deb \(url.lastPathComponent): \(error.localizedDescription) — the .deb was skipped, nothing from it was injected.")
            return []
        }
        return [tree]
    }

    // Read extracted deb directories, locate all necessary contents to copy over to the .app
    private func _collectFromDirectories(_ urls: [URL]) async throws -> [URL] {
        enum DirectoryType: String {
            case frameworks = "Frameworks"
            case dynamicLibraries = "MobileSubstrate/DynamicLibraries"
            case applicationSupport = "Application Support"
        }

        let directoryPaths: [DirectoryType: [String]] = [
            .frameworks: ["Library/Frameworks/", "var/jb/Library/Frameworks/"],
            .dynamicLibraries: ["Library/MobileSubstrate/DynamicLibraries/", "var/jb/Library/MobileSubstrate/DynamicLibraries/"],
            .applicationSupport: ["Library/Application Support/", "var/jb/Library/Application Support/"]
        ]

        var result: [URL] = []

        for baseURL in urls {
            for (directoryType, paths) in directoryPaths {
                for path in paths {
                    let directoryURL = baseURL.appendingPathComponent(path)

                    guard _fm.fileExists(atPath: directoryURL.path) else {
                        continue
                    }

                    switch directoryType {
                    case .dynamicLibraries:
                        result.append(contentsOf: try await _locateDylibFiles(in: directoryURL))
                    case .frameworks:
                        result.append(contentsOf: try await _locateFrameworkDirectories(in: directoryURL))
                    case .applicationSupport:
                        result.append(contentsOf: try await _searchForBundles(in: directoryURL))
                    }
                }
            }
        }

        return result
    }

    // MARK: - Extension targeting

    enum ExtensionTargeting {
        case mainOnly
        case all
    }

    /// Discovers all .appex bundles in the app's PlugIns and Extensions directories
    private func _discoverAppExtensions() -> [URL] {
        BruAppExtensionEnumerator.appexBundles(in: _app)
    }

    /// Injects the given dylib names into the targeted extensions.
    /// .mainOnly is a no-op here: the main binary was already
    /// injected by _runJob; only .all reaches the extensions.
    private func _injectIntoTargets(
        dylibNames: [String],
        targeting: ExtensionTargeting,
        path: BruInjectPath,
        folder: BruInjectFolder
    ) {
        guard !dylibNames.isEmpty else { return }
        guard targeting == .all else { return }

        let targets = _discoverAppExtensions()
        guard !targets.isEmpty else {
            SigningLog.shared.info("Inject into extensions is on, but no app extensions were found to inject into.")
            return
        }

        SigningLog.shared.info("Injecting into \(targets.count) app extension(s)")

        for extensionURL in targets {
            for dylibName in dylibNames {
                _injectIntoExtension(extensionURL: extensionURL, dylibName: dylibName, path: path, folder: folder)
            }
        }
    }

    // Injects a dylib into an extension's executable
    private func _injectIntoExtension(
        extensionURL: URL,
        dylibName: String,
        path: BruInjectPath,
        folder: BruInjectFolder
    ) {
        guard
            let extensionBundle = Bundle(url: extensionURL),
            let extensionExecutable = extensionBundle.executableURL
        else {
            SigningLog.shared.info("Skipping \(extensionURL.lastPathComponent): couldn't read bundle")
            return
        }

        // Framework load-names always resolve inside Frameworks/, regardless of inject folder.
        let isFramework = dylibName.contains(".framework/")

        var injectFolder = folder
        if path == .rpath && folder == .frameworks {
            injectFolder = .root
        }

        let injectPath: String
        if path == .rpath {
            injectPath = "@rpath/\(dylibName)"
        } else if isFramework || injectFolder == .frameworks {
            injectPath = "@executable_path/../../Frameworks/\(dylibName)"
        } else {
            injectPath = "@executable_path/../../\(dylibName)"
        }

        #if canImport(Zsign)
        let success = Zsign.injectDyLib(
            appExecutable: extensionExecutable.path,
            with: injectPath
        )
        #else
        let success = false
        #endif

        if success {
            SigningLog.shared.info("Injected \(dylibName) into extension: \(extensionURL.lastPathComponent)")
        } else {
            SigningLog.shared.info("load command not added to extension \(extensionURL.lastPathComponent) — injection into that extension unverified (nothing was copied into the extension)")
        }
    }

    // MARK: - File helpers (Feather's FileManager extensions, inlined)

    /// `Frameworks/` can be absent from apps, so the parent has to exist before the move.
    /// Matches Feather's moveFileIfNeeded: when a file with the
    /// same name already exists in the app, the existing one is
    /// kept and the new file is skipped (the log says so).
    private func _place(_ url: URL, at destination: URL) throws {
        try _fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if _fm.fileExists(atPath: destination.path) {
            SigningLog.shared.info("Kept the existing \(destination.lastPathComponent) — another tweak ships a file with that name")
            return
        }
        try _fm.moveItem(at: url, to: destination)
    }

    /// Move, replacing any same-named file at the destination.
    /// Used for .bundle copies out of a .deb, where the extracted
    /// file is the one that belongs in the app.
    private func _moveIfNeeded(from url: URL, to destination: URL) throws {
        if _fm.fileExists(atPath: destination.path) {
            try? _fm.removeItem(at: destination)
        }
        try _fm.moveItem(at: url, to: destination)
    }

    /// Suffixes `-2`, `-3`… so two tweaks can ship the same dylib name.
    private func _uniqueDylibDestination(_ destination: URL) -> URL {
        guard _fm.fileExists(atPath: destination.path) else { return destination }

        let directory = destination.deletingLastPathComponent()
        let base = destination.deletingPathExtension().lastPathComponent
        let ext = destination.pathExtension

        var index = 2
        var candidate = destination
        repeat {
            candidate = directory.appendingPathComponent("\(base)-\(index).\(ext)")
            index += 1
        } while _fm.fileExists(atPath: candidate.path)

        SigningLog.shared.info("Renamed \(destination.lastPathComponent) to \(candidate.lastPathComponent) — that name was already taken")
        return candidate
    }
}

// MARK: - Find correct files in debs
extension BruTweakHandler {
    private func _searchForBundles(in directory: URL) async throws -> [URL] {
        let fileManager = FileManager.default
        let allFiles = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])

        let bundleDirectories = allFiles.filter { url in
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            let isSymlink = attributes?[.type] as? FileAttributeType == .typeSymbolicLink
            return url.pathExtension.lowercased() == "bundle" && url.hasDirectoryPath && !isSymlink
        }

        var result: [URL] = bundleDirectories

        let directoriesToSearch = allFiles.filter { url in
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            let isSymlink = attributes?[.type] as? FileAttributeType == .typeSymbolicLink
            return url.hasDirectoryPath && !bundleDirectories.contains(url) && !isSymlink
        }

        for dirURL in directoriesToSearch {
            result.append(contentsOf: try await _searchForBundles(in: dirURL))
        }

        return result
    }

    private func _locateDylibFiles(in directory: URL) async throws -> [URL] {
        let fileManager = FileManager.default
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])

        return files.filter { url in
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            let isSymlink = attributes?[.type] as? FileAttributeType == .typeSymbolicLink
            return url.pathExtension.lowercased() == "dylib" && !isSymlink
        }
    }

    private func _locateFrameworkDirectories(in directory: URL) async throws -> [URL] {
        let fileManager = FileManager.default
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])

        return files.filter { url in
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            let isSymlink = attributes?[.type] as? FileAttributeType == .typeSymbolicLink
            return url.pathExtension.lowercased() == "framework" && url.hasDirectoryPath && !isSymlink
        }
    }
}

enum BruTweakHandlerError: Error {
    case unsupportedFileExtension(String)
    case decompressionFailed(String)
    case missingFile(String)
    case noAccess
}

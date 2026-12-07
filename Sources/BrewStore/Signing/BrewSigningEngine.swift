// BruSigningEngine.swift
//
// BrewStore — certificate signing engine. Written for BrewStore
// v1.0.0 (not a copy).
//
// This is the BrewStore-native equivalent of Feather's SigningHandler
// + ZsignHandler. Those two files were NOT copied verbatim: they depend
// on Feather's Core Data Storage, OptionsManager, SigningLog's app
// object, StdoutCapture and AppInfoPresentable, none of which exist in
// BrewStore (see SIGNING-NOTES.md). The signing call itself is the
// same shape Feather uses: upstream zsign (`Zsign.sign`, Feather's
// vendored Zsign Swift target — the same call ZsignHandler makes,
// with an explicit non-nil completion block; the nil-block crash is
// fixed in the vendored zsign.mm, IPASign v1.3.1).
//
// v1.1.8: Zsign is the ONLY engine. The built-in Swift signer
// (FPSwiftSigner, Feather's pure-Swift signer) is REMOVED: IPAs it
// signed failed to install on device ("integrity could not be
// verified", Devon 2026-12-06). Its files are deleted and the old
// zsign → Swift fallback is gone — a zsign failure now throws a
// clear sign error instead of silently signing with the broken
// engine. The engine extracts the .ipa with ZipArchive, applies the
// signing options (Info.plist patch, tweak injection, entitlements),
// signs the .app in place with zsign, and re-packs with BruZipWriter
// (stored entries).
//
// The engine type is BruSignEngine, not BruSigningEngine: the
// contract (BruModels.swift) used to define `enum BruSigningEngine`
// (the zsign / built-in-Swift picker); the enum was removed in
// v1.1.8 with the Swift signer, but this type keeps its name so
// callers do not churn. The file keeps the BruSigningEngine.swift
// name; `BruSignResult` is the result type.
//
// Certificate-only. No account-based signing anywhere.

import Foundation
#if canImport(Zsign)
import Zsign
#endif
#if canImport(UIKit)
import UIKit
#endif

enum BruSignEngine {
    enum SignError: LocalizedError {
        case notAnIPA(String)
        case noAppBundle
        case noCertificate
        case noPassword
        case badProfile(String)
        case signFailed(String)

        var errorDescription: String? {
            switch self {
            case .notAnIPA(let m): return "That file is not a readable .ipa: \(m)"
            case .noAppBundle: return "No .app bundle was found inside the .ipa."
            case .noCertificate: return "No signing certificate is selected."
            case .noPassword: return "The .p12 password is missing from the Keychain — re-import the certificate."
            case .badProfile(let m): return "The provisioning profile could not be read: \(m)"
            case .signFailed(let m): return "Signing failed: \(m)"
            }
        }
    }

    struct Result {
        var signedIPAURL: URL
        var signedApp: BruSignedApp
        var engineUsed: String
    }

    /// The result type, under the name the task specifies.
    typealias BruSignResult = Result

    /// Sign one request and write the signed .ipa to
    /// Documents/BrewStore/Signed/. Runs on a background thread; log
    /// lines go through SigningLog (shown live by the signing view).
    /// Callers read the certificate's file URLs and the .p12
    /// password on the main actor first and pass plain values in
    /// (BruCertificateStore is MainActor-isolated).
    ///
    /// Pipeline (same order as Feather's SigningHandler.modify):
    /// extract → remove listed files + stale signature/profile files
    /// → Info.plist patch (identity, appearance, capabilities,
    /// overrides/removals) → icon + locale names → entitlements
    /// (keychain isolation / app-group removal) → remove listed load
    /// commands → tweak injection → sign → re-pack.
    ///
    /// signingOption .modifyOnly skips the sign step entirely and
    /// re-packs unsigned (engineUsed "Modified only (unsigned)").
    /// A certificate is still required in the request — the flow
    /// view always has one selected — but it is not used on that path.
    static func sign(request: BruSignRequest) async throws -> BruSignResult {
        let fm = FileManager.default
        let log = SigningLog.shared
        var options = request.options
        log.info("Signing \(request.ipaURL.lastPathComponent)")
        let ipaData: Data
        do {
            ipaData = try Data(contentsOf: request.ipaURL)
        } catch {
            log.info("Could not read \(request.ipaURL.lastPathComponent): \(error.localizedDescription)")
            throw SignError.notAnIPA("could not read the file: \(error.localizedDescription)")
        }
        // v1.0.1: parse with the .ipa limits (500 MB / 2 GB). The
        // strict 50 MB / 100 MB caps are for small tweak zips; real
        // apps routinely exceed them, and the old `try?` here
        // swallowed the real reason and reported every such app as
        // "not a valid zip archive".
        let entries: [ZipArchive.Entry]
        do {
            entries = try ZipArchive.parse(zipData: ipaData, limits: .ipa)
        } catch {
            log.info("IPA zip parse failed for \(request.ipaURL.lastPathComponent): \(error.localizedDescription)")
            throw SignError.notAnIPA("not a valid zip archive: \(error.localizedDescription)")
        }
        let workDir = fm.temporaryDirectory
            .appendingPathComponent("BrewStoreSigning_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // Extract, preserving each entry's path as parsed. (ZipArchive
        // flattens a single top-level folder, so the .app may land at
        // the root or under Payload/ — findAppBundle handles both.)
        let extracted = workDir.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extracted, withIntermediateDirectories: true)
        for entry in entries {
            let data: Data
            do {
                data = try ZipArchive.decode(entry, maxFileBytes: ZipArchive.ZipLimits.ipa.perFile)
            } catch {
                log.info("Could not extract \(entry.path) from \(request.ipaURL.lastPathComponent): \(error.localizedDescription)")
                throw SignError.notAnIPA("could not extract \(entry.path): \(error.localizedDescription)")
            }
            let dest = extracted.appendingPathComponent(entry.path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
        }
        guard let appDir = findAppBundle(under: extracted) else {
            throw SignError.noAppBundle
        }
        log.info("Found app bundle: \(appDir.lastPathComponent)")
        let profileData: Data
        do {
            profileData = try Data(contentsOf: request.provisionURL)
        } catch {
            throw SignError.badProfile(error.localizedDescription)
        }
        let profile: FPProvisioningProfile
        do {
            profile = try FPProvisioningParser.parse(data: profileData)
        } catch {
            throw SignError.badProfile(error.localizedDescription)
        }
        if profile.isExpired {
            throw SignError.badProfile("the profile expired on \(profile.expirationDate?.description ?? "an unknown date")")
        }

        // Read the display name / bundle ID before signing rewrites it.
        let info = BruIpaInfo.read(from: request.ipaURL)

        // Resolve the bundle ID the sign uses (identifiers[] mapping,
        // explicit appIdentifier, PPQ transform, else original) and
        // make it the options' identifier from here on, so the plist
        // patch, the nested-bundle rewrite and both engines agree.
        let originalBundleID = info.bundleID
        let resolvedBundleID = options.resolvedBundleID(original: originalBundleID)
        if resolvedBundleID != originalBundleID {
            log.info("Changing bundle identifier to \(resolvedBundleID)")
            options.appIdentifier = resolvedBundleID
        }

        // ---- Modify (before signing) ----
        try await applyOptions(&options, appDir: appDir, request: request, profile: profile, workDir: workDir, resolvedBundleID: resolvedBundleID)

        // Effective entitlements for the signer (built by
        // applyOptions): the user's entitlements file, else the
        // profile's, with keychain isolation / app-group removal
        // applied. Nil when neither applies — and the zsign call
        // gets "" then (Feather passes "" for "no entitlements
        // file"; a path to a file that was never written must not
        // be passed, zsign would fail on it).
        let entitlementsURL = workDir.appendingPathComponent("entitlements.plist")
        let entitlementsPath = fm.fileExists(atPath: entitlementsURL.path)
            ? entitlementsURL.path : ""

        // ---- Sign (zsign only, v1.1.8) ----
        var engineUsed = ""
        if options.signingOption == .modifyOnly {
            log.info("Modify only — repacking without signing.")
            engineUsed = "Modified only (unsigned)"
        } else {
            // Upstream zsign (same call Feather's ZsignHandler makes).
            // v1.1.8: NO fallback. The old zsign → Swift-signer
            // fallback is deleted with the Swift signer — its IPAs
            // failed to install ("integrity could not be verified"),
            // so a zsign failure must surface as a clear error,
            // never a silent sign with the broken engine.
            #if canImport(Zsign)
            log.info("Trying upstream zsign…")
            var completionSuccess = false
            let returned = Zsign.sign(
                appPath: appDir.path,
                provisionPath: request.provisionURL.path,
                p12Path: request.p12URL.path,
                p12Password: request.p12Password,
                entitlementsPath: entitlementsPath,
                customIdentifier: resolvedBundleID,
                customName: options.appName,
                customVersion: options.appVersion,
                removeProvision: options.removeProvisioning,
                completion: { success in completionSuccess = success }
            )
            if returned && completionSuccess {
                engineUsed = "Upstream zsign"
                log.info("Upstream zsign signed the app.")
            } else {
                throw SignError.signFailed("Upstream zsign failed to sign the app — check the certificate, profile and signing log. No other signing engine is available.")
            }
            #else
            throw SignError.signFailed("Zsign is not linked in this build, so the app cannot be signed.")
            #endif
        }

        // Re-pack: if the extracted tree already has Payload/, zip it
        // as-is; otherwise prefix everything with Payload/.
        let finalInfo = readAppInfo(appDir: appDir, fallback: info)
        let signedName = signedFileName(for: finalInfo)
        let signedURL = BruCertificateStore.signedDir.appendingPathComponent(signedName)
        try fm.createDirectory(at: BruCertificateStore.signedDir, withIntermediateDirectories: true)
        let packRoot: URL
        if fm.fileExists(atPath: extracted.appendingPathComponent("Payload").path) {
            packRoot = extracted
        } else {
            let payloadRoot = workDir.appendingPathComponent("payload-root", isDirectory: true)
            let payload = payloadRoot.appendingPathComponent("Payload", isDirectory: true)
            try fm.createDirectory(at: payload, withIntermediateDirectories: true)
            for item in (try? fm.contentsOfDirectory(at: extracted, includingPropertiesForKeys: nil)) ?? [] {
                try fm.moveItem(at: item, to: payload.appendingPathComponent(item.lastPathComponent))
            }
            packRoot = payloadRoot
        }
        try BruZipWriter.writeZip(of: packRoot, to: signedURL)
        log.info("Signed IPA saved: \(signedName) (\(engineUsed))")

        let app = BruSignedApp(
            id: UUID().uuidString,
            displayName: finalInfo.displayName,
            bundleID: finalInfo.bundleID,
            version: finalInfo.version,
            signedFileName: signedName,
            certificateID: request.certificate.id,
            certificateName: request.certificate.displayName,
            engineUsed: engineUsed,
            signedDate: Date(),
            profileExpirationDate: profile.expirationDate
        )
        return Result(signedIPAURL: signedURL, signedApp: app, engineUsed: engineUsed)
    }

    /// Legacy entry point (pre-options): sign with default options.
    /// Kept so existing callers keep working; new callers use
    /// sign(request:).
    static func sign(
        ipaURL: URL,
        certificate: BruCertificate,
        p12URL: URL,
        provisionURL: URL,
        p12Password: String
    ) async throws -> Result {
        try await sign(request: BruSignRequest(
            ipaURL: ipaURL,
            certificate: certificate,
            p12URL: p12URL,
            provisionURL: provisionURL,
            p12Password: p12Password,
            options: .default
        ))
    }

    // MARK: - Modify pipeline

    /// Applies every option the engine honours to the extracted
    /// .app, in Feather's order. `options` is inout because the
    /// resolved bundle ID is written back into it.
    private static func applyOptions(
        _ options: inout BruSigningOptions,
        appDir: URL,
        request: BruSignRequest,
        profile: FPProvisioningProfile,
        workDir: URL,
        resolvedBundleID: String
    ) async throws {
        let fm = FileManager.default
        let log = SigningLog.shared

        guard let infoDict = NSDictionary(contentsOf: appDir.appendingPathComponent("Info.plist"))?.mutableCopy() as? NSMutableDictionary else {
            throw SignError.noAppBundle
        }
        let originalBundleID = (infoDict["CFBundleIdentifier"] as? String) ?? ""

        // Nested bundles (.app/.appex under the main app) get the
        // old bundle ID replaced with the resolved one — including
        // WKCompanionAppBundleIdentifier and the NSExtension
        // WKAppBundleIdentifier / FileProviderDocumentGroup keys
        // (Feather's _modifyPluginIdentifiers).
        if !resolvedBundleID.isEmpty, resolvedBundleID != originalBundleID, !originalBundleID.isEmpty {
            rewritePluginIdentifiers(old: originalBundleID, new: resolvedBundleID, for: appDir)
        }

        // Info.plist: managed changes + removals, then user
        // overrides (which win), then user removals.
        log.info("Applying modifications")
        BruInfoPlistPlan.apply(options, to: infoDict)
        try infoDict.write(to: appDir.appendingPathComponent("Info.plist"))

        // Replacement icon (Feather's _modifyDict for image): resized
        // copies + CFBundleIcons pointing at them.
        if let iconURL = request.iconURL {
            replaceAppIcon(iconURL: iconURL, appDir: appDir, infoDict: infoDict)
        }

        // Localised display names for the new name.
        if options.changeLanguageFilesForCustomDisplayName, !options.appName.isEmpty {
            modifyLocalesForName(options.appName, for: appDir)
        }

        // Files the user asked to remove.
        if !options.removeFiles.isEmpty {
            log.info("Removing bundled files")
            for rel in options.removeFiles {
                try? fm.removeItem(at: appDir.appendingPathComponent(rel))
            }
        }

        // Stale signature / profile files, before the signers run
        // (Feather's _removePresetFiles: zsign does not replace an
        // old embedded.mobileprovision, and a stale _CodeSignature
        // must not survive into the new signature).
        for name in ["_CodeSignature", "embedded.mobileprovision", "com.apple.WatchPlaceholder", "SignedByEsign"] {
            try? fm.removeItem(at: appDir.appendingPathComponent(name))
        }
        for dir in locateCodeSignatureDirectories(for: appDir) {
            try? fm.removeItem(at: dir)
        }
        removeWatchIfNeeded(for: appDir)

        // Mach-O SDK patches (v1.0.8, Feather's SigningHandler order:
        // after the plist/files work, before tweak injection).
        // Liquid Glass first, iPhone Duo after — Duo raises to 27.1
        // from the 26.0 Liquid Glass just set. Main executable only.
        // Engine-independent: both signers sign the patched binary.
        if options.supportLiquidGlass || options.supportIPhoneDuo {
            applyMachOPatches(options: options, appDir: appDir)
        }

        // Entitlements for the signer: the user's file wins, else
        // the profile's entitlements. Keychain isolation and
        // app-group removal are applied here, and the result is
        // written to workDir/entitlements.plist for the zsign call.
        // (Feather's _baseEntitlements / _useEntitlements.)
        if let entitlements = buildEntitlements(options: options, profile: profile, appDir: appDir, resolvedBundleID: resolvedBundleID) {
            let data = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
            try data.write(to: workDir.appendingPathComponent("entitlements.plist"))
            // Remember the file for the signer: the zsign call
            // passes its path.
            options.appEntitlementsFile = workDir.appendingPathComponent("entitlements.plist").path
        } else if !options.appEntitlementsFile.isEmpty {
            // A user entitlements file with no isolation/removal to
            // apply is passed through unchanged.
            if !fm.fileExists(atPath: options.appEntitlementsFile) {
                log.info("Entitlements file \(options.appEntitlementsFile) was not found — signing with the profile entitlements instead.")
                options.appEntitlementsFile = ""
            }
        }

        // Tweak injection + load-command removal (Feather's
        // TweakHandler / ZsignHandler.disinject), before signing.
        // The handler also runs when ONLY a bundled-helper option is
        // on (fixFilePicker / blockSandboxEscape /
        // replaceSubstrateWithEllekit with no user tweaks) — those
        // options inject the bundled dylib/.deb on their own.
        let tweakPaths = request.tweakPaths + options.tweakInjections
        if !tweakPaths.isEmpty || !options.injectionFiles.isEmpty
            || options.fixFilePicker || options.blockSandboxEscape
            || options.replaceSubstrateWithEllekit {
            log.info("Injecting tweaks")
            let handler = BruTweakHandler(
                app: appDir, options: options,
                tweakPaths: tweakPaths, resolvedBundleID: resolvedBundleID)
            try await handler.getInputFiles()
        }
        if !options.disInjectionFiles.isEmpty {
            let handler = BruTweakHandler(
                app: appDir, options: options,
                tweakPaths: [], resolvedBundleID: resolvedBundleID)
            try handler.disinject()
        }
    }

    // MARK: - Mach-O SDK patches (v1.0.8)

    /// Feather's _locateMachosAndChangeToSDK26 /
    /// _locateMachosAndChangeForIPhoneDuo: rewrite the main
    /// executable's SDK field (BruMachOPatch — a Swift
    /// reimplementation of Feather's LCPatchMachOForSDK26 /
    /// LCPatchMachOForIPhoneDuo). Liquid Glass first, Duo after.
    /// A missing/unreadable executable is logged, never fatal —
    /// the sign proceeds with the binary as-is.
    private static func applyMachOPatches(options: BruSigningOptions, appDir: URL) {
        guard let executable = Bundle(url: appDir)?.executableURL else {
            SigningLog.shared.info("Could not find the app executable — Mach-O SDK patch skipped.")
            return
        }
        if options.supportLiquidGlass {
            do {
                let messages = try BruMachOPatch.patchSDKFile(at: executable, kind: .sdk26)
                for message in messages {
                    SigningLog.shared.info("Liquid Glass patch: \(message)")
                }
            } catch {
                SigningLog.shared.info("Liquid Glass patch failed: \(error.localizedDescription)")
            }
        }
        if options.supportIPhoneDuo {
            do {
                let messages = try BruMachOPatch.patchSDKFile(at: executable, kind: .iphoneDuo)
                for message in messages {
                    SigningLog.shared.info("iPhone Duo patch: \(message)")
                }
            } catch {
                SigningLog.shared.info("iPhone Duo patch failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Entitlements

    /// Effective entitlements for the signers, or nil when nothing
    /// changes them (user file absent, profile has none, and neither
    /// isolation nor app-group removal is on).
    private static func buildEntitlements(
        options: BruSigningOptions,
        profile: FPProvisioningProfile,
        appDir: URL,
        resolvedBundleID: String
    ) -> NSMutableDictionary? {
        var base: NSMutableDictionary?
        if !options.appEntitlementsFile.isEmpty,
           let dict = NSMutableDictionary(contentsOfFile: options.appEntitlementsFile) {
            base = dict
        } else if !profile.entitlements.isEmpty {
            base = NSMutableDictionary(dictionary: profile.entitlements)
        }
        // v1.0.4 JIT-ready: force get-task-allow = true. When on, a
        // dict is ALWAYS produced (never nil) so the signer
        // receives it — otherwise the zsign call would get no
        // entitlements file at all.
        if options.jitReady {
            let swiftBase: [String: Any]? = base as? [String: Any]
            let merged = bruJITEntitlements(jitReady: true, base: swiftBase, applicationIdentifier: profile.applicationIdentifier) ?? [:]
            base = NSMutableDictionary(dictionary: merged)
            SigningLog.shared.info("JIT-ready: get-task-allow forced on")
        }
        guard let entitlements = base else { return nil }

        var changed = !options.appEntitlementsFile.isEmpty || options.jitReady
        if options.removeAppGroups {
            let key = "com.apple.security.application-groups"
            if entitlements[key] != nil {
                entitlements.removeObject(forKey: key)
                changed = true
                SigningLog.shared.info("Removed App Group entitlements")
            }
        }
        if options.keychainIsolation {
            if isolateKeychainGroups(entitlements: entitlements, bundleID: resolvedBundleID, appDir: appDir) {
                changed = true
            }
        }
        // A user entitlements file must be handed to the signers even
        // when nothing else changed it.
        return changed ? entitlements : (options.appEntitlementsFile.isEmpty ? nil : entitlements)
    }

    /// Re-prefix every keychain group with our team so the profile's
    /// wildcard authorizes them, give the app a unique default
    /// group, and drop groups the cert can't claim (Feather's
    /// _isolateKeychainGroups / _isolatedGroups). Returns true when
    /// the entitlements were changed.
    private static func isolateKeychainGroups(entitlements: NSMutableDictionary, bundleID: String, appDir: URL) -> Bool {
        guard !bundleID.isEmpty,
              let teamId = teamIdentifier(from: entitlements) else { return false }

        var groups = entitlements["keychain-access-groups"] as? [String] ?? []
        if let executable = Bundle(url: appDir)?.executableURL {
            groups += BruMachOEntitlements.keychainAccessGroups(forExecutableAt: executable)
        }

        let isolated = isolatedGroups(groups, teamId: teamId, bundleId: bundleID)
        guard !isolated.isEmpty else { return false }
        entitlements["keychain-access-groups"] = isolated
        SigningLog.shared.info("Isolating keychain to \(isolated.joined(separator: ", "))")
        return true
    }

    private static func isolatedGroups(_ groups: [String], teamId: String, bundleId: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()

        func append(_ group: String) {
            if seen.insert(group).inserted { result.append(group) }
        }

        append("\(teamId).\(bundleId)")

        for group in groups {
            let expanded = group.replacingOccurrences(of: "*", with: bundleId)
            guard let dot = expanded.firstIndex(of: ".") else { continue }
            guard isTeamIdentifier(String(expanded[..<dot])) else { continue }

            let suffix = String(expanded[expanded.index(after: dot)...])
            guard !suffix.isEmpty else { continue }
            append("\(teamId).\(suffix)")
        }

        return result
    }

    private static func teamIdentifier(from entitlements: NSDictionary) -> String? {
        if
            let appId = entitlements["application-identifier"] as? String,
            let team = appId.split(separator: ".").first.map(String.init),
            isTeamIdentifier(team)
        {
            return team
        }
        for group in entitlements["keychain-access-groups"] as? [String] ?? [] {
            if let team = group.split(separator: ".").first.map(String.init), isTeamIdentifier(team) {
                return team
            }
        }
        return nil
    }

    private static func isTeamIdentifier(_ value: String) -> Bool {
        value.count == 10 && value.allSatisfy { $0.isUppercase && $0.isLetter || $0.isNumber }
    }

    // MARK: - Info.plist helpers (Feather's SigningHandler)

    private static func rewritePluginIdentifiers(old oldIdentifier: String, new newIdentifier: String, for app: URL) {
        for bundleURL in enumerateFiles(at: app, where: { $0.hasSuffix(".app") || $0.hasSuffix(".appex") }) {
            let infoPlistURL = bundleURL.appendingPathComponent("Info.plist")
            guard let infoDict = NSDictionary(contentsOf: infoPlistURL)?.mutableCopy() as? NSMutableDictionary else {
                continue
            }
            var didChange = false

            if let oldValue = infoDict["CFBundleIdentifier"] as? String {
                let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
                if oldValue != newValue {
                    infoDict["CFBundleIdentifier"] = newValue
                    didChange = true
                }
            }
            if let oldValue = infoDict["WKCompanionAppBundleIdentifier"] as? String {
                let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
                if oldValue != newValue {
                    infoDict["WKCompanionAppBundleIdentifier"] = newValue
                    didChange = true
                }
            }
            if let extensionDict = (infoDict["NSExtension"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary {
                if
                    let attributes = extensionDict["NSExtensionAttributes"] as? NSMutableDictionary,
                    let oldValue = attributes["WKAppBundleIdentifier"] as? String
                {
                    let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
                    if oldValue != newValue {
                        attributes["WKAppBundleIdentifier"] = newValue
                        didChange = true
                    }
                }
                if let oldValue = extensionDict["NSExtensionFileProviderDocumentGroup"] as? String {
                    let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
                    if oldValue != newValue {
                        extensionDict["NSExtensionFileProviderDocumentGroup"] = newValue
                        didChange = true
                    }
                }
                infoDict["NSExtension"] = extensionDict
            }

            if didChange {
                infoDict.write(to: infoPlistURL, atomically: true)
            }
        }
    }

    private static func modifyLocalesForName(_ name: String, for app: URL) {
        let fm = FileManager.default
        guard let bundles = try? fm.contentsOfDirectory(at: app, includingPropertiesForKeys: nil) else { return }
        for bundleURL in bundles where bundleURL.pathExtension == "lproj" {
            let plistURL = bundleURL.appendingPathComponent("InfoPlist.strings")
            guard
                fm.fileExists(atPath: plistURL.path),
                let dictionary = NSMutableDictionary(contentsOf: plistURL)
            else {
                continue
            }
            dictionary["CFBundleDisplayName"] = name
            _ = dictionary.write(toFile: plistURL.path, atomically: true)
        }
    }

    /// Replacement icon (Feather's _modifyDict for image): resized
    /// copies written into the app root + CFBundleIcons pointing at
    /// them. Asset-catalog (.car) icons cannot be replaced this way
    /// and are left alone (logged).
    private static func replaceAppIcon(iconURL: URL, appDir: URL, infoDict: NSMutableDictionary) {
        #if canImport(UIKit)
        guard let image = UIImage(contentsOfFile: iconURL.path) else {
            SigningLog.shared.info("Could not read the replacement icon — keeping the app's own icon.")
            return
        }
        SigningLog.shared.info("Replacing app icon")
        let sizes = [
            (width: 120, height: 120, name: "BruIcon60x60@2x.png"),
            (width: 152, height: 152, name: "BruIcon76x76@2x~ipad.png"),
        ]
        for size in sizes {
            let resized = resizeImage(image, width: size.width, height: size.height)
            guard let data = resized.pngData() else { continue }
            try? data.write(to: appDir.appendingPathComponent(size.name))
        }
        let cfBundleIcons: [String: Any] = [
            "CFBundlePrimaryIcon": [
                "CFBundleIconFiles": ["BruIcon60x60"],
                "CFBundleIconName": "BruIcon",
            ],
        ]
        let cfBundleIconsIpad: [String: Any] = [
            "CFBundlePrimaryIcon": [
                "CFBundleIconFiles": ["BruIcon60x60", "BruIcon76x76"],
                "CFBundleIconName": "BruIcon",
            ],
        ]
        infoDict["CFBundleIcons"] = cfBundleIcons
        infoDict["CFBundleIcons~ipad"] = cfBundleIconsIpad
        try? infoDict.write(to: appDir.appendingPathComponent("Info.plist"))
        #else
        SigningLog.shared.info("Icon replacement needs UIKit — keeping the app's own icon.")
        #endif
    }

    #if canImport(UIKit)
    private static func resizeImage(_ image: UIImage, width: Int, height: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }
    #endif

    private static func removeWatchIfNeeded(for app: URL) {
        let fm = FileManager.default
        let watchDir = app.appendingPathComponent("Watch")
        guard fm.fileExists(atPath: watchDir.path) else { return }
        guard let contents = try? fm.contentsOfDirectory(at: watchDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
        for item in contents where item.pathExtension == "app" {
            let infoPlist = item.appendingPathComponent("Info.plist")
            if !fm.fileExists(atPath: infoPlist.path) {
                try? fm.removeItem(at: item)
            }
        }
    }

    private static func locateCodeSignatureDirectories(for app: URL) -> [URL] {
        enumerateFiles(at: app, where: { $0.hasSuffix("_CodeSignature") })
    }

    private static func enumerateFiles(at base: URL, where predicate: (String) -> Bool) -> [URL] {
        guard let fileEnum = FileManager.default.enumerator(atPath: base.path) else {
            return []
        }
        var results: [URL] = []
        for case let relativePath as String in fileEnum {
            if predicate(relativePath) {
                results.append(base.appendingPathComponent(relativePath))
            }
        }
        return results
    }

    // MARK: - Result helpers

    private static func signedFileName(for info: BruIpaInfo) -> String {
        let stem = info.displayName.isEmpty ? "signed" : info.displayName
        let safe = stem.replacingOccurrences(of: "/", with: "_")
        // v1.1.2: keep the source package's extension — signing a
        // .tipa must produce a .tipa, not silently convert it to
        // .ipa. info.fileName is the original package name (readAppInfo
        // only mutates displayName/bundleID/version), so its extension
        // is the source's; anything else falls back to the default.
        let ext = BruInstallablePackage.packageExtension(of: info.fileName)
        let packageExt = BruInstallablePackage.extensions.contains(ext)
            ? ext : BruInstallablePackage.defaultExtension
        let base = "\(safe)-signed.\(packageExt)"
        let fm = FileManager.default
        var name = base
        var n = 2
        while fm.fileExists(atPath: BruCertificateStore.signedDir.appendingPathComponent(name).path) {
            name = "\(safe)-signed-\(n).\(packageExt)"
            n += 1
        }
        return name
    }

    /// Display name / bundle ID / version as they stand in the
    /// (modified, signed) .app — the record must name the app that
    /// was actually produced, not the pre-modify .ipa.
    private static func readAppInfo(appDir: URL, fallback: BruIpaInfo) -> BruIpaInfo {
        var info = fallback
        guard let plist = NSDictionary(contentsOf: appDir.appendingPathComponent("Info.plist")) as? [String: Any] else {
            return info
        }
        if let name = plist["CFBundleDisplayName"] as? String, !name.isEmpty {
            info.displayName = name
        } else if let name = plist["CFBundleName"] as? String, !name.isEmpty {
            info.displayName = name
        }
        if let id = plist["CFBundleIdentifier"] as? String { info.bundleID = id }
        if let version = plist["CFBundleShortVersionString"] as? String { info.version = version }
        return info
    }

    /// Recursively find the first *.app directory under `root`.
    static func findAppBundle(under root: URL) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return nil
        }
        for case let url as URL in enumerator {
            if url.pathExtension == "app" {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    return url
                }
            }
        }
        return nil
    }
}

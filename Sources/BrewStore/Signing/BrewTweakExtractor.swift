// BruTweakExtractor.swift
//
// BrewStore — tweak extraction. Written for BrewStore v1.0.0 (not a
// verbatim copy).
//
// Feather's TweakExtractor.swift was NOT copied: it depends on the
// `Zip` library (Zip.unzipFile), which BrewStore does not vendor.
// This is the small extractor the task specifies instead: it pulls
// injectable artifacts (.dylib / .framework / .bundle / .appex)
// out of an existing .app bundle or a .zip/.ipa archive using
// BrewStore's own ZipArchive reader + CZlib inflate, and lists the
// contents of a .deb via BruAR (extraction itself is
// BruDebExtractor's job). Callers own the returned work dir and
// must clean it up.
//
// Feather copyright is kept on the adapted analyzer/handler files;
// this file is BrewStore-native, so it carries no Feather header.

import Foundation

/// A single injectable artifact discovered inside an app or archive.
struct BruTweakCandidate: Identifiable, Equatable {
    let id = UUID()
    /// On-disk location (inside a temp work dir for archive scans,
    /// or inside the app for library scans).
    let url: URL
    /// File/bundle name, e.g. `Reveal.dylib` or `Orion.framework`.
    let name: String
    let type: BruTweakType
    let size: Int64
    /// Path relative to the scanned `.app`, for display/disambiguation.
    let relativePath: String
    /// Containing folder relative to the app/archive root ("" means the root).
    let folder: String

    static func == (lhs: BruTweakCandidate, rhs: BruTweakCandidate) -> Bool {
        lhs.id == rhs.id
    }
}

enum BruTweakExtractorError: Error, LocalizedError {
    case payloadNotFound
    case extractionFailed(String)

    var errorDescription: String? {
        switch self {
        case .payloadNotFound:
            return "No .app was found inside the archive."
        case .extractionFailed(let message):
            return message
        }
    }
}

enum BruTweakExtractor {
    private static let _fm = FileManager.default

    /// File/bundle extensions considered injectable tweak material.
    /// `.appex` is an app extension (placed in PlugIns/), the rest
    /// are dylib/deb/framework/bundle tweaks.
    private static let _injectableExtensions: Set<String> = ["dylib", "framework", "bundle", "deb", "appex"]

    // MARK: - Public entry points

    /// Scans an already-extracted `.app` directory (e.g. a Library app). Nothing to clean up.
    static func candidates(inApp appURL: URL) -> [BruTweakCandidate] {
        _scan(appURL, appRoot: appURL)
    }

    /// Scans a .zip / .ipa archive: extracts it into `workDir` and
    /// returns the injectable artifacts inside. The caller owns
    /// `workDir` and must remove it afterwards.
    static func candidates(inArchive archiveURL: URL, workDir: URL) throws -> [BruTweakCandidate] {
        guard let data = try? Data(contentsOf: archiveURL),
              // Strict limits on purpose: tweak zips are small.
              let entries = try? ZipArchive.parse(zipData: data, limits: .strict) else {
            throw BruTweakExtractorError.extractionFailed("Could not read \(archiveURL.lastPathComponent) as a zip archive.")
        }
        try _fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        for entry in entries {
            guard !entry.path.hasSuffix("/") else { continue }
            guard let entryData = try? ZipArchive.decode(entry) else { continue }
            let dest = workDir.appendingPathComponent(entry.path)
            try? _fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? entryData.write(to: dest, options: .atomic)
        }
        // Find the .app (Payload/*.app for an .ipa, or *.app at root).
        let appURL = BruSignEngine.findAppBundle(under: workDir)
        guard let appURL else { throw BruTweakExtractorError.payloadNotFound }
        var out = _scan(appURL, appRoot: appURL)
        // A tweak .zip has no .app — its injectables sit at the root.
        if out.isEmpty {
            out = _scan(workDir, appRoot: workDir)
        }
        return out
    }

    /// Lists the injectable contents of a .deb without unpacking its
    /// data payload into the app: returns the install paths (for
    /// display) plus counts. Full extraction is BruDebExtractor's job.
    static func debContents(debURL: URL, workDir: URL) async -> (paths: [String], dylibs: Int, frameworks: Int, bundles: Int, substrate: Bool)? {
        guard let tree = try? await BruDebExtractor.extractDataTree(debURL: debURL, workDir: workDir) else {
            return nil
        }
        return BruDebExtractor.scanDataTree(tree)
    }

    // MARK: - Scan

    private static func _scan(_ root: URL, appRoot: URL) -> [BruTweakCandidate] {
        var out: [BruTweakCandidate] = []
        guard let en = _fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]) else {
            return out
        }
        for case let url as URL in en {
            let ext = url.pathExtension.lowercased()
            guard _injectableExtensions.contains(ext) else { continue }
            var isDir: ObjCBool = false
            guard _fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            // Files (.dylib/.deb) and bundles (.framework/.bundle/.appex)
            // are both candidates; a lone directory with another
            // extension is not.
            if isDir.boolValue && (ext == "dylib" || ext == "deb") { continue }
            if !isDir.boolValue && (ext == "framework" || ext == "bundle" || ext == "appex") { continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            let rel = url.path.replacingOccurrences(of: appRoot.path + "/", with: "")
            let folder = (rel as NSString).deletingLastPathComponent
            out.append(BruTweakCandidate(
                url: url,
                name: url.lastPathComponent,
                type: BruTweakType.fromFileName(url.lastPathComponent),
                size: size,
                relativePath: rel,
                folder: folder == "." ? "" : folder
            ))
            // Don't descend into a bundle we already listed.
            if isDir.boolValue { en.skipDescendants() }
        }
        out.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return out
    }
}

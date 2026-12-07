// BruAppExtensionEnumerator.swift
//
// BrewStore — list the .appex bundles inside an app. Ported from
// Feather's AppExtensionEnumerator.swift (GPL-3.0, credit Feather),
// renamed AppExtensionEnumerator -> BruAppExtensionEnumerator.
// Foundation only.
//
// Feather's third method (appexNames(for: AppInfoPresentable)) is
// NOT ported: it depends on Feather's Core Data Storage, which
// BrewStore does not have. Callers pass the .app directory.

import Foundation

enum BruAppExtensionEnumerator {
    /// Returns the appex bundle names (e.g. "MyWidget.appex") inside an app bundle's
    /// PlugIns and Extensions directories. Mirrors BruTweakHandler's extension discovery.
    static func appexNames(in appBundle: URL) -> [String] {
        appexBundles(in: appBundle).map { $0.lastPathComponent }
    }

    static func appexBundles(in appBundle: URL) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []

        for sub in ["PlugIns", "Extensions"] {
            let directory = appBundle.appendingPathComponent(sub)
            guard fm.fileExists(atPath: directory.path) else { continue }

            guard let contents = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            result.append(contentsOf: contents.filter {
                $0.pathExtension.lowercased() == "appex" && $0.hasDirectoryPath
            })
        }

        return result
    }
}

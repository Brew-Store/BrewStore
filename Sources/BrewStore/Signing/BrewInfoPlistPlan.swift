// BruInfoPlistPlan.swift
//
// BrewStore — Info.plist changes the signer applies. Ported from
// Feather's InfoPlistPlan.swift (GPL-3.0, credit Feather), adapted
// to BruSigningOptions (non-optional strings, Bru enums).
//
// Everything signing writes into an app's Info.plist, so the editor
// can show the same changes the signer applies. Foundation only —
// host-testable with BruModels.swift + BruSigningOptions.swift.

import Foundation

/// The Info.plist keys BruSigningOptions manages, and the order
/// they apply in (managed changes, then managed removals, then the
/// user's overrides, then the user's removals — overrides win).
enum BruInfoPlistPlan {
    static func managedChanges(for options: BruSigningOptions) -> [String: Any] {
        var changes: [String: Any] = [:]

        if options.fileSharing { changes["UISupportsDocumentBrowser"] = true }
        if options.itunesFileSharing { changes["UIFileSharingEnabled"] = true }
        if options.proMotion { changes["CADisableMinimumFrameDurationOnPhone"] = true }
        if options.gameMode { changes["GCSupportsGameMode"] = true }
        if options.ipadFullscreen { changes["UIRequiresFullScreen"] = true }

        if options.appAppearance != .default {
            changes["UIUserInterfaceStyle"] = options.appAppearance.rawValue
        }
        if options.minimumAppRequirement != .default {
            changes["MinimumOSVersion"] = options.minimumAppRequirement.rawValue
        }

        if options.disableLiquidGlass { changes["UIDesignRequiresCompatibility"] = true }
        if options.supportLiquidGlass { changes["UIDesignRequiresCompatibility"] = false }

        if !options.appIdentifier.isEmpty {
            changes["CFBundleIdentifier"] = options.appIdentifier
        }
        if !options.appName.isEmpty {
            changes["CFBundleDisplayName"] = options.appName
            changes["CFBundleName"] = options.appName
        }
        if !options.appVersion.isEmpty {
            changes["CFBundleShortVersionString"] = options.appVersion
            changes["CFBundleVersion"] = options.appVersion
        }

        return changes
    }

    static func managedRemovals(for options: BruSigningOptions) -> [String] {
        // The device allowlist would pin the app to the models it shipped for.
        var keys = ["UISupportedDevices"]
        if options.removeURLScheme { keys.append("CFBundleURLTypes") }
        return keys
    }

    /// Apply managed changes + removals, then the user's overrides
    /// (which win), then the user's removals, to the dictionary.
    static func apply(_ options: BruSigningOptions, to dictionary: NSMutableDictionary) {
        for (key, value) in managedChanges(for: options) {
            dictionary[key] = value
        }
        for key in managedRemovals(for: options) {
            dictionary.removeObject(forKey: key)
        }
        for (key, value) in options.infoPlistOverrides {
            dictionary[key] = value
        }
        for key in options.infoPlistRemovals {
            dictionary.removeObject(forKey: key)
        }
    }

    /// How many managed + user changes this options set makes to the
    /// given original plist — for the editor's "N changes" line.
    static func changeCount(for options: BruSigningOptions, original: [String: Any]) -> Int {
        var count = 0
        for (key, value) in managedChanges(for: options) {
            if (original[key] as? NSObject) != (value as? NSObject) { count += 1 }
        }
        for key in managedRemovals(for: options) where original[key] != nil { count += 1 }
        for key in options.infoPlistOverrides.keys where original[key] == nil { count += 1 }
        for key in options.infoPlistRemovals where original[key] != nil { count += 1 }
        return count
    }
}

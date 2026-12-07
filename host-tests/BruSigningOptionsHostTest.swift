// BruSigningOptionsHostTest.swift
//
// BrewStore — host test for the signing-options wiring.
// Plain swiftc, Foundation only (+ a test-only SwiftUI stub, see
// SwiftUIStub.swift — BruModels.swift imports SwiftUI for Color,
// which does not exist on Linux).
//
// Run (from host-tests/):
//   ./run-host-tests.sh
// (run-host-tests.sh copies this file to main.swift for the compile:
// swiftc only allows top-level code in a file named main.swift.)
// or manually:
//   swiftc -emit-module -module-name SwiftUI -o SwiftUI.swiftmodule \
//       -c -o SwiftUI.o SwiftUIStub.swift
//   cp BruSigningOptionsHostTest.swift /tmp/main.swift
//   swiftc -I . ../../Sources/BrewStore/BruModels.swift \
//       ../../Sources/BrewStore/Signing/BruSigningOptions.swift \
//       /tmp/main.swift SwiftUI.o -o /tmp/bru-options-test
//   /tmp/bru-options-test
//
// Checks:
//   1. BruSigningOptions with EVERY field set to a non-default value
//      round-trips through JSON exactly.
//   2. BruSigningPreset round-trips.
//   3. BruLibraryApp with signingOptions round-trips.
//   4. fromLibraryApp fills identity from the library app when blank,
//      keeps per-app options when present, and applies displayNames.
//   5. resolvedTweakPaths returns only enabled + local tweak paths.
//   6. resolvedBundleID precedence + PPQ transform.
//   7. unappliedOptions is empty in v1.0.8 (honesty list) /
//      flowLevelOptions non-empty.

import Foundation

var passed = 0
var failed = 0

func check(_ name: String, _ condition: Bool) {
    if condition {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(name)")
    }
}

func checkEqual<T: Equatable>(_ name: String, _ lhs: T, _ rhs: T) {
    check(name, lhs == rhs)
}

// MARK: - 1. Full non-default options round-trip

var options = BruSigningOptions.default
options.appName = "Renamed App"
options.appVersion = "9.9"
options.appIdentifier = "com.example.renamed"
options.appEntitlementsFile = "/tmp/test.entitlements"
options.appAppearance = .dark
options.minimumAppRequirement = .ios15
options.signingOption = .modifyOnly
options.injectPath = .rpath
options.injectFolder = .frameworks
options.ppqString = "ZZ9"
options.ppqProtection = .bruStore
options.identifiers = ["com.example.old": "com.example.new"]
options.displayNames = ["Old Name": "New Name"]
options.injectionFiles = ["/tmp/a.dylib", "/tmp/b.deb"]
options.disInjectionFiles = ["@rpath/Old.dylib"]
options.removeFiles = ["Watch/", "Extra.txt"]
options.fileSharing = true
options.itunesFileSharing = true
options.proMotion = true
options.gameMode = true
options.ipadFullscreen = true
options.removeURLScheme = true
options.removeProvisioning = false
options.changeLanguageFilesForCustomDisplayName = true
options.injectIntoExtensions = true
options.keychainIsolation = true
options.fixFilePicker = true
options.blockSandboxEscape = true
options.removeAppGroups = true
options.tweakInjections = ["/tmp/tweak.dylib"]
options.infoPlistOverrides = ["CFBundleURLTypes": "gone", "CustomKey": "CustomValue"]
options.infoPlistRemovals = ["UISupportedDevices", "CFBundleURLTypes"]
options.supportLiquidGlass = true
options.disableLiquidGlass = true
options.supportIPhoneDuo = true
options.replaceSubstrateWithEllekit = true
options.post_installAppAfterSigned = false
options.post_deleteAppAfterSigned = true

do {
    let data = try JSONEncoder().encode(options)
    let decoded = try JSONDecoder().decode(BruSigningOptions.self, from: data)
    checkEqual("options round-trip (all fields)", decoded, options)
    check("options JSON is non-empty", !data.isEmpty)
} catch {
    check("options round-trip (encode/decode threw: \(error))", false)
}

// Defaults round-trip too.
do {
    let data = try JSONEncoder().encode(BruSigningOptions.default)
    let decoded = try JSONDecoder().decode(BruSigningOptions.self, from: data)
    checkEqual("default options round-trip", decoded, BruSigningOptions.default)
} catch {
    check("default options round-trip (threw: \(error))", false)
}

// MARK: - 2. Preset round-trip

let preset = BruSigningPreset(id: "preset-1", name: "Test Preset", options: options)
do {
    let data = try JSONEncoder().encode(preset)
    let decoded = try JSONDecoder().decode(BruSigningPreset.self, from: data)
    checkEqual("preset round-trip", decoded, preset)
} catch {
    check("preset round-trip (threw: \(error))", false)
}

// MARK: - 3. Library app with signingOptions round-trip

let libraryApp = BruLibraryApp(
    id: "app-1",
    name: "Test App",
    bundleID: "com.example.testapp",
    version: "1.2.3",
    fileName: "TestApp.ipa",
    isSigned: false,
    expiryDate: Date(timeIntervalSince1970: 1_800_000_000),
    iconFileName: "app-1-icon.png",
    dateAdded: Date(timeIntervalSince1970: 1_700_000_000),
    sourceName: "Test Source",
    selectedTweakIDs: ["tweak-1", "tweak-2"],
    signingOptions: options
)
do {
    let data = try JSONEncoder().encode(libraryApp)
    let decoded = try JSONDecoder().decode(BruLibraryApp.self, from: data)
    checkEqual("library app round-trip", decoded, libraryApp)
    checkEqual("library app signingOptions survive", decoded.signingOptions, options)
} catch {
    check("library app round-trip (threw: \(error))", false)
}

// MARK: - 4. fromLibraryApp

let defaults = BruSigningOptions.default
let resolved = BruSigningOptions.fromLibraryApp(libraryApp, defaults: defaults)
checkEqual("fromLibraryApp keeps per-app options", resolved.appName, "Renamed App")
checkEqual("fromLibraryApp keeps per-app identifier", resolved.appIdentifier, "com.example.renamed")

var plainApp = libraryApp
plainApp.signingOptions = nil
plainApp.name = "Plain App"
plainApp.version = "2.0"
plainApp.bundleID = "com.example.plain"
let resolvedPlain = BruSigningOptions.fromLibraryApp(plainApp, defaults: defaults)
checkEqual("fromLibraryApp fills name from app", resolvedPlain.appName, "Plain App")
checkEqual("fromLibraryApp fills version from app", resolvedPlain.appVersion, "2.0")
checkEqual("fromLibraryApp fills bundle ID from app", resolvedPlain.appIdentifier, "com.example.plain")
checkEqual("fromLibraryApp keeps defaults otherwise", resolvedPlain.signingOption, defaults.signingOption)

// displayNames rename: keyed by the app's CURRENT display name.
var renameDefaults = BruSigningOptions.default
renameDefaults.displayNames = ["Plain App": "Display Renamed"]
let resolvedRename = BruSigningOptions.fromLibraryApp(plainApp, defaults: renameDefaults)
checkEqual("fromLibraryApp applies displayNames", resolvedRename.appName, "Display Renamed")

// MARK: - 5. resolvedTweakPaths

func makeTweak(id: String, enabled: Bool, local: Bool) -> BruTweak {
    BruTweak(
        id: id, name: "Tweak \(id)", bundleID: "com.example.\(id)", version: "1.0",
        downloadURL: nil, iconURL: nil, description: "", tweakType: .dylib,
        category: "", sourceID: "", sourceName: "",
        localFileName: local ? "\(id).dylib" : nil, size: 100, isEnabled: enabled
    )
}
let selected = [
    makeTweak(id: "a", enabled: true, local: true),
    makeTweak(id: "b", enabled: false, local: true),
    makeTweak(id: "c", enabled: true, local: false),
    makeTweak(id: "d", enabled: true, local: true),
]
let paths = BruSigningOptions.default.resolvedTweakPaths(tweaks: selected)
checkEqual("resolvedTweakPaths count (enabled + local only)", paths.count, 2)
check("resolvedTweakPaths contains a", paths.contains { $0.hasSuffix("a.dylib") })
check("resolvedTweakPaths contains d", paths.contains { $0.hasSuffix("d.dylib") })
check("resolvedTweakPaths excludes disabled b", !paths.contains { $0.contains("b.dylib") })
check("resolvedTweakPaths excludes remote c", !paths.contains { $0.contains("c.dylib") })
checkEqual("resolvedTweakPaths empty for none", BruSigningOptions.default.resolvedTweakPaths(tweaks: []).count, 0)

// MARK: - 6. resolvedBundleID + PPQ

var idOptions = BruSigningOptions.default
idOptions.identifiers = ["com.example.app": "com.example.mapped"]
checkEqual("resolvedBundleID identifiers mapping wins",
           idOptions.resolvedBundleID(original: "com.example.app"), "com.example.mapped")

var explicitOptions = BruSigningOptions.default
explicitOptions.appIdentifier = "com.example.explicit"
checkEqual("resolvedBundleID explicit identifier wins",
           explicitOptions.resolvedBundleID(original: "com.example.app"), "com.example.explicit")

var ppqOptions = BruSigningOptions.default
ppqOptions.ppqProtection = .feather
ppqOptions.ppqString = "AN0X1"
checkEqual("resolvedBundleID PPQ feather appends string",
           ppqOptions.resolvedBundleID(original: "com.example.app"), "com.example.app.AN0X1")

var bruPPQ = BruSigningOptions.default
bruPPQ.ppqProtection = .bruStore
bruPPQ.ppqString = "ZZ9"
let bruTransformed = bruPPQ.resolvedBundleID(original: "com.example.app")
check("resolvedBundleID PPQ bruStore transforms + appends",
      bruTransformed.hasSuffix(".ZZ9") && bruTransformed != "com.example.app.ZZ9")

var offOptions = BruSigningOptions.default
offOptions.ppqProtection = .disabled
checkEqual("resolvedBundleID PPQ disabled keeps original",
           offOptions.resolvedBundleID(original: "com.example.app"), "com.example.app")

checkEqual("ppqTransform 3-part id re-roots to bru",
           BruSigningOptions.ppqTransform("com.example.app"), "bru.example.app")
checkEqual("ppqTransform 2-part id prefixes bru",
           BruSigningOptions.ppqTransform("example.app"), "bru.example.app")
checkEqual("ppqTransform 1-part id becomes bru.app",
           BruSigningOptions.ppqTransform("myapp"), "bru.app.myapp")
checkEqual("ppqTransform rewrites google",
           BruSigningOptions.ppqTransform("com.google.app"), "bru.bru.app")

// MARK: - 7. Honesty lists
//
// v1.0.8: unappliedOptions is EMPTY — every option that used to be
// listed there is now applied (fixFilePicker, blockSandboxEscape,
// replaceSubstrateWithEllekit, supportLiquidGlass Mach-O half,
// supportIPhoneDuo) or removed (dynamicProtection). The list is kept
// as the honesty hook for future stored-only options; see
// BruSigningOptionsV108HostTest for the per-toggle coverage.
check("unappliedOptions is empty in v1.0.8", BruSigningOptions.unappliedOptions.isEmpty)
for name in ["dynamicProtection", "fixFilePicker", "blockSandboxEscape", "replaceSubstrateWithEllekit", "supportLiquidGlass", "supportIPhoneDuo"] {
    check("unappliedOptions does not list \(name)",
          !BruSigningOptions.unappliedOptions.contains { $0.hasPrefix(name) })
}
check("flowLevelOptions names post_installAppAfterSigned",
      BruSigningOptions.flowLevelOptions.contains { $0.hasPrefix("post_installAppAfterSigned") })
check("flowLevelOptions names post_deleteAppAfterSigned",
      BruSigningOptions.flowLevelOptions.contains { $0.hasPrefix("post_deleteAppAfterSigned") })

// MARK: - Summary

print("BruSigningOptionsHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

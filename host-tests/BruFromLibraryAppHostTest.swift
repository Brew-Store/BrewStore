// BruFromLibraryAppHostTest.swift
//
// BrewStore v1.0.3 host test — BruSigningOptions.fromLibraryApp
// seeding (BruSigningOptions.swift:60).
//
// The existing BruSigningOptionsHostTest covers the basic cases
// (keeps per-app options, fills identity, displayNames rename).
// This file proves the FULL-field contract: for a library app with
// nil signingOptions, EVERY field of the result comes from the
// passed defaults (engine, PPQ, post-sign flags, appearance,
// minimum iOS, …) with only the blank identity fields filled from
// the app; for an app with stored options, the stored values win
// wholesale.
//
// Run (from host-tests/):
//   ./run-host-tests.sh
// (Compiles against BruModels.swift + BruSigningModels.swift +
// BruSigningOptions.swift + ZipArchive.swift + ZipInflate.swift,
// as in BruSigningOptionsHostTest.swift.)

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

/// Every field set to a non-default value, except the three identity
/// fields, which stay blank so fromLibraryApp must fill them from
/// the app. (Field list mirrors BruSigningOptionsHostTest §1.)
func nonDefaultOptions() -> BruSigningOptions {
    var options = BruSigningOptions.default
    options.appName = ""
    options.appVersion = ""
    options.appIdentifier = ""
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
    return options
}

func plainApp() -> BruLibraryApp {
    BruLibraryApp(
        id: "app-seed",
        name: "Seed App",
        bundleID: "com.example.seed",
        version: "4.5.6",
        fileName: "SeedApp.ipa",
        isSigned: false,
        expiryDate: nil,
        iconFileName: nil,
        dateAdded: Date(timeIntervalSince1970: 1_700_000_000),
        sourceName: "Test Source",
        selectedTweakIDs: [],
        signingOptions: nil
    )
}

// MARK: - 1. Nil signingOptions: every field comes from defaults

let defaults = nonDefaultOptions()
let seeded = BruSigningOptions.fromLibraryApp(plainApp(), defaults: defaults)
var expected = defaults
expected.appName = "Seed App"
expected.appVersion = "4.5.6"
expected.appIdentifier = "com.example.seed"
checkEqual("fromLibraryApp nil options: full struct equals defaults + app identity",
           seeded, expected)

// The fields the v1.0.3 task names explicitly, spelled out:
checkEqual("seeded keeps defaults fileSharing", seeded.fileSharing, true)
checkEqual("seeded keeps defaults ppqString", seeded.ppqString, "ZZ9")
checkEqual("seeded keeps defaults ppqProtection", seeded.ppqProtection, .bruStore)
checkEqual("seeded keeps defaults post_installAppAfterSigned",
           seeded.post_installAppAfterSigned, false)
checkEqual("seeded keeps defaults post_deleteAppAfterSigned",
           seeded.post_deleteAppAfterSigned, true)
checkEqual("seeded keeps defaults appAppearance", seeded.appAppearance, .dark)
checkEqual("seeded keeps defaults minimumAppRequirement",
           seeded.minimumAppRequirement, .ios15)
checkEqual("seeded keeps defaults signingOption", seeded.signingOption, .modifyOnly)
checkEqual("seeded keeps defaults injectPath", seeded.injectPath, .rpath)
checkEqual("seeded keeps defaults injectFolder", seeded.injectFolder, .frameworks)
checkEqual("seeded keeps defaults identifiers",
           seeded.identifiers, ["com.example.old": "com.example.new"])
checkEqual("seeded keeps defaults tweakInjections",
           seeded.tweakInjections, ["/tmp/tweak.dylib"])
checkEqual("seeded keeps defaults infoPlistOverrides",
           seeded.infoPlistOverrides,
           ["CFBundleURLTypes": "gone", "CustomKey": "CustomValue"])
checkEqual("seeded fills appName from app", seeded.appName, "Seed App")
checkEqual("seeded fills appVersion from app", seeded.appVersion, "4.5.6")
checkEqual("seeded fills appIdentifier from app", seeded.appIdentifier, "com.example.seed")

// MARK: - 2. Defaults with their own identity: app does not override

var namedDefaults = nonDefaultOptions()
namedDefaults.appName = "Default Name"
namedDefaults.appVersion = "0.1"
namedDefaults.appIdentifier = "com.example.default"
let seededNamed = BruSigningOptions.fromLibraryApp(plainApp(), defaults: namedDefaults)
checkEqual("fromLibraryApp keeps defaults identity when non-blank",
           seededNamed, namedDefaults)
checkEqual("seededNamed keeps defaults appName", seededNamed.appName, "Default Name")

// MARK: - 3. Stored options: returned wholesale

var stored = nonDefaultOptions()
stored.appName = "Stored App"
stored.appVersion = "7.7"
stored.appIdentifier = "com.example.stored"
var storedApp = plainApp()
storedApp.signingOptions = stored
let resolvedStored = BruSigningOptions.fromLibraryApp(storedApp, defaults: defaults)
checkEqual("fromLibraryApp stored options returned exactly", resolvedStored, stored)
checkEqual("stored keeps its fileSharing", resolvedStored.fileSharing, true)
checkEqual("stored keeps its PPQ", resolvedStored.ppqString, "ZZ9")
checkEqual("stored keeps its post_install flag",
           resolvedStored.post_installAppAfterSigned, false)
checkEqual("stored keeps its post_delete flag",
           resolvedStored.post_deleteAppAfterSigned, true)

// MARK: - 4. Stored options with blank identity: filled from the app,
// everything else still from the stored options

var blankStored = nonDefaultOptions()
blankStored.appName = ""
blankStored.appVersion = ""
blankStored.appIdentifier = ""
var blankStoredApp = plainApp()
blankStoredApp.signingOptions = blankStored
let resolvedBlank = BruSigningOptions.fromLibraryApp(blankStoredApp, defaults: defaults)
var expectedBlank = blankStored
expectedBlank.appName = "Seed App"
expectedBlank.appVersion = "4.5.6"
expectedBlank.appIdentifier = "com.example.seed"
checkEqual("fromLibraryApp blank stored identity filled from app",
           resolvedBlank, expectedBlank)

// MARK: - 5. displayNames rename keeps every other default field

var renameDefaults = nonDefaultOptions()
renameDefaults.displayNames = ["Seed App": "Display Renamed"]
let renamed = BruSigningOptions.fromLibraryApp(plainApp(), defaults: renameDefaults)
var expectedRename = renameDefaults
expectedRename.appName = "Display Renamed"
expectedRename.appVersion = "4.5.6"
expectedRename.appIdentifier = "com.example.seed"
checkEqual("fromLibraryApp displayNames rename keeps all other defaults",
           renamed, expectedRename)

// MARK: - Summary

print("BruFromLibraryAppHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

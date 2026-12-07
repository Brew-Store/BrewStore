// BruJITHostTest.swift
//
// BrewStore — host test for the v1.0.4 JIT helpers in
// Sources/BrewStore/Signing/BruJITSupport.swift (compiled REAL, no
// mirrors) plus the BruSigningOptions `jitReady` Codable regression
// test (compiled against the REAL BruModels.swift via the SwiftUI
// stub, same pattern as BruSigningOptionsHostTest.swift).
//
// Run (from host-tests/):
//   ./run-host-tests.sh
// (run-host-tests.sh copies this file to main.swift for the compile:
// swiftc only allows top-level code in a file named main.swift.)
//
// Checks:
//   1. bruHasGetTaskAllow: Bool / NSNumber / missing / wrong-type.
//   2. bruJITEligibility: per-reason gates + check-order priority.
//   3. bruJITScript: legacy vs universal vs none (TXM present /
//      absent / unknown).
//   4. bruDDIDownloadItems + BruDDIMountMethod.current: 3-file
//      personalized vs 5-file cryptex, names, doronz88 URLs.
//   5. bruPairingExportFileName: sanitising + fallback.
//   6. bruJITEntitlements: jitReady off passthrough, on forces
//      get-task-allow, nil-base minimal dict.
//   7. BruJITFailure.message: EXACT strings (plan §5) + detail
//      containment rules; bruJITSuccessMessage wording.
//   8. Codable regression (RELEASE-BLOCKING if it fails): a
//      v1.0.3-era BruSigningOptions JSON with NO `jitReady` key
//      must still decode with jitReady == false and all other
//      fields intact; `"jitReady": true` decodes true; encode →
//      decode round-trip preserves jitReady.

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

/// [String: Any] equality (dictionaries are not Equatable).
func dictsEqual(_ a: [String: Any]?, _ b: [String: Any]?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (x?, y?): return NSDictionary(dictionary: x).isEqual(to: y)
    default: return false
    }
}

// MARK: - 1. bruHasGetTaskAllow

func entitlementsDict(_ value: Any) -> [String: Any] {
    ["Entitlements": ["get-task-allow": value]]
}

checkEqual("get-task-allow Bool true", bruHasGetTaskAllow(entitlementsDict(true)), true)
checkEqual("get-task-allow Bool false", bruHasGetTaskAllow(entitlementsDict(false)), false)
checkEqual("get-task-allow NSNumber 1", bruHasGetTaskAllow(entitlementsDict(NSNumber(value: 1))), true)
checkEqual("get-task-allow NSNumber 0", bruHasGetTaskAllow(entitlementsDict(NSNumber(value: 0))), false)
checkEqual("missing Entitlements key", bruHasGetTaskAllow([:]), false)
checkEqual("missing get-task-allow key", bruHasGetTaskAllow(["Entitlements": [:] as [String: Any]]), false)
checkEqual("get-task-allow String \"true\"", bruHasGetTaskAllow(entitlementsDict("true")), false)

// MARK: - 2. bruJITEligibility

func allGood(osMajor: Int, osMinor: Int) -> BruJITBlockReason? {
    bruJITEligibility(osMajor: osMajor, osMinor: osMinor,
                      signedByBrewStore: true, hasGetTaskAllow: true, pairingFilePresent: true)
}

checkEqual("eligibility iOS 17.3 -> osTooOld",
           bruJITEligibility(osMajor: 17, osMinor: 3, signedByBrewStore: true,
                             hasGetTaskAllow: true, pairingFilePresent: true), .osTooOld)
checkEqual("eligibility iOS 17.4 all-good -> nil", allGood(osMajor: 17, osMinor: 4), nil)
checkEqual("eligibility iOS 18.x all-good -> nil", allGood(osMajor: 18, osMinor: 5), nil)
checkEqual("eligibility iOS 26.x all-good -> nil", allGood(osMajor: 26, osMinor: 3), nil)
checkEqual("eligibility iOS 27.x all-good -> nil", allGood(osMajor: 27, osMinor: 1), nil)
checkEqual("eligibility unsigned app -> notSignedByBrewStore",
           bruJITEligibility(osMajor: 17, osMinor: 4, signedByBrewStore: false,
                             hasGetTaskAllow: true, pairingFilePresent: true), .notSignedByBrewStore)
checkEqual("eligibility no get-task-allow -> noGetTaskAllow",
           bruJITEligibility(osMajor: 17, osMinor: 4, signedByBrewStore: true,
                             hasGetTaskAllow: false, pairingFilePresent: true), .noGetTaskAllow)
checkEqual("eligibility no pairing file -> noPairingFile",
           bruJITEligibility(osMajor: 17, osMinor: 4, signedByBrewStore: true,
                             hasGetTaskAllow: true, pairingFilePresent: false), .noPairingFile)
// Order: several failures at once returns the FIRST in check order
// (os -> signed -> get-task-allow -> pairing file).
checkEqual("eligibility order: os + unsigned + no GTA + no pairing -> osTooOld",
           bruJITEligibility(osMajor: 17, osMinor: 3, signedByBrewStore: false,
                             hasGetTaskAllow: false, pairingFilePresent: false), .osTooOld)
checkEqual("eligibility order: unsigned + no GTA + no pairing -> notSignedByBrewStore",
           bruJITEligibility(osMajor: 27, osMinor: 0, signedByBrewStore: false,
                             hasGetTaskAllow: false, pairingFilePresent: false), .notSignedByBrewStore)
checkEqual("eligibility order: no GTA + no pairing -> noGetTaskAllow",
           bruJITEligibility(osMajor: 18, osMinor: 0, signedByBrewStore: true,
                             hasGetTaskAllow: false, pairingFilePresent: false), .noGetTaskAllow)

// MARK: - 3. bruJITScript

checkEqual("script TXM + DolphiniOS -> legacy",
           bruJITScript(forBundleID: "me.oatmealdome.dolphinios", txmPresent: true), .legacy)
checkEqual("script TXM + UTM -> legacy",
           bruJITScript(forBundleID: "com.utmapp.UTM", txmPresent: true), .legacy)
checkEqual("script TXM + Flycast -> legacy",
           bruJITScript(forBundleID: "com.flyinghead.Flycast", txmPresent: true), .legacy)
checkEqual("script TXM + ARMSX2 -> legacy",
           bruJITScript(forBundleID: "com.armsx2.ios", txmPresent: true), .legacy)
checkEqual("script TXM + ARMSX2 Nightly -> legacy",
           bruJITScript(forBundleID: "com.armsx2.ios.nightly", txmPresent: true), .legacy)
checkEqual("script TXM + unknown bundle -> universal",
           bruJITScript(forBundleID: "com.example.someapp", txmPresent: true), .universal)
checkEqual("script no TXM + legacy bundle -> none",
           bruJITScript(forBundleID: "me.oatmealdome.dolphinios", txmPresent: false), .none)
checkEqual("script no TXM + unknown bundle -> none",
           bruJITScript(forBundleID: "com.example.someapp", txmPresent: false), .none)
checkEqual("script TXM unknown + legacy bundle -> none",
           bruJITScript(forBundleID: "com.utmapp.UTM", txmPresent: nil), .none)
checkEqual("script TXM unknown + unknown bundle -> none",
           bruJITScript(forBundleID: "com.example.someapp", txmPresent: nil), .none)

// MARK: - 4. DDI catalog

let ddiBase = "https://github.com/doronz88/DeveloperDiskImage/raw/refs/heads/main/PersonalizedImages/"

func checkDDI(osMajor: Int, osMinor: Int, method: BruDDIMountMethod,
              names: [String], directory: String) {
    let label = "iOS \(osMajor).\(osMinor)"
    checkEqual("DDI \(label) method", BruDDIMountMethod.current(osMajor: osMajor, osMinor: osMinor), method)
    let items = bruDDIDownloadItems(osMajor: osMajor, osMinor: osMinor)
    checkEqual("DDI \(label) file count", items.count, names.count)
    checkEqual("DDI \(label) file names", items.map { $0.name }, names)
    check("DDI \(label) every URL https + doronz88 base",
          items.allSatisfy { $0.url.scheme == "https" && $0.url.absoluteString.hasPrefix(ddiBase) })
    check("DDI \(label) directory segment is \(directory)",
          items.allSatisfy { $0.url.absoluteString.contains("/\(directory)/") })
}

let personalizedNames = ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache"]
let cryptexNames = personalizedNames + ["Image.dmg.cryptex_info", "Image.dmg.root_hash"]

checkDDI(osMajor: 26, osMinor: 3, method: .personalized,
         names: personalizedNames, directory: "Xcode_iOS_DDI_Personalized")
checkDDI(osMajor: 26, osMinor: 4, method: .cryptex,
         names: cryptexNames, directory: "Xcode_iOS_DDI_Cryptex")
checkDDI(osMajor: 27, osMinor: 0, method: .cryptex,
         names: cryptexNames, directory: "Xcode_iOS_DDI_Cryptex")
// 27.0.1 explicitly (Devon's device version).
checkDDI(osMajor: 27, osMinor: 1, method: .cryptex,
         names: cryptexNames, directory: "Xcode_iOS_DDI_Cryptex")
checkDDI(osMajor: 17, osMinor: 4, method: .personalized,
         names: personalizedNames, directory: "Xcode_iOS_DDI_Personalized")

// MARK: - 5. Pairing-file export filename

checkEqual("export filename Devon's iPhone",
           bruPairingExportFileName(deviceName: "Devon's iPhone"),
           "Devons-iPhone.mobiledevicepairing")
checkEqual("export filename empty -> fallback",
           bruPairingExportFileName(deviceName: ""),
           "pairingFile.mobiledevicepairing")
checkEqual("export filename / and : dropped",
           bruPairingExportFileName(deviceName: "My/Phone:Name"),
           "MyPhoneName.mobiledevicepairing")
checkEqual("export filename only spaces -> fallback",
           bruPairingExportFileName(deviceName: "   "),
           "pairingFile.mobiledevicepairing")

// MARK: - 6. bruJITEntitlements

let baseEntitlements: [String: Any] = [
    "application-identifier": "TEAMID123.com.example.app",
    "keychain-access-groups": ["TEAMID123.*"],
    "get-task-allow": false,
]
let mergedOff = bruJITEntitlements(jitReady: false, base: baseEntitlements,
                                   applicationIdentifier: "TEAMID123.com.example.app")
check("jitReady off + base -> base untouched", dictsEqual(mergedOff, baseEntitlements))
checkEqual("jitReady off + nil base -> nil",
           bruJITEntitlements(jitReady: false, base: nil,
                              applicationIdentifier: "TEAMID123.com.example.app") == nil, true)

let mergedOn = bruJITEntitlements(jitReady: true, base: baseEntitlements,
                                  applicationIdentifier: "TEAMID123.com.example.app")
checkEqual("jitReady on + get-task-allow false -> forced true",
           mergedOn?["get-task-allow"] as? Bool, true)

let baseWithoutFlag: [String: Any] = [
    "application-identifier": "TEAMID123.com.example.app",
    "keychain-access-groups": ["TEAMID123.*"],
]
let mergedAdded = bruJITEntitlements(jitReady: true, base: baseWithoutFlag,
                                     applicationIdentifier: "TEAMID123.com.example.app")
checkEqual("jitReady on + no key -> key added true",
           mergedAdded?["get-task-allow"] as? Bool, true)
checkEqual("jitReady on + no key -> application-identifier untouched",
           mergedAdded?["application-identifier"] as? String, "TEAMID123.com.example.app")
check("jitReady on + no key -> keychain-access-groups byte-identical",
      (mergedAdded?["keychain-access-groups"] as? [String]) == ["TEAMID123.*"])

let minimal = bruJITEntitlements(jitReady: true, base: nil,
                                 applicationIdentifier: "TEAMID123.com.example.app")
checkEqual("jitReady on + nil base -> minimal dict has exactly 2 keys", minimal?.count, 2)
checkEqual("jitReady on + nil base -> application-identifier",
           minimal?["application-identifier"] as? String, "TEAMID123.com.example.app")
checkEqual("jitReady on + nil base -> get-task-allow true",
           minimal?["get-task-allow"] as? Bool, true)

// MARK: - 7. BruJITFailure.message (EXACT strings, plan §5)

checkEqual("failure osTooOld message",
           BruJITFailure.osTooOld.message,
           "JIT needs iOS 17.4 or later. This device is on an older iOS.")
checkEqual("failure noPairingFile message",
           BruJITFailure.noPairingFile.message,
           "No pairing file. Import a .mobiledevicepairing file made on a computer, or pair on this iPhone (iOS 27+), then try again.")
checkEqual("failure appNotInstalled message",
           BruJITFailure.appNotInstalled.message,
           "That app isn't installed, or wasn't signed by BrewStore. Only apps signed here can use Enable JIT.")
checkEqual("failure noGetTaskAllow message",
           BruJITFailure.noGetTaskAllow.message,
           "This app wasn't signed with get-task-allow, so iOS won't let a debugger attach. Re-sign it with 'JIT-ready' turned on in the signing options (needs a development provisioning profile), then try again.")
checkEqual("failure launchFailed message",
           BruJITFailure.launchFailed(appName: "Delta").message,
           "Couldn't launch Delta. Make sure it's still installed and try again.")

let vpnMessage = BruJITFailure.vpnNotConnected(detail: "VPN is off").message
checkEqual("failure vpnNotConnected message",
           vpnMessage,
           "LocalDevVPN isn't connected. Open LocalDevVPN, turn the VPN on, then try again.")
check("failure vpnNotConnected message does NOT contain the detail (log only)",
      !vpnMessage.contains("VPN is off"))

let ddiMessage = BruJITFailure.ddiFailed(detail: "HTTP 404").message
checkEqual("failure ddiFailed message",
           ddiMessage,
           "Couldn't download/mount the Developer Disk Image (HTTP 404). Check your connection and try again — or use Reset Developer Disk Image in Settings → JIT.")
check("failure ddiFailed message contains the detail in parentheses",
      ddiMessage.contains("(HTTP 404)"))

let refusedMessage = BruJITFailure.deviceRefused(appName: "Delta", detail: "debugserver exited").message
checkEqual("failure deviceRefused message",
           refusedMessage,
           "The device refused JIT for Delta. (debugserver exited) If this is iOS 26+, the app may not support StikDebug-style JIT yet — check the app's own notes.")
check("failure deviceRefused message contains the app name",
      refusedMessage.contains("Delta"))
check("failure deviceRefused message contains the detail",
      refusedMessage.contains("debugserver exited"))

let successMessage = bruJITSuccessMessage(appName: "Delta")
check("success message contains the app name", successMessage.contains("Delta"))
check("success message says \"until\"", successMessage.contains("until"))
check("success message says \"restarts\"", successMessage.contains("restarts"))

// MARK: - 8. Codable regression: v1.0.3-era JSON (NO jitReady key)

// Every BruSigningOptions field EXCEPT jitReady, with non-default
// values so intactness is provable (not just "decoded to defaults").
let v103Fields = """
  "appName": "Old App",
  "appVersion": "1.2.3",
  "appIdentifier": "com.example.old",
  "appEntitlementsFile": "/tmp/old.entitlements",
  "appAppearance": "Dark",
  "minimumAppRequirement": "15",
  "signingOption": "Modify only",
  "signingEngine": "Built-in Swift",
  "injectPath": "@rpath",
  "injectFolder": "/Frameworks/",
  "ppqString": "ZZ9",
  "ppqProtection": "BrewStore",
  "dynamicProtection": true,
  "identifiers": {"com.example.old": "com.example.mapped"},
  "displayNames": {"Old App": "Renamed Old"},
  "injectionFiles": ["/tmp/tweak.dylib"],
  "disInjectionFiles": ["@rpath/Old.dylib"],
  "removeFiles": ["Watch/"],
  "fileSharing": true,
  "itunesFileSharing": true,
  "proMotion": true,
  "gameMode": true,
  "ipadFullscreen": true,
  "removeURLScheme": true,
  "removeProvisioning": false,
  "changeLanguageFilesForCustomDisplayName": true,
  "injectIntoExtensions": true,
  "keychainIsolation": true,
  "fixFilePicker": true,
  "blockSandboxEscape": true,
  "removeAppGroups": true,
  "tweakInjections": ["/tmp/injected.dylib"],
  "infoPlistOverrides": {"CustomKey": "CustomValue"},
  "infoPlistRemovals": ["UISupportedDevices"],
  "supportLiquidGlass": true,
  "disableLiquidGlass": true,
  "supportIPhoneDuo": true,
  "replaceSubstrateWithEllekit": true,
  "post_installAppAfterSigned": false,
  "post_deleteAppAfterSigned": true
"""
let v103JSON = "{\n\(v103Fields)\n}"
let v104JSON = "{\n\(v103Fields),\n  \"jitReady\": true\n}"

do {
    let decoded = try JSONDecoder().decode(BruSigningOptions.self, from: Data(v103JSON.utf8))
    check("Codable REGRESSION: v1.0.3 JSON (no jitReady) decodes", true)
    checkEqual("Codable REGRESSION: v1.0.3 JSON jitReady defaults to false", decoded.jitReady, false)
    checkEqual("Codable REGRESSION: v1.0.3 JSON appName intact", decoded.appName, "Old App")
    checkEqual("Codable REGRESSION: v1.0.3 JSON appIdentifier intact", decoded.appIdentifier, "com.example.old")
    checkEqual("Codable REGRESSION: v1.0.3 JSON appAppearance intact", decoded.appAppearance, .dark)
    // v1.1.8: the fixture above still carries the old
    // `"signingEngine": "Built-in Swift"` key — it must be IGNORED
    // (no such field anymore), not throw, and nothing else may drop.
    checkEqual("Codable REGRESSION: v1.0.3 JSON appVersion intact", decoded.appVersion, "1.2.3")
    checkEqual("Codable REGRESSION: v1.0.3 JSON ppqString intact", decoded.ppqString, "ZZ9")
    checkEqual("Codable REGRESSION: v1.0.3 JSON removeProvisioning intact", decoded.removeProvisioning, false)
    checkEqual("Codable REGRESSION: v1.0.3 JSON post_installAppAfterSigned intact", decoded.post_installAppAfterSigned, false)
    checkEqual("Codable REGRESSION: v1.0.3 JSON identifiers intact",
               decoded.identifiers, ["com.example.old": "com.example.mapped"])
} catch {
    check("Codable REGRESSION: v1.0.3 JSON (no jitReady) decodes — threw: \(error)", false)
    print("REGRESSION: v1.0.3-era BruSigningOptions JSON fails to decode: \(error)")
}

do {
    let decoded = try JSONDecoder().decode(BruSigningOptions.self, from: Data(v104JSON.utf8))
    checkEqual("Codable: JSON with jitReady true decodes true", decoded.jitReady, true)
    checkEqual("Codable: JSON with jitReady true keeps appName", decoded.appName, "Old App")
} catch {
    check("Codable: JSON with jitReady true decodes (threw: \(error))", false)
}

// Encode -> decode round-trip preserves jitReady plus other fields.
do {
    var opts = BruSigningOptions.default
    opts.jitReady = true
    opts.appName = "RoundTrip App"
    opts.ppqString = "Q7X"
    opts.gameMode = true
    let data = try JSONEncoder().encode(opts)
    let decoded = try JSONDecoder().decode(BruSigningOptions.self, from: data)
    checkEqual("Codable round-trip preserves whole struct", decoded, opts)
    checkEqual("Codable round-trip preserves jitReady true", decoded.jitReady, true)
    checkEqual("Codable round-trip preserves appName", decoded.appName, "RoundTrip App")
    checkEqual("Codable round-trip preserves ppqString", decoded.ppqString, "Q7X")
    checkEqual("Codable round-trip preserves gameMode", decoded.gameMode, true)
} catch {
    check("Codable round-trip (threw: \(error))", false)
}

// MARK: - Summary

print("BruJITHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

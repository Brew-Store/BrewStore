// BruFilePickerHostTest.swift
//
// BrewStore — host test for the v1.0.7 file-picker fix:
//   - BrewPickerIdentity.correctedHostIdentifier (the host-identity
//     decision rule, pure Swift spec for the ObjC in
//     FilePickerFix/HostIdentityFix.m).
//   - BrewScopedFile.stage / stageSync (scope held around the copy).
//
// Run (from host-tests/):
//   ./run-host-tests.sh
// (run-host-tests.sh copies this file to main.swift for the compile.)
//
// Notes:
//   - On Linux, startAccessingSecurityScopedResource() does not exist
//     in swift-corelibs-foundation; LinuxURLScopeStub.swift provides
//     a no-op shim (returns false), so the tests exercise the copy
//     contract (staged file exists, bytes identical, inside the given
//     dir, distinct per call) rather than the iOS scope itself. The
//     scope contract (start + copy + stop with no suspension between
//     them) is structural in BrewScopedFile — read it, don't infer it
//     from this test.
//   - The ObjC half (FilePickerFix.m / HostIdentityFix.m) cannot run
//     on the Linux host; it is verified by the ipeddle build + binary
//     strings (see BUILD-NOTES.md v1.0.7).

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

// MARK: - 1. BrewPickerIdentity.correctedHostIdentifier

let bundleID = "com.speakthepeak.brewstore"

checkEqual("nil entitlement -> nil",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: nil), nil)
checkEqual("empty entitlement -> nil",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: ""), nil)
checkEqual("no dot in entitlement -> nil",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: "TEAMID"), nil)
checkEqual("wildcard entitlement -> nil",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: "TEAMID.*"), nil)
checkEqual("wildcard in app ID -> nil",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: "TEAMID.com.foo.*"), nil)
checkEqual("matching app ID -> nil",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: "TEAMID.com.speakthepeak.brewstore"), nil)
checkEqual("different team, same app ID -> nil",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: "OTHERTEAM.com.speakthepeak.brewstore"), nil)
checkEqual("mismatched app ID -> app ID",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: "TEAMID.com.other.app"), "com.other.app")
checkEqual("extra dots preserved",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: "TEAMID.com.foo.bar"), "com.foo.bar")
checkEqual("empty app ID after dot -> nil",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: "TEAMID."), nil)
checkEqual("longer app ID is a mismatch",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: "TEAMID.com.speakthepeak.brewstore.debug"), "com.speakthepeak.brewstore.debug")
checkEqual("case differs -> mismatch (bundle IDs are case-sensitive)",
    BrewPickerIdentity.correctedHostIdentifier(bundleID: bundleID, applicationIdentifier: "TEAMID.COM.SPEAKTHEPEAK.BREWSTORE"), "COM.SPEAKTHEPEAK.BREWSTORE")

// MARK: - 2. BrewScopedFile.stage / stageSync

let workDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("bru-filepicker-test-\(UUID().uuidString)", isDirectory: true)
let stageDir = workDir.appendingPathComponent("stage", isDirectory: true)
do {
    try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)

    let smallURL = workDir.appendingPathComponent("hello.ipa")
    let smallData = Data("hello picker".utf8)
    try smallData.write(to: smallURL)

    let staged = try await BrewScopedFile.stage(smallURL, into: stageDir, prefix: "import")
    check("staged small file exists", FileManager.default.fileExists(atPath: staged.path))
    checkEqual("staged small file bytes identical", try Data(contentsOf: staged), smallData)
    check("staged file is inside the stage dir", staged.path.hasPrefix(stageDir.path + "/"))
    check("staged filename keeps the original name", staged.lastPathComponent.contains("hello.ipa"))
    check("staged file is not the original", staged != smallURL)
    checkEqual("original unmodified by staging", try Data(contentsOf: smallURL), smallData)

    // 5 MB file: the IPA-sized path (copy, not just metadata).
    let bigURL = workDir.appendingPathComponent("big.ipa")
    let bigData = Data(repeating: 0xA5, count: 5_000_000)
    try bigData.write(to: bigURL)
    let stagedBig = try await BrewScopedFile.stage(bigURL, into: stageDir, prefix: "import")
    check("staged 5 MB file exists", FileManager.default.fileExists(atPath: stagedBig.path))
    checkEqual("staged 5 MB file bytes identical", try Data(contentsOf: stagedBig), bigData)

    // Two stages of the same file must not collide.
    let stagedAgain = try await BrewScopedFile.stage(smallURL, into: stageDir, prefix: "import")
    check("two stages give distinct destinations", stagedAgain != staged)

    // A missing source throws instead of returning a dead path.
    var missingThrew = false
    do {
        _ = try await BrewScopedFile.stage(workDir.appendingPathComponent("does-not-exist.ipa"), into: stageDir, prefix: "import")
    } catch {
        missingThrew = true
    }
    check("staging a missing file throws", missingThrew)

    // Synchronous variant: same contract, no await.
    let stagedSync = try BrewScopedFile.stageSync(smallURL, into: stageDir, prefix: "brew-pick")
    check("stageSync file exists", FileManager.default.fileExists(atPath: stagedSync.path))
    checkEqual("stageSync bytes identical", try Data(contentsOf: stagedSync), smallData)
    check("stageSync file is inside the stage dir", stagedSync.path.hasPrefix(stageDir.path + "/"))
} catch {
    check("staging setup/read (threw: \(error))", false)
}
try? FileManager.default.removeItem(at: workDir)

// MARK: - Summary

print("BruFilePickerHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

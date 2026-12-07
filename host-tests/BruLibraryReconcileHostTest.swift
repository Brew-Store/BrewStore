// BruLibraryReconcileHostTest.swift
//
// BrewStore — host test for the v1.0.2 library reconcile merge
// (BruLibraryReconcile.merge in BruModels.swift). Pure function:
// folds the certificate store's signed apps plus orphan
// Signed/*.ipa records into the library, dedupes by fileName
// (then bundleID for the signed replacement), and drops records
// whose file is gone from disk.
//
// Run (from host-tests/):
//   ./run-host-tests.sh
// (run-host-tests.sh copies this file to main.swift for the compile:
// swiftc only allows top-level code in a file named main.swift.)
//
// Checks:
//   1. A signed-apps entry flips the matching unsigned same-bundle
//      record to signed (same id, signed fileName, expiry set).
//   2. A signed-apps entry with no library record and a present
//      file inserts a new signed record at the front.
//   3. A signed-apps entry whose file is NOT present inserts nothing.
//   4. An orphan Signed/*.ipa record with no signed-apps entry is
//      merged in.
//   5. Dedupe by fileName: a signed entry matching an existing
//      signed record refreshes it instead of duplicating, and an
//      orphan with a fileName already in the library is skipped.
//   6. A library record whose file is gone from disk is dropped.
//   7. An existing signed record matching a signed entry by
//      fileName keeps its tweaks/options and gets its name/version
//      refreshed from the signed entry.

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

func makeApp(id: String = UUID().uuidString, name: String, bundleID: String,
             version: String = "1.0", fileName: String, isSigned: Bool = false,
             expiry: Date? = nil, tweaks: [String] = []) -> BruLibraryApp {
    BruLibraryApp(
        id: id, name: name, bundleID: bundleID, version: version,
        fileName: fileName, isSigned: isSigned, expiryDate: expiry,
        iconFileName: nil, dateAdded: Date(timeIntervalSince1970: 1_000_000),
        sourceName: "Test", selectedTweakIDs: tweaks, signingOptions: nil
    )
}

func makeSigned(displayName: String, bundleID: String, version: String = "2.0",
                signedFileName: String, expiry: Date? = Date(timeIntervalSince1970: 2_000_000)) -> BruSignedApp {
    BruSignedApp(
        id: UUID().uuidString, displayName: displayName, bundleID: bundleID,
        version: version, signedFileName: signedFileName,
        certificateID: "cert-1", certificateName: "Test Cert",
        engineUsed: "Built-in Swift signer",
        signedDate: Date(timeIntervalSince1970: 1_500_000),
        profileExpirationDate: expiry
    )
}

let expiry = Date(timeIntervalSince1970: 2_000_000)

// 1. Unsigned same-bundle record flips to signed, same id.
do {
    let unsigned = makeApp(name: "Cool App", bundleID: "com.example.cool", fileName: "cool.ipa")
    let signed = makeSigned(displayName: "Cool App", bundleID: "com.example.cool",
                            version: "2.0", signedFileName: "cool-signed.ipa")
    let merged = BruLibraryReconcile.merge(
        existing: [unsigned], signed: [signed], orphans: [],
        presentFileNames: ["cool.ipa", "cool-signed.ipa"])
    check("1: flip keeps one record", merged.count == 1)
    check("1: flip keeps same id", merged.first?.id == unsigned.id)
    check("1: flip sets isSigned", merged.first?.isSigned == true)
    check("1: flip sets signed fileName", merged.first?.fileName == "cool-signed.ipa")
    check("1: flip sets expiry", merged.first?.expiryDate == expiry)
    check("1: flip updates version", merged.first?.version == "2.0")
}

// 2. Signed entry with no library record + present file inserts at front.
do {
    let other = makeApp(name: "Other", bundleID: "com.example.other", fileName: "other.ipa")
    let signed = makeSigned(displayName: "New App", bundleID: "com.example.new",
                            signedFileName: "new-signed.ipa")
    let merged = BruLibraryReconcile.merge(
        existing: [other], signed: [signed], orphans: [],
        presentFileNames: ["other.ipa", "new-signed.ipa"])
    check("2: insert grows library", merged.count == 2)
    check("2: inserted at front", merged.first?.fileName == "new-signed.ipa")
    check("2: inserted is signed", merged.first?.isSigned == true)
    check("2: inserted name", merged.first?.name == "New App")
    check("2: existing record kept", merged.last?.fileName == "other.ipa")
}

// 3. Signed entry whose file is NOT present inserts nothing.
do {
    let signed = makeSigned(displayName: "Ghost", bundleID: "com.example.ghost",
                            signedFileName: "ghost-signed.ipa")
    let merged = BruLibraryReconcile.merge(
        existing: [], signed: [signed], orphans: [],
        presentFileNames: [])
    check("3: absent signed file inserts nothing", merged.isEmpty)
}

// 4. Orphan Signed/*.ipa with no signed-apps entry merges in.
do {
    let orphan = makeApp(name: "Orphan", bundleID: "com.example.orphan",
                         fileName: "orphan-signed.ipa", isSigned: true)
    let merged = BruLibraryReconcile.merge(
        existing: [], signed: [], orphans: [orphan],
        presentFileNames: ["orphan-signed.ipa"])
    check("4: orphan merges", merged.count == 1)
    check("4: orphan stays signed", merged.first?.isSigned == true)
}

// 5. Dedupe by fileName.
do {
    let existing = makeApp(name: "Dup App", bundleID: "com.example.dup",
                           version: "1.0", fileName: "dup-signed.ipa",
                           isSigned: true, tweaks: ["tweak-1"])
    let signed = makeSigned(displayName: "Dup App", bundleID: "com.example.dup",
                            version: "3.0", signedFileName: "dup-signed.ipa")
    let orphan = makeApp(name: "Dup App", bundleID: "com.example.dup",
                         fileName: "dup-signed.ipa", isSigned: true)
    let merged = BruLibraryReconcile.merge(
        existing: [existing], signed: [signed], orphans: [orphan],
        presentFileNames: ["dup-signed.ipa"])
    check("5: dedupe keeps one record", merged.count == 1)
    check("5: dedupe refreshes version", merged.first?.version == "3.0")
    check("5: dedupe keeps tweaks", merged.first?.selectedTweakIDs == ["tweak-1"])
}

// 6. Record whose file is gone is dropped.
do {
    let gone = makeApp(name: "Gone", bundleID: "com.example.gone", fileName: "gone.ipa")
    let kept = makeApp(name: "Kept", bundleID: "com.example.kept", fileName: "kept.ipa")
    let merged = BruLibraryReconcile.merge(
        existing: [gone, kept], signed: [], orphans: [],
        presentFileNames: ["kept.ipa"])
    check("6: gone record dropped", merged.count == 1)
    check("6: kept record stays", merged.first?.fileName == "kept.ipa")
}

// 7. Signed entry + orphan for the same file merge to one record.
do {
    let signed = makeSigned(displayName: "Both", bundleID: "com.example.both",
                            signedFileName: "both-signed.ipa")
    let orphan = makeApp(name: "Both", bundleID: "com.example.both",
                         fileName: "both-signed.ipa", isSigned: true)
    let merged = BruLibraryReconcile.merge(
        existing: [], signed: [signed], orphans: [orphan],
        presentFileNames: ["both-signed.ipa"])
    check("7: signed + orphan dedupe to one", merged.count == 1)
    check("7: merged record is signed", merged.first?.isSigned == true)
}

print("BruLibraryReconcileHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

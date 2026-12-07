// BruSignedAppIconHostTest.swift
//
// BrewStore v1.1.7 host test — signed apps in the Apps tab show
// no icon (Devon, 2026-12-06 16:47 CST; folded into v1.1.7).
//
// THE BUG: `BruLibraryStore.upsertSigned` hardcoded
// `iconFileName: nil` in the bare-.ipa insert branch, and no
// branch ever filled a missing icon — so every bare-.ipa sign
// created a record with no icon and relied on the next
// reconcile's backfill to rescue it. The record showed the
// letter tile until a later reconcile (launch / Apps appear,
// throttled to 30 s) happened to run.
//
// THE FIX (v1.1.7, sign time): `upsertSigned` extracts the icon
// from the just-signed file with `BruIpaInfo.iconData` (the same
// fast random-access read the backfill uses) and caches it via
// the new `BruIpaInfo.cacheIconPNG` — the insert branch stores
// it, and the three flip branches fill it only when the record
// has none (an existing icon, import-extracted or custom-picked
// in Edit, is never overwritten).
//
// WHY THE BACKFILL DIDN'T RESCUE IT (determined on host, not
// guessed): the backfill's read is NOT broken — this test proves
// `iconData` returns the exact icon bytes from a
// BruZipWriter-repacked IPA, i.e. the exact shape a signed IPA
// has. The backfill only runs on a later reconcile, so the
// sign-time fix removes the window instead of depending on it.
// The backfill stays as the safety net for records the merge
// inserts (signed-apps records with no library row).
//
// HONEST LIMIT (pinned here): an .app with no AppIcon PNG —
// icons only in Assets.car — yields no icon bytes from either
// path, so those apps still show the letter tile. Assets.car is
// never decoded. If Devon's signed apps are Assets.car-only,
// this fix does not help them; that needs a .car decoder, which
// is a bigger job (v1.1.8 candidate, not this release).
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// The real `BruLibraryStore` cannot compile on Linux (it lives
// in BrewStores.swift with the SwiftUI/Combine stores), so the
// upsert itself is proved at the source level (§3) plus the real
// pieces it calls (§1–§2). Whether the icon actually renders in
// the Apps tab on a real iPhone is only verifiable on device —
// see the queue file's on-device steps.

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

// MARK: - Fixtures (BRU_FIXTURES, same as BruIpaInfoHostTest)

let fm = FileManager.default
let fixtures = ProcessInfo.processInfo.environment["BRU_FIXTURES"] ?? ""
check("fixtures dir provided", !fixtures.isEmpty)
let prefURL = URL(fileURLWithPath: (fixtures as NSString).appendingPathComponent("pref.ipa"))
let carURL = URL(fileURLWithPath: (fixtures as NSString).appendingPathComponent("caronly.ipa"))
check("pref.ipa exists", fm.fileExists(atPath: prefURL.path))
check("caronly.ipa exists", fm.fileExists(atPath: carURL.path))

// Re-pack a fixture the way the sign flow does: extract with the
// real ZipArchive, re-pack with the real BruZipWriter. That is the
// exact shape a signed IPA has (stored entries, no data
// descriptors, plain central directory).
func repackedFixture(_ src: URL, tag: String) -> URL? {
    let work = fm.temporaryDirectory.appendingPathComponent("bru-signed-icon-\(tag)-\(UUID().uuidString)")
    guard (try? fm.createDirectory(at: work, withIntermediateDirectories: true)) != nil,
          let data = try? Data(contentsOf: src),
          let entries = try? ZipArchive.parse(zipData: data, limits: .ipa) else { return nil }
    let extracted = work.appendingPathComponent("extracted", isDirectory: true)
    guard (try? fm.createDirectory(at: extracted, withIntermediateDirectories: true)) != nil else { return nil }
    for entry in entries {
        guard let bytes = try? ZipArchive.decode(entry, maxFileBytes: ZipArchive.ZipLimits.ipa.perFile) else { return nil }
        let dest = extracted.appendingPathComponent(entry.path)
        guard (try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil else { return nil }
        guard (try? bytes.write(to: dest)) != nil else { return nil }
    }
    let out = work.appendingPathComponent("signed-shaped.ipa")
    guard (try? BruZipWriter.writeZip(of: extracted, to: out)) != nil else { return nil }
    return out
}

// MARK: - §1. The backfill path for a signed file (real code)

// The @2x icon bytes the fixture doc promises.
let expected2X = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("ICON-2X-".utf8) + Data(repeating: 0x41, count: 100)

if let signedPref = repackedFixture(prefURL, tag: "pref") {
    check("signed-shaped pref.ipa repacked", fm.fileExists(atPath: signedPref.path))
    let icon = BruIpaInfo.iconData(from: signedPref)
    check("signed file: iconData finds the icon", icon != nil)
    checkEqual("signed file: iconData returns exactly the @2x bytes", icon, Optional(expected2X))
    // The full read agrees (bundle ID survives the round-trip).
    let info = BruIpaInfo.read(from: signedPref)
    checkEqual("signed file: read bundleID survives", info.bundleID, "com.example.pref")
} else {
    check("signed-shaped pref.ipa repacked", false)
}

if let signedCar = repackedFixture(carURL, tag: "car") {
    check("signed-shaped caronly.ipa repacked", fm.fileExists(atPath: signedCar.path))
    check("signed file, Assets.car-only: iconData is nil (documented limit)",
          BruIpaInfo.iconData(from: signedCar) == nil)
} else {
    check("signed-shaped caronly.ipa repacked", false)
}

// MARK: - §2. The cache helper (real code)

let iconsDir = fm.temporaryDirectory.appendingPathComponent("bru-icons-\(UUID().uuidString)")
let recordID = UUID().uuidString
let cached = BruIpaInfo.cacheIconPNG(expected2X, recordID: recordID, iconsDir: iconsDir)
checkEqual("cacheIconPNG returns <recordID>.png", cached, "\(recordID).png")
if let cached {
    let path = iconsDir.appendingPathComponent(cached).path
    check("cacheIconPNG file exists", fm.fileExists(atPath: path))
    checkEqual("cacheIconPNG file bytes are the icon", try? Data(contentsOf: URL(fileURLWithPath: path)), Optional(expected2X))
} else {
    check("cacheIconPNG file written", false)
}
check("cacheIconPNG nil data -> nil, no file written",
      BruIpaInfo.cacheIconPNG(nil, recordID: "nope", iconsDir: iconsDir) == nil
        && !fm.fileExists(atPath: iconsDir.appendingPathComponent("nope.png").path))

// MARK: - §3. Source proof: the real upsertSigned extracts at sign time

let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
let candidateRoots = [envRoot, "../", ".", "../../brustore"]
    .compactMap { $0 }
    .map { ($0 as NSString).expandingTildeInPath }
var sourcesDir: String?
for root in candidateRoots {
    let dir = (root as NSString).appendingPathComponent("Sources/BrewStore")
    if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("Views/SourcesView.swift")) {
        sourcesDir = dir
        break
    }
}
check("Sources/BrewStore found (set $BRU_REPO or run from host-tests/)",
      sourcesDir != nil)

if let sourcesDir {
    func read(_ relative: String) -> String? {
        let path = (sourcesDir as NSString).appendingPathComponent(relative)
        return try? String(contentsOfFile: path, encoding: .utf8)
    }
    if let stores = read("Sources/BrewStores.swift") {
        let start = stores.range(of: "func upsertSigned(libraryApp:")
        let end = stores.range(of: "private var isReconciling")
        var upsert = ""
        if let s = start, let e = end, s.lowerBound < e.lowerBound {
            upsert = String(stores[s.lowerBound..<e.lowerBound])
        }
        check("upsertSigned found", !upsert.isEmpty)
        check("upsertSigned: reads the icon from the just-signed file",
              upsert.contains("BruIpaInfo.iconData(from: signedURL)"))
        check("upsertSigned: insert branch caches the icon (no hardcoded nil)",
              upsert.contains("iconFileName: BruIpaInfo.cacheIconPNG(iconPNG, recordID: recordID, iconsDir: BruPaths.iconsURL)")
                && !upsert.contains("iconFileName: nil"))
        check("upsertSigned: flip branches fill a missing icon (v1.1.9: four call sites — the three flips + the empty-bundleID fall-through close)",
              upsert.components(separatedBy: "fillMissingIcon(&app, iconPNG: iconPNG)").count - 1 == 4)
        check("upsertSigned: fillMissingIcon never overwrites a valid existing icon (v1.1.9: keeps it only when the cached file still exists; a stale name is cleared and re-filled)",
              upsert.contains("if app.iconFileURL != nil { return existing }"))
    } else {
        check("BrewStores.swift readable", false)
    }
}

// MARK: - Summary

print("BruSignedAppIconHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

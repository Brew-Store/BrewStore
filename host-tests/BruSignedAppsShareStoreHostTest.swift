// BruSignedAppsShareStoreHostTest.swift
//
// BrewStore v1.1.5 host test — Signed Apps share gate, STORE side
// (Worker A). Worker B owns the view side in
// BruSignedAppsShareHostTest.swift (source proof: zero ShareLink in
// any .swipeActions, BruActivityView sheet, missing-file alert);
// this file proves the store logic the view calls.
//
// THE BUG (Devon, 2026-12-06 14:12 CST): Settings → Signed Apps →
// swipe → Share does nothing (no share sheet, no file handed to
// another app).
//
// REPRODUCE VERDICT (host probe, run before the fix — see
// BUILD-NOTES.md v1.1.5): BOTH suspects bite.
//   (a) ShareLink-in-swipeActions not presenting. Presentation-
//       context analysis (SwiftUI views cannot compile on the
//       Linux host, so this half is analysis, not a runnable
//       probe): ShareLink presents its UIActivityViewController
//       from the view that hosts it, but a swipe action's content
//       lives in a transient overlay that is dismissed the moment
//       the action fires — the anchor view is torn down before
//       the sheet can present, so UIKit drops the presentation
//       silently: no sheet, no error, exactly Devon's "does
//       nothing". The codebase already knew this class of
//       problem: v1.0.4 deliberately did NOT use ShareLink for
//       the pairing-file export (BrewSigningFlowView.swift:676)
//       and instead presents a BruActivityView via
//       `.sheet(item:)` on the enclosing view — a context that
//       survives the tap. The fix for (a) is view-side (Worker B:
//       replace the swipe-action ShareLink with that proven
//       pattern); this test does NOT assert on the view file.
//   (b) signedAppURL handing a missing file. PROVEN on host:
//       a store fixture with a record whose file is absent
//       returns a URL from `signedAppURL(for:)` anyway —
//       `/root/Documents/BrewStore/Signed/MissingApp-1.0.ipa`
//       with `fileExists` false — while the record persists in
//       signed-apps.json. A ShareLink handed that URL has no
//       file to share, which also shows nothing. §0 below keeps
//       that probe as a regression check (the old API is
//       intentionally unchanged; only the new gate filters).
//
// THE FIX (store side, this worker): BruCertificateStore gains
//   `signedAppExists(_:)` — true only when the signed file
//   exists on disk and is a file, not a directory — and
//   `shareURL(for:)` — the exact Signed/<signedFileName> URL
//   when the file is present, nil when it is missing (alert
//   path, never a share attempt). The filename is never renamed:
//   .ipa and .tipa alike. `signedAppURL(for:)` is unchanged for
//   its existing callers (its only caller is the swipe-action
//   ShareLink, BrewSignedAppsView.swift:43).
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// SwiftUI views cannot compile on Linux, so it cannot drive a
// real share sheet or prove the sheet appears on a real iPhone.
// It proves the store side instead, against the REAL
// BruCertificateStore surface as mirrored in
// BruStoresStubs.swift (the real store imports Security and
// never compiles on Linux — see that file's header; the
// `signedAppURL` / `signedAppExists` / `shareURL` bodies are
// copied verbatim, and §7 asserts the real source carries the
// same signatures + gate body, so a stub/real drift fails here
// instead of silently passing):
//   §0 — reproduce: signedAppURL returns a URL for a missing
//        file (dangling), record persisted in signed-apps.json.
//   §1 — missing file (.ipa and .tipa) → shareURL nil,
//        signedAppExists false (alert path).
//   §2 — present file → shareURL is the exact
//        Signed/<signedFileName> URL, extension kept (.ipa,
//        .tipa, and a spaced/dotted name is never renamed).
//   §3 — a directory at the signed path does not count.
//   §4 — live gate: file deleted outside the app after signing
//        → shareURL nil while the record stays listed; file
//        re-created → shareURL non-nil again (a live check, not
//        a cached flag).
//   §5 — relaunch: a fresh store instance loads the records
//        from signed-apps.json and the gate still applies.
//   §6 — signedAppURL unchanged for existing callers.
//   §7 — source proof: the real store carries the gate.
// Whether the share sheet actually appears and hands the file
// to another app on a real iPhone is only verifiable on device
// — see the queue file's on-device steps.
//
// Run (from host-tests/):
//   ./run-host-tests.sh
//
// NOTE on disk side effects: same guard as BruStoresV113HostTest —
// the whole test runs ONLY when neither Documents/BrewStore/ nor
// the legacy Documents/BruStore/ exists yet and deletes the whole
// tree it creates afterwards. When either already exists the test
// SKIPs (prints SKIP, exits 0), never failing on real user data.
//
// NOTE on the swiftc 6.4.1 IRGen segfault (BUILD-NOTES.md v1.0.9):
// every `MainActor.run` call below is a simple trailing closure
// at top level or inside a plain `if` block — do NOT restructure
// them into `let x = await MainActor.run { ... }` bindings inside
// async-let / do-catch / for-loop nesting; that form segfaults
// the compiler.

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

let fm = FileManager.default
let root = BruPaths.rootURL
let legacyRoot = BruPaths.documentsURL.appendingPathComponent("BruStore", isDirectory: true)
let signedDir = root.appendingPathComponent("Signed", isDirectory: true)

/// Disk sections may run only when no BrewStore/BruStore tree exists
/// yet; otherwise they would touch real data.
let diskUsable = !fm.fileExists(atPath: root.path) && !fm.fileExists(atPath: legacyRoot.path)

/// Remove every tree this test created under Documents/.
func cleanTree() {
    try? fm.removeItem(at: root)
    try? fm.removeItem(at: legacyRoot)
    // Documents/ itself did not exist before the test either;
    // remove it again when it is now empty.
    let documents = BruPaths.documentsURL
    if let contents = try? fm.contentsOfDirectory(atPath: documents.path), contents.isEmpty {
        try? fm.removeItem(at: documents)
    }
}

func makeSigned(displayName: String, bundleID: String, signedFileName: String) -> BruSignedApp {
    BruSignedApp(
        id: UUID().uuidString, displayName: displayName, bundleID: bundleID,
        version: "1.0", signedFileName: signedFileName,
        certificateID: "cert-1", certificateName: "Test Cert",
        engineUsed: "Built-in Swift signer",
        signedDate: Date(timeIntervalSince1970: 1_500_000),
        profileExpirationDate: Date(timeIntervalSince1970: 2_000_000))
}

/// Write a stand-in signed file into Signed/<name> (the gate only
/// checks existence, never the bytes — a real .ipa is not needed).
func writeSignedFile(_ name: String) {
    try? fm.createDirectory(at: signedDir, withIntermediateDirectories: true)
    try? Data("fake-signed-app-bytes".utf8).write(to: signedDir.appendingPathComponent(name))
}

func removeSignedFile(_ name: String) {
    try? fm.removeItem(at: signedDir.appendingPathComponent(name))
}

if !diskUsable {
    print("SKIP BruSignedAppsShareStoreHostTest: Documents tree already exists (real data present); not touching it")
} else {
    let store = await MainActor.run { BruCertificateStore() }

    // MARK: - §0 Reproduce (suspect b): signedAppURL hands out a
    // dangling URL for a record whose file is absent.

    let missingIPA = makeSigned(displayName: "Missing App", bundleID: "com.test.missing", signedFileName: "MissingApp-1.0.ipa")
    let missingTIPA = makeSigned(displayName: "Missing Tipa", bundleID: "com.test.missingtipa", signedFileName: "MissingTipa-1.0.tipa")
    await MainActor.run { store.addSignedApp(missingIPA) }
    await MainActor.run { store.addSignedApp(missingTIPA) }

    let danglingURL = await MainActor.run { store.signedAppURL(for: missingIPA) }
    check("§0 signedAppURL returns a URL for a missing-file record",
          danglingURL == signedDir.appendingPathComponent("MissingApp-1.0.ipa"))
    check("§0 that URL points at a file that does not exist (suspect b bites)",
          !fm.fileExists(atPath: danglingURL.path))
    let savedJSON = try? Data(contentsOf: root.appendingPathComponent("signed-apps.json"))
    check("§0 the stale record is persisted in signed-apps.json",
          savedJSON.flatMap { String(data: $0, encoding: .utf8) }?.contains("MissingApp-1.0.ipa") == true)

    // MARK: - §1 Missing file → shareURL nil (alert path).

    check("§1 missing .ipa → shareURL nil",
          await MainActor.run { store.shareURL(for: missingIPA) } == nil)
    check("§1 missing .tipa → shareURL nil",
          await MainActor.run { store.shareURL(for: missingTIPA) } == nil)
    check("§1 missing .ipa → signedAppExists false",
          await MainActor.run { store.signedAppExists(missingIPA) } == false)
    check("§1 missing .tipa → signedAppExists false",
          await MainActor.run { store.signedAppExists(missingTIPA) } == false)

    // MARK: - §2 Present file → shareURL is the exact URL.

    let presentIPA = makeSigned(displayName: "Present App", bundleID: "com.test.present", signedFileName: "PresentApp-1.0.ipa")
    let presentTIPA = makeSigned(displayName: "Present Tipa", bundleID: "com.test.presenttipa", signedFileName: "PresentTipa-1.0.tipa")
    let presentSpaced = makeSigned(displayName: "Spaced App", bundleID: "com.test.spaced", signedFileName: "My App-1.0 (2).ipa")
    await MainActor.run { store.addSignedApp(presentIPA) }
    await MainActor.run { store.addSignedApp(presentTIPA) }
    await MainActor.run { store.addSignedApp(presentSpaced) }
    writeSignedFile("PresentApp-1.0.ipa")
    writeSignedFile("PresentTipa-1.0.tipa")
    writeSignedFile("My App-1.0 (2).ipa")

    check("§2 present .ipa → shareURL is the exact Signed/<signedFileName> URL",
          await MainActor.run { store.shareURL(for: presentIPA) } == signedDir.appendingPathComponent("PresentApp-1.0.ipa"))
    check("§2 present .ipa → shareURL keeps the filename (never renamed)",
          await MainActor.run { store.shareURL(for: presentIPA)?.lastPathComponent } == "PresentApp-1.0.ipa")
    check("§2 present .ipa → shareURL keeps the .ipa extension",
          await MainActor.run { store.shareURL(for: presentIPA)?.pathExtension } == "ipa")
    check("§2 present .tipa → shareURL is the exact Signed/<signedFileName> URL",
          await MainActor.run { store.shareURL(for: presentTIPA) } == signedDir.appendingPathComponent("PresentTipa-1.0.tipa"))
    check("§2 present .tipa → shareURL keeps the .tipa extension",
          await MainActor.run { store.shareURL(for: presentTIPA)?.pathExtension } == "tipa")
    check("§2 spaced/dotted name → shareURL keeps the filename exactly (no sanitising)",
          await MainActor.run { store.shareURL(for: presentSpaced)?.lastPathComponent } == "My App-1.0 (2).ipa")
    check("§2 present .ipa → signedAppExists true",
          await MainActor.run { store.signedAppExists(presentIPA) } == true)
    check("§2 present .tipa → signedAppExists true",
          await MainActor.run { store.signedAppExists(presentTIPA) } == true)

    // MARK: - §3 A directory at the signed path does not count.

    let dirApp = makeSigned(displayName: "Dir App", bundleID: "com.test.dir", signedFileName: "DirApp-1.0.ipa")
    await MainActor.run { store.addSignedApp(dirApp) }
    try? fm.createDirectory(at: signedDir.appendingPathComponent("DirApp-1.0.ipa"), withIntermediateDirectories: true)
    check("§3 directory at the signed path → signedAppExists false",
          await MainActor.run { store.signedAppExists(dirApp) } == false)
    check("§3 directory at the signed path → shareURL nil",
          await MainActor.run { store.shareURL(for: dirApp) } == nil)

    // MARK: - §4 Live gate: file deleted outside the app.

    let liveApp = makeSigned(displayName: "Live App", bundleID: "com.test.live", signedFileName: "LiveApp-1.0.ipa")
    await MainActor.run { store.addSignedApp(liveApp) }
    writeSignedFile("LiveApp-1.0.ipa")
    check("§4 file present → shareURL non-nil before the external delete",
          await MainActor.run { store.shareURL(for: liveApp) } != nil)
    removeSignedFile("LiveApp-1.0.ipa")
    check("§4 file deleted outside the app → shareURL nil",
          await MainActor.run { store.shareURL(for: liveApp) } == nil)
    check("§4 file deleted outside the app → signedAppExists false",
          await MainActor.run { store.signedAppExists(liveApp) } == false)
    check("§4 the stale record stays listed (only its file is gone)",
          await MainActor.run { store.signedApps.contains { $0.id == liveApp.id } } == true)
    writeSignedFile("LiveApp-1.0.ipa")
    check("§4 file re-created → shareURL non-nil again (live check, not cached)",
          await MainActor.run { store.shareURL(for: liveApp) } != nil)

    // MARK: - §5 Relaunch: a fresh store instance loads the records
    // from signed-apps.json and the gate still applies.

    let store2 = await MainActor.run { BruCertificateStore() }
    check("§5 relaunched store loads the missing-file record",
          await MainActor.run { store2.signedApps.contains { $0.id == missingIPA.id } } == true)
    check("§5 relaunched store: missing-file record → shareURL nil",
          await MainActor.run { store2.shareURL(for: missingIPA) } == nil)
    check("§5 relaunched store: present-file record → shareURL is the exact URL",
          await MainActor.run { store2.shareURL(for: presentIPA) } == signedDir.appendingPathComponent("PresentApp-1.0.ipa"))

    // MARK: - §6 signedAppURL unchanged for existing callers.

    let signedURL = await MainActor.run { store.signedAppURL(for: presentIPA) }
    let sharedURL = await MainActor.run { store.shareURL(for: presentIPA) }
    check("§6 present file → signedAppURL is the same URL shareURL returns",
          signedURL == sharedURL)
    check("§6 missing file → signedAppURL still returns Signed/<signedFileName> (old API unchanged)",
          await MainActor.run { store.signedAppURL(for: missingIPA) } == signedDir.appendingPathComponent("MissingApp-1.0.ipa"))

    // MARK: - §7 Source proof: the real store carries the gate and
    // the stub mirrors it (guards against stub/real drift).

    let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
    let candidateRoots = [envRoot, "../", ".", "../../brustore"].compactMap { $0 }
    var repoRoot: String? = nil
    for candidate in candidateRoots {
        let probe = (candidate as NSString).appendingPathComponent("Sources/BrewStore/Signing/BrewCertificateStore.swift")
        if fm.fileExists(atPath: probe) { repoRoot = candidate; break }
    }
    if let repoRoot {
        let realStore = (repoRoot as NSString).appendingPathComponent("Sources/BrewStore/Signing/BrewCertificateStore.swift")
        let stubFile = (repoRoot as NSString).appendingPathComponent("host-tests/BruStoresStubs.swift")
        let realSource = try? String(contentsOfFile: realStore, encoding: .utf8)
        let stubSource = try? String(contentsOfFile: stubFile, encoding: .utf8)
        check("§7 real BruCertificateStore.swift carries signedAppExists",
              realSource?.contains("func signedAppExists(_ app: BruSignedApp) -> Bool") == true)
        check("§7 real BruCertificateStore.swift carries shareURL",
              realSource?.contains("func shareURL(for app: BruSignedApp) -> URL?") == true)
        check("§7 real shareURL gates on existence (nil when missing)",
              realSource?.contains("signedAppExists(app) ? signedAppURL(for: app) : nil") == true)
        check("§7 stub mirrors signedAppExists",
              stubSource?.contains("func signedAppExists(_ app: BruSignedApp) -> Bool") == true)
        check("§7 stub mirrors shareURL",
              stubSource?.contains("func shareURL(for app: BruSignedApp) -> URL?") == true)
    } else {
        check("§7 repo tree found (BrewCertificateStore.swift locatable)", false)
    }

    cleanTree()
}

// MARK: - Summary

print("BruSignedAppsShareStoreHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

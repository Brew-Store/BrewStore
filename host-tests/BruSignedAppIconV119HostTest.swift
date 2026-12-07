// BruSignedAppIconV119HostTest.swift
//
// BrewStore v1.1.9 host test — signed-app icon FIX ATTEMPT
// (Devon, 2026-12-06 17:35 CST: "could you just try to fix it").
//
// WHAT IS KNOWN (do not re-investigate): Devon signed fresh on
// 1.1.7 and the unsigned version DOES show an icon; the icon .png
// files ARE in Documents/BrewStore/Cache/Icons/ (extraction +
// write work on device); the host repro REFUTED the zip-layout
// hypothesis (real zsign output reads fine, both engines' output
// is repacked with BruZipWriter). So the break is on-device,
// somewhere between the cached file and the row — and this
// release hardens EVERY link instead of guessing which one:
//
// (a) SIGN-TIME FALLBACK (upsertSigned → resolveSignedIconPNG):
//     signed file → library app's cached icon bytes → library
//     app's unsigned file → unsigned sibling (same bundle ID)
//     cached bytes → sibling file. Covers the bundle-ID-change
//     case: the sign renames the bundle ID, so no branch matches
//     the unsigned row by bundleID and the new signed record
//     would otherwise start icon-less while the icon sits on the
//     old row.
// (b) BACKFILL FALLBACK (reconcile): nil-icon records now also
//     try an unsigned sibling (same bundle ID) — cached bytes,
//     then its file — and adopt an already-cached `<recordID>.png`.
//     The own-file read switched from read().icon?.pngData() to
//     iconData (same icon selection, raw bytes — the old path
//     needs a real UIImage, so it could never be proved on host).
// (c) LOGGING: the icon outcome of every sign goes into the
//     signing log (bytes vs nil, cache write ok/fail, which source
//     the bytes came from) — a future failure leaves evidence.
// (d) DUPLICATE-ROW AUDIT: the empty-bundleID fall-through in
//     upsertSigned (branches 2/3 need a non-empty bundle ID, so a
//     sign with an empty bundle ID whose signed file already had
//     a record did NOTHING at all) is closed — that record is now
//     updated in place. fillMissingIcon also adopts a cached
//     `<recordID>.png` under a nil/stale iconFileName.
// (e) VIEW LOADER: re-verified, NOT changed — taskID already
//     changes letter → file:<path> and the loader only marks on
//     success (BruAppIconView.swift).
//
// WHAT THIS TEST PROVES ON THE LINUX HOST: the real
// BruLibraryStore (same harness as BruStoresV113HostTest) —
// sign-time fallback through each source, backfill fallback per
// bundleID, `<recordID>.png` adoption, the empty-bundleID close,
// log lines for both outcomes, and the Edit-sheet one-line row
// (source proof). Whether the icon actually renders in the Apps
// tab on a real iPhone is only verifiable on device.
//
// HONEST LIMIT (pinned here): an .app with no AppIcon PNG —
// icons only in Assets.car — yields no icon bytes from any
// source, so those apps still show the letter tile. Assets.car
// is never decoded.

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

func waitFor(_ condition: @escaping () async -> Bool, tries: Int = 50) async -> Bool {
    for _ in 0..<tries {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return false
}

let fm = FileManager.default
let root = BruPaths.rootURL
let legacyRoot = BruPaths.documentsURL.appendingPathComponent("BruStore", isDirectory: true)

/// Disk sections may run only when no BrewStore/BruStore tree exists
/// yet; otherwise they would touch real data.
let diskUsable = !fm.fileExists(atPath: root.path) && !fm.fileExists(atPath: legacyRoot.path)

/// Remove every tree this test created under Documents/.
func cleanTree() {
    try? fm.removeItem(at: root)
    try? fm.removeItem(at: legacyRoot)
    let documents = BruPaths.documentsURL
    if let contents = try? fm.contentsOfDirectory(atPath: documents.path), contents.isEmpty {
        try? fm.removeItem(at: documents)
    }
}

func makeSigned(displayName: String, bundleID: String, signedFileName: String, version: String = "2.0") -> BruSignedApp {
    BruSignedApp(
        id: UUID().uuidString, displayName: displayName, bundleID: bundleID,
        version: version, signedFileName: signedFileName,
        certificateID: "cert-1", certificateName: "Test Cert",
        engineUsed: "Zsign",
        signedDate: Date(timeIntervalSince1970: 1_500_000),
        profileExpirationDate: Date(timeIntervalSince1970: 2_000_000))
}

func signResult(displayName: String, bundleID: String, signedFileName: String, version: String = "2.0") -> BruSignEngine.Result {
    BruSignEngine.Result(
        signedIPAURL: BruPaths.signedURL.appendingPathComponent(signedFileName),
        signedApp: makeSigned(displayName: displayName, bundleID: bundleID, signedFileName: signedFileName, version: version),
        engineUsed: "Zsign")
}

/// Copy a fixture into a directory under a chosen name.
func stageFixture(_ src: URL, dir: URL, name: String) -> URL? {
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let dest = dir.appendingPathComponent(name)
    guard (try? fm.copyItem(at: src, to: dest)) != nil else { return nil }
    return dest
}

func logLines() -> [String] { SigningLog.shared.snapshot() }
func logHas(_ fragment: String) -> Bool { logLines().contains { $0.contains(fragment) } }

// The @2x icon bytes the pref fixture promises (same as
// BruSignedAppIconHostTest / make-ipa-fixtures.py).
let expected2X = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("ICON-2X-".utf8) + Data(repeating: 0x41, count: 100)

if !diskUsable {
    print("SKIP BruSignedAppIconV119HostTest: Documents tree already exists (real data present); not touching it")
} else if let fixtures = ProcessInfo.processInfo.environment["BRU_FIXTURES"] {
    let prefURL = URL(fileURLWithPath: fixtures).appendingPathComponent("pref.ipa")
    let carURL = URL(fileURLWithPath: fixtures).appendingPathComponent("caronly.ipa")
    if !fm.fileExists(atPath: prefURL.path) || !fm.fileExists(atPath: carURL.path) {
        print("SKIP BruSignedAppIconV119HostTest: fixtures missing at \(fixtures)")
    } else {
        let state = await MainActor.run { BrewStoreState() }
        // Let the init's background reconcile (empty library) finish
        // so a later forced reconcile is not swallowed by the
        // isReconciling guard.
        try? await Task.sleep(nanoseconds: 2_000_000_000)

        /// HOST REALITY: importIPA cannot extract an icon on Linux
        /// (the UIKit stub's UIImage(data:) always returns nil), so
        /// the "unsigned row shows its icon" state is seeded by
        /// hand: write the @2x bytes to Cache/Icons/<id>.png and
        /// set iconFileName. The on-device import path is covered
        /// by the v1.0.2-era tests and by Devon's own report
        /// (unsigned shows its icon on device).
        let seedCachedIcon: (BruLibraryApp) async -> BruLibraryApp = { app in
            var seeded = app
            seeded.iconFileName = "\(seeded.id).png"
            try? fm.createDirectory(at: BruPaths.iconsURL, withIntermediateDirectories: true)
            try? expected2X.write(to: BruPaths.iconsURL.appendingPathComponent(seeded.iconFileName!))
            await MainActor.run { state.library.updateApp(seeded) }
            return seeded
        }

        // MARK: - §0. Positive control: signed file HAS an icon

        _ = stageFixture(prefURL, dir: BruPaths.signedURL, name: "Control-signed.ipa")
        await MainActor.run {
            state.handleSigned(libraryApp: nil,
                result: signResult(displayName: "Control App", bundleID: "com.example.pref", signedFileName: "Control-signed.ipa"))
        }
        let control = await MainActor.run { state.library.apps.first { $0.bundleID == "com.example.pref" && $0.isSigned } }
        check("§0 signed file with icon: record created", control != nil)
        if let control {
            check("§0 signed file with icon: iconFileName set", control.iconFileName != nil)
            if let name = control.iconFileName {
                let bytes = try? Data(contentsOf: BruPaths.iconsURL.appendingPathComponent(name))
                checkEqual("§0 signed file with icon: cached bytes are the @2x icon", bytes, Optional(expected2X))
            } else {
                check("§0 signed file with icon: cached file readable", false)
            }
        }
        check("§0 log: outcome line names the signed file as the source",
              logHas("Signed icon (com.example.pref)") && logHas("signed file"))

        // MARK: - §1. Adoption: record lost its name, bytes on disk

        // Import the unsigned app (real import extracts its icon),
        // then simulate the lost-name state: clear iconFileName
        // while the <id>.png file stays in Cache/Icons/. Delete
        // the unsigned file too (post-delete-after-sign) so the
        // resolver's unsigned-source fallbacks find nothing — only
        // adoption can rescue this record.
        let adoptCopy = fm.temporaryDirectory.appendingPathComponent("bru-v119-adopt-\(UUID().uuidString).ipa")
        try? fm.copyItem(at: prefURL, to: adoptCopy)
        let adoptImported = try? await state.library.importIPA(fileURL: adoptCopy, sourceName: "Files")
        check("§1 import succeeds", adoptImported != nil)
        // Seed the "unsigned row shows its icon" state by hand
        // (see seedCachedIcon), then simulate the lost-name state.
        var adoptUnsigned: BruLibraryApp?
        if let imported = adoptImported {
            adoptUnsigned = await seedCachedIcon(imported)
        }
        if let adoptUnsigned {
            check("§1 seeded row has an icon", adoptUnsigned.iconFileName != nil)
            var cleared = adoptUnsigned
            cleared.iconFileName = nil
            await MainActor.run { state.library.updateApp(cleared) }
            try? fm.removeItem(at: adoptUnsigned.fileURL)
            _ = stageFixture(carURL, dir: BruPaths.signedURL, name: "Adopt-signed.ipa")
            await MainActor.run {
                state.handleSigned(libraryApp: cleared,
                    result: signResult(displayName: "Pref App", bundleID: "com.example.pref", signedFileName: "Adopt-signed.ipa"))
            }
            let signed = await MainActor.run { state.library.apps.first { $0.id == adoptUnsigned.id } }
            check("§1 adoption: record flipped to signed", signed?.isSigned == true)
            checkEqual("§1 adoption: iconFileName is the adopted <recordID>.png",
                       signed?.iconFileName, "\(adoptUnsigned.id).png")
            if let name = signed?.iconFileName {
                check("§1 adoption: adopted file exists on disk",
                      fm.fileExists(atPath: BruPaths.iconsURL.appendingPathComponent(name).path))
            } else {
                check("§1 adoption: adopted file exists on disk", false)
            }
        }

        // MARK: - §2. Insert branch: library app cached bytes

        // Detached library app (not in `apps`): its cached icon
        // file exists, so the resolver must use those bytes even
        // though the signed file (caronly shape) has no icon and
        // the bundle ID changed (no sibling matches).
        let insertCopy = fm.temporaryDirectory.appendingPathComponent("bru-v119-insert-\(UUID().uuidString).ipa")
        try? fm.copyItem(at: prefURL, to: insertCopy)
        let insertImported = try? await state.library.importIPA(fileURL: insertCopy, sourceName: "Files")
        check("§2 import succeeds", insertImported != nil)
        // Seed the cached icon (see seedCachedIcon): the detached
        // library app must carry proven-good cached bytes.
        var insertUnsigned: BruLibraryApp?
        if let imported = insertImported {
            insertUnsigned = await seedCachedIcon(imported)
        }
        if let insertUnsigned {
            var detached = insertUnsigned
            detached.id = UUID().uuidString
            _ = stageFixture(carURL, dir: BruPaths.signedURL, name: "Insert-signed.ipa")
            await MainActor.run {
                state.handleSigned(libraryApp: detached,
                    result: signResult(displayName: "Renamed App", bundleID: "com.example.renamed", signedFileName: "Insert-signed.ipa"))
            }
            let inserted = await MainActor.run { state.library.apps.first { $0.bundleID == "com.example.renamed" && $0.isSigned } }
            check("§2 insert branch: signed record created", inserted != nil)
            if let inserted {
                check("§2 insert branch: iconFileName set from the library app fallback", inserted.iconFileName != nil)
                if let name = inserted.iconFileName {
                    let bytes = try? Data(contentsOf: BruPaths.iconsURL.appendingPathComponent(name))
                    checkEqual("§2 insert branch: cached bytes are the @2x icon", bytes, Optional(expected2X))
                } else {
                    check("§2 insert branch: cached file readable", false)
                }
            }
            check("§2 log: source is the library app cached icon",
                  logHas("library app cached icon"))
            let kept = await MainActor.run { state.library.apps.first { $0.id == insertUnsigned.id } }
            check("§2 duplicate-row end state: the unsigned row still exists with its icon",
                  kept?.isSigned == false && kept?.iconFileName != nil)
        }

        // MARK: - §3. Sibling fallback at sign time (re-sign)

        // Signed record with no icon (caronly signed file, no
        // library app, no sibling yet) — then give it an unsigned
        // sibling with the same bundle ID and a cached icon, and
        // re-sign: branch 2 must fill the icon from the sibling.
        _ = stageFixture(carURL, dir: BruPaths.signedURL, name: "Sib-signed.ipa")
        await MainActor.run {
            state.handleSigned(libraryApp: nil,
                result: signResult(displayName: "Car Only", bundleID: "com.example.caronly", signedFileName: "Sib-signed.ipa"))
        }
        let sibNone = await MainActor.run { state.library.apps.first { $0.bundleID == "com.example.caronly" && $0.isSigned } }
        check("§3 setup: signed record created with no icon (caronly)", sibNone?.iconFileName == nil)
        check("§3 log: no-icon outcome leaves a letter-tile line",
              logHas("Signed icon (com.example.caronly)") && logHas("letter tile"))
        let sibCopy = fm.temporaryDirectory.appendingPathComponent("bru-v119-sib-\(UUID().uuidString).ipa")
        try? fm.copyItem(at: prefURL, to: sibCopy)
        let sibImported = try? await state.library.importIPA(fileURL: sibCopy, sourceName: "Files")
        // Seed the sibling's cached icon (see seedCachedIcon).
        var sibUnsigned: BruLibraryApp?
        if let imported = sibImported {
            sibUnsigned = await seedCachedIcon(imported)
        }
        if let sibUnsigned {
            var renamed = sibUnsigned
            renamed.bundleID = "com.example.caronly"
            await MainActor.run { state.library.updateApp(renamed) }
            await MainActor.run {
                state.handleSigned(libraryApp: nil,
                    result: signResult(displayName: "Car Only", bundleID: "com.example.caronly", signedFileName: "Sib-signed.ipa"))
            }
            let filled = await MainActor.run { state.library.apps.first { $0.bundleID == "com.example.caronly" && $0.isSigned } }
            check("§3 sibling fallback: re-sign filled the icon", filled?.iconFileName != nil)
            if let name = filled?.iconFileName {
                let bytes = try? Data(contentsOf: BruPaths.iconsURL.appendingPathComponent(name))
                checkEqual("§3 sibling fallback: cached bytes are the @2x icon", bytes, Optional(expected2X))
            } else {
                check("§3 sibling fallback: cached file readable", false)
            }
            check("§3 log: source is the unsigned sibling cached icon",
                  logHas("unsigned sibling cached icon"))
            // §3b — sibling FILE path: clear both names (the cached
            // files stay on disk) so the cached-bytes steps miss
            // and the resolver must read the sibling's file.
            if let filled {
                var clearedS = filled
                clearedS.iconFileName = nil
                await MainActor.run { state.library.updateApp(clearedS) }
                var clearedW = renamed
                clearedW.iconFileName = nil
                await MainActor.run { state.library.updateApp(clearedW) }
                await MainActor.run {
                    state.handleSigned(libraryApp: nil,
                        result: signResult(displayName: "Car Only", bundleID: "com.example.caronly", signedFileName: "Sib-signed.ipa"))
                }
                let refilled = await MainActor.run { state.library.apps.first { $0.id == filled.id } }
                check("§3b sibling file path: re-sign filled the icon again", refilled?.iconFileName != nil)
                check("§3b log: source is the unsigned sibling file",
                      logHas("unsigned sibling file"))
            } else {
                check("§3b signed record exists for the second re-sign", false)
            }
        } else {
            check("§3 sibling import succeeds", false)
        }

        // MARK: - §4. Backfill fallback per bundleID

        // Two signed records with no icon (caronly signed files,
        // no library app, no sibling yet) + two unsigned siblings
        // (same bundle IDs): one with a seeded cached icon (the
        // backfill must use the cached bytes), one with only its
        // file (the backfill must read the sibling's file). One
        // reconcile must rescue both.
        for tag in ["a", "b"] {
            _ = stageFixture(carURL, dir: BruPaths.signedURL, name: "Backfill\(tag)-signed.ipa")
            await MainActor.run {
                state.handleSigned(libraryApp: nil,
                    result: signResult(displayName: "Backfill \(tag)", bundleID: "com.example.backfill-\(tag)", signedFileName: "Backfill\(tag)-signed.ipa"))
            }
        }
        let backfillA = await MainActor.run { state.library.apps.first { $0.bundleID == "com.example.backfill-a" && $0.isSigned } }
        let backfillB = await MainActor.run { state.library.apps.first { $0.bundleID == "com.example.backfill-b" && $0.isSigned } }
        check("§4 setup: both signed records created with no icon",
              backfillA?.iconFileName == nil && backfillB?.iconFileName == nil)
        let backCopyA = fm.temporaryDirectory.appendingPathComponent("bru-v119-back-a-\(UUID().uuidString).ipa")
        try? fm.copyItem(at: prefURL, to: backCopyA)
        let backImportedA = try? await state.library.importIPA(fileURL: backCopyA, sourceName: "Files")
        if let imported = backImportedA {
            var renamed = await seedCachedIcon(imported)
            renamed.bundleID = "com.example.backfill-a"
            await MainActor.run { state.library.updateApp(renamed) }
        } else {
            check("§4 sibling A import succeeds", false)
        }
        let backCopyB = fm.temporaryDirectory.appendingPathComponent("bru-v119-back-b-\(UUID().uuidString).ipa")
        try? fm.copyItem(at: prefURL, to: backCopyB)
        let backImportedB = try? await state.library.importIPA(fileURL: backCopyB, sourceName: "Files")
        if let imported = backImportedB {
            // No cached icon for B on purpose (import extracts
            // none on host): only its file can rescue S2b.
            var renamed = imported
            renamed.bundleID = "com.example.backfill-b"
            await MainActor.run { state.library.updateApp(renamed) }
        } else {
            check("§4 sibling B import succeeds", false)
        }
        await state.reconcileLibrary(force: true)
        if let backfillA, let backfillB {
            let rescuedA = await waitFor {
                await MainActor.run { state.library.apps.first { $0.id == backfillA.id }?.iconFileName != nil }
            }
            let rescuedB = await waitFor {
                await MainActor.run { state.library.apps.first { $0.id == backfillB.id }?.iconFileName != nil }
            }
            check("§4 backfill fallback: sibling cached bytes rescued A", rescuedA)
            check("§4 backfill fallback: sibling file rescued B", rescuedB)
            let afterA = await MainActor.run { state.library.apps.first { $0.id == backfillA.id } }
            let afterB = await MainActor.run { state.library.apps.first { $0.id == backfillB.id } }
            if let name = afterA?.iconFileName {
                let bytes = try? Data(contentsOf: BruPaths.iconsURL.appendingPathComponent(name))
                checkEqual("§4 backfill fallback: A cached bytes are the @2x icon", bytes, Optional(expected2X))
            } else {
                check("§4 backfill fallback: A cached file readable", false)
            }
            if let name = afterB?.iconFileName {
                let bytes = try? Data(contentsOf: BruPaths.iconsURL.appendingPathComponent(name))
                checkEqual("§4 backfill fallback: B cached bytes are the @2x icon", bytes, Optional(expected2X))
            } else {
                check("§4 backfill fallback: B cached file readable", false)
            }
            check("§4 log: backfill rescues are logged",
                  logHas("Icon backfill (com.example.backfill-a)") && logHas("Icon backfill (com.example.backfill-b)"))
        } else {
            check("§4 setup: both signed records exist for the reconcile", false)
        }

        // MARK: - §5. Backfill adoption of an existing <id>.png

        // Signed record with no icon (caronly signed file) whose
        // <recordID>.png is already in Cache/Icons/ — reconcile
        // must adopt it, with no sibling anywhere to help.
        _ = stageFixture(carURL, dir: BruPaths.signedURL, name: "AdoptBack-signed.ipa")
        await MainActor.run {
            state.handleSigned(libraryApp: nil,
                result: signResult(displayName: "Adopt Back App", bundleID: "com.example.adoptback", signedFileName: "AdoptBack-signed.ipa"))
        }
        let adoptBackID = await MainActor.run { state.library.apps.first { $0.bundleID == "com.example.adoptback" && $0.isSigned }?.id }
        let adoptBackIconBefore = await MainActor.run { state.library.apps.first { $0.id == adoptBackID }?.iconFileName }
        check("§5 setup: signed record created with no icon", adoptBackID != nil && adoptBackIconBefore == nil)
        if let adoptBackID {
            let adoptBackName = "\(adoptBackID).png"
            try? fm.createDirectory(at: BruPaths.iconsURL, withIntermediateDirectories: true)
            try? expected2X.write(to: BruPaths.iconsURL.appendingPathComponent(adoptBackName))
            await state.reconcileLibrary(force: true)
            let adoptedBack = await waitFor {
                await MainActor.run { state.library.apps.first { $0.id == adoptBackID }?.iconFileName != nil }
            }
            check("§5 backfill adoption: reconcile adopted the existing <recordID>.png", adoptedBack)
            check("§5 backfill adoption: iconFileName is the adopted name",
                  await MainActor.run { state.library.apps.first { $0.id == adoptBackID }?.iconFileName } == adoptBackName)
        }

        // MARK: - §6. Empty-bundleID fall-through closed

        // First sign creates the record (bundle ID empty, signed
        // file HAS an icon). Clear its icon, then sign again with
        // a new name/version: branches 2/3 need a non-empty bundle
        // ID and the insert guard fails (record exists), so the
        // pre-v1.1.9 code did nothing at all here. Now the record
        // must be updated in place and its icon filled.
        let emptyID: String? = await MainActor.run {
            _ = stageFixture(prefURL, dir: BruPaths.signedURL, name: "Empty-signed.ipa")
            state.handleSigned(libraryApp: nil,
                result: signResult(displayName: "Old Name", bundleID: "", signedFileName: "Empty-signed.ipa", version: "1.0"))
            return state.library.apps.first { $0.fileName == "Empty-signed.ipa" && $0.isSigned }?.id
        }
        check("§6 setup: empty-bundleID record created", emptyID != nil)
        if let emptyID {
            var cleared = await MainActor.run { state.library.apps.first { $0.id == emptyID } }
            cleared?.iconFileName = nil
            if let cleared {
                await MainActor.run { state.library.updateApp(cleared) }
            }
            await MainActor.run {
                state.handleSigned(libraryApp: nil,
                    result: signResult(displayName: "Empty App", bundleID: "", signedFileName: "Empty-signed.ipa", version: "2.0"))
            }
            let emptyAfter = await MainActor.run { state.library.apps.first { $0.id == emptyID } }
            check("§6 empty bundleID: record updated in place (not silently skipped)",
                  emptyAfter?.name == "Empty App" && emptyAfter?.version == "2.0")
            check("§6 empty bundleID: icon filled from the signed file", emptyAfter?.iconFileName != nil)
            check("§6 empty bundleID: no duplicate record was created",
                  await MainActor.run { state.library.apps.filter { $0.fileName == "Empty-signed.ipa" }.count } == 1)
        }

        // MARK: - §7. Existing icon never overwritten

        // Re-sign the §0 control record with a caronly signed
        // file: its valid icon must survive untouched.
        if let control {
            _ = stageFixture(carURL, dir: BruPaths.signedURL, name: "Control-resigned.ipa")
            let before = control.iconFileName
            await MainActor.run {
                state.handleSigned(libraryApp: control,
                    result: signResult(displayName: "Control App", bundleID: "com.example.pref", signedFileName: "Control-resigned.ipa"))
            }
            let kept = await MainActor.run { state.library.apps.first { $0.id == control.id } }
            checkEqual("§7 existing icon survives a re-sign", kept?.iconFileName, before)
        } else {
            check("§7 control record exists for the re-sign", false)
        }

        // MARK: - §8. Edit sheet: Extra injection files, one line

        let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
        let candidateRoots = [envRoot, "../", ".", "../../brustore"]
            .compactMap { $0 }
            .map { ($0 as NSString).expandingTildeInPath }
        var editSource: String?
        for rootPath in candidateRoots {
            let path = (rootPath as NSString).appendingPathComponent("Sources/BrewStore/Signing/Views/BrewEditAppView.swift")
            if fm.fileExists(atPath: path) {
                editSource = try? String(contentsOfFile: path, encoding: .utf8)
                break
            }
        }
        check("§8 BrewEditAppView.swift found (set $BRU_REPO or run from host-tests/)", editSource != nil)
        if let editSource {
            // Anchor on the Text(...) call itself (the comment above
            // it also contains the words "Extra injection files",
            // and the old long label is gone from the code).
            let marker = editSource.range(of: "Text(\"Extra injection files\")")
            let row = marker.map { String(editSource[$0.lowerBound...]).prefix(800) } ?? ""
            check("§8 Extra row: compact Add button (same pattern as the Tweaks row)",
                  row.contains("Label(\"Add\", systemImage: \"plus\")"))
            check("§8 Extra row: lineLimit(1) so nothing wraps or truncates",
                  row.contains(".lineLimit(1)"))
            check("§8 Extra row: no long \"Add .dylib / .deb\" label left",
                  !row.contains("Add .dylib / .deb"))
            check("§8 Extra row: picker behaviour unchanged (same fileImporter trigger)",
                  row.contains("showingInjectionPicker = true"))
        }

        cleanTree()
    }
}

// MARK: - Summary

print("BruSignedAppIconV119HostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

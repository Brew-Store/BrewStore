// BruAppUpdatesHostTest.swift
//
// BrewStore v1.3.1 build 31 host test — the update-apps feature:
// version comparison, updates detection, the paid-app gate, the
// record swap, the Update All outcome report, and the real
// BruLibraryStore.updateAppFile record swap on disk.
//
// THE FEATURE (Devon, 2026-12-08): BrewStore had no way to update
// an installed app — only self-update for BrewStore itself. A
// newer version in a source never flagged the installed copy.
// Build 31 adds an "Updates" section at the top of the Apps tab
// (only when updates exist), per-app Update + Update All, the
// same downloader as Get, and a record swap that lands the new
// version UNSIGNED, ready to sign/install from its row.
//
// THE RULES (each asserted here):
//   - Detection: same bundle ID, source version STRICTLY newer
//     than the installed version, enabled sources only (the
//     caller passes BruSourceStore.allApps — the Apps tab wiring
//     is source proof in §6), numeric per-component comparison
//     ("1.10" > "1.9", "2.0" > "1.9.9", "1.0" == "1.0.0").
//   - Unparseable versions (either side) never list an update;
//     a listing with no download URL never lists either.
//   - An already-purchased paid app updates free; a paid app
//     never purchased goes through the payment sheet first.
//   - The record swap updates the SAME record in place (same id,
//     dateAdded kept, tweaks + signing options carried over),
//     version bumped, unsigned, expiry cleared, old file deleted
//     (from Apps/ or Signed/), new file in Apps/. A failed
//     download / unreadable package / missing record leaves the
//     old version exactly as it was.
//   - .tipa behaves exactly like .ipa (the download file name
//     keeps the extension).
//
// Compiles the REAL BruAppUpdates.swift + BruLibraryStore
// (BrewStores.swift) with the same source set as
// BruStoresV113HostTest.swift. The SwiftUI Updates UI itself
// does not compile on the Linux host — it is source proof (§6).
//
// Run (from host-tests/):
//   ./run-host-tests.sh
//
// NOTE on disk side effects: the disk section (§7) runs only when
// neither Documents/BrewStore/ nor the legacy Documents/BruStore/
// exists yet and deletes the whole tree it creates afterwards
// (same guard as BruStoresV105/V113HostTest). When either already
// exists the disk section SKIPs — the pure checks (§1–§6) still
// run and still fail the run if they fail.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Combine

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

func read(_ name: String) -> String? {
    guard let repoRoot else { return nil }
    let path = (repoRoot as NSString).appendingPathComponent(name)
    return try? String(contentsOfFile: path, encoding: .utf8)
}

let repoRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
let fixturesDir = ProcessInfo.processInfo.environment["BRU_FIXTURES"]

// MARK: - Fixtures

func sourceApp(name: String = "Race App", bundleID: String = "com.test.raceapp",
               version: String = "2.0", downloadURL: URL? = URL(string: "https://example.com/race-2.0.ipa"),
               price: Double? = nil, paymentType: BruPaymentType? = nil) -> BruApp {
    BruApp(name: name, bundleID: bundleID, version: version, downloadURL: downloadURL,
           sourceName: "Test Source", price: price, paymentType: paymentType)
}

func libraryApp(id: String = "lib-race", name: String = "Race App",
                bundleID: String = "com.test.raceapp", version: String = "1.0",
                fileName: String = "race-1.0.ipa", isSigned: Bool = false,
                sourceName: String = "Test Source") -> BruLibraryApp {
    BruLibraryApp(id: id, name: name, bundleID: bundleID, version: version,
                  fileName: fileName, isSigned: isSigned, expiryDate: nil,
                  iconFileName: nil, dateAdded: Date(timeIntervalSince1970: 1_700_000_000),
                  sourceName: sourceName, selectedTweakIDs: [], signingOptions: nil)
}

// MARK: - §1. Version comparison

do {
    checkEqual("1.10 > 1.9", BruAppUpdates.compareVersions("1.10", "1.9"), .orderedDescending)
    checkEqual("1.9 < 1.10", BruAppUpdates.compareVersions("1.9", "1.10"), .orderedAscending)
    checkEqual("2.0 > 1.9.9", BruAppUpdates.compareVersions("2.0", "1.9.9"), .orderedDescending)
    checkEqual("1.9.9 < 2.0", BruAppUpdates.compareVersions("1.9.9", "2.0"), .orderedAscending)
    checkEqual("1.2.3 == 1.2.3", BruAppUpdates.compareVersions("1.2.3", "1.2.3"), .orderedSame)
    checkEqual("1.0 == 1.0.0 (missing components are zero)",
               BruAppUpdates.compareVersions("1.0", "1.0.0"), .orderedSame)
    checkEqual("1.0.0 == 1 (missing components are zero)",
               BruAppUpdates.compareVersions("1.0.0", "1"), .orderedSame)
    checkEqual("1.0 < 1.0.0.1", BruAppUpdates.compareVersions("1.0", "1.0.0.1"), .orderedAscending)
    checkEqual("1.0.0.0.0 == 1", BruAppUpdates.compareVersions("1.0.0.0.0", "1"), .orderedSame)
    checkEqual("01.02 == 1.2 (leading zeros)", BruAppUpdates.compareVersions("01.02", "1.2"), .orderedSame)
    checkEqual("1.0 with trailing space == 1.0", BruAppUpdates.compareVersions("1.0 ", "1.0"), .orderedSame)
    checkEqual("10.0.0 > 9.99.99", BruAppUpdates.compareVersions("10.0.0", "9.99.99"), .orderedDescending)
    // A 30-digit component must compare by length, not by Int
    // conversion — Int("999…") traps on Linux.
    checkEqual("30-digit component > 1 (no overflow)",
               BruAppUpdates.compareVersions("999999999999999999999999999999", "1"), .orderedDescending)
    checkEqual("30-digit vs 31-digit compares by length",
               BruAppUpdates.compareVersions("999999999999999999999999999999", "1000000000000000000000000000000"), .orderedAscending)
    checkEqual("empty version is unparseable", BruAppUpdates.compareVersions("", "1.0"), nil)
    checkEqual("unparseable rhs", BruAppUpdates.compareVersions("1.0", ""), nil)
    checkEqual("1.0-beta is unparseable", BruAppUpdates.compareVersions("1.0-beta", "1.0"), nil)
    checkEqual("v1.2 is unparseable", BruAppUpdates.compareVersions("v1.2", "1.2"), nil)
    checkEqual("1..2 is unparseable", BruAppUpdates.compareVersions("1..2", "1.2"), nil)
    checkEqual("1.2. is unparseable", BruAppUpdates.compareVersions("1.2.", "1.2"), nil)
    checkEqual(".1.2 is unparseable", BruAppUpdates.compareVersions(".1.2", "1.2"), nil)
}

// MARK: - §2. Updates detection

do {
    let installed = libraryApp(version: "1.0")
    let newer = sourceApp(version: "2.0")
    let found = BruAppUpdates.availableUpdates(libraryApps: [installed], sourceApps: [newer])
    checkEqual("newer source version lists the update", found.count, 1)
    if let update = found.first {
        checkEqual("update carries the library record id", update.libraryAppID, "lib-race")
        checkEqual("update carries the bundle ID", update.bundleID, "com.test.raceapp")
        checkEqual("update carries the installed version", update.installedVersion, "1.0")
        checkEqual("update carries the available version", update.availableVersion, "2.0")
        checkEqual("update carries the source listing", update.sourceApp, newer)
    }

    check("same version is not an update",
          BruAppUpdates.availableUpdates(libraryApps: [libraryApp(version: "2.0")],
                                         sourceApps: [sourceApp(version: "2.0")]).isEmpty)
    check("older source version is not an update",
          BruAppUpdates.availableUpdates(libraryApps: [libraryApp(version: "2.0")],
                                         sourceApps: [sourceApp(version: "1.0")]).isEmpty)
    check("installed newer than every source version is not an update",
          BruAppUpdates.availableUpdates(libraryApps: [libraryApp(version: "3.0")],
                                         sourceApps: [sourceApp(version: "2.0")]).isEmpty)
    check("bundle ID in no source is not an update",
          BruAppUpdates.availableUpdates(libraryApps: [libraryApp()],
                                         sourceApps: [sourceApp(bundleID: "com.test.other")]).isEmpty)
    check("source version unparseable is never an update",
          BruAppUpdates.availableUpdates(libraryApps: [libraryApp(version: "1.0")],
                                         sourceApps: [sourceApp(version: "2.0-beta")]).isEmpty)
    check("installed version unparseable is never an update",
          BruAppUpdates.availableUpdates(libraryApps: [libraryApp(version: "1.0-beta")],
                                         sourceApps: [sourceApp(version: "2.0")]).isEmpty)
    check("source listing with no download URL is never an update",
          BruAppUpdates.availableUpdates(libraryApps: [libraryApp(version: "1.0")],
                                         sourceApps: [sourceApp(version: "2.0", downloadURL: nil)]).isEmpty)
    check("empty bundle ID on the installed app is never an update",
          BruAppUpdates.availableUpdates(libraryApps: [libraryApp(bundleID: "")],
                                         sourceApps: [sourceApp(version: "2.0")]).isEmpty)
    check("empty bundle ID on the source listing is ignored",
          BruAppUpdates.availableUpdates(libraryApps: [libraryApp(version: "1.0")],
                                         sourceApps: [sourceApp(bundleID: "", version: "2.0")]).isEmpty)

    // Newest listing wins when several share a bundle ID.
    let two = BruAppUpdates.availableUpdates(
        libraryApps: [libraryApp(version: "1.0")],
        sourceApps: [sourceApp(version: "1.5"), sourceApp(version: "2.0")])
    checkEqual("newest of two listings wins", two.first?.availableVersion, "2.0")
    let twoReversed = BruAppUpdates.availableUpdates(
        libraryApps: [libraryApp(version: "1.0")],
        sourceApps: [sourceApp(version: "2.0"), sourceApp(version: "1.5")])
    checkEqual("newest wins regardless of listing order", twoReversed.first?.availableVersion, "2.0")
    let withBad = BruAppUpdates.availableUpdates(
        libraryApps: [libraryApp(version: "1.0")],
        sourceApps: [sourceApp(version: "2.0"), sourceApp(version: "3.0-beta")])
    checkEqual("unparseable listing never beats a parseable one", withBad.first?.availableVersion, "2.0")

    // Library order is preserved; only updatable apps are listed.
    let multi = BruAppUpdates.availableUpdates(
        libraryApps: [libraryApp(id: "a", bundleID: "com.test.a", version: "1.0"),
                      libraryApp(id: "b", bundleID: "com.test.b", version: "2.0"),
                      libraryApp(id: "c", bundleID: "com.test.c", version: "1.0")],
        sourceApps: [sourceApp(bundleID: "com.test.c", version: "1.1"),
                     sourceApp(bundleID: "com.test.a", version: "1.2"),
                     sourceApp(bundleID: "com.test.b", version: "2.0")])
    checkEqual("only updatable apps are listed, in library order",
               multi.map { $0.libraryAppID }, ["a", "c"])
}

// MARK: - §3. Paid-app gate: already purchased updates free

do {
    let paid = sourceApp(price: 2.99, paymentType: .url)
    check("paid app never purchased needs payment",
          BruAppUpdates.needsPayment(for: paid, purchasedBundleIDs: []))
    check("paid app already purchased updates free",
          !BruAppUpdates.needsPayment(for: paid, purchasedBundleIDs: ["com.test.raceapp"]))
    check("free app never needs payment",
          !BruAppUpdates.needsPayment(for: sourceApp(), purchasedBundleIDs: []))
    check("price 0 with no paymentType is not paid",
          !BruAppUpdates.needsPayment(for: sourceApp(price: 0), purchasedBundleIDs: []))
    let patreon = sourceApp(price: 5.0, paymentType: .patreon)
    check("Patreon app never purchased needs payment",
          BruAppUpdates.needsPayment(for: patreon, purchasedBundleIDs: []))
    check("Patreon app already purchased updates free",
          !BruAppUpdates.needsPayment(for: patreon, purchasedBundleIDs: ["com.test.raceapp"]))
    // A purchase of a DIFFERENT app does not unlock this one.
    check("purchase of another bundle ID does not unlock",
          BruAppUpdates.needsPayment(for: paid, purchasedBundleIDs: ["com.test.other"]))
}

// MARK: - §4. Record swap (pure): identity resolution + applyUpdate

do {
    let old = libraryApp()
    var oldWithExtras = old
    oldWithExtras.selectedTweakIDs = ["tweak-1"]
    var opts = BruSigningOptions.default
    opts.appName = "Renamed App"
    oldWithExtras.signingOptions = opts
    oldWithExtras.expiryDate = Date(timeIntervalSince1970: 1_800_000_000)

    // File values win.
    let info = BruAppUpdates.resolveUpdateInfo(
        fileDisplayName: "Race App", fileBundleID: "com.test.raceapp", fileVersion: "2.0",
        sourceApp: sourceApp(), oldName: "Old Name", oldBundleID: "com.test.old", oldVersion: "1.0")
    checkEqual("file identity wins", info, BruAppUpdates.ResolvedUpdateInfo(name: "Race App", bundleID: "com.test.raceapp", version: "2.0"))

    // Empty file values fall back to the source listing, then to
    // the old record — an update never blanks a field.
    let fallback = BruAppUpdates.resolveUpdateInfo(
        fileDisplayName: "", fileBundleID: "", fileVersion: "",
        sourceApp: sourceApp(name: "Source Name", version: "2.0"),
        oldName: "Old Name", oldBundleID: "com.test.old", oldVersion: "1.0")
    checkEqual("empty file values fall back to the source listing", fallback,
               BruAppUpdates.ResolvedUpdateInfo(name: "Source Name", bundleID: "com.test.raceapp", version: "2.0"))
    let oldFallback = BruAppUpdates.resolveUpdateInfo(
        fileDisplayName: "", fileBundleID: "", fileVersion: "",
        sourceApp: sourceApp(name: "", bundleID: "", version: ""),
        oldName: "Old Name", oldBundleID: "com.test.old", oldVersion: "1.0")
    checkEqual("empty source values fall back to the old record", oldFallback,
               BruAppUpdates.ResolvedUpdateInfo(name: "Old Name", bundleID: "com.test.old", version: "1.0"))

    let updated = BruAppUpdates.applyUpdate(
        to: oldWithExtras, newFileName: "new-uuid-race-2.0.ipa", info: info,
        newSourceName: "Test Source", newIconFileName: "lib-race.png")
    checkEqual("same record id after update", updated.id, old.id)
    checkEqual("dateAdded kept", updated.dateAdded, old.dateAdded)
    checkEqual("version bumped", updated.version, "2.0")
    checkEqual("file name replaced", updated.fileName, "new-uuid-race-2.0.ipa")
    checkEqual("updated app is unsigned", updated.isSigned, false)
    checkEqual("expiry cleared", updated.expiryDate, nil)
    checkEqual("source name updated", updated.sourceName, "Test Source")
    checkEqual("icon file name updated", updated.iconFileName, "lib-race.png")
    checkEqual("chosen tweaks carried over", updated.selectedTweakIDs, ["tweak-1"])
    checkEqual("signing options carried over", updated.signingOptions?.appName, "Renamed App")

    // No new icon: the old icon is kept, not blanked.
    let keptIcon = BruAppUpdates.applyUpdate(
        to: oldWithExtras, newFileName: "new-uuid-race-2.0.ipa", info: info,
        newSourceName: "Test Source", newIconFileName: nil)
    checkEqual("no new icon keeps the old icon", keptIcon.iconFileName, oldWithExtras.iconFileName)
}

// MARK: - §5. Update All outcome report

do {
    let ok = BruAppUpdates.summary(updated: 2, failed: [], skippedPayment: 0, cancelled: false)
    checkEqual("two updated", ok, "Updated 2 apps.")
    checkEqual("one updated (singular)", BruAppUpdates.summary(updated: 1, failed: [], skippedPayment: 0, cancelled: false),
               "Updated 1 app.")
    checkEqual("nothing updated", BruAppUpdates.summary(updated: 0, failed: [], skippedPayment: 0, cancelled: false),
               "Nothing was updated.")
    let mixed = BruAppUpdates.summary(
        updated: 1,
        failed: [(name: "Race App", reason: "The download failed.")],
        skippedPayment: 1, cancelled: true)
    check("mixed outcome names the failed app and reason",
          mixed.contains("Race App") && mixed.contains("The download failed."))
    check("mixed outcome names the payment skip",
          mixed.contains("1 app needs payment"))
    check("mixed outcome names the cancellation",
          mixed.contains("Stopped"))
    check("mixed outcome counts the update",
          mixed.hasPrefix("Updated 1 app."))
    let skipped = BruAppUpdates.summary(updated: 0, failed: [], skippedPayment: 2, cancelled: false)
    checkEqual("two skipped for payment (plural)", skipped,
               "2 apps need payment — tap Update on each to pay.")
}

// MARK: - §5b. .tipa exactly like .ipa

do {
    // downloadFileName keeps the URL's own last path component
    // when it names an installable package (what Get does too).
    let tipa = URL(string: "https://example.com/race-2.0.tipa")!
    checkEqual(".tipa download keeps its extension",
               BruInstallablePackage.downloadFileName(for: tipa, bundleID: "com.test.raceapp", version: "2.0"),
               "race-2.0.tipa")
    let ipa = URL(string: "https://example.com/race-2.0.ipa")!
    checkEqual(".ipa download keeps its extension",
               BruInstallablePackage.downloadFileName(for: ipa, bundleID: "com.test.raceapp", version: "2.0"),
               "race-2.0.ipa")
    let noName = URL(string: "https://example.com/download")!
    checkEqual("URL with no package name gets the default name",
               BruInstallablePackage.downloadFileName(for: noName, bundleID: "com.test.raceapp", version: "2.0"),
               "com.test.raceapp-2.0.ipa")
    let tipaUpdate = BruAppUpdates.availableUpdates(
        libraryApps: [libraryApp(version: "1.0")],
        sourceApps: [sourceApp(version: "2.0", downloadURL: tipa)])
    checkEqual(".tipa listing is detected as an update", tipaUpdate.count, 1)
}

// MARK: - §6. Source proof: the Apps tab wiring (SwiftUI does not compile on the Linux host)

do {
    if let appsView = read("Sources/BrewStore/Views/AppsView.swift") {
        check("AppsView: Updates section exists",
              appsView.contains("Updates") && appsView.contains("updateRow"))
        check("AppsView: Updates section only when updates exist",
              appsView.contains("if !updates.isEmpty"))
        check("AppsView: update count in the section header",
              appsView.contains("1 update") && appsView.contains("updates"))
        check("AppsView: Update All button",
              appsView.contains("Update All") && appsView.contains("startUpdateAll"))
        check("AppsView: detection uses enabled sources only (allApps)",
              appsView.contains("BruAppUpdates.availableUpdates(libraryApps: state.library.apps, sourceApps: state.sources.allApps)"))
        check("AppsView: installed -> available version shown",
              appsView.contains("installedVersion") && appsView.contains("availableVersion"))
        check("AppsView: per-row update goes through updateAppFile",
              appsView.contains("state.library.updateAppFile"))
        check("AppsView: paid update opens the payment sheet",
              appsView.contains(".sheet(item: $paymentUpdate)") && appsView.contains("BruPaymentSheet(app: update.sourceApp"))
        check("AppsView: update starts only after payment (onPaid)",
              appsView.contains("onPaid:") && appsView.contains("startUpdate(update)"))
        check("AppsView: failed update names the app and the reason",
              appsView.contains("Could not update \\(update.name)"))
        check("AppsView: Update All reports its outcome",
              appsView.contains("updateAllSummary") && appsView.contains("BruAppUpdates.summary"))
        check("AppsView: update progress + Cancel shown while downloading",
              appsView.contains("updateProgressView") && appsView.contains("Cancel"))
    } else {
        check("AppsView.swift readable", false)
    }
    if let stores = read("Sources/BrewStore/Sources/BrewStores.swift") {
        check("BrewStores: updateAppFile exists",
              stores.contains("func updateAppFile(recordID: String, fileURL: URL, sourceApp: BruApp)"))
        check("BrewStores: failed update leaves the old version (throw before replace)",
              stores.contains("BruAppUpdateError.unreadablePackage"))
        check("BrewStores: old file deleted from Apps/ or Signed/",
              stores.contains("removeItem(at: old.fileURL)"))
        check("BrewStores: updated record is unsigned",
              stores.contains("applyUpdate(") && stores.contains("newSourceName: sourceApp.sourceName"))
    } else {
        check("BrewStores.swift readable", false)
    }
    if let updatesFile = read("Sources/BrewStore/Sources/BruAppUpdates.swift") {
        check("BruAppUpdates: numeric comparison documented",
              updatesFile.contains("1.10") && updatesFile.contains("1.9"))
        check("BruAppUpdates: disabled sources never reach detection (allApps contract)",
              updatesFile.contains("allApps"))
    } else {
        check("BruAppUpdates.swift readable", false)
    }
}

// MARK: - §7. Disk: the real record swap (guarded, like V105/V113)

let fm = FileManager.default
let root = BruPaths.rootURL
let legacyRoot = BruPaths.documentsURL.appendingPathComponent("BruStore", isDirectory: true)
let diskUsable = !fm.fileExists(atPath: root.path) && !fm.fileExists(atPath: legacyRoot.path)

func cleanTree() {
    try? fm.removeItem(at: root)
    try? fm.removeItem(at: legacyRoot)
    try? fm.removeItem(at: BruPaths.documentsURL)
}

if diskUsable, let fixturesDir {
    defer { cleanTree() }
    let v1URL = URL(fileURLWithPath: (fixturesDir as NSString).appendingPathComponent("race.ipa"))
    let v2URL = URL(fileURLWithPath: (fixturesDir as NSString).appendingPathComponent("update-v2.ipa"))
    let v1Exists = fm.fileExists(atPath: v1URL.path)
    let v2Exists = fm.fileExists(atPath: v2URL.path)
    check("disk: race.ipa fixture exists", v1Exists)
    check("disk: update-v2.ipa fixture exists", v2Exists)

    if v1Exists && v2Exists {
        let store = await MainActor.run { BruLibraryStore() }

        // Import v1.0 the way Get does, then give the record a
        // chosen tweak + signing option to prove they carry over.
        let imported = try? await store.importIPA(fileURL: v1URL, sourceName: "Test Source")
        check("disk: v1.0 imports", imported != nil)
        if let imported {
            checkEqual("disk: imported version is 1.0", imported.version, "1.0")
            checkEqual("disk: imported app is unsigned", imported.isSigned, false)
            checkEqual("disk: imported bundle ID", imported.bundleID, "com.test.raceapp")
            let oldFileURL = imported.fileURL
            check("disk: v1.0 file exists in Apps/", fm.fileExists(atPath: oldFileURL.path))
            // HOST LIMIT: the Linux UIImage stub's pngData() returns
            // nil, so importIPA (like the app code on host) never
            // caches an icon here — that is a stub limitation, not
            // an app bug. The raw icon bytes ARE readable from the
            // fixture (pure file IO, no UIKit), which is what the
            // icon path is built on; on a real iPhone the real
            // UIImage decodes them and the record gets "<id>.png".
            check("disk: icon bytes are readable from the fixture",
                  BruIpaInfo.iconData(from: v1URL) != nil)
            await MainActor.run {
                var withExtras = imported
                withExtras.selectedTweakIDs = ["tweak-1"]
                var opts = BruSigningOptions.default
                opts.appName = "Renamed App"
                withExtras.signingOptions = opts
                // Seed an icon file name the way a device import
                // would have cached one, so the update's icon-keep
                // behaviour is observable on host: with no new icon
                // bytes (stub), the old name must survive the swap.
                withExtras.iconFileName = "custom-icon.png"
                store.updateApp(withExtras)
            }

            // Stage the v2.0 download in Downloads/ (the move
            // path, exactly as the Apps tab downloads it).
            try? fm.createDirectory(at: BruPaths.downloadsURL, withIntermediateDirectories: true)
            let stagedV2 = BruPaths.downloadsURL.appendingPathComponent("com.test.raceapp-2.0.ipa")
            try? fm.copyItem(at: v2URL, to: stagedV2)

            let updated = try? await store.updateAppFile(
                recordID: imported.id, fileURL: stagedV2,
                sourceApp: sourceApp(version: "2.0"))
            check("disk: update to 2.0 succeeds", updated != nil)
            if let updated {
                checkEqual("disk: same record id after update", updated.id, imported.id)
                checkEqual("disk: version bumped to 2.0", updated.version, "2.0")
                checkEqual("disk: updated app is unsigned", updated.isSigned, false)
                checkEqual("disk: expiry cleared", updated.expiryDate, nil)
                checkEqual("disk: dateAdded kept", updated.dateAdded, imported.dateAdded)
                checkEqual("disk: chosen tweaks carried over", updated.selectedTweakIDs, ["tweak-1"])
                checkEqual("disk: signing options carried over", updated.signingOptions?.appName, "Renamed App")
                checkEqual("disk: source name updated", updated.sourceName, "Test Source")
                check("disk: file name changed", updated.fileName != imported.fileName)
                check("disk: old v1.0 file is gone", !fm.fileExists(atPath: oldFileURL.path))
                check("disk: new v2.0 file exists in Apps/", fm.fileExists(atPath: updated.fileURL.path))
                checkEqual("disk: new file lives in Apps/", updated.fileURL.deletingLastPathComponent(), BruPaths.appsURL)
                checkEqual("disk: old icon kept when the new file yields no icon bytes (host stub)",
                           updated.iconFileName, "custom-icon.png")
                check("disk: staged download was moved (not left behind)",
                      !fm.fileExists(atPath: stagedV2.path))

                // A failed update leaves the old version untouched:
                // a missing file.
                let missing = BruPaths.downloadsURL.appendingPathComponent("missing.ipa")
                do {
                    _ = try await store.updateAppFile(
                        recordID: imported.id, fileURL: missing,
                        sourceApp: sourceApp(version: "3.0"))
                    check("disk: missing file throws", false)
                } catch {
                    check("disk: missing file throws", true)
                }
                let afterMissing = await MainActor.run { store.app(id: imported.id) }
                checkEqual("disk: record unchanged after missing file", afterMissing?.version, "2.0")
                check("disk: file still exists after missing file",
                      afterMissing.map { fm.fileExists(atPath: $0.fileURL.path) } ?? false)

                // A failed update leaves the old version untouched:
                // a file that is not an app package at all.
                let garbage = BruPaths.downloadsURL.appendingPathComponent("garbage.ipa")
                try? "this is not an ipa".write(to: garbage, atomically: true, encoding: .utf8)
                do {
                    _ = try await store.updateAppFile(
                        recordID: imported.id, fileURL: garbage,
                        sourceApp: sourceApp(version: "3.0"))
                    check("disk: unreadable package throws", false)
                } catch let error as BruAppUpdateError {
                    checkEqual("disk: unreadable package error", error, .unreadablePackage)
                } catch {
                    check("disk: unreadable package throws BruAppUpdateError", false)
                }
                let afterGarbage = await MainActor.run { store.app(id: imported.id) }
                checkEqual("disk: record unchanged after unreadable package", afterGarbage?.version, "2.0")
                check("disk: file still exists after unreadable package",
                      afterGarbage.map { fm.fileExists(atPath: $0.fileURL.path) } ?? false)
                check("disk: staged garbage file was removed", !fm.fileExists(atPath: garbage.path))

                // A signed record updates too: its old file lives
                // in Signed/ and must be deleted, the replacement
                // lands in Apps/ unsigned.
                let signedName = "signed-race-2.0.ipa"
                let signedURL = BruPaths.signedURL.appendingPathComponent(signedName)
                try? fm.createDirectory(at: BruPaths.signedURL, withIntermediateDirectories: true)
                try? fm.copyItem(at: updated.fileURL, to: signedURL)
                await MainActor.run {
                    var signed = updated
                    signed.isSigned = true
                    signed.fileName = signedName
                    store.updateApp(signed)
                }
                let stagedAgain = BruPaths.downloadsURL.appendingPathComponent("com.test.raceapp-2.0.ipa")
                try? fm.copyItem(at: v2URL, to: stagedAgain)
                let reUpdated = try? await store.updateAppFile(
                    recordID: imported.id, fileURL: stagedAgain,
                    sourceApp: sourceApp(version: "2.0"))
                check("disk: signed record updates", reUpdated != nil)
                if let reUpdated {
                    checkEqual("disk: signed record is unsigned after update", reUpdated.isSigned, false)
                    check("disk: old Signed/ file is gone", !fm.fileExists(atPath: signedURL.path))
                    check("disk: replacement file exists in Apps/",
                          fm.fileExists(atPath: reUpdated.fileURL.path))
                    checkEqual("disk: replacement lives in Apps/",
                               reUpdated.fileURL.deletingLastPathComponent(), BruPaths.appsURL)
                }

                // A record that is gone throws recordNotFound.
                do {
                    _ = try await store.updateAppFile(
                        recordID: "no-such-record", fileURL: v2URL,
                        sourceApp: sourceApp(version: "2.0"))
                    check("disk: missing record throws", false)
                } catch let error as BruAppUpdateError {
                    checkEqual("disk: missing record error", error, .recordNotFound)
                } catch {
                    check("disk: missing record throws BruAppUpdateError", false)
                }
            }
        }
    }
} else {
    print("SKIP disk section (§7): Documents/BrewStore already exists, or BRU_FIXTURES is unset.")
}

// MARK: - Summary

if failed == 0 {
    print("BruAppUpdatesHostTest: \(passed) passed, 0 failed")
} else {
    print("BruAppUpdatesHostTest: \(passed) passed, \(failed) FAILED")
    exit(1)
}

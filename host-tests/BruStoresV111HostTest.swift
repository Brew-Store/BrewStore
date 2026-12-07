// BruStoresV111HostTest.swift
//
// BrewStore v1.0.11 host test — sources persistence, nested level.
//
// THE BUG (confirmed on device, 1.0.9): a source shows in the
// Sources list, then vanishes on restart. On Devon's phone,
// Documents/BrewStore/Sources/sources.json contained exactly `[]`.
// The delivered 1.0.9 binary was verified to contain the v1.0.9
// save code, so this is NOT a stale build.
//
// REPRODUCED CAUSE (host probe against the v1.0.9 models, before
// this fix): v1.0.9's per-record tolerance still decoded each
// source record as ONE `BruSource` — and `BruSource` had no custom
// init, so ONE bad nested field failed the whole record:
//   - app `size` as a string ("12345678") -> typeMismatch Int64
//   - app `versionDate` as an ISO8601 string -> typeMismatch Double
//   - app `iconURL` / `downloadURL` unparseable ("ht tp://bad")
//     -> dataCorrupted "Invalid URL string"
//   - one bad URL inside app `screenshots` -> the whole [URL]
//     decode fails at screenshots[1]
//   - app `price` as a string ("2.99") -> typeMismatch Double
//   - app `version` as a number (1.0) -> typeMismatch String
//   - tweak missing `isEnabled` / `version` / `tweakType`
//     -> keyNotFound (BruTweak had no custom init at all)
//   - tweak `size` as a string, tweak `downloadURL` unparseable
//   - source missing `isEnabled` / `apps`, `lastRefresh` as an
//     ISO string, top-level `iconURL` unparseable
//   - library record missing `selectedTweakIDs`, `dateAdded` /
//     `expiryDate` as ISO strings
// Every one of those dropped the ENTIRE source (or library
// record) at load. And v1.0.9's load() then RE-SAVED the kept
// list whenever anything dropped — `if dropped > 0 { save() }` —
// so the file was rewritten to `[]`, destroying the record AND
// the evidence. That is exactly the `[]` Devon found.
//
// THE FIX (v1.0.11, under test here):
//   - `BruApp` / `BruTweak` / `BruSource` / `BruLibraryApp` decode
//     tolerantly (BruTolerantDecode): wrong-typed size/date,
//     unparseable URLs, missing keys all coerce instead of
//     throwing; `BruSource` skips bad nested apps/tweaks
//     individually and logs the drop with its key path.
//   - load() in all three stores NEVER rewrites the file.
//   - Diagnostics state: lastSaveError / lastSaveAt /
//     lastLoadDropped / lastLoadDropDetail, diskSources() /
//     diskLibraryCount() / diskTweaksCount() (fresh disk re-reads).
//
// Compiles the REAL BrewStores.swift (with the test-only Combine
// module + BruStoresStubs.swift, as in BruStoresHostTest.swift)
// plus the real BrewModels, BrewSigningModels, BrewSigningOptions,
// BrewDownloader, BrewSourceParser, BrewAPTParser, BrewURLCodes,
// ZipArchive and ZipInflate, and the test-only LoopbackTestServer
// helper.
//
// Run (from host-tests/):
//   ./run-host-tests.sh
//
// NOTE on disk side effects: same guard as BruStoresV105HostTest —
// disk sections run ONLY when neither Documents/BrewStore/ nor the
// legacy Documents/BruStore/ exists yet and delete the whole tree
// they create afterwards.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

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

let fm = FileManager.default
let root = BruPaths.rootURL
let legacyRoot = BruPaths.documentsURL.appendingPathComponent("BruStore", isDirectory: true)
let sourcesFile = BruPaths.sourcesURL.appendingPathComponent("sources.json")
let libraryFile = BruPaths.appsURL.appendingPathComponent("library.json")
let tweaksFile = BruPaths.tweaksURL.appendingPathComponent("tweaks.json")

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

func makeSource(id: String, name: String, identifier: String, urlString: String,
                isEnabled: Bool, apps: [BruApp] = [], tweaks: [BruTweak] = []) -> BruSource {
    BruSource(
        id: id, name: name, identifier: identifier, urlString: urlString,
        iconURL: nil, subtitle: "", format: .unknown, isEnabled: isEnabled,
        apps: apps, tweaks: tweaks, lastRefresh: nil, errorMessage: nil)
}

func makeApp(name: String, bundleID: String) -> BruApp {
    BruApp(name: name, bundleID: bundleID)
}

func makeTweak(name: String, bundleID: String) -> BruTweak {
    BruTweak(
        id: UUID().uuidString, name: name, bundleID: bundleID, version: "1.0",
        downloadURL: nil, iconURL: nil, description: "", tweakType: .dylib,
        category: "", sourceID: "", sourceName: "", localFileName: nil,
        size: nil, isEnabled: true)
}

func makeLibraryApp(id: String, name: String, bundleID: String, fileName: String,
                    isSigned: Bool = false) -> BruLibraryApp {
    BruLibraryApp(
        id: id, name: name, bundleID: bundleID, version: "1.0",
        fileName: fileName, isSigned: isSigned, expiryDate: nil,
        iconFileName: nil, dateAdded: Date(timeIntervalSince1970: 1_000_000),
        sourceName: "Test", selectedTweakIDs: [], signingOptions: nil)
}

/// Read sources.json straight off disk (bypassing the store), the
/// way a relaunch would see it.
func sourcesOnDisk() -> [BruSource] {
    (try? Data(contentsOf: sourcesFile))
        .flatMap { try? JSONDecoder().decode([BruSource].self, from: $0) } ?? []
}

// MARK: - (a) Reproduced cause: real repo-shaped record with bad nested fields

if !diskUsable {
    print("SKIP reproduced cause: Documents tree already exists (real data present); not touching it")
} else {
    // ONE source carrying the field shapes real repos carry. Each
    // of the bad shapes below dropped the WHOLE source under the
    // v1.0.9 models (see the header probe list); under v1.0.11
    // the coercible ones are kept with sane values and only the
    // non-object app element is skipped.
    let recordJSON = """
    {"id":"real-1","name":"Real Repo","identifier":"com.real.repo","urlString":"https://example.com/real.json","iconURL":null,"subtitle":"","format":"BrewStore","isEnabled":true,"lastRefresh":null,"errorMessage":null,
     "apps":[
       {"name":"Good One","bundleID":"com.real.good1","version":"1.0"},
       {"name":"String Size","bundleID":"com.real.size","version":"1.0","size":"12345678"},
       {"name":"ISO Date","bundleID":"com.real.date","version":"2.0","versionDate":"2024-05-01T12:00:00Z"},
       {"name":"Bad Icon","bundleID":"com.real.icon","version":"1.0","iconURL":"ht tp://bad url/x.png"},
       {"name":"Bad Shot","bundleID":"com.real.shots","version":"1.0","screenshots":["https://example.com/a.png","ht tp://bad","https://example.com/b.png"]},
       "junk-string-element",
       {"name":"Good Two","bundleID":"com.real.good2","version":"1.0","price":"2.99"}
     ],
     "tweaks":[
       {"id":"tw-good","name":"Good Tweak","bundleID":"com.real.tweak","version":"1.0","downloadURL":"https://example.com/t.deb","iconURL":null,"description":"","tweakType":"deb","category":"","sourceID":"","sourceName":"","localFileName":null,"size":null,"isEnabled":true},
       42,
       {"id":"tw-coerced","name":"Coerced Tweak","bundleID":"com.real.tweak2","version":"1.0","downloadURL":"ht tp://bad","iconURL":null,"description":"","tweakType":"dylib","category":"","sourceID":"","sourceName":"","localFileName":null,"size":"999"}
     ]}
    """
    try? fm.createDirectory(at: BruPaths.sourcesURL, withIntermediateDirectories: true)
    try! "[\(recordJSON)]".data(using: .utf8)!.write(to: sourcesFile, options: .atomic)
    let bytesBefore = try! Data(contentsOf: sourcesFile)
    SigningLog.shared.clear()
    let store = await MainActor.run { BruSourceStore() }
    let loaded = await MainActor.run { store.sources }
    check("repro: source survives a load with bad nested fields",
          loaded.count == 1 && loaded.first?.id == "real-1")
    let apps = await MainActor.run { store.sources.first?.apps ?? [] }
    check("repro: good apps kept (6 of 7 elements)", apps.count == 6)
    check("repro: string size coerced to Int64",
          apps.first { $0.bundleID == "com.real.size" }?.size == 12345678)
    check("repro: ISO versionDate parsed",
          apps.first { $0.bundleID == "com.real.date" }?.versionDate?.timeIntervalSince1970 == 1714564800)
    check("repro: bad iconURL degrades to nil, app kept",
          apps.first { $0.bundleID == "com.real.icon" }?.iconURL == nil)
    check("repro: bad screenshot skipped, good ones kept",
          apps.first { $0.bundleID == "com.real.shots" }?.screenshots.count == 2)
    check("repro: string price coerced to Double",
          apps.first { $0.bundleID == "com.real.good2" }?.price == 2.99)
    check("repro: non-object app element skipped, neighbours kept",
          apps.contains { $0.bundleID == "com.real.good1" } && apps.contains { $0.bundleID == "com.real.good2" })
    let tweaks = await MainActor.run { store.sources.first?.tweaks ?? [] }
    check("repro: good tweak kept", tweaks.contains { $0.id == "tw-good" })
    check("repro: tweak missing isEnabled coerced (defaults true) and kept",
          tweaks.first { $0.id == "tw-coerced" }?.isEnabled == true)
    check("repro: coerced tweak bad downloadURL is nil",
          tweaks.first { $0.id == "tw-coerced" }?.downloadURL == nil)
    check("repro: non-object tweak element skipped", tweaks.count == 2)
    // Diagnostics state for this load: 2 nested items dropped
    // (one bad app element, one bad tweak element).
    check("repro: lastLoadDropped counts the nested drops",
          await MainActor.run { store.lastLoadDropped } == 2)
    let detail = await MainActor.run { store.lastLoadDropDetail ?? "" }
    check("repro: drop detail names the bad app element", detail.contains("app[5]"))
    check("repro: drop detail names the bad tweak element", detail.contains("tweak[1]"))
    // (d) load() NEVER rewrites the file — the bytes must be
    // identical after a load that dropped items. Under v1.0.9
    // this file was rewritten to `[]` right here.
    check("repro: file bytes unchanged after a load that dropped items",
          (try? Data(contentsOf: sourcesFile)) == bytesBefore)
    // A second relaunch still sees the same source and apps: no
    // progressive loss across launches.
    let relaunched = await MainActor.run { BruSourceStore() }
    check("repro: second relaunch still loads the source",
          await MainActor.run { relaunched.sources }.count == 1)
    check("repro: second relaunch still loads all 6 apps",
          await MainActor.run { relaunched.sources }.first?.apps.count == 6)
    check("repro: file bytes still unchanged after the second load",
          (try? Data(contentsOf: sourcesFile)) == bytesBefore)
    cleanTree()
}

// MARK: - (b) Placeholder round-trip with real repo-shaped content (loopback)

if !diskUsable {
    print("SKIP placeholder round-trip: Documents tree already exists (real data present); not touching it")
} else {
    // BrewStore-format repo whose apps carry real repo shapes:
    // ISO versionDate, size as a string, a very long
    // versionDescription, an icon URL with a space. The parser
    // normalises these; the round-trip proves the normalised
    // record survives add -> relaunch intact.
    let longDescription = String(repeating: "Changelog line. ", count: 300)
    let server = LoopbackTestServer()
    server.setHandler(path: "/real-repo.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data("""
            {
              "bruStoreVersion": 1,
              "name": "Real Repo",
              "identifier": "com.real.repo",
              "apps": [
                {"name": "Alpha", "bundleID": "com.real.alpha", "developerName": "Dev", "version": "1.0",
                 "versionDate": "2024-05-01T12:00:00Z", "versionDescription": "\(longDescription)",
                 "downloadURL": "https://example.com/alpha.ipa", "iconURL": "https://example.com/my icon.png", "size": "12345678"},
                {"name": "Beta", "bundleID": "com.real.beta", "developerName": "Dev", "version": "2.0",
                 "versionDate": "2024-06-15", "downloadURL": "https://example.com/beta.ipa", "size": 555},
                {"name": "Gamma", "bundleID": "com.real.gamma", "developerName": "Dev", "version": "3.0",
                 "downloadURL": "https://example.com/gamma.ipa"}
              ]
            }
            """.utf8))
    }
    do {
        try server.start()
        let repoURL = server.baseURL.appendingPathComponent("real-repo.json").absoluteString
        let store = await MainActor.run { BruSourceStore() }
        await store.addSource(urlString: repoURL)
        let sourceID = await MainActor.run { store.sources.first?.id ?? "" }
        let relaunched = await MainActor.run { BruSourceStore() }
        let reloaded = await MainActor.run { relaunched.sources.first { $0.id == sourceID } }
        check("round-trip: real repo-shaped source survives a relaunch", reloaded != nil)
        check("round-trip: all 3 apps survive", reloaded?.apps.count == 3)
        check("round-trip: string size coerced on the way through",
              reloaded?.apps.first { $0.bundleID == "com.real.alpha" }?.size == 12345678)
        check("round-trip: ISO versionDate parsed on the way through",
              reloaded?.apps.first { $0.bundleID == "com.real.alpha" }?.versionDate?.timeIntervalSince1970 == 1714564800)
        check("round-trip: long versionDescription kept whole",
              reloaded?.apps.first { $0.bundleID == "com.real.alpha" }?.versionDescription.count == longDescription.count)
        check("round-trip: date-only versionDate parsed",
              reloaded?.apps.first { $0.bundleID == "com.real.beta" }?.versionDate != nil)
        // Toggle off, relaunch again — the disabled state sticks.
        await MainActor.run { relaunched.setEnabled(id: sourceID, isEnabled: false) }
        let relaunched2 = await MainActor.run { BruSourceStore() }
        check("round-trip: disabled state survives a relaunch",
              await MainActor.run { relaunched2.sources }.first { $0.id == sourceID }?.isEnabled == false)
        server.stop()
    } catch {
        check("round-trip loopback server starts", false)
    }
    cleanTree()
}

// MARK: - (c) Nested tolerance for tweaks + library files

if !diskUsable {
    print("SKIP tweaks/library tolerance: Documents tree already exists (real data present); not touching it")
} else {
    // tweaks.json: good, non-object, good. Only the non-object
    // element drops; the file is never rewritten.
    let goodTweakJSON = """
    {"id":"tw-1","name":"T1","bundleID":"com.x.t1","version":"1.0","downloadURL":null,"iconURL":null,"description":"","tweakType":"dylib","category":"","sourceID":"","sourceName":"","localFileName":null,"size":null,"isEnabled":true}
    """
    let goodTweak2JSON = """
    {"id":"tw-2","name":"T2","bundleID":"com.x.t2","version":"1.0","downloadURL":null,"iconURL":null,"description":"","tweakType":"deb","category":"","sourceID":"","sourceName":"","localFileName":null,"size":null,"isEnabled":true}
    """
    try? fm.createDirectory(at: BruPaths.tweaksURL, withIntermediateDirectories: true)
    try! "[\(goodTweakJSON),\"junk\",\(goodTweak2JSON)]".data(using: .utf8)!.write(to: tweaksFile, options: .atomic)
    let tweakBytesBefore = try! Data(contentsOf: tweaksFile)
    let tweakStore = await MainActor.run { BruTweakStore() }
    let loadedTweaks = await MainActor.run { tweakStore.tweaks }
    check("tweaks: good tweaks kept around a non-object element",
          loadedTweaks.count == 2 && loadedTweaks.contains { $0.id == "tw-1" } && loadedTweaks.contains { $0.id == "tw-2" })
    check("tweaks: lastLoadDropped counts the skipped element",
          await MainActor.run { tweakStore.lastLoadDropped } == 1)
    check("tweaks: file bytes unchanged after load",
          (try? Data(contentsOf: tweaksFile)) == tweakBytesBefore)
    check("tweaks: diskTweaksCount matches the file",
          await MainActor.run { tweakStore.diskTweaksCount() } == 2)
    cleanTree()

    // library.json: good, non-object, good-with-ISO-dateAdded and
    // no selectedTweakIDs (both previously fatal for the record).
    let goodLibJSON = """
    {"id":"lib-1","name":"App One","bundleID":"com.x.app1","version":"1.0","fileName":"one.ipa","isSigned":false,"expiryDate":null,"iconFileName":null,"dateAdded":1000000,"sourceName":"","selectedTweakIDs":[],"signingOptions":null}
    """
    let isoLibJSON = """
    {"id":"lib-2","name":"App Two","bundleID":"com.x.app2","version":"1.0","fileName":"two.ipa","isSigned":false,"expiryDate":"2025-01-01T00:00:00Z","iconFileName":null,"dateAdded":"2024-05-01T12:00:00Z","sourceName":""}
    """
    try? fm.createDirectory(at: BruPaths.appsURL, withIntermediateDirectories: true)
    try! "[\(goodLibJSON),42,\(isoLibJSON)]".data(using: .utf8)!.write(to: libraryFile, options: .atomic)
    let libBytesBefore = try! Data(contentsOf: libraryFile)
    let libStore = await MainActor.run { BruLibraryStore() }
    let loadedLib = await MainActor.run { libStore.apps }
    check("library: good apps kept around a non-object element",
          loadedLib.count == 2 && loadedLib.contains { $0.id == "lib-1" } && loadedLib.contains { $0.id == "lib-2" })
    check("library: ISO dateAdded parsed, missing selectedTweakIDs defaulted",
          loadedLib.first { $0.id == "lib-2" }?.dateAdded.timeIntervalSince1970 == 1714564800
            && loadedLib.first { $0.id == "lib-2" }?.selectedTweakIDs.isEmpty == true)
    check("library: ISO expiryDate parsed",
          loadedLib.first { $0.id == "lib-2" }?.expiryDate?.timeIntervalSince1970 == 1735689600)
    check("library: lastLoadDropped counts the skipped element",
          await MainActor.run { libStore.lastLoadDropped } == 1)
    check("library: file bytes unchanged after load",
          (try? Data(contentsOf: libraryFile)) == libBytesBefore)
    check("library: diskLibraryCount matches the file",
          await MainActor.run { libStore.diskLibraryCount() } == 2)
    cleanTree()
}

// MARK: - (e) diskSources() matches on-disk content (fresh re-read)

if !diskUsable {
    print("SKIP diskSources: Documents tree already exists (real data present); not touching it")
} else {
    let first = makeSource(id: "d-1", name: "Disk One", identifier: "test.d1",
                           urlString: "https://example.com/d1.json", isEnabled: true)
    let second = makeSource(id: "d-2", name: "Disk Two", identifier: "test.d2",
                            urlString: "https://example.com/d2.json", isEnabled: false)
    try? fm.createDirectory(at: BruPaths.sourcesURL, withIntermediateDirectories: true)
    try! JSONEncoder().encode([first, second]).write(to: sourcesFile, options: .atomic)
    let store = await MainActor.run { BruSourceStore() }
    let onDisk = await MainActor.run { store.diskSources() }
    check("diskSources: matches the file (2 rows)",
          onDisk.count == 2)
    check("diskSources: carries id + name + enabled flag",
          onDisk.first { $0.id == "d-2" }?.name == "Disk Two"
            && onDisk.first { $0.id == "d-2" }?.isEnabled == false)
    check("diskSources: carries the URL too",
          onDisk.first { $0.id == "d-1" }?.urlString == "https://example.com/d1.json")
    // A third source written straight to the file (bypassing the
    // store) shows in diskSources() but NOT in the in-memory list:
    // the re-read is fresh, not the cached list.
    let third = makeSource(id: "d-3", name: "Disk Three", identifier: "test.d3",
                           urlString: "https://example.com/d3.json", isEnabled: true)
    try! JSONEncoder().encode([first, second, third]).write(to: sourcesFile, options: .atomic)
    check("diskSources: sees a row added behind the store's back",
          await MainActor.run { store.diskSources() }.count == 3)
    check("diskSources: in-memory list does not see it",
          await MainActor.run { store.sources }.count == 2)
    // And the diagnostic read does not move the load state.
    check("diskSources: does not change lastLoadDropped",
          await MainActor.run { store.lastLoadDropped } == 0)
    cleanTree()
}

// MARK: - (f) Published Diagnostics state

if !diskUsable {
    print("SKIP diagnostics state: Documents tree already exists (real data present); not touching it")
} else {
    // Clean start: no file, no drops, no save yet.
    let store = await MainActor.run { BruSourceStore() }
    check("diag: fresh store has no load drops",
          await MainActor.run { store.lastLoadDropped } == 0)
    check("diag: fresh store has no drop detail",
          await MainActor.run { store.lastLoadDropDetail } == nil)
    check("diag: fresh store has no save recorded yet",
          await MainActor.run { store.lastSaveAt } == nil)
    check("diag: fresh store has no save error",
          await MainActor.run { store.lastSaveError } == nil)
    // A successful save records the time and clears any error.
    let source = makeSource(id: "diag-1", name: "Diag Repo", identifier: "test.diag",
                            urlString: "https://example.com/diag.json", isEnabled: true)
    await MainActor.run { store.addSource(from: source) }
    let savedAt = await MainActor.run { store.lastSaveAt }
    check("diag: save records lastSaveAt",
          savedAt != nil && Date().timeIntervalSince(savedAt!) < 60)
    check("diag: save clears lastSaveError",
          await MainActor.run { store.lastSaveError } == nil)
    check("diag: diskSources sees the saved source",
          await MainActor.run { store.diskSources() }.count == 1)
    // A dropped record on the next load is reported, not hidden.
    let junkFile = "[\"not-a-record\"]"
    try! junkFile.data(using: .utf8)!.write(to: sourcesFile, options: .atomic)
    let reloaded = await MainActor.run { BruSourceStore() }
    check("diag: non-object record drops at load",
          await MainActor.run { reloaded.sources }.isEmpty)
    check("diag: lastLoadDropped reports the dropped record",
          await MainActor.run { reloaded.lastLoadDropped } == 1)
    let reloadedDetail = await MainActor.run { reloaded.lastLoadDropDetail ?? "" }
    check("diag: lastLoadDropDetail names the dropped record",
          reloadedDetail.contains("record[0]"))
    check("diag: dropped record stays on disk (file not purged)",
          (try? Data(contentsOf: sourcesFile))?.count == junkFile.utf8.count)
    cleanTree()
}

// MARK: - Summary

print("BruStoresV111HostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

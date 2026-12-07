// BruStoresV109HostTest.swift
//
// BrewStore v1.0.9 host test — the four reported bugs, each with a
// reproduced cause (see BUILD-NOTES.md v1.0.9):
//   (1) Add Source button text not centered — NOT host-testable
//       (SwiftUI layout); verified visually on device instead.
//   (2) Sources not saving — three reproduced persistence holes:
//       (a) addSource only persisted AFTER the network fetch landed,
//           so killing the app mid-fetch lost the source;
//       (b) refreshSource's stale-copy write-back reverted a toggle
//           made during the fetch;
//       (c) load() decoded the whole file as one array, so one
//           malformed record wiped every source / library app.
//   (3) Source toggle not toggling in one click — (b) above is the
//       reproduced cause (host test); the List-row first-tap swallow
//       is fixed by .buttonStyle(.borderless) and verified on device.
//   (4) Import/Get needs a restart — reconcile published a merge
//       computed from a pre-scan snapshot, clobbering records
//       appended mid-scan; the next reconcile re-added them as
//       orphans (hence "appears after a restart").
//
// Compiles the REAL BrewStores.swift (with the test-only Combine
// module + BruStoresStubs.swift, as in BruStoresHostTest.swift)
// plus the real BrewModels, BrewSigningModels, BrewSigningOptions,
// BrewDownloader, BrewSourceParser, BrewAPTParser, BrewURLCodes,
// ZipArchive and ZipInflate, and the test-only LoopbackTestServer
// helper. The import-vs-reconcile section needs one small .ipa
// fixture: the runner generates it with make-small-ipa.py into
// $WORK/fixtures109 and passes the dir via BRU_FIXTURES.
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

/// Small BrewStore-format repo JSON served by the loopback server.
func repoJSON(name: String, identifier: String, appBundleID: String, base: URL) -> String {
    """
    {
      "bruStoreVersion": 1,
      "name": "\(name)",
      "identifier": "\(identifier)",
      "apps": [
        {
          "name": "\(name) App",
          "bundleID": "\(appBundleID)",
          "developerName": "Test Dev",
          "version": "1.0",
          "downloadURL": "\(base.absoluteString)/\(appBundleID).ipa"
        }
      ]
    }
    """
}

/// Read sources.json straight off disk (bypassing the store), the
/// way a relaunch would see it.
func sourcesOnDisk() -> [BruSource] {
    (try? Data(contentsOf: sourcesFile))
        .flatMap { try? JSONDecoder().decode([BruSource].self, from: $0) } ?? []
}

// MARK: - (4) Merge: protected records survive a stale scan (pure)

do {
    let fresh = makeLibraryApp(id: "new-1", name: "Just Imported", bundleID: "com.test.new", fileName: "new.ipa")
    let kept = makeLibraryApp(id: "old-1", name: "Old", bundleID: "com.test.old", fileName: "old.ipa")
    // The scan ran BEFORE the import landed: present has only old.ipa.
    let present: Set<String> = ["old.ipa"]
    // OLD semantics (no protected set — the v1.0.8 call shape):
    // the just-imported record is dropped. This is the bug.
    let oldMerged = BruLibraryReconcile.merge(
        existing: [kept, fresh], signed: [], orphans: [],
        presentFileNames: present)
    check("OLD merge drops a record whose file the stale scan missed (the v1.0.8 bug)",
          !oldMerged.contains { $0.id == "new-1" })
    // NEW semantics: the caller protects records added since the
    // scan started — the record survives the same stale scan.
    let newMerged = BruLibraryReconcile.merge(
        existing: [kept, fresh], signed: [], orphans: [],
        presentFileNames: present, protectedFileNames: ["new.ipa"])
    check("NEW merge keeps a protected record despite the stale scan",
          newMerged.contains { $0.id == "new-1" })
    check("NEW merge keeps the protected record's id (not a re-added orphan)",
          newMerged.first { $0.id == "new-1" }?.bundleID == "com.test.new")
    check("NEW merge still keeps the old record",
          newMerged.contains { $0.id == "old-1" })
    // Genuinely deleted files still disappear: not in the scan, not
    // on disk, not protected.
    let gone = makeLibraryApp(id: "gone-1", name: "Deleted", bundleID: "com.test.gone", fileName: "gone.ipa")
    let pruned = BruLibraryReconcile.merge(
        existing: [kept, gone], signed: [], orphans: [],
        presentFileNames: present, protectedFileNames: [])
    check("merge still drops a genuinely deleted file",
          !pruned.contains { $0.id == "gone-1" })
    check("merge keeps the surviving record when pruning",
          pruned.contains { $0.id == "old-1" })
}

// MARK: - (2a) Add is durable BEFORE the fetch lands (disk + slow loopback)

if !diskUsable {
    print("SKIP add durability: Documents tree already exists (real data present); not touching it")
} else {
    let server = LoopbackTestServer()
    server.setHandler(path: "/slow-repo.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data(repoJSON(name: "Slow Repo", identifier: "test.slow",
                                appBundleID: "com.test.slowapp", base: server.baseURL).utf8),
            delay: 2.0)
    }
    do {
        try server.start()
        let repoURL = server.baseURL.appendingPathComponent("slow-repo.json").absoluteString
        let store = await MainActor.run { BruSourceStore() }
        // Start the add; the fetch takes ~2 s (server delay).
        async let add = store.addSource(urlString: repoURL)
        // Half a second in the fetch is still running — but the
        // record must ALREADY be on disk (v1.0.8 saved only after
        // the fetch, so a kill here lost the source entirely).
        try? await Task.sleep(nanoseconds: 500_000_000)
        let midFlight = sourcesOnDisk()
        check("add is on disk before the fetch completes",
              midFlight.contains { $0.urlString == repoURL })
        check("mid-flight record is the placeholder (no apps yet)",
              midFlight.first { $0.urlString == repoURL }?.apps.isEmpty == true)
        await add
        let afterAdd = await MainActor.run { store.sources }
        check("add completes with the parsed app",
              afterAdd.first { $0.urlString == repoURL }?.apps.map { $0.bundleID } == ["com.test.slowapp"])
        check("completed add is on disk with the app",
              sourcesOnDisk().first { $0.urlString == repoURL }?.apps.count == 1)
        // A fresh store instance (relaunch) loads it.
        let relaunched = await MainActor.run { BruSourceStore() }
        let reloaded = await MainActor.run { relaunched.sources }
        check("relaunch loads the added source",
              reloaded.contains { $0.urlString == repoURL })
        check("relaunch loads the added source's app",
              reloaded.first { $0.urlString == repoURL }?.apps.count == 1)
        server.stop()
    } catch {
        check("slow loopback server starts", false)
    }
    cleanTree()
}

// MARK: - (2b/3) Toggle survives a landing refresh (disk + slow loopback)

if !diskUsable {
    print("SKIP toggle-during-refresh: Documents tree already exists (real data present); not touching it")
} else {
    let server = LoopbackTestServer()
    server.setHandler(path: "/toggle-repo.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data(repoJSON(name: "Toggle Repo", identifier: "test.toggle",
                                appBundleID: "com.test.toggleapp", base: server.baseURL).utf8),
            delay: 2.0)
    }
    do {
        try server.start()
        let repoURL = server.baseURL.appendingPathComponent("toggle-repo.json").absoluteString
        let store = await MainActor.run { BruSourceStore() }
        await store.addSource(urlString: repoURL)
        let before = await MainActor.run { store.source(id: store.sources.first?.id ?? "")?.isEnabled }
        check("toggle test source starts enabled", before == true)
        let sourceID = await MainActor.run { store.sources.first?.id ?? "" }
        // Start a refresh (2 s server delay), toggle OFF mid-flight,
        // then let the fetch land. The old write-back overwrote the
        // tap with the pre-fetch copy (isEnabled back to true).
        async let refresh = store.refreshSource(id: sourceID)
        try? await Task.sleep(nanoseconds: 700_000_000)
        await MainActor.run { store.setEnabled(id: sourceID, isEnabled: false) }
        let midToggle = await MainActor.run { store.source(id: sourceID)?.isEnabled }
        check("toggle applies while the refresh is in flight", midToggle == false)
        await refresh
        let afterRefresh = await MainActor.run { store.source(id: sourceID)?.isEnabled }
        check("toggle survives the landing refresh", afterRefresh == false)
        check("toggle survives on disk after the refresh",
              sourcesOnDisk().first { $0.id == sourceID }?.isEnabled == false)
        // And back on: a second refresh must not revert that either.
        async let refresh2 = store.refreshSource(id: sourceID)
        try? await Task.sleep(nanoseconds: 700_000_000)
        await MainActor.run { store.setEnabled(id: sourceID, isEnabled: true) }
        await refresh2
        check("toggle back on survives a second landing refresh",
              await MainActor.run { store.source(id: sourceID)?.isEnabled } == true)
        server.stop()
    } catch {
        check("toggle loopback server starts", false)
    }
    cleanTree()
}

// MARK: - (2c) Source round-trip: add -> kill -> reopen (disk + fast loopback)

if !diskUsable {
    print("SKIP source round-trip: Documents tree already exists (real data present); not touching it")
} else {
    let server = LoopbackTestServer()
    server.setHandler(path: "/roundtrip-repo.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data(repoJSON(name: "Roundtrip Repo", identifier: "test.roundtrip",
                                appBundleID: "com.test.roundtripapp", base: server.baseURL).utf8))
    }
    do {
        try server.start()
        let repoURL = server.baseURL.appendingPathComponent("roundtrip-repo.json").absoluteString
        let store = await MainActor.run { BruSourceStore() }
        await store.addSource(urlString: repoURL)
        let sourceID = await MainActor.run { store.sources.first?.id ?? "" }
        // Kill + reopen: a fresh store instance reads sources.json.
        let relaunched = await MainActor.run { BruSourceStore() }
        check("round-trip: source survives a relaunch",
              await MainActor.run { relaunched.sources }.contains { $0.id == sourceID })
        check("round-trip: source keeps its app after relaunch",
              await MainActor.run { relaunched.sources }.first { $0.id == sourceID }?.apps.count == 1)
        check("round-trip: source keeps isEnabled=true after relaunch",
              await MainActor.run { relaunched.sources }.first { $0.id == sourceID }?.isEnabled == true)
        // Toggle off, relaunch again — the disabled state must stick.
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

// MARK: - (2c) One bad record no longer wipes the file (disk)
//
// v1.0.11: the records below are no longer "bad" at all —
// BruApp / BruTweak / BruSource decode tolerantly now (a bad
// tweak URL degrades to nil, a missing isEnabled defaults true),
// so all three sources load. What still drops a record is a
// record that is not an object (covered in
// BruStoresV111HostTest). And load() NEVER rewrites the file
// any more: the bytes on disk must be identical after the load.
// (v1.0.9 asserted the opposite here — the load re-saved the
// kept list, purging the bad records. That purge is the bug
// that rewrote Devon's sources.json to `[]`.)

if !diskUsable {
    print("SKIP corrupted-record tolerance: Documents tree already exists (real data present); not touching it")
} else {
    // sources.json: 1 good source, 1 source whose tweak has an
    // invalid URL string (probe case B), 1 source missing
    // isEnabled (probe case D). The old whole-array decode failed
    // all three and load() fell back to zero sources.
    let goodJSON = """
    {"id":"good-1","name":"Good","identifier":"good","urlString":"https://example.com/good.json","iconURL":null,"subtitle":"","format":"BrewStore","isEnabled":true,"apps":[],"tweaks":[],"lastRefresh":null,"errorMessage":null}
    """
    let badURLJSON = """
    {"id":"bad-url","name":"BadURL","identifier":"bad","urlString":"https://example.com/bad.json","iconURL":null,"subtitle":"","format":"BrewStore","isEnabled":true,"apps":[],"tweaks":[{"id":"t1","name":"T","bundleID":"com.x.t","version":"1.0","downloadURL":"ht tp://bad url/x.deb","iconURL":null,"description":"","tweakType":"dylib","category":"","sourceID":"","sourceName":"","localFileName":null,"size":null,"isEnabled":true}],"lastRefresh":null,"errorMessage":null}
    """
    let missingFlagJSON = """
    {"id":"no-flag","name":"NoFlag","identifier":"bad","urlString":"https://example.com/noflag.json","iconURL":null,"subtitle":"","format":"BrewStore","apps":[],"tweaks":[],"lastRefresh":null,"errorMessage":null}
    """
    try? fm.createDirectory(at: BruPaths.sourcesURL, withIntermediateDirectories: true)
    try! "[\(goodJSON),\(badURLJSON),\(missingFlagJSON)]".data(using: .utf8)!.write(to: sourcesFile, options: .atomic)
    let bytesBefore = try! Data(contentsOf: sourcesFile)
    SigningLog.shared.clear()
    let store = await MainActor.run { BruSourceStore() }
    let loaded = await MainActor.run { store.sources }
    check("corrupt load: good source survives", loaded.contains { $0.id == "good-1" })
    check("corrupt load: bad-URL source survives (tweak URL degrades to nil)",
          loaded.first { $0.id == "bad-url" }?.tweaks.first?.downloadURL == nil)
    check("corrupt load: missing-isEnabled source survives (defaults true)",
          loaded.first { $0.id == "no-flag" }?.isEnabled == true)
    check("corrupt load: all three records load", loaded.count == 3)
    check("corrupt load: nothing dropped at record level",
          await MainActor.run { store.lastLoadDropped } == 0)
    check("corrupt load: field drop is reported in the detail",
          (await MainActor.run { store.lastLoadDropDetail } ?? "").contains("downloadURL"))
    // The load does NOT rewrite the file any more (v1.0.11) —
    // a second relaunch sees the same three records.
    check("corrupt load: file bytes unchanged after load",
          (try? Data(contentsOf: sourcesFile)) == bytesBefore)
    let relaunched = await MainActor.run { BruSourceStore() }
    check("corrupt load: relaunch still loads all three records",
          await MainActor.run { relaunched.sources }.count == 3)
    cleanTree()

    // Same hole in library.json: 1 good app + 1 record missing
    // selectedTweakIDs (probe case G) — the good app must survive,
    // and under v1.0.11 so does the record missing the key.
    let goodLibJSON = """
    {"id":"lib-good","name":"App","bundleID":"com.x.app","version":"1.0","fileName":"good.ipa","isSigned":false,"expiryDate":null,"iconFileName":null,"dateAdded":1000000,"sourceName":"","selectedTweakIDs":[],"signingOptions":null}
    """
    let badLibJSON = """
    {"id":"lib-bad","name":"App2","bundleID":"com.x.app2","version":"1.0","fileName":"bad.ipa","isSigned":false,"expiryDate":null,"iconFileName":null,"dateAdded":1000000,"sourceName":""}
    """
    try? fm.createDirectory(at: BruPaths.appsURL, withIntermediateDirectories: true)
    try! "[\(goodLibJSON),\(badLibJSON)]".data(using: .utf8)!.write(to: libraryFile, options: .atomic)
    let libBytesBefore = try! Data(contentsOf: libraryFile)
    SigningLog.shared.clear()
    let libStore = await MainActor.run { BruLibraryStore() }
    let libLoaded = await MainActor.run { libStore.apps }
    check("corrupt library load: good app survives", libLoaded.contains { $0.id == "lib-good" })
    check("corrupt library load: record missing selectedTweakIDs survives (defaults empty)",
          libLoaded.first { $0.id == "lib-bad" }?.selectedTweakIDs.isEmpty == true)
    check("corrupt library load: file bytes unchanged after load",
          (try? Data(contentsOf: libraryFile)) == libBytesBefore)
    cleanTree()
}

// MARK: - (4) Import survives a concurrent reconcile (disk + fixture IPA)

if !diskUsable {
    print("SKIP import-vs-reconcile race: Documents tree already exists (real data present); not touching it")
} else if let fixtures = ProcessInfo.processInfo.environment["BRU_FIXTURES"] {
    let fixtureIPA = URL(fileURLWithPath: fixtures).appendingPathComponent("race.ipa")
    if fm.fileExists(atPath: fixtureIPA.path) {
        let lib = await MainActor.run { BruLibraryStore() }
        // Seed Signed/ with 150 orphan copies of the fixture so the
        // reconcile scan (one BruIpaInfo.read per orphan) is still
        // running when the import below lands — the v1.0.8 window.
        try? fm.createDirectory(at: BruPaths.signedURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: BruPaths.downloadsURL, withIntermediateDirectories: true)
        for n in 0..<150 {
            try? fm.copyItem(at: fixtureIPA,
                             to: BruPaths.signedURL.appendingPathComponent("orphan-\(n).ipa"))
        }
        var survived = 0
        for _ in 0..<3 {
            let dest = BruPaths.downloadsURL.appendingPathComponent("race-\(UUID().uuidString).ipa")
            try? fm.copyItem(at: fixtureIPA, to: dest)
            async let recon = lib.reconcile(signedApps: [])
            // The import starts the moment the scan starts; the
            // scan is busy reading 150 orphans, so the append lands
            // mid-scan — exactly the v1.0.8 clobber window.
            do {
                let imported = try await lib.importIPA(fileURL: dest, sourceName: "Race")
                await recon
                // NOTE (v1.0.9): do NOT "clean up" this line into a
                // `let found = await ...` binding — swiftc 6.4.1
                // segfaults in IRGen (@async_Main) on that form
                // here (async let + do/catch + for loop, top-level).
                // The trailing-closure-in-if form compiles fine.
                if await MainActor.run { lib.app(id: imported.id) } != nil { survived += 1 }
            } catch {
                check("race import succeeds", false)
                await recon
            }
        }
        check("import survives a concurrent reconcile (3/3 runs)", survived == 3)
        cleanTree()
    } else {
        print("SKIP import-vs-reconcile race: race.ipa fixture missing at \(fixtureIPA.path)")
    }
} else {
    print("SKIP import-vs-reconcile race: BRU_FIXTURES not set")
}

// MARK: - Summary

print("BruStoresV109HostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

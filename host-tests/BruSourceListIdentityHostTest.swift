// BruSourceListIdentityHostTest.swift
//
// BrewStore v1.3.1 build 28 host test — the "apps disappear from
// the sources list, then reappear after scrolling down farther"
// bug (Devon, 2026-12-07 16:32 CST).
//
// ROOT CAUSE (from the code, not a guess): `BruApp.id` is
// `bundleID@version`, and nothing deduped it. A source document
// that lists the same app twice — common in large repos — and
// two enabled sources listing the same app both handed the
// views two rows with ONE id. SwiftUI List / LazyVStack drop
// duplicate-id rows: Today (LazyVStack) loses rows until a
// scroll re-materialises the cells, and the source detail List
// does the same. The codebase already knew this failure mode
// (TodayView's screenshot comment: "duplicate ForEach ids drop
// the second cell") — it just wasn't guarded for apps.
//
// THE FIX (v1.3.1 build 28, three seams, one helper):
//   - `BruSourceParser.dedupedApps` (first occurrence per id
//     wins, order preserved) applied once in `parse()` — every
//     format path, so a source's stored apps are unique;
//   - `BruSourceStore.allApps` dedupes across sources — Today
//     never sees a duplicate id even when two sources list the
//     same app;
//   - `BruSourceStore.load()` dedupes in memory only, so a
//     file saved before this fix is cleaned on launch without
//     load() ever rewriting the file (v1.0.11 rule kept).
//
// Compiles the REAL BrewStores.swift (with the test-only Combine
// module + BruStoresStubs.swift, as in BruStoresV105HostTest)
// plus the real BrewModels, BrewSigningModels, BrewSigningOptions,
// BrewDownloader, BrewSourceParser, BrewAPTParser, BrewURLCodes,
// BrewSelfUpdate, ZipArchive and ZipInflate. No internet.
//
// Run (from host-tests/):
//   ./run-host-tests.sh
//
// NOTE on disk side effects: same rule as BruStoresV105HostTest —
// BruSourceStore.init creates Documents/BrewStore/ (BruPaths).
// The disk sections run ONLY when neither Documents/BrewStore/
// nor the legacy Documents/BruStore/ exists yet and delete the
// whole tree they create afterwards. When either already exists
// the disk sections are skipped, never failed.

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

func data(_ json: String) -> Data { Data(json.utf8) }

let fm = FileManager.default
let root = BruPaths.rootURL
let legacyRoot = BruPaths.documentsURL.appendingPathComponent("BruStore", isDirectory: true)
let sourcesFile = BruPaths.sourcesURL.appendingPathComponent("sources.json")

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

func makeApp(name: String, bundleID: String, version: String = "1.0",
             downloadURL: String? = nil) -> BruApp {
    BruApp(name: name, bundleID: bundleID, version: version,
           downloadURL: downloadURL.flatMap { URL(string: $0) })
}

/// True when every element's id is unique — the invariant the
/// views need (a ForEach over these rows never drops one).
func idsUnique(_ apps: [BruApp]) -> Bool {
    Set(apps.map { $0.id }).count == apps.count
}

// MARK: - §1. dedupedApps helper (pure, no disk)

do {
    let dup = [
        makeApp(name: "First", bundleID: "com.test.dup", version: "1.0",
                downloadURL: "https://example.com/first.ipa"),
        makeApp(name: "Second", bundleID: "com.test.dup", version: "1.0",
                downloadURL: "https://example.com/second.ipa"),
        makeApp(name: "Other", bundleID: "com.test.other", version: "1.0"),
        makeApp(name: "Newer", bundleID: "com.test.dup", version: "2.0"),
    ]
    let out = BruSourceParser.dedupedApps(dup)
    check("§1 duplicate bundleID@version collapses to one", out.count == 3)
    check("§1 first occurrence wins (name)", out[0].name == "First")
    check("§1 first occurrence wins (downloadURL)",
          out[0].downloadURL?.absoluteString == "https://example.com/first.ipa")
    check("§1 order preserved after the duplicate",
          out.map { $0.name } == ["First", "Other", "Newer"])
    check("§1 distinct version of the same bundleID survives",
          out.contains { $0.bundleID == "com.test.dup" && $0.version == "2.0" })
    check("§1 result ids are unique", idsUnique(out))

    // Apps with no bundleID at all share the id "@<version>" —
    // the same collapse must apply to them.
    let noBundle = [
        makeApp(name: "Nameless A", bundleID: "", version: "1.0"),
        makeApp(name: "Nameless B", bundleID: "", version: "1.0"),
        makeApp(name: "Nameless C", bundleID: "", version: "2.0"),
    ]
    let noBundleOut = BruSourceParser.dedupedApps(noBundle)
    check("§1 empty-bundleID duplicates collapse", noBundleOut.count == 2)
    check("§1 empty-bundleID first wins", noBundleOut[0].name == "Nameless A")
    check("§1 empty-bundleID result ids unique", idsUnique(noBundleOut))

    check("§1 empty input stays empty", BruSourceParser.dedupedApps([]).isEmpty)
    check("§1 already-unique input untouched",
          BruSourceParser.dedupedApps([makeApp(name: "A", bundleID: "com.test.a"),
                                       makeApp(name: "B", bundleID: "com.test.b")]).count == 2)
}

// MARK: - §2. Parser end-to-end (real BruSourceParser)

do {
    // Native BrewStore source listing the same app twice.
    let nativeJSON = """
    {
      "bruStoreVersion": 1,
      "name": "Dup Repo",
      "identifier": "com.test.duprepo",
      "apps": [
        {"name": "Dup App", "bundleID": "com.test.dupapp", "version": "1.0",
         "downloadURL": "https://example.com/dup-1.0.ipa"},
        {"name": "Dup App (again)", "bundleID": "com.test.dupapp", "version": "1.0",
         "downloadURL": "https://example.com/dup-1.0-second.ipa"},
        {"name": "Solo App", "bundleID": "com.test.solo", "version": "3.2",
         "downloadURL": "https://example.com/solo.ipa"}
      ]
    }
    """
    let native = BruSourceParser.parse(data: data(nativeJSON), sourceURL: nil,
                                       sourceID: "dup", sourceName: "Dup Repo")
    check("§2 native parse keeps 2 of 3 entries", native.apps.count == 2)
    check("§2 native parse first wins",
          native.apps.first { $0.bundleID == "com.test.dupapp" }?.name == "Dup App")
    check("§2 native parsed apps have unique ids", idsUnique(native.apps))

    // AltStore-family source with the same duplication.
    let altJSON = """
    {
      "name": "Alt Dup Repo",
      "identifier": "com.test.altdup",
      "apps": [
        {"name": "Alt Dup", "bundleIdentifier": "com.test.altdup", "version": "2.0",
         "downloadURL": "https://example.com/alt.ipa"},
        {"name": "Alt Dup copy", "bundleIdentifier": "com.test.altdup", "version": "2.0",
         "downloadURL": "https://example.com/alt-copy.ipa"}
      ]
    }
    """
    let alt = BruSourceParser.parse(data: data(altJSON), sourceURL: nil,
                                    sourceID: "altdup", sourceName: "Alt Dup Repo")
    check("§2 AltStore parse collapses the duplicate", alt.apps.count == 1)
    check("§2 AltStore parsed apps have unique ids", idsUnique(alt.apps))

    // ESign top-level array form with the same duplication.
    let esignJSON = """
    [
      {"name": "Flat Dup", "bundleIdentifier": "com.test.flat", "version": "1.0",
       "downloadURL": "https://example.com/flat.ipa"},
      {"name": "Flat Dup copy", "bundleIdentifier": "com.test.flat", "version": "1.0",
       "downloadURL": "https://example.com/flat-copy.ipa"}
    ]
    """
    let esign = BruSourceParser.parse(data: data(esignJSON), sourceURL: nil,
                                      sourceID: "esign", sourceName: "ESign")
    check("§2 ESign array parse collapses the duplicate", esign.apps.count == 1)
    check("§2 ESign parsed apps have unique ids", idsUnique(esign.apps))
}

// MARK: - §3. allApps across sources (disk-gated, real BruSourceStore)

if !diskUsable {
    print("SKIP allApps dedupe: Documents tree already exists (real data present); not touching it")
} else {
    let store = await MainActor.run { BruSourceStore() }
    // Two enabled sources list the SAME app (same bundleID +
    // version) — the classic multi-repo overlap — and one of
    // them also lists it twice in its own array.
    let shared = makeApp(name: "Shared App", bundleID: "com.test.shared", version: "1.0")
    let sourceA = makeSource(id: "id-a", name: "A", identifier: "test.a",
                             urlString: "https://example.com/a.json", isEnabled: true,
                             apps: [shared,
                                    makeApp(name: "Shared App again", bundleID: "com.test.shared",
                                            version: "1.0"),
                                    makeApp(name: "A Only", bundleID: "com.test.aonly")])
    let sourceB = makeSource(id: "id-b", name: "B", identifier: "test.b",
                             urlString: "https://example.com/b.json", isEnabled: true,
                             apps: [makeApp(name: "Shared App (repo B)", bundleID: "com.test.shared",
                                            version: "1.0"),
                                    makeApp(name: "B Only", bundleID: "com.test.bonly")])
    let sourceC = makeSource(id: "id-c", name: "C", identifier: "test.c",
                             urlString: "https://example.com/c.json", isEnabled: false,
                             apps: [makeApp(name: "Shared App (disabled)", bundleID: "com.test.shared",
                                            version: "1.0")])
    await MainActor.run {
        store.addSource(from: sourceA)
        store.addSource(from: sourceB)
        store.addSource(from: sourceC)
    }
    let today = await MainActor.run { store.allApps }
    check("§3 allApps collapses cross-source duplicates", today.count == 3)
    check("§3 allApps ids are unique", idsUnique(today))
    check("§3 allApps keeps the first source's copy",
          today.first { $0.bundleID == "com.test.shared" }?.name == "Shared App")
    check("§3 allApps still has each distinct app",
          Set(today.map { $0.bundleID }) == Set(["com.test.shared", "com.test.aonly", "com.test.bonly"]))
    check("§3 disabled source's apps still excluded",
          !today.contains { $0.name.contains("disabled") })
    cleanTree()
}

// MARK: - §4. load() dedupes a stale file, in memory only (disk-gated)

if !diskUsable {
    print("SKIP load dedupe: Documents tree already exists (real data present); not touching it")
} else {
    // A sources.json saved BEFORE this fix, holding a source
    // whose apps array has the same app twice.
    let stale = makeSource(id: "stale-1", name: "Stale", identifier: "test.stale",
                           urlString: "https://example.com/stale.json", isEnabled: true,
                           apps: [makeApp(name: "Stale Dup", bundleID: "com.test.staledup",
                                          version: "1.0"),
                                  makeApp(name: "Stale Dup copy", bundleID: "com.test.staledup",
                                          version: "1.0")])
    let fixtureData = try! JSONEncoder().encode([stale])
    try? fm.createDirectory(at: BruPaths.sourcesURL, withIntermediateDirectories: true)
    try! fixtureData.write(to: sourcesFile, options: .atomic)

    let store = await MainActor.run { BruSourceStore() }
    let loaded = await MainActor.run { store.sources }
    check("§4 stale file loads one source", loaded.count == 1)
    let firstApps = await MainActor.run(resultType: [BruApp]?.self) { store.sources.first?.apps }
    if let apps = firstApps {
        check("§4 loaded source's apps deduped in memory", apps.count == 1)
        check("§4 loaded apps have unique ids", idsUnique(apps))
    } else {
        check("§4 loaded source readable", false)
    }
    // load() never rewrites the file (v1.0.11): the on-disk
    // duplicate is still there, only memory is clean.
    let onDiskData = try? Data(contentsOf: sourcesFile)
    check("§4 sources.json on disk is left untouched by load",
          onDiskData == fixtureData)
    cleanTree()
}

// MARK: - §5. Source proof — the views render the deduped arrays

do {
    let fm2 = FileManager.default
    let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
    let candidateRoots = [envRoot, "../", ".", "../../brustore"]
        .compactMap { $0 }
        .map { ($0 as NSString).expandingTildeInPath }
    var sourcesDir: String?
    for root in candidateRoots {
        let dir = (root as NSString).appendingPathComponent("Sources/BrewStore")
        if fm2.fileExists(atPath: (dir as NSString).appendingPathComponent("Views/TodayView.swift")) {
            sourcesDir = dir
            break
        }
    }
    check("§5 Sources/BrewStore found", sourcesDir != nil)
    if let sourcesDir {
        func read(_ relative: String) -> String? {
            let path = (sourcesDir as NSString).appendingPathComponent(relative)
            return try? String(contentsOfFile: path, encoding: .utf8)
        }
        if let today = read("Views/TodayView.swift") {
            // Today renders the aggregated list in a LazyVStack —
            // the scroll context where duplicate ids drop rows —
            // with the plain ForEach form (identity = BruApp.id,
            // which the store now guarantees unique). No custom
            // id: key may reintroduce a colliding identity.
            check("§5 Today renders in a LazyVStack", today.contains("LazyVStack"))
            // v1.3.2 build 36: Today reads the store's cached
            // catalogue once per render and passes the lists
            // down (featuredSection(apps:) / appList(apps:)), so
            // both app ForEaches are the plain ForEach(apps)
            // form over the deduped catalogue apps.
            check("§5 Today ForEach uses the plain form",
                  today.contains("ForEach(apps)"))
            check("§5 Today featured ForEach uses the plain form",
                  today.contains("featuredSection(apps:") && today.contains("appList(apps:"))
            let appForEachLines = today.components(separatedBy: "\n").filter {
                $0.contains("ForEach(apps)")
            }
            check("§5 Today app ForEach lines carry no custom id:",
                  !appForEachLines.isEmpty && !appForEachLines.joined().contains("id:"))
            check("§5 Today reads the deduped catalogue",
                  today.contains("state.sources.catalogue"))
        } else {
            check("§5 TodayView.swift readable", false)
        }
        if let detail = read("Views/BrewSourceDetailView.swift") {
            check("§5 detail ForEach uses the plain form",
                  detail.contains("ForEach(filteredApps)"))
            let appForEachLines = detail.components(separatedBy: "\n").filter {
                $0.contains("ForEach(filteredApps)")
            }
            check("§5 detail app ForEach lines carry no custom id:",
                  !appForEachLines.joined().contains("id:"))
        } else {
            check("§5 BrewSourceDetailView.swift readable", false)
        }
        if let stores = read("Sources/BrewStores.swift") {
            check("§5 catalogue dedupes enabled sources",
                  stores.contains("dedupedApps(")
                      && stores.contains("sources.filter { $0.isEnabled }"))
            check("§5 load dedupes in memory", stores.contains("dedupedApps(source.apps)"))
        } else {
            check("§5 BrewStores.swift readable", false)
        }
        if let parser = read("Sources/BrewSourceParser.swift") {
            check("§5 parser dedupes at the parse seam",
                  parser.contains("dedupedApps(result.apps)"))
        } else {
            check("§5 BrewSourceParser.swift readable", false)
        }
    } else {
        check("§5 Sources/BrewStore readable", false)
    }
}

// MARK: - Summary

print("BruSourceListIdentityHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

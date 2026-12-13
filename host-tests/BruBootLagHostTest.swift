// BruBootLagHostTest.swift
//
// BrewStore v1.3.2 build 36 host test — boot-lag fix + refresh
// spinning wheel. Build 37 moved the wheel from the Sources/
// Today toolbars to badge-style on the Sources tab bar icon
// (Devon's placement clarification, 2026-12-13); §4's source
// proof and §5's geometry checks cover the new placement, the
// state machine driving it is unchanged.
//
// THE PROBLEM (Devon, 2026-12-12: "fix the lag when booting it
// up", 70+ sources): measured on the Linux host with a synthetic
// 70-source x 200-app fixture (sources.json ~11 MB):
//   - load: record-by-record decode ~9.4 s synchronous before
//     the first frame (whole-array decode ~1.3 s);
//   - refreshAll: 70 unbounded parallel fetches, EACH completion
//     re-encoding + atomically writing the whole 11 MB
//     sources.json on the main thread (~815 ms a save, ~49 s
//     across the batch);
//   - Today: allApps flatMap+dedupe (~84 ms) recomputed ~4x per
//     render, and every refresh publish re-rendered Today.
// THE FIX under test: whole-array fast-path load (tolerant
// record-by-record fallback unchanged), bounded refresh
// concurrency (6), one batched save per refresh batch,
// per-source save-encode cache, cached catalogue (apps +
// search text + categories), single-pass Today/Apps renders,
// cached date formatters — and the refresh spinning wheel
// (BruRefreshActivity -> BruSourceStore.isRefreshing -> badge-
// style overlay on the Sources tab icon, build 37).
//
// Compiles the REAL BrewStores.swift (Combine stub +
// BruStoresStubs.swift, as in BruStoresHostTest.swift) plus the
// real models/parsers/downloader and LoopbackTestServer.
//
// Disk sections run ONLY when no Documents/BrewStore tree
// exists yet and delete the tree they create afterwards (same
// guard as the other store tests).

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
let diskUsable = !fm.fileExists(atPath: root.path) && !fm.fileExists(atPath: legacyRoot.path)

func cleanTree() {
    try? fm.removeItem(at: root)
    try? fm.removeItem(at: legacyRoot)
    let documents = BruPaths.documentsURL
    if let contents = try? fm.contentsOfDirectory(atPath: documents.path), contents.isEmpty {
        try? fm.removeItem(at: documents)
    }
}

func makeSource(id: String, name: String, urlString: String,
                isEnabled: Bool = true, apps: [BruApp] = []) -> BruSource {
    BruSource(id: id, name: name, identifier: "test.\(id)", urlString: urlString,
              iconURL: nil, subtitle: "", format: .unknown, isEnabled: isEnabled,
              apps: apps, tweaks: [], lastRefresh: nil, errorMessage: nil)
}

// MARK: - §1. BruRefreshActivity state machine (the wheel)

do {
    var a = BruRefreshActivity()
    check("activity: idle is not refreshing", !a.isRefreshing)

    // Single-row refresh: start -> visible, finish -> hidden.
    a.sourceStarted(id: "s1")
    check("activity: single start shows", a.isRefreshing)
    a.sourceFinished(id: "s1")
    check("activity: single finish hides", !a.isRefreshing)

    // Batch: visible from batch start (before any fetch starts,
    // so no flicker between concurrency waves), still visible
    // on partial completion, hidden only when batch AND fetches
    // are all done.
    a.batchStarted()
    check("activity: batch start shows before fetches", a.isRefreshing)
    a.sourceStarted(id: "s1")
    a.sourceStarted(id: "s2")
    a.sourceFinished(id: "s1")
    check("activity: partial completion still shows", a.isRefreshing)
    a.sourceFinished(id: "s2")
    check("activity: fetches done but batch open still shows", a.isRefreshing)
    a.batchFinished()
    check("activity: batch done hides", !a.isRefreshing)

    // All-failed batch: finishes are finishes — error paths use
    // the same defer, so the wheel still hides.
    a.batchStarted()
    a.sourceStarted(id: "bad1")
    a.sourceStarted(id: "bad2")
    a.sourceFinished(id: "bad1") // fetch threw
    a.sourceFinished(id: "bad2") // fetch threw
    a.batchFinished()
    check("activity: all-failed batch hides", !a.isRefreshing)

    // Overlapping batches (launch refreshAll + foreground
    // refreshStale): hides only when BOTH finish.
    a.batchStarted()
    a.batchStarted()
    a.batchFinished()
    check("activity: one of two batches done still shows", a.isRefreshing)
    a.batchFinished()
    check("activity: both batches done hides", !a.isRefreshing)

    // Batch + lone row refresh overlapping.
    a.batchStarted()
    a.sourceStarted(id: "row")
    a.batchFinished()
    check("activity: batch done, row refresh still shows", a.isRefreshing)
    a.sourceFinished(id: "row")
    check("activity: row refresh done hides", !a.isRefreshing)

    // Double-finish / unknown finish can never go negative and
    // hide a later refresh.
    a.batchFinished()
    a.sourceFinished(id: "ghost")
    check("activity: stray finishes stay idle", !a.isRefreshing)
    a.batchStarted()
    check("activity: refresh after stray finishes shows", a.isRefreshing)
    a.batchFinished()
    check("activity: and hides again", !a.isRefreshing)
}

// MARK: - §2. BruCatalogue build (pure)

do {
    let appA = BruApp(name: "Alpha", bundleID: "com.test.alpha",
                      developerName: "Dev One", version: "1.0", category: "Games")
    let appADup = BruApp(name: "Alpha Copy", bundleID: "com.test.alpha",
                         developerName: "Dev One", version: "1.0", category: "Games")
    let appB = BruApp(name: "Beta", bundleID: "com.test.beta",
                      developerName: "Dev Two", version: "2.0", category: "Music")
    let appC = BruApp(name: "Gamma", bundleID: "com.test.gamma",
                      developerName: "Dev One", version: "3.0", category: "")
    let appOff = BruApp(name: "Hidden", bundleID: "com.test.hidden",
                        developerName: "Dev Three", version: "1.0", category: "Games")
    let catalogue = BruCatalogue.build(sources: [
        makeSource(id: "s1", name: "One", urlString: "https://example.com/1.json",
                   apps: [appA, appB]),
        makeSource(id: "s2", name: "Two", urlString: "https://example.com/2.json",
                   apps: [appADup, appC]),
        makeSource(id: "s3", name: "Off", urlString: "https://example.com/3.json",
                   isEnabled: false, apps: [appOff]),
    ])
    checkEqual("catalogue: deduped + disabled excluded",
               catalogue.apps.map { $0.bundleID },
               ["com.test.alpha", "com.test.beta", "com.test.gamma"])
    checkEqual("catalogue: first occurrence wins", catalogue.apps.first?.name, "Alpha")
    checkEqual("catalogue: categories All-first, first-seen order",
               catalogue.categories, ["All", "Games", "Music"])
    check("catalogue: search text parallel to apps",
          catalogue.searchText.count == catalogue.apps.count)
    check("catalogue: search matches name",
          catalogue.searchText[0].contains("alpha"))
    check("catalogue: search matches developer",
          catalogue.searchText[1].contains("dev two"))
    check("catalogue: search matches category",
          catalogue.searchText[1].contains("music"))
    check("catalogue: search cannot span fields",
          !catalogue.searchText[0].contains("alpha dev"))
    let empty = BruCatalogue.build(sources: [])
    check("catalogue: empty sources -> empty apps, All category",
          empty.apps.isEmpty && empty.categories == ["All"] && empty.searchText.isEmpty)
}

// MARK: - §3. Store behaviour (disk sections)

if !diskUsable {
    print("SKIP disk sections: \(root.path) already exists (real data present)")
} else {
    await runStoreSections()
}

@MainActor
func runStoreSections() async {
    // §3a. Fast-path load: clean file with a nested bad app and
    // a bad field loads identically to the tolerant path —
    // good records kept, nested drop counted, detail present,
    // file untouched.
    BruPaths.ensureDirectories()
    let fixture = """
    [
      {"id":"a","name":"A Repo","identifier":"test.a","urlString":"https://example.com/a.json",
       "isEnabled":true,"format":"altStore",
       "apps":[{"name":"Good","bundleID":"com.test.good","version":"1.0",
                "downloadURL":"https://example.com/good.ipa","iconURL":"ht tp://bad"},
               "not-an-app"],
       "tweaks":[]},
      {"id":"b","name":"B Repo","identifier":"test.b","urlString":"https://example.com/b.json",
       "isEnabled":false,"apps":[],"tweaks":[]}
    ]
    """
    try! Data(fixture.utf8).write(to: sourcesFile, options: .atomic)
    let store = BruSourceStore()
    checkEqual("load: both sources kept", store.sources.count, 2)
    checkEqual("load: good app kept, bad nested app skipped",
               store.sources.first?.apps.map { $0.bundleID }, ["com.test.good"])
    check("load: nested drop counted", store.lastLoadDropped >= 1)
    check("load: drop detail present", store.lastLoadDropDetail != nil)
    check("load: disabled source still loads disabled",
          store.sources.last?.isEnabled == false)
    check("load: file not rewritten",
          (try? Data(contentsOf: sourcesFile)) == Data(fixture.utf8))
    check("load: no damaged rows for a clean file", store.damagedSources.isEmpty)
    check("load: not refreshing at rest", !store.isRefreshing)

    // Catalogue cache: reflects adds and toggles immediately.
    checkEqual("catalogue cache: enabled apps only",
               store.allApps.map { $0.bundleID }, ["com.test.good"])
    store.setEnabled(id: "a", isEnabled: false)
    check("catalogue cache: toggle off drops apps at once", store.allApps.isEmpty)
    store.setEnabled(id: "a", isEnabled: true)
    checkEqual("catalogue cache: toggle on restores apps",
               store.allApps.map { $0.bundleID }, ["com.test.good"])

    // Save encode cache: file on disk decodes to the live list
    // after each mutation kind (toggle, add, remove).
    func diskIDs() -> [String] {
        guard let data = try? Data(contentsOf: sourcesFile),
              let decoded = try? JSONDecoder().decode([BruSource].self, from: data)
        else { return ["<unreadable>"] }
        return decoded.map { $0.id }
    }
    checkEqual("save cache: disk matches after toggles", diskIDs(), ["a", "b"])
    store.addSource(from: makeSource(id: "c", name: "C Repo",
                                     urlString: "https://example.com/c.json"))
    checkEqual("save cache: disk matches after add", diskIDs(), ["a", "b", "c"])
    store.removeSource(id: "b")
    checkEqual("save cache: disk matches after remove", diskIDs(), ["a", "c"])
    // Equivalence with the old whole-array encode. Compared as
    // parsed JSON, not bytes: corelibs JSONEncoder emits keyed
    // containers in nondeterministic key order (verified by
    // probe — two encodes of the same value differ), so the
    // old whole-array file never had a guaranteed byte form
    // either. What must hold is the same JSON value.
    if let data = try? Data(contentsOf: sourcesFile),
       let whole = try? JSONEncoder().encode(store.sources),
       let diskJSON = try? JSONSerialization.jsonObject(with: data) as? NSArray,
       let wholeJSON = try? JSONSerialization.jsonObject(with: whole) as? NSArray {
        check("save cache: JSON matches whole-array encode", diskJSON == wholeJSON)
    } else {
        check("save cache: JSON matches whole-array encode", false)
    }

    // §3b. Damaged fallback still exact: a non-object record
    // rejects the fast path and lands as a damaged row,
    // preserved across a save.
    cleanTree()
    BruPaths.ensureDirectories()
    let damagedFixture = """
    [{"id":"ok","name":"OK Repo","identifier":"test.ok","urlString":"https://example.com/ok.json",
      "isEnabled":true,"apps":[],"tweaks":[]}, "junk-record"]
    """
    try! Data(damagedFixture.utf8).write(to: sourcesFile, options: .atomic)
    let store2 = BruSourceStore()
    checkEqual("damaged: good source kept", store2.sources.map { $0.id }, ["ok"])
    checkEqual("damaged: junk record is a damaged row", store2.damagedSources.count, 1)
    store2.setEnabled(id: "ok", isEnabled: false) // unrelated save
    let afterSave = (try? Data(contentsOf: sourcesFile)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    check("damaged: raw record preserved across save", afterSave.contains("junk-record"))

    // §3c. Refresh wheel + batched save + bounded concurrency
    // against loopback: 12 sources, each handler sleeps 0.4 s
    // and tracks concurrency. Unbounded would peak at 12;
    // bounded must peak at <= 6 and >= 2 (still parallel).
    cleanTree()
    let server = LoopbackTestServer()
    let counterLock = NSLock()
    var concurrent = 0
    var peakConcurrent = 0
    for i in 0..<12 {
        server.setHandler(path: "/r\(i).json") { _ in
            counterLock.lock()
            concurrent += 1
            peakConcurrent = max(peakConcurrent, concurrent)
            counterLock.unlock()
            Thread.sleep(forTimeInterval: 0.4)
            counterLock.lock()
            concurrent -= 1
            counterLock.unlock()
            let json = """
            {"bruStoreVersion":1,"name":"Repo \(i)","identifier":"test.r\(i)",
             "apps":[{"name":"App \(i)","bundleID":"com.test.r\(i)","version":"1.0",
                      "downloadURL":"\(server.baseURL.absoluteString)/app\(i).ipa"}]}
            """
            return LoopbackTestServer.Response(
                status: 200, reason: "OK",
                headers: ["Content-Type": "application/json"],
                body: Data(json.utf8))
        }
    }
    // One failing source in the same batch: wheel must still hide.
    server.setHandler(path: "/broken.json") { _ in
        LoopbackTestServer.Response(status: 500, reason: "Server Error",
                                    headers: [:], body: Data("nope".utf8))
    }
    do {
        try server.start()
    } catch {
        check("refresh server starts", false)
        cleanTree()
        return
    }
    let store3 = BruSourceStore()
    for i in 0..<12 {
        store3.addSource(from: makeSource(
            id: "r\(i)", name: "R\(i)",
            urlString: server.baseURL.appendingPathComponent("r\(i).json").absoluteString))
    }
    store3.addSource(from: makeSource(
        id: "broken", name: "Broken",
        urlString: server.baseURL.appendingPathComponent("broken.json").absoluteString))
    check("wheel: hidden before refresh", !store3.isRefreshing)

    var sawWheelDuringRefresh = false
    let poller = Task {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if await MainActor.run(body: { store3.isRefreshing }) {
                sawWheelDuringRefresh = true
            }
        }
    }
    await store3.refreshAll()
    poller.cancel()
    check("wheel: visible during refreshAll", sawWheelDuringRefresh)
    check("wheel: hidden after refreshAll (incl. failed source)", !store3.isRefreshing)
    check("refresh: all 12 good sources landed",
          (0..<12).allSatisfy { store3.source(id: "r\($0)")?.apps.count == 1 })
    check("refresh: broken source carries an error, not a hang",
          store3.source(id: "broken")?.errorMessage != nil)
    check("refresh: concurrency bounded at 6", peakConcurrent <= 6)
    check("refresh: still parallel (peak >= 2)", peakConcurrent >= 2)
    // Batched save landed: the file holds the refreshed names.
    let savedText = (try? Data(contentsOf: sourcesFile)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    check("refresh: batched save wrote refreshed data", savedText.contains("Repo 11"))
    checkEqual("refresh: disk source count", store3.diskSources().count, 13)

    // refreshAll with nothing enabled: no wheel, no hang.
    for source in store3.sources {
        store3.setEnabled(id: source.id, isEnabled: false)
    }
    await store3.refreshAll()
    check("wheel: no enabled sources -> never shows", !store3.isRefreshing)

    // Single-row refresh drives the wheel too.
    store3.setEnabled(id: "r0", isEnabled: true)
    var sawWheelSingle = false
    let poller2 = Task {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 30_000_000)
            if await MainActor.run(body: { store3.isRefreshing }) {
                sawWheelSingle = true
            }
        }
    }
    await store3.refreshSource(id: "r0")
    poller2.cancel()
    check("wheel: visible during single-row refresh", sawWheelSingle)
    check("wheel: hidden after single-row refresh", !store3.isRefreshing)

    cleanTree()
}

// MARK: - §4. Source proof (views do not compile on Linux)

do {
    let repoRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
        ?? (fm.currentDirectoryPath as NSString).deletingLastPathComponent
    func read(_ relative: String) -> String {
        let path = (repoRoot as NSString).appendingPathComponent(relative)
        return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    }
    let sourcesView = read("Sources/BrewStore/Views/SourcesView.swift")
    let todayView = read("Sources/BrewStore/Views/TodayView.swift")
    let contentView = read("Sources/BrewStore/ContentView.swift")
    let spinner = read("Sources/BrewStore/Shared/BruTabRefreshSpinner.swift")
    let stores = read("Sources/BrewStore/Sources/BrewStores.swift")
    // Build 37: the one wheel lives on the Sources tab icon,
    // wired in ContentView to the store's refresh state.
    check("proof: tab-icon wheel wired to isRefreshing in ContentView",
          contentView.contains("BruTabRefreshSpinnerHost")
              && contentView.contains("state.sources.isRefreshing"))
    // Build 36's toolbar wheels are gone (per-row spinners in
    // the Sources list are separate and stay).
    check("proof: Sources toolbar wheel removed",
          !sourcesView.contains("state.sources.isRefreshing")
              && !sourcesView.contains("Refreshing…"))
    check("proof: Today toolbar wheel removed",
          !todayView.contains("state.sources.isRefreshing"))
    check("proof: overlay is a non-interactive activity indicator",
          spinner.contains("UIActivityIndicatorView")
              && spinner.contains("isUserInteractionEnabled = false")
              && spinner.contains("startAnimating()")
              && spinner.contains("stopAnimating()"))
    check("proof: overlay targets the Sources tab (index 3 of 5)",
          spinner.contains("sourcesTabIndex = 3")
              && spinner.contains("expectedTabCount = 5"))
    check("proof: Today reads the cached catalogue once",
          todayView.contains("state.sources.catalogue")
              && !todayView.contains("state.sources.allApps"))
    check("proof: refresh saves are batched (deferral + saveAfterRefresh)",
          stores.contains("refreshSaveDeferralDepth")
              && stores.contains("saveAfterRefresh()"))
    check("proof: bounded refresh concurrency",
          stores.contains("maxConcurrentRefreshes = 6"))
    check("proof: fast-path load present",
          stores.contains("JSONDecoder().decode([T].self, from: bytes)"))
}

// MARK: - §5. Tab-icon wheel geometry (build 37, pure logic)
//
// The overlay's placement math, from BruTabRefreshSpinner.swift
// (compiled in below via run-host-tests.sh). The UIKit half
// cannot run on Linux; this pins the frame computation and the
// tab-selection sanity checks it relies on.

do {
    typealias Geo = BruTabSpinnerGeometry

    // Badge position: centre just inside the icon's top-right
    // corner, 16 pt across.
    let icon = CGRect(x: 100, y: 6, width: 25, height: 25)
    let frame = Geo.spinnerFrame(iconFrame: icon)
    checkEqual("geometry: wheel is 16pt", frame.width, 16)
    checkEqual("geometry: wheel is square", frame.height, frame.width)
    checkEqual("geometry: centre inside icon right edge",
               frame.midX, icon.maxX - Geo.cornerInset)
    checkEqual("geometry: centre inside icon top edge",
               frame.midY, icon.minY + Geo.cornerInset)
    checkEqual("geometry: exact frame",
               frame, CGRect(x: 115, y: 0, width: 16, height: 16))

    // Fallback icon frame: 25 pt, centred in the button, near
    // its top.
    let button = CGRect(x: 240, y: 0, width: 80, height: 49)
    let fallback = Geo.fallbackIconFrame(buttonFrame: button)
    checkEqual("geometry: fallback icon centred in button",
               fallback.midX, button.midX)
    checkEqual("geometry: fallback icon frame",
               fallback, CGRect(x: 267.5, y: 5, width: 25, height: 25))
    // And the wheel from the fallback still lands on its corner.
    checkEqual("geometry: wheel on fallback corner",
               Geo.spinnerFrame(iconFrame: fallback).midX,
               fallback.maxX - Geo.cornerInset)

    // Tab selection: five buttons -> Sources is index 3 in
    // left-to-right order, whatever order they arrive in.
    let bounds = CGRect(x: 0, y: 0, width: 400, height: 49)
    let five = (0..<5).map {
        CGRect(x: CGFloat($0) * 80, y: 0, width: 80, height: 49)
    }
    checkEqual("geometry: five tabs -> Sources index 3",
               Geo.sourcesButtonIndex(buttonFrames: five,
                                      tabBarBounds: bounds), 3)
    checkEqual("geometry: shuffled buttons -> still index 3",
               Geo.sourcesButtonIndex(
                   buttonFrames: [five[3], five[0], five[4], five[1], five[2]],
                   tabBarBounds: bounds), 3)
    // iPad-width bar, same answer.
    let wideBounds = CGRect(x: 0, y: 0, width: 820, height: 50)
    let wide = (0..<5).map {
        CGRect(x: 110 + CGFloat($0) * 120, y: 0, width: 120, height: 50)
    }
    checkEqual("geometry: wide bar -> Sources index 3",
               Geo.sourcesButtonIndex(buttonFrames: wide,
                                      tabBarBounds: wideBounds), 3)

    // Anything that does not look like the five-tab bar: no
    // wheel rather than the wrong tab badged.
    check("geometry: four tabs -> nil",
          Geo.sourcesButtonIndex(buttonFrames: Array(five.prefix(4)),
                                 tabBarBounds: bounds) == nil)
    check("geometry: six tabs -> nil",
          Geo.sourcesButtonIndex(
              buttonFrames: five + [CGRect(x: 400, y: 0, width: 80, height: 49)],
              tabBarBounds: CGRect(x: 0, y: 0, width: 480, height: 49)) == nil)
    check("geometry: no buttons -> nil",
          Geo.sourcesButtonIndex(buttonFrames: [],
                                 tabBarBounds: bounds) == nil)
    var zeroWidth = five
    zeroWidth[3] = CGRect(x: 240, y: 0, width: 0, height: 49)
    check("geometry: zero-width button -> nil",
          Geo.sourcesButtonIndex(buttonFrames: zeroWidth,
                                 tabBarBounds: bounds) == nil)
    var zeroHeight = five
    zeroHeight[3] = CGRect(x: 240, y: 0, width: 80, height: 0)
    check("geometry: zero-height button -> nil",
          Geo.sourcesButtonIndex(buttonFrames: zeroHeight,
                                 tabBarBounds: bounds) == nil)
    var stacked = five
    stacked[3] = CGRect(x: 160, y: 0, width: 80, height: 49)
    check("geometry: stacked buttons -> nil",
          Geo.sourcesButtonIndex(buttonFrames: stacked,
                                 tabBarBounds: bounds) == nil)
    var outside = five
    outside[4] = CGRect(x: 400, y: 0, width: 80, height: 49)
    check("geometry: button outside tab bar -> nil",
          Geo.sourcesButtonIndex(buttonFrames: outside,
                                 tabBarBounds: bounds) == nil)
}

print("BruBootLagHostTest: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)

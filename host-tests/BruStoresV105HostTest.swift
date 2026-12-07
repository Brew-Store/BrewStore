// BruStoresV105HostTest.swift
//
// BrewStore v1.0.5 host test — the v1.0.5 store behaviours:
//   (1) BruSourceStore.setEnabled idempotence
//   (2) Today filtering by isEnabled (the allApps / allTweaks path
//       TodayView reads)
//   (3) source-detail lookup by id (apps + tweaks for one source)
//   (4) CyPwn rows load normally (v1.0.12: the v1.0.5 load-time
//       filter was removed — a CyPwn source present now is
//       user-added and loads like any other source; see
//       BruStoresV112HostTest for the removal rationale)
//   (5) BruURLCode.splitSourceInput (multi-URL paste splitting)
//   (6) HTTP loopback fetch + parse (http:// sources load)
//   (7) BruSourceStore.addSources batch behaviour
//   (8) lazy-list smoke: 5,000-app catalogue through the parse +
//       enabled-filter data path
//   (9) BruPaths.migrateLegacyRootIfNeeded (BruStore -> BrewStore)
//
// Compiles the REAL BrewStores.swift (with the test-only Combine
// module + BruStoresStubs.swift, as in BruStoresHostTest.swift)
// plus the real BrewModels, BrewSigningModels, BrewSigningOptions,
// BrewDownloader, BrewSourceParser, BrewAPTParser, BrewURLCodes,
// ZipArchive and ZipInflate, and the test-only LoopbackTestServer
// helper. No internet: every live test runs against 127.0.0.1.
//
// Run (from host-tests/):
//   ./run-host-tests.sh
//
// NOTE on the CyPwn literals below: the v1.0.12 test MUST use the
// real CyPwn URL (https://ipa.cypwn.xyz/cypwn.json) and identifier
// (xyz.cypwn.ipa) — those exact strings are what the REMOVED v1.0.5
// migration in BrewStores.swift used to match on, so the test is
// only meaningful with them (it proves those rows now load). They
// appear nowhere else in this file; every other fixture uses
// https://example.com/repo.json.
//
// NOTE on disk side effects: BruSourceStore.init creates
// Documents/BrewStore/ (BruPaths.ensureDirectories) and writes
// sources.json. On Linux that is /root/Documents/BrewStore. The
// disk sections run ONLY when neither Documents/BrewStore/ nor the
// legacy Documents/BruStore/ exists yet (no real user data to
// disturb) and delete the whole tree they create afterwards. When
// either already exists the disk sections are skipped, never failed.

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

/// Disk sections may run only when no BrewStore/BruStore tree exists
/// yet; otherwise they would touch real data.
let diskUsable = !fm.fileExists(atPath: root.path) && !fm.fileExists(atPath: legacyRoot.path)

/// Remove every tree this test created under Documents/.
func cleanTree() {
    try? fm.removeItem(at: root)
    try? fm.removeItem(at: legacyRoot)
    // /root/Documents itself did not exist before the test either;
    // remove it again when it is now empty.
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

/// Small BrewStore-format repo JSON served by the loopback server.
/// `base` is the server's http://127.0.0.1:port URL.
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

// MARK: - (5) splitSourceInput (pure, no disk)

checkEqual("split: 2 URLs separated by newline",
           BruURLCode.splitSourceInput("https://example.com/a.json\nhttps://example.com/b.json"),
           ["https://example.com/a.json", "https://example.com/b.json"])
checkEqual("split: blank lines between URLs",
           BruURLCode.splitSourceInput("https://example.com/a.json\n\n\nhttps://example.com/b.json\n"),
           ["https://example.com/a.json", "https://example.com/b.json"])
checkEqual("split: URL plus a garbage line",
           BruURLCode.splitSourceInput("https://example.com/a.json\ngarbage"),
           ["https://example.com/a.json", "garbage"])
checkEqual("split: trailing newline",
           BruURLCode.splitSourceInput("https://example.com/a.json\n"),
           ["https://example.com/a.json"])
checkEqual("split: comma-separated URLs",
           BruURLCode.splitSourceInput("https://example.com/a.json,https://example.com/b.json"),
           ["https://example.com/a.json", "https://example.com/b.json"])
checkEqual("split: comma+space and space mix",
           BruURLCode.splitSourceInput("https://example.com/a.json, https://example.com/b.json https://example.com/c.json"),
           ["https://example.com/a.json", "https://example.com/b.json", "https://example.com/c.json"])
checkEqual("split: empty input",
           BruURLCode.splitSourceInput(""),
           [])
checkEqual("split: whitespace only",
           BruURLCode.splitSourceInput("  \n\t, \n"),
           [])

// MARK: - isHTTP (pure, no disk)

check("isHTTP true for http repo",
      makeSource(id: "h1", name: "H", identifier: "test.h",
                 urlString: "http://example.com/repo.json", isEnabled: true).isHTTP)
check("isHTTP false for https repo",
      !makeSource(id: "h2", name: "H", identifier: "test.h",
                  urlString: "https://example.com/repo.json", isEnabled: true).isHTTP)
check("isHTTP true for uppercase HTTP scheme",
      makeSource(id: "h3", name: "H", identifier: "test.h",
                 urlString: "HTTP://example.com/repo.json", isEnabled: true).isHTTP)
check("isHTTP false for unparseable URL",
      !makeSource(id: "h4", name: "H", identifier: "test.h",
                  urlString: "not a url", isEnabled: true).isHTTP)

// MARK: - (9) migrateLegacyRootIfNeeded (disk)

if !diskUsable {
    print("SKIP legacy-root migration: Documents tree already exists (real data present); not touching it")
} else {
    // (a) A legacy Documents/BruStore/ tree moves to Documents/BrewStore/.
    try? fm.createDirectory(at: legacyRoot.appendingPathComponent("Sources", isDirectory: true),
                            withIntermediateDirectories: true)
    let marker = legacyRoot.appendingPathComponent("Sources/marker.txt")
    try? Data("legacy".utf8).write(to: marker)
    check("legacy root exists before migrate", fm.fileExists(atPath: marker.path))
    BruPaths.migrateLegacyRootIfNeeded()
    check("legacy root moved to BrewStore",
          fm.fileExists(atPath: root.appendingPathComponent("Sources/marker.txt").path))
    check("legacy root gone after migrate", !fm.fileExists(atPath: legacyRoot.path))
    // (b) No-op when the new root already exists: the legacy tree is
    // left exactly where it is.
    try? fm.createDirectory(at: legacyRoot, withIntermediateDirectories: true)
    let marker2 = legacyRoot.appendingPathComponent("marker2.txt")
    try? Data("stay".utf8).write(to: marker2)
    BruPaths.migrateLegacyRootIfNeeded()
    check("legacy root left alone when BrewStore exists", fm.fileExists(atPath: marker2.path))
    check("BrewStore root untouched by no-op migrate",
          fm.fileExists(atPath: root.appendingPathComponent("Sources/marker.txt").path))
    cleanTree()
}

// MARK: - (4) CyPwn rows load normally (v1.0.12: filter removed)

if !diskUsable {
    print("SKIP CyPwn: Documents tree already exists (real data present); not touching it")
} else {
    // Stored file: one CyPwn source matching on BOTH the URL and the
    // identifier, one matching on the URL only, one matching on the
    // identifier only, plus one normal source. v1.0.5–v1.0.11 dropped
    // all three CyPwn rows on load; v1.0.12 removed that filter
    // (the built-in library it migrated away from no longer ships,
    // and the filter silently hid user-added sources with that URL
    // — the "file has it, tab doesn't" symptom). All four rows now
    // load and stay.
    let cypwnBoth = makeSource(id: "cypwn-both", name: "CyPwn", identifier: "xyz.cypwn.ipa",
                               urlString: "https://ipa.cypwn.xyz/cypwn.json", isEnabled: true)
    let cypwnURLOnly = makeSource(id: "cypwn-url", name: "CyPwn URL", identifier: "com.example.other",
                                  urlString: "https://ipa.cypwn.xyz/cypwn.json", isEnabled: true)
    let cypwnIDOnly = makeSource(id: "cypwn-id", name: "CyPwn ID", identifier: "xyz.cypwn.ipa",
                                 urlString: "https://example.com/other.json", isEnabled: true)
    let normal = makeSource(id: "normal-1", name: "Normal Repo", identifier: "com.example.repo",
                            urlString: "https://example.com/repo.json", isEnabled: true)
    try? fm.createDirectory(at: BruPaths.sourcesURL, withIntermediateDirectories: true)
    let fixtureData = try! JSONEncoder().encode([cypwnBoth, cypwnURLOnly, cypwnIDOnly, normal])
    try! fixtureData.write(to: sourcesFile, options: .atomic)

    // Loading the store no longer filters anything.
    let store = await MainActor.run { BruSourceStore() }
    let loaded = await MainActor.run { store.sources }
    check("CyPwn rows load now (filter removed)", loaded.count == 4)
    check("CyPwn rows keep the normal source", loaded.contains { $0.id == "normal-1" })
    check("loaded sources include the CyPwn URL",
          loaded.contains { $0.urlString == "https://ipa.cypwn.xyz/cypwn.json" })
    check("loaded sources include the CyPwn identifier",
          loaded.contains { $0.identifier == "xyz.cypwn.ipa" })
    // The file is left untouched by load (v1.0.11: load() never
    // rewrites the file), so a relaunch loads the same four rows.
    let onDiskData = try? Data(contentsOf: sourcesFile)
    check("sources.json on disk is left untouched by load",
          onDiskData == fixtureData)
    let relaunched = await MainActor.run { BruSourceStore() }
    check("CyPwn rows still load on relaunch",
          await MainActor.run { relaunched.sources }.count == 4)
    cleanTree()
}

// MARK: - (1)(2)(3) setEnabled / Today filtering / source detail (disk)

if !diskUsable {
    print("SKIP store behaviour: Documents tree already exists (real data present); not touching it")
} else {
    let store = await MainActor.run { BruSourceStore() }
    let sourceA = makeSource(id: "src-a", name: "Alpha", identifier: "test.alpha",
                             urlString: "https://example.com/alpha.json", isEnabled: true,
                             apps: [makeApp(name: "Alpha One", bundleID: "com.test.alpha1"),
                                    makeApp(name: "Alpha Two", bundleID: "com.test.alpha2")],
                             tweaks: [makeTweak(name: "AlphaTweak", bundleID: "com.test.alphatweak")])
    let sourceB = makeSource(id: "src-b", name: "Beta", identifier: "test.beta",
                             urlString: "https://example.com/beta.json", isEnabled: false,
                             apps: [makeApp(name: "Beta One", bundleID: "com.test.beta1")])
    let sourceC = makeSource(id: "src-c", name: "Gamma", identifier: "test.gamma",
                             urlString: "https://example.com/gamma.json", isEnabled: true,
                             apps: [makeApp(name: "Gamma One", bundleID: "com.test.gamma1")],
                             tweaks: [makeTweak(name: "GammaTweak", bundleID: "com.test.gammatweak")])
    await MainActor.run {
        store.addSource(from: sourceA)
        store.addSource(from: sourceB)
        store.addSource(from: sourceC)
    }
    let listed = await MainActor.run { store.sources }
    check("store lists all 3 sources", listed.count == 3)

    // (1) setEnabled idempotence: setting the value a source already
    // has changes nothing, however often it is called (the old
    // flip-only toggle re-flipped on a double-fired setter).
    let beforeSame = await MainActor.run { store.sources }
    await MainActor.run { store.setEnabled(id: "src-a", isEnabled: true) }
    let afterSame = await MainActor.run { store.sources }
    check("setEnabled same value leaves sources unchanged", beforeSame == afterSame)
    await MainActor.run { store.setEnabled(id: "src-a", isEnabled: true) }
    let afterSameAgain = await MainActor.run { store.sources }
    check("setEnabled same value a second time still unchanged", beforeSame == afterSameAgain)

    // A different value flips exactly once, and only that source.
    await MainActor.run { store.setEnabled(id: "src-b", isEnabled: true) }
    let flipped = await MainActor.run { store.source(id: "src-b")?.isEnabled }
    check("setEnabled different value flips to true", flipped == true)
    let othersAfterFlip = await MainActor.run {
        store.sources.filter { $0.id != "src-b" }.map { $0.isEnabled }
    }
    check("setEnabled flip touches only that source", othersAfterFlip == [true, true])
    await MainActor.run { store.setEnabled(id: "src-b", isEnabled: false) }
    let flippedBack = await MainActor.run { store.source(id: "src-b")?.isEnabled }
    check("setEnabled flips back to false", flippedBack == false)
    let beforeUnknown = await MainActor.run { store.sources }
    await MainActor.run { store.setEnabled(id: "no-such-id", isEnabled: false) }
    let afterUnknown = await MainActor.run { store.sources }
    check("setEnabled unknown id is a no-op", beforeUnknown == afterUnknown)

    // (2) Today filtering: B is disabled again, so Today sees only
    // A + C — exactly the enabled ones, nothing else.
    let todayApps = await MainActor.run { store.allApps }
    check("Today allApps has exactly the enabled sources' apps", todayApps.count == 3)
    check("Today allApps bundle IDs are the enabled ones",
          Set(todayApps.map { $0.bundleID }) == Set(["com.test.alpha1", "com.test.alpha2", "com.test.gamma1"]))
    check("Today allApps excludes the disabled source's app",
          !todayApps.contains { $0.bundleID == "com.test.beta1" })
    let todayTweaks = await MainActor.run { store.allTweaks }
    check("Today allTweaks has exactly the enabled sources' tweaks", todayTweaks.count == 2)
    check("Today allTweaks excludes the disabled source's tweaks",
          !todayTweaks.contains { $0.bundleID == "com.test.betatweak" })
    await MainActor.run { store.setEnabled(id: "src-a", isEnabled: false) }
    let todayAfterDisable = await MainActor.run { store.allApps }
    check("disabling a source removes its apps from Today", todayAfterDisable.count == 1)
    check("disabled source's apps gone from Today",
          !todayAfterDisable.contains { $0.bundleID.hasPrefix("com.test.alpha") })
    await MainActor.run { store.setEnabled(id: "src-a", isEnabled: true) }

    // (3) Source-detail data: fetching one source by id returns its
    // own apps + tweaks.
    let detail = await MainActor.run { store.source(id: "src-a") }
    check("source(id:) finds the source", detail?.name == "Alpha")
    check("source detail returns its apps",
          detail?.apps.map { $0.bundleID } == ["com.test.alpha1", "com.test.alpha2"])
    check("source detail returns its tweaks",
          detail?.tweaks.map { $0.name } == ["AlphaTweak"])
    let missingDetail = await MainActor.run { store.source(id: "no-such-id") }
    check("source(id:) returns nil for unknown id", missingDetail == nil)
    cleanTree()
}

// MARK: - (6) HTTP loopback fetch + parse (no disk)

do {
    let server = LoopbackTestServer()
    server.setHandler(path: "/http-repo.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data("""
            {
              "bruStoreVersion": 1,
              "name": "Loopback HTTP Repo",
              "identifier": "test.http",
              "apps": [
                {
                  "name": "HttpApp One",
                  "bundleID": "com.test.http1",
                  "developerName": "Test Dev",
                  "version": "1.0",
                  "downloadURL": "\(server.baseURL.absoluteString)/HttpApp1.ipa"
                },
                {
                  "name": "HttpApp Two",
                  "bundleID": "com.test.http2",
                  "developerName": "Test Dev",
                  "version": "2.0",
                  "downloadURL": "\(server.baseURL.absoluteString)/HttpApp2.ipa"
                }
              ],
              "tweaks": [
                {
                  "name": "HttpTweak",
                  "bundleID": "com.test.httptweak",
                  "version": "1.0",
                  "downloadURL": "\(server.baseURL.absoluteString)/HttpTweak.deb",
                  "tweakType": "deb"
                }
              ]
            }
            """.utf8))
    }
    try server.start()
    let repoURL = server.baseURL.appendingPathComponent("http-repo.json")
    check("loopback repo URL is plain http", repoURL.scheme == "http")
    do {
        let (data, response) = try await BruDownloader.shared.fetchData(from: repoURL)
        check("HTTP fetchData returns 200", (response as? HTTPURLResponse)?.statusCode == 200)
        check("HTTP fetchData returns the repo JSON", !data.isEmpty)
        let parsed = BruSourceParser.parse(data: data, sourceURL: repoURL,
                                           sourceID: "test.http", sourceName: "HTTP Repo")
        check("HTTP repo parses as BrewStore format", parsed.format == .bruStore)
        checkEqual("HTTP repo parsed name", parsed.name, "Loopback HTTP Repo")
        checkEqual("HTTP repo parsed identifier", parsed.identifier, "test.http")
        check("HTTP repo parsed 2 apps", parsed.apps.count == 2)
        check("HTTP repo parsed 1 tweak", parsed.tweaks.count == 1)
        check("HTTP repo first app bundle ID", parsed.apps.first?.bundleID == "com.test.http1")
        let httpSource = makeSource(id: "http-1", name: parsed.name, identifier: parsed.identifier,
                                    urlString: repoURL.absoluteString, isEnabled: true)
        check("HTTP source isHTTP is true", httpSource.isHTTP)
    } catch {
        check("HTTP fetchData succeeds", false)
        check("HTTP repo parses", false)
    }
    server.stop()
} catch {
    check("HTTP loopback server starts", false)
}

// MARK: - (7) addSources batch behaviour (disk + loopback)

if !diskUsable {
    print("SKIP addSources batch: Documents tree already exists (real data present); not touching it")
} else {
    let server = LoopbackTestServer()
    for n in 1...4 {
        server.setHandler(path: "/repo\(n).json") { _ in
            LoopbackTestServer.Response(
                status: 200, reason: "OK",
                headers: ["Content-Type": "application/json"],
                body: Data(repoJSON(name: "Repo \(n)", identifier: "test.repo\(n)",
                                   appBundleID: "com.test.repo\(n)app", base: server.baseURL).utf8))
        }
    }
    do {
        try server.start()
    } catch {
        check("addSources loopback server starts", false)
    }
    if server.port > 0 {
    let base = server.baseURL
    let url1 = base.appendingPathComponent("repo1.json").absoluteString
    let url2 = base.appendingPathComponent("repo2.json").absoluteString
    let url3 = base.appendingPathComponent("repo3.json").absoluteString
    let url4 = base.appendingPathComponent("repo4.json").absoluteString

    let store = await MainActor.run { BruSourceStore() }
    let startsEmpty = await MainActor.run { store.sources.isEmpty }
    check("addSources store starts empty", startsEmpty)

    let (added2, failed2) = await store.addSources(urlStrings: [url1, url2])
    check("addSources 2 valid URLs adds 2", added2 == 2)
    check("addSources 2 valid URLs fails none", failed2.isEmpty)
    let countAfter2 = await MainActor.run { store.sources.count }
    check("store has 2 sources after batch add", countAfter2 == 2)

    let (added3, failed3) = await store.addSources(urlStrings: [url3, "not-a-repo"])
    check("addSources 1 valid + 1 garbage adds 1", added3 == 1)
    checkEqual("addSources garbage entry named in failed", failed3, ["not-a-repo"])

    let (added4, failed4) = await store.addSources(urlStrings: ["also-not-a-url", "ftp://example.com/repo.json"])
    check("addSources all-garbage adds 0", added4 == 0)
    checkEqual("addSources all-garbage failed lists both",
               failed4, ["also-not-a-url", "ftp://example.com/repo.json"])

    let (added5, failed5) = await store.addSources(urlStrings: [url4, url4])
    check("addSources duplicate URL in one batch adds once", added5 == 1)
    check("addSources duplicate URL fails none", failed5.isEmpty)

    let (added6, failed6) = await store.addSources(urlStrings: [""])
    check("addSources empty entry adds 0 and fails none", added6 == 0 && failed6.isEmpty)

    let repo1 = await MainActor.run { store.sources.first { $0.urlString == url1 } }
    check("batch-added source parsed its app", repo1?.apps.first?.bundleID == "com.test.repo1app")
    check("batch-added source has no error", repo1?.errorMessage == nil)
    let repo1HTTP = repo1?.isHTTP ?? false
    check("batch-added loopback source isHTTP is true", repo1HTTP)
    }

    server.stop()
    cleanTree()
}

// MARK: - (8) Lazy-list smoke: 5,000-app catalogue (disk)

if !diskUsable {
    print("SKIP lazy-list smoke: Documents tree already exists (real data present); not touching it")
} else {
    var appJSON: [String] = []
    appJSON.reserveCapacity(5000)
    for i in 0..<5000 {
        appJSON.append("{\"name\": \"App \(i)\", \"bundleID\": \"com.test.app\(i)\", \"developerName\": \"Test Dev\", \"version\": \"1.0\", \"downloadURL\": \"https://example.com/app\(i).ipa\"}")
    }
    let bigJSON = "{\"bruStoreVersion\": 1, \"name\": \"Big Catalogue\", \"identifier\": \"test.big\", \"apps\": [\(appJSON.joined(separator: ","))]}"
    let bigData = Data(bigJSON.utf8)

    let parseStart = Date()
    let bigParsed = BruSourceParser.parse(data: bigData,
                                          sourceURL: URL(string: "https://example.com/big.json"),
                                          sourceID: "test.big", sourceName: "Big Catalogue")
    let parseElapsed = Date().timeIntervalSince(parseStart)
    check("lazy smoke: 5000-app catalogue parses", bigParsed.apps.count == 5000)
    check("lazy smoke: parsed format is BrewStore", bigParsed.format == .bruStore)
    check("lazy smoke: parse completes in under 5 s", parseElapsed < 5)

    // Through the store's enabled-filter data path — the exact data
    // the lazy list reads (allApps = enabled sources' apps).
    let store = await MainActor.run { BruSourceStore() }
    let bigSource = makeSource(id: "big-1", name: bigParsed.name, identifier: bigParsed.identifier,
                               urlString: "https://example.com/big.json", isEnabled: true,
                               apps: bigParsed.apps)
    let disabledSource = makeSource(id: "big-disabled", name: "Disabled", identifier: "test.disabled",
                                    urlString: "https://example.com/disabled.json", isEnabled: false,
                                    apps: [makeApp(name: "Hidden", bundleID: "com.test.hidden")])
    await MainActor.run {
        store.addSource(from: bigSource)
        store.addSource(from: disabledSource)
    }
    let filterStart = Date()
    let filtered = await MainActor.run { store.allApps }
    let filterElapsed = Date().timeIntervalSince(filterStart)
    check("lazy smoke: enabled-filter returns all 5000 apps", filtered.count == 5000)
    check("lazy smoke: filter excludes the disabled source's app",
          !filtered.contains { $0.bundleID == "com.test.hidden" })
    check("lazy smoke: first app present", filtered.contains { $0.bundleID == "com.test.app0" })
    check("lazy smoke: last app present", filtered.contains { $0.bundleID == "com.test.app4999" })
    check("lazy smoke: filter completes in under 5 s", filterElapsed < 5)
    cleanTree()
}

// MARK: - Summary

print("BruStoresV105HostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

// BrewStoresHostTest.swift
//
// BrewStore v1.0.3 host test — BruLibraryStore.shouldMove +
// BruSourceStore.refreshAll parallelism.
//
// Wired into run-host-tests.sh; validated 31/31 against the real
// app source (2026-12-05/06). The one app fix it needed was
// `nonisolated static func shouldMove` in BrewStores.swift
// (BrewStores.swift:554 — `importIPA` calls the MainActor-isolated
// `BruLibraryStore.shouldMove` from inside a `Task.detached`
// closure; swift-6.4.1 rejects this in every language mode).
// That fix has landed.
//
// The test compiles the real BrewStores.swift (with the test-only
// CombineStub module + BruStoresStubs.swift for the Security /
// signing-engine types and the two URL security-scope methods
// that cannot compile on Linux — see BruStoresStubs.swift) plus
// the real BrewModels, BrewSigningModels, BrewSigningOptions,
// BrewDownloader, BrewSourceParser, BrewAPTParser, BrewURLCodes,
// ZipArchive and ZipInflate, and the test-only LoopbackTestServer
// helper.
//
// Run (from host-tests/):
//   ./run-host-tests.sh
//
// Checks:
//   (f) shouldMove: Downloads/ source -> move; Files-app /
//       outside-sandbox source -> copy; the Downloads dir itself
//       and lookalike siblings (Downloads2) -> copy.
//   (4) refreshAll: two loopback sources, slow first in the list —
//       the fast source's result must publish while the slow one
//       is still fetching (per-source refreshingIDs independence),
//       and both must land parsed with no error.
//
// NOTE on disk side effects: BruSourceStore.init creates
// Documents/BrewStore/ (BruPaths.ensureDirectories) and writes
// sources.json. On Linux that is /root/Documents/BrewStore.
// The refreshAll section runs ONLY when that directory does not
// already exist (no real user data to disturb) and deletes the
// whole tree it created afterwards. When it already exists the
// section is skipped, never failed.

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
let downloads = BruPaths.downloadsURL
let root = BruPaths.rootURL

// MARK: - (f) shouldMove

check("shouldMove Downloads file -> true",
      BruLibraryStore.shouldMove(sourceURL: downloads.appendingPathComponent("App.ipa")))
check("shouldMove Downloads nested file -> true",
      BruLibraryStore.shouldMove(sourceURL: downloads.appendingPathComponent("sub/App.ipa")))
check("shouldMove Downloads dir itself -> false",
      !BruLibraryStore.shouldMove(sourceURL: downloads))
check("shouldMove Downloads dir with trailing slash -> false",
      !BruLibraryStore.shouldMove(sourceURL: downloads.appendingPathComponent("")))
check("shouldMove Downloads2 sibling -> false",
      !BruLibraryStore.shouldMove(sourceURL: root.appendingPathComponent("Downloads2/App.ipa")))
check("shouldMove DownloadsBackup sibling -> false",
      !BruLibraryStore.shouldMove(sourceURL: root.appendingPathComponent("DownloadsBackup/App.ipa")))
check("shouldMove /tmp file -> false",
      !BruLibraryStore.shouldMove(sourceURL: URL(fileURLWithPath: "/tmp/App.ipa")))
check("shouldMove Files-app path -> false",
      !BruLibraryStore.shouldMove(sourceURL: URL(fileURLWithPath:
        "/private/var/mobile/Containers/Data/Application/1234-ABCD/Documents/App.ipa")))
check("shouldMove https URL -> false",
      !BruLibraryStore.shouldMove(sourceURL: URL(string: "https://example.com/App.ipa")!))
check("shouldMove dot-dot path standardised into Downloads -> true",
      BruLibraryStore.shouldMove(sourceURL: downloads.appendingPathComponent("../Downloads/App.ipa")))
check("shouldMove dot path inside Downloads -> true",
      BruLibraryStore.shouldMove(sourceURL: downloads.appendingPathComponent("./App.ipa")))
check("shouldMove Apps dir file -> false",
      !BruLibraryStore.shouldMove(sourceURL: BruPaths.appsURL.appendingPathComponent("App.ipa")))

// MARK: - (4) refreshAll parallelism (loopback sources)

let rootExistedBefore = fm.fileExists(atPath: root.path)
if rootExistedBefore {
    print("SKIP refreshAll: \(root.path) already exists (real data present); not touching it")
} else {
    await runRefreshAllParallelTest()
}

func sourceJSON(name: String, identifier: String, appName: String,
                bundleID: String, base: URL) -> Data {
    let json = """
    {
      "bruStoreVersion": 1,
      "name": "\(name)",
      "identifier": "\(identifier)",
      "apps": [
        {
          "name": "\(appName)",
          "bundleID": "\(bundleID)",
          "developerName": "Test Dev",
          "version": "1.0",
          "downloadURL": "\(base.absoluteString)/\(appName).ipa"
        }
      ]
    }
    """
    return Data(json.utf8)
}

@MainActor
func runRefreshAllParallelTest() async {
    let server = LoopbackTestServer()
    // Slow first: a sequential refreshAll would publish the fast
    // source only after the 2 s slow fetch. Parallel publishes it
    // while the slow fetch is still in flight.
    server.setHandler(path: "/slow.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: sourceJSON(name: "Slow Source", identifier: "test.slow",
                             appName: "SlowApp", bundleID: "com.test.slow",
                             base: server.baseURL),
            delay: 2.0)
    }
    server.setHandler(path: "/fast.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: sourceJSON(name: "Fast Source", identifier: "test.fast",
                             appName: "FastApp", bundleID: "com.test.fast",
                             base: server.baseURL))
    }
    do {
        try server.start()
    } catch {
        check("refreshAll server starts", false)
        return
    }
    let base = server.baseURL

    let store = await MainActor.run { BruSourceStore() }
    // v1.0.5: no built-in sources ship any more (the old CyPwn
    // built-in was removed; v1.0.12 also removed the load-time
    // filter, so a stored CyPwn row now loads like any other —
    // covered in BruStoresV105HostTest section (4)).
    // The store starts empty, so this test never leaves loopback.
    await MainActor.run {
        check("store starts empty (no built-in sources in v1.0.5)", store.sources.isEmpty)
        let slow = BruSource(
            id: "slow-id", name: "Slow", identifier: "test.slow",
            urlString: base.appendingPathComponent("slow.json").absoluteString,
            iconURL: nil, subtitle: "", format: .unknown, isEnabled: true,
            apps: [], tweaks: [], lastRefresh: nil, errorMessage: nil)
        let fast = BruSource(
            id: "fast-id", name: "Fast", identifier: "test.fast",
            urlString: base.appendingPathComponent("fast.json").absoluteString,
            iconURL: nil, subtitle: "", format: .unknown, isEnabled: true,
            apps: [], tweaks: [], lastRefresh: nil, errorMessage: nil)
        store.addSource(from: slow)
        store.addSource(from: fast)
        check("slow source listed first", store.sources.first?.id == "slow-id")
        check("both loopback sources added", store.sources.count == 2)
    }

    // Poller: sample every 100 ms while refreshAll runs. The
    // parallelism proof is observing the fast source refreshed
    // while the slow one is still in refreshingIDs.
    var sawFastDoneWhileSlowRefreshing = false
    let poller = Task {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let (fastDone, slowRefreshing) = await MainActor.run {
                (store.source(id: "fast-id")?.lastRefresh != nil,
                 store.refreshingIDs.contains("slow-id"))
            }
            if fastDone && slowRefreshing {
                sawFastDoneWhileSlowRefreshing = true
            }
        }
    }

    let started = Date()
    await store.refreshAll()
    let elapsed = Date().timeIntervalSince(started)
    poller.cancel()

    await MainActor.run {
        let fast = store.source(id: "fast-id")
        let slow = store.source(id: "slow-id")
        check("fast source refreshed", fast?.lastRefresh != nil)
        check("slow source refreshed", slow?.lastRefresh != nil)
        check("fast source has no error", fast?.errorMessage == nil)
        check("slow source has no error", slow?.errorMessage == nil)
        checkEqual("fast source parsed name", fast?.name, "Fast Source")
        checkEqual("slow source parsed name", slow?.name, "Slow Source")
        checkEqual("fast source format", fast?.format, .bruStore)
        checkEqual("slow source format", slow?.format, .bruStore)
        checkEqual("fast source parsed 1 app", fast?.apps.count, 1)
        checkEqual("slow source parsed 1 app", slow?.apps.count, 1)
        checkEqual("fast app bundle ID", fast?.apps.first?.bundleID, "com.test.fast")
        checkEqual("slow app bundle ID", slow?.apps.first?.bundleID, "com.test.slow")
        check("refreshingIDs empty after refreshAll", store.refreshingIDs.isEmpty)
    }
    check("fast published while slow still fetching (parallel)",
          sawFastDoneWhileSlowRefreshing)
    check("refreshAll finished in under 5 s (slow fetch is 2 s)", elapsed < 5)

    server.stop()
    // Remove the whole tree this test created under Documents/.
    try? fm.removeItem(at: root)
    check("refreshAll test data dir cleaned up", !fm.fileExists(atPath: root.path))
    // /root/Documents itself did not exist before the test either;
    // remove it again when the store's ensureDirectories created it
    // and it is now empty.
    let documents = BruPaths.documentsURL
    if let contents = try? fm.contentsOfDirectory(atPath: documents.path), contents.isEmpty {
        try? fm.removeItem(at: documents)
    }
}

// MARK: - Summary

print("BrewStoresHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

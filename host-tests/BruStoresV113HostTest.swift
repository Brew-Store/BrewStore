// BruStoresV113HostTest.swift
//
// BrewStore v1.1.0 host test — parent-forwards-child proof (Worker A).
//
// THE BUG (Devon, 2026-12-06): adding a source does not update the
// Today tab without a restart, and source toggles do not visibly
// flip until a restart (which then shows the right state).
//
// SUSPECTED ROOT CAUSE: `BrewStoreState` holds its child stores
// (`sources`, `tweaks`, `library`, `certificates`) as plain `let`
// properties with no objectWillChange forwarding. Every view
// observes only `state` via @EnvironmentObject and reads THROUGH
// it (`state.sources.allApps`, `state.library.apps`, ...). When a
// child store's @Published property changes, only the CHILD emits;
// the parent never does, so no view re-renders. The VALUE still
// saves, which is why a restart shows the correct state.
//
// THE PROOF (this file): subscribe to `state.objectWillChange`
// AND to each child store's objectWillChange, mutate each child,
// and assert the parent emitted. Every mutation asserts TWO
// things: the child emitted (>= 1) AND the parent forwarded
// exactly the child's emissions (parent delta == child delta).
// The second half is also the no-double-fire check: one child
// emission must produce exactly one parent emission. A no-op
// mutation asserts the opposite: zero emissions on both.
//
// The test MUST FAIL on v1.0.12 code (parent delta 0 everywhere)
// and PASS after the v1.1.0 forwarding fix. It is written
// against the UNMODIFIED v1.0.12 tree first; see BUILD-NOTES.md
// for the failing output.
//
// COVERAGE (each child store, each op the queue requires):
//   sources: add (sync + via fetch), toggle off/on, refresh,
//     remove, no-op toggle.
//   library: Get-completion upsert (importIPA, the exact call
//     TodayView's download completion makes), file-import upsert
//     (handleOpenURL .ipa branch -> importIPA with sourceName
//     "Files"), signed upsert (handleSigned), delete (removeApp).
//   tweaks: add (repo), toggle, remove.
//   certificates: addSignedApp, deleteSignedApp, setDefault,
//     deleteCertificate (seeded from a certificates.json fixture,
//     because importCertificate needs the Keychain — see
//     BruStoresStubs.swift for the stub's documented deviation).
//   Today regression: after a toggle OFF, `state.sources.allApps`
//     (the exact read TodayView renders) drops the source's apps
//     AND the parent emitted — value and notification together.
//
// HOST HARNESS NOTE (v1.1.0): the pre-v1.1.0 CombineStub could
// NOT observe objectWillChange at all — `send()` was a no-op and
// there was no `.sink`, and `@Published` never emitted. The stub
// was therefore extended first (real per-instance subscriber
// boxes, `sink` + `AnyCancellable`, @Published emitting on set —
// verified against real Combine semantics by a standalone probe:
// assign, in-place append, didSet, manual send, drop-cancels).
// The app code under test is untouched by that change: on iOS
// the real Combine provides the same API, and the forwarding fix
// uses only standard Combine (`sink` + `store(in:)`).
//
// Compiles the REAL BrewStores.swift (with the test-only Combine
// module + BruStoresStubs.swift, as in BruStoresV112HostTest.swift)
// plus the real BrewModels, BrewSigningModels, BrewSigningOptions,
// BrewDownloader, BrewSourceParser, BrewAPTParser, BrewURLCodes,
// ZipArchive and ZipInflate, and the test-only LoopbackTestServer
// helper.
//
// Run (from host-tests/):
//   ./run-host-tests.sh
//
// NOTE on disk side effects: same guard as BruStoresV105HostTest —
// the whole test runs ONLY when neither Documents/BrewStore/ nor
// the legacy Documents/BruStore/ exists yet and deletes the whole
// tree it creates afterwards. When either already exists the test
// SKIPs (prints SKIP, exits 0), never failing on real user data.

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
    // /root/Documents itself did not exist before the test either;
    // remove it again when it is now empty.
    let documents = BruPaths.documentsURL
    if let contents = try? fm.contentsOfDirectory(atPath: documents.path), contents.isEmpty {
        try? fm.removeItem(at: documents)
    }
}

/// Reference-type counter so @Sendable sink closures and
/// MainActor.run closures can share one count without capturing a
/// mutable local (Swift 6 rejects that capture).
final class Counter: @unchecked Sendable {
    var value = 0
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

func makeSigned(displayName: String, bundleID: String, signedFileName: String) -> BruSignedApp {
    BruSignedApp(
        id: UUID().uuidString, displayName: displayName, bundleID: bundleID,
        version: "2.0", signedFileName: signedFileName,
        certificateID: "cert-1", certificateName: "Test Cert",
        engineUsed: "Built-in Swift signer",
        signedDate: Date(timeIntervalSince1970: 1_500_000),
        profileExpirationDate: Date(timeIntervalSince1970: 2_000_000))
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

if !diskUsable {
    print("SKIP BruStoresV113HostTest: Documents tree already exists (real data present); not touching it")
} else if let fixtures = ProcessInfo.processInfo.environment["BRU_FIXTURES"] {
    let fixtureIPA = URL(fileURLWithPath: fixtures).appendingPathComponent("race.ipa")
    if !fm.fileExists(atPath: fixtureIPA.path) {
        print("SKIP BruStoresV113HostTest: race.ipa fixture missing at \(fixtureIPA.path)")
    } else {
        // Seed certificates.json BEFORE the state is created: the
        // shared BruCertificateStore loads it in init(), so the
        // seeded certificate is present for setDefault /
        // deleteCertificate below. (importCertificate itself needs
        // the Keychain and is not host-testable — see
        // BruStoresStubs.swift.)
        let seedCert = BruCertificate(
            id: "v113-cert", nickname: "Test Cert", profileName: "Test Profile",
            teamName: "Test Team", teamIdentifier: "TEAMID", bundlePattern: "*",
            expirationDate: Date(timeIntervalSinceNow: 86400 * 30), isDefault: false,
            p12FileName: "cert.p12", provisionFileName: "profile.mobileprovision")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        if let certData = try? JSONEncoder().encode([seedCert]) {
            try? certData.write(to: root.appendingPathComponent("certificates.json"), options: .atomic)
        }

        let state = await MainActor.run { BrewStoreState() }
        let parentCounter = Counter()
        let sourcesCounter = Counter()
        let tweaksCounter = Counter()
        let libraryCounter = Counter()
        let certsCounter = Counter()
        // Retained for the test's lifetime: a dropped AnyCancellable
        // unregisters (real Combine behaviour, mirrored by the stub),
        // so these MUST be held or every subscription silently dies.
        var cancellables = Set<AnyCancellable>()

        // Let the init Task (reconcileLibrary) finish before any
        // baseline is taken, so its emissions cannot land inside a
        // measured window. Reconcile is throttled to 30 s after its
        // first run, so nothing else emits in the background later.
        try? await Task.sleep(nanoseconds: 1_500_000_000)

        // Subscribe to the parent AND to each child, exactly the
        // way a SwiftUI view observes `state` — only the parent.
        // (The child subscriptions exist only to count what the
        // parent must forward; the app never subscribes to children.)
        let cParent = await MainActor.run {
            state.objectWillChange.sink { parentCounter.value += 1 }
        }
        cParent.store(in: &cancellables)
        let cSources = await MainActor.run {
            state.sources.objectWillChange.sink { sourcesCounter.value += 1 }
        }
        cSources.store(in: &cancellables)
        let cTweaks = await MainActor.run {
            state.tweaks.objectWillChange.sink { tweaksCounter.value += 1 }
        }
        cTweaks.store(in: &cancellables)
        let cLibrary = await MainActor.run {
            state.library.objectWillChange.sink { libraryCounter.value += 1 }
        }
        cLibrary.store(in: &cancellables)
        let cCerts = await MainActor.run {
            state.certificates.objectWillChange.sink { certsCounter.value += 1 }
        }
        cCerts.store(in: &cancellables)

        /// The core proof assertion, run around ONE child mutation:
        /// the child must have emitted (>= 1), and the parent must
        /// have forwarded exactly the child's emissions — no fewer
        /// (the bug: 0) and no more (double-fire).
        func expectForwarded(_ name: String, child: Counter, action: () async -> Void) async {
            let c0 = child.value
            let p0 = parentCounter.value
            await action()
            let cd = child.value - c0
            let pd = parentCounter.value - p0
            check("\(name): child store emitted", cd >= 1)
            check("\(name): parent forwarded each child emission exactly once (child +\(cd), parent +\(pd))",
                  pd == cd && cd >= 1)
        }

        // MARK: - (1) Sources: add / toggle / refresh / remove / no-op

        let srcID = "v113-src"
        await expectForwarded("sources add", child: sourcesCounter) {
            await MainActor.run {
                state.sources.addSource(from: makeSource(
                    id: srcID, name: "V113 Repo", identifier: "test.v113",
                    urlString: "https://example.com/v113.json", isEnabled: true))
            }
        }
        check("sources add: value landed",
              await MainActor.run { state.sources.source(id: srcID) } != nil)

        await expectForwarded("sources toggle OFF", child: sourcesCounter) {
            await MainActor.run { state.sources.setEnabled(id: srcID, isEnabled: false) }
        }
        check("sources toggle OFF: value landed",
              await MainActor.run { state.sources.source(id: srcID)?.isEnabled } == false)

        // No-op: setting the value it already has must emit NOTHING
        // on either side (a fix that over-emits would fail here).
        do {
            let c0 = sourcesCounter.value
            let p0 = parentCounter.value
            await MainActor.run { state.sources.setEnabled(id: srcID, isEnabled: false) }
            check("sources no-op toggle: child emitted nothing", sourcesCounter.value == c0)
            check("sources no-op toggle: parent emitted nothing", parentCounter.value == p0)
        }

        await expectForwarded("sources toggle ON", child: sourcesCounter) {
            await MainActor.run { state.sources.setEnabled(id: srcID, isEnabled: true) }
        }

        // Refresh over the loopback server: add via fetch, then a
        // second fetch via refreshSource — both must forward.
        let server = LoopbackTestServer()
        server.setHandler(path: "/v113-repo.json") { _ in
            LoopbackTestServer.Response(
                status: 200, reason: "OK",
                headers: ["Content-Type": "application/json"],
                body: Data(repoJSON(name: "V113 Repo", identifier: "test.v113",
                                    appBundleID: "com.test.v113app", base: server.baseURL).utf8))
        }
        do {
            try server.start()
            let repoURL = server.baseURL.appendingPathComponent("v113-repo.json").absoluteString
            await expectForwarded("sources add via fetch", child: sourcesCounter) {
                await state.sources.addSource(urlString: repoURL)
            }
            let fetchedID = await MainActor.run { state.sources.sources.first { $0.urlString == repoURL }?.id } ?? ""
            check("sources add via fetch: value landed with parsed app",
                  await MainActor.run { state.sources.source(id: fetchedID)?.apps.map { $0.bundleID } } == ["com.test.v113app"])
            await expectForwarded("sources refresh", child: sourcesCounter) {
                await state.sources.refreshSource(id: fetchedID)
            }
            check("sources refresh: app still there after refresh",
                  await MainActor.run { state.sources.source(id: fetchedID)?.apps.count } == 1)
            await expectForwarded("sources remove (fetched)", child: sourcesCounter) {
                await MainActor.run { state.sources.removeSource(id: fetchedID) }
            }
            server.stop()
        } catch {
            check("sources refresh: loopback server started", false)
        }

        await expectForwarded("sources remove", child: sourcesCounter) {
            await MainActor.run { state.sources.removeSource(id: srcID) }
        }
        check("sources remove: value landed",
              await MainActor.run { state.sources.source(id: srcID) } == nil)

        // MARK: - (2) Today regression: toggle moves allApps AND emits

        let todaySrcID = "v113-today"
        let todayApp1 = makeApp(name: "Today One", bundleID: "com.test.today1")
        let todayApp2 = makeApp(name: "Today Two", bundleID: "com.test.today2")
        await MainActor.run {
            state.sources.addSource(from: makeSource(
                id: todaySrcID, name: "Today Repo", identifier: "test.today",
                urlString: "https://example.com/today.json", isEnabled: true,
                apps: [todayApp1, todayApp2]))
        }
        check("today: apps visible while source enabled",
              await MainActor.run { state.sources.allApps.map { $0.bundleID }.sorted() }
                == ["com.test.today1", "com.test.today2"])
        await expectForwarded("today: toggle OFF", child: sourcesCounter) {
            await MainActor.run { state.sources.setEnabled(id: todaySrcID, isEnabled: false) }
        }
        check("today: toggle OFF drops the source's apps from allApps (value)",
              await MainActor.run { state.sources.allApps }.isEmpty)
        await expectForwarded("today: toggle ON", child: sourcesCounter) {
            await MainActor.run { state.sources.setEnabled(id: todaySrcID, isEnabled: true) }
        }
        check("today: toggle ON brings the source's apps back into allApps (value)",
              await MainActor.run { state.sources.allApps.count } == 2)
        await MainActor.run { state.sources.removeSource(id: todaySrcID) }

        // MARK: - (3) Library: Get completion, file import, upsert, delete

        // Get-completion upsert: the exact call TodayView's download
        // completion makes after BruDownloader finishes
        // (TodayView.swift:300 and :475). The download step itself
        // is covered by BruDownloaderHostTest; here we prove the
        // completion's store mutation forwards to the parent, so
        // the Apps tab shows the app at once.
        try? fm.createDirectory(at: BruPaths.downloadsURL, withIntermediateDirectories: true)
        let getDest = BruPaths.downloadsURL.appendingPathComponent("get-\(UUID().uuidString).ipa")
        try? fm.copyItem(at: fixtureIPA, to: getDest)
        var getAppID = ""
        do {
            let imported = try await state.library.importIPA(fileURL: getDest, sourceName: "Test Source")
            getAppID = imported.id
            check("library Get upsert: value landed",
                  await MainActor.run { state.library.app(id: imported.id) } != nil)
        } catch {
            check("library Get upsert: importIPA succeeds", false)
        }
        // The import above already ran; measure the forwarding on a
        // second, identical Get-completion import so the assertion
        // wraps the mutation itself.
        let getDest2 = BruPaths.downloadsURL.appendingPathComponent("get-\(UUID().uuidString).ipa")
        try? fm.copyItem(at: fixtureIPA, to: getDest2)
        await expectForwarded("library Get-completion upsert (importIPA)", child: libraryCounter) {
            do {
                _ = try await state.library.importIPA(fileURL: getDest2, sourceName: "Test Source")
            } catch {
                // expectForwarded's child-emitted check fails below;
                // do not swallow the error silently.
                check("library Get upsert: importIPA succeeds", false)
            }
        }

        // File-import upsert: the .ipa branch of handleOpenURL
        // (BrewStores.swift:1427) — stage + importIPA with
        // sourceName "Files". The call returns at once and does
        // the work on a Task, so poll until the app appears, then
        // check the forwarding delta across the whole window.
        let fileDest = BruPaths.downloadsURL.appendingPathComponent("file-\(UUID().uuidString).ipa")
        try? fm.copyItem(at: fixtureIPA, to: fileDest)
        do {
            let c0 = libraryCounter.value
            let p0 = parentCounter.value
            let beforeCount = await MainActor.run { state.library.apps.count }
            let claimed = await MainActor.run { state.handleOpenURL(fileDest) }
            check("library file import: handleOpenURL claims the .ipa", claimed)
            var appeared = false
            for _ in 0..<100 {
                if await MainActor.run { state.library.apps.count } > beforeCount { appeared = true; break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            check("library file import: app appears in the library", appeared)
            let fileApp = await MainActor.run { state.library.apps.first { $0.sourceName == "Files" } }
            check("library file import: came through the Files branch (sourceName)",
                  fileApp?.sourceName == "Files")
            let cd = libraryCounter.value - c0
            let pd = parentCounter.value - p0
            check("library file import: child store emitted", cd >= 1)
            check("library file import: parent forwarded each child emission exactly once (child +\(cd), parent +\(pd))",
                  pd == cd && cd >= 1)
        }

        // Signed upsert via handleSigned (signing sheet completion).
        await expectForwarded("library signed upsert (handleSigned)", child: libraryCounter) {
            await MainActor.run {
                state.handleSigned(
                    libraryApp: nil,
                    result: BruSignEngine.Result(
                        signedIPAURL: fixtureIPA,
                        signedApp: makeSigned(displayName: "Signed App", bundleID: "com.test.signed",
                                              signedFileName: "signed-\(UUID().uuidString).ipa"),
                        engineUsed: "test"))
            }
        }
        check("library signed upsert: value landed",
              await MainActor.run { state.library.apps.contains { $0.bundleID == "com.test.signed" } })

        // Delete the Get-imported app.
        if !getAppID.isEmpty {
            let id = getAppID
            await expectForwarded("library delete (removeApp)", child: libraryCounter) {
                await MainActor.run { state.library.removeApp(id: id) }
            }
            check("library delete: value landed",
                  await MainActor.run { state.library.app(id: id) } == nil)
        } else {
            check("library delete: Get import produced an id to delete", false)
        }

        // MARK: - (4) Tweaks: add / toggle / remove

        let tweak = makeTweak(name: "V113 Tweak", bundleID: "com.test.v113tweak")
        await expectForwarded("tweaks add (repo)", child: tweaksCounter) {
            await MainActor.run { state.tweaks.addRepoTweak(tweak) }
        }
        check("tweaks add: value landed",
              await MainActor.run { state.tweaks.tweak(id: tweak.id) } != nil)
        await expectForwarded("tweaks toggle OFF", child: tweaksCounter) {
            await MainActor.run { state.tweaks.setEnabled(id: tweak.id, isEnabled: false) }
        }
        check("tweaks toggle OFF: value landed",
              await MainActor.run { state.tweaks.tweak(id: tweak.id)?.isEnabled } == false)
        await expectForwarded("tweaks remove", child: tweaksCounter) {
            await MainActor.run { state.tweaks.removeTweak(id: tweak.id) }
        }
        check("tweaks remove: value landed",
              await MainActor.run { state.tweaks.tweak(id: tweak.id) } == nil)

        // MARK: - (5) Certificates: signed apps + the seeded certificate

        check("certificates: seeded certificate loaded",
              await MainActor.run { state.certificates.certificate(id: "v113-cert") } != nil)

        let signed = makeSigned(displayName: "Cert App", bundleID: "com.test.certapp",
                                signedFileName: "cert-\(UUID().uuidString).ipa")
        await expectForwarded("certificates addSignedApp", child: certsCounter) {
            await MainActor.run { state.certificates.addSignedApp(signed) }
        }
        check("certificates addSignedApp: value landed",
              await MainActor.run { state.certificates.signedApps.contains { $0.id == signed.id } })
        await expectForwarded("certificates deleteSignedApp", child: certsCounter) {
            await MainActor.run { state.certificates.deleteSignedApp(signed) }
        }
        check("certificates deleteSignedApp: value landed",
              await MainActor.run { !state.certificates.signedApps.contains { $0.id == signed.id } })

        let seeded = await MainActor.run { state.certificates.certificate(id: "v113-cert") }!
        await expectForwarded("certificates setDefault", child: certsCounter) {
            await MainActor.run { state.certificates.setDefault(seeded) }
        }
        check("certificates setDefault: value landed",
              await MainActor.run { state.certificates.certificate(id: "v113-cert")?.isDefault } == true)
        await expectForwarded("certificates deleteCertificate", child: certsCounter) {
            await MainActor.run { state.certificates.deleteCertificate(seeded) }
        }
        check("certificates deleteCertificate: value landed",
              await MainActor.run { state.certificates.certificate(id: "v113-cert") } == nil)

        cleanTree()
    }
} else {
    print("SKIP BruStoresV113HostTest: BRU_FIXTURES not set")
}

// MARK: - Summary

print("BruStoresV113HostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

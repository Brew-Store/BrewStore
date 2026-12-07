// BruTipaHostTest.swift
//
// BrewStore v1.1.2 host test — .tipa file support (Worker A).
//
// A `.tipa` is a TrollStore package: a zip identical in structure
// to an `.ipa`, distinguished only by extension. The app must treat
// `.tipa` exactly like `.ipa` everywhere in logic — import, parse,
// sign-input, install, library, reconcile, download naming — while
// keeping the `.tipa` extension as-is (never renaming to `.ipa`).
//
// COVERAGE:
//   §1 Central helper (pure): accepts ipa/tipa in all case variants
//      (URL, bare filename, path, URL string with query/fragment),
//      rejects non-packages; downloadFileName keeps a .tipa name and
//      falls back to "<bundleID>-<version>.ipa" otherwise; the
//      one-place proof — the accepted set IS the `extensions` list,
//      so a new extension is a one-line change there.
//   §2 APT parser (pure): a Filename ending .tipa / .TIPA becomes a
//      BruApp (not a tweak); .ipa still an app; .deb/.dylib still
//      tweaks.
//   §3 Source proof (read-only): every production logic site routes
//      through BruInstallablePackage — no remaining `== "ipa"`,
//      `hasSuffix(".ipa")` or `case "ipa":` gates in the logic
//      files, and the download sites call downloadFileName.
//   §4 Disk: import a .tipa -> library record keeps the .tipa name
//      + plist name/bundleID/version -> fresh store (relaunch)
//      still loads it -> reconcile keeps it.
//   §5 Disk: the open-URL router claims a .tipa (and .TIPA) file and
//      imports it as a Files app with its .tipa name.
//   §6 Disk: reconcile picks up signed .tipa orphans in Signed/
//      (and still picks up .ipa orphans, and ignores non-packages).
//   §7 Disk: Get from a source whose download URL ends in .tipa —
//      loopback repo + .tipa bytes, downloaded under the helper's
//      name, imported into the library with the .tipa name.
//   §8 Disk: BruIpaInfo.read / iconData on a .tipa file return the
//      plist name/bundleID/version + icon — the zip/info/icon
//      readers take a file URL and never gate on the extension.
//
// Compiles the REAL BrewModels.swift, BrewSigningModels.swift,
// BrewSigningOptions.swift, ZipArchive.swift, ZipInflate.swift,
// BrewDownloader.swift, BrewPayment.swift, BrewSourceParser.swift,
// BrewAPTParser.swift, BrewURLCodes.swift, BrewStores.swift and
// Shared/BrewScopedFile.swift (with the test-only Combine module +
// BruStoresStubs.swift + LoopbackTestServer), like
// BruStoresV109HostTest.swift. The .tipa fixture is the same zip
// bytes as the small .ipa fixture: the runner generates race.ipa
// with make-small-ipa.py into $BRU_FIXTURES and this test copies
// it to race.tipa (a .tipa IS an .ipa zip with a different name).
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

func makeLibraryApp(id: String, name: String, bundleID: String, fileName: String,
                    isSigned: Bool = false) -> BruLibraryApp {
    BruLibraryApp(
        id: id, name: name, bundleID: bundleID, version: "1.0",
        fileName: fileName, isSigned: isSigned, expiryDate: nil,
        iconFileName: nil, dateAdded: Date(timeIntervalSince1970: 1_000_000),
        sourceName: "Test", selectedTweakIDs: [], signingOptions: nil)
}

/// The .tipa fixture: the race.ipa bytes under a .tipa name, in a
/// fresh temp dir. Nil when BRU_FIXTURES is unset or race.ipa is
/// missing (disk sections skip, like the V109 race test).
func tipaFixture() -> URL? {
    guard let fixtures = ProcessInfo.processInfo.environment["BRU_FIXTURES"] else { return nil }
    let ipa = URL(fileURLWithPath: fixtures).appendingPathComponent("race.ipa")
    guard fm.fileExists(atPath: ipa.path) else { return nil }
    let dir = fm.temporaryDirectory.appendingPathComponent("bru-tipa-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let tipa = dir.appendingPathComponent("race.tipa")
    guard (try? fm.copyItem(at: ipa, to: tipa)) != nil else { return nil }
    return tipa
}

/// Small BrewStore-format repo JSON served by the loopback server.
func repoJSON(name: String, identifier: String, appBundleID: String, base: URL, downloadSuffix: String) -> String {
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
          "downloadURL": "\(base.absoluteString)/\(appBundleID).\(downloadSuffix)"
        }
      ]
    }
    """
}

// MARK: - §1 Central helper (pure, no disk)

do {
    // The one-place list.
    checkEqual("helper: extensions list is exactly [ipa, tipa]",
               BruInstallablePackage.extensions, ["ipa", "tipa"])
    checkEqual("helper: default extension is ipa",
               BruInstallablePackage.defaultExtension, "ipa")

    // Accepted: every case variant, as URL, bare filename, path,
    // and URL string (query / fragment must not leak in).
    for ext in ["ipa", "tipa", "IPA", "TIPA", "IpA", "TiPa"] {
        check("helper: URL accepts .\(ext)",
              BruInstallablePackage.isInstallablePackage(URL(string: "https://example.com/app.\(ext)")!))
        check("helper: bare filename accepts .\(ext)",
              BruInstallablePackage.isInstallablePackage("app.\(ext)"))
        check("helper: path accepts .\(ext)",
              BruInstallablePackage.isInstallablePackage("/some/dir/My App.\(ext)"))
        check("helper: URL string with query accepts .\(ext)",
              BruInstallablePackage.isInstallablePackage("https://example.com/app.\(ext)?token=abc&x=1"))
        check("helper: URL string with fragment accepts .\(ext)",
              BruInstallablePackage.isInstallablePackage("https://example.com/app.\(ext)#section"))
    }
    // packageExtension itself.
    checkEqual("helper: packageExtension lowercases",
               BruInstallablePackage.packageExtension(of: "App.TIPA"), "tipa")
    checkEqual("helper: packageExtension of a URL strips the query",
               BruInstallablePackage.packageExtension(of: URL(string: "https://example.com/app.tipa?token=1")!), "tipa")
    checkEqual("helper: packageExtension of a URL with no package name is empty",
               BruInstallablePackage.packageExtension(of: URL(string: "https://example.com/download?file=app.tipa")!), "")

    // Rejected: other extensions, lookalikes, missing extension,
    // a bare extension as a hidden filename, and empty input.
    for name in ["app.deb", "app.zip", "app.dylib", "app.app", "app.apk",
                 "app.ipa.backup", "app.tipa.zip", "app", "app.",
                 ".tipa", ".ipa", "", "app.ipa2", "app.xtipa"] {
        check("helper: rejects '\(name)'", !BruInstallablePackage.isInstallablePackage(name))
    }
    check("helper: rejects a non-package URL",
          !BruInstallablePackage.isInstallablePackage(URL(string: "https://example.com/app.deb")!))
    check("helper: rejects a query-only .tipa (no package in the path)",
          !BruInstallablePackage.isInstallablePackage(URL(string: "https://example.com/download?file=app.tipa")!))

    // One-place proof: the accepted set IS the extensions list —
    // every listed extension is accepted and nothing else is.
    // Adding an extension to `extensions` is the whole change.
    for ext in BruInstallablePackage.extensions {
        check("one-place: listed extension .\(ext) is accepted",
              BruInstallablePackage.isInstallablePackage("app.\(ext)"))
    }
    let unlisted = ["deb", "zip", "dylib", "app", "apk", "mobileprovision", "p12", "json"]
    check("one-place: no unlisted extension is accepted",
          unlisted.allSatisfy { !BruInstallablePackage.isInstallablePackage("app.\($0)") })

    // Download naming: the URL's own name when it is a package,
    // the "<bundleID>-<version>.ipa" default otherwise.
    let tipaURL = URL(string: "https://example.com/CoolApp-2.0.tipa")!
    checkEqual("download name: .tipa URL keeps its name",
               BruInstallablePackage.downloadFileName(for: tipaURL, bundleID: "com.test.cool", version: "2.0"),
               "CoolApp-2.0.tipa")
    checkEqual("download name: .TIPA URL keeps its name (case preserved)",
               BruInstallablePackage.downloadFileName(
                for: URL(string: "https://example.com/CoolApp-2.0.TIPA")!,
                bundleID: "com.test.cool", version: "2.0"),
               "CoolApp-2.0.TIPA")
    checkEqual("download name: .ipa URL keeps its name",
               BruInstallablePackage.downloadFileName(
                for: URL(string: "https://example.com/app-1.0.ipa")!,
                bundleID: "com.test.cool", version: "1.0"),
               "app-1.0.ipa")
    checkEqual("download name: .tipa URL with query keeps its name",
               BruInstallablePackage.downloadFileName(
                for: URL(string: "https://example.com/app.tipa?token=abc")!,
                bundleID: "com.test.cool", version: "1.0"),
               "app.tipa")
    checkEqual("download name: non-package URL falls back to bundle-version.ipa",
               BruInstallablePackage.downloadFileName(
                for: URL(string: "https://example.com/download?id=7")!,
                bundleID: "com.test.cool", version: "2.0"),
               "com.test.cool-2.0.ipa")
    checkEqual("download name: .deb URL falls back to bundle-version.ipa",
               BruInstallablePackage.downloadFileName(
                for: URL(string: "https://example.com/app.deb")!,
                bundleID: "com.test.cool", version: "2.0"),
               "com.test.cool-2.0.ipa")
    checkEqual("download name: root URL falls back to bundle-version.ipa",
               BruInstallablePackage.downloadFileName(
                for: URL(string: "https://example.com/")!,
                bundleID: "com.test.cool", version: "2.0"),
               "com.test.cool-2.0.ipa")
}

// MARK: - §2 APT parser (pure, no disk)

do {
    let base = URL(string: "https://apt.example.com/")!
    let packages = """
    Package: com.test.tipaapp
    Name: Tipa App
    Version: 1.0
    Section: Games
    Description: A TrollStore app
    Filename: pool/main/tipaapp_1.0.tipa
    Size: 12345

    Package: com.test.uptipa
    Name: Upper Tipa
    Version: 1.0
    Section: Games
    Description: Uppercase extension
    Filename: pool/main/uptipa_1.0.TIPA
    Size: 12345

    Package: com.test.ipaapp
    Name: Ipa App
    Version: 1.0
    Section: Games
    Description: Still an app
    Filename: pool/main/ipaapp_1.0.ipa
    Size: 12345

    Package: com.test.deb
    Name: Deb Tweak
    Version: 1.0
    Section: Tweaks
    Description: A deb
    Filename: pool/main/deb_1.0.deb
    Size: 12345

    Package: com.test.dylib
    Name: Dylib Tweak
    Version: 1.0
    Section: Tweaks
    Description: A dylib
    Filename: pool/main/inject.dylib
    Size: 12345

    """
    let (apps, tweaks) = BruAPTParser.parsePackages(packages, baseURL: base, sourceID: "apt", sourceName: "APT")
    checkEqual("APT: .tipa + .TIPA + .ipa all become apps (3)",
               apps.map { $0.bundleID }.sorted(),
               ["com.test.ipaapp", "com.test.tipaapp", "com.test.uptipa"])
    check("APT: .tipa app keeps its .tipa download URL",
          apps.first { $0.bundleID == "com.test.tipaapp" }?.downloadURL?.absoluteString.hasSuffix(".tipa") == true)
    check("APT: .TIPA app keeps its .TIPA download URL",
          apps.first { $0.bundleID == "com.test.uptipa" }?.downloadURL?.absoluteString.hasSuffix(".TIPA") == true)
    checkEqual("APT: .deb + .dylib stay tweaks (2)",
               tweaks.map { $0.bundleID }.sorted(),
               ["com.test.deb", "com.test.dylib"])
}

// MARK: - §3 Source proof: every logic site routes through the helper

do {
    let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
    let candidateRoots = [envRoot, "../", ".", "../../brustore"]
        .compactMap { $0 }
        .map { ($0 as NSString).expandingTildeInPath }
    var sourcesDir: String?
    for root in candidateRoots {
        let dir = (root as NSString).appendingPathComponent("Sources/BrewStore")
        if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("BrewModels.swift")) {
            sourcesDir = dir
            break
        }
    }
    check("source proof: Sources/BrewStore found (set $BRU_REPO or run from host-tests/)",
          sourcesDir != nil)
    if let sourcesDir {
        func read(_ relative: String) -> String? {
            let path = (sourcesDir as NSString).appendingPathComponent(relative)
            return try? String(contentsOfFile: path, encoding: .utf8)
        }
        // The central helper exists and lists both extensions.
        if let models = read("BrewModels.swift") {
            check("source: BrewModels defines BruInstallablePackage",
                  models.contains("enum BruInstallablePackage"))
            check("source: helper lists both extensions",
                  models.contains("static let extensions: [String] = [\"ipa\", \"tipa\"]"))
        } else {
            check("source: BrewModels.swift readable", false)
        }
        // Router + reconcile: helper used, no direct .ipa gates left.
        if let stores = read("Sources/BrewStores.swift") {
            check("source: BrewStores router uses the helper",
                  stores.contains("BruInstallablePackage.isInstallablePackage(url)"))
            check("source: BrewStores reconcile uses the helper",
                  stores.contains("BruInstallablePackage.isInstallablePackage(file)"))
            check("source: BrewStores has no hasSuffix(\".ipa\") left",
                  !stores.contains("hasSuffix(\".ipa\")"))
            check("source: BrewStores has no case \"ipa\": left",
                  !stores.contains("case \"ipa\":"))
            check("source: BrewStores has no 'Open .ipa failed' log left",
                  !stores.contains("Open .ipa failed"))
        } else {
            check("source: BrewStores.swift readable", false)
        }
        // APT parser: helper used, no direct .ipa gate left.
        if let apt = read("Sources/BrewAPTParser.swift") {
            check("source: BrewAPTParser uses the helper",
                  apt.contains("BruInstallablePackage.isInstallablePackage(filename)"))
            check("source: BrewAPTParser has no hasSuffix(\".ipa\") left",
                  !apt.contains("hasSuffix(\".ipa\")"))
        } else {
            check("source: BrewAPTParser.swift readable", false)
        }
        // Download naming: all three view sites call the helper,
        // none gates on pathExtension == "ipa" any more.
        for file in ["Views/TodayView.swift", "Views/BrewSourceDetailView.swift"] {
            if let text = read(file) {
                let calls = text.components(separatedBy: "BruInstallablePackage.downloadFileName(for:").count - 1
                let expected = file == "Views/TodayView.swift" ? 2 : 1
                checkEqual("source: \(file) calls downloadFileName (\(expected) sites)", calls, expected)
                check("source: \(file) has no pathExtension == \"ipa\" gate left",
                      !text.contains("pathExtension.lowercased() == \"ipa\""))
            } else {
                check("source: \(file) readable", false)
            }
        }
    }
}

// MARK: - §4 Disk: .tipa import round-trip (import -> library -> relaunch)

if !diskUsable {
    print("SKIP tipa import round-trip: Documents tree already exists (real data present); not touching it")
} else if let fixture = tipaFixture() {
    let lib = await MainActor.run { BruLibraryStore() }
    do {
        let imported = try await lib.importIPA(fileURL: fixture, sourceName: "TipaTest")
        check("import: .tipa imports without error", true)
        check("import: record keeps the .tipa file name",
              imported.fileName.hasSuffix(".tipa"))
        check("import: record name comes from the plist",
              imported.name == "Race App")
        check("import: record bundleID comes from the plist",
              imported.bundleID == "com.test.raceapp")
        check("import: record version comes from the plist",
              imported.version == "1.0")
        check("import: .tipa file exists on disk under Apps/",
              fm.fileExists(atPath: imported.fileURL.path))
        check("import: on-disk file name still ends .tipa",
              imported.fileURL.lastPathComponent.hasSuffix(".tipa"))
        // Relaunch: a fresh store loads library.json from disk.
        let relaunched = await MainActor.run { BruLibraryStore() }
        let reloaded = await MainActor.run { relaunched.apps }
        check("round-trip: .tipa app survives a relaunch",
              reloaded.contains { $0.id == imported.id })
        check("round-trip: relaunched record still ends .tipa",
              reloaded.first { $0.id == imported.id }?.fileName.hasSuffix(".tipa") == true)
        check("round-trip: library.json on disk names the .tipa file",
              (try? String(contentsOfFile: libraryFile.path, encoding: .utf8))?.contains(imported.fileName) == true)
        // Reconcile with the file present must keep it.
        await relaunched.reconcile(signedApps: [])
        let afterReconcile = await MainActor.run { relaunched.apps }
        check("round-trip: .tipa app survives a reconcile",
              afterReconcile.contains { $0.id == imported.id })
    } catch {
        check("import: .tipa import succeeds (\(error))", false)
    }
    cleanTree()
    try? fm.removeItem(at: fixture.deletingLastPathComponent())
} else {
    print("SKIP tipa import round-trip: BRU_FIXTURES not set or race.ipa missing")
}

// MARK: - §5 Disk: the open-URL router claims .tipa (and .TIPA)

if !diskUsable {
    print("SKIP tipa router: Documents tree already exists (real data present); not touching it")
} else if let fixture = tipaFixture() {
    let state = await MainActor.run { BrewStoreState() }
    // A .tipa in Downloads/, the way Files hands a file over.
    try? fm.createDirectory(at: BruPaths.downloadsURL, withIntermediateDirectories: true)
    let tipaDest = BruPaths.downloadsURL.appendingPathComponent("router-\(UUID().uuidString).tipa")
    try? fm.copyItem(at: fixture, to: tipaDest)
    let beforeCount = await MainActor.run { state.library.apps.count }
    let claimed = await MainActor.run { state.handleOpenURL(tipaDest) }
    check("router: handleOpenURL claims a .tipa file", claimed)
    var appeared = false
    for _ in 0..<100 {
        if (await MainActor.run { state.library.apps.count }) > beforeCount { appeared = true; break }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    check("router: .tipa app appears in the library", appeared)
    let routed = await MainActor.run { state.library.apps.first { $0.sourceName == "Files" } }
    check("router: .tipa import came through the Files branch",
          routed?.sourceName == "Files")
    check("router: routed record keeps the .tipa file name",
          routed?.fileName.hasSuffix(".tipa") == true)
    check("router: routed record has the plist name",
          routed?.name == "Race App")
    // Uppercase extension is claimed too.
    let upperDest = BruPaths.downloadsURL.appendingPathComponent("router-\(UUID().uuidString).TIPA")
    try? fm.copyItem(at: fixture, to: upperDest)
    let beforeUpper = await MainActor.run { state.library.apps.count }
    let claimedUpper = await MainActor.run { state.handleOpenURL(upperDest) }
    check("router: handleOpenURL claims a .TIPA file", claimedUpper)
    var appearedUpper = false
    for _ in 0..<100 {
        if (await MainActor.run { state.library.apps.count }) > beforeUpper { appearedUpper = true; break }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    check("router: .TIPA app appears in the library", appearedUpper)
    cleanTree()
    try? fm.removeItem(at: fixture.deletingLastPathComponent())
} else {
    print("SKIP tipa router: BRU_FIXTURES not set or race.ipa missing")
}

// MARK: - §6 Disk: reconcile picks up signed .tipa orphans

if !diskUsable {
    print("SKIP tipa reconcile orphans: Documents tree already exists (real data present); not touching it")
} else if let fixture = tipaFixture() {
    let lib = await MainActor.run { BruLibraryStore() }
    try? fm.createDirectory(at: BruPaths.signedURL, withIntermediateDirectories: true)
    try? fm.copyItem(at: fixture, to: BruPaths.signedURL.appendingPathComponent("orphan-tipa.tipa"))
    try? fm.copyItem(at: fixture, to: BruPaths.signedURL.appendingPathComponent("orphan-ipa.ipa"))
    try? "not a package".data(using: .utf8)!.write(to: BruPaths.signedURL.appendingPathComponent("notes.txt"))
    await lib.reconcile(signedApps: [])
    let apps = await MainActor.run { lib.apps }
    check("reconcile: signed .tipa orphan is picked up",
          apps.contains { $0.fileName == "orphan-tipa.tipa" && $0.isSigned })
    check("reconcile: .tipa orphan keeps its .tipa file name",
          apps.first { $0.fileName == "orphan-tipa.tipa" }?.fileName.hasSuffix(".tipa") == true)
    check("reconcile: .tipa orphan has the plist name",
          apps.first { $0.fileName == "orphan-tipa.tipa" }?.name == "Race App")
    check("reconcile: signed .ipa orphan still picked up (no regression)",
          apps.contains { $0.fileName == "orphan-ipa.ipa" && $0.isSigned })
    check("reconcile: non-package file in Signed/ is ignored",
          !apps.contains { $0.fileName == "notes.txt" })
    cleanTree()
    try? fm.removeItem(at: fixture.deletingLastPathComponent())
} else {
    print("SKIP tipa reconcile orphans: BRU_FIXTURES not set or race.ipa missing")
}

// MARK: - §7 Disk: Get from a source whose download URL ends in .tipa

if !diskUsable {
    print("SKIP tipa Get: Documents tree already exists (real data present); not touching it")
} else if let fixture = tipaFixture() {
    let server = LoopbackTestServer()
    let tipaData = (try? Data(contentsOf: fixture)) ?? Data()
    server.setHandler(path: "/tipa-repo.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data(repoJSON(name: "Tipa Repo", identifier: "test.tipa",
                                appBundleID: "com.test.tipaapp", base: server.baseURL,
                                downloadSuffix: "tipa").utf8))
    }
    server.setHandler(path: "/com.test.tipaapp.tipa") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/octet-stream"],
            body: tipaData)
    }
    do {
        try server.start()
        let repoURL = server.baseURL.appendingPathComponent("tipa-repo.json").absoluteString
        let store = await MainActor.run { BruSourceStore() }
        await store.addSource(urlString: repoURL)
        let sourceApps = await MainActor.run { store.sources.first?.apps ?? [] }
        check("Get: source with a .tipa download URL adds with its app",
              sourceApps.map { $0.bundleID } == ["com.test.tipaapp"])
        if let app = sourceApps.first, let downloadURL = app.downloadURL {
            check("Get: app downloadURL ends in .tipa",
                  downloadURL.absoluteString.hasSuffix(".tipa"))
            // Exactly what TodayView.download / BrewSourceDetailView
            // do: helper name -> BruDownloader -> library.importIPA.
            let lib = await MainActor.run { BruLibraryStore() }
            let fileName = BruInstallablePackage.downloadFileName(
                for: downloadURL, bundleID: app.bundleID, version: app.version)
            checkEqual("Get: download file name keeps .tipa", fileName, "com.test.tipaapp.tipa")
            let dest = try await BruDownloader.shared.download(
                from: downloadURL, fileName: fileName, directory: BruPaths.downloadsURL) { _ in }
            check("Get: downloaded file lands with a .tipa name",
                  dest.lastPathComponent.hasSuffix(".tipa"))
            check("Get: downloaded bytes match the served .tipa",
                  (try? Data(contentsOf: dest)) == tipaData)
            let imported = try await lib.importIPA(fileURL: dest, sourceName: app.sourceName)
            check("Get: imported record keeps the .tipa file name",
                  imported.fileName.hasSuffix(".tipa"))
            check("Get: imported record has the plist name",
                  imported.name == "Race App")
        } else {
            check("Get: source app has a .tipa downloadURL", false)
        }
        server.stop()
    } catch {
        check("Get: .tipa Get flow succeeds (\(error))", false)
        server.stop()
    }
    cleanTree()
    try? fm.removeItem(at: fixture.deletingLastPathComponent())
} else {
    print("SKIP tipa Get: BRU_FIXTURES not set or race.ipa missing")
}

// MARK: - §8 Disk: BruIpaInfo / icon read on a .tipa file (no disk tree needed)

if let fixture = tipaFixture() {
    let info = BruIpaInfo.read(from: fixture)
    check("ipa-info: BruIpaInfo.read works on a .tipa file",
          info.displayName == "Race App" && info.bundleID == "com.test.raceapp" && info.version == "1.0")
    check("ipa-info: fileName keeps the .tipa name",
          info.fileName.hasSuffix(".tipa"))
    check("ipa-info: iconData returns bytes for a .tipa file",
          BruIpaInfo.iconData(from: fixture) != nil)
    try? fm.removeItem(at: fixture.deletingLastPathComponent())
} else {
    print("SKIP tipa ipa-info: BRU_FIXTURES not set or race.ipa missing")
}

// MARK: - Summary

print("BruTipaHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

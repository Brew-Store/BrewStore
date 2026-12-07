// BruScreenshotsDescriptionsHostTest.swift
//
// BrewStore v1.1.1 host test — screenshots + app descriptions (Worker A).
//
// v1.1.1 adds `BruApp.description` (long-form app description) and
// restores screenshots/descriptions that v1.0.11's decode left wiped
// (`screenshots: []`, `description: ""`) on refresh. Coverage:
//
//   (1) `description` parsed per format: BrewStore native JSON,
//       AltStore-family JSON (incl. the `versions` array), Scarlet,
//       ESign array form, and APT `Description:`.
//   (2) BEHAVIOUR CHANGE: `versionDescription` NO LONGER falls back
//       to the "description" key. Before v1.1.1 the JSON parser read
//       `versionDescription` from ["versionDescription", "description"]
//       and the APT parser put `Description:` into versionDescription,
//       so a repo whose apps only carry "description" showed that text
//       as the version notes. Now "description" is the long-form
//       description (detail Description section) and versionDescription
//       holds per-version release notes only (About section) — the
//       same text must never appear in both. A repo carrying ONLY
//       "description" now yields versionDescription "" (the text is
//       not lost, it moved to `description`).
//   (3) Tolerant decode shapes for `description` (missing / null /
//       number / string) and `screenshots` (missing / null / bad
//       element), plus a Codable encode→decode round-trip.
//   (4) Screenshot URLs: absolute kept, relative resolved against the
//       source URL, one bad URL skipped with the good ones kept,
//       single-string form wrapped to one element.
//   (5) Refresh-restore (the exact v1.0.11-wipe scenario): a stored
//       source record whose apps have `screenshots: []` and
//       `description: ""` is refreshed from a repo whose apps carry
//       2 screenshot URLs and a description — the stored record (in
//       memory AND in sources.json on disk) must then have 2
//       screenshots and the description. Refresh replaces a source's
//       apps wholesale (`apply(parsed:to:)` in BrewStores.swift), so
//       no merge may keep the wiped values over the fresh parse.
//
// Compiles the REAL BrewModels.swift, BrewSourceParser.swift,
// BrewAPTParser.swift and BrewStores.swift (with the test-only
// Combine module + BruStoresStubs.swift, as in
// BruStoresV113HostTest.swift) plus the test-only LoopbackTestServer.
//
// Run (from host-tests/):
//   ./run-host-tests.sh
//
// NOTE on disk side effects: the refresh section runs ONLY when
// neither Documents/BrewStore/ nor the legacy Documents/BruStore/
// exists yet and deletes the whole tree it creates afterwards. When
// either already exists that section SKIPs (prints SKIP, exits 0),
// never failing on real user data. The parser / decode sections
// touch no disk and always run.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Combine

var passed = 0
var failed = 0
var total = 0

func check(_ label: String, _ condition: @autoclosure () -> Bool) {
    total += 1
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(label)")
    }
}

func data(_ json: String) -> Data { Data(json.utf8) }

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

func makeSource(id: String, name: String, identifier: String, urlString: String,
                isEnabled: Bool, apps: [BruApp] = [], tweaks: [BruTweak] = []) -> BruSource {
    BruSource(
        id: id, name: name, identifier: identifier, urlString: urlString,
        iconURL: nil, subtitle: "", format: .unknown, isEnabled: isEnabled,
        apps: apps, tweaks: tweaks, lastRefresh: nil, errorMessage: nil)
}

/// Read sources.json straight off disk (bypassing the store), the
/// way a relaunch would see it.
func sourcesOnDisk() -> [BruSource] {
    let file = BruPaths.sourcesURL.appendingPathComponent("sources.json")
    return (try? Data(contentsOf: file))
        .flatMap { try? JSONDecoder().decode([BruSource].self, from: $0) } ?? []
}

// MARK: - (1) Native JSON: description + versionDescription stay separate

do {
    let json = """
    {
      "bruStoreVersion": 1,
      "name": "Desc Repo",
      "identifier": "test.desc",
      "apps": [
        {
          "name": "Both Fields",
          "bundleID": "com.test.both",
          "version": "1.0",
          "description": "The long-form description of the app.",
          "versionDescription": "Fixed a crash on launch.",
          "downloadURL": "https://example.com/both.ipa"
        },
        {
          "name": "Description Only",
          "bundleID": "com.test.desconly",
          "version": "1.0",
          "description": "Only a description, no release notes.",
          "downloadURL": "https://example.com/desconly.ipa"
        },
        {
          "name": "Notes Only",
          "bundleID": "com.test.notesonly",
          "version": "1.0",
          "versionDescription": "Only release notes, no description.",
          "downloadURL": "https://example.com/notesonly.ipa"
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                  sourceID: "d1", sourceName: "Fallback")
    check("native: app count", r.apps.count == 3)
    let both = r.apps[0]
    check("native: description read", both.description == "The long-form description of the app.")
    check("native: versionDescription read", both.versionDescription == "Fixed a crash on launch.")
    check("native: description != versionDescription", both.description != both.versionDescription)
    let descOnly = r.apps[1]
    check("native: description-only app keeps description",
          descOnly.description == "Only a description, no release notes.")
    check("native: description does NOT fall back into versionDescription (behaviour change)",
          descOnly.versionDescription == "")
    let notesOnly = r.apps[2]
    check("native: notes-only app keeps versionDescription",
          notesOnly.versionDescription == "Only release notes, no description.")
    check("native: notes-only app has empty description", notesOnly.description == "")
}

// MARK: - (1) AltStore family: versions array + top-level description

do {
    let json = """
    {
      "name": "Alt Desc Repo",
      "identifier": "com.alt.desc",
      "apps": [
        {
          "name": "Versioned App",
          "bundleIdentifier": "com.alt.versioned",
          "version": "1.0",
          "description": "Top-level description survives the versions merge.",
          "versionDescription": "old notes",
          "downloadURL": "https://example.com/old.ipa",
          "versions": [
            {
              "version": "2.0",
              "versionDate": "2026-06-15T10:30:00Z",
              "versionDescription": "new notes",
              "downloadURL": "https://example.com/new.ipa",
              "size": 999
            }
          ]
        },
        {
          "name": "Alt Description Only",
          "bundleIdentifier": "com.alt.desconly",
          "version": "1.0",
          "description": "AltStore apps carry a description too.",
          "downloadURL": "https://example.com/alt.ipa"
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                  sourceID: "d2", sourceName: "Fallback")
    check("altStore: app count", r.apps.count == 2)
    let versioned = r.apps[0]
    check("altStore: latest versionDescription wins", versioned.versionDescription == "new notes")
    check("altStore: top-level description kept through versions merge",
          versioned.description == "Top-level description survives the versions merge.")
    let descOnly = r.apps[1]
    check("altStore: description read", descOnly.description == "AltStore apps carry a description too.")
    check("altStore: description does NOT fall back into versionDescription",
          descOnly.versionDescription == "")
}

// MARK: - (1) Scarlet + ESign array form

do {
    let scarletJSON = """
    {
      "META": { "repoName": "Scarlet Repo", "repoIcon": "https://example.com/scarlet.png" },
      "Tweaked": [
        {
          "name": "Tweaked App",
          "version": "4.0",
          "down": "https://example.com/tweaked.ipa",
          "dev": "Scarlet Dev",
          "icon": "https://example.com/tweaked.png",
          "category": "Games",
          "description": "A tweaked game, described at length.",
          "bundleID": "com.scarlet.game",
          "screenshots": ["https://example.com/shot1.png"]
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(scarletJSON), sourceURL: nil,
                                  sourceID: "d3", sourceName: "Fallback")
    check("scarlet: app count", r.apps.count == 1)
    check("scarlet: description read", r.apps[0].description == "A tweaked game, described at length.")
    check("scarlet: description does NOT fall back into versionDescription",
          r.apps[0].versionDescription == "")

    let esignArrayJSON = """
    [
      { "name": "Array App", "identifier": "com.esign.array",
        "version": "5.0", "description": "ESign flat-array description.",
        "downloadURL": "https://example.com/array.ipa" }
    ]
    """
    let r2 = BruSourceParser.parse(data: data(esignArrayJSON), sourceURL: nil,
                                   sourceID: "d4", sourceName: "Fallback")
    check("esign array: app count", r2.apps.count == 1)
    check("esign array: description read", r2.apps[0].description == "ESign flat-array description.")
    check("esign array: description does NOT fall back into versionDescription",
          r2.apps[0].versionDescription == "")
}

// MARK: - (1) APT: Description: -> description, versionDescription now ""

do {
    let packages = """
    Package: com.test.aptapp
    Name: APT App
    Version: 1.2.3
    Description: The APT long-form description.
     Continued on a second line.
    Filename: ./aptapp.ipa
    Size: 12345
    Section: Utilities
    Author: APT Dev

    Package: com.test.aptdeb
    Name: APT Deb
    Version: 2.0
    Description: A tweak description.
    Filename: ./apt.deb
    Size: 999
    Section: Tweaks

    """
    let base = URL(string: "https://apt.example.com/")!
    let parsed = BruAPTParser.parsePackages(packages, baseURL: base,
                                            sourceID: "d5", sourceName: "APT Repo")
    check("apt: one app + one tweak", parsed.apps.count == 1 && parsed.tweaks.count == 1)
    let app = parsed.apps[0]
    check("apt: Description: lands in description",
          app.description == "The APT long-form description.\nContinued on a second line.")
    check("apt: versionDescription is now empty (behaviour change)",
          app.versionDescription == "")
    check("apt: tweak Description: unchanged", parsed.tweaks[0].description == "A tweak description.")
}

// MARK: - (3) Tolerant decode shapes for description / screenshots

/// Decode one BruApp from a stored-record JSON fragment.
func decodeApp(_ json: String) -> BruApp? {
    try? JSONDecoder().decode(BruApp.self, from: data(json))
}

do {
    let missing = decodeApp("""
    {"name":"Missing","bundleID":"com.test.missing","version":"1.0"}
    """)
    check("decode: missing description defaults to \"\"", missing?.description == "")
    check("decode: missing screenshots default to []", missing?.screenshots == [])

    let nullDesc = decodeApp("""
    {"name":"Null","bundleID":"com.test.null","version":"1.0","description":null,"screenshots":null}
    """)
    check("decode: null description defaults to \"\"", nullDesc?.description == "")
    check("decode: null screenshots default to []", nullDesc?.screenshots == [])

    let numberDesc = decodeApp("""
    {"name":"Number","bundleID":"com.test.number","version":"1.0","description":42}
    """)
    check("decode: numeric description coerces to string", numberDesc?.description == "42")

    let stringDesc = decodeApp("""
    {"name":"String","bundleID":"com.test.string","version":"1.0","description":"Plain text."}
    """)
    check("decode: string description kept", stringDesc?.description == "Plain text.")

    // A bad element inside screenshots is skipped, good ones kept
    // (v1.0.11 rule) — the record itself still decodes.
    let mixedShots = decodeApp("""
    {"name":"Mixed","bundleID":"com.test.mixed","version":"1.0",
     "screenshots":["https://example.com/a.png","ht tp://bad","https://example.com/b.png"]}
    """)
    check("decode: bad screenshot skipped, good ones kept",
          mixedShots?.screenshots.map { $0.absoluteString }
            == ["https://example.com/a.png", "https://example.com/b.png"])

    // v1.0.11-shaped stored record: no description key, empty
    // screenshots — decodes cleanly (this is the wipe shape the
    // refresh-restore section below starts from).
    let wiped = decodeApp("""
    {"id":"com.test.wiped@1.0","name":"Wiped App","bundleID":"com.test.wiped",
     "version":"1.0","versionDate":null,"versionDescription":"",
     "downloadURL":null,"iconURL":null,"screenshots":[],"subtitle":"",
     "category":"","size":null,"minimumOSVersion":"","sourceID":"wipe-1",
     "sourceName":"Wipe Repo"}
    """)
    check("decode: v1.0.11 wipe shape decodes", wiped != nil)
    check("decode: wipe shape has empty description", wiped?.description == "")
    check("decode: wipe shape has empty screenshots", wiped?.screenshots == [])

    // Encode -> decode round-trip keeps description + screenshots.
    let original = BruApp(
        name: "Round Trip", bundleID: "com.test.roundtrip", version: "1.0",
        versionDescription: "Notes.", description: "Round-trip description.",
        screenshots: [URL(string: "https://example.com/shot1.png")!,
                      URL(string: "https://example.com/shot2.png")!])
    let encoded = try? JSONEncoder().encode(original)
    let roundTripped = encoded.flatMap { try? JSONDecoder().decode(BruApp.self, from: $0) }
    check("round-trip: description survives encode/decode",
          roundTripped?.description == "Round-trip description.")
    check("round-trip: versionDescription survives encode/decode",
          roundTripped?.versionDescription == "Notes.")
    check("round-trip: screenshots survive encode/decode",
          roundTripped?.screenshots.map { $0.absoluteString }
            == ["https://example.com/shot1.png", "https://example.com/shot2.png"])
}

// MARK: - (4) Screenshot URLs: absolute / relative / bad / single string

do {
    let sourceURL = URL(string: "https://example.com/repo.json")!
    let json = """
    {
      "bruStoreVersion": 1,
      "name": "Shot Repo",
      "identifier": "test.shots",
      "apps": [
        {
          "name": "Shot App",
          "bundleID": "com.test.shots",
          "version": "1.0",
          "downloadURL": "https://example.com/shots.ipa",
          "screenshots": [
            "https://cdn.example.com/shot1.png",
            "shots/shot2.png",
            "ht tp://bad url/shot.png",
            "/shots/shot3.png"
          ]
        },
        {
          "name": "Single Shot",
          "bundleID": "com.test.single",
          "version": "1.0",
          "downloadURL": "https://example.com/single.ipa",
          "screenshots": "https://example.com/only.png"
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: sourceURL,
                                  sourceID: "d6", sourceName: "Fallback")
    check("screenshots: app count", r.apps.count == 2)
    let shots = r.apps[0].screenshots.map { $0.absoluteString }
    check("screenshots: absolute kept, relative resolved, bad skipped, good kept",
          shots == ["https://cdn.example.com/shot1.png",
                    "https://example.com/shots/shot2.png",
                    "https://example.com/shots/shot3.png"])
    check("screenshots: single string wrapped to one element",
          r.apps[1].screenshots.map { $0.absoluteString } == ["https://example.com/only.png"])
}

// MARK: - (5) Refresh-restore: v1.0.11 wipe -> refresh restores fields

if !diskUsable {
    print("SKIP refresh-restore: Documents tree already exists (real data present); not touching it")
} else {
    let server = LoopbackTestServer()
    server.setHandler(path: "/wipe-repo.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data("""
            {
              "bruStoreVersion": 1,
              "name": "Wipe Repo",
              "identifier": "test.wipe",
              "apps": [
                {
                  "name": "Wiped App",
                  "bundleID": "com.test.wiped",
                  "version": "1.0",
                  "description": "Fresh description from the repo.",
                  "versionDescription": "Fresh notes.",
                  "downloadURL": "\(server.baseURL.absoluteString)/wiped.ipa",
                  "screenshots": [
                    "https://example.com/shot1.png",
                    "shots/shot2.png"
                  ]
                }
              ]
            }
            """.utf8))
    }
    do {
        try server.start()
        let repoURL = server.baseURL.appendingPathComponent("wipe-repo.json").absoluteString

        // Stored record as v1.0.11's decode left it: the app exists
        // but its screenshots are [] and its description is "".
        let wipedApp = BruApp(name: "Wiped App", bundleID: "com.test.wiped",
                              version: "1.0", description: "", screenshots: [])
        let store = await MainActor.run { BruSourceStore() }
        await MainActor.run {
            store.addSource(from: makeSource(
                id: "wipe-1", name: "Wipe Repo", identifier: "test.wipe",
                urlString: repoURL, isEnabled: true, apps: [wipedApp]))
        }
        let before = await MainActor.run { store.source(id: "wipe-1")?.apps.first }
        check("refresh-restore: stored app starts wiped",
              before?.screenshots == [] && before?.description == "")

        await store.refreshSource(id: "wipe-1")

        let after = await MainActor.run { store.source(id: "wipe-1")?.apps.first }
        check("refresh-restore: refresh restores 2 screenshots",
              after?.screenshots.map { $0.absoluteString }
                == ["https://example.com/shot1.png",
                    "\(server.baseURL.absoluteString)/shots/shot2.png"])
        check("refresh-restore: refresh restores the description",
              after?.description == "Fresh description from the repo.")
        check("refresh-restore: versionDescription restored too",
              after?.versionDescription == "Fresh notes.")
        let errorAfter = await MainActor.run { store.source(id: "wipe-1")?.errorMessage }
        check("refresh-restore: no refresh error", errorAfter == nil)

        // The restore must also survive the save: sources.json on
        // disk (what a relaunch reads) carries the fresh fields.
        let onDisk = sourcesOnDisk().first { $0.id == "wipe-1" }?.apps.first
        check("refresh-restore: restored description persisted to sources.json",
              onDisk?.description == "Fresh description from the repo.")
        check("refresh-restore: restored screenshots persisted to sources.json",
              onDisk?.screenshots.count == 2)

        // A second refresh with the same repo keeps the fields
        // (no wipe-on-second-refresh regression).
        await store.refreshSource(id: "wipe-1")
        let twice = await MainActor.run { store.source(id: "wipe-1")?.apps.first }
        check("refresh-restore: second refresh keeps description + screenshots",
              twice?.description == "Fresh description from the repo."
                && twice?.screenshots.count == 2)

        server.stop()
        cleanTree()
    } catch {
        check("refresh-restore: loopback server started", false)
        server.stop()
        cleanTree()
    }
}

print("PASS \(passed)/\(total)")
if failed > 0 {
    print("FAILED \(failed) checks")
    exit(1)
}

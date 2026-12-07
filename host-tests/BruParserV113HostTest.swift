// BruParserV113HostTest.swift
//
// BrewStore v1.1.3 host test — parser expansion + refresh repopulate (Worker A).
//
// Devon's report (2026-12-06, on v1.1.1, after a refresh): description /
// screenshots / category / minimum iOS STILL show empty. The v1.1.1
// detail view is correct, so the parser was missing his repos' keys.
// This file proves the v1.1.3 parser expansion:
//
//   (1) `localizedDescription` per format: BrewStore native, AltStore
//       family (object form), Scarlet, ESign (array + object forms),
//       Feather-labelled feed — read FIRST, preferred over
//       "description" when both exist.
//   (2) BEHAVIOUR KEPT: `versionDescription` NEVER falls back to
//       "description" / "localizedDescription" — top-level or
//       per-version. The text moved to `description`, it is not lost.
//   (3) Per-version placement: a repo carrying description /
//       screenshots / minOSVersion / category ONLY inside the
//       current (first) "versions" entry still fills all four
//       fields; top-level wins when present (except minOS, where
//       the latest entry's floor wins over a stale top-level one).
//   (4) minimumOSVersion variants: "minimumOSVersion",
//       "minimumOsVersion", "minOSVersion", "minimumIOSVersion"
//       (top-level), numeric coercion, and per-version spellings.
//   (5) Category variants: "category", "Section", a "categories"
//       array (first non-empty element), "genre", per-version.
//   (6) Screenshot shapes: AltStore's official object form
//       ([{ "imageURL": ... }]), mixed string/object arrays,
//       the universal-app { "iphone": [...], "ipad": [...] } dict,
//       "screenshotUrls" / "ipadScreenshotUrls" fallbacks, single
//       string, per-version screenshots. Bad elements skipped.
//   (7) APT: minimum iOS from `Depends: firmware (>= X)` —
//       several Depends shapes, plus no-firmware / bare /
//       ceiling cases yielding "".
//   (8) Refresh repopulate: a stored record wiped by v1.0.11
//       (all four fields empty) is refilled by a refresh from an
//       AltStore-shaped repo carrying localizedDescription +
//       object-form screenshots + category + per-version
//       minOSVersion — in memory AND in sources.json on disk,
//       and a second refresh keeps the fields. Refresh replaces
//       a source's apps wholesale (`apply(parsed:to:)` in
//       BrewStores.swift), so no merge may keep wiped values.
//
// Compiles the REAL BrewModels.swift, BrewSourceParser.swift,
// BrewAPTParser.swift and BrewStores.swift (with the test-only
// Combine module + BruStoresStubs.swift, as in
// BruScreenshotsDescriptionsHostTest.swift) plus the test-only
// LoopbackTestServer.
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

// MARK: - (1) localizedDescription per format, preferred over "description"

do {
    // BrewStore native: both keys -> localizedDescription wins.
    let nativeJSON = """
    {
      "bruStoreVersion": 1,
      "name": "Loc Repo",
      "identifier": "test.loc",
      "apps": [
        {
          "name": "Both Keys",
          "bundleID": "com.test.bothkeys",
          "version": "1.0",
          "localizedDescription": "The long AltStore-style description.",
          "description": "The shorter plain description.",
          "downloadURL": "https://example.com/both.ipa"
        },
        {
          "name": "Plain Only",
          "bundleID": "com.test.plainonly",
          "version": "1.0",
          "description": "Only a plain description.",
          "downloadURL": "https://example.com/plain.ipa"
        },
        {
          "name": "Localized Only",
          "bundleID": "com.test.loconly",
          "version": "1.0",
          "localizedDescription": "Only a localized description.",
          "downloadURL": "https://example.com/loc.ipa"
        }
      ],
      "tweaks": [
        {
          "name": "Loc Tweak",
          "bundleID": "com.test.loctweak",
          "version": "1.0",
          "localizedDescription": "A tweak's localized description.",
          "downloadURL": "https://example.com/tweak.dylib"
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(nativeJSON), sourceURL: nil,
                                  sourceID: "p1", sourceName: "Fallback")
    check("native: app count", r.apps.count == 3)
    check("native: localizedDescription preferred over description",
          r.apps[0].description == "The long AltStore-style description.")
    check("native: description-only app keeps description",
          r.apps[1].description == "Only a plain description.")
    check("native: localizedDescription-only app keeps it",
          r.apps[2].description == "Only a localized description.")
    check("native: description does NOT fall back into versionDescription",
          r.apps[0].versionDescription == "" && r.apps[1].versionDescription == "")
    check("native: tweak reads localizedDescription (second parse path)",
          r.tweaks.count == 1 && r.tweaks[0].description == "A tweak's localized description.")

    // AltStore family, object form (the canonical AltStore shape).
    let altJSON = """
    {
      "name": "Alt Loc Repo",
      "identifier": "com.alt.loc",
      "apps": [
        {
          "name": "Alt App",
          "bundleIdentifier": "com.alt.locapp",
          "developerName": "Alt Dev",
          "localizedDescription": "AltStore apps describe themselves here.",
          "description": "Shorter fallback text.",
          "category": "games",
          "iconURL": "https://example.com/icon.png",
          "versions": [
            { "version": "2.0", "versionDescription": "v2 notes",
              "downloadURL": "https://example.com/app-2.0.ipa", "size": 100 }
          ]
        }
      ]
    }
    """
    let rAlt = BruSourceParser.parse(data: data(altJSON), sourceURL: nil,
                                     sourceID: "p2", sourceName: "Fallback")
    check("altStore: app count", rAlt.apps.count == 1)
    check("altStore: localizedDescription read",
          rAlt.apps[0].description == "AltStore apps describe themselves here.")
    check("altStore: per-version versionDescription still read",
          rAlt.apps[0].versionDescription == "v2 notes")
    check("altStore: description != versionDescription",
          rAlt.apps[0].description != rAlt.apps[0].versionDescription)

    // Feather-labelled feed (same schema, URL hint labels it .feather).
    let featherURL = URL(string: "https://feather.example.com/apps.json")!
    let rFeather = BruSourceParser.parse(data: data(altJSON), sourceURL: featherURL,
                                         sourceID: "p2f", sourceName: "Fallback")
    check("feather: labelled .feather by URL hint", rFeather.format == .feather)
    check("feather: localizedDescription read",
          rFeather.apps[0].description == "AltStore apps describe themselves here.")

    // Scarlet: Tweaked entries carry localizedDescription too.
    let scarletJSON = """
    {
      "META": { "repoName": "Scarlet Loc Repo", "repoIcon": "https://example.com/scarlet.png" },
      "Tweaked": [
        {
          "name": "Scarlet App",
          "version": "4.0",
          "down": "https://example.com/tweaked.ipa",
          "dev": "Scarlet Dev",
          "icon": "https://example.com/tweaked.png",
          "category": "Games",
          "localizedDescription": "A Scarlet app, described at length.",
          "bundleID": "com.scarlet.loc"
        }
      ]
    }
    """
    let rScarlet = BruSourceParser.parse(data: data(scarletJSON), sourceURL: nil,
                                         sourceID: "p3", sourceName: "Fallback")
    check("scarlet: app count", rScarlet.apps.count == 1)
    check("scarlet: localizedDescription read",
          rScarlet.apps[0].description == "A Scarlet app, described at length.")
    check("scarlet: description does NOT fall back into versionDescription",
          rScarlet.apps[0].versionDescription == "")

    // ESign array form (flat top-level array).
    let esignArrayJSON = """
    [
      { "name": "Array App", "identifier": "com.esign.locarray",
        "version": "5.0", "localizedDescription": "ESign flat-array localized description.",
        "downloadURL": "https://example.com/array.ipa" }
    ]
    """
    let rEsignArray = BruSourceParser.parse(data: data(esignArrayJSON), sourceURL: nil,
                                            sourceID: "p4", sourceName: "Fallback")
    check("esign array: app count", rEsignArray.apps.count == 1)
    check("esign array: localizedDescription read",
          rEsignArray.apps[0].description == "ESign flat-array localized description.")
    check("esign array: description does NOT fall back into versionDescription",
          rEsignArray.apps[0].versionDescription == "")

    // ESign object form (apps array, AltStore-shaped, esign hint in URL).
    let esignObjJSON = """
    {
      "name": "ESign Repo",
      "identifier": "com.esign.repo",
      "apps": [
        { "name": "ESign App", "bundleIdentifier": "com.esign.obj",
          "version": "1.0", "localizedDescription": "ESign object-form description.",
          "downloadURL": "https://example.com/esign.ipa" }
      ]
    }
    """
    let esignURL = URL(string: "https://esign.example.com/apps.json")!
    let rEsignObj = BruSourceParser.parse(data: data(esignObjJSON), sourceURL: esignURL,
                                          sourceID: "p5", sourceName: "Fallback")
    check("esign object: labelled .esign by URL hint", rEsignObj.format == .esign)
    check("esign object: localizedDescription read",
          rEsignObj.apps[0].description == "ESign object-form description.")

    // Tolerant: null localizedDescription falls through to
    // "description"; a numeric description still coerces.
    let nullLoc = BruSourceParser.parse(data: data("""
    {
      "bruStoreVersion": 1, "name": "Null Repo", "identifier": "test.null",
      "apps": [
        { "name": "Null Loc", "bundleID": "com.test.nullloc", "version": "1.0",
          "localizedDescription": null, "description": "Fell back to plain description.",
          "downloadURL": "https://example.com/n.ipa" },
        { "name": "Num Loc", "bundleID": "com.test.numloc", "version": "1.0",
          "localizedDescription": 42, "downloadURL": "https://example.com/n2.ipa" }
      ]
    }
    """), sourceURL: nil, sourceID: "p6", sourceName: "Fallback")
    check("tolerant: null localizedDescription falls back to description",
          nullLoc.apps[0].description == "Fell back to plain description.")
    check("tolerant: numeric localizedDescription coerces to string",
          nullLoc.apps[1].description == "42")
}

// MARK: - (2) Per-version localizedDescription never fills versionDescription

do {
    let json = """
    {
      "name": "Version Notes Repo",
      "identifier": "com.alt.vnotes",
      "apps": [
        {
          "name": "Notes Only In Version",
          "bundleIdentifier": "com.alt.vnotes.app",
          "versions": [
            { "version": "2.0",
              "localizedDescription": "What is new in 2.0.",
              "downloadURL": "https://example.com/app-2.0.ipa", "size": 100 }
          ]
        },
        {
          "name": "Both Version Fields",
          "bundleIdentifier": "com.alt.vnotes.both",
          "versions": [
            { "version": "3.0",
              "versionDescription": "v3 release notes.",
              "localizedDescription": "v3 long description.",
              "downloadURL": "https://example.com/app-3.0.ipa", "size": 100 }
          ]
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                  sourceID: "p7", sourceName: "Fallback")
    check("version-notes: app count", r.apps.count == 2)
    // Per-version localizedDescription fills `description` ...
    check("version-notes: per-version localizedDescription fills description",
          r.apps[0].description == "What is new in 2.0.")
    // ... but NEVER versionDescription (v1.1.1 rule, per-version too).
    check("version-notes: per-version localizedDescription does NOT fill versionDescription",
          r.apps[0].versionDescription == "")
    check("version-notes: versionDescription + localizedDescription stay separate",
          r.apps[1].versionDescription == "v3 release notes."
            && r.apps[1].description == "v3 long description.")
}

// MARK: - (3) Per-version-only placement fills all four fields

do {
    let json = """
    {
      "name": "Per-Version Repo",
      "identifier": "com.alt.perversion",
      "apps": [
        {
          "name": "Per-Version App",
          "bundleIdentifier": "com.alt.perversion.app",
          "version": "1.0",
          "downloadURL": "https://example.com/old.ipa",
          "versions": [
            {
              "version": "2.0",
              "versionDescription": "v2 notes.",
              "localizedDescription": "Description lives only in the versions entry.",
              "minOSVersion": "17.0",
              "category": "games",
              "screenshots": [
                "https://example.com/pv-shot1.png",
                "https://example.com/pv-shot2.png"
              ],
              "downloadURL": "https://example.com/app-2.0.ipa",
              "size": 555
            },
            {
              "version": "1.0",
              "localizedDescription": "The OLD description — must not win.",
              "minOSVersion": "14.0",
              "downloadURL": "https://example.com/app-1.0.ipa",
              "size": 444
            }
          ]
        },
        {
          "name": "Plain Per-Version Description",
          "bundleIdentifier": "com.alt.perversion.plain",
          "versions": [
            {
              "version": "1.5",
              "description": "Plain per-version description key.",
              "downloadURL": "https://example.com/plain-1.5.ipa",
              "size": 111
            }
          ]
        },
        {
          "name": "Top Level Wins",
          "bundleIdentifier": "com.alt.perversion.top",
          "description": "Top-level description wins.",
          "category": "Utilities",
          "screenshots": ["https://example.com/top-shot.png"],
          "minimumOSVersion": "15.0",
          "versions": [
            {
              "version": "9.9",
              "localizedDescription": "Per-version description — must lose.",
              "minOSVersion": "18.0",
              "category": "games",
              "screenshots": ["https://example.com/version-shot.png"],
              "downloadURL": "https://example.com/top-9.9.ipa",
              "size": 999
            }
          ]
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                  sourceID: "p8", sourceName: "Fallback")
    check("per-version: app count", r.apps.count == 3)
    let pv = r.apps[0]
    check("per-version: current (first) entry wins the version", pv.version == "2.0")
    check("per-version: description filled from versions entry",
          pv.description == "Description lives only in the versions entry.")
    check("per-version: minOSVersion filled from versions entry (minOSVersion key)",
          pv.minimumOSVersion == "17.0")
    check("per-version: category filled from versions entry",
          pv.category == "games")
    check("per-version: screenshots filled from versions entry",
          pv.screenshots.map { $0.absoluteString }
            == ["https://example.com/pv-shot1.png", "https://example.com/pv-shot2.png"])
    check("per-version: older entry's description does not win",
          pv.description != "The OLD description — must not win.")
    check("per-version: plain per-version description key also fills",
          r.apps[1].description == "Plain per-version description key.")
    let top = r.apps[2]
    check("per-version: top-level description wins over versions entry",
          top.description == "Top-level description wins.")
    check("per-version: top-level category wins over versions entry",
          top.category == "Utilities")
    check("per-version: top-level screenshots win over versions entry",
          top.screenshots.map { $0.absoluteString } == ["https://example.com/top-shot.png"])
    // minOS is the exception: the CURRENT release's floor wins
    // over a stale top-level value.
    check("per-version: latest entry minOS wins over top-level minimumOSVersion",
          top.minimumOSVersion == "18.0")
}

// MARK: - (3b) versions entries use "date", not "versionDate" (coordinator assembly)

do {
    let json = """
    {
      "name": "Date Repo",
      "identifier": "com.alt.dates",
      "apps": [
        {
          "name": "Date App",
          "bundleIdentifier": "com.alt.dates.app",
          "versions": [
            { "version": "3.0", "date": "2026-11-20",
              "downloadURL": "https://example.com/date-3.0.ipa", "size": 100 }
          ]
        },
        {
          "name": "VersionDate Wins",
          "bundleIdentifier": "com.alt.dates.explicit",
          "versions": [
            { "version": "3.0", "versionDate": "2026-10-01", "date": "2026-11-20",
              "downloadURL": "https://example.com/explicit-3.0.ipa", "size": 100 }
          ]
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                  sourceID: "p3b", sourceName: "Dates")
    check("versions-date: app count", r.apps.count == 2)
    let dated = r.apps[0]
    check("versions-date: 'date' fills versionDate",
          dated.versionDate != nil)
    if let d = dated.versionDate {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: d)
        check("versions-date: 'date' parses to 2026-11-20",
              comps.year == 2026 && comps.month == 11 && comps.day == 20)
    }
    if let d = r.apps[1].versionDate {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: d)
        check("versions-date: explicit versionDate wins over date",
              comps.year == 2026 && comps.month == 10 && comps.day == 1)
    } else {
        check("versions-date: explicit versionDate wins over date", false)
    }
}

// MARK: - (4) minimumOSVersion variants

do {
    let json = """
    {
      "bruStoreVersion": 1,
      "name": "MinOS Repo",
      "identifier": "test.minos",
      "apps": [
        { "name": "Exact", "bundleID": "com.test.minos.exact", "version": "1.0",
          "minimumOSVersion": "16.0", "downloadURL": "https://example.com/a.ipa" },
        { "name": "LowerS", "bundleID": "com.test.minos.lowers", "version": "1.0",
          "minimumOsVersion": "15.0", "downloadURL": "https://example.com/b.ipa" },
        { "name": "Short", "bundleID": "com.test.minos.short", "version": "1.0",
          "minOSVersion": "14.0", "downloadURL": "https://example.com/c.ipa" },
        { "name": "IOS", "bundleID": "com.test.minos.ios", "version": "1.0",
          "minimumIOSVersion": "13.0", "downloadURL": "https://example.com/d.ipa" },
        { "name": "Numeric", "bundleID": "com.test.minos.numeric", "version": "1.0",
          "minimumOSVersion": 16, "downloadURL": "https://example.com/e.ipa" },
        { "name": "Absent", "bundleID": "com.test.minos.absent", "version": "1.0",
          "downloadURL": "https://example.com/f.ipa" }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                  sourceID: "p9", sourceName: "Fallback")
    check("minOS: app count", r.apps.count == 6)
    check("minOS: minimumOSVersion read", r.apps[0].minimumOSVersion == "16.0")
    check("minOS: minimumOsVersion (iTunes spelling) read", r.apps[1].minimumOSVersion == "15.0")
    check("minOS: minOSVersion (AltStore spelling) read", r.apps[2].minimumOSVersion == "14.0")
    check("minOS: minimumIOSVersion read", r.apps[3].minimumOSVersion == "13.0")
    check("minOS: numeric minimumOSVersion coerces", r.apps[4].minimumOSVersion == "16")
    check("minOS: absent stays empty", r.apps[5].minimumOSVersion == "")

    // Per-version spellings other than minOSVersion.
    let perVersionMinOS = BruSourceParser.parse(data: data("""
    {
      "name": "PV MinOS Repo", "identifier": "com.alt.pvminos",
      "apps": [
        { "name": "PV Exact", "bundleIdentifier": "com.alt.pvminos.exact",
          "versions": [
            { "version": "2.0", "minimumOSVersion": "17.2",
              "downloadURL": "https://example.com/a.ipa", "size": 1 }
          ] },
        { "name": "PV LowerS", "bundleIdentifier": "com.alt.pvminos.lowers",
          "versions": [
            { "version": "2.0", "minimumOsVersion": "17.1",
              "downloadURL": "https://example.com/b.ipa", "size": 1 }
          ] }
      ]
    }
    """), sourceURL: nil, sourceID: "p10", sourceName: "Fallback")
    check("minOS: per-version minimumOSVersion read",
          perVersionMinOS.apps[0].minimumOSVersion == "17.2")
    check("minOS: per-version minimumOsVersion read",
          perVersionMinOS.apps[1].minimumOSVersion == "17.1")
}

// MARK: - (5) Category variants

do {
    let json = """
    {
      "bruStoreVersion": 1,
      "name": "Category Repo",
      "identifier": "test.cat",
      "apps": [
        { "name": "Category", "bundleID": "com.test.cat.a", "version": "1.0",
          "category": "Games", "downloadURL": "https://example.com/a.ipa" },
        { "name": "Section", "bundleID": "com.test.cat.b", "version": "1.0",
          "Section": "Utilities", "downloadURL": "https://example.com/b.ipa" },
        { "name": "Categories", "bundleID": "com.test.cat.c", "version": "1.0",
          "categories": ["", "Entertainment", "Other"], "downloadURL": "https://example.com/c.ipa" },
        { "name": "Categories Empty", "bundleID": "com.test.cat.d", "version": "1.0",
          "categories": [], "downloadURL": "https://example.com/d.ipa" },
        { "name": "Genre", "bundleID": "com.test.cat.e", "version": "1.0",
          "genre": "Photo & Video", "downloadURL": "https://example.com/e.ipa" },
        { "name": "Absent", "bundleID": "com.test.cat.f", "version": "1.0",
          "downloadURL": "https://example.com/f.ipa" }
      ],
      "tweaks": [
        { "name": "Cat Tweak", "bundleID": "com.test.cat.tweak", "version": "1.0",
          "categories": ["Tweaks", "Utilities"], "downloadURL": "https://example.com/t.dylib" }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                  sourceID: "p11", sourceName: "Fallback")
    check("category: app count", r.apps.count == 6)
    check("category: category read", r.apps[0].category == "Games")
    check("category: Section read", r.apps[1].category == "Utilities")
    check("category: categories array — first non-empty element wins",
          r.apps[2].category == "Entertainment")
    check("category: empty categories array stays empty", r.apps[3].category == "")
    check("category: genre read", r.apps[4].category == "Photo & Video")
    check("category: absent stays empty", r.apps[5].category == "")
    check("category: tweak categories array read",
          r.tweaks.count == 1 && r.tweaks[0].category == "Tweaks")

    // Per-version category (same chain, current entry only).
    let pvCat = BruSourceParser.parse(data: data("""
    {
      "name": "PV Cat Repo", "identifier": "com.alt.pvcat",
      "apps": [
        { "name": "PV Cat", "bundleIdentifier": "com.alt.pvcat.app",
          "versions": [
            { "version": "2.0", "category": "social",
              "downloadURL": "https://example.com/a.ipa", "size": 1 }
          ] },
        { "name": "PV Categories", "bundleIdentifier": "com.alt.pvcat.arr",
          "versions": [
            { "version": "2.0", "categories": ["lifestyle"],
              "downloadURL": "https://example.com/b.ipa", "size": 1 }
          ] }
      ]
    }
    """), sourceURL: nil, sourceID: "p12", sourceName: "Fallback")
    check("category: per-version category read", pvCat.apps[0].category == "social")
    check("category: per-version categories array read", pvCat.apps[1].category == "lifestyle")
}

// MARK: - (6) Screenshot shapes

do {
    let sourceURL = URL(string: "https://example.com/repo.json")!
    let json = """
    {
      "bruStoreVersion": 1,
      "name": "Shot Shapes Repo",
      "identifier": "test.shotshapes",
      "apps": [
        {
          "name": "Object Form",
          "bundleID": "com.test.shots.obj",
          "version": "1.0",
          "downloadURL": "https://example.com/a.ipa",
          "screenshots": [
            { "imageURL": "https://example.com/obj1.png", "width": 1179, "height": 2556 },
            { "imageURL": "https://example.com/obj2.png" }
          ]
        },
        {
          "name": "Mixed Form",
          "bundleID": "com.test.shots.mixed",
          "version": "1.0",
          "downloadURL": "https://example.com/b.ipa",
          "screenshots": [
            "https://example.com/plain.png",
            { "imageURL": "shots/relative-obj.png" },
            "ht tp://bad url/shot.png",
            { "width": 100 }
          ]
        },
        {
          "name": "Universal Dict",
          "bundleID": "com.test.shots.dict",
          "version": "1.0",
          "downloadURL": "https://example.com/c.ipa",
          "screenshots": {
            "iphone": [
              "https://example.com/iphone1.png",
              { "imageURL": "https://example.com/iphone2.png", "width": 1179, "height": 2556 }
            ],
            "ipad": [
              { "imageURL": "https://example.com/ipad1.png", "width": 1668, "height": 2388 }
            ]
          }
        },
        {
          "name": "ScreenshotUrls Key",
          "bundleID": "com.test.shots.urls",
          "version": "1.0",
          "downloadURL": "https://example.com/d.ipa",
          "screenshotUrls": [
            "https://example.com/su1.png",
            "https://example.com/su2.png"
          ]
        },
        {
          "name": "Ipad ScreenshotUrls Key",
          "bundleID": "com.test.shots.ipadurls",
          "version": "1.0",
          "downloadURL": "https://example.com/e.ipa",
          "ipadScreenshotUrls": ["https://example.com/ipad-su.png"]
        },
        {
          "name": "Single String",
          "bundleID": "com.test.shots.single",
          "version": "1.0",
          "downloadURL": "https://example.com/f.ipa",
          "screenshots": "https://example.com/only.png"
        },
        {
          "name": "Per-Version Object Shots",
          "bundleID": "com.test.shots.pvobj",
          "version": "1.0",
          "downloadURL": "https://example.com/g.ipa",
          "versions": [
            { "version": "2.0",
              "screenshots": [{ "imageURL": "https://example.com/pv-obj.png" }],
              "downloadURL": "https://example.com/g-2.0.ipa", "size": 1 }
          ]
        },
        {
          "name": "Absent",
          "bundleID": "com.test.shots.absent",
          "version": "1.0",
          "downloadURL": "https://example.com/h.ipa"
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: sourceURL,
                                  sourceID: "p13", sourceName: "Fallback")
    check("screenshots: app count", r.apps.count == 8)
    check("screenshots: official object form read (imageURL)",
          r.apps[0].screenshots.map { $0.absoluteString }
            == ["https://example.com/obj1.png", "https://example.com/obj2.png"])
    check("screenshots: mixed array — plain kept, object resolved, bad + imageless skipped",
          r.apps[1].screenshots.map { $0.absoluteString }
            == ["https://example.com/plain.png",
                "https://example.com/shots/relative-obj.png"])
    check("screenshots: universal dict — iPhone first, then iPad",
          r.apps[2].screenshots.map { $0.absoluteString }
            == ["https://example.com/iphone1.png",
                "https://example.com/iphone2.png",
                "https://example.com/ipad1.png"])
    check("screenshots: screenshotUrls fallback key read",
          r.apps[3].screenshots.map { $0.absoluteString }
            == ["https://example.com/su1.png", "https://example.com/su2.png"])
    check("screenshots: ipadScreenshotUrls fallback key read",
          r.apps[4].screenshots.map { $0.absoluteString }
            == ["https://example.com/ipad-su.png"])
    check("screenshots: single string wrapped to one element",
          r.apps[5].screenshots.map { $0.absoluteString }
            == ["https://example.com/only.png"])
    check("screenshots: per-version object-form screenshots read",
          r.apps[6].screenshots.map { $0.absoluteString }
            == ["https://example.com/pv-obj.png"])
    check("screenshots: absent stays empty", r.apps[7].screenshots == [])
}

// MARK: - (7) APT: minimum iOS from Depends firmware

do {
    func aptApps(_ dependsLine: String?) -> [BruApp] {
        var stanza = """
        Package: com.test.aptapp
        Name: APT App
        Version: 1.2.3
        Description: APT description.
        Filename: ./aptapp.ipa
        Size: 12345
        Section: Utilities
        Author: APT Dev
        """
        if let depends = dependsLine {
            // The literal above ends WITHOUT a trailing newline
            // (the closing """ sits on the next line), so the
            // Depends line needs its own leading "\n" — without
            // it, it glues onto the Author line and the stanza
            // parses as one "Author: APT DevDepends: ..." field.
            stanza += "\nDepends: \(depends)\n"
        }
        stanza += "\n"
        let base = URL(string: "https://apt.example.com/")!
        return BruAPTParser.parsePackages(stanza, baseURL: base,
                                          sourceID: "p14", sourceName: "APT Repo").apps
    }

    check("apt firmware: single firmware dep",
          aptApps("firmware (>= 15.0)").first?.minimumOSVersion == "15.0")
    check("apt firmware: among several dependencies",
          aptApps("mobilesubstrate, firmware (>= 16.2), preferenceloader").first?.minimumOSVersion == "16.2")
    check("apt firmware: alternatives — first alternative wins",
          aptApps("firmware (>= 14.0) | firmware (>= 15.0)").first?.minimumOSVersion == "14.0")
    check("apt firmware: no firmware dep stays empty",
          aptApps("mobilesubstrate, preferenceloader").first?.minimumOSVersion == "")
    check("apt firmware: no Depends line stays empty",
          aptApps(nil).first?.minimumOSVersion == "")
    check("apt firmware: bare firmware with no version stays empty",
          aptApps("firmware").first?.minimumOSVersion == "")
    check("apt firmware: ceiling (<=) is not a floor",
          aptApps("firmware (<= 16.0)").first?.minimumOSVersion == "")
    check("apt firmware: capitalised Firmware counts",
          aptApps("Firmware (>= 15.0)").first?.minimumOSVersion == "15.0")
    check("apt firmware: patch version kept",
          aptApps("firmware (>= 15.4.1)").first?.minimumOSVersion == "15.4.1")
    check("apt firmware: >> relation counts as a floor",
          aptApps("firmware (>> 14.8)").first?.minimumOSVersion == "14.8")
    check("apt firmware: = relation counts as a floor",
          aptApps("firmware (= 17.0)").first?.minimumOSVersion == "17.0")
    check("apt firmware: << relation is a ceiling, not a floor",
          aptApps("firmware (<< 17.0)").first?.minimumOSVersion == "")
    // The other APT fields are untouched by the firmware change.
    let kept = aptApps("firmware (>= 15.0)").first
    check("apt firmware: description + category + version still parsed",
          kept?.description == "APT description."
            && kept?.category == "Utilities"
            && kept?.version == "1.2.3")
    check("apt firmware: screenshots stay [] (Packages has none)",
          kept?.screenshots == [])
}

// MARK: - (8) Refresh repopulates all four fields into a wiped record

if !diskUsable {
    print("SKIP refresh-repopulate: Documents tree already exists (real data present); not touching it")
} else {
    let server = LoopbackTestServer()
    server.setHandler(path: "/v113-repo.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data("""
            {
              "name": "V113 Repo",
              "identifier": "test.v113refresh",
              "apps": [
                {
                  "name": "Wiped App",
                  "bundleIdentifier": "com.test.wiped113",
                  "developerName": "Test Dev",
                  "localizedDescription": "Fresh long description from the repo.",
                  "category": "games",
                  "iconURL": "https://example.com/icon.png",
                  "screenshots": [
                    { "imageURL": "https://example.com/shot1.png", "width": 1179, "height": 2556 },
                    "shots/shot2.png"
                  ],
                  "versions": [
                    {
                      "version": "2.0",
                      "versionDescription": "Fresh notes.",
                      "minOSVersion": "17.0",
                      "downloadURL": "\(server.baseURL.absoluteString)/wiped.ipa",
                      "size": 777
                    }
                  ]
                }
              ]
            }
            """.utf8))
    }
    do {
        try server.start()
        let repoURL = server.baseURL.appendingPathComponent("v113-repo.json").absoluteString

        // Stored record as v1.0.11's decode left it: the app exists
        // but description / screenshots / category / minimumOS
        // are all empty.
        let wipedApp = BruApp(name: "Wiped App", bundleID: "com.test.wiped113",
                              version: "1.0", description: "", screenshots: [],
                              category: "", minimumOSVersion: "")
        let store = await MainActor.run { BruSourceStore() }
        await MainActor.run {
            store.addSource(from: makeSource(
                id: "wipe-113", name: "V113 Repo", identifier: "test.v113refresh",
                urlString: repoURL, isEnabled: true, apps: [wipedApp]))
        }
        let before = await MainActor.run { store.source(id: "wipe-113")?.apps.first }
        check("refresh-repopulate: stored app starts wiped on all four fields",
              before?.description == "" && before?.screenshots == []
                && before?.category == "" && before?.minimumOSVersion == "")

        await store.refreshSource(id: "wipe-113")

        let after = await MainActor.run { store.source(id: "wipe-113")?.apps.first }
        check("refresh-repopulate: refresh restores the description (localizedDescription)",
              after?.description == "Fresh long description from the repo.")
        check("refresh-repopulate: refresh restores 2 screenshots (object + relative forms)",
              after?.screenshots.map { $0.absoluteString }
                == ["https://example.com/shot1.png",
                    "\(server.baseURL.absoluteString)/shots/shot2.png"])
        check("refresh-repopulate: refresh restores the category",
              after?.category == "games")
        check("refresh-repopulate: refresh restores minimum iOS from the per-version minOSVersion",
              after?.minimumOSVersion == "17.0")
        check("refresh-repopulate: versionDescription restored too",
              after?.versionDescription == "Fresh notes.")
        let errorAfter = await MainActor.run { store.source(id: "wipe-113")?.errorMessage }
        check("refresh-repopulate: no refresh error", errorAfter == nil)

        // The restore must also survive the save: sources.json on
        // disk (what a relaunch reads) carries the fresh fields.
        let onDisk = sourcesOnDisk().first { $0.id == "wipe-113" }?.apps.first
        check("refresh-repopulate: restored description persisted to sources.json",
              onDisk?.description == "Fresh long description from the repo.")
        check("refresh-repopulate: restored screenshots persisted to sources.json",
              onDisk?.screenshots.count == 2)
        check("refresh-repopulate: restored category persisted to sources.json",
              onDisk?.category == "games")
        check("refresh-repopulate: restored minimum iOS persisted to sources.json",
              onDisk?.minimumOSVersion == "17.0")

        // A second refresh with the same repo keeps the fields
        // (no wipe-on-second-refresh regression).
        await store.refreshSource(id: "wipe-113")
        let twice = await MainActor.run { store.source(id: "wipe-113")?.apps.first }
        check("refresh-repopulate: second refresh keeps all four fields",
              twice?.description == "Fresh long description from the repo."
                && twice?.screenshots.count == 2
                && twice?.category == "games"
                && twice?.minimumOSVersion == "17.0")

        server.stop()
        cleanTree()
    } catch {
        check("refresh-repopulate: loopback server started", false)
        server.stop()
        cleanTree()
    }
}

print("BruParserV113HostTest: \(passed)/\(total) passed")
if failed > 0 {
    print("FAILED \(failed) checks")
    exit(1)
}

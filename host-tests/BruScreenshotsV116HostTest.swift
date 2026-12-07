// BruScreenshotsV116HostTest.swift
//
// BrewStore v1.1.6 host test — the "screenshotURLs" alias + the
// screenshot-key survey, and the refresh refill per new shape.
//
// Cause (parser, PROVEN on device by Devon's Diagnostics count of
// 0 and confirmed against the live files): BrewStore's parser only
// read "screenshots" (+ the iTunes "screenshotUrls" /
// "ipadScreenshotUrls"), but the repos Devon actually uses carry
// screenshots under "screenshotURLs" (capital URLS) — the AltStore
// Classic key. CyPwn (https://ipa.cypwn.xyz/cypwn.json, every app),
// RetroArch's altstore.json, BitcoreWallet's AltStore guide and
// SideStore's own app-source docs all use it, and Feather's
// AltSourceKit decodes it as the fallback to "screenshots" — which
// is exactly why Feather showed CyPwn screenshots and BrewStore
// showed none, while the "screenshots" test repo worked. AppTesters
// carries no screenshot field at all (Devon said NO to the App
// Store enrichment 2026-12-06, so those apps stay screenshot-less
// by his choice — section (6) pins that: no key, no screenshots,
// nothing invented).
//
// Coverage:
//   (1) CyPwn proof shape: the live CyPwn apps (Power Warriors
//       18.0, CloverPit-1.4.3) as published — "screenshotURLs"
//       string arrays parse to the exact URLs.
//   (2) "screenshotURLs" in EVERY JSON parse path: BrewStore
//       native, AltStore family, Scarlet (Tweaked), ESign flat
//       array — all funnel through buildApp, all must fill.
//   (3) "screenshotURLs" in every value shape: string array,
//       Screenshot objects ({imageURL} and {"url"} —
//       AltSourceKit's CodingKeys), mixed arrays, {iphone,ipad}
//       dict (lowercase and capitalised device keys), single
//       string, bad elements skipped with good ones kept.
//   (4) Per-version placement: a versions entry carrying
//       "screenshotURLs" fills a top level that has none; a
//       top-level "screenshots" still wins over a versions
//       "screenshotURLs".
//   (5) Precedence + defensive aliases: "screenshots" wins over
//       "screenshotURLs" when both are present; "screenshot"
//       (singular), "screenshotsURL", "ipadScreenshotURLs",
//       "iphoneScreenshotUrls" / "iphoneScreenshotURLs" all read.
//   (6) No invention: an app with no screenshot key at all
//       (the AppTesters shape) still yields [].
//   (7) Refresh refill per new shape: a stored record whose app
//       has screenshots [] is refreshed from a loopback repo
//       whose apps carry "screenshotURLs" (AltStore family AND
//       BrewStore native) — the stored record gains the
//       screenshots in memory AND in sources.json on disk, and a
//       second refresh keeps them.
//
// Compiles the REAL BrewModels.swift, BruSourceParser.swift and
// BrewStores.swift (with the test-only Combine module +
// BruStoresStubs.swift, as in BruScreenshotsDescriptionsHostTest).
//
// Run (from host-tests/):
//   ./run-host-tests.sh
//
// NOTE on disk side effects: the refresh section runs ONLY when
// neither Documents/BrewStore/ nor the legacy Documents/BruStore/
// exists yet and deletes the whole tree it creates afterwards. When
// either already exists that section SKIPs (prints SKIP, exits 0),
// never failing on real user data. The parser sections touch no
// disk and always run.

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

func shots(_ app: BruApp) -> [String] { app.screenshots.map { $0.absoluteString } }

// MARK: - (1) CyPwn proof shape (as published)

do {
    let json = """
    {
      "name": "CyPwn IPA Library",
      "identifier": "xyz.cypwn.ipalibrary",
      "subtitle": "CyPwn's Exclusive IPA Library",
      "iconURL": "https://repo.cypwn.xyz/assets/images/cypwn_small.png",
      "website": "https://ipa.cypwn.xyz",
      "sourceURL": "https://ipa.cypwn.xyz/cypwn.json",
      "tintColor": "FFC300",
      "apps": [
        {
          "name": "Power Warriors 18.0",
          "bundleIdentifier": "com.ZombiAriel.Power-Warriors",
          "developerName": "Power Warriors 18.0 x CyPwn",
          "version": "18",
          "versionDate": "2026-06-27",
          "downloadURL": "https://ipa.cypwn.xyz/ipas/Power Warriors 18.0.ipa",
          "localizedDescription": "Power Warriors iOS port by mancha",
          "iconURL": "https://ipa.cypwn.xyz/serve/icons/Power Warriors 18.0.png",
          "tintColor": "FFC300",
          "size": 174126530,
          "screenshotURLs": [
            "https://ipa.cypwn.xyz/serve/screenshots/Power Warriors 18.0/Power Warriors 18.0-0.png"
          ]
        },
        {
          "name": "CloverPit-1.4.3",
          "bundleIdentifier": "com.PanikArcade.CloverPit",
          "developerName": "CloverPit-1.4.3 x CyPwn",
          "version": "1.4.3",
          "versionDate": "2026-04-17",
          "downloadURL": "https://ipa.cypwn.xyz/ipas/CloverPit-1.4.3.ipa",
          "localizedDescription": "A rogue-lite slot machine nightmare",
          "iconURL": "https://ipa.cypwn.xyz/serve/icons/CloverPit-1.4.3.png",
          "tintColor": "FFC300",
          "size": 145888378,
          "screenshotURLs": [
            "https://ipa.cypwn.xyz/serve/screenshots/CloverPit-1.4.3/CloverPit-1.4.3-0.png",
            "https://ipa.cypwn.xyz/serve/screenshots/CloverPit-1.4.3/CloverPit-1.4.3-1.png",
            "https://ipa.cypwn.xyz/serve/screenshots/CloverPit-1.4.3/CloverPit-1.4.3-2.png",
            "https://ipa.cypwn.xyz/serve/screenshots/CloverPit-1.4.3/CloverPit-1.4.3-3.png",
            "https://ipa.cypwn.xyz/serve/screenshots/CloverPit-1.4.3/CloverPit-1.4.3-4.png"
          ]
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json),
                                   sourceURL: URL(string: "https://ipa.cypwn.xyz/cypwn.json"),
                                   sourceID: "cypwn", sourceName: "CyPwn")
    check("cypwn: 2 apps parsed", r.apps.count == 2)
    check("cypwn: Power Warriors screenshotURLs -> 1 screenshot",
          shots(r.apps[0]) == ["https://ipa.cypwn.xyz/serve/screenshots/Power%20Warriors%2018.0/Power%20Warriors%2018.0-0.png"])
    check("cypwn: CloverPit screenshotURLs -> 5 screenshots",
          r.apps[1].screenshots.count == 5)
    check("cypwn: CloverPit first + last URLs exact",
          shots(r.apps[1]).first == "https://ipa.cypwn.xyz/serve/screenshots/CloverPit-1.4.3/CloverPit-1.4.3-0.png"
            && shots(r.apps[1]).last == "https://ipa.cypwn.xyz/serve/screenshots/CloverPit-1.4.3/CloverPit-1.4.3-4.png")
}

// MARK: - (2) "screenshotURLs" in every parse path

do {
    // BrewStore native.
    let native = """
    {
      "bruStoreVersion": 1,
      "name": "Native Repo",
      "identifier": "test.native",
      "apps": [
        {
          "name": "Native App",
          "bundleID": "com.test.native",
          "version": "1.0",
          "downloadURL": "https://example.com/native.ipa",
          "screenshotURLs": ["https://example.com/n1.png", "https://example.com/n2.png"]
        }
      ]
    }
    """
    let rn = BruSourceParser.parse(data: data(native), sourceURL: nil,
                                    sourceID: "n", sourceName: "Native Repo")
    check("paths: native screenshotURLs filled",
          shots(rn.apps[0]) == ["https://example.com/n1.png", "https://example.com/n2.png"])

    // AltStore family.
    let alt = """
    {
      "name": "Alt Repo",
      "identifier": "test.alt",
      "apps": [
        {
          "name": "Alt App",
          "bundleIdentifier": "com.test.alt",
          "version": "1.0",
          "downloadURL": "https://example.com/alt.ipa",
          "screenshotURLs": ["https://example.com/a1.png"]
        }
      ]
    }
    """
    let ra = BruSourceParser.parse(data: data(alt), sourceURL: nil,
                                    sourceID: "a", sourceName: "Alt Repo")
    check("paths: altstore screenshotURLs filled",
          shots(ra.apps[0]) == ["https://example.com/a1.png"])

    // Scarlet (Tweaked).
    let scarlet = """
    {
      "META": { "repoName": "Scarlet Repo", "repoIcon": "https://example.com/icon.png" },
      "Tweaked": [
        {
          "name": "Scarlet App",
          "bundleID": "com.test.scarlet",
          "version": "1.0",
          "down": "https://example.com/scarlet.ipa",
          "screenshotURLs": ["https://example.com/s1.png", "https://example.com/s2.png", "https://example.com/s3.png"]
        }
      ]
    }
    """
    let rs = BruSourceParser.parse(data: data(scarlet), sourceURL: nil,
                                    sourceID: "s", sourceName: "Scarlet Repo")
    check("paths: scarlet screenshotURLs filled",
          shots(rs.apps[0]) == ["https://example.com/s1.png", "https://example.com/s2.png", "https://example.com/s3.png"])

    // ESign flat array.
    let esign = """
    [
      {
        "name": "ESign App",
        "bundleIdentifier": "com.test.esign",
        "version": "1.0",
        "downloadURL": "https://example.com/esign.ipa",
        "screenshotURLs": ["https://example.com/e1.png"]
      }
    ]
    """
    let re = BruSourceParser.parse(data: data(esign), sourceURL: nil,
                                    sourceID: "e", sourceName: "ESign Repo")
    check("paths: esign flat screenshotURLs filled",
          shots(re.apps[0]) == ["https://example.com/e1.png"])
}

// MARK: - (3) "screenshotURLs" value shapes

do {
    let json = """
    {
      "name": "Shapes Repo",
      "identifier": "test.shapes",
      "apps": [
        {
          "name": "Objects",
          "bundleID": "com.test.objects",
          "version": "1.0",
          "downloadURL": "https://example.com/o.ipa",
          "screenshotURLs": [
            { "imageURL": "https://example.com/obj1.png", "width": 320, "height": 480 },
            { "url": "https://example.com/obj2.png" }
          ]
        },
        {
          "name": "Mixed",
          "bundleID": "com.test.mixed",
          "version": "1.0",
          "downloadURL": "https://example.com/m.ipa",
          "screenshotURLs": [
            "https://example.com/plain.png",
            { "imageURL": "https://example.com/obj.png" },
            "ht tp://bad",
            12345
          ]
        },
        {
          "name": "Grouped",
          "bundleID": "com.test.grouped",
          "version": "1.0",
          "downloadURL": "https://example.com/g.ipa",
          "screenshotURLs": {
            "iPhone": ["https://example.com/iphone1.png"],
            "iPad": [{ "imageURL": "https://example.com/ipad1.png" }]
          }
        },
        {
          "name": "Single",
          "bundleID": "com.test.single",
          "version": "1.0",
          "downloadURL": "https://example.com/s.ipa",
          "screenshotURLs": "https://example.com/only.png"
        },
        {
          "name": "Relative",
          "bundleID": "com.test.relative",
          "version": "1.0",
          "downloadURL": "https://example.com/r.ipa",
          "screenshotURLs": ["shots/rel.png"]
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json),
                                   sourceURL: URL(string: "https://example.com/repo.json"),
                                   sourceID: "sh", sourceName: "Shapes Repo")
    check("shapes: objects imageURL + url both read",
          shots(r.apps[0]) == ["https://example.com/obj1.png", "https://example.com/obj2.png"])
    check("shapes: mixed array keeps good, skips bad elements",
          shots(r.apps[1]) == ["https://example.com/plain.png", "https://example.com/obj.png"])
    check("shapes: grouped dict capitalised iPhone/iPad keys, iPhone first",
          shots(r.apps[2]) == ["https://example.com/iphone1.png", "https://example.com/ipad1.png"])
    check("shapes: single string wrapped to one element",
          shots(r.apps[3]) == ["https://example.com/only.png"])
    check("shapes: relative URL resolved against source URL",
          shots(r.apps[4]) == ["https://example.com/shots/rel.png"])
}

// MARK: - (3b) Spaced URLs are percent-encoded, never dropped or double-encoded

do {
    let json = """
    {
      "name": "Spaces Repo",
      "identifier": "test.spaces",
      "apps": [
        {
          "name": "Spaced Shot",
          "bundleID": "com.test.spacedshot",
          "version": "1.0",
          "downloadURL": "https://example.com/My App.ipa",
          "screenshotURLs": ["https://example.com/shots/My App 1.png"]
        },
        {
          "name": "Already Encoded",
          "bundleID": "com.test.encoded",
          "version": "1.0",
          "downloadURL": "https://example.com/Already%20Encoded.ipa",
          "screenshotURLs": ["https://example.com/shots/Already%20Encoded.png"]
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                   sourceID: "sp", sourceName: "Spaces Repo")
    check("spaces: spaced screenshot URL percent-encoded to %20",
          shots(r.apps[0]) == ["https://example.com/shots/My%20App%201.png"])
    check("spaces: spaced downloadURL percent-encoded to %20",
          r.apps[0].downloadURL?.absoluteString == "https://example.com/My%20App.ipa")
    check("spaces: already-encoded screenshot URL NOT double-encoded",
          shots(r.apps[1]) == ["https://example.com/shots/Already%20Encoded.png"])
    check("spaces: already-encoded downloadURL NOT double-encoded",
          r.apps[1].downloadURL?.absoluteString == "https://example.com/Already%20Encoded.ipa")
}

// MARK: - (4) Per-version placement

do {
    let json = """
    {
      "name": "Versions Repo",
      "identifier": "test.versions",
      "apps": [
        {
          "name": "PerVersion Only",
          "bundleID": "com.test.perversion",
          "version": "2.0",
          "downloadURL": "https://example.com/pv.ipa",
          "versions": [
            {
              "version": "2.0",
              "date": "2026-01-01T00:00:00Z",
              "downloadURL": "https://example.com/pv2.ipa",
              "screenshotURLs": ["https://example.com/pv1.png", "https://example.com/pv2.png"]
            },
            {
              "version": "1.0",
              "date": "2025-01-01T00:00:00Z",
              "downloadURL": "https://example.com/pv1.ipa",
              "screenshotURLs": ["https://example.com/old.png"]
            }
          ]
        },
        {
          "name": "TopLevel Wins",
          "bundleID": "com.test.topwins",
          "version": "2.0",
          "downloadURL": "https://example.com/tw.ipa",
          "screenshots": ["https://example.com/top.png"],
          "versions": [
            {
              "version": "2.0",
              "date": "2026-01-01T00:00:00Z",
              "downloadURL": "https://example.com/tw2.ipa",
              "screenshotURLs": ["https://example.com/version.png"]
            }
          ]
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                   sourceID: "v", sourceName: "Versions Repo")
    check("per-version: current entry screenshotURLs fill top level",
          shots(r.apps[0]) == ["https://example.com/pv1.png", "https://example.com/pv2.png"])
    check("per-version: older entry's screenshots NOT used",
          !shots(r.apps[0]).contains("https://example.com/old.png"))
    check("per-version: top-level screenshots wins over versions screenshotURLs",
          shots(r.apps[1]) == ["https://example.com/top.png"])
}

// MARK: - (5) Precedence + defensive aliases

do {
    let json = """
    {
      "name": "Alias Repo",
      "identifier": "test.alias",
      "apps": [
        {
          "name": "Both Keys",
          "bundleID": "com.test.both",
          "version": "1.0",
          "downloadURL": "https://example.com/b.ipa",
          "screenshots": ["https://example.com/spec.png"],
          "screenshotURLs": ["https://example.com/classic.png"]
        },
        {
          "name": "Singular",
          "bundleID": "com.test.singular",
          "version": "1.0",
          "downloadURL": "https://example.com/sg.ipa",
          "screenshot": ["https://example.com/singular.png"]
        },
        {
          "name": "Singular URL",
          "bundleID": "com.test.singularurl",
          "version": "1.0",
          "downloadURL": "https://example.com/su.ipa",
          "screenshotsURL": ["https://example.com/su.png"]
        },
        {
          "name": "iPad Classic",
          "bundleID": "com.test.ipadclassic",
          "version": "1.0",
          "downloadURL": "https://example.com/ip.ipa",
          "ipadScreenshotURLs": ["https://example.com/ipad.png"]
        },
        {
          "name": "iPhone iTunes",
          "bundleID": "com.test.iphoneitunes",
          "version": "1.0",
          "downloadURL": "https://example.com/iph.ipa",
          "iphoneScreenshotUrls": ["https://example.com/iphone.png"]
        },
        {
          "name": "iPhone Classic",
          "bundleID": "com.test.iphoneclassic",
          "version": "1.0",
          "downloadURL": "https://example.com/iphc.ipa",
          "iphoneScreenshotURLs": ["https://example.com/iphonec.png"]
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                   sourceID: "al", sourceName: "Alias Repo")
    check("precedence: screenshots wins over screenshotURLs",
          shots(r.apps[0]) == ["https://example.com/spec.png"])
    check("alias: screenshot singular read",
          shots(r.apps[1]) == ["https://example.com/singular.png"])
    check("alias: screenshotsURL read",
          shots(r.apps[2]) == ["https://example.com/su.png"])
    check("alias: ipadScreenshotURLs read",
          shots(r.apps[3]) == ["https://example.com/ipad.png"])
    check("alias: iphoneScreenshotUrls read",
          shots(r.apps[4]) == ["https://example.com/iphone.png"])
    check("alias: iphoneScreenshotURLs read",
          shots(r.apps[5]) == ["https://example.com/iphonec.png"])
}

// MARK: - (6) No invention: no screenshot key -> no screenshots

do {
    // The AppTesters shape: name, bundleIdentifier, version,
    // versionDate, downloadURL, localizedDescription, iconURL —
    // and no screenshot field of any spelling.
    let json = """
    {
      "name": "AppTesters IPA Repo",
      "identifier": "com.apptesters.repo",
      "apps": [
        {
          "name": "Clarity",
          "bundleIdentifier": "com.moodtools.thoughtdiary",
          "version": "5.5.29",
          "versionDate": "2026-12-06",
          "downloadURL": "https://example.com/clarity.ipa",
          "localizedDescription": "CBT Self Help Journal",
          "iconURL": "https://example.com/clarity.png"
        }
      ]
    }
    """
    let r = BruSourceParser.parse(data: data(json), sourceURL: nil,
                                   sourceID: "at", sourceName: "AppTesters")
    check("no-invent: AppTesters shape yields no screenshots",
          r.apps[0].screenshots.isEmpty)
    check("no-invent: description still parsed from the same app",
          r.apps[0].description == "CBT Self Help Journal")
}

// MARK: - (7) Refresh refill per new shape (AltStore family + native)

if !diskUsable {
    print("SKIP refresh-refill: Documents tree already exists (real data present); not touching it")
} else {
    let server = LoopbackTestServer()
    server.setHandler(path: "/alias-repo.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data("""
            {
              "name": "Alias Repo",
              "identifier": "test.aliasrefresh",
              "apps": [
                {
                  "name": "Alias App",
                  "bundleIdentifier": "com.test.aliasapp",
                  "version": "1.0",
                  "downloadURL": "https://example.com/alias.ipa",
                  "screenshotURLs": [
                    "https://example.com/a1.png",
                    "https://example.com/a2.png"
                  ]
                }
              ]
            }
            """.utf8))
    }
    server.setHandler(path: "/native-repo.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data("""
            {
              "bruStoreVersion": 1,
              "name": "Native Repo",
              "identifier": "test.nativerefresh",
              "apps": [
                {
                  "name": "Native App",
                  "bundleID": "com.test.nativeapp",
                  "version": "1.0",
                  "downloadURL": "https://example.com/native.ipa",
                  "screenshotURLs": ["https://example.com/n1.png"]
                }
              ]
            }
            """.utf8))
    }
    do {
        try server.start()
        let aliasURL = server.baseURL.appendingPathComponent("alias-repo.json").absoluteString
        let nativeURL = server.baseURL.appendingPathComponent("native-repo.json").absoluteString

        // Stored records as a pre-v1.1.6 decode left them: the apps
        // exist but their screenshots are [].
        let wipedAlias = BruApp(name: "Alias App", bundleID: "com.test.aliasapp",
                               version: "1.0", description: "", screenshots: [])
        let wipedNative = BruApp(name: "Native App", bundleID: "com.test.nativeapp",
                                version: "1.0", description: "", screenshots: [])
        let store = await MainActor.run { BruSourceStore() }
        await MainActor.run {
            store.addSource(from: makeSource(
                id: "refill-alt", name: "Alias Repo", identifier: "test.aliasrefresh",
                urlString: aliasURL, isEnabled: true, apps: [wipedAlias]))
            store.addSource(from: makeSource(
                id: "refill-native", name: "Native Repo", identifier: "test.nativerefresh",
                urlString: nativeURL, isEnabled: true, apps: [wipedNative]))
        }
        let beforeAlt = await MainActor.run { store.source(id: "refill-alt")?.apps.first }
        let beforeNative = await MainActor.run { store.source(id: "refill-native")?.apps.first }
        check("refill: stored apps start wiped",
              beforeAlt?.screenshots == [] && beforeNative?.screenshots == [])

        await store.refreshSource(id: "refill-alt")
        await store.refreshSource(id: "refill-native")

        let afterAlt = await MainActor.run { store.source(id: "refill-alt")?.apps.first }
        let afterNative = await MainActor.run { store.source(id: "refill-native")?.apps.first }
        check("refill: altstore refresh restores 2 screenshots from screenshotURLs",
              shots(afterAlt ?? BruApp(name: "", bundleID: "")) == ["https://example.com/a1.png", "https://example.com/a2.png"])
        check("refill: native refresh restores 1 screenshot from screenshotURLs",
              shots(afterNative ?? BruApp(name: "", bundleID: "")) == ["https://example.com/n1.png"])
        let errAlt = await MainActor.run { store.source(id: "refill-alt")?.errorMessage }
        let errNative = await MainActor.run { store.source(id: "refill-native")?.errorMessage }
        check("refill: no refresh errors", errAlt == nil && errNative == nil)

        // The refill must also survive the save: sources.json on
        // disk (what a relaunch reads) carries the fresh fields.
        let diskAlt = sourcesOnDisk().first { $0.id == "refill-alt" }?.apps.first
        let diskNative = sourcesOnDisk().first { $0.id == "refill-native" }?.apps.first
        check("refill: altstore screenshots persisted to sources.json",
              diskAlt?.screenshots.count == 2)
        check("refill: native screenshots persisted to sources.json",
              diskNative?.screenshots.count == 1)

        // A second refresh keeps the fields (no wipe-on-second-
        // refresh regression).
        await store.refreshSource(id: "refill-alt")
        let twice = await MainActor.run { store.source(id: "refill-alt")?.apps.first }
        check("refill: second refresh keeps screenshots",
              twice?.screenshots.count == 2)

        server.stop()
        cleanTree()
    } catch {
        check("refill: loopback server started", false)
        server.stop()
        cleanTree()
    }
}

print("PASS \(passed)/\(total)")
if failed > 0 {
    print("FAILED \(failed) checks")
    exit(1)
}

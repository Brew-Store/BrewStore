// BruSourceParserHostTest.swift
//
// BrewStore v1.0.0 host test — BruSourceParser only.
// Run: swiftc BruModelsHostStub.swift \
//        ../Sources/BrewStore/Sources/BrewPayment.swift \
//        ../Sources/BrewStore/Sources/BruSourceParser.swift \
//        BruSourceParserHostTest.swift -o /tmp/bru-source-test && /tmp/bru-source-test
// (from ~/workspace/brewstore/host-tests/, with the toolchain swiftc.)
// Foundation only; no UIKit / SwiftUI.
// v1.0.6: the parser calls priceValue() from BrewPayment.swift,
// so that file joins this compile (same in run-host-tests.sh).

import Foundation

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

// MARK: - Fixtures

let bruStoreJSON = """
{
  "bruStoreVersion": 1,
  "name": "Bru Test Repo",
  "identifier": "store.bru.test",
  "iconURL": "https://example.com/icon.png",
  "apps": [
    {
      "name": "App One",
      "bundleID": "com.test.appone",
      "developerName": "Dev One",
      "version": "1.2.3",
      "versionDate": "2026-11-20",
      "versionDescription": "First release",
      "downloadURL": "https://example.com/appone.ipa",
      "iconURL": "https://example.com/appone.png",
      "subtitle": "A test app",
      "category": "Utilities",
      "size": 123456,
      "minimumOSVersion": "17.0"
    },
    {
      "name": "App Two",
      "bundleIdentifier": "com.test.apptwo",
      "version": "0.9",
      "downloadURL": "https://example.com/apptwo.ipa"
    }
  ],
  "tweaks": [
    {
      "name": "Cool Tweak",
      "bundleID": "com.test.cooltweak",
      "version": "2.0",
      "downloadURL": "https://example.com/cool.deb",
      "description": "Makes things cool",
      "tweakType": "deb",
      "category": "Tweaks"
    }
  ]
}
"""

let altStoreJSON = """
{
  "name": "Alt Repo",
  "identifier": "com.alt.repo",
  "iconURL": "https://example.com/alt.png",
  "subtitle": "Alt subtitle",
  "apps": [
    {
      "name": "Old App",
      "bundleIdentifier": "com.alt.old",
      "developerName": "Alt Dev",
      "subtitle": "old",
      "version": "1.0",
      "versionDate": "2025-01-01",
      "versionDescription": "old notes",
      "downloadURL": "https://example.com/old.ipa",
      "iconURL": "https://example.com/old.png",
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
      "name": "Plain App",
      "bundleIdentifier": "com.alt.plain",
      "version": "3.1",
      "versionDate": "2026-06-15T10:30:00.123Z",
      "downloadURL": "https://example.com/plain.ipa"
    }
  ]
}
"""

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
      "description": "A tweaked game",
      "bundleID": "com.scarlet.game",
      "screenshots": ["https://example.com/shot1.png"]
    }
  ]
}
"""

let esignObjectJSON = """
{
  "name": "ESign Repo",
  "identifier": "esign.repo",
  "apps": [
    { "name": "Signed App", "bundleIdentifier": "com.esign.app",
      "version": "1.0", "downloadURL": "https://example.com/signed.ipa",
      "iconURL": "https://example.com/signed.png" }
  ]
}
"""

let esignArrayJSON = """
[
  { "name": "Array App", "identifier": "com.esign.array",
    "version": "5.0", "downloadURL": "https://example.com/array.ipa" },
  { "name": "Array Two", "bundleID": "com.esign.array2",
    "version": "5.1", "downloadURL": "https://example.com/array2.ipa" }
]
"""

let unknownJSON = """
{ "hello": "world", "count": 3 }
"""

@main struct BruSourceParserHostTestMain {
    static func main() {

// MARK: - BrewStore native

do {
    let r = BruSourceParser.parse(data: data(bruStoreJSON), sourceURL: nil,
                                  sourceID: "src-1", sourceName: "Fallback")
    check("bruStore format", r.format == .bruStore)
    check("bruStore name", r.name == "Bru Test Repo")
    check("bruStore identifier", r.identifier == "store.bru.test")
    check("bruStore icon", r.iconURL?.absoluteString == "https://example.com/icon.png")
    check("bruStore app count", r.apps.count == 2)
    check("bruStore tweak count", r.tweaks.count == 1)
    let one = r.apps[0]
    check("bruStore bundleID key", one.bundleID == "com.test.appone")
    check("bruStore version", one.version == "1.2.3")
    check("bruStore developer", one.developerName == "Dev One")
    check("bruStore versionDescription", one.versionDescription == "First release")
    check("bruStore downloadURL", one.downloadURL?.absoluteString == "https://example.com/appone.ipa")
    check("bruStore subtitle", one.subtitle == "A test app")
    check("bruStore category", one.category == "Utilities")
    check("bruStore size", one.size == 123456)
    check("bruStore minOS", one.minimumOSVersion == "17.0")
    check("bruStore yyyy-MM-dd date", one.versionDate != nil)
    if let date = one.versionDate {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: date)
        check("bruStore date is 2026-11-20", comps.year == 2026 && comps.month == 11 && comps.day == 20)
    }
    let two = r.apps[1]
    check("bruStore bundleIdentifier key", two.bundleID == "com.test.apptwo")
    check("bruStore missing fields default", two.developerName == "" && two.subtitle == ""
        && two.category == "" && two.size == nil && two.versionDate == nil
        && two.versionDescription == "" && two.iconURL == nil)
    let tweak = r.tweaks[0]
    check("bruStore tweak name", tweak.name == "Cool Tweak")
    check("bruStore tweak type", tweak.tweakType == .deb)
    check("bruStore tweak download", tweak.downloadURL?.absoluteString == "https://example.com/cool.deb")
    check("bruStore tweak enabled", tweak.isEnabled == true)
    check("bruStore sourceID stamped", one.sourceID == "src-1")
    check("bruStore sourceName stamped", one.sourceName == "Bru Test Repo")
}

// MARK: - AltStore (versions array picks latest)

do {
    let r = BruSourceParser.parse(data: data(altStoreJSON), sourceURL: nil,
                                  sourceID: "src-2", sourceName: "Fallback")
    check("altStore format", r.format == .altStore)
    check("altStore name", r.name == "Alt Repo")
    check("altStore app count", r.apps.count == 2)
    let old = r.apps[0]
    check("altStore latest version wins", old.version == "2.0")
    check("altStore latest download wins", old.downloadURL?.absoluteString == "https://example.com/new.ipa")
    check("altStore latest notes win", old.versionDescription == "new notes")
    check("altStore latest size wins", old.size == 999)
    check("altStore top-level fields kept", old.developerName == "Alt Dev" && old.subtitle == "old")
    check("altStore latest date parsed", old.versionDate != nil)
    let plain = r.apps[1]
    check("altStore fractional ISO date", plain.versionDate != nil)
    check("altStore no versions uses top-level", plain.version == "3.1")
    check("altStore detectFormat", BruSourceParser.detectFormat(data: data(altStoreJSON), sourceURL: nil) == .altStore)
}

// MARK: - Scarlet

do {
    let r = BruSourceParser.parse(data: data(scarletJSON), sourceURL: nil,
                                  sourceID: "src-3", sourceName: "Fallback")
    check("scarlet format", r.format == .scarlet)
    check("scarlet repoName", r.name == "Scarlet Repo")
    check("scarlet repoIcon", r.iconURL?.absoluteString == "https://example.com/scarlet.png")
    check("scarlet app count", r.apps.count == 1)
    let app = r.apps[0]
    check("scarlet down is downloadURL", app.downloadURL?.absoluteString == "https://example.com/tweaked.ipa")
    check("scarlet dev is developer", app.developerName == "Scarlet Dev")
    check("scarlet bundleID", app.bundleID == "com.scarlet.game")
    check("scarlet category", app.category == "Games")
    check("scarlet screenshots", app.screenshots.count == 1
        && app.screenshots[0].absoluteString == "https://example.com/shot1.png")
    check("scarlet detectFormat", BruSourceParser.detectFormat(data: data(scarletJSON), sourceURL: nil) == .scarlet)
}

// MARK: - ESign object + array forms

do {
    let url = URL(string: "https://example.com/esign.json")!
    let r = BruSourceParser.parse(data: data(esignObjectJSON), sourceURL: url,
                                  sourceID: "src-4", sourceName: "Fallback")
    check("esign object format", r.format == .esign)
    check("esign object app count", r.apps.count == 1)
    check("esign object app", r.apps[0].bundleID == "com.esign.app"
        && r.apps[0].downloadURL?.absoluteString == "https://example.com/signed.ipa")

    let r2 = BruSourceParser.parse(data: data(esignArrayJSON), sourceURL: nil,
                                   sourceID: "src-5", sourceName: "Fallback")
    check("esign array format", r2.format == .esign)
    check("esign array app count", r2.apps.count == 2)
    check("esign array identifier key", r2.apps[0].bundleID == "com.esign.array")
    check("esign array bundleID key", r2.apps[1].bundleID == "com.esign.array2")
    check("esign array detectFormat", BruSourceParser.detectFormat(data: data(esignArrayJSON), sourceURL: nil) == .esign)
}

// MARK: - Feather / Maple / Krava hint labelling

do {
    let featherURL = URL(string: "https://feather.example.com/repo.json")!
    let f = BruSourceParser.detectFormat(data: data(altStoreJSON), sourceURL: featherURL)
    check("feather hint by URL", f == .feather)
    let mapleURL = URL(string: "https://maplesign.example.com/apps.json")!
    let m = BruSourceParser.detectFormat(data: data(altStoreJSON), sourceURL: mapleURL)
    check("maple hint by URL", m == .mapleSign)
    let kravaURL = URL(string: "https://krava.example.com/repo.json")!
    let k = BruSourceParser.detectFormat(data: data(altStoreJSON), sourceURL: kravaURL)
    check("krava hint by URL", k == .kravaSign)
    // Hint via document name when the URL says nothing.
    let namedJSON = altStoreJSON.replacingOccurrences(of: "\"Alt Repo\"", with: "\"MapleSign Repo\"")
    let mn = BruSourceParser.detectFormat(data: data(namedJSON), sourceURL: nil)
    check("maple hint by repo name", mn == .mapleSign)
    let featheredJSON = altStoreJSON.replacingOccurrences(of: "\"Alt Repo\"", with: "\"Feather Store\"")
    let fn = BruSourceParser.detectFormat(data: data(featheredJSON), sourceURL: nil)
    check("feather hint by repo name", fn == .feather)
}

// MARK: - Unknown / bad input

do {
    let r = BruSourceParser.parse(data: data(unknownJSON), sourceURL: nil,
                                  sourceID: "src-9", sourceName: "Fallback Name")
    check("unknown format", r.format == .unknown)
    check("unknown empty apps", r.apps.isEmpty)
    check("unknown empty tweaks", r.tweaks.isEmpty)
    check("unknown falls back to sourceName", r.name == "Fallback Name")
    check("unknown detectFormat", BruSourceParser.detectFormat(data: data(unknownJSON), sourceURL: nil) == .unknown)
    let bad = BruSourceParser.parse(data: Data("not json at all".utf8), sourceURL: nil,
                                    sourceID: "src-9", sourceName: "Fallback Name")
    check("garbage data is unknown", bad.format == .unknown && bad.apps.isEmpty)
    check("empty data is unknown",
          BruSourceParser.detectFormat(data: Data(), sourceURL: nil) == .unknown)
}

// MARK: - Date formats directly

do {
    check("date ISO no fraction", BruSourceParser.parseDate("2026-01-02T03:04:05Z") != nil)
    check("date ISO fraction", BruSourceParser.parseDate("2026-01-02T03:04:05.789Z") != nil)
    check("date yyyy-MM-dd", BruSourceParser.parseDate("2026-01-02") != nil)
    check("date garbage is nil", BruSourceParser.parseDate("not a date") == nil)
    check("date nil is nil", BruSourceParser.parseDate(nil) == nil)
    check("date empty is nil", BruSourceParser.parseDate("") == nil)
}

print("PASS \(passed)/\(total)")
if failed > 0 {
    print("FAILED \(failed) checks")
    exit(1)
}
    }
}

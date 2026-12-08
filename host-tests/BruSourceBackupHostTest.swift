// BruSourceBackupHostTest.swift
//
// BrewStore v1.3.1 build 30 host test — BruSourceBackup only.
// Run: swiftc ../Sources/BrewStore/Sources/BruSourceBackup.swift
//        BruSourceBackupHostTest.swift -o /tmp/bru-backup-test
//        && /tmp/bru-backup-test
// (from ~/workspace/brustore-131/host-tests/, with the toolchain
// swiftc.) Foundation only; no UIKit / SwiftUI. The picker and
// share-sheet UI are source proof (§6) — they do not compile on
// the Linux host.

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

@main struct BruSourceBackupHostTestMain {
    static func main() {

// MARK: - §1. Render: every URL, in order, one per line

do {
    let rendered = BruSourceBackup.render(urlStrings: [
        "https://example.com/a.json",
        "https://example.com/b.json",
        "http://plain.example.com/repo.json",
    ])
    check("render: writes all 3 URLs",
          rendered.written == 3)
    check("render: one URL per line, in list order",
          rendered.text == "https://example.com/a.json\nhttps://example.com/b.json\nhttp://plain.example.com/repo.json\n")
    check("render: empty list renders empty",
          BruSourceBackup.render(urlStrings: []).text == "")
    check("render: empty list writes 0",
          BruSourceBackup.render(urlStrings: []).written == 0)
}

do {
    // Unusable URLs are skipped, and the count says so: empty,
    // not-a-URL, wrong scheme, no host, and a local file:// URL
    // (an imported repo JSON) that no other device could re-add.
    let rendered = BruSourceBackup.render(urlStrings: [
        "https://good.example.com/repo.json",
        "",
        "not a url",
        "ftp://files.example.com/repo.json",
        "https://",
        "file:///var/mobile/Documents/BrewStore/Sources/local.json",
        "https://also-good.example.com/apps.json",
    ])
    check("render: skips unusable URLs, keeps the good ones in order",
          rendered.text == "https://good.example.com/repo.json\nhttps://also-good.example.com/apps.json\n")
    check("render: written count is the good URLs only",
          rendered.written == 2)
    check("render: trims surrounding whitespace before writing",
          BruSourceBackup.render(urlStrings: ["  https://spaced.example.com/r.json  "]).text
          == "https://spaced.example.com/r.json\n")
    check("render: uppercase scheme is still a URL",
          BruSourceBackup.render(urlStrings: ["HTTPS://upper.example.com/r.json"]).written == 1)
}

// MARK: - §2. Parse: in order, blanks skipped, dupes + invalid counted

do {
    let parsed = BruSourceBackup.parse(
        text: "https://a.example.com/r.json\nhttps://b.example.com/r.json\nhttps://c.example.com/r.json\n",
        existingURLs: [])
    check("parse: toAdd keeps file order",
          parsed.toAdd == ["https://a.example.com/r.json",
                           "https://b.example.com/r.json",
                           "https://c.example.com/r.json"])
    check("parse: clean file has no duplicates or invalid lines",
          parsed.duplicates == 0 && parsed.invalid == 0)
}

do {
    let parsed = BruSourceBackup.parse(
        text: "\nhttps://a.example.com/r.json\n\n   \nhttps://b.example.com/r.json\n\n",
        existingURLs: [])
    check("parse: blank lines are skipped, not counted",
          parsed.toAdd == ["https://a.example.com/r.json", "https://b.example.com/r.json"]
          && parsed.duplicates == 0 && parsed.invalid == 0)
}

do {
    // Existing URLs are duplicates; a repeat inside the file is a
    // duplicate too (it would be in the list by then); invalid
    // lines are counted, not fatal.
    let parsed = BruSourceBackup.parse(
        text: """
        https://already.example.com/r.json
        https://new.example.com/r.json
        not a url
        https://new.example.com/r.json
        ftp://files.example.com/r.json
        https://also-new.example.com/r.json
        """,
        existingURLs: ["https://already.example.com/r.json"])
    check("parse: only new URLs are added, in order",
          parsed.toAdd == ["https://new.example.com/r.json",
                           "https://also-new.example.com/r.json"])
    check("parse: existing URL + in-file repeat count as 2 duplicates",
          parsed.duplicates == 2)
    check("parse: non-URL + wrong-scheme lines count as 2 invalid",
          parsed.invalid == 2)
}

do {
    // CRLF endings and a leading UTF-8 BOM (a hand-edited file)
    // parse exactly like plain LF text.
    let parsed = BruSourceBackup.parse(
        text: "\u{FEFF}https://a.example.com/r.json\r\nhttps://b.example.com/r.json\r\n",
        existingURLs: [])
    check("parse: BOM + CRLF handled",
          parsed.toAdd == ["https://a.example.com/r.json", "https://b.example.com/r.json"]
          && parsed.duplicates == 0 && parsed.invalid == 0)
    // A line that is only whitespace around a URL still parses.
    let spaced = BruSourceBackup.parse(
        text: "  https://a.example.com/r.json  \n",
        existingURLs: [])
    check("parse: surrounding whitespace trimmed",
          spaced.toAdd == ["https://a.example.com/r.json"])
}

// MARK: - §3. Summary: plain language for every outcome

do {
    check("summary: added only",
          BruSourceBackup.summary(added: 3, duplicates: 0, invalid: 0)
          == "Added 3 sources.")
    check("summary: singular added",
          BruSourceBackup.summary(added: 1, duplicates: 0, invalid: 0)
          == "Added 1 source.")
    check("summary: added + duplicates + invalid",
          BruSourceBackup.summary(added: 2, duplicates: 1, invalid: 2)
          == "Added 2 sources. Skipped 1 duplicate. 2 lines were not valid source URLs.")
    check("summary: duplicates only",
          BruSourceBackup.summary(added: 0, duplicates: 5, invalid: 0)
          == "Skipped 5 duplicates.")
    check("summary: invalid only",
          BruSourceBackup.summary(added: 0, duplicates: 0, invalid: 1)
          == "1 line was not a valid source URL.")
    check("summary: nothing at all",
          BruSourceBackup.summary(added: 0, duplicates: 0, invalid: 0)
          == "Nothing was added — the backup had no new source URLs.")
}

// MARK: - §4. Round-trip: render -> parse restores the list

do {
    let urls = [
        "https://one.example.com/repo.json",
        "http://two.example.com/apps.json",
        "https://three.example.com/r.json",
    ]
    let rendered = BruSourceBackup.render(urlStrings: urls)
    let parsed = BruSourceBackup.parse(text: rendered.text, existingURLs: [])
    check("round-trip: parse of the export restores every URL in order",
          parsed.toAdd == urls && parsed.duplicates == 0 && parsed.invalid == 0)
    // And a second import of the same file adds nothing: every
    // line is now a duplicate.
    let again = BruSourceBackup.parse(text: rendered.text, existingURLs: Set(urls))
    check("round-trip: re-importing the same file is all duplicates",
          again.toAdd.isEmpty && again.duplicates == urls.count && again.invalid == 0)
}

// MARK: - §5. Decode: UTF-8, UTF-16 fallback, garbage fails

do {
    check("decode: UTF-8 text decodes",
          BruSourceBackup.decode("https://a.example.com/r.json\n".data(using: .utf8)!)
          == "https://a.example.com/r.json\n")
    check("decode: UTF-16 text decodes",
          BruSourceBackup.decode("https://a.example.com/r.json\n".data(using: .utf16)!)
          == "https://a.example.com/r.json\n")
    check("decode: non-text bytes fail",
          BruSourceBackup.decode(Data([0xFF, 0xFE, 0x00, 0xD8])) == nil)
}

// MARK: - §6. Source proof (SwiftUI halves — see the header)

let fm = FileManager.default
let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
let candidateRoots = [envRoot, "../", ".", "../../brustore"]
    .compactMap { $0 }
    .map { ($0 as NSString).expandingTildeInPath }
var sourcesDir: String?
for root in candidateRoots {
    let dir = (root as NSString).appendingPathComponent("Sources/BrewStore")
    if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("Views/SourcesView.swift")) {
        sourcesDir = dir
        break
    }
}
check("Sources/BrewStore found (set $BRU_REPO or run from host-tests/)", sourcesDir != nil)

if let sourcesDir {
    func readView() -> String? {
        let path = (sourcesDir as NSString).appendingPathComponent("Views/SourcesView.swift")
        return try? String(contentsOfFile: path, encoding: .utf8)
    }
    if let view = readView() {
        check("§6: Add Source sheet has an Export Sources button",
              view.contains("Export Sources"))
        check("§6: Add Source sheet has an Import Sources button",
              view.contains("Import Sources"))
        check("§6: export renders through BruSourceBackup.render",
              view.contains("BruSourceBackup.render"))
        check("§6: export passes ALL sources, not only enabled ones",
              view.contains("state.sources.sources.map"))
        check("§6: export offers the file through a ShareLink",
              view.contains("ShareLink(item:"))
        check("§6: import uses a .txt file importer",
              view.contains(".plainText"))
        check("§6: import parses through BruSourceBackup.parse",
              view.contains("BruSourceBackup.parse"))
        check("§6: import adds through the normal store flow, in order",
              view.contains("addSources(urlStrings: parsed.toAdd)"))
        check("§6: import reports through BruSourceBackup.summary",
              view.contains("BruSourceBackup.summary"))
        // The import path must only add: extract importBackup's
        // body (it is the last function in the file) and assert
        // it never removes or replaces anything.
        if let range = view.range(of: "private func importBackup") {
            let body = String(view[range.lowerBound...])
            check("§6: import never removes a source",
                  !body.contains("removeSource("))
            check("§6: import never wipes the list",
                  !body.contains("sources = [") && !body.contains("sources.removeAll"))
        } else {
            check("§6: importBackup function found", false)
        }
    } else {
        check("SourcesView.swift readable", false)
    }
}

// MARK: - Summary

print("PASS \(passed)/\(total)")
if failed > 0 {
    print("FAILED \(failed) checks")
    exit(1)
}

    }
}

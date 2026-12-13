// BruStoresV112HostTest.swift
//
// BrewStore v1.0.12 host test — persistence + decode (Worker A).
//
// THE BUG (Devon, 1.0.11, 2026-12-06): sources.json HAS sources but
// the Sources tab is empty. v1.0.11's tolerant decode + purge removal
// are in the build, so load() still drops his records at decode with
// some field shape the v1.0.11 probe did not cover — and the drop was
// invisible (see below).
//
// PROBE (host, real BruSourceStore relaunch, before the fix — 74 cases):
//   - size 1e30 CRASHES the process: Int64(Double) traps (SIGILL) on
//     out-of-range values, and BruTolerantDecode.int64 called Int64(v)
//     directly. size -1e30 traps the same way.
//   - size "1,234,567" -> nil; price "$2.99" / "2.99 USD" -> nil;
//     versionDate RFC 2822 -> nil; bare year "2024" -> 2024 seconds
//     after the 1970 epoch (mis-coerced, not nil); numeric string
//     "789000000" -> epoch 1995 instead of reference-date 2026.
//   - iconURL " " -> a %20 URL on Linux (JSONDecoder's URL decode
//     calls URL(string:) on the raw value; corelibs accepts what
//     Apple Foundation rejects).
//   - apps / tweaks as a SINGLE OBJECT -> [] (not wrapped).
//   - format "BruStore" / "altstore" / "ALTSTORE" -> .unknown.
//   - screenshots [good, 123, good] -> [] (the whole array lost).
//   - top-level dict {"sources": [...]} and a lone dict record ->
//     sources 0, dropped 0, detail nil: COMPLETELY INVISIBLE.
//   - empty file (0 bytes) and "null" -> sources 0, dropped 0,
//     detail nil: COMPLETELY INVISIBLE (unreadable was true
//     internally, but nothing reported it).
//   - CyPwn source: memory 0, disk 1, dropped 0 — the v1.0.5
//     load-time filter silently hiding a user-added source: exactly
//     the "file has it, tab doesn't" symptom class.
//   - 1e400 in a file: JSONSerialization rejects the WHOLE file
//     ("data is not in the correct format") — v1.0.12 reported
//     it as one drop with the reason instead of hiding it.
//     v1.3.2 build 36's whole-array fast-path load decodes it
//     tolerantly instead (source loads, size nil); see the
//     1e400 section below.
//
// THE FIX (v1.0.12, under test here):
//   - BruTolerantDecode.int64(fromDouble:): finite out-of-range
//     clamps to Int64.min/max, NaN/inf -> nil, never traps.
//   - numericString: strips thousands separators, currency symbols
//     ($ € £) and trailing codes ("2.99 USD") for size/price.
//   - parseDateString: bare year ("2024" -> 2024-01-01) BEFORE the
//     numeric branch; numeric strings use the same >1e9 epoch /
//     <1e9 reference-date rule as JSON numbers; RFC 2822 added.
//   - url/urlArray: decode strings first + trim, so "" / " " are
//     nil on both platforms; urlArray/stringArray walk mixed arrays
//     element by element instead of dropping the whole field.
//   - BruSource.decodeElements wraps a single object as [one].
//   - BruSourceFormat init?(rawValue:) is case-insensitive and
//     accepts the old "BruStore" spelling.
//   - loadRecords: strips a leading UTF-8 BOM; a top-level dict
//     decodes its "sources" array (BruSource loads only) or itself
//     as one record; returns rawCount, unreadableDetail and
//     droppedRaw (preview + dict per dropped record).
//   - CyPwn load filter REMOVED: the v1.0.5 removal was about the
//     built-in library, which no longer ships; the filter was a
//     one-time migration with six versions to run, and as a
//     permanent rule it hid any user-added source with that URL.
//     A CyPwn source present now is user-added and loads normally.
//   - Unreadable files are visible: lastLoadDropped = 1 and
//     lastLoadDropDetail = the unreadable reason (all three stores).
//   - Damaged rows: BruDamagedSource + BruSourceStore.damagedSources
//     (one row per dropped record, in file order) + private
//     preservedRawRecords; save() merges the preserved rows back
//     into the file; removeDamagedSource(id:) removes row + raw
//     record; re-adding a damaged URL replaces the damaged row;
//     diskRawRecordCount() counts top-level elements via
//     JSONSerialization only.
//
// NOTE on dict records: after this fix a dict record cannot fail
// BruSource decode at all (the tolerant init only throws when the
// value is not a keyed container, and loadRecords only decodes
// dicts), so the only droppable records in practice are non-object
// top-level elements. The dict-carrying side of the damaged-row
// plumbing (urlString extraction, re-add replacement) is therefore
// exercised below with an injected row for the replacement logic,
// while the file-level path is exercised with non-object elements.
//
// Compiles the REAL BrewStores.swift (with the test-only Combine
// module + BruStoresStubs.swift, as in BruStoresHostTest.swift)
// plus the real BrewModels, BrewSigningModels, BrewSigningOptions,
// BrewDownloader, BrewSourceParser, BrewAPTParser, BrewURLCodes,
// ZipArchive and ZipInflate, and the test-only LoopbackTestServer
// helper.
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

func writeSources(_ text: String) {
    try? fm.createDirectory(at: BruPaths.sourcesURL, withIntermediateDirectories: true)
    try! text.data(using: .utf8)!.write(to: sourcesFile, options: .atomic)
}

func writeSourcesData(_ data: Data) {
    try? fm.createDirectory(at: BruPaths.sourcesURL, withIntermediateDirectories: true)
    try! data.write(to: sourcesFile, options: .atomic)
}

func makeSource(id: String, name: String, identifier: String, urlString: String,
                isEnabled: Bool, apps: [BruApp] = [], tweaks: [BruTweak] = []) -> BruSource {
    BruSource(
        id: id, name: name, identifier: identifier, urlString: urlString,
        iconURL: nil, subtitle: "", format: .unknown, isEnabled: isEnabled,
        apps: apps, tweaks: tweaks, lastRefresh: nil, errorMessage: nil)
}

/// Load the store from whatever is in sources.json right now.
func loadSources() async -> (store: BruSourceStore, sources: [BruSource], dropped: Int, detail: String?) {
    let store = await MainActor.run { BruSourceStore() }
    let sources = await MainActor.run { store.sources }
    let dropped = await MainActor.run { store.lastLoadDropped }
    let detail = await MainActor.run { store.lastLoadDropDetail }
    return (store, sources, dropped, detail)
}

// MARK: - (a) Coercions: every hostile shape from the probe loads

if !diskUsable {
    print("SKIP coercions: Documents tree already exists (real data present); not touching it")
} else {
    // Two sources: one carrying every app-level hostile shape, one
    // carrying the single-object apps/tweaks + format spellings.
    // Each shape below either dropped the record, crashed, or
    // mis-coerced before v1.0.12 (see the header probe list).
    let coerceJSON = """
    [{"id":"coerce-1","name":"Coerce Repo","identifier":"com.probe.coerce","urlString":"https://example.com/coerce.json","iconURL":null,"subtitle":"","format":"altstore","isEnabled":true,"lastRefresh":null,"errorMessage":null,
     "apps":[
       {"name":"Float Size","bundleID":"com.probe.float","version":"1.0","size":12345678.0},
       {"name":"Big Float Size","bundleID":"com.probe.bigfloat","version":"1.0","size":1.5e9},
       {"name":"Huge Size","bundleID":"com.probe.huge","version":"1.0","size":1e30},
       {"name":"Neg Huge Size","bundleID":"com.probe.neghuge","version":"1.0","size":-1e30},
       {"name":"Comma Size","bundleID":"com.probe.comma","version":"1.0","size":"1,234,567"},
       {"name":"Neg Size","bundleID":"com.probe.neg","version":"1.0","size":-5},
       {"name":"Dollar Price","bundleID":"com.probe.dollar","version":"1.0","price":"$2.99"},
       {"name":"Suffix Price","bundleID":"com.probe.suffix","version":"1.0","price":"2.99 USD"},
       {"name":"Euro Price","bundleID":"com.probe.euro","version":"1.0","price":"€4.50"},
       {"name":"Free Price","bundleID":"com.probe.free","version":"1.0","price":"free"},
       {"name":"RFC Date","bundleID":"com.probe.rfc","version":"1.0","versionDate":"Tue, 01 May 2024 12:00:00 +0000"},
       {"name":"Bare Year","bundleID":"com.probe.year","version":"1.0","versionDate":"2024"},
       {"name":"Ref String Date","bundleID":"com.probe.refstr","version":"1.0","versionDate":"789000000"},
       {"name":"Epoch String Date","bundleID":"com.probe.epochstr","version":"1.0","versionDate":"1714560000"},
       {"name":"Millis Date","bundleID":"com.probe.millis","version":"1.0","versionDate":"2024-05-01T12:00:00.123Z"},
       {"name":"Space Icon","bundleID":"com.probe.spaceicon","version":"1.0","iconURL":" "},
       {"name":"Empty Icon","bundleID":"com.probe.emptyicon","version":"1.0","iconURL":""},
       {"name":"Relative DL","bundleID":"com.probe.reldl","version":"1.0","downloadURL":"/dl/x.ipa"},
       {"name":"Bool Version","bundleID":"com.probe.boolver","version":true},
       {"bundleID":"com.probe.numname","version":"1.0","name":123},
       {"name":"Mixed Shots","bundleID":"com.probe.mixshots","version":"1.0","screenshots":["https://example.com/a.png",123,"https://example.com/b.png"]},
       {"name":"Number Shots","bundleID":"com.probe.numshots","version":"1.0","screenshots":[123]},
       {"name":"Min OS Number","bundleID":"com.probe.minos","version":"1.0","minimumOSVersion":17.0},
       {"name":"Upper Payment","bundleID":"com.probe.uppay","version":"1.0","paymentType":"URL"}
     ],
     "tweaks":[]},
     {"id":"single-1","name":"Single Repo","identifier":"com.probe.single","urlString":"https://example.com/single.json","iconURL":null,"subtitle":"","format":"BruStore","isEnabled":true,"lastRefresh":null,"errorMessage":null,
     "apps":{"name":"Solo App","bundleID":"com.probe.solo","version":"1.0"},
     "tweaks":{"id":"tw-solo","name":"Solo Tweak","bundleID":"com.probe.twsolo","version":"1.0","tweakType":"DYLIB"}}]
    """
    writeSources(coerceJSON)
    let (store, sources, dropped, _) = await loadSources()
    check("coerce: both sources load", sources.count == 2)
    check("coerce: no drops for any coerced shape", dropped == 0)
    let coerce = sources.first { $0.id == "coerce-1" }
    let apps = coerce?.apps ?? []
    func app(_ bundleID: String) -> BruApp? { apps.first { $0.bundleID == bundleID } }
    check("coerce: float size", app("com.probe.float")?.size == 12345678)
    check("coerce: big float size", app("com.probe.bigfloat")?.size == 1500000000)
    check("coerce: huge size clamps to Int64.max (no trap)",
          app("com.probe.huge")?.size == Int64.max)
    check("coerce: negative huge size clamps to Int64.min (no trap)",
          app("com.probe.neghuge")?.size == Int64.min)
    check("coerce: comma size", app("com.probe.comma")?.size == 1234567)
    check("coerce: negative size kept", app("com.probe.neg")?.size == -5)
    check("coerce: dollar price", app("com.probe.dollar")?.price == 2.99)
    check("coerce: suffix price", app("com.probe.suffix")?.price == 2.99)
    check("coerce: euro price", app("com.probe.euro")?.price == 4.5)
    check("coerce: 'free' price stays nil", app("com.probe.free")?.price == nil)
    check("coerce: RFC 2822 date",
          app("com.probe.rfc")?.versionDate?.timeIntervalSince1970 == 1714564800)
    check("coerce: bare year is 2024-01-01, not epoch+2024s",
          app("com.probe.year")?.versionDate?.timeIntervalSince1970 == 1704067200)
    check("coerce: numeric string below 1e9 is a reference date (2026-01-01)",
          app("com.probe.refstr")?.versionDate?.timeIntervalSince1970 == 1767307200)
    check("coerce: numeric string above 1e9 is epoch",
          app("com.probe.epochstr")?.versionDate?.timeIntervalSince1970 == 1714560000)
    check("coerce: millis date",
          (app("com.probe.millis")?.versionDate?.timeIntervalSince1970).map { abs($0 - 1714564800.123) < 0.001 } == true)
    check("coerce: whitespace iconURL is nil (not a %20 URL)",
          app("com.probe.spaceicon")?.iconURL == nil)
    check("coerce: empty iconURL is nil", app("com.probe.emptyicon")?.iconURL == nil)
    check("coerce: relative downloadURL kept",
          app("com.probe.reldl")?.downloadURL?.absoluteString == "/dl/x.ipa")
    check("coerce: bool version coerced", app("com.probe.boolver")?.version == "true")
    check("coerce: number name coerced", app("com.probe.numname")?.name == "123")
    check("coerce: mixed screenshots keep the good URLs",
          app("com.probe.mixshots")?.screenshots.count == 2)
    check("coerce: all-number screenshots degrade to empty",
          app("com.probe.numshots")?.screenshots.isEmpty == true)
    check("coerce: number minimumOSVersion coerced",
          app("com.probe.minos")?.minimumOSVersion == "17")
    check("coerce: uppercase paymentType coerced",
          app("com.probe.uppay")?.paymentType == .url)
    check("coerce: lowercase format maps to altStore", coerce?.format == .altStore)
    let single = sources.first { $0.id == "single-1" }
    check("coerce: old 'BruStore' spelling maps to bruStore", single?.format == .bruStore)
    check("coerce: apps as a single object wraps to one app",
          single?.apps.count == 1 && single?.apps.first?.bundleID == "com.probe.solo")
    check("coerce: tweaks as a single object wraps to one tweak",
          single?.tweaks.count == 1 && single?.tweaks.first?.bundleID == "com.probe.twsolo")
    check("coerce: uppercase tweakType coerced",
          single?.tweaks.first?.tweakType == .dylib)
    // And the coerced records survive a relaunch with the same values.
    let relaunched = await MainActor.run { BruSourceStore() }
    let reloaded = await MainActor.run { relaunched.sources }
    check("coerce: relaunch keeps both sources", reloaded.count == 2)
    check("coerce: relaunch keeps the clamped huge size",
          reloaded.first { $0.id == "coerce-1" }?.apps.first { $0.bundleID == "com.probe.huge" }?.size == Int64.max)
    check("coerce: relaunch keeps the single-object app",
          reloaded.first { $0.id == "single-1" }?.apps.count == 1)
    _ = store
    cleanTree()
}

// MARK: - (b) Top-level dict + BOM round-trips

if !diskUsable {
    print("SKIP top-level shapes: Documents tree already exists (real data present); not touching it")
} else {
    let good = makeSource(id: "top-1", name: "Top Repo", identifier: "test.top",
                          urlString: "https://example.com/top.json", isEnabled: true)
    let goodJSON = try! JSONEncoder().encode([good])
    let goodText = String(data: goodJSON, encoding: .utf8)!
    let goodRecord = String(goodText.dropFirst().dropLast())

    // {"sources": [...]} wrapper decodes its array.
    writeSources("{\"sources\": \(goodText)}")
    var loaded = await loadSources()
    check("top-level: {\"sources\": [...]} wrapper loads the source",
          loaded.sources.count == 1 && loaded.sources.first?.id == "top-1")
    check("top-level: wrapper reports no drops", loaded.dropped == 0)
    cleanTree()

    // A lone dict record loads as one source.
    writeSources(goodRecord)
    loaded = await loadSources()
    check("top-level: lone dict record loads as one source",
          loaded.sources.count == 1 && loaded.sources.first?.id == "top-1")
    cleanTree()

    // UTF-8 BOM prefix loads (stripped before parsing).
    var bom = Data([0xEF, 0xBB, 0xBF])
    bom.append(goodJSON)
    writeSourcesData(bom)
    loaded = await loadSources()
    check("top-level: BOM-prefixed file loads the source",
          loaded.sources.count == 1 && loaded.sources.first?.id == "top-1")
    // A save after a BOM load writes a plain array (the wrapper /
    // BOM are normalised away by the next save, not preserved).
    await MainActor.run { loaded.store.setEnabled(id: "top-1", isEnabled: false) }
    let afterSave = try? Data(contentsOf: sourcesFile)
    check("top-level: save after BOM load writes a plain array",
          afterSave?.first == UInt8(ascii: "["))
    let reloaded = await loadSources()
    check("top-level: saved file still loads, toggle kept",
          reloaded.sources.first?.isEnabled == false)
    cleanTree()
}

// MARK: - (c) Unreadable files are visible, never silent

if !diskUsable {
    print("SKIP unreadable files: Documents tree already exists (real data present); not touching it")
} else {
    // Empty file.
    writeSources("")
    let emptyBytes = try! Data(contentsOf: sourcesFile)
    var loaded = await loadSources()
    check("unreadable: empty file loads no sources", loaded.sources.isEmpty)
    check("unreadable: empty file counts as one drop", loaded.dropped == 1)
    check("unreadable: empty file names the reason",
          (loaded.detail ?? "").contains("is not valid JSON"))
    check("unreadable: empty file bytes unchanged after load",
          (try? Data(contentsOf: sourcesFile)) == emptyBytes)
    cleanTree()

    // "null".
    writeSources("null")
    loaded = await loadSources()
    check("unreadable: \"null\" loads no sources", loaded.sources.isEmpty)
    check("unreadable: \"null\" counts as one drop", loaded.dropped == 1)
    check("unreadable: \"null\" names a reason", loaded.detail != nil && !(loaded.detail!.isEmpty))
    cleanTree()

    // Garbage bytes.
    writeSources("{not json")
    let garbageBytes = try! Data(contentsOf: sourcesFile)
    loaded = await loadSources()
    check("unreadable: garbage loads no sources", loaded.sources.isEmpty)
    check("unreadable: garbage counts as one drop", loaded.dropped == 1)
    check("unreadable: garbage names the reason",
          (loaded.detail ?? "").contains("is not valid JSON"))
    check("unreadable: garbage bytes unchanged after load",
          (try? Data(contentsOf: sourcesFile)) == garbageBytes)
    cleanTree()

    // A number JSONSerialization cannot represent (1e400) used
    // to reject the WHOLE file at parse time (v1.0.12: reported
    // as one drop, file kept). v1.3.2 build 36's whole-array
    // fast-path load decodes it tolerantly instead: the source
    // loads, the unrepresentable size coerces to nil, and load
    // still never rewrites the file. Strictly more tolerant —
    // a file BrewStore itself wrote can never contain 1e400.
    writeSources("[{\"id\":\"inf-1\",\"name\":\"Inf\",\"identifier\":\"test.inf\",\"urlString\":\"https://example.com/inf.json\",\"isEnabled\":true,\"apps\":[{\"name\":\"Inf\",\"bundleID\":\"com.inf\",\"version\":\"1.0\",\"size\":1e400}],\"tweaks\":[]}]")
    let infBytes = try! Data(contentsOf: sourcesFile)
    loaded = await loadSources()
    check("tolerant: 1e400 file loads its source", loaded.sources.count == 1)
    check("tolerant: 1e400 size coerces to nil",
          loaded.sources.first?.apps.first?.size == nil)
    check("tolerant: 1e400 file bytes unchanged after load",
          (try? Data(contentsOf: sourcesFile)) == infBytes)
    cleanTree()
}

// MARK: - (d) CyPwn source loads and stays (filter removed)

if !diskUsable {
    print("SKIP CyPwn: Documents tree already exists (real data present); not touching it")
} else {
    let cypwnBoth = makeSource(id: "cypwn-both", name: "CyPwn", identifier: "xyz.cypwn.ipa",
                               urlString: "https://ipa.cypwn.xyz/cypwn.json", isEnabled: true)
    let cypwnURLOnly = makeSource(id: "cypwn-url", name: "CyPwn URL", identifier: "com.example.other",
                                  urlString: "https://ipa.cypwn.xyz/cypwn.json", isEnabled: true)
    let cypwnIDOnly = makeSource(id: "cypwn-id", name: "CyPwn ID", identifier: "xyz.cypwn.ipa",
                                 urlString: "https://example.com/other.json", isEnabled: true)
    let normal = makeSource(id: "normal-1", name: "Normal Repo", identifier: "com.example.repo",
                            urlString: "https://example.com/repo.json", isEnabled: true)
    try? fm.createDirectory(at: BruPaths.sourcesURL, withIntermediateDirectories: true)
    try! JSONEncoder().encode([cypwnBoth, cypwnURLOnly, cypwnIDOnly, normal]).write(to: sourcesFile, options: .atomic)
    let loaded = await loadSources()
    check("cypwn: all 4 rows load (filter removed)", loaded.sources.count == 4)
    check("cypwn: URL-matching row loads",
          loaded.sources.contains { $0.id == "cypwn-url" })
    check("cypwn: identifier-matching row loads",
          loaded.sources.contains { $0.id == "cypwn-id" })
    check("cypwn: disk count equals memory count",
          await MainActor.run { loaded.store.diskSources() }.count == 4)
    let relaunched = await MainActor.run { BruSourceStore() }
    check("cypwn: relaunch still lists all 4",
          await MainActor.run { relaunched.sources }.count == 4)
    // Adding a CyPwn URL as a new source also sticks.
    await MainActor.run {
        relaunched.addSource(from: makeSource(id: "cypwn-new", name: "CyPwn New",
                                              identifier: "xyz.cypwn.ipa",
                                              urlString: "https://ipa.cypwn.xyz/cypwn2.json",
                                              isEnabled: true))
    }
    let relaunched2 = await MainActor.run { BruSourceStore() }
    check("cypwn: newly added CyPwn URL survives a relaunch",
          await MainActor.run { relaunched2.sources }.contains { $0.id == "cypwn-new" })
    cleanTree()
}

// MARK: - (e) Damaged rows: create, preserve across save, remove, re-add

if !diskUsable {
    print("SKIP damaged rows: Documents tree already exists (real data present); not touching it")
} else {
    let good = makeSource(id: "good-1", name: "Good Repo", identifier: "test.good",
                          urlString: "https://example.com/good.json", isEnabled: true)
    let goodJSON = String(data: try! JSONEncoder().encode(good), encoding: .utf8)!
    // One good record + one non-object element ("x").
    writeSources("[\(goodJSON),\"x\"]")
    let bytesBefore = try! Data(contentsOf: sourcesFile)
    let loaded = await loadSources()
    check("damaged: good source loads", loaded.sources.count == 1)
    check("damaged: one drop reported", loaded.dropped == 1)
    let damaged = await MainActor.run { loaded.store.damagedSources }
    check("damaged: one damaged row", damaged.count == 1)
    check("damaged: row id falls back to damaged-<index> (index among dropped rows)", damaged.first?.id == "damaged-0")
    check("damaged: row name falls back to 'Damaged source'", damaged.first?.name == "Damaged source")
    check("damaged: row urlString is empty (non-object has none)", damaged.first?.urlString == "")
    check("damaged: row error names the drop",
          (damaged.first?.errorDetail ?? "").contains("not an object"))
    check("damaged: row preview is the raw element", damaged.first?.rawPreview == "\"x\"")
    check("damaged: diskRawRecordCount counts the damaged element",
          await MainActor.run { loaded.store.diskRawRecordCount() } == 2)
    check("damaged: diskSources counts only the decoded row",
          await MainActor.run { loaded.store.diskSources() }.count == 1)
    check("damaged: file bytes unchanged after load",
          (try? Data(contentsOf: sourcesFile)) == bytesBefore)

    // A subsequent save (toggling the good source) must NOT remove
    // the damaged element from the file.
    await MainActor.run { loaded.store.setEnabled(id: "good-1", isEnabled: false) }
    check("damaged: diskRawRecordCount still 2 after a save",
          await MainActor.run { loaded.store.diskRawRecordCount() } == 2)
    let afterSaveRaw = try? JSONSerialization.jsonObject(with: Data(contentsOf: sourcesFile)) as? [Any]
    check("damaged: file still holds 2 top-level elements after a save",
          afterSaveRaw?.count == 2)
    check("damaged: the damaged element is still the string \"x\" after a save",
          afterSaveRaw?[1] as? String == "x")
    check("damaged: the toggle itself persisted",
          await MainActor.run { loaded.store.sources }.first?.isEnabled == false)
    // Relaunch: the damaged row is still there (the "x" round-tripped
    // as "x", not as {} becoming a phantom source).
    let relaunched = await loadSources()
    check("damaged: relaunch keeps the good source",
          relaunched.sources.count == 1)
    check("damaged: relaunch keeps the damaged row",
          await MainActor.run { relaunched.store.damagedSources }.count == 1)
    check("damaged: relaunch row preview still \"x\"",
          await MainActor.run { relaunched.store.damagedSources }.first?.rawPreview == "\"x\"")

    // removeDamagedSource removes it from file + memory.
    if let rowID = await MainActor.run { relaunched.store.damagedSources }.first?.id {
        await MainActor.run { relaunched.store.removeDamagedSource(id: rowID) }
    } else {
        check("damaged: relaunch still has a row to remove", false)
    }
    check("damaged: removeDamagedSource clears the row in memory",
          await MainActor.run { relaunched.store.damagedSources }.isEmpty)
    check("damaged: removeDamagedSource drops the file to 1 element",
          await MainActor.run { relaunched.store.diskRawRecordCount() } == 1)
    let afterRemove = await loadSources()
    check("damaged: relaunch after removal has no damaged row",
          await MainActor.run { afterRemove.store.damagedSources }.isEmpty)
    check("damaged: relaunch after removal still has the good source",
          afterRemove.sources.count == 1)
    cleanTree()

    // Re-adding a damaged URL replaces the damaged row. A dict
    // record cannot drop through decode in v1.0.12 (see the header
    // note), so the row is injected to exercise the replacement
    // path; the URL path goes through the real addSource(urlString:)
    // against the loopback server.
    let server = LoopbackTestServer()
    server.setHandler(path: "/dmg.json") { _ in
        LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: ["Content-Type": "application/json"],
            body: Data("""
            {
              "bruStoreVersion": 1,
              "name": "Re-added Repo",
              "identifier": "com.probe.readded",
              "apps": [
                {"name": "ReApp", "bundleID": "com.probe.reapp", "developerName": "Dev", "version": "1.0",
                 "downloadURL": "https://example.com/reapp.ipa"}
              ]
            }
            """.utf8))
    }
    do {
        try server.start()
        let dmgURL = server.baseURL.appendingPathComponent("dmg.json").absoluteString
        let store = await MainActor.run { BruSourceStore() }
        await MainActor.run {
            store.damagedSources = [BruDamagedSource(
                id: "dmg-1", name: dmgURL, urlString: dmgURL,
                errorDetail: "record[0]: not an object, skipped",
                rawPreview: "\"x\"")]
        }
        check("damaged: injected row present before re-add",
              await MainActor.run { store.damagedSources }.count == 1)
        await store.addSource(urlString: dmgURL)
        check("damaged: re-adding the URL removes the damaged row",
              await MainActor.run { store.damagedSources }.isEmpty)
        let added = await MainActor.run { store.sources }.first { $0.urlString == dmgURL }
        check("damaged: re-added source is listed with its parsed name",
              added?.name == "Re-added Repo")
        check("damaged: re-added source carries its app",
              added?.apps.count == 1)
        let relaunched2 = await MainActor.run { BruSourceStore() }
        check("damaged: re-added source survives a relaunch",
              await MainActor.run { relaunched2.sources }.contains { $0.urlString == dmgURL })
        check("damaged: no damaged row after relaunch",
              await MainActor.run { relaunched2.damagedSources }.isEmpty)
        server.stop()
    } catch {
        check("damaged: loopback server starts", false)
    }
    cleanTree()
}

// MARK: - (f) diskRawRecordCount

if !diskUsable {
    print("SKIP diskRawRecordCount: Documents tree already exists (real data present); not touching it")
} else {
    // Missing file -> 0.
    let store = await MainActor.run { BruSourceStore() }
    check("rawcount: missing file is 0",
          await MainActor.run { store.diskRawRecordCount() } == 0)
    // Array file -> element count (including a damaged element).
    let good = makeSource(id: "rc-1", name: "RC Repo", identifier: "test.rc",
                          urlString: "https://example.com/rc.json", isEnabled: true)
    let goodJSON = String(data: try! JSONEncoder().encode(good), encoding: .utf8)!
    writeSources("[\(goodJSON),\"junk\",42]")
    check("rawcount: array file counts every top-level element",
          await MainActor.run { store.diskRawRecordCount() } == 3)
    // Non-array file -> 0.
    writeSources("{\"sources\": [\(goodJSON)]}")
    check("rawcount: dict file is 0 (not an array)",
          await MainActor.run { store.diskRawRecordCount() } == 0)
    // But the dict file still loads through loadRecords.
    let loaded = await loadSources()
    check("rawcount: dict file still loads its source",
          loaded.sources.count == 1)
    cleanTree()
}

// MARK: - Summary

print("BruStoresV112HostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

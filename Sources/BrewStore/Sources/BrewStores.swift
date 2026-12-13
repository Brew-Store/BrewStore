// BrewStores.swift
//
// BrewStore v1.0.0 — observable stores: sources, tweaks, library, state.
// Written for BrewStore (source parsing adapted from PeakBrowser).
// App-only file: SwiftUI / Combine allowed here. NOT host-tested —
// the parser files it depends on are the host-tested ones.
//
// Linker note (from PeakBrowser BUILD-NOTES.md): avoid constant static
// arrays of strings in SwiftUI-adjacent code; collections below are
// built at runtime instead.
//
// Certificate store: the signing worker owns BruCertificateStore
// (Sources/BrewStore/Signing/BruCertificateStore.swift).
// BrewStoreState references BruCertificateStore.shared.
//
// Tweak note: .deb extraction happens at sign time (signing worker).
// BruTweakStore only accepts / stores / lists tweak files.

import Foundation
import SwiftUI
import Combine
import CZlib

// MARK: - Gzip helper (Packages.gz)

/// Minimal gzip inflate: strip the RFC 1952 header/trailer, then raw
/// inflate the deflate payload with CZlib. Returns nil on bad input.
private enum BruGzip {
    static func inflate(_ data: Data) -> Data? {
        // Gzip header is at least 10 bytes: 1F 8B 08 FLG MTIME(4) XFL OS.
        guard data.count >= 18,
              data[0] == 0x1F, data[1] == 0x8B, data[2] == 0x08 else {
            return nil
        }
        let flags = data[3]
        var offset = 10
        // FEXTRA: 2-byte length + that many bytes.
        if flags & 0x04 != 0 {
            guard offset + 2 <= data.count else { return nil }
            let extraLen = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            offset += 2 + extraLen
        }
        // FNAME: zero-terminated original file name.
        if flags & 0x08 != 0 {
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        // FCOMMENT: zero-terminated comment.
        if flags & 0x10 != 0 {
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        // FHCRC: 2-byte header CRC.
        if flags & 0x02 != 0 {
            offset += 2
        }
        guard offset < data.count - 8 else { return nil }
        // Trailer is 8 bytes (CRC32 + ISIZE); ISIZE is the uncompressed
        // size mod 2^32, little-endian, at data.count - 4.
        let isize = Int(data[data.count - 4])
            | (Int(data[data.count - 3]) << 8)
            | (Int(data[data.count - 2]) << 16)
            | (Int(data[data.count - 1]) << 24)
        let payload = data[offset..<(data.count - 8)]
        let outSize = max(isize, 1)
        var output = Data(count: outSize)
        var produced = 0
        let ok: Int32 = output.withUnsafeMutableBytes { dst in
            payload.withUnsafeBytes { src in
                guard let srcPtr = src.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let dstPtr = dst.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return ck_inflate_raw(srcPtr, payload.count, dstPtr, outSize, &produced)
            }
        }
        guard ok == 1 else { return nil }
        output.count = produced
        return output
    }
}

// NOTE (v1.0.2): the old BruZipReader (whole-file Data + central
// scan) is gone — BruIpaInfo.read (FileHandle-based, reads only
// the plist + icon entries) replaces it for library imports.

// MARK: - Persistence (v1.0.9: tolerant load + logged save;
// v1.0.11: nested tolerance + load() NEVER rewrites the file)

/// Record-by-record JSON persistence for the three stores.
/// The old loads decoded the whole file as one array — a single
/// malformed record made JSONDecoder throw for the ENTIRE file and
/// load() fell back to an empty list, so every source / library
/// app vanished on next launch. Reproduced on host with the real
/// models: a tweak with an invalid URL string, a wrong-typed size,
/// or a source missing `isEnabled` each fail the whole array
/// decode (and a library record missing `selectedTweakIDs` fails
/// library.json the same way). These helpers decode
/// record-by-record and skip only the bad ones. Saves used to be
/// silent `try?` everywhere — a failed save now logs to
/// Settings → Logs instead of losing data quietly.
///
/// v1.0.11: the tolerance moved DOWN a level — `BruApp` /
/// `BruTweak` / `BruSource` / `BruLibraryApp` now decode
/// tolerantly themselves (wrong-typed size/date, unparseable URL,
/// missing keys all coerce instead of throwing), and `BruSource`
/// skips bad nested apps/tweaks individually. What still drops a
/// whole record is a record that is not an object at all. And the
/// destructive purge is gone: v1.0.9's load() re-saved the kept
/// list whenever anything dropped, so one bad record rewrote
/// sources.json to `[]` on Devon's phone and destroyed the
/// evidence. load() now NEVER writes the file — a dropped record
/// stays on disk, is logged with its key path, and is reported
/// via the stores' `lastLoadDropped` / `lastLoadDropDetail`
/// (retained load state; v1.1.6: the Diagnostics screen that
/// displayed it is gone).
///
/// v1.0.12: loadRecords also returns the raw on-disk record count
/// (`rawCount`), an unreadable reason (`unreadableDetail`), and
/// one entry per dropped record (`droppedRaw` — the first 200
/// characters of the record's re-encoded JSON plus its dict, so
/// the store can surface it as a damaged row instead of silently
/// dropping it). A top-level dict is no longer unreadable: a
/// `{"sources": [...]}` wrapper decodes its array, any other dict
/// is tried as a single record. A leading UTF-8 BOM is stripped
/// before parsing (Linux JSONSerialization tolerates one — host
/// probe — but that is corelibs behaviour, not a guarantee on
/// iOS). `rawCount` is the number of candidate records found in
/// the file (array elements, the inner "sources" array, or 1 for
/// a lone dict record); 0 when the file is missing, unreadable,
/// or not a container at all.
fileprivate enum BruStorePersistence {
    /// Decode `fileURL` as an array of records, one at a time.
    /// `unreadable` is true when the file exists but is not even
    /// a JSON array (corrupt file — the caller keeps the file in
    /// place and starts empty, rather than overwriting it).
    /// `nestedDropped` counts array elements skipped INSIDE kept
    /// records (bad apps/tweaks in a source, reported by
    /// `BruDecodeDropLog` during that record's decode);
    /// `dropDetail` is a short human-readable summary of every
    /// drop (record-level, nested, and coerced fields), capped
    /// at 5 entries, for the stores' retained load state.
    /// `rawCount` is
    /// the number of top-level records found in the file;
    /// `unreadableDetail` names why an unreadable file could not
    /// be read (nil when readable); `droppedRaw` holds one entry
    /// per dropped record, in file order — its `preview` is the
    /// first 200 characters of the record's re-encoded JSON (or
    /// of its raw text when re-encoding failed; `"?"` only when
    /// neither is available), and its `dict` is the record's dict
    /// (`[:]` for a non-object element, which has no dict).
    static func loadRecords<T: Decodable>(_ type: T.Type, from fileURL: URL) -> (kept: [T], dropped: Int, unreadable: Bool, nestedDropped: Int, dropDetail: String?, rawCount: Int, unreadableDetail: String?, droppedRaw: [(preview: String, dict: [String: Any])]) {
        guard let data = try? Data(contentsOf: fileURL) else { return ([], 0, false, 0, nil, 0, nil, []) }
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        // v1.3.2 build 36 fast path (boot lag): the record-by-
        // record path below parses the whole file with
        // JSONSerialization, re-encodes every record, and decodes
        // it again — with 70 sources carrying their apps inline
        // (an ~11 MB sources.json at 70 x 200 apps) that measured
        // ~9.4 s on the Linux host, all of it synchronous on the
        // main thread before the first frame. The models decode
        // tolerantly themselves now (v1.0.11), so a clean file —
        // every record an object — decodes identically as one
        // whole-array JSONDecoder pass (~1.3 s on the same host
        // fixture), nested/field drops included via
        // BruDecodeDropLog. Anything the whole-array decode
        // rejects (a non-object record, a {"sources": [...]}
        // wrapper, a lone dict, corrupt JSON) falls through to
        // the record-by-record path below unchanged, so damaged
        // rows, drop reporting, and the unreadable handling keep
        // their exact v1.0.12 behaviour. Two pathological
        // hand-edited-file cases decode MORE tolerantly here
        // than the old JSONSerialization round-trip did (a 1e400
        // number loads with that field nil instead of rejecting
        // the whole file; duplicate keys resolve first-wins
        // instead of last-wins) — neither can occur in a file
        // BrewStore itself wrote. The one cosmetic difference:
        // fast-path drop details carry no "record[N]" prefix
        // (the whole-array decode does not attribute a nested
        // drop to its record); dropped RECORDS still get the
        // prefix, because they only ever come from the fallback
        // path.
        BruDecodeDropLog.reset()
        if let kept = try? JSONDecoder().decode([T].self, from: bytes) {
            let (nested, fields) = BruDecodeDropLog.take()
            let details = nested + fields
            let detail: String? = details.isEmpty ? nil
                : details.prefix(5).joined(separator: "; ")
                    + (details.count > 5 ? "; … (+\(details.count - 5) more)" : "")
            return (kept, 0, false, nested.count, detail, kept.count, nil, [])
        }
        _ = BruDecodeDropLog.take()
        guard let parsed = try? JSONSerialization.jsonObject(with: bytes) else {
            return ([], 0, true, 0, nil, 0, "\(fileURL.lastPathComponent) is not valid JSON", [])
        }
        let raw: [Any]
        if let array = parsed as? [Any] {
            raw = array
        } else if let dict = parsed as? [String: Any] {
            // A {"sources": [...]} wrapper decodes its array; any
            // other dict is one record on its own. The "sources"
            // unwrap only applies to BruSource loads: a tweaks /
            // library file shaped this way is pathological, and
            // unwrapping it would silently decode source rows as
            // tweaks / library apps.
            if T.self == BruSource.self, let inner = dict["sources"] as? [Any] {
                raw = inner
            } else {
                raw = [dict]
            }
        } else {
            return ([], 0, true, 0, nil, 0, "\(fileURL.lastPathComponent) is not a JSON array", [])
        }
        let rawCount = raw.count
        var kept: [T] = []
        var dropped = 0
        var nestedDropped = 0
        var details: [String] = []
        var droppedRaw: [(preview: String, dict: [String: Any])] = []
        let decoder = JSONDecoder()
        for (index, element) in raw.enumerated() {
            guard let dict = element as? [String: Any] else {
                dropped += 1
                details.append("record[\(index)]: not an object, skipped")
                droppedRaw.append((preview: previewJSON(element), dict: [:]))
                continue
            }
            guard let itemData = try? JSONSerialization.data(withJSONObject: dict) else {
                dropped += 1
                details.append("record[\(index)]: could not re-encode record, skipped")
                droppedRaw.append((preview: previewJSON(dict), dict: dict))
                continue
            }
            BruDecodeDropLog.reset()
            do {
                let record = try decoder.decode(T.self, from: itemData)
                kept.append(record)
                let (nested, fields) = BruDecodeDropLog.take()
                nestedDropped += nested.count
                for entry in nested { details.append("record[\(index)] \(entry)") }
                for entry in fields { details.append("record[\(index)] \(entry)") }
            } catch {
                dropped += 1
                details.append("record[\(index)]: \(BruDecodeDropLog.describe(error))")
                droppedRaw.append((preview: previewData(itemData), dict: dict))
                _ = BruDecodeDropLog.take()
            }
        }
        let detail: String? = details.isEmpty ? nil
            : details.prefix(5).joined(separator: "; ")
                + (details.count > 5 ? "; … (+\(details.count - 5) more)" : "")
        return (kept, dropped, false, nestedDropped, detail, rawCount, nil, droppedRaw)
    }

    /// First 200 characters of a value's re-encoded JSON, or "?"
    /// when it cannot be re-encoded. data(withJSONObject:) only
    /// accepts a top-level array or dictionary — a bare string /
    /// number / bool / null FATALS — so scalars are wrapped in a
    /// one-element array first and the brackets stripped back off.
    static func previewJSON(_ value: Any) -> String {
        let isContainer = value is [Any] || value is [String: Any]
        let wrapped: Any = isContainer ? value : [value]
        guard let data = try? JSONSerialization.data(withJSONObject: wrapped),
              var text = String(data: data, encoding: .utf8) else { return "?" }
        if !isContainer, text.hasPrefix("["), text.hasSuffix("]") {
            text.removeFirst()
            text.removeLast()
        }
        return String(text.prefix(200))
    }

    /// First 200 characters of already-encoded JSON data, or "?"
    /// when it is not UTF-8.
    static func previewData(_ data: Data) -> String {
        guard let text = String(data: data, encoding: .utf8) else { return "?" }
        return String(text.prefix(200))
    }

    /// Record-level drop reasons, in file order, extracted from a
    /// joined dropDetail string. Only "record[N]: <reason>" entries
    /// count — nested / field entries read "record[N] app[5]: ..."
    /// (a space, not a colon, after the bracket), so they are
    /// skipped. Entries past dropDetail's 5-entry cap have no
    /// reason here; callers fall back to "could not be read".
    static func recordDropReasons(from detail: String?) -> [String] {
        guard let detail else { return [] }
        var out: [String] = []
        for part in detail.split(separator: ";") {
            let entry = part.trimmingCharacters(in: .whitespaces)
            guard entry.hasPrefix("record["),
                  let close = entry.firstIndex(of: "]"),
                  close < entry.index(before: entry.endIndex),
                  entry[entry.index(after: close)] == ":" else { continue }
            let reason = entry[entry.index(after: entry.index(after: close))...]
                .trimmingCharacters(in: .whitespaces)
            out.append(String(reason))
        }
        return out
    }

    /// Encode + atomic write. Returns an error string on failure
    /// (nil on success) so callers can log it instead of `try?`.
    static func saveRecords<T: Encodable>(_ records: [T], to fileURL: URL, directory: URL) -> String? {
        guard let data = try? JSONEncoder().encode(records) else {
            return "could not encode records"
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

// MARK: - Sources

/// One source row as it exists on disk right now (fresh re-read of
/// sources.json — NOT the in-memory list). v1.1.6: the Diagnostics
/// screen that displayed these is gone; the struct stays because
/// `diskSources()` returns it and the v1.1.1 host suite verifies
/// on-disk content through it. `urlString` is carried as well as
/// the spec'd `id` / `name` / `isEnabled`.
struct BruDiskSource: Equatable {
    let id: String
    let name: String
    let urlString: String
    let isEnabled: Bool
}

/// One top-level record from sources.json that could not be
/// decoded at all (v1.0.12): it stays visible in the Sources tab
/// as a damaged row instead of silently vanishing, so a source
/// the user added is never invisible. `id` / `name` / `urlString`
/// are the record's raw strings when present (fallbacks:
/// `"damaged-<index>"`, the URL or `"Damaged source"`, `""`);
/// `errorDetail` is the drop reason from the load; `rawPreview`
/// is the first 200 characters of the record's raw JSON. The
/// store keeps the record's raw dict in `preservedRawRecords` so
/// a later save() writes it back to the file untouched.
struct BruDamagedSource: Equatable, Identifiable {
    let id: String
    let name: String
    let urlString: String
    let errorDetail: String
    let rawPreview: String // first 200 chars of the raw record JSON
}

/// Refresh-activity state machine (v1.3.2 build 36): drives the
/// spinning wheel Devon asked for — visible while sources are
/// refreshing, gone when refreshing is done. Pure value logic so
/// the host suite can exercise every transition.
///
/// Two counters, because neither alone is truthful:
///   - `batchDepth`: refreshAll / refreshStale runs in flight.
///     A batch counts from the moment it starts until its last
///     source lands, including the gaps where bounded
///     concurrency has not started the next source yet — a
///     spinner driven only by in-flight fetches would flicker
///     off between waves. Overlapping batches (launch refreshAll
///     racing a foreground refreshStale, pull-to-refresh during
///     either) stack: the wheel hides only when ALL of them
///     finish.
///   - `inFlightIDs`: individual source fetches (the per-row
///     refresh button starts one with no batch around it).
/// Every start is paired with a finish on every path — the store
/// finishes sources in a `defer`, so an error, a timeout, or a
/// parse failure still counts down; the wheel can never get
/// stuck spinning. Finishes floor at zero / no-op on unknown ids,
/// so a double-finish can never drive the state negative and
/// hide a later refresh.
struct BruRefreshActivity: Equatable {
    private(set) var batchDepth = 0
    private(set) var inFlightIDs: Set<String> = []

    var isRefreshing: Bool { batchDepth > 0 || !inFlightIDs.isEmpty }

    mutating func batchStarted() { batchDepth += 1 }
    mutating func batchFinished() { batchDepth = max(0, batchDepth - 1) }
    mutating func sourceStarted(id: String) { inFlightIDs.insert(id) }
    mutating func sourceFinished(id: String) { inFlightIDs.remove(id) }
}

/// The enabled-source catalogue Today renders (v1.3.2 build 36):
/// deduped apps, a precomputed lowercase search string per app
/// (parallel to `apps`), and the ordered category list. Built
/// once per sources change and cached by the store — before
/// this, `allApps` re-ran the flatMap + dedupe on EVERY access
/// (Today's body reached it ~4 times per render, ~84 ms a time
/// on the host fixture of 70 sources x 200 apps, and every one
/// of the ~140 refresh publishes during a launch refresh
/// re-rendered Today), categories were an O(apps x categories)
/// scan per render, and search lowercased three fields per app
/// per keystroke. Pure build function so the host suite can
/// verify it directly.
struct BruCatalogue: Equatable {
    var apps: [BruApp] = []
    /// Lowercase "name developer category" per app, parallel to
    /// `apps` — the search filter is a plain `contains` over
    /// these instead of lowercasing 14,000 apps per keystroke.
    var searchText: [String] = []
    /// "All" first, then each non-empty category in first-seen
    /// order — exactly the list Today built per render before.
    var categories: [String] = ["All"]

    static func build(sources: [BruSource]) -> BruCatalogue {
        // v1.3.1 build 28: the same app in two enabled sources
        // (or twice in one) would otherwise reach Today with a
        // duplicate row id and vanish on scroll — dedupe here,
        // first source wins, order preserved.
        let apps = BruSourceParser.dedupedApps(
            sources.filter { $0.isEnabled }.flatMap { $0.apps })
        var catalogue = BruCatalogue()
        catalogue.apps = apps
        catalogue.searchText = apps.map {
            // \u{1} separators: a query can never span fields, so
            // `contains` over the joined string matches exactly
            // when the query is inside the name, the developer,
            // or the category — the old three-field OR filter.
            "\($0.name)\u{1}\($0.developerName)\u{1}\($0.category)".lowercased()
        }
        var seen: Set<String> = ["All"]
        for app in apps where !app.category.isEmpty && seen.insert(app.category).inserted {
            catalogue.categories.append(app.category)
        }
        return catalogue
    }
}

@MainActor
final class BruSourceStore: ObservableObject {
    @Published private(set) var sources: [BruSource] = [] {
        // v1.3.2 build 36: any sources change invalidates the
        // cached catalogue / tweaks list below; they rebuild
        // lazily on next access (once per change, not per
        // render). The per-source save-encode cache is keyed by
        // value comparison, so it needs no invalidation here.
        didSet {
            cachedCatalogue = nil
            cachedAllTweaks = nil
        }
    }
    /// Sources with a fetch in flight. SourcesView reads this for
    /// the per-source spinner; refreshAll/refreshStale publish
    /// each source the moment its own fetch lands.
    @Published private(set) var refreshingIDs: Set<String> = []

    /// v1.3.2 build 36: true while any source refresh is running
    /// (a refreshAll/refreshStale batch or a single-row refresh).
    /// Drives the spinning wheel badge-style on the Sources tab
    /// bar icon (build 37 placement; build 36 put it in the
    /// Sources/Today toolbars). Published only on the
    /// false<->true flip, so a 70-source refresh invalidates the
    /// UI twice for the wheel, not once per source. See
    /// BruRefreshActivity and BruTabRefreshSpinner.swift.
    @Published private(set) var isRefreshing = false
    private var refreshActivity = BruRefreshActivity()

    /// Cached derived lists (v1.3.2 build 36), rebuilt lazily
    /// after any sources change — see the `sources` didSet.
    private var cachedCatalogue: BruCatalogue?
    private var cachedAllTweaks: [BruTweak]?

    /// v1.3.2 build 36: refresh write-backs defer their save
    /// while a batch refresh runs, so a 70-source refresh writes
    /// sources.json ONCE at the end instead of 70 times (each
    /// save re-encoded the whole ~11 MB file on the main thread
    /// — ~815 ms a time on the host fixture, the dominant boot
    /// freeze). `saveAfterRefresh()` is the deferred path;
    /// explicit user actions (toggle, remove, add) still call
    /// `save()` directly and persist immediately, batch or not.
    private var refreshSaveDeferralDepth = 0
    private var refreshSavePending = false

    /// v1.3.2 build 36: per-source encoded-JSON cache for save().
    /// Keyed by source id, validated by value equality: an
    /// unchanged source reuses its bytes, so saving after a
    /// toggle or a one-source refresh re-encodes only what
    /// changed instead of all 70 sources. The joined bytes are
    /// the same JSON array `JSONEncoder().encode(sources)`
    /// produced (elements joined with commas inside brackets).
    private var encodedSourceCache: [String: (source: BruSource, data: Data)] = [:]

    /// Retained load/save state (v1.0.11): the last save failure,
    /// if any (nil after a successful save), when the last save
    /// succeeded, and what the last load dropped (whole records +
    /// nested apps/tweaks skipped inside kept records) with the
    /// key-path detail. v1.1.6: the Settings → Diagnostics screen
    /// that used to display these is gone, but the state stays:
    /// SourcesView's red save-failure banner reads lastSaveError /
    /// lastSaveAt, and the v1.0.9–v1.1.2 host suites assert on
    /// lastLoadDropped / lastLoadDropDetail.
    @Published var lastSaveError: String?
    @Published var lastSaveAt: Date?
    @Published var lastLoadDropped: Int = 0
    @Published var lastLoadDropDetail: String?

    /// v1.0.12 damaged rows: top-level records from sources.json
    /// that could not be decoded at all. They render in the
    /// Sources tab as damaged rows (Worker B) instead of silently
    /// vanishing — a source the user added must never be invisible.
    @Published var damagedSources: [BruDamagedSource] = []
    /// The raw records behind `damagedSources`, in the same order:
    /// the raw dict for a dict record, or the raw element itself
    /// (a string / number / null / array) for a non-object record.
    /// save() merges these back into the file so a damaged row is
    /// never destroyed by an unrelated save. This is `[Any]`, not
    /// `[[String: Any]]`, deliberately: a non-object element has
    /// no dict, and storing `[:]` for it would round-trip as `{}`,
    /// which decodes as a phantom "Unknown Source" on the next
    /// launch instead of staying a damaged row.
    private var preservedRawRecords: [Any] = []

    /// Last refreshStale attempt (foreground recovery). Guards
    /// against re-firing on every foreground switch when the
    /// sources still have errors.
    private var lastStaleRefreshAttempt: Date?

    private var fileURL: URL {
        BruPaths.sourcesURL.appendingPathComponent("sources.json")
    }

    init() {
        BruPaths.ensureDirectories()
        load()
    }

    // MARK: Add / remove / toggle

    /// Fetch a source document, parse it, and add (or refresh, if the
    /// URL is already known). JSON is tried first; when JSON yields
    /// `.unknown` and the URL has no .json suffix, APT is tried:
    /// Release, then Packages, then Packages.gz (CZlib inflate).
    /// v1.0.9: the record is appended + SAVED BEFORE the fetch, not
    /// after it. The old order only persisted the source once the
    /// network fetch landed — on a slow/flaky connection that is
    /// tens of seconds, and if the app was killed or iOS reclaimed
    /// it in that window the source was never saved at all ("sources
    /// not saving"). The placeholder (name = URL, no apps yet) is
    /// visible immediately; the fetch fills it in below, carrying
    /// the live toggle across (the user may have tapped it while
    /// fetching — same write-back rule as refreshSource).
    func addSource(urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return }
        if let existing = sources.first(where: { $0.urlString == trimmed }) {
            await refreshSource(id: existing.id)
            return
        }
        // v1.0.12: re-adding a URL that is currently a damaged row
        // replaces the damaged row — the user can see the URL again
        // as a real source, and the file must not end up with both.
        removeDamagedRow(urlString: trimmed)
        var source = BruSource(
            id: UUID().uuidString,
            name: trimmed,
            identifier: UUID().uuidString,
            urlString: trimmed,
            iconURL: nil,
            subtitle: "",
            format: .unknown,
            isEnabled: true,
            apps: [],
            tweaks: [],
            lastRefresh: nil,
            errorMessage: nil
        )
        sources.append(source)
        save()
        await fetch(into: &source, url: url)
        // The source may have been removed while fetching, or added
        // twice concurrently (deep link racing the sheet) — re-check
        // by id before writing the parsed fields back.
        guard let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        var live = sources[index]
        // Parsed fields only — isEnabled is deliberately NOT copied
        // from the pre-fetch placeholder: the user may have toggled
        // it while the fetch was in flight, and the live record
        // already holds that tap.
        live.format = source.format
        live.name = source.name
        live.identifier = source.identifier
        live.iconURL = source.iconURL
        live.apps = source.apps
        live.tweaks = source.tweaks
        live.lastRefresh = source.lastRefresh
        live.errorMessage = source.errorMessage
        sources[index] = live
        save()
    }

    /// Deep-link entry point: extract the repo URL, then add it.
    func addSource(from url: URL) async {
        guard let target = BruURLCode.sourceURL(from: url) else { return }
        await addSource(urlString: target.absoluteString)
    }

    /// Local-file entry point (SourcesView "Browse JSON file"): register
    /// an already-parsed source. Upserts by URL when one is already
    /// known, so re-importing a file refreshes instead of duplicating.
    func addSource(from source: BruSource) {
        // v1.0.12: same damaged-row replacement as addSource(urlString:)
        // — an imported source with a damaged row's URL replaces it.
        removeDamagedRow(urlString: source.urlString)
        if let index = sources.firstIndex(where: { $0.urlString == source.urlString }) {
            sources[index] = source
        } else if let index = sources.firstIndex(where: { $0.id == source.id }) {
            sources[index] = source
        } else {
            sources.append(source)
        }
        save()
    }

    /// Add several repo URLs at once (pasted list). Each entry goes
    /// through the single-URL path (dedup by URL, fetch + parse);
    /// returns how many were added and the entries that could not
    /// even be treated as a URL, so the sheet can report them
    /// instead of crashing or silently doing nothing.
    func addSources(urlStrings: [String]) async -> (added: Int, failed: [String]) {
        var added = 0
        var failed: [String] = []
        for raw in urlStrings {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                failed.append(trimmed)
                continue
            }
            let before = sources.count
            await addSource(urlString: trimmed)
            if sources.count > before { added += 1 }
        }
        return (added, failed)
    }

    func removeSource(id: String) {
        sources.removeAll(where: { $0.id == id })
        save()
    }

    /// v1.0.12: remove a damaged row AND its preserved raw record
    /// (same index in both arrays), then save — the record leaves
    /// the file as well as the in-memory list.
    func removeDamagedSource(id: String) {
        guard let index = damagedSources.firstIndex(where: { $0.id == id }) else { return }
        damagedSources.remove(at: index)
        if index < preservedRawRecords.count { preservedRawRecords.remove(at: index) }
        save()
    }

    /// Drop the damaged row (and its preserved raw record) for a
    /// URL that is being re-added as a real source. No-op when no
    /// damaged row carries that URL.
    private func removeDamagedRow(urlString: String) {
        guard let index = damagedSources.firstIndex(where: { $0.urlString == urlString }) else { return }
        damagedSources.remove(at: index)
        if index < preservedRawRecords.count { preservedRawRecords.remove(at: index) }
    }

    /// Value-driven enable/disable (v1.0.5). The old flip-only
    /// `toggleSource` ignored the value the Toggle was set to, and
    /// SwiftUI can invoke the setter twice around one tap — flipping
    /// it back, so the toggle looked dead. This sets the value the
    /// caller asked for and no-ops when it already matches, so a
    /// double-fired setter is harmless.
    func setEnabled(id: String, isEnabled: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == id }),
              sources[index].isEnabled != isEnabled else { return }
        sources[index].isEnabled = isEnabled
        save()
    }

    // MARK: Refresh

    func refreshSource(id: String) async {
        // A fetch already in flight for this source wins — a second
        // caller (refreshAll racing refreshStale, a double-tap)
        // must not start a duplicate fetch for the same source.
        // The early return happens BEFORE the activity count, so
        // the overlapping caller never inflates it: the first
        // caller's finish is the one that counts down.
        guard !refreshingIDs.contains(id) else { return }
        guard let index = sources.firstIndex(where: { $0.id == id }),
              let url = sources[index].url else { return }
        refreshingIDs.insert(id)
        refreshActivity.sourceStarted(id: id)
        syncIsRefreshing()
        defer {
            refreshingIDs.remove(id)
            refreshActivity.sourceFinished(id: id)
            syncIsRefreshing()
        }
        // Copy out first: an actor-isolated element cannot be passed
        // inout across an await.
        var updated = sources[index]
        await fetch(into: &updated, url: url)
        // The source may have been removed while fetching; re-check.
        if let fresh = sources.firstIndex(where: { $0.id == id }) {
            // v1.0.9: the user may have toggled this source while the
            // fetch was in flight (foreground refreshStale, a manual
            // refresh, a slow repo). The copy above predates the tap,
            // so writing it back verbatim reverted the toggle — the
            // source "didn't save" its enabled state. Carry the live
            // toggle across the write-back; everything else comes
            // from the fetch.
            updated.isEnabled = sources[fresh].isEnabled
            sources[fresh] = updated
        }
        // v1.3.2 build 36: deferred while a batch refresh runs —
        // one save at the end of the batch, not one per source.
        saveAfterRefresh()
    }

    /// Publish the wheel state only when it actually flips.
    private func syncIsRefreshing() {
        let value = refreshActivity.isRefreshing
        if value != isRefreshing { isRefreshing = value }
    }

    /// How many source fetches run at once during a batch refresh
    /// (v1.3.2 build 36). v1.0.3 fetched ALL enabled sources in
    /// parallel: with 70+ sources that is 70 simultaneous
    /// downloads + parses landing on the main thread in bursts,
    /// each publishing and (before build 36) saving. Six at a
    /// time keeps the pipe full without the thundering herd;
    /// total refresh time is bounded by the slowest sources
    /// either way.
    static let maxConcurrentRefreshes = 6

    /// Shared batch runner for refreshAll / refreshStale: bounded
    /// concurrency, the activity batch count (spinner), and the
    /// deferred save (one write when the batch lands). An empty
    /// batch starts no activity — refreshing nothing shows no
    /// wheel. Each source still publishes the moment its own
    /// fetch lands, exactly as v1.0.3.
    private func refreshBatch(ids: [String]) async {
        guard !ids.isEmpty else { return }
        refreshActivity.batchStarted()
        syncIsRefreshing()
        refreshSaveDeferralDepth += 1
        defer {
            refreshSaveDeferralDepth -= 1
            if refreshSaveDeferralDepth == 0 && refreshSavePending {
                refreshSavePending = false
                save()
            }
            refreshActivity.batchFinished()
            syncIsRefreshing()
        }
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            // Prime the pump with up to maxConcurrentRefreshes
            // fetches, then start one more each time one lands.
            while next < min(Self.maxConcurrentRefreshes, ids.count) {
                let id = ids[next]
                next += 1
                group.addTask { [weak self] in
                    guard let self else { return }
                    await self.refreshSource(id: id)
                }
            }
            while await group.next() != nil {
                if next < ids.count {
                    let id = ids[next]
                    next += 1
                    group.addTask { [weak self] in
                        guard let self else { return }
                        await self.refreshSource(id: id)
                    }
                }
            }
        }
    }

    /// v1.0.3: all enabled sources fetch IN PARALLEL (TaskGroup).
    /// Each source publishes its result the moment its own fetch
    /// lands — a slow source no longer blocks every source after
    /// it. Fetch logic itself is untouched (fetch/fetchAPT).
    /// v1.3.2 build 36: parallelism is bounded (see
    /// maxConcurrentRefreshes) and the batch saves once.
    func refreshAll() async {
        await refreshBatch(ids: sources.filter { $0.isEnabled }.map { $0.id })
    }

    /// Foreground recovery (BrewStoreApp scenePhase .active): refresh
    /// only the sources that need it — ones with an error, ones
    /// never refreshed, or ones older than `olderThan` (default
    /// 15 min). Sources already fetching are skipped. Attempts are
    /// throttled to one per 60 s so repeated foregrounding does not
    /// hammer a persistently failing source.
    func refreshStale(olderThan interval: TimeInterval = 15 * 60) async {
        if let last = lastStaleRefreshAttempt,
           Date().timeIntervalSince(last) < 60 { return }
        lastStaleRefreshAttempt = Date()
        let now = Date()
        let stale = sources.filter { source in
            guard source.isEnabled, !refreshingIDs.contains(source.id) else { return false }
            if source.errorMessage != nil { return true }
            guard let lastRefresh = source.lastRefresh else { return true }
            return now.timeIntervalSince(lastRefresh) > interval
        }
        await refreshBatch(ids: stale.map { $0.id })
    }

    // MARK: Derived lists

    /// The enabled-source catalogue (apps + search text +
    /// categories), cached until the next sources change
    /// (v1.3.2 build 36 — see BruCatalogue). Today reads this
    /// once per render instead of re-deriving it per access.
    var catalogue: BruCatalogue {
        if let cachedCatalogue { return cachedCatalogue }
        let built = BruCatalogue.build(sources: sources)
        cachedCatalogue = built
        return built
    }

    var allApps: [BruApp] {
        catalogue.apps
    }

    var allTweaks: [BruTweak] {
        if let cachedAllTweaks { return cachedAllTweaks }
        let built = sources.filter { $0.isEnabled }.flatMap { $0.tweaks }
        cachedAllTweaks = built
        return built
    }

    func source(id: String) -> BruSource? {
        sources.first(where: { $0.id == id })
    }

    // MARK: Fetch + parse

    private func fetch(into source: inout BruSource, url: URL) async {
        do {
            // v1.0.3: one retry on transient errors (-1005 / -1001 /
            // -1009 / -1004) so a dropped connection at launch does
            // not leave Today empty until a manual refresh.
            let (data, _) = try await BruDownloader.shared.fetchData(from: url)
            // v1.0.2: parsing a big source JSON (large sources are MBs) on
            // MainActor froze the UI — parse off-main, publish the
            // small parsed result back here.
            let sourceID = source.id
            let sourceName = source.name
            let parsed = await Task.detached {
                BruSourceParser.parse(data: data, sourceURL: url,
                                      sourceID: sourceID,
                                      sourceName: sourceName)
            }.value
            if parsed.format != .unknown {
                apply(parsed: parsed, to: &source)
                source.errorMessage = nil
                source.lastRefresh = Date()
                return
            }
            // JSON gave nothing useful: try APT when the URL is not
            // obviously a JSON document.
            if !url.absoluteString.lowercased().contains(".json") {
                if await fetchAPT(into: &source, baseURL: url) {
                    source.errorMessage = nil
                    source.lastRefresh = Date()
                    return
                }
            }
            source.errorMessage = "Could not parse this source."
            source.lastRefresh = Date()
        } catch {
            source.errorMessage = error.localizedDescription
            source.lastRefresh = Date()
        }
    }

    private func apply(parsed: (format: BruSourceFormat, name: String, identifier: String,
                                iconURL: URL?, apps: [BruApp], tweaks: [BruTweak]),
                       to source: inout BruSource) {
        source.format = parsed.format
        source.name = parsed.name
        source.identifier = parsed.identifier
        source.iconURL = parsed.iconURL
        source.apps = parsed.apps
        source.tweaks = parsed.tweaks
    }

    /// APT fallback: Release for the name, then Packages / Packages.gz.
    /// Returns true when at least one app or tweak was found.
    private func fetchAPT(into source: inout BruSource, baseURL: URL) async -> Bool {
        var base = baseURL
        if !base.absoluteString.hasSuffix("/") {
            base = base.appendingPathComponent("")
        }
        var displayName = source.name
        if let (releaseData, _) = try? await BruDownloader.shared.fetchData(from: base.appendingPathComponent("Release")),
           let releaseText = String(data: releaseData, encoding: .utf8) {
            let release = BruAPTParser.parseRelease(releaseText)
            if !release.label.isEmpty { displayName = release.label }
            else if !release.origin.isEmpty { displayName = release.origin }
            source.format = (release.origin + " " + release.label).lowercased().contains("sileo")
                ? .sileo : .cydia
        } else {
            source.format = .cydia
        }
        var packagesText: String?
        if let (gzData, _) = try? await BruDownloader.shared.fetchData(from: base.appendingPathComponent("Packages.gz")),
           let inflated = BruGzip.inflate(gzData),
           let text = String(data: inflated, encoding: .utf8) {
            packagesText = text
        } else if let (plainData, _) = try? await BruDownloader.shared.fetchData(from: base.appendingPathComponent("Packages")),
                  let text = String(data: plainData, encoding: .utf8) {
            packagesText = text
        }
        guard let text = packagesText else { return false }
        // v1.0.2: Packages parsing (large Cydia/Sileo repos) off-main.
        let baseURLCopy = base
        let sourceIDCopy = source.id
        let displayNameCopy = displayName
        let parsed = await Task.detached {
            BruAPTParser.parsePackages(text, baseURL: baseURLCopy,
                                       sourceID: sourceIDCopy, sourceName: displayNameCopy)
        }.value
        guard !parsed.apps.isEmpty || !parsed.tweaks.isEmpty else { return false }
        source.name = displayName
        // v1.3.1 build 28: same duplicate-id dedupe as the JSON
        // paths — a Packages file can list one package twice.
        source.apps = BruSourceParser.dedupedApps(parsed.apps)
        source.tweaks = parsed.tweaks
        return true
    }

    // MARK: Persistence (tolerant load: one bad record no longer
    // wipes the whole file — see BruStorePersistence)

    private func load() {
        let (decoded, dropped, unreadable, nestedDropped, dropDetail, _, unreadableDetail, droppedRaw) = BruStorePersistence.loadRecords(BruSource.self, from: fileURL)
        lastLoadDropped = dropped + nestedDropped
        lastLoadDropDetail = dropDetail
        if unreadable {
            // v1.0.12: an unreadable file used to leave
            // lastLoadDropped = 0 and lastLoadDropDetail = nil — a
            // corrupt sources.json was COMPLETELY INVISIBLE.
            // Count it as one drop with the reason.
            lastLoadDropped = 1
            lastLoadDropDetail = unreadableDetail
            SigningLog.shared.info("Sources load: sources.json is unreadable (\(unreadableDetail ?? "unknown reason")) — starting with no sources (file left in place)")
        } else if dropped > 0 || nestedDropped > 0 {
            SigningLog.shared.info("Sources load: skipped \(dropped) unreadable record(s), \(nestedDropped) nested item(s) in sources.json\(dropDetail.map { " — \($0)" } ?? "")")
        } else if let dropDetail {
            SigningLog.shared.info("Sources load: \(dropDetail)")
        }
        // v1.0.12 damaged rows: one row per dropped record, in file
        // order, with the raw record preserved so save() can write
        // it back. errorDetail comes from the matching record-level
        // dropDetail entry; past the 5-entry cap there is none and
        // the row says "could not be read".
        let reasons = BruStorePersistence.recordDropReasons(from: dropDetail)
        damagedSources = droppedRaw.enumerated().map { index, entry in
            let dict = entry.dict
            let urlString = (dict["urlString"] as? String) ?? ""
            let name: String
            if let rawName = dict["name"] as? String, !rawName.isEmpty {
                name = rawName
            } else if !urlString.isEmpty {
                name = urlString
            } else {
                name = "Damaged source"
            }
            let id: String
            if let rawID = dict["id"] as? String, !rawID.isEmpty {
                id = rawID
            } else {
                id = "damaged-\(index)"
            }
            let errorDetail = index < reasons.count ? reasons[index] : "could not be read"
            return BruDamagedSource(id: id, name: name, urlString: urlString,
                                    errorDetail: errorDetail, rawPreview: entry.preview)
        }
        preservedRawRecords = droppedRaw.map { entry in
            if !entry.dict.isEmpty { return entry.dict as Any }
            // Non-object element: no dict exists. Recover the raw
            // value from its preview — the preview IS the full
            // re-encoded JSON whenever it fits in 200 characters
            // (count < 200 proves it was not truncated). The parse
            // needs .allowFragments: without it, a top-level
            // string / number / bool / null is rejected and the
            // recovery silently falls through to [:] (which would
            // round-trip as {} and decode as a phantom empty source
            // on the next launch). A longer element's preview
            // cannot be parsed back, so an empty dict is kept as a
            // last resort: it round-trips as {} and decodes as an
            // empty source on the next launch rather than vanishing
            // silently.
            if entry.preview.count < 200,
               let data = entry.preview.data(using: .utf8),
               let value = try? JSONSerialization.jsonObject(with: data, options: .allowFragments) {
                return value
            }
            return entry.dict as Any
        }
        sources = decoded.map { source in
            // v1.3.1 build 28: a file saved before the parse-time
            // dedupe can still hold a duplicated app — clean it
            // in memory only. The file itself is NOT rewritten
            // here (v1.0.11: load() never rewrites the file).
            var source = source
            source.apps = BruSourceParser.dedupedApps(source.apps)
            return source
        }
        // v1.0.11: load() NEVER rewrites the file. v1.0.9 saved the
        // kept list whenever anything dropped — one bad record
        // rewrote sources.json to `[]` and destroyed the evidence.
        // A dropped record stays on disk (and is filtered from
        // memory again on the next launch); the file is only ever
        // written by an explicit save() after a user action.
        //
        // v1.0.12: the v1.0.5 CyPwn load filter is REMOVED (it was
        // the `decoded.filter` here). The v1.0.5 removal was about
        // the BUILT-IN pre-installed library, which no longer
        // ships; the load-time filter was a one-time migration
        // that has had six versions to run, and as a permanent
        // rule it silently hid any source a user deliberately
        // added with that URL — exactly the "file has it, tab
        // doesn't" symptom class (host probe: memory 0, disk 1,
        // dropped 0). A CyPwn source present now is user-added
        // and loads normally. No replacement filter.
    }

    /// The refresh write-back save (v1.3.2 build 36): while a
    /// batch refresh runs, the write is deferred to one save at
    /// the end of the batch; a lone refreshSource (per-row
    /// button) saves immediately, as before. Explicit user
    /// actions never come through here — they call save()
    /// directly and persist at once, batch or not.
    private func saveAfterRefresh() {
        if refreshSaveDeferralDepth > 0 {
            refreshSavePending = true
            return
        }
        save()
    }

    /// sources.json bytes via the per-source encode cache
    /// (v1.3.2 build 36): unchanged sources reuse their encoded
    /// bytes (validated by value equality), so a save after a
    /// toggle or a one-source refresh re-encodes only what
    /// changed. The result is the same JSON array
    /// `JSONEncoder().encode(sources)` produced. Nil only when
    /// an element fails to encode (the caller then falls back
    /// to the plain whole-array path and its error reporting).
    private func encodedSourcesData() -> Data? {
        let encoder = JSONEncoder()
        var parts: [Data] = []
        parts.reserveCapacity(sources.count)
        var liveIDs: Set<String> = []
        for source in sources {
            liveIDs.insert(source.id)
            if let cached = encodedSourceCache[source.id], cached.source == source {
                parts.append(cached.data)
            } else if let data = try? encoder.encode(source) {
                encodedSourceCache[source.id] = (source: source, data: data)
                parts.append(data)
            } else {
                return nil
            }
        }
        // Prune entries for removed sources so the cache cannot
        // grow without bound across add/remove cycles.
        if encodedSourceCache.count > liveIDs.count {
            encodedSourceCache = encodedSourceCache.filter { liveIDs.contains($0.key) }
        }
        var out = Data("[".utf8)
        for (index, part) in parts.enumerated() {
            if index > 0 { out.append(Data(",".utf8)) }
            out.append(part)
        }
        out.append(Data("]".utf8))
        return out
    }

    /// Record a save outcome. lastSaveError publishes only when
    /// it actually changes (v1.3.2 build 36): assigning nil over
    /// nil still fires @Published, and with the forwarded
    /// objectWillChange that re-rendered every tab on every
    /// save. lastSaveAt still records every successful save.
    private func noteSaveOutcome(failure: String?) {
        if let failure {
            if lastSaveError != failure { lastSaveError = failure }
            SigningLog.shared.info("Sources save failed: \(failure) (\(fileURL.path))")
        } else {
            if lastSaveError != nil { lastSaveError = nil }
            lastSaveAt = Date()
        }
    }

    func save() {
        // v1.0.12: write the in-memory sources PLUS the preserved
        // damaged rows, so an unrelated save (a toggle, a refresh)
        // never destroys a damaged record. With no damaged rows
        // the original path is used unchanged. The merge encodes
        // sources, parses them back to JSON values, appends the
        // preserved raw records, and re-encodes atomically. If the
        // merge fails for any reason, fall back to writing sources
        // alone and log it — never crash, and never silently lose
        // the damaged rows when the merge can be avoided (the
        // fallback only triggers when the merge itself failed, in
        // which case writing sources alone is the only safe write).
        // v1.3.2 build 36: the sources encoding comes from the
        // per-source cache (encodedSourcesData) on both paths.
        let encoded = encodedSourcesData()
        if !preservedRawRecords.isEmpty,
           let encoded,
           let array = try? JSONSerialization.jsonObject(with: encoded) as? [Any],
           let merged = try? JSONSerialization.data(withJSONObject: array + preservedRawRecords) {
            do {
                try FileManager.default.createDirectory(at: BruPaths.sourcesURL, withIntermediateDirectories: true)
                try merged.write(to: fileURL, options: .atomic)
                noteSaveOutcome(failure: nil)
                return
            } catch {
                SigningLog.shared.info("Sources save: damaged-record merge write failed (\(error.localizedDescription)) — falling back to sources only (\(fileURL.path))")
            }
        } else if !preservedRawRecords.isEmpty {
            SigningLog.shared.info("Sources save: damaged-record merge failed to encode — falling back to sources only (\(fileURL.path))")
        }
        if let encoded {
            do {
                try FileManager.default.createDirectory(at: BruPaths.sourcesURL, withIntermediateDirectories: true)
                try encoded.write(to: fileURL, options: .atomic)
                noteSaveOutcome(failure: nil)
                return
            } catch {
                noteSaveOutcome(failure: error.localizedDescription)
                return
            }
        }
        // Encode-cache path failed (an element would not encode):
        // the original whole-array path, with its error reporting.
        if let failure = BruStorePersistence.saveRecords(sources, to: fileURL, directory: BruPaths.sourcesURL) {
            noteSaveOutcome(failure: failure)
        } else {
            noteSaveOutcome(failure: nil)
        }
    }

    /// Fresh re-read of sources.json from disk — NOT the in-memory
    /// list. v1.1.6: the Settings → Diagnostics screen that used
    /// to call this is gone; the method stays because the
    /// v1.1.1/v1.1.2 host suites use it as the on-disk verification
    /// mechanism. A diagnostic read must not move the load state
    /// above: it reports what is stored without touching
    /// `lastLoadDropped` / `lastLoadDropDetail`.
    func diskSources() -> [BruDiskSource] {
        let (decoded, _, _, _, _, _, _, _) = BruStorePersistence.loadRecords(BruSource.self, from: fileURL)
        return decoded.map { BruDiskSource(id: $0.id, name: $0.name, urlString: $0.urlString, isEnabled: $0.isEnabled) }
    }

    /// v1.0.12: raw on-disk record count — the number of top-level
    /// elements in sources.json, counted with JSONSerialization
    /// only (no decoding). 0 when the file is missing, unreadable,
    /// or not an array. A leading UTF-8 BOM is stripped first, like
    /// loadRecords. v1.1.6: the Diagnostics screen that used to
    /// show this is gone; the method stays because the v1.1.2 host
    /// suite uses it to verify damaged-record handling on disk.
    func diskRawRecordCount() -> Int {
        guard let data = try? Data(contentsOf: fileURL) else { return 0 }
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        guard let raw = try? JSONSerialization.jsonObject(with: bytes) as? [Any] else { return 0 }
        return raw.count
    }
}

// MARK: - Tweaks

@MainActor
final class BruTweakStore: ObservableObject {
    @Published private(set) var tweaks: [BruTweak] = []

    /// v1.0.11 retained load/save state — see BruSourceStore (v1.1.6:
    /// the Diagnostics screen is gone; the state stays).
    @Published var lastSaveError: String?
    @Published var lastSaveAt: Date?
    @Published var lastLoadDropped: Int = 0
    @Published var lastLoadDropDetail: String?

    private var fileURL: URL {
        BruPaths.tweaksURL.appendingPathComponent("tweaks.json")
    }

    init() {
        BruPaths.ensureDirectories()
        load()
    }

    /// Import a local tweak file (or .bundle / .framework directory)
    /// into Documents/BrewStore/Tweaks/<uuid>/ and register it.
    /// NOTE: .deb extraction happens at sign time (signing worker);
    /// this store only accepts, stores and lists tweak files.
    /// v1.0.2: async — the file copy runs off-main (a big .deb
    /// froze the UI); only the small record is published here.
    func addLocalTweak(fileURL: URL) async throws {
        let id = UUID().uuidString
        let folder = BruPaths.tweaksURL.appendingPathComponent(id, isDirectory: true)
        let destination = folder.appendingPathComponent(fileURL.lastPathComponent)
        do {
            try await Task.detached {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: fileURL, to: destination)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        let type = BruTweakType.fromFileName(fileURL.lastPathComponent)
        let tweak = BruTweak(
            id: id,
            name: fileURL.deletingPathExtension().lastPathComponent,
            bundleID: "",
            version: "",
            downloadURL: nil,
            iconURL: nil,
            description: "",
            tweakType: type,
            category: "",
            sourceID: "",
            sourceName: "Local",
            localFileName: fileURL.lastPathComponent,
            size: fileSize(of: fileURL),
            isEnabled: true
        )
        tweaks.append(tweak)
        save()
    }

    /// Register a tweak listed by a repo (no local file yet).
    func addRepoTweak(_ tweak: BruTweak) {
        if tweaks.contains(where: { $0.id == tweak.id }) { return }
        tweaks.append(tweak)
        save()
    }

    func removeTweak(id: String) {
        tweaks.removeAll(where: { $0.id == id })
        try? FileManager.default.removeItem(
            at: BruPaths.tweaksURL.appendingPathComponent(id, isDirectory: true))
        save()
    }

    func setEnabled(id: String, isEnabled: Bool) {
        guard let index = tweaks.firstIndex(where: { $0.id == id }) else { return }
        tweaks[index].isEnabled = isEnabled
        save()
    }

    func tweak(id: String) -> BruTweak? {
        tweaks.first(where: { $0.id == id })
    }

    private func fileSize(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    private func load() {
        let (decoded, dropped, unreadable, nestedDropped, dropDetail, _, unreadableDetail, _) = BruStorePersistence.loadRecords(BruTweak.self, from: fileURL)
        lastLoadDropped = dropped + nestedDropped
        lastLoadDropDetail = dropDetail
        if unreadable {
            // v1.0.12: same visibility rule as BruSourceStore.load —
            // an unreadable file counts as one drop with the reason
            // instead of looking like a clean empty load.
            lastLoadDropped = 1
            lastLoadDropDetail = unreadableDetail
            SigningLog.shared.info("Tweaks load: tweaks.json is unreadable (\(unreadableDetail ?? "unknown reason")) — starting with no tweaks (file left in place)")
        } else if dropped > 0 || nestedDropped > 0 {
            SigningLog.shared.info("Tweaks load: skipped \(dropped) unreadable record(s), \(nestedDropped) nested item(s) in tweaks.json\(dropDetail.map { " — \($0)" } ?? "")")
        } else if let dropDetail {
            SigningLog.shared.info("Tweaks load: \(dropDetail)")
        }
        tweaks = decoded
        // v1.0.11: load() NEVER rewrites the file (see BruSourceStore.load).
    }

    func save() {
        if let failure = BruStorePersistence.saveRecords(tweaks, to: fileURL, directory: BruPaths.tweaksURL) {
            lastSaveError = failure
            SigningLog.shared.info("Tweaks save failed: \(failure) (\(fileURL.path))")
        } else {
            lastSaveError = nil
            lastSaveAt = Date()
        }
    }

    /// Fresh re-read of tweaks.json from disk — NOT the in-memory
    /// list. v1.1.6: the Diagnostics screen that used to call this
    /// is gone; the method stays because the v1.1.1 host suite
    /// uses it as the on-disk verification mechanism. Does not
    /// move the load state above.
    func diskTweaksCount() -> Int {
        let (decoded, _, _, _, _, _, _, _) = BruStorePersistence.loadRecords(BruTweak.self, from: fileURL)
        return decoded.count
    }
}

// MARK: - Library (imported IPAs)

/// One IPA currently being imported (shown as a progress row in
/// the Apps tab the moment the import starts, not when it lands).
struct BruImportingFile: Identifiable, Equatable {
    var id: String
    var name: String
}

@MainActor
final class BruLibraryStore: ObservableObject {
    @Published private(set) var apps: [BruLibraryApp] = []
    /// IPAs mid-import (move/copy + read + icon extract in progress).
    @Published private(set) var importing: [BruImportingFile] = []

    /// v1.0.11 retained load/save state — see BruSourceStore (v1.1.6:
    /// the Diagnostics screen is gone; the state stays).
    @Published var lastSaveError: String?
    @Published var lastSaveAt: Date?
    @Published var lastLoadDropped: Int = 0
    @Published var lastLoadDropDetail: String?

    /// v1.0.3 — pure move-vs-copy decision for importIPA, kept
    /// static so host tests can test it without a store instance.
    /// True when the source already lives inside Documents/
    /// BrewStore/Downloads/ (the Get path: the download already
    /// made the only copy, so the import moves it into the
    /// library). False for anything else — Files-app imports,
    /// security-scoped URLs, staged duplicates — which must be
    /// copied so the original survives.
    nonisolated static func shouldMove(sourceURL: URL) -> Bool {
        let downloads = BruPaths.downloadsURL.standardizedFileURL
        let source = sourceURL.standardizedFileURL
        return source.path.hasPrefix(downloads.path + "/")
    }

    private var fileURL: URL {
        BruPaths.appsURL.appendingPathComponent("library.json")
    }

    init() {
        BruPaths.ensureDirectories()
        load()
    }

    /// Import an IPA into Documents/BrewStore/Apps/ with a unique name.
    /// Name / bundleID / version / icon come from Payload/*.app/
    /// Info.plist via BruIpaInfo (v1.0.2: FileHandle-based, reads
    /// only the plist + icon entries — no whole-file load).
    /// v1.0.2: async — the copy + read run off-main; the progress
    /// row is published before the work starts and the record the
    /// moment it lands. If reading the plist fails, the file name
    /// is used instead.
    /// v1.0.3: a file already in Downloads/ (the Get path) is MOVED
    /// into the library, not copied — the download already made
    /// the only copy. Files-app imports (outside the sandbox)
    /// still copy, so the original survives. See shouldMove.
    func importIPA(fileURL: URL, sourceName: String) async throws -> BruLibraryApp {
        let id = UUID().uuidString
        let uniqueName = id + "-" + fileURL.lastPathComponent
        let destination = BruPaths.appsURL.appendingPathComponent(uniqueName)
        let displayName = fileURL.deletingPathExtension().lastPathComponent
        importing.append(BruImportingFile(id: id, name: displayName))
        defer { importing.removeAll { $0.id == id } }
        // Heavy work off-main: move/copy the whole .ipa, read its
        // plist + icon. Only the small result comes back here.
        let result = try await Task.detached { () -> (name: String, bundleID: String, version: String, iconPNG: Data?) in
            try FileManager.default.createDirectory(at: BruPaths.appsURL, withIntermediateDirectories: true)
            if BruLibraryStore.shouldMove(sourceURL: fileURL) {
                do {
                    try FileManager.default.moveItem(at: fileURL, to: destination)
                } catch {
                    // Move failed (e.g. cross-volume): fall back to
                    // copy-then-delete-source. A half-moved
                    // destination is removed first so the copy
                    // cannot fail on an existing partial file. The
                    // library record is only created below, after
                    // the destination exists, so the library can
                    // never point at a missing file.
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.copyItem(at: fileURL, to: destination)
                    try? FileManager.default.removeItem(at: fileURL)
                }
            } else {
                try FileManager.default.copyItem(at: fileURL, to: destination)
            }
            let info = BruIpaInfo.read(from: destination)
            return (info.displayName, info.bundleID, info.version, info.icon?.pngData())
        }.value
        var iconFileName: String? = nil
        if let png = result.iconPNG {
            let iconName = "\(id).png"
            try? FileManager.default.createDirectory(at: BruPaths.iconsURL, withIntermediateDirectories: true)
            if (try? png.write(to: BruPaths.iconsURL.appendingPathComponent(iconName))) != nil {
                iconFileName = iconName
            }
        }
        let app = BruLibraryApp(
            id: id,
            name: result.name,
            bundleID: result.bundleID,
            version: result.version,
            fileName: uniqueName,
            isSigned: false,
            expiryDate: nil,
            iconFileName: iconFileName,
            dateAdded: Date(),
            sourceName: sourceName,
            selectedTweakIDs: [],
            signingOptions: nil
        )
        apps.append(app)
        save()
        return app
    }

    /// Replace a library app's file with a newly downloaded version
    /// (v1.3.1 build 31, Updates). Mirrors importIPA's move/copy +
    /// plist/icon read, but updates the SAME record in place instead
    /// of inserting a new one: version bumped, unsigned, expiry
    /// cleared, tweaks + signing options carried over, dateAdded
    /// kept, icon refreshed from the new file when it has one.
    /// The record is only touched AFTER the new file is safely in
    /// place and readable — a failed move/copy/read throws first,
    /// and an unreadable package throws after removing the staged
    /// file, so a failed update leaves the old version (and its
    /// file) exactly as it was. The old file is deleted from
    /// wherever it lived (Apps/ or Signed/); the replacement always
    /// lands in Apps/ unsigned, and the JIT mark is cleared with
    /// the signed binary (an unsigned app cannot have JIT).
    func updateAppFile(recordID: String, fileURL: URL, sourceApp: BruApp) async throws -> BruLibraryApp {
        guard let idx = apps.firstIndex(where: { $0.id == recordID }) else {
            throw BruAppUpdateError.recordNotFound
        }
        let old = apps[idx]
        let uniqueName = UUID().uuidString + "-" + fileURL.lastPathComponent
        let destination = BruPaths.appsURL.appendingPathComponent(uniqueName)
        let result = try await Task.detached { () -> (name: String, bundleID: String, version: String, iconPNG: Data?) in
            try FileManager.default.createDirectory(at: BruPaths.appsURL, withIntermediateDirectories: true)
            if BruLibraryStore.shouldMove(sourceURL: fileURL) {
                do {
                    try FileManager.default.moveItem(at: fileURL, to: destination)
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.copyItem(at: fileURL, to: destination)
                    try? FileManager.default.removeItem(at: fileURL)
                }
            } else {
                try FileManager.default.copyItem(at: fileURL, to: destination)
            }
            let info = BruIpaInfo.read(from: destination)
            return (info.displayName, info.bundleID, info.version, info.icon?.pngData())
        }.value
        // The new file is in place. A package whose plist yields no
        // bundle ID is not the app we asked for (corrupt download,
        // or an HTML error page saved as .ipa) — refuse it and
        // leave the old version untouched (the staged new file is
        // removed).
        guard !result.bundleID.isEmpty else {
            try? FileManager.default.removeItem(at: destination)
            throw BruAppUpdateError.unreadablePackage
        }
        // Safe to drop the old file now — from Apps/ or Signed/.
        try? FileManager.default.removeItem(at: old.fileURL)
        var iconFileName = old.iconFileName
        if let png = result.iconPNG {
            let iconName = "\(old.id).png"
            try? FileManager.default.createDirectory(at: BruPaths.iconsURL, withIntermediateDirectories: true)
            if (try? png.write(to: BruPaths.iconsURL.appendingPathComponent(iconName))) != nil {
                // A fresh icon replaced the old one: drop the old
                // icon file when it was a different file (e.g. a
                // custom icon picked in the Edit sheet).
                if let oldIcon = old.iconFileName, oldIcon != iconName,
                   let oldIconURL = old.iconFileURL {
                    try? FileManager.default.removeItem(at: oldIconURL)
                }
                iconFileName = iconName
            }
        }
        let info = BruAppUpdates.resolveUpdateInfo(
            fileDisplayName: result.name, fileBundleID: result.bundleID,
            fileVersion: result.version, sourceApp: sourceApp,
            oldName: old.name, oldBundleID: old.bundleID, oldVersion: old.version)
        let updated = BruAppUpdates.applyUpdate(
            to: old, newFileName: uniqueName, info: info,
            newSourceName: sourceApp.sourceName, newIconFileName: iconFileName)
        apps[idx] = updated
        BruJITManager.shared.clearEnabled(bundleID: old.bundleID)
        if updated.bundleID != old.bundleID {
            BruJITManager.shared.clearEnabled(bundleID: updated.bundleID)
        }
        save()
        return updated
    }

    /// Insert or replace a signed library record after a successful
    /// sign. When the signed app came from a library app, the
    /// unsigned record is flipped to signed (same id, tweaks and
    /// options carried over); a bare .ipa sign inserts a new signed
    /// record. The Apps tab picks the change up because
    /// BrewStoreState forwards the library store's objectWillChange,
    /// re-rendering the tab (v1.1.0); before that, the record
    /// updated but the tab never re-rendered until relaunch.
    func upsertSigned(libraryApp: BruLibraryApp?, result: BruSignEngine.Result) {
        let signed = result.signedApp
        // v1.1.7: extract the icon from the just-signed file NOW, at
        // sign time. The old code left every bare-.ipa sign with
        // iconFileName nil (hardcoded in the insert branch below)
        // and relied on the next reconcile's backfill to rescue it,
        // so signed apps showed the letter tile until a later
        // reconcile ran. Same fast random-access read the backfill
        // uses (tail + central directory + one icon entry — a few
        // hundred KiB at most); nil when the .app has no AppIcon PNG
        // (Assets.car-only icons are still not decoded).
        // v1.1.9: the signed file alone proved unreliable on device
        // (Devon, 2026-12-06: signed fresh on 1.1.7, the unsigned
        // version shows its icon, Cache/Icons/ HAS the .png files,
        // yet the signed row shows the letter tile) — so the icon
        // is resolved with fallbacks (see resolveSignedIconPNG)
        // and the outcome is logged (see logSignedIconOutcome).
        let signedURL = BruPaths.signedURL.appendingPathComponent(signed.signedFileName)
        let (iconPNG, iconSource) = resolveSignedIconPNG(signedURL: signedURL, libraryApp: libraryApp, bundleID: signed.bundleID)
        if let libraryApp, let idx = apps.firstIndex(where: { $0.id == libraryApp.id }) {
            var app = apps[idx]
            app.name = signed.displayName
            app.bundleID = signed.bundleID
            app.version = signed.version
            app.fileName = signed.signedFileName
            app.isSigned = true
            app.expiryDate = signed.profileExpirationDate
            app.selectedTweakIDs = libraryApp.selectedTweakIDs
            app.signingOptions = libraryApp.signingOptions
            fillMissingIcon(&app, iconPNG: iconPNG)
            apps[idx] = app
        } else if !signed.bundleID.isEmpty,
                  let idx = apps.firstIndex(where: { $0.bundleID == signed.bundleID && $0.isSigned }) {
            // v1.0.11 (assembly): re-signing a bare .ipa whose bundleID
            // is already signed (no library row, e.g. signed from
            // Files) used to fall through to the insert branch and
            // duplicate the signed record — the flip branch below only
            // matches unsigned records and the insert branch only
            // dedupes by fileName. Update the existing signed record
            // in place instead.
            var app = apps[idx]
            app.name = signed.displayName
            app.version = signed.version
            app.fileName = signed.signedFileName
            app.expiryDate = signed.profileExpirationDate
            fillMissingIcon(&app, iconPNG: iconPNG)
            apps[idx] = app
        } else if let idx = apps.firstIndex(where: { $0.bundleID == signed.bundleID && !$0.isSigned && !signed.bundleID.isEmpty }) {
            var app = apps[idx]
            app.name = signed.displayName
            app.version = signed.version
            app.fileName = signed.signedFileName
            app.isSigned = true
            app.expiryDate = signed.profileExpirationDate
            fillMissingIcon(&app, iconPNG: iconPNG)
            apps[idx] = app
        } else if !apps.contains(where: { $0.fileName == signed.signedFileName && $0.isSigned }) {
            let recordID = UUID().uuidString
            apps.insert(BruLibraryApp(
                id: recordID,
                name: signed.displayName,
                bundleID: signed.bundleID,
                version: signed.version,
                fileName: signed.signedFileName,
                isSigned: true,
                expiryDate: signed.profileExpirationDate,
                iconFileName: BruIpaInfo.cacheIconPNG(iconPNG, recordID: recordID, iconsDir: BruPaths.iconsURL),
                dateAdded: signed.signedDate,
                sourceName: libraryApp?.sourceName ?? "Signed",
                selectedTweakIDs: libraryApp?.selectedTweakIDs ?? [],
                signingOptions: libraryApp?.signingOptions
            ), at: 0)
        } else if let idx = apps.firstIndex(where: { $0.fileName == signed.signedFileName && $0.isSigned }) {
            // v1.1.9: close the empty-bundleID fall-through.
            // Branches 2/3 need a non-empty bundleID, so a sign
            // whose bundle ID is empty AND whose signed file
            // already has a record used to do nothing at all here
            // — no update, no icon attempt. Update that record in
            // place instead.
            var app = apps[idx]
            app.name = signed.displayName
            app.version = signed.version
            app.expiryDate = signed.profileExpirationDate
            fillMissingIcon(&app, iconPNG: iconPNG)
            apps[idx] = app
        }
        // v1.1.9: log the icon outcome — a future failure must
        // leave evidence in Settings → Logs instead of failing
        // silent (the v1.1.7 device report had no evidence at all).
        logSignedIconOutcome(bundleID: signed.bundleID, displayName: signed.displayName, iconPNG: iconPNG, iconSource: iconSource, signedFileName: signed.signedFileName)
        save()
    }

    /// v1.1.9: resolve icon bytes for a signed record, in priority
    /// order. (1) The just-signed file — the normal path (v1.1.7).
    /// (2) The library app the sign came from: its cached icon
    /// bytes — the unsigned row shows its icon on device, so those
    /// bytes are proven good — or the unsigned source file itself.
    /// (3) An unsigned sibling record with the same bundle ID:
    /// cached bytes, then its file. Covers the bundle-ID-change
    /// case: the sign renames the bundle ID, so no branch matches
    /// the unsigned row by bundleID and the new signed record
    /// would otherwise start icon-less while the icon sits on the
    /// old row. Returns the bytes and a short source tag for the
    /// signing log; (nil, "none") when nothing yields an icon
    /// (Assets.car-only apps have no bytes anywhere).
    private func resolveSignedIconPNG(signedURL: URL, libraryApp: BruLibraryApp?, bundleID: String) -> (Data?, String) {
        if let png = BruIpaInfo.iconData(from: signedURL) {
            return (png, "signed file")
        }
        if let libraryApp {
            if let cachedURL = libraryApp.iconFileURL,
               let png = try? Data(contentsOf: cachedURL) {
                return (png, "library app cached icon")
            }
            if FileManager.default.fileExists(atPath: libraryApp.fileURL.path),
               let png = BruIpaInfo.iconData(from: libraryApp.fileURL) {
                return (png, "unsigned source file")
            }
        }
        if !bundleID.isEmpty,
           let sibling = apps.first(where: { !$0.isSigned && $0.bundleID == bundleID }) {
            if let cachedURL = sibling.iconFileURL,
               let png = try? Data(contentsOf: cachedURL) {
                return (png, "unsigned sibling cached icon")
            }
            if FileManager.default.fileExists(atPath: sibling.fileURL.path),
               let png = BruIpaInfo.iconData(from: sibling.fileURL) {
                return (png, "unsigned sibling file")
            }
        }
        return (nil, "none")
    }

    /// v1.1.9: one signing-log line for the icon outcome of a sign.
    /// Bytes vs nil, cache write ok/fail, and which source the bytes
    /// came from — so a future on-device failure leaves evidence
    /// in Settings → Logs instead of failing silent.
    private func logSignedIconOutcome(bundleID: String, displayName: String, iconPNG: Data?, iconSource: String, signedFileName: String) {
        let label = bundleID.isEmpty ? displayName : bundleID
        guard let record = apps.first(where: { $0.fileName == signedFileName && $0.isSigned }) else {
            SigningLog.shared.info("Signed icon (\(label)): no library record was created for this sign")
            return
        }
        if let iconPNG {
            if let name = record.iconFileName {
                SigningLog.shared.info("Signed icon (\(label)): \(iconPNG.count) bytes from \(iconSource); record icon is \(name)")
            } else {
                SigningLog.shared.info("Signed icon (\(label)): \(iconPNG.count) bytes from \(iconSource), but the cache write failed — letter tile")
            }
        } else if let name = record.iconFileName {
            SigningLog.shared.info("Signed icon (\(label)): no icon in the signed file or the unsigned source; record keeps its existing icon \(name)")
        } else {
            SigningLog.shared.info("Signed icon (\(label)): no icon in the signed file or the unsigned source — letter tile")
        }
    }

    /// v1.1.7: fill a signed record's missing icon from the
    /// just-signed file. Never overwrites an existing icon
    /// (import-extracted, or a custom icon picked in Edit).
    /// v1.1.9: also adopts a cached `<recordID>.png` file that is
    /// already on disk under a nil (or stale, file-gone)
    /// iconFileName — the v1.1.7 device report had icon .png files
    /// in Cache/Icons/ while the record showed the letter tile:
    /// the bytes are there, the name was lost. A stale name (file
    /// gone) is cleared first so it can be re-filled instead of
    /// pointing at nothing forever. Returns the icon file name
    /// the record ends up with, or nil.
    @discardableResult
    private func fillMissingIcon(_ app: inout BruLibraryApp, iconPNG: Data?) -> String? {
        if let existing = app.iconFileName, !existing.isEmpty {
            if app.iconFileURL != nil { return existing }
            app.iconFileName = nil
        }
        let adoptedName = "\(app.id).png"
        if FileManager.default.fileExists(atPath: BruPaths.iconsURL.appendingPathComponent(adoptedName).path) {
            app.iconFileName = adoptedName
            return adoptedName
        }
        guard let png = iconPNG else { return nil }
        app.iconFileName = BruIpaInfo.cacheIconPNG(png, recordID: app.id, iconsDir: BruPaths.iconsURL)
        return app.iconFileName
    }

    /// True while a reconcile scan is in flight (v1.0.9): a second
    /// caller returns early instead of starting a duplicate scan —
    /// the in-flight run publishes from live state, so nothing is
    /// lost by skipping.
    private var isReconciling = false

    /// Reconcile the library with disk + the certificate store:
    /// merge signed apps (signed-apps.json) and orphan Signed/*.ipa
    /// / *.tipa files, drop records whose files are gone, and backfill icons
    /// for records that have none. Called on launch and on Apps
    /// appear. All file IO + IPA reads run off-main; only the
    /// merged list is published here.
    /// v1.0.9: the merge used to be computed from the `existing`
    /// snapshot captured BEFORE the scan and then published over
    /// live state — a record appended by an import/Get while the
    /// scan ran was not in the snapshot, so `apps = merged`
    /// clobbered it and save() made the drop permanent. The app
    /// only reappeared after a restart, when the next reconcile
    /// re-added it as an orphan. The merge now publishes from the
    /// LIVE list at publish time, re-stats files the stale scan
    /// says are missing, and protects records added since the
    /// scan started. Genuinely deleted files still disappear
    /// (not in the scan, not on disk, not protected).
    func reconcile(signedApps: [BruSignedApp]) async {
        guard !isReconciling else { return }
        isReconciling = true
        defer { isReconciling = false }
        let existing = apps
        let scan = await Task.detached { () -> (present: Set<String>, orphans: [BruLibraryApp], iconUpdates: [(id: String, iconFileName: String)]) in
            let fm = FileManager.default
            let signedFiles = (try? fm.contentsOfDirectory(atPath: BruPaths.signedURL.path)) ?? []
            let appFiles = (try? fm.contentsOfDirectory(atPath: BruPaths.appsURL.path)) ?? []
            var present = Set(signedFiles)
            present.formUnion(appFiles)
            let knownFileNames = Set(existing.map { $0.fileName })
                .union(signedApps.map { $0.signedFileName })
            var orphans: [BruLibraryApp] = []
            var iconUpdates: [(id: String, iconFileName: String)] = []
            // Orphan Signed/*.ipa / *.tipa files: read name/icon off-main.
            for file in signedFiles where BruInstallablePackage.isInstallablePackage(file) && !knownFileNames.contains(file) {
                let url = BruPaths.signedURL.appendingPathComponent(file)
                let info = BruIpaInfo.read(from: url)
                let iconName = UUID().uuidString + ".png"
                var iconFileName: String? = nil
                if let png = info.icon?.pngData() {
                    try? fm.createDirectory(at: BruPaths.iconsURL, withIntermediateDirectories: true)
                    if (try? png.write(to: BruPaths.iconsURL.appendingPathComponent(iconName))) != nil {
                        iconFileName = iconName
                    }
                }
                orphans.append(BruLibraryApp(
                    id: UUID().uuidString,
                    name: info.displayName,
                    bundleID: info.bundleID,
                    version: info.version,
                    fileName: file,
                    isSigned: true,
                    expiryDate: nil,
                    iconFileName: iconFileName,
                    dateAdded: Date(),
                    sourceName: "Signed",
                    selectedTweakIDs: [],
                    signingOptions: nil
                ))
            }
            // Icon backfill for records that never got one.
            // v1.1.9: (1) the own-file read is now iconData — the
            // same icon selection, raw bytes. The old
            // read().icon?.pngData() path needs a real UIImage, so
            // it could never be proved on the Linux host; (2) adopt
            // an already-cached `<recordID>.png` (the v1.1.7 device
            // report: the bytes are in Cache/Icons/ while the
            // record shows the letter tile — the name was lost);
            // (3) fall back to an unsigned sibling with the same
            // bundle ID — its cached icon bytes first, then its
            // file — which covers the bundle-ID-change case, where
            // the signed record's own file has no readable icon
            // but the unsigned row's does. Fallback rescues are
            // logged so a future failure leaves evidence.
            let unsignedByBundleID: [String: BruLibraryApp] = Dictionary(
                existing.filter { !$0.isSigned && !$0.bundleID.isEmpty }.map { ($0.bundleID, $0) },
                uniquingKeysWith: { first, _ in first })
            for app in existing where app.iconFileName == nil {
                let iconName = "\(app.id).png"
                if fm.fileExists(atPath: BruPaths.iconsURL.appendingPathComponent(iconName).path) {
                    iconUpdates.append((id: app.id, iconFileName: iconName))
                    continue
                }
                var png = BruIpaInfo.iconData(from: app.fileURL)
                var source = "own file"
                if png == nil, let sibling = unsignedByBundleID[app.bundleID] {
                    if let cachedURL = sibling.iconFileURL,
                       let bytes = try? Data(contentsOf: cachedURL) {
                        png = bytes
                        source = "unsigned sibling cached icon"
                    } else if fm.fileExists(atPath: sibling.fileURL.path),
                              let bytes = BruIpaInfo.iconData(from: sibling.fileURL) {
                        png = bytes
                        source = "unsigned sibling file"
                    }
                }
                guard let png else { continue }
                try? fm.createDirectory(at: BruPaths.iconsURL, withIntermediateDirectories: true)
                if (try? png.write(to: BruPaths.iconsURL.appendingPathComponent(iconName))) != nil {
                    iconUpdates.append((id: app.id, iconFileName: iconName))
                    if source != "own file" {
                        SigningLog.shared.info("Icon backfill (\(app.bundleID)): \(png.count) bytes from \(source)")
                    }
                }
            }
            return (present, orphans, iconUpdates)
        }.value
        // v1.0.9: publish from LIVE state, not the pre-scan snapshot.
        // Records appended while the scan ran (import/Get, sign)
        // are in `apps` now but not in `existing` — merging from
        // the snapshot would clobber them. Re-stat files the stale
        // scan says are missing (a file can land after the listing
        // was read), and protect records added since the scan
        // started even if the stat somehow misses them.
        let live = apps
        let protectedFileNames = Set(live.map { $0.fileName })
            .subtracting(existing.map { $0.fileName })
        var present = scan.present
        for app in live where !present.contains(app.fileName) {
            if FileManager.default.fileExists(atPath: app.fileURL.path) {
                present.insert(app.fileName)
            }
        }
        var merged = BruLibraryReconcile.merge(
            existing: live, signed: signedApps,
            orphans: scan.orphans, presentFileNames: present,
            protectedFileNames: protectedFileNames)
        for update in scan.iconUpdates {
            if let idx = merged.firstIndex(where: { $0.id == update.id }) {
                merged[idx].iconFileName = update.iconFileName
            }
        }
        if merged != apps {
            apps = merged
            save()
        }
    }

    func removeApp(id: String) {
        guard let app = apps.first(where: { $0.id == id }) else { return }
        apps.removeAll(where: { $0.id == id })
        // v1.0.4: a removed app is no longer JIT-enabled.
        BruJITManager.shared.clearEnabled(bundleID: app.bundleID)
        try? FileManager.default.removeItem(at: app.fileURL)
        if let iconURL = app.iconFileURL {
            try? FileManager.default.removeItem(at: iconURL)
        }
        save()
    }

    func updateApp(_ app: BruLibraryApp) {
        guard let index = apps.firstIndex(where: { $0.id == app.id }) else { return }
        apps[index] = app
        save()
    }

    func app(id: String) -> BruLibraryApp? {
        apps.first(where: { $0.id == id })
    }

    private func load() {
        let (decoded, dropped, unreadable, nestedDropped, dropDetail, _, unreadableDetail, _) = BruStorePersistence.loadRecords(BruLibraryApp.self, from: fileURL)
        lastLoadDropped = dropped + nestedDropped
        lastLoadDropDetail = dropDetail
        if unreadable {
            // v1.0.12: same visibility rule as BruSourceStore.load —
            // an unreadable file counts as one drop with the reason
            // instead of looking like a clean empty load.
            lastLoadDropped = 1
            lastLoadDropDetail = unreadableDetail
            SigningLog.shared.info("Library load: library.json is unreadable (\(unreadableDetail ?? "unknown reason")) — starting with no apps (file left in place)")
        } else if dropped > 0 || nestedDropped > 0 {
            SigningLog.shared.info("Library load: skipped \(dropped) unreadable record(s), \(nestedDropped) nested item(s) in library.json\(dropDetail.map { " — \($0)" } ?? "")")
        } else if let dropDetail {
            SigningLog.shared.info("Library load: \(dropDetail)")
        }
        apps = decoded
        // v1.0.11: load() NEVER rewrites the file (see BruSourceStore.load).
    }

    func save() {
        if let failure = BruStorePersistence.saveRecords(apps, to: fileURL, directory: BruPaths.appsURL) {
            lastSaveError = failure
            SigningLog.shared.info("Library save failed: \(failure) (\(fileURL.path))")
        } else {
            lastSaveError = nil
            lastSaveAt = Date()
        }
    }

    /// Fresh re-read of library.json from disk — NOT the in-memory
    /// list. v1.1.6: the Settings → Diagnostics screen that used
    /// to call this is gone; the method stays because the v1.1.1
    /// host suite uses it as the on-disk verification mechanism.
    /// Does not move the load state above.
    func diskLibraryCount() -> Int {
        let (decoded, _, _, _, _, _, _, _) = BruStorePersistence.loadRecords(BruLibraryApp.self, from: fileURL)
        return decoded.count
    }
}

// MARK: - App state

@MainActor
final class BrewStoreState: ObservableObject {
    let sources = BruSourceStore()
    let tweaks = BruTweakStore()
    let library = BruLibraryStore()
    let certificates = BruCertificateStore.shared
    /// v1.0.6: purchase records live in their own
    /// `purchases.json` (Documents/BrewStore/), NOT inside the
    /// `BruLibraryApp` record — deleting a library app must NOT
    /// delete the purchase record. No delete-purchase UI in
    /// v1.0.6; the record survives app deletion.
    let purchases = BruPurchaseStore(directory: BruPaths.rootURL)

    /// v1.0.10: a one-time unlock code that arrived in a browser
    /// payment-result redirect (`brewstore://payment-result?
    /// status=success&code=...`). The payment sheet consumes it
    /// (verifies it, then clears it) when it is in the
    /// awaiting-return phase; nothing else reads it. The code is
    /// held in memory only, never written to disk.
    @Published var pendingUnlockCode: BruPendingUnlockCode?

    /// v1.3.0: an update found by the launch check (GitHub latest
    /// release newer than the running build). ContentView shows
    /// the "Update Found" popup from this; nil = no update / no
    /// check yet / check failed silently. Set once per launch,
    /// never auto-downloads.
    @Published var updateFound: BruSelfUpdateInfo?

    /// v1.3.1: the payment sheet asked to jump to Settings →
    /// Patreon (Patreon login is mandatory for Patreon apps).
    /// ContentView observes this and switches to the Settings
    /// tab, then resets it — same pattern as `updateFound`.
    @Published var goToPatreonSettings = false

    /// v1.3.0: check the GitHub latest release once per launch.
    /// Silent on every failure (no network, no release yet) — the
    /// popup only appears when a newer version actually exists.
    func checkSelfUpdateOnLaunch() async {
        switch await BruSelfUpdate.checkForUpdate(currentVersion: BrewStore.version) {
        case .updateAvailable(let version, let downloadURL):
            await MainActor.run { updateFound = BruSelfUpdateInfo(version: version, downloadURL: downloadURL) }
        case .upToDate, .unavailable:
            break
        }
    }

    @Published var settings: BrewStoreSettings {
        didSet { saveSettings() }
    }

    private static let settingsKey = "BrewStoreSettings"

    /// Last library reconcile (launch / Apps appear). Reconcile is
    /// idempotent but scans disk, so Apps-appear runs are throttled.
    private var lastReconcile: Date?

    /// v1.1.0: retains the parent-forwards-child subscriptions
    /// set up in init. The cancellables live as long as the state
    /// does (the state is the app's lifetime), so forwarding never
    /// stops; dropping one would silently unregister it (real
    /// Combine cancels on deinit), which is exactly the class of
    /// bug this fix removes.
    private var cancellables = Set<AnyCancellable>()

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(BrewStoreSettings.self, from: data) {
            settings = decoded
        } else {
            settings = BrewStoreSettings()
        }
        BruPaths.ensureDirectories()
        // v1.1.0: parent-forwards-child objectWillChange. Every
        // view observes only `state` via @EnvironmentObject and
        // reads THROUGH it (`state.sources.allApps`,
        // `state.library.apps`, ...), but the values live on the
        // child stores' @Published properties — and only the CHILD
        // used to emit, so no view ever re-rendered when a source
        // was added/toggled or an app imported (Devon, 2026-12-06:
        // Today and the toggles only caught up after a restart,
        // when the fresh load read the saved values). Each child
        // now forwards its objectWillChange into the parent's, so
        // one child emission is exactly one parent emission: no
        // double-fire, and no view needs to observe a child store
        // directly. `purchases` is deliberately NOT here — it is
        // not ObservableObject, and `recordPurchase` already
        // broadcasts the parent's own objectWillChange.
        sources.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        tweaks.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        library.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        certificates.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        // v1.0.2: signed apps must show up in the Apps tab without
        // a relaunch — reconcile the library with disk + the
        // certificate store as soon as the app starts.
        Task { await reconcileLibrary() }
    }

    /// Merge signed apps + orphan Signed/*.ipa / *.tipa files into the
    /// library, drop gone records, backfill missing icons. Safe to
    /// call repeatedly; Apps-appear calls are throttled to 30 s.
    func reconcileLibrary(force: Bool = false) async {
        if !force, let last = lastReconcile, Date().timeIntervalSince(last) < 30 { return }
        lastReconcile = Date()
        await library.reconcile(signedApps: certificates.signedApps)
    }

    /// Called by the payment sheet after a successful payment:
    /// records the purchase and re-renders every row (the Pay
    /// button becomes Get for re-download). `BruPurchaseStore`
    /// is not itself ObservableObject, so the state broadcasts.
    func recordPurchase(_ purchase: BruPurchase) {
        purchases.record(purchase)
        objectWillChange.send()
    }

    /// Called by the signing sheet after a successful sign: the
    /// signed IPA joins the library at once (same @Published
    /// update, no relaunch).
    func handleSigned(libraryApp: BruLibraryApp?, result: BruSignEngine.Result) {
        library.upsertSigned(libraryApp: libraryApp, result: result)
    }

    private func saveSettings() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: Self.settingsKey)
    }

    /// Route a URL opened by the system. Claims source deep links,
    /// .ipa / .tipa files and tweak files; certificate files (.p12 /
    /// .mobileprovision) return false so the Settings worker handles
    /// them. Returns true when the URL was claimed.
    func handleOpenURL(_ url: URL) -> Bool {
        // v1.3.1: a Patreon login callback
        // (brewstore://patreon-auth?code=...&state=...).
        // Claimed FIRST — the brewstore:// scheme would
        // otherwise fall through to the source branch below
        // and return false. The auth store consumes the code
        // only when its state matches the in-flight login, so
        // a stale or foreign callback is ignored, never
        // exchanged. (Apple-only: the auth store uses
        // ASWebAuthenticationSession + Keychain, which never
        // compile on the Linux host.)
        if url.scheme?.lowercased() == "brewstore",
           url.host?.lowercased() == "patreon-auth" {
            #if canImport(AuthenticationServices)
            return BruPatreonAuth.shared.handleCallback(url: url)
            #else
            return false
            #endif
        }
        // v1.0.10: a browser payment-result redirect carrying a
        // one-time unlock code. Claimed here so the payment sheet
        // can verify it; `status=cancelled` and code-less results
        // are NOT claimed — they fall through and return false
        // as before.
        if let result = bruParsePaymentResult(url: url),
           result.status.lowercased() == "success",
           let code = result.code, !code.isEmpty {
            pendingUnlockCode = BruPendingUnlockCode(bundleID: result.bundleID,
                                                     code: code,
                                                     receivedAt: Date())
            return true
        }
        if BruURLCode.isSourceURL(url) {
            guard BruURLCode.sourceURL(from: url) != nil else { return false }
            Task { await sources.addSource(from: url) }
            return true
        }
        let ext = url.pathExtension.lowercased()
        // v1.1.2: .ipa / .tipa are one check (BruInstallablePackage)
        // — the next package extension is a one-line change there,
        // not a new case here. The switch below only handles the
        // remaining extension-gated branches.
        if BruInstallablePackage.isInstallablePackage(url) {
            // v1.0.7: stage the scoped file first (scope held around
            // the copy inside BrewScopedFile) — importIPA copies on a
            // detached task, which does not hold this scope. The
            // staged file is in-sandbox, so the import's own copy
            // needs no scope. Silent on failure, as before.
            Task {
                do {
                    let staged = try await BrewScopedFile.stage(url, into: FileManager.default.temporaryDirectory, prefix: "brew-pick")
                    defer { try? FileManager.default.removeItem(at: staged) }
                    _ = try await library.importIPA(fileURL: staged, sourceName: "Files")
                } catch {
                    // v1.0.11 (assembly): was a bare `catch {}` — a failed
                    // open-in import vanished silently. Log it so the
                    // failure is visible in Settings → Logs.
                    SigningLog.shared.info("Open package failed: \(error.localizedDescription) (\(url.lastPathComponent))")
                }
            }
            return true
        }
        switch ext {
        case "deb", "dylib", "zip":
            // v1.0.7: same staging as the package case — addLocalTweak
            // copies on a detached task.
            Task {
                do {
                    let staged = try await BrewScopedFile.stage(url, into: FileManager.default.temporaryDirectory, prefix: "brew-pick")
                    defer { try? FileManager.default.removeItem(at: staged) }
                    try await tweaks.addLocalTweak(fileURL: staged)
                } catch {
                    // v1.0.11 (assembly): was a bare `catch {}` — see the
                    // package case above.
                    SigningLog.shared.info("Open tweak failed: \(error.localizedDescription) (\(url.lastPathComponent))")
                }
            }
            return true
        case "mobileprovision", "p12":
            return false
        default:
            return false
        }
    }
}

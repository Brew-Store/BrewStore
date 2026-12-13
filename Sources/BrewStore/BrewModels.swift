// BruModels.swift
//
// BrewStore — shared model contract. Written for BrewStore v1.0.0.
// This file is the contract every other BrewStore file builds against:
// workers must use these exact type names, cases and member names.
// Do not rename anything here without updating all callers.
//
// Colour palette: Orange-Red (#FF3B30 -> #FF6A00 gradient).
// Certificate-only signing. No Apple ID, no anisette, no AltServer,
// no AltSign code anywhere in this app.

import Foundation
import SwiftUI

// MARK: - Shared helpers

enum BrewStore {
    static let appName = "BrewStore"
    static let bundleID = "com.speakthepeak.brewstore"
    static let version = "1.3.2"
    static let build = "37"
    /// Orange-Red palette.
    static let red = Color(red: 1.0, green: 0.23, blue: 0.19)      // #FF3B30
    static let orange = Color(red: 1.0, green: 0.42, blue: 0.0)    // #FF6A00
    static let gradient = LinearGradient(
        colors: [red, orange], startPoint: .leading, endPoint: .trailing)
}

/// A `.tipa` is a TrollStore package: a zip identical in structure
/// to an `.ipa` (Payload/*.app), distinguished only by the
/// extension. Treat both exactly alike everywhere — import, parse,
/// sign, install, library, reconcile, download naming — and keep
/// the original extension (never rename a `.tipa` to `.ipa`).
///
/// The single source of truth for "is this an installable app
/// package". Every extension check in the app goes through here so
/// the next extension is a one-line change: append it to
/// `extensions` and every call site accepts it. No call site may
/// compare against "ipa" / ".ipa" directly.
enum BruInstallablePackage {
    /// Canonical (lowercase) package extensions, in preference
    /// order. `extensions[0]` is the default for generated names.
    static let extensions: [String] = ["ipa", "tipa"]

    /// The default extension for generated package file names.
    static var defaultExtension: String { extensions[0] }

    /// The lowercased extension of a file name, path, or URL
    /// string — the part after the last "." in the last path
    /// component, with any query string / fragment stripped.
    /// "" when there is no extension. A leading-dot name (".tipa"
    /// as a hidden file, no stem) has no extension, matching
    /// `URL.pathExtension`.
    static func packageExtension(of value: String) -> String {
        var text = value
        if let q = text.firstIndex(of: "?") { text = String(text[..<q]) }
        if let h = text.firstIndex(of: "#") { text = String(text[..<h]) }
        let last = text.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? text
        guard let dot = last.lastIndex(of: "."),
              dot != last.startIndex else { return "" }
        let ext = last[last.index(after: dot)...]
        guard !ext.isEmpty else { return "" }
        return ext.lowercased()
    }

    /// The lowercased extension of a URL (its path component only —
    /// a query string never leaks into the extension).
    static func packageExtension(of url: URL) -> String {
        url.pathExtension.lowercased()
    }

    /// True when a file name, path, or URL string names an
    /// installable app package (`.ipa` / `.tipa`, any case).
    static func isInstallablePackage(_ value: String) -> Bool {
        extensions.contains(packageExtension(of: value))
    }

    /// True when a URL's path names an installable app package.
    static func isInstallablePackage(_ url: URL) -> Bool {
        extensions.contains(packageExtension(of: url))
    }

    /// The file name a download should be saved under: the URL's
    /// own last path component when it names an installable
    /// package, otherwise "<bundleID>-<version>.ipa". A `.tipa`
    /// URL keeps its `.tipa` name; a URL with no usable package
    /// name gets the default.
    static func downloadFileName(for url: URL, bundleID: String, version: String) -> String {
        guard !url.lastPathComponent.isEmpty, isInstallablePackage(url) else {
            return "\(bundleID)-\(version).\(defaultExtension)"
        }
        return url.lastPathComponent
    }
}

/// App documents root: Documents/BrewStore/
enum BruPaths {
    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    }
    static var rootURL: URL { documentsURL.appendingPathComponent("BrewStore", isDirectory: true) }
    static var appsURL: URL { rootURL.appendingPathComponent("Apps", isDirectory: true) }
    static var signedURL: URL { rootURL.appendingPathComponent("Signed", isDirectory: true) }
    static var tweaksURL: URL { rootURL.appendingPathComponent("Tweaks", isDirectory: true) }
    static var sourcesURL: URL { rootURL.appendingPathComponent("Sources", isDirectory: true) }
    static var certificatesURL: URL { rootURL.appendingPathComponent("Certificates", isDirectory: true) }
    static var downloadsURL: URL { rootURL.appendingPathComponent("Downloads", isDirectory: true) }
    static var cacheURL: URL { rootURL.appendingPathComponent("Cache", isDirectory: true) }
    /// Extracted IPA icons + downloaded source icons, as PNG files.
    static var iconsURL: URL { cacheURL.appendingPathComponent("Icons", isDirectory: true) }

    static func ensureDirectories() {
        migrateLegacyRootIfNeeded()
        let fm = FileManager.default
        for url in [rootURL, appsURL, signedURL, tweaksURL, sourcesURL, certificatesURL, downloadsURL, cacheURL, iconsURL] {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    /// v1.0.5 rename migration (belt-and-braces): move the old
    /// Documents/BruStore/ tree to Documents/BrewStore/ if it is
    /// still there. With the bundle-ID change the old container is
    /// normally unreachable anyway, so this is a no-op in practice.
    static func migrateLegacyRootIfNeeded() {
        let fm = FileManager.default
        let legacy = documentsURL.appendingPathComponent("BruStore", isDirectory: true)
        guard fm.fileExists(atPath: legacy.path),
              !fm.fileExists(atPath: rootURL.path) else { return }
        try? fm.moveItem(at: legacy, to: rootURL)
    }
}

// MARK: - Source formats

/// Every repo format BrewStore can read. Detection is tolerant: JSON is
/// tried first, then APT (Release/Packages).
enum BruSourceFormat: String, Codable, CaseIterable {
    case bruStore = "BrewStore"
    case altStore = "AltStore"
    case feather = "Feather"
    case scarlet = "Scarlet"
    case esign = "ESign"
    case mapleSign = "MapleSign"
    case kravaSign = "KravaSign"
    case cydia = "Cydia"
    case sileo = "Sileo"
    case unknown = "Unknown"

    init?(rawValue: String) {
        // Case-insensitive (v1.0.12): real repos and older saves
        // carry "altstore", "ALTSTORE", or the old "BruStore"
        // spelling — all of those used to fall through to .unknown
        // without dropping the record, silently losing the format.
        switch rawValue.lowercased() {
        case "brewstore", "brustore": self = .bruStore
        case "altstore": self = .altStore
        case "feather": self = .feather
        case "scarlet": self = .scarlet
        case "esign": self = .esign
        case "maplesign": self = .mapleSign
        case "kravasign": self = .kravaSign
        case "cydia": self = .cydia
        case "sileo": self = .sileo
        default: self = .unknown
        }
    }

    static var allCases: [BruSourceFormat] {
        var out: [BruSourceFormat] = []
        out.append(.bruStore); out.append(.altStore); out.append(.feather)
        out.append(.scarlet); out.append(.esign); out.append(.mapleSign)
        out.append(.kravaSign); out.append(.cydia); out.append(.sileo)
        out.append(.unknown)
        return out
    }

    var isAPT: Bool { self == .cydia || self == .sileo }
}

// MARK: - Normalised app / tweak models

/// How a paid app takes payment (v1.0.6). Only the BrewStore
/// native format carries all three routes; the AltStore family
/// only ever yields `.patreon` (via the `patreon` pledge object).
/// Unknown strings decode to nil, never a throw — see the
/// tolerant `BruApp.init(from:)` below.
enum BruPaymentType: String, Codable {
    case url = "url"
    case inApp = "in-app"
    case patreon = "patreon"

    init?(rawValue: String) {
        switch rawValue.lowercased() {
        case "url": self = .url
        case "in-app": self = .inApp
        case "patreon": self = .patreon
        default: return nil
        }
    }
}

/// One app from any source, normalised so every tab renders one type.
struct BruApp: Codable, Identifiable, Equatable, Hashable {
    var id: String // bundleID + version, or a UUID when no bundleID
    var name: String
    var bundleID: String
    var developerName: String
    var version: String
    var versionDate: Date?
    var versionDescription: String
    /// Long-form app description (v1.1.1): the repo's `description`
    /// key (JSON) or `Description:` field (APT). This is the text
    /// the app-detail Description section shows. It is deliberately
    /// separate from `versionDescription` (per-version release
    /// notes, shown in About): the two must never hold the same
    /// text — see BrewSourceParser.buildApp.
    var description: String
    var downloadURL: URL?
    var iconURL: URL?
    var screenshots: [URL]
    var subtitle: String
    var category: String
    var size: Int64?
    var minimumOSVersion: String
    var sourceID: String
    var sourceName: String
    // MARK: Payment (v1.0.6) — all Optional, all default nil.
    // Free apps have every one of these nil. Only the BrewStore
    // native format and the AltStore family's `patreon` object
    // ever set them; every other format stays Get-only.
    var price: Double?
    var currency: String?
    var paymentType: BruPaymentType?
    var paymentURL: URL?
    var patreonURL: URL?
    /// Tier names the developer lists for this Patreon app
    /// (from the source `patreon` object's `tiers` array, v1.3.1).
    /// Empty means "any active pledge to this creator qualifies"
    /// — the amount check alone decides. Only used for Patreon
    /// apps; every other app keeps this empty.
    var patreonTiers: [String]
    /// Optional developer endpoint the app can GET after checkout
    /// (see SOURCE-FORMAT.md). A 2xx JSON `{"paid": true}` means
    /// "the developer's page confirmed this purchase" — never
    /// "Payment verified".
    var paymentVerificationURL: URL?

    init(id: String? = nil, name: String, bundleID: String, developerName: String = "",
         version: String = "", versionDate: Date? = nil, versionDescription: String = "",
         description: String = "",
         downloadURL: URL? = nil, iconURL: URL? = nil, screenshots: [URL] = [],
         subtitle: String = "", category: String = "", size: Int64? = nil,
         minimumOSVersion: String = "", sourceID: String = "", sourceName: String = "",
         price: Double? = nil, currency: String? = nil, paymentType: BruPaymentType? = nil,
         paymentURL: URL? = nil, patreonURL: URL? = nil, patreonTiers: [String] = [],
         paymentVerificationURL: URL? = nil) {
        self.id = id ?? "\(bundleID)@\(version)"
        self.name = name
        self.bundleID = bundleID
        self.developerName = developerName
        self.version = version
        self.versionDate = versionDate
        self.versionDescription = versionDescription
        self.description = description
        self.downloadURL = downloadURL
        self.iconURL = iconURL
        self.screenshots = screenshots
        self.subtitle = subtitle
        self.category = category
        self.size = size
        self.minimumOSVersion = minimumOSVersion
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.price = price
        self.currency = currency
        self.paymentType = paymentType
        self.paymentURL = paymentURL
        self.patreonURL = patreonURL
        self.patreonTiers = patreonTiers
        self.paymentVerificationURL = paymentVerificationURL
    }

    /// True when the app asks for payment: a payment route is set,
    /// or a positive price is set. A bare `patreonURL` with no
    /// paymentType/price is a donation link, NOT a paid app.
    var isPaid: Bool {
        paymentType != nil || (price ?? 0) > 0
    }

    /// Formatted price for the Pay button, e.g. "$2.99", or
    /// "$3/mo" for a Patreon pledge (monthly, never one-time).
    /// Nil when no price is set (caller shows "Pay" instead).
    /// Locale is pinned to en_US_POSIX so the amount renders the
    /// same on device and on the Linux host: Linux ICU inserts a
    /// non-breaking space between the currency symbol and the
    /// amount ("$ 2.99"), iOS does not ("$2.99") — the NBSP (and
    /// any plain space) is stripped so both agree.
    var priceText: String? {
        guard let price, price > 0 else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = (currency?.isEmpty == false) ? currency : "USD"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        guard var text = formatter.string(from: NSNumber(value: price)) else { return nil }
        text = text.replacingOccurrences(of: "\u{00A0}", with: "")
        text = text.replacingOccurrences(of: " ", with: "")
        if paymentType == .patreon { text += "/mo" }
        return text
    }
}

// MARK: - BruApp tolerant decoding (v1.0.11: fully tolerant)

/// Drop log for drops during ONE Codable decode. `BruStorePersistence.loadRecords`
/// resets this before each record decode and takes it afterwards, so a
/// nested drop is attributed to the record it came from. Two channels:
/// `nested` — whole array elements skipped (a bad app/tweak inside a
/// source); `fields` — single fields that were present but unusable
/// and were kept as nil / skipped (a bad iconURL, an unparseable
/// date). Successful coercions (a size given as a string, an ISO
/// date) record nothing. Lock-guarded: decodes run on MainActor, but
/// nothing here assumes that.
enum BruDecodeDropLog {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var nested: [String] = []
        var fields: [String] = []
    }
    private static let box = Box()

    static func reset() {
        box.lock.lock(); defer { box.lock.unlock() }
        box.nested = []
        box.fields = []
    }

    static func recordNested(_ detail: String) {
        box.lock.lock(); defer { box.lock.unlock() }
        box.nested.append(detail)
    }

    static func recordField(_ detail: String) {
        box.lock.lock(); defer { box.lock.unlock() }
        box.fields.append(detail)
    }

    /// Take + clear both channels.
    static func take() -> (nested: [String], fields: [String]) {
        box.lock.lock(); defer { box.lock.unlock() }
        let out = (box.nested, box.fields)
        box.nested = []
        box.fields = []
        return out
    }

    /// Short human-readable reason for a DecodingError, with its key
    /// path rendered as `apps[0].size` (integer keys as `[n]`).
    static func describe(_ error: Error) -> String {
        guard let e = error as? DecodingError else { return error.localizedDescription }
        switch e {
        case .typeMismatch(let type, let ctx):
            return "\(pathString(ctx.codingPath)): expected \(type) — \(ctx.debugDescription)"
        case .valueNotFound(let type, let ctx):
            return "\(pathString(ctx.codingPath)): missing \(type)"
        case .keyNotFound(let key, let ctx):
            return "\(pathString(ctx.codingPath)): missing key '\(key.stringValue)'"
        case .dataCorrupted(let ctx):
            return "\(pathString(ctx.codingPath)): \(ctx.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }

    static func pathString(_ path: [CodingKey]) -> String {
        guard !path.isEmpty else { return "(record)" }
        var out = ""
        for (i, key) in path.enumerated() {
            if let index = key.intValue {
                out += "[\(index)]"
            } else if i == 0 {
                out += key.stringValue
            } else {
                out += "." + key.stringValue
            }
        }
        return out
    }
}

/// Field-by-field tolerant decoding (v1.0.11). Real repos ship
/// wrong-typed values — `size` as a string, `version` as a number,
/// `versionDate` as an ISO8601 string, a URL string `URL` cannot
/// parse — and the old `BruApp.init(from:)` used throwing
/// `decodeIfPresent` for every one of those, so ONE bad nested field
/// failed the WHOLE `BruSource` decode and v1.0.9's per-record
/// tolerance dropped the entire source (probe: `size: "12345678"`,
/// `versionDate: "2024-05-01T12:00:00Z"`, `iconURL: "ht tp://bad"`,
/// one bad URL inside `screenshots`, `price: "2.99"`, `version: 1.0`
/// each fail the old decode). Every helper here returns a sane
/// default instead of throwing: numbers coerce across Int64/Double/
/// numeric String, strings accept numbers, URLs degrade to nil,
/// dates accept ISO8601 / `yyyy-MM-dd` / epoch numbers, and a bad
/// element inside a URL array is skipped while the good ones are kept.
enum BruTolerantDecode {
    // v1.3.2 build 36: cached date formatters. parseDateString
    // used to allocate an ISO8601DateFormatter + DateFormatter
    // (and mutate their formats) on EVERY call — during a
    // 70-source refresh that is one allocation pair per app
    // with a string date, ~14,000 pairs of CPU contention while
    // the boot refresh runs. One immutable instance per format,
    // created once; formatters are thread-safe for parsing as
    // long as nobody mutates them after creation, and nothing
    // here does.
    private static let isoFractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let fixedFormatters: [DateFormatter] = [
        "yyyy", "yyyy-MM-dd", "yyyy-MM-dd HH:mm:ss", "yyyy/MM/dd",
        "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss.SSS",
        "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz",
    ].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = format
        return f
    }

    static func string<Key: CodingKey>(_ c: KeyedDecodingContainer<Key>, _ key: Key) -> String? {
        if let v = try? c.decodeIfPresent(String.self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return String(v) }
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return String(v) }
        if let v = try? c.decodeIfPresent(Bool.self, forKey: key) { return v ? "true" : "false" }
        return nil
    }

    static func int64<Key: CodingKey>(_ c: KeyedDecodingContainer<Key>, _ key: Key) -> Int64? {
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return v }
        // A fractional size (12345.7) cannot decode as Int64 — it
        // throws — so try Double and truncate.
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return int64(fromDouble: v) }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            let t = numericString(s)
            if let v = Int64(t) { return v }
            if let d = Double(t) { return int64(fromDouble: d) }
        }
        return nil
    }

    /// Double -> Int64 WITHOUT trapping. `Int64(Double)` traps
    /// (SIGILL) on out-of-range, NaN and infinite values — host
    /// probe: `Int64(1e30)` kills the process — so a repo record
    /// with `size: 1e30` used to crash the app on load. Finite
    /// out-of-range values clamp to Int64.min/max; NaN/inf yield
    /// nil (there is no meaningful size for them). The clamp-vs-nil
    /// choice is deliberate: a huge-but-finite size is still a
    /// size (the app stays listed); a non-finite one is not.
    static func int64(fromDouble v: Double) -> Int64? {
        if v.isNaN || v.isInfinite { return nil }
        if v >= Double(Int64.max) { return Int64.max }
        if v <= Double(Int64.min) { return Int64.min }
        return Int64(v)
    }

    /// Strip thousands separators, currency symbols/codes and
    /// whitespace from a numeric string so `"$2.99"`, `"2.99 USD"`,
    /// `"1,234,567"` parse. Only leading/trailing non-numeric
    /// characters are stripped — a letter inside the digits still
    /// fails the caller's parse. Anything with no digits left
    /// (e.g. `"free"`) yields "" and the parse fails to nil.
    static func numericString(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
        while let first = t.first, !(first.isNumber || first == "-" || first == "." || first == "+") {
            t.removeFirst()
        }
        while let last = t.last, !(last.isNumber || last == ".") {
            t.removeLast()
        }
        return t
    }

    static func double<Key: CodingKey>(_ c: KeyedDecodingContainer<Key>, _ key: Key) -> Double? {
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return Double(v) }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            return Double(numericString(s))
        }
        return nil
    }

    static func bool<Key: CodingKey>(_ c: KeyedDecodingContainer<Key>, _ key: Key, default defaultValue: Bool) -> Bool {
        if let v = try? c.decodeIfPresent(Bool.self, forKey: key) { return v }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return defaultValue
            }
        }
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return v != 0 }
        return defaultValue
    }

    /// A date from any shape a repo or an older save can hold:
    /// a JSON number (the encoder's seconds-since-2001, or epoch
    /// seconds when the value is large — epoch 1e9 is 2001-09-09,
    /// reference-date seconds for any real date stay below it),
    /// an ISO8601 string, `yyyy-MM-dd`, `yyyy-MM-dd HH:mm:ss`,
    /// `yyyy/MM/dd`, a bare year, an RFC 2822 string, or a numeric
    /// string (same >1e9 epoch / <1e9 reference-date rule as the
    /// number branch). A present-but-unparseable string is logged
    /// and yields nil.
    static func date<Key: CodingKey>(_ c: KeyedDecodingContainer<Key>, _ key: Key) -> Date? {
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) {
            // JSONDecoder's own Date decode treats a number as
            // seconds since 2001-01-01; a value above 1e9 cannot be
            // that (it would be year 2033+) and is epoch seconds.
            if v > 1_000_000_000 { return Date(timeIntervalSince1970: v) }
            return Date(timeIntervalSinceReferenceDate: v)
        }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            if let d = parseDateString(s) { return d }
            BruDecodeDropLog.recordField("\(key.stringValue): unparseable date, kept as nil")
        }
        return nil
    }

    static func parseDateString(_ text: String) -> Date? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        // A bare year ("2024") BEFORE the numeric branch:
        // Double("2024") would otherwise become 2024 seconds after
        // the 1970 epoch (1970-01-01 00:33:44) instead of the year.
        if t.count == 4, t.allSatisfy(\.isNumber) {
            if let d = fixedFormatters[0].date(from: t) { return d }
        }
        // A numeric string uses the same rule as the JSON-number
        // branch in date(): above 1e9 it is epoch seconds, below it
        // is seconds since the 2001 reference date.
        if let value = Double(t) {
            if value > 1_000_000_000 { return Date(timeIntervalSince1970: value) }
            return Date(timeIntervalSinceReferenceDate: value)
        }
        if let d = isoFractionalFormatter.date(from: t) { return d }
        if let d = isoFormatter.date(from: t) { return d }
        for formatter in fixedFormatters.dropFirst() {
            if let d = formatter.date(from: t) { return d }
        }
        return nil
    }

    /// A URL from a string `URL` can parse; an unparseable string
    /// (spaces in the scheme, garbage) degrades to nil and is
    /// logged — it never throws. Absent / null yields nil silently.
    /// Decodes as a String FIRST, not as URL: JSONDecoder's URL
    /// decode calls URL(string:) on the raw value, and
    /// corelibs-Foundation accepts strings Apple Foundation
    /// rejects (host probe: `" "` decodes to a %20 URL on Linux).
    /// Trimming + URL(string:) here makes "" / whitespace-only
    /// nil on BOTH platforms, deterministically.
    static func url<Key: CodingKey>(_ c: KeyedDecodingContainer<Key>, _ key: Key) -> URL? {
        guard let s = try? c.decodeIfPresent(String.self, forKey: key) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if let url = URL(string: t) { return url }
        BruDecodeDropLog.recordField("\(key.stringValue): invalid URL string, kept as nil")
        return nil
    }

    /// URLs, skipping bad elements individually: one bad screenshot
    /// URL used to fail the whole `[URL]` decode (and with it the
    /// app, the source, and — before v1.0.11 — the file). A single
    /// string degrades to a one-element array, as the parser does.
    /// A mixed array (a good URL next to a number) falls through
    /// to an element-by-element walk so the good URLs survive —
    /// the `[String]` fast path above rejects the whole array
    /// when any element is not a string.
    static func urlArray<Key: CodingKey>(_ c: KeyedDecodingContainer<Key>, _ key: Key) -> [URL] {
        // String-first, like url(_:): JSONDecoder's URL decode calls
        // URL(string:) on the raw value, and corelibs-Foundation
        // accepts strings Apple Foundation rejects (host probe:
        // " " decodes to a %20 URL on Linux). Decoding strings and
        // trimming here keeps the rule identical on both platforms.
        if let strings = try? c.decodeIfPresent([String].self, forKey: key) {
            var out: [URL] = []
            for (i, s) in strings.enumerated() {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty, let url = URL(string: t) { out.append(url) }
                else { BruDecodeDropLog.recordField("\(key.stringValue)[\(i)]: invalid URL, skipped") }
            }
            return out
        }
        if let single = try? c.decodeIfPresent(String.self, forKey: key) {
            let t = single.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, let url = URL(string: t) { return [url] }
        }
        guard var container = try? c.nestedUnkeyedContainer(forKey: key) else { return [] }
        var out: [URL] = []
        var index = 0
        while !container.isAtEnd {
            if let s = try? container.decode(String.self) {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty, let url = URL(string: t) { out.append(url) }
                else { BruDecodeDropLog.recordField("\(key.stringValue)[\(index)]: invalid URL, skipped") }
            } else if (try? container.decode(BruIgnoredJSONValue.self)) == nil {
                break
            } else {
                BruDecodeDropLog.recordField("\(key.stringValue)[\(index)]: not a URL string, skipped")
            }
            index += 1
        }
        return out
    }

    static func stringArray<Key: CodingKey>(_ c: KeyedDecodingContainer<Key>, _ key: Key) -> [String] {
        if let v = try? c.decodeIfPresent([String].self, forKey: key) { return v }
        if let single = try? c.decodeIfPresent(String.self, forKey: key) { return [single] }
        // Mixed array: walk element by element, coercing numbers /
        // bools to strings the way string(_:) does, skipping the
        // rest (null, objects) instead of dropping the whole field.
        guard var container = try? c.nestedUnkeyedContainer(forKey: key) else { return [] }
        var out: [String] = []
        while !container.isAtEnd {
            if let s = try? container.decode(String.self) { out.append(s) }
            else if let v = try? container.decode(Int64.self) { out.append(String(v)) }
            else if let v = try? container.decode(Double.self) { out.append(String(v)) }
            else if let v = try? container.decode(Bool.self) { out.append(v ? "true" : "false") }
            else if (try? container.decode(BruIgnoredJSONValue.self)) == nil { break }
        }
        return out
    }
}

/// A value whose only job is to CONSUME one arbitrary JSON value so
/// a lossy unkeyed-container walk can advance past a bad element.
/// The try-in-order shape is the standard AnyCodable pattern: each
/// decode attempt re-reads the stored value until one succeeds.
fileprivate struct BruIgnoredJSONValue: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { return }
        if (try? c.decode(Bool.self)) != nil { return }
        if (try? c.decode(Int64.self)) != nil { return }
        if (try? c.decode(Double.self)) != nil { return }
        if (try? c.decode(String.self)) != nil { return }
        if (try? c.decode([BruIgnoredJSONValue].self)) != nil { return }
        if (try? c.decode([String: BruIgnoredJSONValue].self)) != nil { return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "unskippable value")
    }
}

/// Same rule as `BruSigningOptions` (v1.0.4): this init lives in
/// an EXTENSION, not in the struct body, so the memberwise init
/// above is not suppressed. Every field decodes with
/// decodeIfPresent + its default, so `sources.json` saved by an
/// older version (no payment keys at all) keeps loading, and an
/// unknown `paymentType` string degrades to nil instead of
/// failing the whole sources load.
extension BruApp {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bundleID = BruTolerantDecode.string(c, .bundleID) ?? ""
        let version = BruTolerantDecode.string(c, .version) ?? ""
        id = BruTolerantDecode.string(c, .id) ?? "\(bundleID)@\(version)"
        name = BruTolerantDecode.string(c, .name) ?? (bundleID.isEmpty ? "Unknown App" : bundleID)
        self.bundleID = bundleID
        developerName = BruTolerantDecode.string(c, .developerName) ?? ""
        self.version = version
        versionDate = BruTolerantDecode.date(c, .versionDate)
        versionDescription = BruTolerantDecode.string(c, .versionDescription) ?? ""
        // v1.1.1: tolerant like every other string field — a
        // missing key, null, or a number all degrade to "" /
        // the number's text, never a throw (v1.0.11 saves have
        // no `description` key at all).
        description = BruTolerantDecode.string(c, .description) ?? ""
        downloadURL = BruTolerantDecode.url(c, .downloadURL)
        iconURL = BruTolerantDecode.url(c, .iconURL)
        screenshots = BruTolerantDecode.urlArray(c, .screenshots)
        subtitle = BruTolerantDecode.string(c, .subtitle) ?? ""
        category = BruTolerantDecode.string(c, .category) ?? ""
        size = BruTolerantDecode.int64(c, .size)
        minimumOSVersion = BruTolerantDecode.string(c, .minimumOSVersion) ?? ""
        sourceID = BruTolerantDecode.string(c, .sourceID) ?? ""
        sourceName = BruTolerantDecode.string(c, .sourceName) ?? ""
        price = BruTolerantDecode.double(c, .price)
        currency = BruTolerantDecode.string(c, .currency)
        paymentType = (try? c.decodeIfPresent(BruPaymentType.self, forKey: .paymentType)).flatMap { $0 }
        paymentURL = BruTolerantDecode.url(c, .paymentURL)
        patreonURL = BruTolerantDecode.url(c, .patreonURL)
        patreonTiers = BruTolerantDecode.stringArray(c, .patreonTiers)
        paymentVerificationURL = BruTolerantDecode.url(c, .paymentVerificationURL)
    }
}

/// Tweak package kinds BrewStore understands.
enum BruTweakType: String, Codable, CaseIterable {
    case dylib = "dylib"
    case deb = "deb"
    case appex = "appex"
    case framework = "framework"
    case bundle = "bundle"
    case zip = "zip"
    case unknown = "unknown"

    init?(rawValue: String) {
        switch rawValue.lowercased() {
        case "dylib": self = .dylib
        case "deb": self = .deb
        case "appex": self = .appex
        case "framework": self = .framework
        case "bundle": self = .bundle
        case "zip": self = .zip
        default: self = .unknown
        }
    }

    static var allCases: [BruTweakType] {
        var out: [BruTweakType] = []
        out.append(.dylib); out.append(.deb); out.append(.appex)
        out.append(.framework); out.append(.bundle); out.append(.zip)
        out.append(.unknown)
        return out
    }

    /// Type from a file extension / file name.
    static func fromFileName(_ name: String) -> BruTweakType {
        let lower = name.lowercased()
        if lower.hasSuffix(".dylib") { return .dylib }
        if lower.hasSuffix(".deb") { return .deb }
        if lower.hasSuffix(".appex") { return .appex }
        if lower.hasSuffix(".framework") { return .framework }
        if lower.hasSuffix(".bundle") { return .bundle }
        if lower.hasSuffix(".zip") { return .zip }
        return .unknown
    }

    var badge: String {
        switch self {
        case .dylib: return "DYLIB"
        case .deb: return "DEB"
        case .appex: return "APPEX"
        case .framework: return "FRAMEWORK"
        case .bundle: return "BUNDLE"
        case .zip: return "ZIP"
        case .unknown: return "TWEAK"
        }
    }
}

/// One tweak, either from a repo or added by the user.
/// Tweaks NEVER inject system-wide: they are only injected into apps
/// the user picks in the Apps tab Edit sheet.
struct BruTweak: Codable, Identifiable, Equatable, Hashable {
    var id: String // UUID string
    var name: String
    var bundleID: String
    var version: String
    var downloadURL: URL?
    var iconURL: URL?
    var description: String
    var tweakType: BruTweakType
    var category: String
    var sourceID: String
    var sourceName: String
    /// Relative file name under Documents/BrewStore/Tweaks/<id>/, when downloaded/imported.
    var localFileName: String?
    var size: Int64?
    var isEnabled: Bool

    var localURL: URL? {
        guard let f = localFileName else { return nil }
        return BruPaths.tweaksURL.appendingPathComponent(id, isDirectory: true).appendingPathComponent(f)
    }
    var isLocal: Bool { localFileName != nil }
}

// MARK: - BruTweak tolerant decoding (v1.0.11)

/// BruTweak had NO custom init — the synthesized decoder required
/// every non-optional key, so a tweak missing `isEnabled` or
/// `version`, or carrying a wrong-typed `size` / unparseable
/// `downloadURL`, failed the WHOLE `BruSource` decode (probe:
/// all three fail the old decode, and with it the source, and —
/// before v1.0.11 — the file). Same extension rule as BruApp, so
/// the memberwise init is preserved. Every field is tolerant now;
/// a tweak only ever drops when it is not an object at all, and
/// that drop is per-element in `BruSource.init(from:)`.
extension BruTweak {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bundleID = BruTolerantDecode.string(c, .bundleID) ?? ""
        let decodedName = BruTolerantDecode.string(c, .name)
        id = BruTolerantDecode.string(c, .id) ?? UUID().uuidString
        name = decodedName ?? (bundleID.isEmpty ? "Unknown Tweak" : bundleID)
        self.bundleID = bundleID
        version = BruTolerantDecode.string(c, .version) ?? ""
        downloadURL = BruTolerantDecode.url(c, .downloadURL)
        iconURL = BruTolerantDecode.url(c, .iconURL)
        description = BruTolerantDecode.string(c, .description) ?? ""
        tweakType = (try? c.decodeIfPresent(BruTweakType.self, forKey: .tweakType)).flatMap { $0 } ?? .unknown
        category = BruTolerantDecode.string(c, .category) ?? ""
        sourceID = BruTolerantDecode.string(c, .sourceID) ?? ""
        sourceName = BruTolerantDecode.string(c, .sourceName) ?? ""
        localFileName = BruTolerantDecode.string(c, .localFileName)
        size = BruTolerantDecode.int64(c, .size)
        isEnabled = BruTolerantDecode.bool(c, .isEnabled, default: true)
    }
}

/// One repo source.
struct BruSource: Codable, Identifiable, Equatable {
    var id: String // UUID string
    var name: String
    var identifier: String
    var urlString: String // repo JSON URL, or APT base URL
    var iconURL: URL?
    var subtitle: String
    var format: BruSourceFormat
    var isEnabled: Bool
    var apps: [BruApp]
    var tweaks: [BruTweak]
    var lastRefresh: Date?
    var errorMessage: String?

    var url: URL? { URL(string: urlString) }
    /// True when the repo is fetched over unencrypted HTTP (v1.0.5:
    /// ATS allows it, but the UI must warn and label it).
    var isHTTP: Bool { url?.scheme?.lowercased() == "http" }
    var appCount: Int { apps.count }
    var tweakCount: Int { tweaks.count }
}

// MARK: - BruSource tolerant decoding (v1.0.11)

/// BruSource had NO custom init — the synthesized decoder required
/// `isEnabled`, `apps`, `tweaks`, and every other key, and decoded
/// `apps` / `tweaks` as all-or-nothing arrays, so one bad nested
/// app or tweak failed the whole source (probe: an app with
/// `size` as a string, an ISO `versionDate`, a bad `iconURL`, one
/// bad `screenshots` entry, or a `price` as a string each drop the
/// entire source). Now: top-level fields are tolerant (missing
/// `isEnabled` defaults true, missing `apps`/`tweaks` default
/// empty, an ISO `lastRefresh` parses), and `apps` / `tweaks` are
/// decoded per element — a bad element is skipped individually,
/// the source survives with the good elements kept, and the drop
/// (with its DecodingError key path) is recorded in
/// `BruDecodeDropLog` for the store's retained load state. Same
/// extension rule as BruApp, so the memberwise init is preserved.
extension BruSource {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = BruTolerantDecode.string(c, .id) ?? UUID().uuidString
        let decodedName = BruTolerantDecode.string(c, .name)
        urlString = BruTolerantDecode.string(c, .urlString) ?? ""
        name = decodedName ?? (urlString.isEmpty ? "Unknown Source" : urlString)
        identifier = BruTolerantDecode.string(c, .identifier) ?? id
        iconURL = BruTolerantDecode.url(c, .iconURL)
        subtitle = BruTolerantDecode.string(c, .subtitle) ?? ""
        format = (try? c.decodeIfPresent(BruSourceFormat.self, forKey: .format)).flatMap { $0 } ?? .unknown
        isEnabled = BruTolerantDecode.bool(c, .isEnabled, default: true)
        apps = Self.decodeElements(from: c, key: .apps, label: "app")
        tweaks = Self.decodeElements(from: c, key: .tweaks, label: "tweak")
        lastRefresh = BruTolerantDecode.date(c, .lastRefresh)
        errorMessage = BruTolerantDecode.string(c, .errorMessage)
    }

    /// Decode an array of elements, skipping bad ones individually.
    /// Fast path first (the common clean case); on failure, walk
    /// the unkeyed container element by element — a failed element
    /// is consumed by `BruIgnoredJSONValue` so the next good one
    /// is still read (verified on host: a string element and a
    /// missing-field element are skipped while the good elements
    /// around them are kept, in order). A non-array value yields [].
    /// A single object where an array was expected (`"apps": {...}`)
    /// is wrapped as a one-element array, the same spirit as the
    /// single-string handling in urlArray/stringArray.
    private static func decodeElements<T: Decodable>(from c: KeyedDecodingContainer<CodingKeys>,
                                                     key: CodingKeys, label: String) -> [T] {
        if let elements = try? c.decodeIfPresent([T].self, forKey: key) {
            return elements
        }
        if let single = try? c.decodeIfPresent(T.self, forKey: key) {
            return [single]
        }
        guard var container = try? c.nestedUnkeyedContainer(forKey: key) else { return [] }
        var out: [T] = []
        var index = 0
        while !container.isAtEnd {
            do {
                out.append(try container.decode(T.self))
            } catch {
                BruDecodeDropLog.recordNested("\(label)[\(index)]: \(BruDecodeDropLog.describe(error))")
                // Advance past the bad element; if even that fails,
                // stop rather than spin on the same element.
                if (try? container.decode(BruIgnoredJSONValue.self)) == nil { break }
            }
            index += 1
        }
        return out
    }
}

// MARK: - Library (imported IPAs)

/// One IPA in the Apps tab library.
struct BruLibraryApp: Codable, Identifiable, Equatable {
    var id: String // UUID string
    var name: String
    var bundleID: String
    var version: String
    /// File name under Documents/BrewStore/Apps/ (unsigned) or Signed/.
    var fileName: String
    var isSigned: Bool
    var expiryDate: Date?
    var iconFileName: String?
    var dateAdded: Date
    var sourceName: String
    /// Tweaks chosen in the Edit sheet, by BruTweak id.
    var selectedTweakIDs: [String]
    /// Per-app signing options (nil = use Settings defaults).
    var signingOptions: BruSigningOptions?

    var fileURL: URL {
        (isSigned ? BruPaths.signedURL : BruPaths.appsURL).appendingPathComponent(fileName)
    }

    /// Where this app's icon PNG lives on disk, if one was saved.
    /// v1.0.2: extracted icons live in Cache/Icons/; custom icons
    /// picked in the Edit sheet still live in Apps/ (legacy path).
    /// A cheap stat only — no file data is read here.
    var iconFileURL: URL? {
        guard let name = iconFileName, !name.isEmpty else { return nil }
        let cached = BruPaths.iconsURL.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: cached.path) { return cached }
        let legacy = BruPaths.appsURL.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: legacy.path) { return legacy }
        return nil
    }
}

// MARK: - BruLibraryApp tolerant decoding (v1.0.11)

/// BruLibraryApp had NO custom init — the synthesized decoder
/// required every non-optional key, so a record missing
/// `selectedTweakIDs`, or carrying an ISO-string `dateAdded` /
/// `expiryDate`, failed the whole library record (probe: all
/// fail the old decode). Same extension rule as BruApp, so the
/// memberwise init is preserved. Missing `dateAdded` defaults to
/// the epoch (deterministic, never now — a missing date must not
/// look like a fresh import).
extension BruLibraryApp {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bundleID = BruTolerantDecode.string(c, .bundleID) ?? ""
        let decodedName = BruTolerantDecode.string(c, .name)
        id = BruTolerantDecode.string(c, .id) ?? UUID().uuidString
        name = decodedName ?? (bundleID.isEmpty ? "Unknown App" : bundleID)
        self.bundleID = bundleID
        version = BruTolerantDecode.string(c, .version) ?? ""
        fileName = BruTolerantDecode.string(c, .fileName) ?? ""
        isSigned = BruTolerantDecode.bool(c, .isSigned, default: false)
        expiryDate = BruTolerantDecode.date(c, .expiryDate)
        iconFileName = BruTolerantDecode.string(c, .iconFileName)
        dateAdded = BruTolerantDecode.date(c, .dateAdded) ?? Date(timeIntervalSince1970: 0)
        sourceName = BruTolerantDecode.string(c, .sourceName) ?? ""
        selectedTweakIDs = BruTolerantDecode.stringArray(c, .selectedTweakIDs)
        signingOptions = (try? c.decodeIfPresent(BruSigningOptions.self, forKey: .signingOptions)).flatMap { $0 }
    }
}

// MARK: - Library reconcile (pure merge, host-testable)

/// Pure merge for `BruLibraryStore.reconcile`: folds the certificate
/// store's signed apps plus orphan Signed/*.ipa records into the
/// library, dedupes by fileName (then bundleID for the signed
/// replacement), and drops records whose file is gone from disk.
/// No I/O here — callers pass in what the background scan found.
/// New signed/orphan records go to the front (most recent first).
///
/// `protectedFileNames` (v1.0.9): records added AFTER the scan
/// started — the import/Get path appends them while a reconcile
/// scan is still running, so the stale scan does not list their
/// files. A protected record is NEVER dropped by this merge, even
/// when its file is missing from `presentFileNames`: the caller
/// re-verified (or just placed) the file. Without this, reconcile
/// published a merge built from a stale snapshot and clobbered a
/// just-imported record, and the app only reappeared after a
/// restart (the next reconcile re-added it as an orphan).
enum BruLibraryReconcile {
    static func merge(existing: [BruLibraryApp], signed: [BruSignedApp],
                     orphans: [BruLibraryApp],
                     presentFileNames: Set<String>,
                     protectedFileNames: Set<String> = []) -> [BruLibraryApp] {
        var out: [BruLibraryApp] = []
        var seenFileNames = Set<String>()
        // 1. Keep records whose file still exists — plus protected
        // records (added since the scan started), whose file the
        // stale scan could not have seen.
        for app in existing where presentFileNames.contains(app.fileName)
            || protectedFileNames.contains(app.fileName) {
            out.append(app)
            seenFileNames.insert(app.fileName)
        }
        // 2. Signed apps: refresh a matching signed record, flip an
        // unsigned same-bundle record to signed, or insert new.
        for s in signed {
            if let idx = out.firstIndex(where: { $0.fileName == s.signedFileName && $0.isSigned }) {
                var app = out[idx]
                app.name = s.displayName
                app.bundleID = s.bundleID
                app.version = s.version
                app.expiryDate = s.profileExpirationDate
                out[idx] = app
                continue
            }
            if !s.bundleID.isEmpty,
               let idx = out.firstIndex(where: { $0.bundleID == s.bundleID && !$0.isSigned }) {
                var app = out[idx]
                app.name = s.displayName
                app.version = s.version
                app.fileName = s.signedFileName
                app.isSigned = true
                app.expiryDate = s.profileExpirationDate
                out[idx] = app
                seenFileNames.insert(s.signedFileName)
                continue
            }
            guard presentFileNames.contains(s.signedFileName),
                  !seenFileNames.contains(s.signedFileName) else { continue }
            out.insert(BruLibraryApp(
                id: UUID().uuidString,
                name: s.displayName,
                bundleID: s.bundleID,
                version: s.version,
                fileName: s.signedFileName,
                isSigned: true,
                expiryDate: s.profileExpirationDate,
                iconFileName: nil,
                dateAdded: s.signedDate,
                sourceName: "Signed",
                selectedTweakIDs: [],
                signingOptions: nil
            ), at: 0)
            seenFileNames.insert(s.signedFileName)
        }
        // 3. Orphan Signed/*.ipa files with no signed-apps record.
        for orphan in orphans {
            guard presentFileNames.contains(orphan.fileName),
                  !seenFileNames.contains(orphan.fileName) else { continue }
            out.insert(orphan, at: 0)
            seenFileNames.insert(orphan.fileName)
        }
        return out
    }
}

// MARK: - Signing options (all Feather options, renamed BrewStore)

enum BruAppAppearance: String, Codable, CaseIterable {
    case `default` = "Default"
    case light = "Light"
    case dark = "Dark"
    init?(rawValue: String) {
        switch rawValue {
        case "Default": self = .default
        case "Light": self = .light
        case "Dark": self = .dark
        default: return nil
        }
    }
    static var allCases: [BruAppAppearance] {
        var o: [BruAppAppearance] = []; o.append(.default); o.append(.light); o.append(.dark); return o
    }
}

enum BruMinimumOS: String, Codable, CaseIterable {
    case `default` = "Default"
    case ios16 = "16"
    case ios15 = "15"
    case ios14 = "14"
    case ios13 = "13"
    case ios12 = "12"
    init?(rawValue: String) {
        switch rawValue {
        case "Default": self = .default
        case "16": self = .ios16
        case "15": self = .ios15
        case "14": self = .ios14
        case "13": self = .ios13
        case "12": self = .ios12
        default: return nil
        }
    }
    static var allCases: [BruMinimumOS] {
        var o: [BruMinimumOS] = []
        o.append(.default); o.append(.ios16); o.append(.ios15); o.append(.ios14); o.append(.ios13); o.append(.ios12)
        return o
    }
}

enum BruSigningOption: String, Codable, CaseIterable {
    case `default` = "Default"
    case modifyOnly = "Modify only"
    init?(rawValue: String) {
        switch rawValue {
        case "Default": self = .default
        case "Modify only": self = .modifyOnly
        default: return nil
        }
    }
    static var allCases: [BruSigningOption] {
        var o: [BruSigningOption] = []; o.append(.default); o.append(.modifyOnly); return o
    }
}

enum BruPPQProtection: String, Codable, CaseIterable {
    case disabled = "Disabled"
    case feather = "Feather"
    case bruStore = "BrewStore"
    init?(rawValue: String) {
        switch rawValue {
        case "Disabled": self = .disabled
        case "Feather": self = .feather
        case "BrewStore": self = .bruStore
        default: return nil
        }
    }
    static var allCases: [BruPPQProtection] {
        var o: [BruPPQProtection] = []
        o.append(.disabled); o.append(.feather); o.append(.bruStore); return o
    }
}

enum BruInjectPath: String, Codable, CaseIterable {
    case executablePath = "@executable_path"
    case rpath = "@rpath"
    init?(rawValue: String) {
        switch rawValue {
        case "@executable_path": self = .executablePath
        case "@rpath": self = .rpath
        default: return nil
        }
    }
    static var allCases: [BruInjectPath] {
        var o: [BruInjectPath] = []; o.append(.executablePath); o.append(.rpath); return o
    }
}

enum BruInjectFolder: String, Codable, CaseIterable {
    case root = "/"
    case frameworks = "/Frameworks/"
    init?(rawValue: String) {
        switch rawValue {
        case "/": self = .root
        case "/Frameworks/": self = .frameworks
        default: return nil
        }
    }
    static var allCases: [BruInjectFolder] {
        var o: [BruInjectFolder] = []; o.append(.root); o.append(.frameworks); return o
    }
}

/// All Feather signing options, as one Codable value object.
/// Field names mirror Feather's OptionsManager so the mapping in the
/// signing worker is 1:1; defaults match Feather's.
struct BruSigningOptions: Codable, Equatable {
    var appName: String
    var appVersion: String
    var appIdentifier: String
    var appEntitlementsFile: String
    var appAppearance: BruAppAppearance
    var minimumAppRequirement: BruMinimumOS
    var signingOption: BruSigningOption
    var injectPath: BruInjectPath
    var injectFolder: BruInjectFolder
    var ppqString: String
    var ppqProtection: BruPPQProtection
    var identifiers: [String: String]
    var displayNames: [String: String]
    var injectionFiles: [String]
    var disInjectionFiles: [String]
    var removeFiles: [String]
    var fileSharing: Bool
    var itunesFileSharing: Bool
    var proMotion: Bool
    var gameMode: Bool
    var ipadFullscreen: Bool
    var removeURLScheme: Bool
    var removeProvisioning: Bool
    var changeLanguageFilesForCustomDisplayName: Bool
    var injectIntoExtensions: Bool
    var keychainIsolation: Bool
    var fixFilePicker: Bool
    var blockSandboxEscape: Bool
    var removeAppGroups: Bool
    /// Tweaks chosen for this sign, as file paths (resolved at sign time).
    var tweakInjections: [String]
    var infoPlistOverrides: [String: String]
    var infoPlistRemovals: [String]
    var supportLiquidGlass: Bool
    var disableLiquidGlass: Bool
    var supportIPhoneDuo: Bool
    var replaceSubstrateWithEllekit: Bool
    var post_installAppAfterSigned: Bool
    var post_deleteAppAfterSigned: Bool
    /// JIT-ready (v1.0.4): force `get-task-allow = true` into the
    /// entitlements blob at sign time, so the signed app can be
    /// debugged — the gate for Enable JIT. Default OFF: a
    /// distribution profile without get-task-allow may make iOS
    /// refuse the install if it is forced (unproven on device),
    /// so this is opt-in per app (Settings default below).
    var jitReady: Bool = false

    static var `default`: BruSigningOptions {
        BruSigningOptions(
            appName: "", appVersion: "", appIdentifier: "",
            appEntitlementsFile: "", appAppearance: .default,
            minimumAppRequirement: .default, signingOption: .default,
            injectPath: .executablePath,
            injectFolder: .root, ppqString: "AN0X1",
            ppqProtection: .disabled,
            identifiers: [:], displayNames: [:],
            injectionFiles: [], disInjectionFiles: [], removeFiles: [],
            fileSharing: false, itunesFileSharing: false,
            proMotion: false, gameMode: false, ipadFullscreen: false,
            removeURLScheme: false, removeProvisioning: true,
            changeLanguageFilesForCustomDisplayName: false,
            injectIntoExtensions: false, keychainIsolation: false,
            fixFilePicker: false, blockSandboxEscape: false,
            removeAppGroups: false, tweakInjections: [],
            infoPlistOverrides: [:], infoPlistRemovals: [],
            supportLiquidGlass: false, disableLiquidGlass: false,
            supportIPhoneDuo: false, replaceSubstrateWithEllekit: false,
            post_installAppAfterSigned: true, post_deleteAppAfterSigned: false,
            jitReady: false)
    }
}

// MARK: - BruSigningOptions tolerant decoding

/// An init in an extension does NOT suppress the synthesized
/// memberwise init (which `BruSigningOptions.default` and the
/// edit views call). Declaring init(from:) inside the struct
/// body DID suppress it and broke the build (caught by host
/// tests in v1.0.4).
extension BruSigningOptions {
    /// Tolerant decoding (v1.0.4): the synthesized decoder THROWS
    /// on a missing key even for a defaulted property (verified
    /// with a host swiftc test — old JSON without `jitReady`
    /// fails with keyNotFound). Every field decodes with
    /// decodeIfPresent + its `.default` value, so options saved
    /// by older versions — and any future field added later —
    /// keep loading instead of wiping the library/settings.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appName = try c.decodeIfPresent(String.self, forKey: .appName) ?? ""
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? ""
        appIdentifier = try c.decodeIfPresent(String.self, forKey: .appIdentifier) ?? ""
        appEntitlementsFile = try c.decodeIfPresent(String.self, forKey: .appEntitlementsFile) ?? ""
        appAppearance = try c.decodeIfPresent(BruAppAppearance.self, forKey: .appAppearance) ?? .default
        minimumAppRequirement = try c.decodeIfPresent(BruMinimumOS.self, forKey: .minimumAppRequirement) ?? .default
        signingOption = try c.decodeIfPresent(BruSigningOption.self, forKey: .signingOption) ?? .default
        // v1.1.8: the `signingEngine` field is GONE with the Swift
        // signer (Zsign is the only engine now, there is nothing to
        // pick). It is deliberately NOT decoded here: JSONDecoder
        // ignores the unknown key, so settings / per-app options
        // saved by older versions with `"signingEngine":
        // "Built-in Swift"` (or "Zsign") still decode — every other
        // field intact, nothing wiped. See the v1.1.8 host test.
        injectPath = try c.decodeIfPresent(BruInjectPath.self, forKey: .injectPath) ?? .executablePath
        injectFolder = try c.decodeIfPresent(BruInjectFolder.self, forKey: .injectFolder) ?? .root
        ppqString = try c.decodeIfPresent(String.self, forKey: .ppqString) ?? "AN0X1"
        ppqProtection = try c.decodeIfPresent(BruPPQProtection.self, forKey: .ppqProtection) ?? .disabled
        identifiers = try c.decodeIfPresent([String: String].self, forKey: .identifiers) ?? [:]
        displayNames = try c.decodeIfPresent([String: String].self, forKey: .displayNames) ?? [:]
        injectionFiles = try c.decodeIfPresent([String].self, forKey: .injectionFiles) ?? []
        disInjectionFiles = try c.decodeIfPresent([String].self, forKey: .disInjectionFiles) ?? []
        removeFiles = try c.decodeIfPresent([String].self, forKey: .removeFiles) ?? []
        fileSharing = try c.decodeIfPresent(Bool.self, forKey: .fileSharing) ?? false
        itunesFileSharing = try c.decodeIfPresent(Bool.self, forKey: .itunesFileSharing) ?? false
        proMotion = try c.decodeIfPresent(Bool.self, forKey: .proMotion) ?? false
        gameMode = try c.decodeIfPresent(Bool.self, forKey: .gameMode) ?? false
        ipadFullscreen = try c.decodeIfPresent(Bool.self, forKey: .ipadFullscreen) ?? false
        removeURLScheme = try c.decodeIfPresent(Bool.self, forKey: .removeURLScheme) ?? false
        removeProvisioning = try c.decodeIfPresent(Bool.self, forKey: .removeProvisioning) ?? true
        changeLanguageFilesForCustomDisplayName = try c.decodeIfPresent(Bool.self, forKey: .changeLanguageFilesForCustomDisplayName) ?? false
        injectIntoExtensions = try c.decodeIfPresent(Bool.self, forKey: .injectIntoExtensions) ?? false
        keychainIsolation = try c.decodeIfPresent(Bool.self, forKey: .keychainIsolation) ?? false
        fixFilePicker = try c.decodeIfPresent(Bool.self, forKey: .fixFilePicker) ?? false
        blockSandboxEscape = try c.decodeIfPresent(Bool.self, forKey: .blockSandboxEscape) ?? false
        removeAppGroups = try c.decodeIfPresent(Bool.self, forKey: .removeAppGroups) ?? false
        tweakInjections = try c.decodeIfPresent([String].self, forKey: .tweakInjections) ?? []
        infoPlistOverrides = try c.decodeIfPresent([String: String].self, forKey: .infoPlistOverrides) ?? [:]
        infoPlistRemovals = try c.decodeIfPresent([String].self, forKey: .infoPlistRemovals) ?? []
        supportLiquidGlass = try c.decodeIfPresent(Bool.self, forKey: .supportLiquidGlass) ?? false
        disableLiquidGlass = try c.decodeIfPresent(Bool.self, forKey: .disableLiquidGlass) ?? false
        supportIPhoneDuo = try c.decodeIfPresent(Bool.self, forKey: .supportIPhoneDuo) ?? false
        replaceSubstrateWithEllekit = try c.decodeIfPresent(Bool.self, forKey: .replaceSubstrateWithEllekit) ?? false
        post_installAppAfterSigned = try c.decodeIfPresent(Bool.self, forKey: .post_installAppAfterSigned) ?? true
        post_deleteAppAfterSigned = try c.decodeIfPresent(Bool.self, forKey: .post_deleteAppAfterSigned) ?? false
        jitReady = try c.decodeIfPresent(Bool.self, forKey: .jitReady) ?? false
    }
}

/// One saved signing preset (named BruSigningOptions).
struct BruSigningPreset: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var options: BruSigningOptions
}

// MARK: - App settings

enum BruAppearanceMode: String, Codable, CaseIterable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"
    init?(rawValue: String) {
        switch rawValue {
        case "System": self = .system
        case "Light": self = .light
        case "Dark": self = .dark
        default: return nil
        }
    }
    static var allCases: [BruAppearanceMode] {
        var o: [BruAppearanceMode] = []; o.append(.system); o.append(.light); o.append(.dark); return o
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Settings-tab preferences, persisted in UserDefaults.
struct BrewStoreSettings: Codable, Equatable {
    var signImmediatelyAfterImport: Bool = false
    var installAfterSigning: Bool = true
    var deleteUnsignedAfterSigning: Bool = false
    var keepSignedBackup: Bool = true
    var autoRefreshSourcesOnLaunch: Bool = true
    var showBetaApps: Bool = false
    var appearance: BruAppearanceMode = .system
    var defaultSigningOptions: BruSigningOptions = .default
}

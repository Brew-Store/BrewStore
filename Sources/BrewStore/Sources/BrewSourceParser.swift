// BruSourceParser.swift
//
// BrewStore v1.0.0 — tolerant repo-source JSON parser.
// Written for BrewStore. Pure functions, Foundation only, no UIKit:
// this file must compile under plain swiftc on Linux so host tests
// can run it. Never add SwiftUI / Combine / WebKit / torrent code here.
//
// Supported families (detection order):
//   BrewStore native  -> root has "bruStoreVersion"
//   Scarlet          -> root has "META" + "Tweaked"
//   AltStore/Feather/ESign/MapleSign/KravaSign -> root has "apps" array
//   ESign family     -> root IS an array of apps
//   anything else    -> .unknown (never crashes, never throws)

import Foundation

enum BruSourceParser {

    // MARK: - Entry point

    /// De-duplicate apps by row identity (`BruApp.id` =
    /// `bundleID@version`): the first occurrence wins, order is
    /// preserved. A source document that lists the same app twice
    /// (common in large repos) would otherwise hand the views
    /// two rows with one id — SwiftUI List / LazyVStack drop
    /// duplicate-id rows, so apps vanish and only reappear when
    /// scrolling re-materialises the cells (v1.3.1 build 28).
    /// Applied once in `parse()`, so every consumer (source
    /// detail, Today via allApps) sees unique ids; duplicates
    /// across DIFFERENT sources are deduped in
    /// `BruSourceStore.allApps` the same way. Tweaks need no
    /// equivalent: `BruTweak.id` is a fresh UUID per entry.
    static func dedupedApps(_ apps: [BruApp]) -> [BruApp] {
        var seen = Set<String>()
        var out: [BruApp] = []
        out.reserveCapacity(apps.count)
        for app in apps where seen.insert(app.id).inserted {
            out.append(app)
        }
        return out
    }

    /// Parse one fetched source document into normalised apps/tweaks.
    /// Never throws: unparseable input yields `.unknown` with empty lists.
    static func parse(data: Data, sourceURL: URL?, sourceID: String, sourceName: String)
        -> (format: BruSourceFormat, name: String, identifier: String,
            iconURL: URL?, apps: [BruApp], tweaks: [BruTweak])
    {
        let format = detectFormat(data: data, sourceURL: sourceURL, sourceNameHint: sourceName)
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return (format, sourceName, sourceID, nil, [], [])
        }

        let result: (format: BruSourceFormat, name: String, identifier: String,
                     iconURL: URL?, apps: [BruApp], tweaks: [BruTweak])
        // BrewStore native.
        if let root = json as? [String: Any], root["bruStoreVersion"] != nil {
            result = parseBrewStore(root: root, sourceURL: sourceURL,
                                    sourceID: sourceID, sourceName: sourceName)
        } else if let root = json as? [String: Any],
                  root["META"] is [String: Any], root["Tweaked"] is [[String: Any]] {
            // Scarlet.
            result = parseScarlet(root: root, sourceURL: sourceURL,
                                  sourceID: sourceID, sourceName: sourceName)
        } else if let root = json as? [String: Any], let rawApps = root["apps"] as? [[String: Any]] {
            // AltStore / Feather / ESign / MapleSign / KravaSign object form.
            result = parseAltStoreFamily(root: root, rawApps: rawApps, format: format,
                                         sourceURL: sourceURL, sourceID: sourceID,
                                         sourceName: sourceName)
        } else if let rawApps = json as? [[String: Any]] {
            // ESign family top-level array form.
            var apps: [BruApp] = []
            for raw in rawApps {
                apps.append(buildApp(dict: raw, sourceURL: sourceURL,
                                     sourceID: sourceID, sourceName: sourceName))
            }
            result = (format, sourceName, sourceID, nil, apps, [])
        } else {
            result = (format, sourceName, sourceID, nil, [], [])
        }
        // v1.3.1 build 28: one row id per app (see dedupedApps).
        return (result.format, result.name, result.identifier, result.iconURL,
                dedupedApps(result.apps), result.tweaks)
    }

    /// JSON sniffing only, no network. Labels the AltStore-family format
    /// from hints in the source URL and the document's own name/identifier.
    static func detectFormat(data: Data, sourceURL: URL?) -> BruSourceFormat {
        detectFormat(data: data, sourceURL: sourceURL, sourceNameHint: nil)
    }

    // MARK: - Detection

    private static func detectFormat(data: Data, sourceURL: URL?,
                                     sourceNameHint: String?) -> BruSourceFormat {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return .unknown
        }
        if let root = json as? [String: Any] {
            if root["bruStoreVersion"] != nil { return .bruStore }
            if root["META"] is [String: Any], root["Tweaked"] != nil { return .scarlet }
            if root["apps"] is [[String: Any]] {
                return altStoreFamilyFormat(root: root, sourceURL: sourceURL,
                                            sourceNameHint: sourceNameHint)
            }
            return .unknown
        }
        if json is [[String: Any]] { return .esign }
        return .unknown
    }

    /// Hint text pooled from the URL, the document name/identifier and the
    /// caller's source name. Checked in priority order: maple, krava,
    /// feather, esign — otherwise the family defaults to AltStore.
    private static func altStoreFamilyFormat(root: [String: Any], sourceURL: URL?,
                                             sourceNameHint: String?) -> BruSourceFormat {
        var haystack = ""
        if let url = sourceURL { haystack += " " + url.absoluteString }
        if let hint = sourceNameHint { haystack += " " + hint }
        if let name = stringField(root, keys: ["name"]) { haystack += " " + name }
        if let ident = stringField(root, keys: ["identifier"]) { haystack += " " + ident }
        if let srcName = stringField(root, keys: ["sourceName"]) { haystack += " " + srcName }
        let lower = haystack.lowercased()
        if lower.contains("maple") { return .mapleSign }
        if lower.contains("krava") { return .kravaSign }
        if lower.contains("feather") { return .feather }
        if lower.contains("esign") { return .esign }
        return .altStore
    }

    // MARK: - BrewStore native

    private static func parseBrewStore(root: [String: Any], sourceURL: URL?,
                                      sourceID: String, sourceName: String)
        -> (format: BruSourceFormat, name: String, identifier: String,
            iconURL: URL?, apps: [BruApp], tweaks: [BruTweak])
    {
        let name = stringField(root, keys: ["name"]) ?? sourceName
        let identifier = stringField(root, keys: ["identifier"]) ?? sourceID
        let iconURL = urlField(root, key: "iconURL", base: sourceURL)
        var apps: [BruApp] = []
        if let rawApps = root["apps"] as? [[String: Any]] {
            for raw in rawApps {
                apps.append(buildApp(dict: raw, sourceURL: sourceURL,
                                     sourceID: sourceID, sourceName: name))
            }
        }
        var tweaks: [BruTweak] = []
        if let rawTweaks = root["tweaks"] as? [[String: Any]] {
            for raw in rawTweaks {
                tweaks.append(buildTweak(dict: raw, sourceURL: sourceURL,
                                         sourceID: sourceID, sourceName: name))
            }
        }
        return (.bruStore, name, identifier, iconURL, apps, tweaks)
    }

    // MARK: - Scarlet

    private static func parseScarlet(root: [String: Any], sourceURL: URL?,
                                     sourceID: String, sourceName: String)
        -> (format: BruSourceFormat, name: String, identifier: String,
            iconURL: URL?, apps: [BruApp], tweaks: [BruTweak])
    {
        let meta = root["META"] as? [String: Any] ?? [:]
        let name = stringField(meta, keys: ["repoName"]) ?? sourceName
        let iconURL = urlField(meta, key: "repoIcon", base: sourceURL)
        var apps: [BruApp] = []
        if let rawApps = root["Tweaked"] as? [[String: Any]] {
            for raw in rawApps {
                var dict = raw
                // Scarlet calls the download URL "down" and the author "dev".
                if dict["downloadURL"] == nil, let down = raw["down"] {
                    dict["downloadURL"] = down
                }
                if dict["developerName"] == nil, let dev = raw["dev"] {
                    dict["developerName"] = dev
                }
                apps.append(buildApp(dict: dict, sourceURL: sourceURL,
                                     sourceID: sourceID, sourceName: name))
            }
        }
        return (.scarlet, name, sourceID, iconURL, apps, [])
    }

    // MARK: - AltStore family

    private static func parseAltStoreFamily(root: [String: Any], rawApps: [[String: Any]],
                                            format: BruSourceFormat, sourceURL: URL?,
                                            sourceID: String, sourceName: String)
        -> (format: BruSourceFormat, name: String, identifier: String,
            iconURL: URL?, apps: [BruApp], tweaks: [BruTweak])
    {
        let name = stringField(root, keys: ["name"]) ?? sourceName
        let identifier = stringField(root, keys: ["identifier"]) ?? sourceID
        let iconURL = urlField(root, key: "iconURL", base: sourceURL)
        // v1.0.6: AltStore source-level `patreonURL` — the campaign
        // link every Patreon app in this source routes to. It is a
        // FALLBACK only: it earns a Pay button only when an app
        // carries its own `patreon` object; a bare patreonURL with
        // no per-app patreon object is a donation link, not a price.
        let patreonURLFallback = urlField(root, key: "patreonURL", base: sourceURL)
        var apps: [BruApp] = []
        for raw in rawApps {
            apps.append(buildApp(dict: raw, sourceURL: sourceURL,
                                 sourceID: sourceID, sourceName: name,
                                 patreonURLFallback: patreonURLFallback))
        }
        return (format, name, identifier, iconURL, apps, [])
    }

    // MARK: - App / tweak builders

    /// One normalised app from a raw app dictionary of any JSON family.
    /// When a "versions" array is present (AltStore style) the first
    /// entry is the latest and supplies version/date/notes/download/size.
    /// Payment (v1.0.6): BrewStore native fields (`price`, `currency`,
    /// `paymentType`, `paymentURL`, `patreonURL`,
    /// `paymentVerificationURL`) are read here, and the AltStore
    /// family's per-app `patreon` object maps to a monthly pledge.
    /// Scarlet / ESign-flat / APT entries carry no payment keys, so
    /// they come out with every payment field nil (Get-only) — no
    /// price is ever invented. An unknown `paymentType` string
    /// degrades to nil, never a crash.
    static func buildApp(dict: [String: Any], sourceURL: URL?,
                         sourceID: String, sourceName: String,
                         patreonURLFallback: URL? = nil) -> BruApp {
        var dict = dict
        // v1.1.3: the latest versions entry also supplies the
        // per-version fields below. AltStore's official spec puts
        // the minimum iOS floor ONLY in versions entries, under
        // "minOSVersion" — there is no top-level min-OS key in the
        // spec — so the merge copies every real min-OS variant
        // ("minOSVersion", "minimumOSVersion", "minimumOsVersion",
        // "minimumIOSVersion") and the later read prefers the
        // latest entry's value over a stale top-level one: the
        // current release's floor is the current floor.
        let latestVersion = (dict["versions"] as? [[String: Any]])?.first
        if let latest = latestVersion {
            // Latest entry wins for the versioned fields.
            for key in ["version", "versionDate", "versionDescription", "downloadURL", "size",
                        "minOSVersion", "minimumOSVersion", "minimumOsVersion", "minimumIOSVersion"] {
                if let value = latest[key] {
                    dict[key] = value
                }
            }
            // v1.1.3 (coordinator assembly): AltStore's spec uses
            // "date", not "versionDate", in versions entries. Map it
            // when the entry carries no "versionDate" of its own, so
            // a strict AltStore repo's release date is not nil.
            if latest["versionDate"] == nil, let dateValue = latest["date"] {
                dict["versionDate"] = dateValue
            }
        }
        let bundleID = stringField(dict, keys: ["bundleID", "bundleIdentifier", "identifier"]) ?? ""
        let name = stringField(dict, keys: ["name"]) ?? (bundleID.isEmpty ? "Unknown App" : bundleID)
        let downloadURL = urlField(dict, key: "downloadURL", base: sourceURL)
            ?? urlField(dict, key: "down", base: sourceURL)
        // --- Payment (v1.0.6) ---
        var price = priceValue(from: dict, keys: ["price"])
        var currency = stringField(dict, keys: ["currency"])
        var paymentType: BruPaymentType?
        if let rawType = stringField(dict, keys: ["paymentType"]) {
            paymentType = BruPaymentType(rawValue: rawType)
        }
        let paymentURL = urlField(dict, key: "paymentURL", base: sourceURL)
        var patreonURL = urlField(dict, key: "patreonURL", base: sourceURL)
        let paymentVerificationURL = urlField(dict, key: "paymentVerificationURL", base: sourceURL)
        // AltStore `patreon` object: { pledge (number), currency,
        // benefit, tiers }. A pledge is a MONTHLY price (rendered
        // with "/mo"); an object with no pledge is still a paid
        // app (button "Pay", no amount). `benefit` is a display
        // string and is not stored. `tiers` IS stored (v1.3.1):
        // when the app lists tiers, a Patreon pledge only
        // qualifies when the user is entitled to one of them.
        var patreonTiers: [String] = []
        if let patreon = dict["patreon"] as? [String: Any] {
            if let pledge = priceValue(from: patreon, keys: ["pledge"]) {
                price = pledge
            }
            if let patreonCurrency = stringField(patreon, keys: ["currency"]) {
                currency = patreonCurrency
            }
            patreonTiers = stringArray(patreon["tiers"])
            paymentType = .patreon
        }
        if paymentType == .patreon {
            if currency == nil { currency = "USD" }
            if patreonURL == nil { patreonURL = patreonURLFallback }
        }
        // v1.1.3: the four detail fields, each with its
        // top-level-then-per-version resolution (top-level always
        // wins; the current — first — versions entry fills in
        // only what the top level lacks). Computed here so the
        // BruApp literal below stays a plain field list.
        // Description: "localizedDescription" first (AltStore's
        // standard long-description key), then "description".
        // v1.1.1 rule KEPT: versionDescription NEVER falls back
        // to "description"/"localizedDescription" — the text
        // moved here, it is not lost, and the same text must
        // never appear in both sections.
        let appDescription = stringField(dict, keys: ["localizedDescription", "description"])
            ?? latestVersion.flatMap({ stringField($0, keys: ["localizedDescription", "description"]) })
            ?? ""
        // Screenshots: every real shape (plain-string array,
        // Screenshot-object array, {iphone:[...], ipad:[...]}
        // dict, single string) under "screenshots", falling back
        // to the iTunes-lookup keys "screenshotUrls" /
        // "ipadScreenshotUrls", then the current versions entry.
        // The old code only handled the plain-string array, so a
        // repo using AltStore's official object form showed NO
        // screenshots at all.
        // v1.1.6: "screenshotURLs" (capital URLS) is the
        // AltStore Classic key — CyPwn
        // (https://ipa.cypwn.xyz/cypwn.json, every app),
        // RetroArch's altstore.json, BitcoreWallet's AltStore
        // guide and SideStore's own app-source docs all use it,
        // and Feather's AltSourceKit decodes it as the fallback
        // to "screenshots" — which is exactly why Feather showed
        // CyPwn screenshots and BrewStore showed none. The
        // remaining keys are defensive aliases (no published
        // usage found in the v1.1.6 survey, but harmless to
        // accept — a key that never appears never fires):
        // "screenshotsURL" (singular URL), "screenshot"
        // (singular), and the per-device iTunes spellings in
        // both casings.
        let screenshotKeys = ["screenshots", "screenshotURLs", "screenshotUrls",
                              "ipadScreenshotUrls", "ipadScreenshotURLs",
                              "iphoneScreenshotUrls", "iphoneScreenshotURLs",
                              "screenshotsURL", "screenshot"]
        var appScreenshots = screenshotURLs(dict, keys: screenshotKeys, base: sourceURL)
        if appScreenshots.isEmpty,
           let latest = latestVersion {
            appScreenshots = screenshotURLs(latest, keys: screenshotKeys, base: sourceURL)
        }
        // Category: "category" / "Section", then a "categories"
        // array (first non-empty element), then "genre"; same
        // chain on the current versions entry. Absent stays "".
        let appCategory = stringField(dict, keys: ["category", "Section"])
            ?? firstStringElement(dict["categories"])
            ?? stringField(dict, keys: ["genre"])
            ?? latestVersion.flatMap({ stringField($0, keys: ["category", "Section"]) })
            ?? latestVersion.flatMap({ firstStringElement($0["categories"]) })
            ?? latestVersion.flatMap({ stringField($0, keys: ["genre"]) })
            ?? ""
        // Minimum iOS: "minOSVersion" first — the versions merge
        // above already copied the latest entry's value into the
        // dict under its own key, so this order prefers the
        // current release's floor over a stale top-level value —
        // then "minimumOSVersion", "minimumOsVersion" (Apple
        // iTunes lookup spelling), "minimumIOSVersion". A numeric
        // value coerces via stringField's NSNumber branch.
        // Absent stays "".
        let appMinimumOSVersion = stringField(dict, keys: ["minOSVersion", "minimumOSVersion", "minimumOsVersion", "minimumIOSVersion"]) ?? ""
        return BruApp(
            name: name,
            bundleID: bundleID,
            developerName: stringField(dict, keys: ["developerName", "dev"]) ?? "",
            version: stringField(dict, keys: ["version"]) ?? "",
            versionDate: parseDate(dict["versionDate"]),
            // v1.1.1 BEHAVIOUR CHANGE: `versionDescription` no
            // longer falls back to the "description" key. Before
            // v1.1.1 it did (["versionDescription", "description"]),
            // so a repo whose apps only carry "description" showed
            // that text as the version notes. Now "description" is
            // the app's long-form description (new `BruApp.description`,
            // shown in the detail Description section) and
            // `versionDescription` holds per-version release notes
            // only (shown in About). Keeping the fallback would put
            // the same text in both sections. A repo that carries
            // ONLY "description" now yields versionDescription "" —
            // the text is not lost, it moved to `description`.
            // v1.1.3: a "description"/"localizedDescription"
            // inside a "versions" entry IS now hoisted — but only
            // into `description` (see appDescription above), never
            // into versionDescription.
            versionDescription: stringField(dict, keys: ["versionDescription"]) ?? "",
            description: appDescription,
            downloadURL: downloadURL,
            iconURL: urlField(dict, key: "iconURL", base: sourceURL)
                ?? urlField(dict, key: "icon", base: sourceURL),
            screenshots: appScreenshots,
            subtitle: stringField(dict, keys: ["subtitle"]) ?? "",
            category: appCategory,
            size: intField(dict, key: "size"),
            minimumOSVersion: appMinimumOSVersion,
            sourceID: sourceID,
            sourceName: sourceName,
            price: price,
            currency: currency,
            paymentType: paymentType,
            paymentURL: paymentURL,
            patreonURL: patreonURL,
            patreonTiers: patreonTiers,
            paymentVerificationURL: paymentVerificationURL
        )
    }

    /// One normalised tweak from a raw tweak dictionary (BrewStore native).
    static func buildTweak(dict: [String: Any], sourceURL: URL?,
                           sourceID: String, sourceName: String) -> BruTweak {
        let bundleID = stringField(dict, keys: ["bundleID", "bundleIdentifier", "identifier"]) ?? ""
        let name = stringField(dict, keys: ["name"]) ?? (bundleID.isEmpty ? "Unknown Tweak" : bundleID)
        let downloadURL = urlField(dict, key: "downloadURL", base: sourceURL)
            ?? urlField(dict, key: "down", base: sourceURL)
        var type: BruTweakType = .unknown
        if let rawType = stringField(dict, keys: ["tweakType", "type"]),
           let parsed = BruTweakType(rawValue: rawType) {
            type = parsed
        } else if let url = downloadURL {
            type = BruTweakType.fromFileName(url.lastPathComponent)
            if type == .unknown { type = .deb }
        }
        return BruTweak(
            id: UUID().uuidString,
            name: name,
            bundleID: bundleID,
            version: stringField(dict, keys: ["version"]) ?? "",
            downloadURL: downloadURL,
            iconURL: urlField(dict, key: "iconURL", base: sourceURL)
                ?? urlField(dict, key: "icon", base: sourceURL),
            // v1.1.3: tweaks read "localizedDescription" first
            // too (same key as apps — second parse path).
            description: stringField(dict, keys: ["localizedDescription", "description", "versionDescription"]) ?? "",
            tweakType: type,
            // v1.1.3: same category variants as apps.
            category: stringField(dict, keys: ["category", "Section"])
                ?? firstStringElement(dict["categories"])
                ?? stringField(dict, keys: ["genre"]) ?? "",
            sourceID: sourceID,
            sourceName: sourceName,
            localFileName: nil,
            size: intField(dict, key: "size"),
            isEnabled: true
        )
    }

    // MARK: - Field helpers

    /// First non-empty string value found under any of the given keys.
    static func stringField(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String, !value.isEmpty {
                return value
            }
            if let value = dict[key] as? NSNumber {
                return value.stringValue
            }
        }
        return nil
    }

    /// URL from a string field. Absolute http(s) URLs are used as-is;
    /// relative paths resolve against the source document's URL.
    static func urlField(_ dict: [String: Any], key: String, base: URL?) -> URL? {
        guard let raw = stringField(dict, keys: [key]) else { return nil }
        return resolveURL(raw, base: base)
    }

    /// URL from a string field. Absolute http(s) URLs are used as-is;
    /// relative paths resolve against the source document's URL.
    /// v1.1.6: percent-encode characters that are illegal in a URL
    /// (notably the SPACES in CyPwn's URLs — "Power Warriors 18.0"
    /// — which `URL(string:)` rejects on Apple Foundation, so the
    /// whole screenshot/download URL was dropped). The allowed set
    /// is every character that may legally appear in a URL, plus
    /// "%" so an already-encoded "%20" is preserved, never
    /// double-encoded to "%2520". A string that parses today is
    /// unchanged by the encoding (all its characters are allowed),
    /// so this can only rescue URLs that currently fail — it never
    /// changes a working URL.
    static func resolveURL(_ raw: String, base: URL?) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Reject a malformed scheme ("ht tp://…") BEFORE encoding:
        // encoding the space would rescue it into a bogus
        // "ht%20tp://" URL that Foundation parses, and a bad
        // screenshot/download element would be kept instead of
        // skipped (caught by BruScreenshotsV116HostTest).
        if let range = trimmed.range(of: "://"),
           !isValidScheme(String(trimmed[..<range.lowerBound])) {
            return nil
        }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~:/?#[]@!$&'()*+,;=%")
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmed
        if let url = URL(string: encoded), url.scheme != nil {
            return url
        }
        if let base = base, let url = URL(string: encoded, relativeTo: base) {
            return url.absoluteURL
        }
        return URL(string: encoded)
    }

    /// RFC 3986 scheme: an ASCII letter, then ASCII letters /
    /// digits / "+" / "-" / ".".
    static func isValidScheme(_ scheme: String) -> Bool {
        guard let first = scheme.utf8.first,
              (first >= 65 && first <= 90) || (first >= 97 && first <= 122) else { return false }
        return scheme.utf8.allSatisfy { byte in
            (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
                || (byte >= 48 && byte <= 57) // 0-9
                || byte == 43 // +
                || byte == 45 // -
                || byte == 46 // .
        }
    }

    static func urlArrayField(_ dict: [String: Any], key: String, base: URL?) -> [URL] {
        if let raw = dict[key] as? [String] {
            var out: [URL] = []
            for item in raw {
                if let url = resolveURL(item, base: base) { out.append(url) }
            }
            return out
        }
        if let single = stringField(dict, keys: [key]),
           let url = resolveURL(single, base: base) {
            return [url]
        }
        return []
    }

    /// v1.1.3: screenshot URLs from a value in any real shape.
    /// First non-empty result across the given keys wins.
    /// Shapes handled (AltStore's official spec + iTunes keys +
    /// AltStore Classic "screenshotURLs"):
    ///   [String]                        plain URL array
    ///   [{ "imageURL": ... }]          Screenshot objects (the
    ///     spec's standard form), mixed with plain strings;
    ///     object URL field "imageURL" first, then "url"
    ///     (AltSourceKit's Screenshots CodingKeys)
    ///   { "iphone": [...], "ipad": [...] }  universal-app dict;
    ///     iPhone shots first, then iPad, same element forms;
    ///     "iPhone"/"iPad" capitalised device keys accepted too
    ///   { "imageURL": ... }             a lone Screenshot object
    ///   String                          a single URL
    /// Bad elements are skipped, good ones kept; nothing here
    /// ever throws, and an unparseable value yields [].
    static func screenshotURLs(_ dict: [String: Any], keys: [String], base: URL?) -> [URL] {
        for key in keys {
            let urls = screenshotURLsForValue(dict[key], base: base)
            if !urls.isEmpty { return urls }
        }
        return []
    }

    static func screenshotURLsForValue(_ value: Any?, base: URL?) -> [URL] {
        guard let value = value else { return [] }
        if let raw = value as? String {
            return resolveURL(raw, base: base).map { [$0] } ?? []
        }
        if let items = value as? [Any] {
            var out: [URL] = []
            for item in items {
                if let raw = item as? String {
                    if let url = resolveURL(raw, base: base) { out.append(url) }
                } else if let shot = item as? [String: Any],
                          let raw = stringField(shot, keys: ["imageURL", "url"]),
                          let url = resolveURL(raw, base: base) {
                    out.append(url)
                }
                // Any other element shape is skipped, not fatal.
            }
            return out
        }
        if let grouped = value as? [String: Any] {
            // Lone Screenshot object?
            if let raw = stringField(grouped, keys: ["imageURL", "url"]),
               let url = resolveURL(raw, base: base) {
                return [url]
            }
            // Universal-app dict: iPhone first, then iPad.
            var out: [URL] = []
            for device in ["iphone", "iPhone", "ipad", "iPad"] {
                out += screenshotURLsForValue(grouped[device], base: base)
            }
            return out
        }
        return []
    }

    /// First non-empty string in an array value (the "categories"
    /// array form). A single string value counts too. Anything
    /// else yields nil.
    static func firstStringElement(_ value: Any?) -> String? {
        if let text = value as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty {
            return text
        }
        if let items = value as? [Any] {
            for item in items {
                if let text = item as? String,
                   !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    return text
                }
            }
        }
        return nil
    }

    /// Every non-empty string in an array value (the "tiers"
    /// array form, v1.3.1). A single string value counts as a
    /// one-element array. Anything else yields [].
    static func stringArray(_ value: Any?) -> [String] {
        if let text = value as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty {
            return [text]
        }
        guard let items = value as? [Any] else { return [] }
        return items.compactMap { item in
            guard let text = item as? String,
                  !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return text
        }
    }

    static func intField(_ dict: [String: Any], key: String) -> Int64? {
        if let number = dict[key] as? NSNumber { return number.int64Value }
        if let text = dict[key] as? String { return Int64(text) }
        return nil
    }

    // v1.3.2 build 36: cached date formatters (same fix as
    // BruTolerantDecode.parseDateString) — parseDate runs once
    // per app per source parse, and allocating + mutating a
    // formatter pair per call was pure CPU contention during a
    // 70-source boot refresh. One immutable instance per
    // format; nothing mutates them after creation.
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
        "yyyy-MM-dd", "yyyy-MM-dd HH:mm:ss", "yyyy/MM/dd",
    ].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = format
        return f
    }

    /// Accepts ISO8601 (with/without fractional seconds) and "yyyy-MM-dd"
    /// (plus "yyyy-MM-dd HH:mm:ss" as a courtesy). Returns nil otherwise.
    static func parseDate(_ value: Any?) -> Date? {
        guard let text = value as? String else {
            if let number = value as? NSNumber {
                // Epoch seconds (some repos ship a numeric date).
                return Date(timeIntervalSince1970: number.doubleValue)
            }
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = isoFractionalFormatter.date(from: trimmed) { return date }
        if let date = isoFormatter.date(from: trimmed) { return date }
        for formatter in fixedFormatters {
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }
}

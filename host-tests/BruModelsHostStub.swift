// BruModelsHostStub.swift
//
// HOST TESTS ONLY — never add to the app target.
// Foundation-only mirror of the contract types in
// Sources/BrewStore/BruModels.swift (which imports SwiftUI and cannot
// compile under plain swiftc on Linux). Signatures intentionally match
// the contract so parser code compiles identically against either file.
// If the contract changes, update this stub to match.

import Foundation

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
        switch rawValue {
        case "BrewStore": self = .bruStore
        case "AltStore": self = .altStore
        case "Feather": self = .feather
        case "Scarlet": self = .scarlet
        case "ESign": self = .esign
        case "MapleSign": self = .mapleSign
        case "KravaSign": self = .kravaSign
        case "Cydia": self = .cydia
        case "Sileo": self = .sileo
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

/// How a paid app takes payment (v1.0.6). Mirror of
/// BrewModels.swift — keep in lockstep.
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

struct BruApp: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var name: String
    var bundleID: String
    var developerName: String
    var version: String
    var versionDate: Date?
    var versionDescription: String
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
    var price: Double?
    var currency: String?
    var paymentType: BruPaymentType?
    var paymentURL: URL?
    var patreonURL: URL?
    var patreonTiers: [String]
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

    var isPaid: Bool {
        paymentType != nil || (price ?? 0) > 0
    }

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

// MARK: - BruApp tolerant decoding (mirror of BrewModels.swift)

extension BruApp {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bundleID = try c.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        let version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "\(bundleID)@\(version)"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? bundleID
        self.bundleID = bundleID
        developerName = try c.decodeIfPresent(String.self, forKey: .developerName) ?? ""
        self.version = version
        versionDate = try c.decodeIfPresent(Date.self, forKey: .versionDate)
        versionDescription = try c.decodeIfPresent(String.self, forKey: .versionDescription) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        downloadURL = try c.decodeIfPresent(URL.self, forKey: .downloadURL)
        iconURL = try c.decodeIfPresent(URL.self, forKey: .iconURL)
        screenshots = try c.decodeIfPresent([URL].self, forKey: .screenshots) ?? []
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        minimumOSVersion = try c.decodeIfPresent(String.self, forKey: .minimumOSVersion) ?? ""
        sourceID = try c.decodeIfPresent(String.self, forKey: .sourceID) ?? ""
        sourceName = try c.decodeIfPresent(String.self, forKey: .sourceName) ?? ""
        price = try c.decodeIfPresent(Double.self, forKey: .price)
        currency = try c.decodeIfPresent(String.self, forKey: .currency)
        paymentType = (try? c.decodeIfPresent(BruPaymentType.self, forKey: .paymentType)) ?? nil
        paymentURL = try c.decodeIfPresent(URL.self, forKey: .paymentURL)
        patreonURL = try c.decodeIfPresent(URL.self, forKey: .patreonURL)
        patreonTiers = try c.decodeIfPresent([String].self, forKey: .patreonTiers) ?? []
        paymentVerificationURL = try c.decodeIfPresent(URL.self, forKey: .paymentVerificationURL)
    }
}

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
}

struct BruTweak: Codable, Identifiable, Equatable, Hashable {
    var id: String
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
    var localFileName: String?
    var size: Int64?
    var isEnabled: Bool
}

/// Mirror of BrewModels.swift's BruInstallablePackage (v1.1.2) —
/// keep in lockstep. The APT parser calls it, and the parser host
/// test compiles against this stub, not the real BrewModels.swift.
enum BruInstallablePackage {
    static let extensions: [String] = ["ipa", "tipa"]

    static var defaultExtension: String { extensions[0] }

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

    static func packageExtension(of url: URL) -> String {
        url.pathExtension.lowercased()
    }

    static func isInstallablePackage(_ value: String) -> Bool {
        extensions.contains(packageExtension(of: value))
    }

    static func isInstallablePackage(_ url: URL) -> Bool {
        extensions.contains(packageExtension(of: url))
    }

    static func downloadFileName(for url: URL, bundleID: String, version: String) -> String {
        guard !url.lastPathComponent.isEmpty, isInstallablePackage(url) else {
            return "\(bundleID)-\(version).\(defaultExtension)"
        }
        return url.lastPathComponent
    }
}

// BruSigningModels.swift
//
// BrewStore — signing models. Written for BrewStore v1.0.0 (not a copy).
//
// Lightweight store (task decision): Feather's Storage+Certificate /
// Storage+Signed are Core Data backed (Feather.xcdatamodeld). BrewStore
// does NOT drag that model in. Certificates and signed apps are plain
// Codable JSON in Documents/BrewStore/, the .p12 password lives in the
// Keychain (see BruCertificateStore), and the .p12 / .mobileprovision
// files live under Documents/BrewStore/Certificates/<uuid>/.

import Foundation
import UIKit

// MARK: - Certificate

/// One imported signing certificate: a .p12 + a .mobileprovision.
/// The .p12 password is NOT stored here — it is in the Keychain under
/// the certificate's id (BruCertificateStore.keychainAccount(for:)).
struct BruCertificate: Codable, Identifiable, Equatable {
    var id: String // UUID string; also the folder name under Certificates/
    var nickname: String
    var profileName: String // from the .mobileprovision (Certificate.Name)
    var teamName: String
    var teamIdentifier: String
    var bundlePattern: String // e.g. "*" or "com.example.app"
    var expirationDate: Date?
    var isDefault: Bool
    var p12FileName: String // stored file name, usually "cert.p12"
    var provisionFileName: String // usually "profile.mobileprovision"

    var displayName: String {
        nickname.isEmpty ? profileName : nickname
    }

    var isExpired: Bool {
        guard let exp = expirationDate else { return true }
        return exp < Date()
    }
}

// MARK: - Signed app

/// One signed IPA produced by BruSignEngine.
struct BruSignedApp: Codable, Identifiable, Equatable {
    var id: String // UUID string
    var displayName: String
    var bundleID: String
    var version: String
    var signedFileName: String // under Documents/BrewStore/Signed/
    var certificateID: String?
    var certificateName: String?
    var engineUsed: String // "Upstream zsign" or "Modified only (unsigned)"
    var signedDate: Date
    var profileExpirationDate: Date?

    var isProfileExpired: Bool {
        guard let exp = profileExpirationDate else { return false }
        return exp < Date()
    }
}

// MARK: - IPA info (best effort, from the .ipa zip itself)

/// Name / bundle ID / version / icon read out of an .ipa without
/// installing it. Icon is best effort: the first matching AppIcon
/// file in the .app bundle, or nil (caller falls back to the generic
/// app icon).
struct BruIpaInfo {
    var fileName: String
    var displayName: String
    var bundleID: String
    var version: String
    var icon: UIImage?

    static func read(from ipaURL: URL) -> BruIpaInfo {
        // Fast path first: random-access reads of the tail + central
        // directory + the two small entries we need (Info.plist, icon).
        // A 2 GB .ipa never touches more than a few hundred KiB this way,
        // so this stays quick off the main thread and, unlike the old
        // whole-file read, never blocks on a multi-hundred-MB Data load.
        // Any failure falls through to the full-parse path below.
        // Thread-safe: no shared mutable state (see the fast reader).
        if let fast = fastRead(from: ipaURL) { return fast }
        var info = BruIpaInfo(
            fileName: ipaURL.lastPathComponent,
            displayName: ipaURL.deletingPathExtension().lastPathComponent,
            bundleID: "",
            version: "",
            icon: nil
        )
        guard let data = try? Data(contentsOf: ipaURL),
              // v1.0.1: .ipa limits — a big app's executable alone
              // exceeds the strict 50 MB cap, and this read only
              // decodes the small Info.plist + icon.
              let entries = try? ZipArchive.parse(zipData: data, limits: .ipa) else {
            return info
        }
        // ZipArchive.parse flattens a single top-level folder, so the
        // .app may sit at the root or under Payload/ — match either.
        guard let plistEntry = entries.first(where: {
            $0.path.hasSuffix(".app/Info.plist")
        }) else { return info }
        guard let plistData = try? ZipArchive.decode(plistEntry, maxFileBytes: ZipArchive.ZipLimits.ipa.perFile),
              let plist = try? PropertyListSerialization.propertyList(
                from: plistData, format: nil
              ) as? [String: Any] else { return info }
        applyPlist(plist, to: &info)
        info.icon = extractIcon(entries: entries, appDir: plistEntry.path,
                                plistIconFiles: plistIconFiles(from: plist))
        return info
    }

    /// PNG bytes of the preferred icon, or nil when the .app has no
    /// AppIcon PNG (e.g. icons only in Assets.car — Assets.car is
    /// never decoded). Same fast random-access path as `read`, same
    /// full-parse fallback. Thread-safe: no shared mutable state, so
    /// it is safe to call from `Task.detached`.
    static func iconData(from ipaURL: URL) -> Data? {
        switch fastIconData(from: ipaURL) {
        case .found(let data): return data
        case .none: return nil
        case .failed: break // fall through to the full-parse path
        }
        guard let data = try? Data(contentsOf: ipaURL),
              let entries = try? ZipArchive.parse(zipData: data, limits: .ipa),
              let plistEntry = entries.first(where: { $0.path.hasSuffix(".app/Info.plist") }),
              let plistData = try? ZipArchive.decode(plistEntry, maxFileBytes: ZipArchive.ZipLimits.ipa.perFile),
              let plist = try? PropertyListSerialization.propertyList(
                from: plistData, format: nil
              ) as? [String: Any] else { return nil }
        let appPrefix = String(plistEntry.path.dropSuffix("/Info.plist"))
        guard let iconPath = pickIconPath(appPrefix: appPrefix,
                                          appPaths: entries.map { $0.path },
                                          plistIconFiles: plistIconFiles(from: plist)),
              let entry = entries.first(where: { $0.path == iconPath }) else { return nil }
        return try? ZipArchive.decode(entry, maxFileBytes: ZipArchive.ZipLimits.ipa.perFile)
    }

    /// v1.1.7: cache extracted icon PNG bytes for a library record.
    /// Writes `<recordID>.png` under `iconsDir` — the same naming
    /// importIPA and the reconcile backfill use, so one record never
    /// gets two cached icons — and returns the file name to store
    /// on the record; nil when there are no bytes or the write
    /// fails. Pure file IO, no UIKit — host-testable. Used by
    /// `upsertSigned`, which extracts the icon from the just-signed
    /// file at sign time instead of leaving the record icon-less
    /// until a later reconcile's backfill happens to rescue it.
    static func cacheIconPNG(_ png: Data?, recordID: String, iconsDir: URL) -> String? {
        guard let png else { return nil }
        let name = "\(recordID).png"
        try? FileManager.default.createDirectory(at: iconsDir, withIntermediateDirectories: true)
        guard (try? png.write(to: iconsDir.appendingPathComponent(name))) != nil else { return nil }
        return name
    }

    /// Fill displayName / bundleID / version from a decoded Info.plist.
    private static func applyPlist(_ plist: [String: Any], to info: inout BruIpaInfo) {
        if let name = plist["CFBundleDisplayName"] as? String, !name.isEmpty {
            info.displayName = name
        } else if let name = plist["CFBundleName"] as? String, !name.isEmpty {
            info.displayName = name
        }
        info.bundleID = (plist["CFBundleIdentifier"] as? String) ?? ""
        info.version = (plist["CFBundleShortVersionString"] as? String) ?? ""
    }

    /// CFBundleIconFiles names: top level, CFBundlePrimaryIcon, or
    /// CFBundleIcons > CFBundlePrimaryIcon. Empty when the plist
    /// lists none (then the AppIcon60x60 fallbacks decide).
    private static func plistIconFiles(from plist: [String: Any]) -> [String] {
        if let names = plist["CFBundleIconFiles"] as? [String] { return names }
        if let primary = plist["CFBundlePrimaryIcon"] as? [String: Any],
           let names = primary["CFBundleIconFiles"] as? [String] { return names }
        if let icons = plist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let names = primary["CFBundleIconFiles"] as? [String] { return names }
        return []
    }

    /// Pick the preferred icon path inside the .app, in this order:
    /// (a) CFBundleIconFiles names, each tried @2x, @3x, then plain;
    /// (b) AppIcon60x60@2x.png; (c) AppIcon60x60@3x.png;
    /// (d) AppIcon60x60.png; (e) any other AppIcon*.png, @2x first.
    /// Returns nil when the .app has no AppIcon PNG at all (icons
    /// only in Assets.car are NOT decoded).
    private static func pickIconPath(appPrefix: String, appPaths: [String],
                                     plistIconFiles: [String]) -> String? {
        let inApp = appPaths.filter { $0.hasPrefix(appPrefix + "/") }
        func find(_ fileName: String) -> String? {
            let suffix = "/" + fileName
            return inApp.first(where: { $0.hasSuffix(suffix) })
        }
        for base in plistIconFiles {
            let stem = base.hasSuffix(".png") ? String(base.dropLast(4)) : base
            for suffix in ["@2x.png", "@3x.png", ".png"] {
                if let hit = find(stem + suffix) { return hit }
            }
        }
        for want in ["AppIcon60x60@2x.png", "AppIcon60x60@3x.png", "AppIcon60x60.png"] {
            if let hit = find(want) { return hit }
        }
        let others = inApp.filter {
            $0.hasSuffix(".png")
            && $0.split(separator: "/").last.map({ $0.hasPrefix("AppIcon") }) == true
        }
        return others.sorted {
            iconRank($0) < iconRank($1)
            || (iconRank($0) == iconRank($1) && $0 < $1)
        }.first
    }

    /// Sort rank for rule (e): @2x icons before @3x, everything else last.
    private static func iconRank(_ path: String) -> Int {
        if path.contains("@2x") { return 0 }
        if path.contains("@3x") { return 1 }
        return 2
    }

    /// Best-effort icon: the preferred AppIcon PNG in the .app bundle,
    /// or nil. Used by the full-parse fallback path.
    private static func extractIcon(entries: [ZipArchive.Entry], appDir: String,
                                    plistIconFiles: [String]) -> UIImage? {
        let appPrefix = String(appDir.dropSuffix("/Info.plist"))
        guard let iconPath = pickIconPath(appPrefix: appPrefix,
                                          appPaths: entries.map { $0.path },
                                          plistIconFiles: plistIconFiles),
              let entry = entries.first(where: { $0.path == iconPath }),
              let data = try? ZipArchive.decode(entry, maxFileBytes: ZipArchive.ZipLimits.ipa.perFile),
              let image = UIImage(data: data) else { return nil }
        return image
    }
}

// MARK: - Fast random-access .ipa reader (private)
//
// `read` / `iconData` used to load the whole .ipa into memory
// (`Data(contentsOf:)` + a full `ZipArchive.parse`) on the calling
// thread — the input-delay bug: a multi-hundred-MB .ipa blocked the
// main thread before the signing sheet could present. This reader
// opens a FileHandle and reads only the 64 KiB tail (EOCD), the
// central directory, and the one or two small entries it needs
// (Info.plist + icon). It never loads a file body, never sums the
// archive total, and never re-imposes the 50 MB strict cap — the
// .ipa per-file limit (500 MB) still guards the two decoded entries.
// Any failure returns nil / .failed and the caller falls back to the
// full-parse path, so a fast-path miss never changes the result.
//
// Thread-safety: every function here takes all state as parameters
// or locals; the only shared state touched is ZipArchive's immutable
// CRC table and the stateless ZipInflate helpers. Safe from
// `Task.detached` and from concurrent calls on different files.

private extension BruIpaInfo {
    /// One central-directory entry, with just the fields the fast
    /// reader needs. Sizes/offsets are the central-directory values,
    /// which are authoritative even for data-descriptor entries
    /// (flag bit 3), whose local-header sizes are zero.
    struct FastEntry {
        let path: String
        let method: Int // 0 stored, 8 deflate
        let crc: UInt32
        let compSize: Int
        let uncompSize: Int
        let localOffset: Int
    }

    /// Outcome of the fast icon read: the icon bytes, a definite "no
    /// icon in this .app", or "fast path failed, use the fallback".
    enum FastIconResult { case found(Data), none, failed }

    /// Fast `read`: tail + central directory + Info.plist + icon only.
    /// Returns nil on ANY failure — the caller falls back to the
    /// full-parse path.
    static func fastRead(from ipaURL: URL) -> BruIpaInfo? {
        guard let handle = try? FileHandle(forReadingFrom: ipaURL),
              let fileSize = fileSize(of: handle),
              let entries = centralEntries(handle: handle, fileSize: fileSize),
              let plistEntry = entries.first(where: { $0.path.hasSuffix(".app/Info.plist") }),
              let plistData = entryData(handle: handle, entry: plistEntry, fileSize: fileSize),
              let plist = try? PropertyListSerialization.propertyList(
                from: plistData, format: nil) as? [String: Any] else { return nil }
        var info = BruIpaInfo(
            fileName: ipaURL.lastPathComponent,
            displayName: ipaURL.deletingPathExtension().lastPathComponent,
            bundleID: "", version: "", icon: nil)
        applyPlist(plist, to: &info)
        let appPrefix = String(plistEntry.path.dropSuffix("/Info.plist"))
        if let iconPath = pickIconPath(appPrefix: appPrefix,
                                       appPaths: entries.map { $0.path },
                                       plistIconFiles: plistIconFiles(from: plist)),
           let iconEntry = entries.first(where: { $0.path == iconPath }),
           let iconBytes = entryData(handle: handle, entry: iconEntry, fileSize: fileSize) {
            info.icon = UIImage(data: iconBytes)
        }
        return info
    }

    /// Fast `iconData`: same random-access read, plist + one icon entry.
    /// `.failed` means the fast path could not run — caller falls back.
    /// `.none` means it ran and the .app has no AppIcon PNG.
    static func fastIconData(from ipaURL: URL) -> FastIconResult {
        guard let handle = try? FileHandle(forReadingFrom: ipaURL),
              let fileSize = fileSize(of: handle),
              let entries = centralEntries(handle: handle, fileSize: fileSize),
              let plistEntry = entries.first(where: { $0.path.hasSuffix(".app/Info.plist") }),
              let plistData = entryData(handle: handle, entry: plistEntry, fileSize: fileSize),
              let plist = try? PropertyListSerialization.propertyList(
                from: plistData, format: nil) as? [String: Any] else { return .failed }
        let appPrefix = String(plistEntry.path.dropSuffix("/Info.plist"))
        guard let iconPath = pickIconPath(appPrefix: appPrefix,
                                          appPaths: entries.map { $0.path },
                                          plistIconFiles: plistIconFiles(from: plist)),
              let iconEntry = entries.first(where: { $0.path == iconPath }),
              let iconBytes = entryData(handle: handle, entry: iconEntry, fileSize: fileSize) else { return .none }
        return .found(iconBytes)
    }

    /// File size without loading anything (seek-to-end).
    /// `seekToEndOfFile` / `seek(toFileOffset:)` throw on Apple
    /// platforms but not on Linux corelibs — the `#if` keeps both
    /// toolchains warning-free.
    static func fileSize(of handle: FileHandle) -> UInt64? {
        #if os(Linux)
        let end = handle.seekToEndOfFile()
        handle.seek(toFileOffset: 0)
        return end
        #else
        guard let end = try? handle.seekToEndOfFile() else { return nil }
        try? handle.seek(toFileOffset: 0)
        return end
        #endif
    }

    /// Read exactly `length` bytes at `offset`, or nil. A short read
    /// (e.g. offset past EOF) is a failure, never partial data.
    static func readAt(handle: FileHandle, offset: UInt64, length: Int) -> Data? {
        guard length >= 0 else { return nil }
        if length == 0 { return Data() }
        #if os(Linux)
        handle.seek(toFileOffset: offset)
        #else
        try? handle.seek(toFileOffset: offset)
        #endif
        let data = handle.readData(ofLength: length)
        guard data.count == length else { return nil }
        return data
    }

    /// Read the central directory via the EOCD record at the tail of
    /// the file. Handles ZIP64 EOCD (locator 0x07064B50 + record
    /// 0x06064B50) and ZIP64 extra fields on central entries, mirroring
    /// ZipArchive.parse. Reads at most the 64 KiB tail + the directory
    /// itself — never the file bodies.
    static func centralEntries(handle: FileHandle, fileSize: UInt64) -> [FastEntry]? {
        guard fileSize >= 22 else { return nil }
        let tailSize = min(fileSize, 65_557)
        guard let tail = readAt(handle: handle, offset: fileSize - tailSize, length: Int(tailSize)) else { return nil }
        // Find the EOCD: scan the tail backwards for its signature.
        var eocd = -1
        var i = tail.count - 22
        while i >= 0 {
            if ZipArchive.u32(tail, i) == 0x06054B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return nil }
        let eocdOffset = fileSize - tailSize + UInt64(eocd)
        var totalEntries = UInt64(ZipArchive.u16(tail, eocd + 10))
        var cdSize = UInt64(ZipArchive.u32(tail, eocd + 12))
        var cdOffset = UInt64(ZipArchive.u32(tail, eocd + 16))
        if totalEntries == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            // ZIP64 EOCD: the real counts/offsets live in the ZIP64
            // EOCD record, pointed at by the locator record that sits
            // immediately before the plain EOCD.
            guard eocdOffset >= 20,
                  let locator = readAt(handle: handle, offset: eocdOffset - 20, length: 20),
                  ZipArchive.u32(locator, 0) == 0x07064B50 else { return nil }
            let zip64Offset = ZipArchive.u64(locator, 8)
            guard let rec = readAt(handle: handle, offset: zip64Offset, length: 56),
                  ZipArchive.u32(rec, 0) == 0x06064B50 else { return nil }
            totalEntries = ZipArchive.u64(rec, 32)
            cdSize = ZipArchive.u64(rec, 40)
            cdOffset = ZipArchive.u64(rec, 48)
        }
        guard totalEntries > 0, totalEntries <= UInt64(Int.max),
              cdSize <= UInt64(Int.max), cdOffset <= UInt64(Int.max),
              cdOffset + cdSize <= fileSize else { return nil }
        guard let cd = readAt(handle: handle, offset: cdOffset, length: Int(cdSize)) else { return nil }

        var entries: [FastEntry] = []
        var p = 0
        for _ in 0..<Int(totalEntries) {
            guard p + 46 <= cd.count, ZipArchive.u32(cd, p) == 0x02014B50 else { return nil }
            let flags = ZipArchive.u16(cd, p + 8)
            let method = ZipArchive.u16(cd, p + 10)
            let crc = ZipArchive.u32(cd, p + 16)
            var compSize = Int(ZipArchive.u32(cd, p + 20))
            var uncompSize = Int(ZipArchive.u32(cd, p + 24))
            let nameLen = ZipArchive.u16(cd, p + 28)
            let extraLen = ZipArchive.u16(cd, p + 30)
            let commentLen = ZipArchive.u16(cd, p + 32)
            var localOffset = Int(ZipArchive.u32(cd, p + 42))
            guard p + 46 + nameLen + extraLen + commentLen <= cd.count else { return nil }
            let nameData = cd.subdata(in: (p + 46)..<(p + 46 + nameLen))
            // ZIP64 extra field 0x0001: u64 values in order, only for
            // fields that were 0xFFFFFFFF in the central directory.
            if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                var ep = p + 46 + nameLen
                let extraEnd = ep + extraLen
                while ep + 4 <= extraEnd {
                    let tag = ZipArchive.u16(cd, ep)
                    let size = ZipArchive.u16(cd, ep + 2)
                    if tag == 0x0001 {
                        var q = ep + 4
                        if uncompSize == 0xFFFF_FFFF { uncompSize = Int(ZipArchive.u64(cd, q)); q += 8 }
                        if compSize == 0xFFFF_FFFF { compSize = Int(ZipArchive.u64(cd, q)); q += 8 }
                        if localOffset == 0xFFFF_FFFF { localOffset = Int(ZipArchive.u64(cd, q)); q += 8 }
                        break
                    }
                    ep += 4 + size
                }
            }
            p += 46 + nameLen + extraLen + commentLen
            // A ZIP64 u64 above Int.max wraps negative — reject it
            // rather than ever converting it to UInt64 below.
            guard compSize >= 0, uncompSize >= 0, localOffset >= 0 else { return nil }
            guard let rawName = String(data: nameData, encoding: .utf8) else { continue }
            if rawName.hasSuffix("/") { continue } // directory entry
            guard let path = ZipArchive.safePath(rawName) else { continue }
            guard (flags & 0x01) == 0 else { return nil } // encrypted
            guard method == 0 || method == 8 else { continue } // unsupported method: not our entries
            entries.append(FastEntry(path: path, method: method, crc: crc,
                                     compSize: compSize, uncompSize: uncompSize,
                                     localOffset: localOffset))
        }
        return entries
    }

    /// Read + decode one central entry via its local header. Uses the
    /// central-directory sizes (authoritative for data-descriptor
    /// entries, whose local sizes are zero) and the .ipa per-file
    /// limit — never the 50 MB strict cap. Verifies CRC-32, mirroring
    /// ZipArchive.decode.
    static func entryData(handle: FileHandle, entry: FastEntry, fileSize: UInt64) -> Data? {
        guard entry.uncompSize <= ZipArchive.ZipLimits.ipa.perFile,
              entry.localOffset >= 0,
              UInt64(entry.localOffset) + 30 <= fileSize else { return nil }
        guard let header = readAt(handle: handle, offset: UInt64(entry.localOffset), length: 30),
              ZipArchive.u32(header, 0) == 0x04034B50 else { return nil }
        let nameLen = ZipArchive.u16(header, 26)
        let extraLen = ZipArchive.u16(header, 28)
        let dataStart = UInt64(entry.localOffset) + 30 + UInt64(nameLen) + UInt64(extraLen)
        guard dataStart + UInt64(entry.compSize) <= fileSize else { return nil }
        guard let compressed = readAt(handle: handle, offset: dataStart, length: entry.compSize) else { return nil }
        let data: Data
        switch entry.method {
        case 0:
            data = compressed
        case 8:
            guard let inflated = ZipInflate.inflateRaw(compressed, expectedSize: entry.uncompSize,
                                                       maxFileBytes: ZipArchive.ZipLimits.ipa.perFile)
                    ?? ZipInflate.inflateZlib(compressed, expectedSize: entry.uncompSize,
                                              maxFileBytes: ZipArchive.ZipLimits.ipa.perFile) else { return nil }
            data = inflated
        default:
            return nil
        }
        guard data.count == entry.uncompSize, ZipArchive.crc32(data) == entry.crc else { return nil }
        return data
    }
}

private extension String {
    func dropSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}

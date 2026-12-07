// ZipArchive.swift
//
// BrewStore — ZIP reading for extension import (.zip and the payload of
// .crx files). Adapted from CookieScript's ZipExtractor (central-directory
// parsing, stored + deflate, CRC-32 checks, zip-slip rejection, size
// limits, ZIP64 extra field). The site-specific parts are gone: no
// Archives folder, no entry-point picking — this extracts every file into
// a destination folder and flattens a single top-level folder, so a zip
// whose extension sits one folder down still imports.
//
// Pure Foundation apart from ZipInflate (the CZlib wrapper), so the
// parsing can be host-tested on Linux with the ipeddle swiftc.
//
// BrewStore v1.0.1 — GPL-3.0.

import Foundation

/// ZIP reading + extraction for extension import.
enum ZipArchive {
    enum ZipError: LocalizedError {
        case notAZip
        case zip64EOCDNotSupported
        case unsupportedMethod(Int, String)
        case encrypted(String)
        case corrupt(String)
        case inflateFailed(String)
        case crcMismatch(String)
        case tooLarge(String, Int)
        case totalTooLarge(Int)

        var errorDescription: String? {
            switch self {
            case .notAZip: return "That file is not a .zip (no end-of-central-directory record)."
            case .zip64EOCDNotSupported: return "That .zip uses a ZIP64 end-of-central-directory record, which this app does not support."
            case .unsupportedMethod(let m, let p): return "Unsupported compression method \(m) in “\(p)” (only stored and deflate are supported)."
            case .encrypted(let p): return "“\(p)” is encrypted — encrypted zips are not supported."
            case .corrupt(let m): return "That .zip looks corrupt: \(m)."
            case .inflateFailed(let p): return "Could not inflate “\(p)”."
            case .crcMismatch(let p): return "“\(p)” failed its checksum — the zip may be damaged."
            case .tooLarge(let p, let limit): return "“\(p)” is too large to import (limit \(limit / 1_000_000) MB per file)."
            case .totalTooLarge(let limit): return "The whole archive is too large to import (limit \(limit / 1_000_000) MB total)."
            }
        }
    }

    struct Entry {
        let path: String        // sanitised, flattened relative path
        let method: Int         // 0 stored, 8 deflate
        let compressed: Data    // raw compressed bytes (stored == file bytes)
        let uncompressedSize: Int
        let crc: UInt32
    }

    static let maxFileBytes = 50_000_000
    static let maxTotalBytes = 100_000_000

    /// Size limits for a zip. `.strict` is the legacy behaviour for
    /// small extension/tweak zips; `.ipa` is for real sideloaded
    /// apps, whose main executable alone routinely exceeds 50 MB
    /// and whose total size routinely exceeds 100 MB.
    /// v1.0.1: signing used the strict limits for .ipa files, so
    /// every real app failed to parse with a misleading "not a
    /// valid zip archive" message.
    struct ZipLimits {
        var perFile: Int
        var total: Int
        static let strict = ZipLimits(perFile: 50_000_000, total: 100_000_000)
        static let ipa = ZipLimits(perFile: 500_000_000, total: 2_000_000_000)
    }

    // MARK: - Little-endian readers (internal so host tests can use them)

    static func u16(_ d: Data, _ o: Int) -> Int {
        guard o + 2 <= d.count else { return 0 }
        return Int(d[o]) | (Int(d[o + 1]) << 8)
    }

    static func u32(_ d: Data, _ o: Int) -> UInt32 {
        guard o + 4 <= d.count else { return 0 }
        return UInt32(d[o]) | (UInt32(d[o + 1]) << 8) | (UInt32(d[o + 2]) << 16) | (UInt32(d[o + 3]) << 24)
    }

    static func u64(_ d: Data, _ o: Int) -> UInt64 {
        guard o + 8 <= d.count else { return 0 }
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(d[o + i]) << (8 * i) }
        return v
    }

    // MARK: - CRC-32 (IEEE, as stored in zips)

    private static let crcTable: [UInt32] = {
        (0...255).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for b in data { crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFFFFFF
    }

    // MARK: - Path sanitising

    /// Returns a safe relative path, or nil to skip the entry.
    static func safePath(_ raw: String) -> String? {
        if raw.hasPrefix("/") || raw.hasPrefix("\\") { return nil }
        if raw.contains(":") { return nil } // drive letter / absolute Windows path
        if raw.hasPrefix("__MACOSX/") { return nil }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.isEmpty { return nil }
        if parts.contains("..") { return nil }
        if parts.count == 1, parts[0] == ".DS_Store" { return nil }
        if parts.contains(".DS_Store") && parts.last == ".DS_Store" { return nil }
        return parts.joined(separator: "/")
    }

    // MARK: - Parsing (central directory)

    /// Parse the zip and return its file entries (directories skipped).
    /// Nothing is written to disk here.
    /// `limits` defaults to `.strict` (legacy 50 MB / 100 MB caps);
    /// pass `.ipa` for real app archives.
    static func parse(zipData: Data, limits: ZipLimits = .strict) throws -> [Entry] {
        // Find the end-of-central-directory record: scan the last 64 KiB + 22.
        let scanStart = max(0, zipData.count - 65_557)
        var eocd = -1
        if zipData.count >= 22 {
            var i = zipData.count - 22
            while i >= scanStart {
                if u32(zipData, i) == 0x06054B50 { eocd = i; break }
                i -= 1
            }
        }
        guard eocd >= 0 else {
            throw ZipError.notAZip
        }
        var totalEntries64 = UInt64(u16(zipData, eocd + 10))
        var cdSize64 = UInt64(u32(zipData, eocd + 12))
        var cdOffset64 = UInt64(u32(zipData, eocd + 16))
        if totalEntries64 == 0xFFFF || cdSize64 == 0xFFFF_FFFF || cdOffset64 == 0xFFFF_FFFF {
            // ZIP64 EOCD: the real counts/offsets live in the ZIP64
            // EOCD record, pointed at by the locator record that sits
            // immediately before the plain EOCD.
            let locator = eocd - 20
            guard locator >= 0, u32(zipData, locator) == 0x07064B50 else {
                throw ZipError.zip64EOCDNotSupported
            }
            let zip64Offset = u64(zipData, locator + 8)
            guard zip64Offset <= UInt64(Int.max),
                  Int(zip64Offset) + 56 <= zipData.count,
                  u32(zipData, Int(zip64Offset)) == 0x06064B50 else {
                throw ZipError.zip64EOCDNotSupported
            }
            // Record layout: size u64 @+4, made-by u16 @+12,
            // needed u16 @+14, disk u32 @+16, cd-disk u32 @+20,
            // entries-on-disk u64 @+24, total entries u64 @+32,
            // cd size u64 @+40, cd offset u64 @+48.
            let rec = Int(zip64Offset)
            totalEntries64 = u64(zipData, rec + 32)
            cdSize64 = u64(zipData, rec + 40)
            cdOffset64 = u64(zipData, rec + 48)
        }
        guard totalEntries64 > 0, totalEntries64 <= UInt64(Int.max),
              cdSize64 <= UInt64(Int.max), cdOffset64 <= UInt64(Int.max),
              cdOffset64 + cdSize64 <= UInt64(zipData.count) else {
            throw ZipError.corrupt("central directory is outside the file")
        }
        let totalEntries = Int(totalEntries64)
        let cdOffset = Int(cdOffset64)

        var entries: [Entry] = []
        var totalUncompressed = 0
        var p = cdOffset
        for _ in 0..<totalEntries {
            guard p + 46 <= zipData.count, u32(zipData, p) == 0x02014B50 else {
                throw ZipError.corrupt("bad central-directory entry")
            }
            let flags = u16(zipData, p + 8)
            let method = u16(zipData, p + 10)
            let crc = u32(zipData, p + 16)
            var compSize = Int(u32(zipData, p + 20))
            var uncompSize = Int(u32(zipData, p + 24))
            let nameLen = u16(zipData, p + 28)
            let extraLen = u16(zipData, p + 30)
            let commentLen = u16(zipData, p + 32)
            var localOffset = Int(u32(zipData, p + 42))
            guard p + 46 + nameLen + extraLen + commentLen <= zipData.count else {
                throw ZipError.corrupt("central-directory entry overruns the file")
            }
            let nameData = zipData.subdata(in: (p + 46)..<(p + 46 + nameLen))
            // ZIP64 extra field 0x0001: u64 values in order, only for fields
            // that were 0xFFFFFFFF in the central directory.
            if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                var ep = p + 46 + nameLen
                let extraEnd = ep + extraLen
                while ep + 4 <= extraEnd {
                    let tag = u16(zipData, ep)
                    let size = u16(zipData, ep + 2)
                    if tag == 0x0001 {
                        var q = ep + 4
                        if uncompSize == 0xFFFF_FFFF { uncompSize = Int(u64(zipData, q)); q += 8 }
                        if compSize == 0xFFFF_FFFF { compSize = Int(u64(zipData, q)); q += 8 }
                        if localOffset == 0xFFFF_FFFF { localOffset = Int(u64(zipData, q)); q += 8 }
                        break
                    }
                    ep += 4 + size
                }
            }
            p += 46 + nameLen + extraLen + commentLen

            guard let rawName = String(data: nameData, encoding: .utf8) else { continue }
            if rawName.hasSuffix("/") { continue } // directory entry
            guard let path = safePath(rawName) else { continue } // zip-slip / junk
            guard (flags & 0x01) == 0 else { throw ZipError.encrypted(path) }
            guard method == 0 || method == 8 else { throw ZipError.unsupportedMethod(method, path) }
            guard uncompSize <= limits.perFile else { throw ZipError.tooLarge(path, limits.perFile) }
            totalUncompressed += uncompSize
            guard totalUncompressed <= limits.total else { throw ZipError.totalTooLarge(limits.total) }

            // Local header: data starts 30 bytes in + name + extra.
            guard localOffset + 30 <= zipData.count, u32(zipData, localOffset) == 0x04034B50 else {
                throw ZipError.corrupt("bad local header for “\(path)”")
            }
            let localNameLen = u16(zipData, localOffset + 26)
            let localExtraLen = u16(zipData, localOffset + 28)
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compSize <= zipData.count else {
                throw ZipError.corrupt("file data for “\(path)” overruns the zip")
            }
            entries.append(Entry(path: path, method: method,
                                 compressed: zipData.subdata(in: dataStart..<(dataStart + compSize)),
                                 uncompressedSize: uncompSize, crc: crc))
        }

        // Flatten: if every file sits under one single top-level folder, strip it.
        let firsts = entries.map { $0.path.split(separator: "/").first.map(String.init) ?? "" }
        if let top = firsts.first, !top.isEmpty, firsts.allSatisfy({ $0 == top }),
           entries.allSatisfy({ $0.path.contains("/") }) {
            entries = entries.map { e in
                Entry(path: String(e.path.dropFirst(top.count + 1)), method: e.method,
                      compressed: e.compressed, uncompressedSize: e.uncompressedSize, crc: e.crc)
            }
        }
        return entries
    }

    /// Decode one entry (stored = copy, deflate = native inflate) and
    /// verify its CRC-32. Throws on inflate failure or CRC mismatch.
    /// `maxFileBytes` defaults to the legacy 50 MB cap; callers
    /// handling real .ipa files pass `ZipLimits.ipa.perFile`.
    static func decode(_ entry: Entry, maxFileBytes: Int = maxFileBytes) throws -> Data {
        guard entry.uncompressedSize <= maxFileBytes else {
            throw ZipError.tooLarge(entry.path, maxFileBytes)
        }
        let data: Data
        switch entry.method {
        case 0:
            data = entry.compressed
        case 8:
            guard let inflated = ZipInflate.inflateRaw(entry.compressed, expectedSize: entry.uncompressedSize, maxFileBytes: maxFileBytes)
                    ?? ZipInflate.inflateZlib(entry.compressed, expectedSize: entry.uncompressedSize, maxFileBytes: maxFileBytes) else {
                throw ZipError.inflateFailed(entry.path)
            }
            data = inflated
        default:
            throw ZipError.unsupportedMethod(entry.method, entry.path)
        }
        guard data.count == entry.uncompressedSize, crc32(data) == entry.crc else {
            throw ZipError.crcMismatch(entry.path)
        }
        return data
    }

    /// Parse, decode (with CRC checks), and write every file under `to`.
    /// The destination is created if needed. On any failure nothing is
    /// cleaned up by this function — callers import into a staging folder
    /// they delete on failure, so a bad zip never leaves a half-extracted
    /// extension behind.
    static func extract(zipData: Data, to destination: URL) throws {
        let entries = try parse(zipData: zipData)
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for entry in entries {
            let data = try decode(entry)
            let dest = destination.appendingPathComponent(entry.path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
        }
    }
}

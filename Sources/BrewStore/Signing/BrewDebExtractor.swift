// BruDebExtractor.swift
//
// BrewStore — .deb payload extraction. Written for BrewStore v1.0.0
// (not a copy; the ar step ports Feather's AR reader — see BruAR —
// and the gzip/tar steps replace Feather's Decompression.swift,
// which needs SWCompression, a dependency BrewStore does not vendor).
//
// A .deb is an ar archive holding control.tar.* + data.tar.*.
// This extracts the data.tar.* payload into a directory the tweak
// handler then scans for dylibs / frameworks / bundles.
//
// Supported data payloads: data.tar (plain) and data.tar.gz
// (gzip via CZlib's raw inflate — gzip is a 10-byte header + raw
// deflate + 8-byte trailer, and the trailer's ISIZE gives the exact
// output size). NOT supported: data.tar.xz / .lzma / .bz2 — there
// is no xz/lzma/bzip2 decoder in BrewStore, so those fail plainly
// with unsupportedCompression instead of silently dropping the
// tweak. Most modern debs ship data.tar.gz or data.tar.xz; an
// xz-only .deb is reported, not faked.

import Foundation
import CZlib

enum BruDebExtractor {
    enum DebError: LocalizedError {
        case notADeb(String)
        case noDataPayload
        case unsupportedCompression(String)
        case extractionFailed(String)

        var errorDescription: String? {
            switch self {
            case .notADeb(let m): return "Not a .deb file: \(m)"
            case .noDataPayload: return "The .deb has no data.tar payload."
            case .unsupportedCompression(let m): return "Unsupported .deb compression: \(m)"
            case .extractionFailed(let m): return "Could not unpack the .deb: \(m)"
            }
        }
    }

    /// Extract the .deb's data.tar.* payload into a fresh directory
    /// under `workDir` and return it. `control.tar.*` is ignored
    /// here (the analyzer reads it separately when it needs the
    /// package description).
    static func extractDataTree(debURL: URL, workDir: URL) async throws -> URL {
        let fm = FileManager.default
        let ar: BruAR
        do {
            ar = try BruAR(with: debURL)
        } catch {
            throw DebError.notADeb(error.localizedDescription)
        }
        let members: [BruARFileModel]
        do {
            members = try await ar.extract()
        } catch {
            throw DebError.notADeb(error.localizedDescription)
        }
        guard let dataMember = members.first(where: { $0.name.hasPrefix("data.tar") }) else {
            throw DebError.noDataPayload
        }
        let tree = workDir.appendingPathComponent("deb-data-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tree, withIntermediateDirectories: true)
        let tarData: Data
        switch dataMember.name {
        case "data.tar":
            tarData = dataMember.content
        case "data.tar.gz":
            do {
                tarData = try gunzip(dataMember.content)
            } catch {
                throw DebError.extractionFailed("gzip payload: \(error.localizedDescription)")
            }
        default:
            throw DebError.unsupportedCompression(
                "\(dataMember.name) — BrewStore unpacks data.tar and data.tar.gz only; " +
                "xz / lzma / bzip2 payloads need a decoder BrewStore does not ship.")
        }
        do {
            try BruTarReader.extract(tarData: tarData, to: tree)
        } catch {
            throw DebError.extractionFailed(error.localizedDescription)
        }
        return tree
    }

    /// Read the .deb's control file (Package / Depends /
    /// Description) without unpacking the data payload. Returns
    /// lowercased field keys, or nil when there is no readable
    /// control.tar.* member.
    static func readControl(debURL: URL, workDir: URL) async -> [String: String]? {
        guard let ar = try? BruAR(with: debURL),
              let members = try? await ar.extract(),
              let controlMember = members.first(where: { $0.name.hasPrefix("control.tar") }) else {
            return nil
        }
        let tarData: Data
        switch controlMember.name {
        case "control.tar":
            tarData = controlMember.content
        case "control.tar.gz":
            guard let data = try? gunzip(controlMember.content) else { return nil }
            tarData = data
        default:
            return nil
        }
        let dir = workDir.appendingPathComponent("deb-control-\(UUID().uuidString)", isDirectory: true)
        guard (try? BruTarReader.extract(tarData: tarData, to: dir)) != nil else { return nil }
        let candidates = [dir.appendingPathComponent("control"), dir.appendingPathComponent("./control")]
        guard let controlURL = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let text = try? String(contentsOf: controlURL, encoding: .utf8) else { return nil }
        var fields: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { fields[key] = value }
        }
        return fields
    }

    /// Walk an extracted deb data tree, recording injectable items +
    /// their install paths (Feather's TweakAnalyzer._scanDebData).
    static func scanDataTree(_ root: URL) -> (paths: [String], dylibs: Int, frameworks: Int, bundles: Int, substrate: Bool) {
        let fm = FileManager.default
        var paths: [String] = []
        var dylibs = 0, frameworks = 0, bundles = 0
        var substrate = false

        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return ([], 0, 0, 0, false)
        }
        for case let url as URL in en {
            let ext = url.pathExtension.lowercased()
            let rel = url.path.replacingOccurrences(of: root.path + "/", with: "")
            switch ext {
            case "dylib":
                dylibs += 1
                paths.append("/" + rel)
                if rel.lowercased().contains("mobilesubstrate/dynamiclibraries") { substrate = true }
                en.skipDescendants()
            case "framework":
                frameworks += 1
                paths.append("/" + rel)
                en.skipDescendants()
            case "bundle":
                bundles += 1
                paths.append("/" + rel)
                en.skipDescendants()
            default:
                break
            }
        }
        return (paths, dylibs, frameworks, bundles, substrate)
    }

    // MARK: - gzip (CZlib raw inflate)

    /// Decompress one gzip member. Single-member only — a
    /// multi-member gzip is an error, not a silent partial result.
    static func gunzip(_ data: Data) throws -> Data {
        guard data.count >= 18,
              data[0] == 0x1f, data[1] == 0x8b, data[2] == 0x08 else {
            throw DebError.extractionFailed("not a gzip stream (bad magic/method)")
        }
        let flags = data[3]
        var pos = 10
        // FEXTRA
        if flags & 0x04 != 0 {
            guard pos + 2 <= data.count else { throw DebError.extractionFailed("truncated gzip header") }
            let xlen = Int(data[pos]) | (Int(data[pos + 1]) << 8)
            pos += 2 + xlen
        }
        // FNAME
        if flags & 0x08 != 0 {
            while pos < data.count, data[pos] != 0 { pos += 1 }
            pos += 1
        }
        // FCOMMENT
        if flags & 0x10 != 0 {
            while pos < data.count, data[pos] != 0 { pos += 1 }
            pos += 1
        }
        // FHCRC
        if flags & 0x02 != 0 { pos += 2 }
        guard pos < data.count - 8 else {
            throw DebError.extractionFailed("truncated gzip stream")
        }
        // ISIZE: uncompressed size mod 2^32, last 4 bytes, little-endian.
        let trailer = data.count - 4
        let outSize = Int(data[trailer]) | (Int(data[trailer + 1]) << 8)
            | (Int(data[trailer + 2]) << 16) | (Int(data[trailer + 3]) << 24)
        let deflateData = data.subdata(in: pos..<data.count - 8)
        var out = Data(count: outSize)
        let ok: Bool = out.withUnsafeMutableBytes { outPtr in
            deflateData.withUnsafeBytes { inPtr in
                guard let outBase = outPtr.baseAddress, let inBase = inPtr.baseAddress else { return false }
                var produced = 0
                let result = ck_inflate_raw(
                    inBase.assumingMemoryBound(to: UInt8.self), deflateData.count,
                    outBase.assumingMemoryBound(to: UInt8.self), outSize, &produced)
                return result == 1 && produced == outSize
            }
        }
        guard ok else {
            throw DebError.extractionFailed("gzip inflate failed")
        }
        return out
    }
}

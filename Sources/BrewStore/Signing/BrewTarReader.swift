// BruTarReader.swift
//
// BrewStore — minimal tar reader. Written for BrewStore v1.0.0
// (not a copy).
//
// Extracts ustar tar archives (the data.tar inside a .deb, after
// decompression) into a directory. Foundation only — no
// SWCompression, which Feather's Decompression.swift needs and
// BrewStore does not vendor. Only regular files and directories are
// materialised; symlinks, devices and pax extended headers are
// skipped (their content blocks are still consumed so offsets stay
// correct). Entries whose path would escape the destination
// ("../" or absolute paths) are skipped, never written.

import Foundation

enum BruTarReader {
    enum TarError: LocalizedError {
        case notATar(String)
        case truncated(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .notATar(let m): return "Not a tar archive: \(m)"
            case .truncated(let m): return "Truncated tar archive: \(m)"
            case .writeFailed(let m): return "Could not extract tar entry: \(m)"
            }
        }
    }

    /// True when the data looks like a tar (ustar magic at 257, or
    /// a plausible zero-block + name header for old v7 tars).
    static func looksLikeTar(_ data: Data) -> Bool {
        guard data.count >= 512 else { return false }
        let magic = data.subdata(in: 257..<262)
        if magic == Data("ustar".utf8) { return true }
        // Old v7 tar has no magic — accept a header with a plausible
        // octal size field and a null-terminated name.
        let sizeField = data.subdata(in: 124..<136)
        guard let sizeText = String(data: sizeField, encoding: .ascii)?
            .trimmingCharacters(in: CharacterSet(charactersIn: " \0")) else { return false }
        if sizeText.isEmpty { return false }
        return sizeText.allSatisfy { $0.isNumber || ("0"..."7").contains($0) }
    }

    /// Extract `tarData` into `directory` (created if needed).
    static func extract(tarData: Data, to directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var offset = 0
        var zeroBlocks = 0
        while offset + 512 <= tarData.count {
            let header = tarData.subdata(in: offset..<offset + 512)
            if header.allSatisfy({ $0 == 0 }) {
                zeroBlocks += 1
                if zeroBlocks >= 2 { break }
                offset += 512
                continue
            }
            zeroBlocks = 0
            guard let name = headerName(header) else {
                throw TarError.notATar("bad header at offset \(offset)")
            }
            let size = headerOctal(header, at: 124, length: 12)
            let typeflag = header[156]
            let dataStart = offset + 512
            let dataEnd = dataStart + size
            guard dataEnd <= tarData.count else {
                throw TarError.truncated("entry \(name) runs past the end")
            }
            if typeflag == UInt8(ascii: "0") || typeflag == 0 || typeflag == UInt8(ascii: "7") {
                // Regular file.
                guard let dest = safeDestination(directory: directory, name: name) else {
                    // Path would escape the destination — skip it.
                    offset = dataStart + ((size + 511) / 512) * 512
                    continue
                }
                do {
                    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try tarData.subdata(in: dataStart..<dataEnd).write(to: dest, options: .atomic)
                } catch {
                    throw TarError.writeFailed(name)
                }
            } else if typeflag == UInt8(ascii: "5") {
                // Directory.
                if let dest = safeDestination(directory: directory, name: name) {
                    try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
                }
            }
            // Anything else (symlink, device, pax 'x'/'g', longname
            // 'L'/'K') is skipped — its data blocks are consumed
            // below so the next header is found correctly.
            offset = dataStart + ((size + 511) / 512) * 512
        }
    }

    // MARK: - Header parsing

    private static func headerName(_ header: Data) -> String? {
        // name (0..<100) + prefix (345..<500, ustar).
        let nameBytes = header.subdata(in: 0..<100)
        let prefixBytes = header.subdata(in: 345..<500)
        func cString(_ data: Data) -> String {
            let end = data.firstIndex(of: 0) ?? data.endIndex
            return String(decoding: data[..<end], as: UTF8.self)
        }
        let name = cString(nameBytes)
        let prefix = cString(prefixBytes)
        if name.isEmpty { return nil }
        return prefix.isEmpty ? name : prefix + "/" + name
    }

    private static func headerOctal(_ header: Data, at start: Int, length: Int) -> Int {
        let field = header.subdata(in: start..<start + length)
        guard let text = String(data: field, encoding: .ascii)?
            .trimmingCharacters(in: CharacterSet(charactersIn: " \0")) else { return 0 }
        return Int(text, radix: 8) ?? 0
    }

    /// Destination for a tar entry name, or nil when the name would
    /// escape `directory` (absolute path or ".." component).
    private static func safeDestination(directory: URL, name: String) -> URL? {
        let cleaned = name.replacingOccurrences(of: "\\", with: "/")
        if cleaned.hasPrefix("/") { return nil }
        let parts = cleaned.split(separator: "/").map(String.init)
        if parts.contains("..") { return nil }
        var dest = directory
        for part in parts where !part.isEmpty && part != "." {
            dest = dest.appendingPathComponent(part)
        }
        return dest
    }
}

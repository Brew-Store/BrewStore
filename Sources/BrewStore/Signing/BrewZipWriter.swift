// BruZipWriter.swift
//
// BrewStore — minimal stored-only ZIP writer. Written for BrewStore
// v1.0.0 (not a copy).
//
// BrewStore can READ zips (ZipArchive, stored + deflate) but has no
// zip writer — CZlib only exposes inflate. A signed IPA must be
// re-packed after signing, so this writer stores entries uncompressed
// (method 0, valid ZIP; installers accept stored entries, the file is
// just larger than a deflated one). CRC-32 is computed here with a
// runtime-built table (no static literal table, per BUILD-NOTES.md).

import Foundation

enum BruZipWriter {
    enum ZipWriteError: LocalizedError {
        case unreadableFile(String)
        var errorDescription: String? {
            switch self {
            case .unreadableFile(let p): return "Could not read “\(p)” while packing the signed IPA."
            }
        }
    }

    /// Pack every file under `root` (recursively) into a zip at `output`,
    /// storing each file uncompressed. Directory entries are not written;
    /// paths are stored relative to `root` with "/" separators.
    static func writeZip(of root: URL, to output: URL) throws {
        let fm = FileManager.default
        var files: [String] = []
        if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let url as URL in enumerator {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { continue }
                let rel = url.path.dropFirst(root.path.count + 1)
                files.append(String(rel))
            }
        }
        files.sort()
        var out = Data()
        var central: [(path: String, crc: UInt32, size: UInt32, offset: UInt32)] = []
        for rel in files {
            let fileURL = root.appendingPathComponent(rel)
            guard let data = try? Data(contentsOf: fileURL) else {
                throw ZipWriteError.unreadableFile(rel)
            }
            let crc = crc32(data)
            let offset = UInt32(out.count)
            let nameData = Data(rel.utf8)
            // Local file header
            out.append(contentsOf: u32le(0x04034B50))
            out.append(contentsOf: u16le(20)) // version needed
            out.append(contentsOf: u16le(0x0800)) // UTF-8 flag
            out.append(contentsOf: u16le(0)) // method: stored
            out.append(contentsOf: u16le(0)) // mod time
            out.append(contentsOf: u16le(0)) // mod date
            out.append(contentsOf: u32le(crc))
            out.append(contentsOf: u32le(UInt32(data.count)))
            out.append(contentsOf: u32le(UInt32(data.count)))
            out.append(contentsOf: u16le(UInt16(nameData.count)))
            out.append(contentsOf: u16le(0)) // extra length
            out.append(nameData)
            out.append(data)
            central.append((rel, crc, UInt32(data.count), offset))
        }
        let cdOffset = UInt32(out.count)
        for entry in central {
            let nameData = Data(entry.path.utf8)
            out.append(contentsOf: u32le(0x02014B50))
            out.append(contentsOf: u16le(20)) // version made by
            out.append(contentsOf: u16le(20)) // version needed
            out.append(contentsOf: u16le(0x0800))
            out.append(contentsOf: u16le(0))
            out.append(contentsOf: u16le(0))
            out.append(contentsOf: u16le(0))
            out.append(contentsOf: u32le(entry.crc))
            out.append(contentsOf: u32le(entry.size))
            out.append(contentsOf: u32le(entry.size))
            out.append(contentsOf: u16le(UInt16(nameData.count)))
            out.append(contentsOf: u16le(0))
            out.append(contentsOf: u16le(0))
            out.append(contentsOf: u16le(0))
            out.append(contentsOf: u16le(0))
            out.append(contentsOf: u32le(0))
            out.append(contentsOf: u32le(entry.offset))
            out.append(nameData)
        }
        let cdSize = UInt32(out.count) - cdOffset
        out.append(contentsOf: u32le(0x06054B50))
        out.append(contentsOf: u16le(0))
        out.append(contentsOf: u16le(0))
        out.append(contentsOf: u16le(UInt16(central.count)))
        out.append(contentsOf: u16le(UInt16(central.count)))
        out.append(contentsOf: u32le(cdSize))
        out.append(contentsOf: u32le(cdOffset))
        out.append(contentsOf: u16le(0))
        try out.write(to: output, options: .atomic)
    }

    // MARK: - Helpers (host-testable, Foundation only)

    static func crc32(_ data: Data) -> UInt32 {
        var table: [UInt32] = []
        table.reserveCapacity(256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            table.append(c)
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func u16le(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]
    }

    private static func u32le(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }
}

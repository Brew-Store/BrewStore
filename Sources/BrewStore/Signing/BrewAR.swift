// BruAR.swift
//
// BrewStore — .deb (ar archive) reader. Ported from Feather's
// Utilities/ARDecompression/AR.swift + Models/ARFileModel.swift
// (GPL-3.0, credit Feather — the AR reader itself is credited to
// nekohaxx / SwiftAR in Feather's header), renamed AR -> BruAR,
// ARFileModel -> BruARFileModel, ARError -> BruARError. Foundation
// only.
//
// A .deb is an ar archive holding control.tar.* + data.tar.*. This
// reads the ar members; decompression / tar extraction live in
// BruDebExtractor (BruTweakHandler.swift) because Feather's
// Decompression.swift needs SWCompression, which BrewStore does not
// vendor — gzip + plain tar are handled with CZlib + a small tar
// reader instead, and xz/lzma/bzip2 members fail plainly.

import Foundation

struct BruARFileModel {
    var name: String
    var modificationDate: Date
    var ownerId: Int
    var groupId: Int
    var mode: Int
    var size: Int
    var content: Data
}

enum BruARError: Error {
    case badArchive(String)
}

final class BruAR: NSObject {
    private var _data: Data

    init(with url: URL) throws {
        self._data = try Data(contentsOf: url)
        super.init()
    }

    init(data: Data) {
        self._data = data
        super.init()
    }

    func extract() async throws -> [BruARFileModel] {
        guard _data.count >= 8,
              [UInt8](_data.subdata(in: 0..<8)) == [0x21, 0x3c, 0x61, 0x72, 0x63, 0x68, 0x3e, 0x0a] else {
            throw BruARError.badArchive("Invalid magic")
        }

        let data = _data.subdata(in: 8..<_data.endIndex)

        var offset = 0
        var files: [BruARFileModel] = []
        while offset < data.count {
            let fileInfo = try _getFileInfo(data, offset)
            files.append(fileInfo)
            offset += fileInfo.size + 60
            offset += offset % 2
        }
        return files
    }

    private func _getFileInfo(_ data: Data, _ offset: Int) throws -> BruARFileModel {
        guard offset + 60 <= data.count else {
            throw BruARError.badArchive("Truncated member header")
        }
        let size = Int(_removePadding(String(data: data.subdata(in: offset+48..<offset+48+10), encoding: .ascii) ?? "0")) ?? 0
        if size < 1 {
            throw BruARError.badArchive("Invalid size")
        }

        let name = _removePadding(String(data: data.subdata(in: offset..<offset+16), encoding: .ascii) ?? "")
        guard !name.isEmpty else {
            throw BruARError.badArchive("Invalid name")
        }
        guard offset + 60 + size <= data.count else {
            throw BruARError.badArchive("Truncated member data")
        }

        return BruARFileModel(
            name: name,
            modificationDate: NSDate(timeIntervalSince1970: Double(_removePadding(String(data: data.subdata(in: offset+16..<offset+16+12), encoding: .ascii) ?? "0")) ?? 0) as Date,
            ownerId: Int(_removePadding(String(data: data.subdata(in: offset+28..<offset+28+6), encoding: .ascii) ?? "0")) ?? 0,
            groupId: Int(_removePadding(String(data: data.subdata(in: offset+34..<offset+34+6), encoding: .ascii) ?? "0")) ?? 0,
            mode: Int(_removePadding(String(data: data.subdata(in: offset+40..<offset+40+8), encoding: .ascii) ?? "0")) ?? 0,
            size: size,
            content: data.subdata(in: offset+60..<offset+60+size)
        )
    }

    private func _removePadding(_ paddedString: String) -> String {
        let data = paddedString.data(using: .utf8)!

        guard let firstNonSpaceIndex = data.firstIndex(of: UInt8(ascii: " ")) else {
            return paddedString
        }

        let actualData = data[..<firstNonSpaceIndex]
        return String(data: actualData, encoding: .utf8) ?? paddedString
    }
}

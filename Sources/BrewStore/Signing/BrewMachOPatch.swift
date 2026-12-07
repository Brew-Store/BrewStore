// BrewMachOPatch.swift
//
// BrewStore — Mach-O SDK patcher (v1.0.8). Foundation only, so the host
// test compiles this file standalone.
//
// A Swift reimplementation of Feather/RyukSign's Mach-O SDK patch
// (GPL-3.0, RyukSign/Utilities/MachO/MachOUtils.m — LCPatchMachOForSDK26
// and LCPatchMachOForIPhoneDuo, via PatchMachOSDK / PatchMachOAtOffset),
// written from that file's behaviour rather than copied: the patch
// itself is three lines of logic (find the first LC_BUILD_VERSION or
// LC_VERSION_MIN_IPHONEOS load command in each slice and rewrite its
// `sdk` field), and the surrounding bounds checks are BrewStore's own
// (BruMachOReader-style, returning messages instead of trapping).
// Credit: Feather / Samara M; the LiveContainer commit the ObjC cites
// (3a029b6bb36c11cc05784a8840d41c7e46af1540, Apache-2.0) is the origin
// of the SDK-rewrite idea.
//
// What the two patches do (verified against MachOUtils.m):
//   SDK26 (supportLiquidGlass): set the SDK to 26.0 (0x1A0000),
//     unconditionally — a binary built against a newer SDK is
//     lowered to 26.0 so iOS treats it as a Liquid Glass-era app.
//   iPhone Duo (supportIPhoneDuo): set the SDK to 27.1 (0x1B0100),
//     but ONLY when the current SDK is lower (raiseOnly) — a binary
//     already at 27.1+ is left alone and reported, not rewritten.
// Both apply to the main executable only (Feather's SigningHandler
// patches Bundle.executableURL, not extensions or dylibs), and the
// Duo patch runs AFTER the Liquid Glass patch (Feather's order —
// Liquid Glass lowers to 26.0, Duo then raises to 27.1).
//
// Engine-independent: the patch runs in BruSignEngine.applyOptions
// BEFORE signing, so zsign signs the patched binary. The stale _CodeSignature is
// removed before the patch, so no stale signature survives it.

import Foundation

/// Which SDK patch to apply. Mirrors Feather's two entry points.
enum BruMachOPatchKind {
    /// Feather's LCPatchMachOForSDK26: SDK → 26.0, always.
    case sdk26
    /// Feather's LCPatchMachOForIPhoneDuo: SDK → 27.1, only if lower.
    case iphoneDuo

    var sdk: UInt32 {
        switch self {
        case .sdk26: return 0x1A0000
        case .iphoneDuo: return 0x1B0100
        }
    }

    var raiseOnly: Bool {
        switch self {
        case .sdk26: return false
        case .iphoneDuo: return true
        }
    }

    var label: String {
        switch self {
        case .sdk26: return "Liquid Glass (SDK 26.0)"
        case .iphoneDuo: return "iPhone Duo (SDK 27.1)"
        }
    }
}

enum BruMachOPatch {
    static let lcBuildVersion: UInt32 = 0x32
    static let lcVersionMinIPhoneOS: UInt32 = 0x24
    static let mhMagic64: UInt32 = 0xfeedfacf
    /// FAT_CIGAM as read little-endian (fat headers are big-endian).
    static let fatCigamLE: UInt32 = 0xbebafeca
    static let machHeader64Size = 32

    /// Patch the SDK field of every slice in `data`, in place.
    /// Returns one Feather-style message per slice
    /// ("Slice 0: Patched SDK to 26.0", "Slice 0: SDK already 27.1",
    /// "Slice 0: No SDK version load command found", …), or a single
    /// "Unsupported binary format" message when the data is not a
    /// 64-bit Mach-O or fat binary. Malformed input is reported,
    /// never trapped: a slice whose header or load commands run past
    /// the end of the file yields an error message for that slice.
    @discardableResult
    static func patchSDK(in data: inout Data, kind: BruMachOPatchKind) -> [String] {
        guard data.count >= 4 else { return ["Unsupported binary format"] }
        let magic = readU32LE(data, at: 0) ?? 0
        if magic == mhMagic64 {
            return [patchSlice(in: &data, offset: 0, index: 0, kind: kind)]
        }
        if magic == fatCigamLE {
            guard data.count >= 8, let nfat = readU32BE(data, at: 4) else {
                return ["Unsupported binary format"]
            }
            var out: [String] = []
            let available = (data.count - 8) / 20
            for i in 0..<Int(min(nfat, UInt32(available))) {
                let entry = 8 + i * 20
                guard let offset = readU32BE(data, at: entry + 8) else {
                    out.append("Slice \(i): Invalid offset or truncated header")
                    continue
                }
                out.append(patchSlice(in: &data, offset: Int(offset), index: UInt32(i), kind: kind))
            }
            return out
        }
        return ["Unsupported binary format"]
    }

    /// Read a file, patch it in place (same inode — permissions and
    /// the executable bit survive, unlike an atomic replace), and
    /// return the per-slice messages. Throws only on I/O failure.
    @discardableResult
    static func patchSDKFile(at url: URL, kind: BruMachOPatchKind) throws -> [String] {
        var data = try Data(contentsOf: url)
        let messages = patchSDK(in: &data, kind: kind)
        try data.write(to: url)
        return messages
    }

    /// The SDK value of every slice (nil when a slice has no SDK load
    /// command, empty when the data is not a Mach-O at all). Used by
    /// the host test to read the patched artefact back.
    static func sdkValues(in data: Data) -> [UInt32?] {
        guard data.count >= 4 else { return [] }
        let magic = readU32LE(data, at: 0) ?? 0
        var offsets: [Int] = []
        if magic == mhMagic64 {
            offsets = [0]
        } else if magic == fatCigamLE {
            guard let nfat = readU32BE(data, at: 4) else { return [] }
            let available = (data.count - 8) / 20
            for i in 0..<Int(min(nfat, UInt32(available))) {
                if let offset = readU32BE(data, at: 8 + i * 20 + 8) {
                    offsets.append(Int(offset))
                }
            }
        } else {
            return []
        }
        return offsets.map { sdkValue(in: data, sliceOffset: $0) }
    }

    // MARK: - Internals

    /// The first SDK field found in one slice's load commands, or nil.
    private static func sdkValue(in data: Data, sliceOffset: Int) -> UInt32? {
        guard
            sliceOffset >= 0,
            sliceOffset + machHeader64Size <= data.count,
            readU32LE(data, at: sliceOffset) == mhMagic64,
            let ncmds = readU32LE(data, at: sliceOffset + 16)
        else { return nil }
        var cursor = sliceOffset + machHeader64Size
        for _ in 0..<ncmds {
            guard
                let cmd = readU32LE(data, at: cursor),
                let cmdSize = readU32LE(data, at: cursor + 4),
                cmdSize >= 8,
                cursor + Int(cmdSize) <= data.count
            else { return nil }
            if cmd == lcBuildVersion, cmdSize >= 24 {
                return readU32LE(data, at: cursor + 16)
            }
            if cmd == lcVersionMinIPhoneOS, cmdSize >= 16 {
                return readU32LE(data, at: cursor + 12)
            }
            cursor += Int(cmdSize)
        }
        return nil
    }

    private static func patchSlice(
        in data: inout Data, offset: Int, index: UInt32, kind: BruMachOPatchKind
    ) -> String {
        let sdk = kind.sdk
        guard offset >= 0, offset + machHeader64Size <= data.count else {
            return "Slice \(index): Invalid offset or truncated header"
        }
        guard readU32LE(data, at: offset) == mhMagic64 else {
            return "Slice \(index): Unsupported or non-64-bit Mach-O"
        }
        guard let ncmds = readU32LE(data, at: offset + 16) else {
            return "Slice \(index): Invalid offset or truncated header"
        }
        var cursor = offset + machHeader64Size
        for _ in 0..<ncmds {
            guard cursor + 8 <= data.count,
                  let cmd = readU32LE(data, at: cursor),
                  let cmdSize = readU32LE(data, at: cursor + 4)
            else {
                return "Slice \(index): Load command exceeds file size"
            }
            guard cmdSize >= 8, cursor + Int(cmdSize) <= data.count else {
                return "Slice \(index): Malformed load command"
            }
            var fieldOffset: Int?
            if cmd == lcBuildVersion, cmdSize >= 24 {
                fieldOffset = cursor + 16
            } else if cmd == lcVersionMinIPhoneOS, cmdSize >= 16 {
                fieldOffset = cursor + 12
            }
            if let fieldOffset {
                let current = readU32LE(data, at: fieldOffset) ?? 0
                if kind.raiseOnly, current >= sdk {
                    return "Slice \(index): SDK already \(current >> 16).\((current >> 8) & 0xFF)"
                }
                writeU32LE(sdk, into: &data, at: fieldOffset)
                return "Slice \(index): Patched SDK to \(sdk >> 16).\((sdk >> 8) & 0xFF)"
            }
            cursor += Int(cmdSize)
        }
        return "Slice \(index): No SDK version load command found"
    }

    private static func readU32LE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let b = data.startIndex + offset
        return UInt32(data[b]) | (UInt32(data[b + 1]) << 8)
            | (UInt32(data[b + 2]) << 16) | (UInt32(data[b + 3]) << 24)
    }

    private static func readU32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let b = data.startIndex + offset
        return (UInt32(data[b]) << 24) | (UInt32(data[b + 1]) << 16)
            | (UInt32(data[b + 2]) << 8) | UInt32(data[b + 3])
    }

    private static func writeU32LE(_ value: UInt32, into data: inout Data, at offset: Int) {
        guard offset >= 0, offset + 4 <= data.count else { return }
        let b = data.startIndex + offset
        data[b] = UInt8(value & 0xFF)
        data[b + 1] = UInt8((value >> 8) & 0xFF)
        data[b + 2] = UInt8((value >> 16) & 0xFF)
        data[b + 3] = UInt8((value >> 24) & 0xFF)
    }
}

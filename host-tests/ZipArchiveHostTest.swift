// ZipArchiveHostTest.swift
//
// BrewStore v1.0.1 host test — ZipArchive limits + ZIP64 EOCD.
//
// Covers the v1.0.1 signing bug: real sideloaded apps exceed the
// legacy 50 MB-per-file / 100 MB-total caps, and ZipArchive.parse
// used to fail them — with the call site then reporting every such
// app as "not a valid zip archive".
//
// Run (from host-tests/): ./run-host-tests.sh
// (run-host-tests.sh compiles the REAL ZipArchive.swift +
// ZipInflate.swift against the CZlib C target, so deflate decode is
// the real native inflate, not a stub. Compiled with -O: the CRC-32
// loops over the 60 MB / 120 MB fixtures are slow at -O0.)
//
// Foundation only.

import Foundation

var passed = 0
var failed = 0
var total = 0

func check(_ label: String, _ condition: @autoclosure () -> Bool) {
    total += 1
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(label)")
    }
}

// MARK: - Minimal zip writer (stored / deflate / bzip2 entries, optional ZIP64 EOCD)

func le16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
func le32(_ v: UInt32) -> Data {
    Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
}
func le64(_ v: UInt64) -> Data { Data((0..<8).map { UInt8((v >> (8 * $0)) & 0xFF) }) }

struct TestEntry {
    var path: String
    var method: Int        // 0 stored, 8 deflate, 12 bzip2
    var plain: Data        // uncompressed bytes
    var compressed: Data   // payload bytes as stored in the zip
    var crc: UInt32
}

func storedEntry(_ path: String, _ plain: Data) -> TestEntry {
    TestEntry(path: path, method: 0, plain: plain, compressed: plain, crc: ZipArchive.crc32(plain))
}

func buildZip(_ entries: [TestEntry], zip64EOCD: Bool = false, zip64SentinelOnly: Bool = false) -> Data {
    var out = Data()
    var centrals: [(offset: Int, entry: TestEntry)] = []
    for e in entries {
        let name = Data(e.path.utf8)
        centrals.append((out.count, e))
        out += le32(0x04034B50) + le16(20) + le16(0) + le16(e.method) + le16(0) + le16(0)
        out += le32(e.crc) + le32(UInt32(e.compressed.count)) + le32(UInt32(e.plain.count))
        out += le16(name.count) + le16(0) + name + e.compressed
    }
    let cdOffset = out.count
    for (off, e) in centrals {
        let name = Data(e.path.utf8)
        out += le32(0x02014B50) + le16(20) + le16(20) + le16(0) + le16(e.method) + le16(0) + le16(0)
        out += le32(e.crc) + le32(UInt32(e.compressed.count)) + le32(UInt32(e.plain.count))
        out += le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(UInt32(off)) + name
    }
    let cdSize = out.count - cdOffset
    if zip64EOCD {
        // ZIP64 EOCD record (56 bytes) + locator (20 bytes) before the EOCD.
        let zip64Offset = out.count
        out += le32(0x06064B50) + le64(44) + le16(45) + le16(45) + le32(0) + le32(0)
        out += le64(UInt64(centrals.count)) + le64(UInt64(centrals.count))
        out += le64(UInt64(cdSize)) + le64(UInt64(cdOffset))
        out += le32(0x07064B50) + le32(0) + le64(UInt64(zip64Offset)) + le32(1)
        out += le32(0x06054B50) + le16(0) + le16(0) + le16(0xFFFF) + le16(0xFFFF)
        out += le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF) + le16(0)
    } else if zip64SentinelOnly {
        // EOCD claims ZIP64 values but no ZIP64 record/locator exists.
        out += le32(0x06054B50) + le16(0) + le16(0) + le16(0xFFFF) + le16(0xFFFF)
        out += le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF) + le16(0)
    } else {
        out += le32(0x06054B50) + le16(0) + le16(0) + le16(centrals.count) + le16(centrals.count)
        out += le32(UInt32(cdSize)) + le32(UInt32(cdOffset)) + le16(0)
    }
    return out
}

// MARK: - Fixtures

let smallPlist = Data("<?xml version=\"1.0\"?><plist><dict></dict></plist>".utf8)
let smallZip = buildZip([
    storedEntry("Payload/Small.app/Info.plist", smallPlist),
    storedEntry("Payload/Small.app/Small", Data("tiny executable".utf8)),
])

// 60 MB single stored file (exceeds the strict 50 MB per-file cap).
let bigPlain = Data(repeating: 0xAB, count: 60_000_000)
let bigOneFileZip = buildZip([storedEntry("Payload/Big.app/Big", bigPlain)])

// 3 x 40 MB = 120 MB total (exceeds the strict 100 MB total cap,
// no single file over the per-file cap).
let chunkPlain = Data(repeating: 0xCD, count: 40_000_000)
let bigTotalZip = buildZip([
    storedEntry("Payload/Big.app/Part1", chunkPlain),
    storedEntry("Payload/Big.app/Part2", chunkPlain),
    storedEntry("Payload/Big.app/Part3", chunkPlain),
])

// Deflated small entry. Compressed bytes produced with Python zlib
// (raw deflate, level 9) from "Hello, BrewStore deflate round-trip! " x4
// (148 bytes, CRC-32 0x80f523ba). NOTE: the rename BruStore -> BrewStore
// changed the plain text from 144 bytes (CRC 0x7417ad8c) to 148 bytes;
// the payload + CRC below were regenerated to match (2026-12-06).
let deflatePlain = Data(String(repeating: "Hello, BrewStore deflate round-trip! ", count: 4).utf8)
let deflateCompressed = Data(base64Encoded: "80jNycnXUXAqSi0PLskvSlVISU3LSSxJVSjKL81L0S0pyixQVPCgryIA=")!
let deflateZip = buildZip([
    TestEntry(path: "Payload/Deflate.app/Info.plist", method: 8,
              plain: deflatePlain, compressed: deflateCompressed, crc: 0x80f523ba),
])

let zip64Zip = buildZip([
    storedEntry("Payload/Small.app/Info.plist", smallPlist),
    storedEntry("Payload/Small.app/Small", Data("tiny executable".utf8)),
], zip64EOCD: true)

let zip64BrokenZip = buildZip([
    storedEntry("Payload/Small.app/Info.plist", smallPlist),
], zip64SentinelOnly: true)

let bzip2Zip = buildZip([
    TestEntry(path: "Payload/Bzip.app/Bzip", method: 12,
              plain: Data("x".utf8), compressed: Data("x".utf8), crc: ZipArchive.crc32(Data("x".utf8))),
])

// MARK: - Tests: small archive under strict limits (legacy behaviour)

do {
    let entries = try ZipArchive.parse(zipData: smallZip)
    check("small zip parses under strict limits", entries.count == 2)
    let decoded = try ZipArchive.decode(entries[0])
    check("small stored entry decodes", decoded == smallPlist)
} catch {
    check("small zip parses under strict limits", false)
    check("small stored entry decodes", false)
}

// MARK: - Tests: 60 MB single file

do {
    _ = try ZipArchive.parse(zipData: bigOneFileZip)
    check("60MB single file FAILS under strict limits", false)
} catch let e as ZipArchive.ZipError {
    check("60MB single file FAILS under strict limits", {
        if case .tooLarge = e { return true } else { return false }
    }())
    check("60MB strict error names the 50 MB per-file limit",
          e.localizedDescription.contains("limit 50 MB per file"))
} catch {
    check("60MB single file FAILS under strict limits", false)
    check("60MB strict error names the 50 MB per-file limit", false)
}

do {
    let entries = try ZipArchive.parse(zipData: bigOneFileZip, limits: .ipa)
    check("60MB single file PARSES under .ipa limits", entries.count == 1)
    let decoded = try ZipArchive.decode(entries[0], maxFileBytes: ZipArchive.ZipLimits.ipa.perFile)
    check("60MB stored entry decodes under .ipa limits", decoded == bigPlain)
} catch {
    check("60MB single file PARSES under .ipa limits", false)
    check("60MB stored entry decodes under .ipa limits", false)
}

do {
    let entries = try ZipArchive.parse(zipData: bigOneFileZip, limits: .ipa)
    _ = try ZipArchive.decode(entries[0]) // default = strict 50 MB
    check("60MB decode FAILS under strict decode limit", false)
} catch {
    check("60MB decode FAILS under strict decode limit",
          error.localizedDescription.contains("limit 50 MB per file"))
}

// MARK: - Tests: 120 MB total

do {
    _ = try ZipArchive.parse(zipData: bigTotalZip)
    check("120MB total FAILS under strict limits", false)
} catch let e as ZipArchive.ZipError {
    check("120MB total FAILS under strict limits", {
        if case .totalTooLarge = e { return true } else { return false }
    }())
    check("120MB strict error names the total limit, not per-file",
          e.localizedDescription.contains("limit 100 MB total")
            && !e.localizedDescription.contains("per file"))
} catch {
    check("120MB total FAILS under strict limits", false)
    check("120MB strict error names the total limit, not per-file", false)
}

do {
    let entries = try ZipArchive.parse(zipData: bigTotalZip, limits: .ipa)
    check("120MB total PARSES under .ipa limits", entries.count == 3)
} catch {
    check("120MB total PARSES under .ipa limits", false)
}

// MARK: - Tests: deflate decode through the real CZlib inflate

do {
    let entries = try ZipArchive.parse(zipData: deflateZip)
    check("deflated zip parses", entries.count == 1)
    let decoded = try ZipArchive.decode(entries[0])
    check("deflated entry decodes to exact bytes", decoded == deflatePlain)
} catch {
    check("deflated zip parses", false)
    check("deflated entry decodes to exact bytes", false)
}

// MARK: - Tests: ZIP64 EOCD

do {
    let entries = try ZipArchive.parse(zipData: zip64Zip)
    check("ZIP64 EOCD archive parses", entries.count == 2)
} catch {
    check("ZIP64 EOCD archive parses", false)
}

do {
    _ = try ZipArchive.parse(zipData: zip64BrokenZip)
    check("ZIP64 sentinel without record throws zip64 error", false)
} catch let e as ZipArchive.ZipError {
    check("ZIP64 sentinel without record throws zip64 error", {
        if case .zip64EOCDNotSupported = e { return true } else { return false }
    }())
} catch {
    check("ZIP64 sentinel without record throws zip64 error", false)
}

// MARK: - Tests: bzip2 still rejected, naming the method

do {
    _ = try ZipArchive.parse(zipData: bzip2Zip)
    check("bzip2 entry FAILS with method named", false)
} catch {
    check("bzip2 entry FAILS with method named",
          error.localizedDescription.contains("12"))
}

// MARK: - Summary

print("ZipArchiveHostTest: \(passed) passed, \(failed) failed (of \(total))")
if failed > 0 { exit(1) }

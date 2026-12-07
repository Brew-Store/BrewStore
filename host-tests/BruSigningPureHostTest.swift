// BruSigningPureHostTest.swift
//
// BrewStore — host test for the pure-Swift signing helpers:
// BruInfoPlistPlan, BruAR, BruTarReader, BruMachOReader.
// Plain swiftc, Foundation only (+ the test-only SwiftUI stub, see
// SwiftUIStub.swift — BruModels.swift imports SwiftUI for Color,
// which does not exist on Linux).
//
// Run (from host-tests/): ./run-host-tests.sh
// (run-host-tests.sh copies this file to main.swift for the compile:
// swiftc only allows top-level code in a file named main.swift.)
//
// Checks:
//   1. BruInfoPlistPlan managed changes + removals + user overrides
//      (overrides win) + user removals, applied to a dictionary.
//   2. BruAR extracts a synthetic ar archive (.deb member layout).
//   3. BruTarReader extracts a synthetic tar, skips path-traversal
//      entries, and rejects non-tar data via looksLikeTar.
//   4. BruMachOReader reads LC_LOAD_DYLIB paths from a synthetic
//      64-bit Mach-O and returns [] for non-Mach-O data.

import Foundation

var passed = 0
var failed = 0

func check(_ name: String, _ condition: Bool) {
    if condition {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(name)")
    }
}

func checkEqual<T: Equatable>(_ name: String, _ lhs: T, _ rhs: T) {
    check(name, lhs == rhs)
}

// MARK: - 1. BruInfoPlistPlan

var planOptions = BruSigningOptions.default
planOptions.appName = "New Name"
planOptions.appVersion = "2.0"
planOptions.appIdentifier = "com.example.new"
planOptions.fileSharing = true
planOptions.itunesFileSharing = true
planOptions.proMotion = true
planOptions.gameMode = true
planOptions.ipadFullscreen = true
planOptions.appAppearance = .dark
planOptions.minimumAppRequirement = .ios15
planOptions.removeURLScheme = true
planOptions.supportLiquidGlass = true
planOptions.infoPlistOverrides = ["CFBundleDisplayName": "Override Wins", "CustomKey": "CustomValue"]
planOptions.infoPlistRemovals = ["OldKey"]

let changes = BruInfoPlistPlan.managedChanges(for: planOptions)
checkEqual("plan: display name", changes["CFBundleDisplayName"] as? String, "New Name")
checkEqual("plan: bundle name", changes["CFBundleName"] as? String, "New Name")
checkEqual("plan: version", changes["CFBundleShortVersionString"] as? String, "2.0")
checkEqual("plan: bundle version", changes["CFBundleVersion"] as? String, "2.0")
checkEqual("plan: identifier", changes["CFBundleIdentifier"] as? String, "com.example.new")
checkEqual("plan: file sharing", changes["UISupportsDocumentBrowser"] as? Bool, true)
checkEqual("plan: itunes sharing", changes["UIFileSharingEnabled"] as? Bool, true)
checkEqual("plan: promotion", changes["CADisableMinimumFrameDurationOnPhone"] as? Bool, true)
checkEqual("plan: game mode", changes["GCSupportsGameMode"] as? Bool, true)
checkEqual("plan: ipad fullscreen", changes["UIRequiresFullScreen"] as? Bool, true)
checkEqual("plan: appearance", changes["UIUserInterfaceStyle"] as? String, "Dark")
checkEqual("plan: minimum OS", changes["MinimumOSVersion"] as? String, "15")
checkEqual("plan: liquid glass disables compatibility", changes["UIDesignRequiresCompatibility"] as? Bool, false)

let removals = BruInfoPlistPlan.managedRemovals(for: planOptions)
check("plan: removes UISupportedDevices", removals.contains("UISupportedDevices"))
check("plan: removes URL types when asked", removals.contains("CFBundleURLTypes"))

var disableGlass = BruSigningOptions.default
disableGlass.disableLiquidGlass = true
checkEqual("plan: disable glass sets compatibility",
           BruInfoPlistPlan.managedChanges(for: disableGlass)["UIDesignRequiresCompatibility"] as? Bool, true)

let original: NSMutableDictionary = [
    "CFBundleDisplayName": "Old Name",
    "CFBundleIdentifier": "com.example.old",
    "UISupportedDevices": ["iPhone"],
    "CFBundleURLTypes": [["CFBundleURLName": "x"]],
    "OldKey": "gone",
    "KeepKey": "kept",
]
BruInfoPlistPlan.apply(planOptions, to: original)
checkEqual("apply: user override wins over managed name",
           original["CFBundleDisplayName"] as? String, "Override Wins")
checkEqual("apply: identifier changed",
           original["CFBundleIdentifier"] as? String, "com.example.new")
checkEqual("apply: custom override added",
           original["CustomKey"] as? String, "CustomValue")
check("apply: managed removal dropped UISupportedDevices", original["UISupportedDevices"] == nil)
check("apply: managed removal dropped URL types", original["CFBundleURLTypes"] == nil)
check("apply: user removal dropped OldKey", original["OldKey"] == nil)
checkEqual("apply: untouched key kept", original["KeepKey"] as? String, "kept")

// MARK: - 2. BruAR (synthetic ar archive)

func arMember(name: String, content: Data) -> Data {
    var header = Data(count: 60)
    func put(_ string: String, at offset: Int, length: Int) {
        let bytes = Array(string.utf8)
        for i in 0..<min(bytes.count, length) { header[offset + i] = bytes[i] }
        // Pad the field with spaces (ar format).
        for i in bytes.count..<length { header[offset + i] = UInt8(ascii: " ") }
    }
    put(name + "/", at: 0, length: 16)
    put("0", at: 16, length: 12)
    put("0", at: 28, length: 6)
    put("0", at: 34, length: 6)
    put("100644", at: 40, length: 8)
    put("\(content.count)", at: 48, length: 10)
    header[58] = UInt8(ascii: "`")
    header[59] = UInt8(ascii: "\n")
    var out = header
    out.append(content)
    if content.count % 2 == 1 { out.append(UInt8(ascii: "\n")) }
    return out
}

let arData = Data("!<arch>\n".utf8) + arMember(name: "control.tar.gz", content: Data("ctrl".utf8)) + arMember(name: "data.tar.gz", content: Data("data!".utf8))
do {
    let ar = BruAR(data: arData)
    let members = try await ar.extract()
    checkEqual("ar: member count", members.count, 2)
    checkEqual("ar: first name", members[0].name, "control.tar.gz/")
    checkEqual("ar: first content", members[0].content, Data("ctrl".utf8))
    checkEqual("ar: second name", members[1].name, "data.tar.gz/")
    checkEqual("ar: second content", members[1].content, Data("data!".utf8))
} catch {
    check("ar: extract threw \(error)", false)
}

do {
    let bad = BruAR(data: Data("not an archive".utf8))
    _ = try await bad.extract()
    check("ar: bad magic throws", false)
} catch {
    check("ar: bad magic throws", true)
}

// MARK: - 3. BruTarReader (synthetic tar)

func tarEntry(name: String, content: Data) -> Data {
    var header = Data(count: 512)
    func put(_ string: String, at offset: Int, length: Int) {
        let bytes = Array(string.utf8)
        for i in 0..<min(bytes.count, length) { header[offset + i] = bytes[i] }
    }
    func putOctal(_ value: Int, at offset: Int, length: Int) {
        let text = String(format: "%0\(length - 1)o", value)
        put(text, at: offset, length: length - 1)
    }
    put(name, at: 0, length: 100)
    putOctal(0o644, at: 100, length: 8)
    putOctal(0, at: 108, length: 8)
    putOctal(0, at: 116, length: 8)
    putOctal(content.count, at: 124, length: 12)
    putOctal(0, at: 136, length: 12)
    header[156] = UInt8(ascii: "0")
    put("ustar", at: 257, length: 5)
    header[263] = UInt8(ascii: "0")
    header[264] = UInt8(ascii: "0")
    var out = header
    out.append(content)
    let pad = (512 - (content.count % 512)) % 512
    out.append(Data(count: pad))
    return out
}

let fm = FileManager.default
let tarDir = fm.temporaryDirectory.appendingPathComponent("BruTarTest-\(UUID().uuidString)", isDirectory: true)
do {
    let tarData = tarEntry(name: "Library/MobileSubstrate/DynamicLibraries/Tweak.dylib", content: Data("dylib-bytes".utf8))
        + tarEntry(name: "Payload.txt", content: Data("hello".utf8))
        + tarEntry(name: "../evil.txt", content: Data("evil".utf8))
        + Data(count: 1024)
    check("tar: looksLikeTar true for ustar", BruTarReader.looksLikeTar(tarData))
    check("tar: looksLikeTar false for junk", !BruTarReader.looksLikeTar(Data("hello world, not a tar at all, definitely not".utf8)))
    try BruTarReader.extract(tarData: tarData, to: tarDir)
    let dylib = try Data(contentsOf: tarDir.appendingPathComponent("Library/MobileSubstrate/DynamicLibraries/Tweak.dylib"))
    checkEqual("tar: dylib extracted", dylib, Data("dylib-bytes".utf8))
    let payload = try Data(contentsOf: tarDir.appendingPathComponent("Payload.txt"))
    checkEqual("tar: payload extracted", payload, Data("hello".utf8))
    check("tar: traversal entry skipped",
          !fm.fileExists(atPath: tarDir.deletingLastPathComponent().appendingPathComponent("evil.txt").path)
          && !fm.fileExists(atPath: tarDir.appendingPathComponent("evil.txt").path))
} catch {
    check("tar: extract threw \(error)", false)
}
try? fm.removeItem(at: tarDir)

// MARK: - 4. BruMachOReader (synthetic 64-bit Mach-O)

func machO64(loadPaths: [String]) -> Data {
    // mach_header_64: magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved.
    var cmds = Data()
    for path in loadPaths {
        var cmd = Data()
        let pathBytes = Data(path.utf8) + Data([0])
        let cmdSize = 24 + ((pathBytes.count + 7) / 8) * 8
        func u32le(_ v: UInt32) -> [UInt8] {
            [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }
        cmd.append(contentsOf: u32le(0x0c)) // LC_LOAD_DYLIB
        cmd.append(contentsOf: u32le(UInt32(cmdSize)))
        cmd.append(contentsOf: u32le(24)) // name offset
        cmd.append(contentsOf: u32le(2)) // timestamp
        cmd.append(contentsOf: u32le(0)) // current_version
        cmd.append(contentsOf: u32le(0)) // compat_version
        cmd.append(pathBytes)
        while cmd.count < cmdSize { cmd.append(0) }
        cmds.append(cmd)
    }
    func u32le(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }
    var header = Data()
    header.append(contentsOf: u32le(0xfeedfacf))
    header.append(contentsOf: u32le(0x0100000c)) // arm64
    header.append(contentsOf: u32le(0))
    header.append(contentsOf: u32le(2)) // MH_EXECUTE
    header.append(contentsOf: u32le(UInt32(loadPaths.count)))
    header.append(contentsOf: u32le(UInt32(cmds.count)))
    header.append(contentsOf: u32le(0))
    header.append(contentsOf: u32le(0))
    return header + cmds
}

let machoURL = fm.temporaryDirectory.appendingPathComponent("BruMachOTest-\(UUID().uuidString)")
do {
    let macho = machO64(loadPaths: ["@rpath/CydiaSubstrate.framework/CydiaSubstrate", "/usr/lib/libSystem.dylib"])
    try macho.write(to: machoURL)
    let loads = BruMachOReader.dylibs(forExecutableAt: machoURL)
    checkEqual("macho: load count", loads.count, 2)
    check("macho: substrate load read", loads.contains("@rpath/CydiaSubstrate.framework/CydiaSubstrate"))
    check("macho: libSystem load read", loads.contains("/usr/lib/libSystem.dylib"))
    try "not a mach-o".write(to: machoURL, atomically: true, encoding: .utf8)
    checkEqual("macho: junk returns []", BruMachOReader.dylibs(forExecutableAt: machoURL), [])
} catch {
    check("macho: test threw \(error)", false)
}
try? fm.removeItem(at: machoURL)

// MARK: - Summary

print("BruSigningPureHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

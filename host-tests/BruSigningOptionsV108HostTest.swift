// BruSigningOptionsV108HostTest.swift
//
// BrewStore — host test for the v1.0.8 signing-option fixes.
// Plain swiftc, Foundation only (+ the test-only SwiftUI stub, see
// SwiftUIStub.swift — BruModels.swift imports SwiftUI for Color,
// which does not exist on Linux).
//
// Run (from host-tests/):
//   ./run-host-tests.sh
// (run-host-tests.sh copies this file to main.swift for the compile;
// the coordinator wires it in — sources: COMMON_SOURCES +
// Signing/BrewMachOPatch.swift + Signing/BrewMachOReader.swift +
// Signing/BrewBundledTweaks.swift.)
// or manually:
//   swiftc -emit-module -module-name SwiftUI -o SwiftUI.swiftmodule \
//       -c -o SwiftUI.o SwiftUIStub.swift
//   cp BruSigningOptionsV108HostTest.swift /tmp/main.swift
//   swiftc -I . ../../Sources/BrewStore/BruModels.swift \
//       ../../Sources/BrewStore/Signing/BrewSigningOptions.swift \
//       ../../Sources/BrewStore/Signing/BrewSigningModels.swift \
//       ../../Sources/BrewStore/Signing/ZipArchive.swift \
//       ../../Sources/BrewStore/Signing/ZipInflate.swift \
//       ../../Sources/BrewStore/Signing/BrewMachOPatch.swift \
//       ../../Sources/BrewStore/Signing/BrewMachOReader.swift \
//       ../../Sources/BrewStore/Signing/BrewBundledTweaks.swift \
//       /tmp/main.swift SwiftUI.o <UIKit.o> <czlib.o> -lz -o /tmp/bru-v108-test
//   /tmp/bru-v108-test
//
// Checks (each fixed toggle, ON vs OFF, artefact read back — not
// just the option struct round-trip):
//   1. Mach-O SDK patch (supportLiquidGlass / supportIPhoneDuo):
//      thin + fat synthetic binaries, LC_BUILD_VERSION and
//      LC_VERSION_MIN_IPHONEOS, raise-only Duo behaviour, no-SDK
//      and junk input, and the file-level patch (bytes read back +
//      executable bit preserved).
//   2. ElleKit swap decision (replaceSubstrateWithEllekit): the pure
//      decision table + which tweaks link CydiaSubstrate (via the
//      real BruMachOReader on a synthetic dylib).
//   3. dynamicProtection removal: old JSON carrying the key decodes
//      safely and the value is ignored (no field, no key on encode).
//   4. unappliedOptions lists none of the six fixed/removed toggles.
//   5. The fixed toggles round-trip as stored options.
//   6. Bundled-resource lookup finds the dylibs/.deb in the
//      resource-bundle layout the ipeddle build produces
//      (BrewStore_BrewStore.bundle/BundledTweaks/), the flat
//      layouts, and returns nil when absent.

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

func u32le(_ v: UInt32) -> [UInt8] {
    [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
}

func u32be(_ v: UInt32) -> [UInt8] {
    [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
}

/// LC_BUILD_VERSION (sdk at +16) with the given SDK.
func buildVersionCmd(sdk: UInt32, minOS: UInt32 = 0x110000) -> Data {
    var cmd = Data()
    cmd.append(contentsOf: u32le(0x32)) // LC_BUILD_VERSION
    cmd.append(contentsOf: u32le(24))
    cmd.append(contentsOf: u32le(1)) // platform iOS
    cmd.append(contentsOf: u32le(minOS))
    cmd.append(contentsOf: u32le(sdk))
    cmd.append(contentsOf: u32le(0)) // ntools
    return cmd
}

/// LC_VERSION_MIN_IPHONEOS (sdk at +12) with the given SDK.
func versionMinCmd(sdk: UInt32, version: UInt32 = 0x110000) -> Data {
    var cmd = Data()
    cmd.append(contentsOf: u32le(0x24)) // LC_VERSION_MIN_IPHONEOS
    cmd.append(contentsOf: u32le(16))
    cmd.append(contentsOf: u32le(version))
    cmd.append(contentsOf: u32le(sdk))
    return cmd
}

func thinMachO(cmds: [Data]) -> Data {
    var header = Data()
    header.append(contentsOf: u32le(0xfeedfacf)) // MH_MAGIC_64
    header.append(contentsOf: u32le(0x0100000c)) // arm64
    header.append(contentsOf: u32le(0))
    header.append(contentsOf: u32le(2)) // MH_EXECUTE
    header.append(contentsOf: u32le(UInt32(cmds.count)))
    header.append(contentsOf: u32le(UInt32(cmds.reduce(0) { $0 + $1.count })))
    header.append(contentsOf: u32le(0))
    header.append(contentsOf: u32le(0))
    return cmds.reduce(header) { $0 + $1 }
}

func fatMachO(slices: [Data]) -> Data {
    var out = Data()
    out.append(contentsOf: u32be(0xcafebabe)) // FAT_MAGIC (big-endian)
    out.append(contentsOf: u32be(UInt32(slices.count)))
    var offset = 8 + slices.count * 20
    for slice in slices {
        out.append(contentsOf: u32be(0x0100000c)) // arm64
        out.append(contentsOf: u32be(0)) // subtype
        out.append(contentsOf: u32be(UInt32(offset)))
        out.append(contentsOf: u32be(UInt32(slice.count)))
        out.append(contentsOf: u32be(0)) // align
        offset += slice.count
    }
    for slice in slices { out.append(slice) }
    return out
}

let fm = FileManager.default

// MARK: - 1. Mach-O SDK patch

// 1a. Thin binary, LC_BUILD_VERSION, SDK 25.0 → Liquid Glass sets 26.0.
do {
    var data = thinMachO(cmds: [buildVersionCmd(sdk: 0x190000)])
    let messages = BruMachOPatch.patchSDK(in: &data, kind: .sdk26)
    checkEqual("patch thin build-version: message", messages, ["Slice 0: Patched SDK to 26.0"])
    checkEqual("patch thin build-version: sdk read back", BruMachOPatch.sdkValues(in: data), [0x1A0000 as UInt32?])
    // Same binary, Duo raises 26.0 → 27.1.
    let duoMessages = BruMachOPatch.patchSDK(in: &data, kind: .iphoneDuo)
    checkEqual("patch thin duo after glass: message", duoMessages, ["Slice 0: Patched SDK to 27.1"])
    checkEqual("patch thin duo after glass: sdk read back", BruMachOPatch.sdkValues(in: data), [0x1B0100 as UInt32?])
    // Duo again: already 27.1 → raiseOnly leaves it alone.
    let before = data
    let duoAgain = BruMachOPatch.patchSDK(in: &data, kind: .iphoneDuo)
    checkEqual("patch duo raise-only: message", duoAgain, ["Slice 0: SDK already 27.1"])
    check("patch duo raise-only: bytes unchanged", data == before)
}

// 1b. Liquid Glass LOWERS a newer SDK (Feather sets 26.0 unconditionally).
do {
    var data = thinMachO(cmds: [buildVersionCmd(sdk: 0x1B0100)])
    let messages = BruMachOPatch.patchSDK(in: &data, kind: .sdk26)
    checkEqual("patch glass lowers newer sdk: message", messages, ["Slice 0: Patched SDK to 26.0"])
    checkEqual("patch glass lowers newer sdk: read back", BruMachOPatch.sdkValues(in: data), [0x1A0000 as UInt32?])
}

// 1c. LC_VERSION_MIN_IPHONEOS variant.
do {
    var data = thinMachO(cmds: [versionMinCmd(sdk: 0x180000)])
    let messages = BruMachOPatch.patchSDK(in: &data, kind: .sdk26)
    checkEqual("patch version-min: message", messages, ["Slice 0: Patched SDK to 26.0"])
    checkEqual("patch version-min: read back", BruMachOPatch.sdkValues(in: data), [0x1A0000 as UInt32?])
}

// 1d. Fat binary: both slices patched, each reported.
do {
    var data = fatMachO(slices: [
        thinMachO(cmds: [buildVersionCmd(sdk: 0x190000)]),
        thinMachO(cmds: [versionMinCmd(sdk: 0x180000)]),
    ])
    let messages = BruMachOPatch.patchSDK(in: &data, kind: .sdk26)
    checkEqual("patch fat: messages", messages, ["Slice 0: Patched SDK to 26.0", "Slice 1: Patched SDK to 26.0"])
    checkEqual("patch fat: sdks read back", BruMachOPatch.sdkValues(in: data), [0x1A0000 as UInt32?, 0x1A0000 as UInt32?])
}

// 1e. No SDK load command → reported, bytes unchanged.
do {
    var data = thinMachO(cmds: [])
    let before = data
    let messages = BruMachOPatch.patchSDK(in: &data, kind: .sdk26)
    checkEqual("patch no-sdk-cmd: message", messages, ["Slice 0: No SDK version load command found"])
    check("patch no-sdk-cmd: bytes unchanged", data == before)
}

// 1f. Junk / truncated input → reported, never trapped.
do {
    var junk = Data("not a mach-o at all".utf8)
    let messages = BruMachOPatch.patchSDK(in: &junk, kind: .sdk26)
    checkEqual("patch junk: message", messages, ["Unsupported binary format"])
    var tiny = Data([0xcf, 0xfa])
    checkEqual("patch tiny: message", BruMachOPatch.patchSDK(in: &tiny, kind: .sdk26), ["Unsupported binary format"])
    checkEqual("sdkValues junk: empty", BruMachOPatch.sdkValues(in: junk), [])
}

// 1g. File-level patch: artefact read back + executable bit preserved.
do {
    let url = fm.temporaryDirectory.appendingPathComponent("BruMachOPatch-\(UUID().uuidString)")
    let original = thinMachO(cmds: [buildVersionCmd(sdk: 0x190000)])
    try original.write(to: url)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    let messages = try BruMachOPatch.patchSDKFile(at: url, kind: .sdk26)
    checkEqual("patch file: message", messages, ["Slice 0: Patched SDK to 26.0"])
    let patched = try Data(contentsOf: url)
    checkEqual("patch file: sdk read back", BruMachOPatch.sdkValues(in: patched), [0x1A0000 as UInt32?])
    let perms = (try fm.attributesOfItem(atPath: url.path))[.posixPermissions] as? Int
    checkEqual("patch file: executable bit preserved", perms, 0o755)
    try? fm.removeItem(at: url)
} catch {
    check("patch file: threw \(error)", false)
}

// MARK: - 2. ElleKit swap decision + substrate-link detection

checkEqual("ellekit: toggle off → notNeeded",
           BruBundledTweaks.elleKitDecision(replaceSubstrate: false, appHasSubstrateFramework: true, hasAnyInjection: true, elleKitBundled: true),
           .notNeeded)
checkEqual("ellekit: toggle on + framework present → swapAndInject",
           BruBundledTweaks.elleKitDecision(replaceSubstrate: true, appHasSubstrateFramework: true, hasAnyInjection: true, elleKitBundled: true),
           .swapAndInject)
checkEqual("ellekit: toggle on + no framework + tweaks → injectElleKit",
           BruBundledTweaks.elleKitDecision(replaceSubstrate: true, appHasSubstrateFramework: false, hasAnyInjection: true, elleKitBundled: true),
           .injectElleKit)
checkEqual("ellekit: toggle on + no framework + no tweaks → notNeeded",
           BruBundledTweaks.elleKitDecision(replaceSubstrate: true, appHasSubstrateFramework: false, hasAnyInjection: false, elleKitBundled: true),
           .notNeeded)
checkEqual("ellekit: toggle on + deb missing → missingDeb",
           BruBundledTweaks.elleKitDecision(replaceSubstrate: true, appHasSubstrateFramework: true, hasAnyInjection: true, elleKitBundled: false),
           .missingDeb)

check("substrate: @rpath CydiaSubstrate links",
      BruBundledTweaks.linksSubstrate(loadCommands: ["@rpath/CydiaSubstrate.framework/CydiaSubstrate"]))
check("substrate: /Library path links",
      BruBundledTweaks.linksSubstrate(loadCommands: ["/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"]))
check("substrate: libsubstrate links",
      BruBundledTweaks.linksSubstrate(loadCommands: ["/usr/lib/libsubstrate.dylib"]))
check("substrate: case-insensitive",
      BruBundledTweaks.linksSubstrate(loadCommands: ["@rpath/cydiasubstrate.framework/CydiaSubstrate"]))
check("substrate: UIKit does not link",
      !BruBundledTweaks.linksSubstrate(loadCommands: ["/System/Library/Frameworks/UIKit.framework/UIKit"]))
check("substrate: empty loads do not link",
      !BruBundledTweaks.linksSubstrate(loadCommands: []))

// Real Mach-O read-back: a synthetic dylib whose load commands name
// CydiaSubstrate is detected via BruMachOReader (not just strings).
func loadDylibCmd(_ path: String) -> Data {
    let pathBytes = Data(path.utf8) + Data([0])
    let cmdSize = 24 + ((pathBytes.count + 7) / 8) * 8
    var cmd = Data()
    cmd.append(contentsOf: u32le(0x0c)) // LC_LOAD_DYLIB
    cmd.append(contentsOf: u32le(UInt32(cmdSize)))
    cmd.append(contentsOf: u32le(24))
    cmd.append(contentsOf: u32le(2))
    cmd.append(contentsOf: u32le(0))
    cmd.append(contentsOf: u32le(0))
    cmd.append(pathBytes)
    while cmd.count < cmdSize { cmd.append(0) }
    return cmd
}

func machOWithLoads(_ paths: [String]) -> Data {
    thinMachO(cmds: paths.map(loadDylibCmd))
}

do {
    let url = fm.temporaryDirectory.appendingPathComponent("BruSubstrate-\(UUID().uuidString).dylib")
    try machOWithLoads(["@rpath/CydiaSubstrate.framework/CydiaSubstrate", "/usr/lib/libSystem.dylib"]).write(to: url)
    let loads = BruMachOReader.dylibs(forExecutableAt: url)
    check("substrate mach-o: loads read", loads.contains("@rpath/CydiaSubstrate.framework/CydiaSubstrate"))
    check("substrate mach-o: detected as substrate-linked", BruBundledTweaks.linksSubstrate(loadCommands: loads))
    try machOWithLoads(["/System/Library/Frameworks/Foundation.framework/Foundation"]).write(to: url)
    let plainLoads = BruMachOReader.dylibs(forExecutableAt: url)
    check("substrate mach-o: plain dylib not substrate-linked", !BruBundledTweaks.linksSubstrate(loadCommands: plainLoads))
    try? fm.removeItem(at: url)
} catch {
    check("substrate mach-o: threw \(error)", false)
}

// MARK: - 3. dynamicProtection removal: old JSON decodes, value ignored

let oldJSON = """
{
  "appName": "Old App",
  "dynamicProtection": true,
  "fixFilePicker": true,
  "supportLiquidGlass": true
}
"""
do {
    let decoded = try JSONDecoder().decode(BruSigningOptions.self, from: Data(oldJSON.utf8))
    checkEqual("old json: appName survives", decoded.appName, "Old App")
    check("old json: fixFilePicker survives", decoded.fixFilePicker)
    check("old json: supportLiquidGlass survives", decoded.supportLiquidGlass)
    // The key is gone from the type: re-encoding must not contain it.
    let reencoded = String(data: try JSONEncoder().encode(decoded), encoding: .utf8) ?? ""
    check("old json: re-encoded JSON has no dynamicProtection key", !reencoded.contains("dynamicProtection"))
} catch {
    check("old json: decode threw \(error)", false)
}

// MARK: - 4. unappliedOptions lists none of the six

check("unapplied: empty — nothing left stored-but-not-applied", BruSigningOptions.unappliedOptions.isEmpty)
for name in ["dynamicProtection", "fixFilePicker", "blockSandboxEscape", "replaceSubstrateWithEllekit", "supportLiquidGlass", "supportIPhoneDuo"] {
    check("unapplied: does not list \(name)", !BruSigningOptions.unappliedOptions.contains { $0.hasPrefix(name) })
}

// MARK: - 5. Fixed toggles round-trip as stored options

do {
    var options = BruSigningOptions.default
    options.fixFilePicker = true
    options.blockSandboxEscape = true
    options.replaceSubstrateWithEllekit = true
    options.supportLiquidGlass = true
    options.supportIPhoneDuo = true
    let data = try JSONEncoder().encode(options)
    let decoded = try JSONDecoder().decode(BruSigningOptions.self, from: data)
    checkEqual("fixed toggles round-trip", decoded, options)
} catch {
    check("fixed toggles round-trip threw: \(error)", false)
}

// MARK: - 6. Bundled-resource lookup (resource-bundle layout)
//
// SwiftPM puts executable-target resources in a
// BrewStore_BrewStore.bundle sub-bundle, not at the app bundle root.
// The lookup must find all three layouts (resource bundle, BundledTweaks/
// at the root, flat at the root) and return nil when absent.
do {
    let base = fm.temporaryDirectory.appendingPathComponent("BruBundleLookup-\(UUID().uuidString)")
    let resourceBundle = base.appendingPathComponent("BrewStore_BrewStore.bundle").appendingPathComponent("BundledTweaks")
    try fm.createDirectory(at: resourceBundle, withIntermediateDirectories: true)
    try Data("fake-dylib".utf8).write(to: resourceBundle.appendingPathComponent("FilePickerFix.dylib"))
    checkEqual("bundle lookup: resource-bundle layout",
               BruBundledTweaks.bundledURL(name: "FilePickerFix", extension: "dylib", bundleURL: base)?.lastPathComponent,
               "FilePickerFix.dylib")
    check("bundle lookup: missing file is nil",
          BruBundledTweaks.bundledURL(name: "Nope", extension: "dylib", bundleURL: base) == nil)
    try fm.removeItem(at: base.appendingPathComponent("BrewStore_BrewStore.bundle"))
    let flatDir = base.appendingPathComponent("BundledTweaks")
    try fm.createDirectory(at: flatDir, withIntermediateDirectories: true)
    try Data("fake-deb".utf8).write(to: flatDir.appendingPathComponent("ellekit.deb"))
    checkEqual("bundle lookup: BundledTweaks/ at root",
               BruBundledTweaks.bundledURL(name: "ellekit", extension: "deb", bundleURL: base)?.lastPathComponent,
               "ellekit.deb")
    try Data("fake-flat".utf8).write(to: base.appendingPathComponent("SandboxEscapeBlock.dylib"))
    checkEqual("bundle lookup: flat at root",
               BruBundledTweaks.bundledURL(name: "SandboxEscapeBlock", extension: "dylib", bundleURL: base)?.lastPathComponent,
               "SandboxEscapeBlock.dylib")
    try? fm.removeItem(at: base)
} catch {
    check("bundle lookup: threw \(error)", false)
}

// MARK: - Summary

print("BruSigningOptionsV108HostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

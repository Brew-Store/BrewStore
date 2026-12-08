// BruOrientationHostTest.swift
//
// BrewStore v1.3.1 host test — orientation lock (Devon,
// 2026-12-06 20:05 CST): iPhone is locked to PORTRAIT only;
// iPad can enter portrait + landscape left + landscape right
// (no upside-down anywhere).
//
// WHERE THE KEYS LIVE: the source Info.plist is used as-is by
// ipeddle (proved: the delivered v1.2.0 IPA's plist carries
// exactly the source file's orientation values; ipedle.toml has
// no orientation keys). So the source plist is the input — but
// this test ALSO parses the DELIVERED IPA's Info.plist, because
// that is the artifact that ships.
//
// ORDERING (read this before running the suite): §2 needs the
// delivered IPA at ~/workspace/your_files/BrewStore-<version>-build<build>.ipa
// (v1.3.1+; earlier versions used BrewStore-<version>.ipa)
// (or $BRU_IPA), so run this test AFTER the ipeddle build +
// Info-ZIP repackage step, not before. If the IPA is missing the
// test FAILS LOUDLY and says so — that is deliberate, not a bug:
// the point is to prove the artifact that ships, not just the
// input file. The version in the IPA path is read from the
// source Info.plist, so no per-bump hardcoding here (unlike the
// toolbar test §3).
//
// The test shells out to /usr/bin/unzip -p to pull the binary
// plist out of the .ipa, then parses it with
// PropertyListSerialization (binary plists included).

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

/// The expected orientation sets. Order is the plist order
/// (portrait first).
let iphoneExpected = ["UIInterfaceOrientationPortrait"]
let ipadExpected = ["UIInterfaceOrientationPortrait",
                    "UIInterfaceOrientationLandscapeLeft",
                    "UIInterfaceOrientationLandscapeRight"]

/// Assert one parsed plist's orientation keys.
func checkOrientations(_ name: String, _ plist: [String: Any]) {
    let iphone = plist["UISupportedInterfaceOrientations"] as? [String]
    let ipad = plist["UISupportedInterfaceOrientations~ipad"] as? [String]
    check("\(name): iPhone key exists", iphone != nil)
    check("\(name): iPhone is portrait-only", iphone == iphoneExpected)
    check("\(name): iPad key exists", ipad != nil)
    check("\(name): iPad is portrait + landscape left + landscape right",
          ipad == ipadExpected)
    check("\(name): no upside-down anywhere",
          !(iphone ?? []).contains("UIInterfaceOrientationPortraitUpsideDown")
            && !(ipad ?? []).contains("UIInterfaceOrientationPortraitUpsideDown"))
}

func parsePlistData(_ data: Data) -> [String: Any]? {
    (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
}

// MARK: - Locate the repo tree (same $BRU_REPO convention as the other tests)

let fm = FileManager.default
let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
let candidateRoots = [envRoot, "../", ".", "../../brustore"]
    .compactMap { $0 }
    .map { ($0 as NSString).expandingTildeInPath }
var repoRoot: String?
for root in candidateRoots {
    let plist = (root as NSString).appendingPathComponent("Info.plist")
    if fm.fileExists(atPath: plist) {
        repoRoot = root
        break
    }
}
check("repo root found (set $BRU_REPO or run from host-tests/)", repoRoot != nil)

var version = ""
var sourceBuild = ""
if let repoRoot {
    let sourcePlistPath = (repoRoot as NSString).appendingPathComponent("Info.plist")
    if let data = try? Data(contentsOf: URL(fileURLWithPath: sourcePlistPath)),
       let plist = parsePlistData(data) {
        // §1. The source plist — the input ipeddle ships as-is.
        checkOrientations("source Info.plist", plist)
        version = plist["CFBundleShortVersionString"] as? String ?? ""
        sourceBuild = plist["CFBundleVersion"] as? String ?? ""
        check("source Info.plist: version is 1.3.1", version == "1.3.1")
        check("source Info.plist: build is 30",
              sourceBuild == "30")
    } else {
        check("source Info.plist parses", false)
    }

    // §2. The DELIVERED IPA's plist — the artifact that ships.
    // NOTE: the path is derived from the repo root, NOT from
    // homeDirectoryForCurrentUser — on this Linux VM that returns
    // /root while the workspace lives under /home/hatch. A
    // relative repo root (e.g. "../" when run from host-tests/)
    // is resolved against the current directory first —
    // standardizingPath alone does NOT make a relative path
    // absolute.
    let envIPA = ProcessInfo.processInfo.environment["BRU_IPA"]
    let absRepoRoot: String
    if repoRoot.hasPrefix("/") {
        absRepoRoot = (repoRoot as NSString).standardizingPath
    } else {
        absRepoRoot = (fm.currentDirectoryPath as NSString)
            .appendingPathComponent(repoRoot).standardizingPath
    }
    // v1.3.1 builds ship as BrewStore-v<version>-build<build>.ipa;
    // earlier versions shipped as BrewStore-v<version>.ipa.
    // Prefer the build-suffixed file when it exists, so §2 reads
    // the artifact that actually ships (reading the plain name
    // here silently checked the stale build-26 file in v1.3.1
    // build 28). $BRU_IPA still overrides both.
    let yourFiles = ((absRepoRoot as NSString).deletingLastPathComponent as NSString)
        .appendingPathComponent("your_files")
    let suffixedIPA = (yourFiles as NSString)
        .appendingPathComponent("BrewStore-v\(version)-build\(sourceBuild).ipa")
    let plainIPA = (yourFiles as NSString)
        .appendingPathComponent("BrewStore-v\(version).ipa")
    let defaultIPA = fm.fileExists(atPath: suffixedIPA) ? suffixedIPA : plainIPA
    let ipaPath = envIPA ?? defaultIPA
    if !fm.fileExists(atPath: ipaPath) {
        check("delivered IPA exists at \(ipaPath) — build with ipeddle + repackage FIRST, then run the suite (see the test header)", false)
    } else {
        // Pull Payload/BrewStore.app/Info.plist out of the .ipa.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-p", ipaPath, "Payload/BrewStore.app/Info.plist"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            check("unzip -p runs on the delivered IPA", false)
        }
        let plistData = outPipe.fileHandleForReading.readDataToEndOfFile()
        check("delivered IPA: Info.plist extracted (non-empty)", !plistData.isEmpty)
        if let plist = parsePlistData(plistData) {
            checkOrientations("delivered IPA Info.plist", plist)
            check("delivered IPA: version is 1.3.1",
                  (plist["CFBundleShortVersionString"] as? String) == "1.3.1")
            check("delivered IPA: build matches source",
                  (plist["CFBundleVersion"] as? String) == sourceBuild)
            check("delivered IPA: bundle ID is com.speakthepeak.brewstore",
                  (plist["CFBundleIdentifier"] as? String) == "com.speakthepeak.brewstore")
        } else {
            check("delivered IPA: Info.plist parses", false)
        }
    }
}

print("BruOrientationHostTest: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)

// BruSigningEngineRemovalHostTest.swift
//
// BrewStore v1.1.8 host test — the Swift signer is REMOVED.
//
// THE BUG (Devon, 2026-12-06): IPAs signed with the built-in Swift
// signer fail to install ("integrity could not be verified"). The
// fix is removal, not repair: `Signing/SwiftSigning/` is deleted
// (FPCMS, FPCSR, FPCodeSigning, FPHashing, FPMachO, FPSwiftSigner),
// the zsign → Swift fallback in BruSigningEngine is gone, the
// engine picker is gone from Settings and the per-app Edit sheet,
// and Zsign is the only engine. One file survived the deletion:
// FPProvisioning.swift (the .mobileprovision parser) is shared by
// the zsign path, so it moved to `Signing/FPProvisioning.swift`.
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// SwiftUI views and the real signing engine cannot compile on
// Linux, so this test cannot drive a sign or open a picker. It
// proves the source-level and decode-level facts instead:
//   §1 — OLD SETTINGS KEEP WORKING (the v1.0.9/v1.0.11 lesson):
//        JSON saved by an older version with
//        `"signingEngine": "Built-in Swift"` (or "Zsign") still
//        decodes — the unknown key is ignored, every other field
//        intact, nothing wiped. Encoding a decoded record drops
//        the key (it is not preserved).
//   §2 — zero Swift-signer references remain in Sources/: no
//        `FPSwiftSigner`, `builtInSwift`, "Built-in Swift" or
//        `SwiftSigning` in any .swift file (comments stripped, so
//        the removal notes explaining WHY it is gone cannot trip
//        it — the same convention as the v1.1.5 ShareLink test),
//        the SwiftSigning directory is gone, and the shared
//        profile parser survived at Signing/FPProvisioning.swift.
//   §3 — no zsign → Swift fallback: BrewSigningEngine.swift
//        throws a clear sign error when zsign fails and when
//        zsign is not linked, and never calls the removed
//        signer's entry point. This is a source-level guard, not
//        a behavioural sign test — a real zsign failure on device
//        is only verifiable on an iPhone (see the queue file).
// Whether a Zsign-signed app installs after this removal is only
// verifiable on device.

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

// MARK: - §1. Old settings decode (Swift value ignored, rest intact)

let oldJSONSwift = """
{
  "appName": "Old App",
  "appVersion": "1.2.3",
  "appIdentifier": "com.example.old",
  "appAppearance": "Dark",
  "signingOption": "Modify only",
  "signingEngine": "Built-in Swift",
  "ppqString": "ZZ9",
  "ppqProtection": "BrewStore",
  "removeProvisioning": false,
  "identifiers": {"com.example.old": "com.example.mapped"},
  "jitReady": true
}
"""

let oldJSONZsign = oldJSONSwift.replacingOccurrences(of: "\"Built-in Swift\"", with: "\"Zsign\"")

do {
    let decoded = try JSONDecoder().decode(BruSigningOptions.self, from: Data(oldJSONSwift.utf8))
    check("old JSON with signingEngine Built-in Swift decodes", true)
    checkEqual("old Swift JSON appName intact", decoded.appName, "Old App")
    checkEqual("old Swift JSON appVersion intact", decoded.appVersion, "1.2.3")
    checkEqual("old Swift JSON appIdentifier intact", decoded.appIdentifier, "com.example.old")
    checkEqual("old Swift JSON appAppearance intact", decoded.appAppearance, .dark)
    checkEqual("old Swift JSON signingOption intact", decoded.signingOption, .modifyOnly)
    checkEqual("old Swift JSON ppqString intact", decoded.ppqString, "ZZ9")
    checkEqual("old Swift JSON ppqProtection intact", decoded.ppqProtection, .bruStore)
    checkEqual("old Swift JSON removeProvisioning intact", decoded.removeProvisioning, false)
    checkEqual("old Swift JSON identifiers intact",
               decoded.identifiers, ["com.example.old": "com.example.mapped"])
    checkEqual("old Swift JSON jitReady intact", decoded.jitReady, true)
    // Re-encoding drops the dead key — the old value is not preserved.
    let reencoded = String(data: try JSONEncoder().encode(decoded), encoding: .utf8) ?? ""
    check("re-encoded options carry no signingEngine key", !reencoded.contains("signingEngine"))
} catch {
    check("old JSON with signingEngine Built-in Swift decodes (threw: \(error))", false)
}

do {
    let decoded = try JSONDecoder().decode(BruSigningOptions.self, from: Data(oldJSONZsign.utf8))
    check("old JSON with signingEngine Zsign decodes", true)
    checkEqual("old Zsign JSON appName intact", decoded.appName, "Old App")
    checkEqual("old Zsign JSON ppqProtection intact", decoded.ppqProtection, .bruStore)
} catch {
    check("old JSON with signingEngine Zsign decodes (threw: \(error))", false)
}

do {
    let encoded = try JSONEncoder().encode(BruSigningOptions.default)
    let text = String(data: encoded, encoding: .utf8) ?? ""
    check("fresh defaults encode with no signingEngine key", !text.contains("signingEngine"))
} catch {
    check("fresh defaults encode (threw: \(error))", false)
}

// MARK: - Locate the repo tree (same convention as the v1.1.5 test)

let fm = FileManager.default
let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
let candidateRoots = [envRoot, "../", ".", "../../brustore"]
    .compactMap { $0 }
    .map { ($0 as NSString).expandingTildeInPath }
var sourcesDir: String?
for root in candidateRoots {
    let dir = (root as NSString).appendingPathComponent("Sources/BrewStore")
    if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("Signing/BrewSigningEngine.swift")) {
        sourcesDir = dir
        break
    }
}
check("Sources/BrewStore found (set $BRU_REPO or run from host-tests/)",
      sourcesDir != nil)

/// Strip `//` line comments (a `//` inside a string literal also
/// truncates that line — acceptable here: the tokens below never
/// appear inside a URL or string the check must see).
func stripLineComments(_ source: String) -> String {
    source.split(separator: "\n", omittingEmptySubsequences: false)
        .map { line -> String in
            if let idx = line.range(of: "//") {
                return String(line[..<idx.lowerBound])
            }
            return String(line)
        }
        .joined(separator: "\n")
}

if let sourcesDir {
    var swiftFiles: [String] = []
    if let enumerator = fm.enumerator(atPath: sourcesDir) {
        for case let rel as String in enumerator where rel.hasSuffix(".swift") {
            swiftFiles.append((sourcesDir as NSString).appendingPathComponent(rel))
        }
    }
    check("scanned at least one .swift file under Sources/BrewStore", !swiftFiles.isEmpty)

    // MARK: - §2. Zero Swift-signer references in code
    let forbidden = ["FPSwiftSigner", "builtInSwift", "Built-in Swift", "SwiftSigning"]
    var hits: [String] = []
    for file in swiftFiles {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
        let code = stripLineComments(text)
        for token in forbidden where code.contains(token) {
            hits.append("\((file as NSString).lastPathComponent): \(token)")
        }
    }
    check("zero FPSwiftSigner / builtInSwift / Built-in Swift / SwiftSigning in Sources/ code", hits.isEmpty)
    if !hits.isEmpty { print("FORBIDDEN HITS: \(hits.joined(separator: ", "))") }

    check("Signing/SwiftSigning/ directory is gone",
          !fm.fileExists(atPath: (sourcesDir as NSString).appendingPathComponent("Signing/SwiftSigning")))
    check("shared profile parser survived at Signing/FPProvisioning.swift",
          fm.fileExists(atPath: (sourcesDir as NSString).appendingPathComponent("Signing/FPProvisioning.swift")))

    // MARK: - §3. No zsign → Swift fallback in the engine
    let enginePath = (sourcesDir as NSString).appendingPathComponent("Signing/BrewSigningEngine.swift")
    if let engine = try? String(contentsOfFile: enginePath, encoding: .utf8) {
        let code = stripLineComments(engine)
        check("engine throws a clear error when zsign fails",
              code.contains("throw SignError.signFailed(\"Upstream zsign failed"))
        check("engine throws when zsign is not linked",
              code.contains("throw SignError.signFailed(\"Zsign is not linked"))
        check("engine never calls the removed signer entry point",
              !code.contains("signAppInPlace"))
        check("engine has no Swift-signer branch",
              !code.contains("FPSwiftSigner"))
    } else {
        check("BrewSigningEngine.swift readable", false)
    }
}

// MARK: - Summary

print("BruSigningEngineRemovalHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

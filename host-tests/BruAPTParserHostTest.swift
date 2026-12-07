// BruAPTParserHostTest.swift
//
// BrewStore v1.0.0 host test — BruAPTParser only.
// Run: swiftc BruModelsHostStub.swift \
//        ../Sources/BrewStore/Sources/BruAPTParser.swift \
//        BruAPTParserHostTest.swift -o /tmp/bru-apt-test && /tmp/bru-apt-test
// (from ~/workspace/brewstore/host-tests/, with the toolchain swiftc.)
// Foundation only; no UIKit / SwiftUI.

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

let releaseText = """
Origin: TestRepo
Label: Test Repo Label
Suite: stable
Description: A test Cydia repository
Architectures: iphoneos-arm
"""

let packagesText = """
Package: com.test.cooltweak
Name: Cool Tweak
Version: 1.2.3
Section: Tweaks
Maintainer: Dev One <dev@example.com>
Description: Makes things cool
 And cooler on the second line
Filename: pool/main/cooltweak_1.2.3_iphoneos-arm.deb
Size: 424242
Icon: https://example.com/cool.png

Package: com.test.gameapp
Name: Game App
Version: 2.0
Section: Games
Author: Game Dev
Description: A fun game
Filename: pool/main/gameapp_2.0.ipa
Size: 7777777

Package: com.test.dylib
Name: Dylib Tweak
Version: 0.1
Section: Tweaks
Description: Injects code
Filename: pool/main/inject.dylib
Size: 1234

Package: com.test.nofile
Name: No File
Version: 9.9
Description: This one has no Filename and must be skipped

Package: com.test.weird
Name: Weird Package
Version: 3.0
Description: Unknown extension
Filename: pool/main/weird.xyz
Size: 55
"""

let base = URL(string: "https://repo.example.com/")!

@main struct BruAPTParserHostTestMain {
    static func main() {

// MARK: - Release

do {
    let r = BruAPTParser.parseRelease(releaseText)
    check("release origin", r.origin == "TestRepo")
    check("release label", r.label == "Test Repo Label")
    check("release description", r.description == "A test Cydia repository")
    let empty = BruAPTParser.parseRelease("")
    check("release empty defaults", empty.origin == "" && empty.label == "" && empty.description == "")
    let partial = BruAPTParser.parseRelease("Label: Only Label\n")
    check("release partial", partial.label == "Only Label" && partial.origin == "")
}

// MARK: - Packages

do {
    let r = BruAPTParser.parsePackages(packagesText, baseURL: base,
                                       sourceID: "apt-1", sourceName: "Test Repo")
    check("packages app count (.ipa)", r.apps.count == 1)
    check("packages tweak count (.deb/.dylib/.xyz)", r.tweaks.count == 3)
    check("packages missing Filename skipped",
          r.apps.allSatisfy { $0.bundleID != "com.test.nofile" }
          && r.tweaks.allSatisfy { $0.bundleID != "com.test.nofile" })

    let tweak = r.tweaks.first(where: { $0.bundleID == "com.test.cooltweak" })!
    check("deb name", tweak.name == "Cool Tweak")
    check("deb version", tweak.version == "1.2.3")
    check("deb type", tweak.tweakType == .deb)
    check("deb category is Section", tweak.category == "Tweaks")
    check("deb download URL", tweak.downloadURL?.absoluteString
        == "https://repo.example.com/pool/main/cooltweak_1.2.3_iphoneos-arm.deb")
    check("deb size", tweak.size == 424242)
    check("deb icon", tweak.iconURL?.absoluteString == "https://example.com/cool.png")
    check("deb description continuation folded",
          tweak.description.contains("Makes things cool")
          && tweak.description.contains("And cooler on the second line"))

    let app = r.apps[0]
    check("ipa bundleID is Package", app.bundleID == "com.test.gameapp")
    check("ipa name", app.name == "Game App")
    check("ipa developer from Author", app.developerName == "Game Dev")
    check("ipa category", app.category == "Games")
    check("ipa download URL", app.downloadURL?.absoluteString
        == "https://repo.example.com/pool/main/gameapp_2.0.ipa")
    check("ipa size", app.size == 7777777)

    let dylib = r.tweaks.first(where: { $0.bundleID == "com.test.dylib" })!
    check("dylib type", dylib.tweakType == .dylib)
    check("dylib download URL", dylib.downloadURL?.absoluteString
        == "https://repo.example.com/pool/main/inject.dylib")

    let weird = r.tweaks.first(where: { $0.bundleID == "com.test.weird" })!
    check("unknown ext defaults to .deb", weird.tweakType == .deb)

    // Maintainer fallback: an .ipa stanza with Maintainer, not Author,
    // uses the Maintainer as the developer name.
    check("ipa maintainer used as developer",
          BruAPTParser.parsePackages(
            "Package: com.x.y\nName: X\nMaintainer: Jane <j@x.com>\nFilename: a.ipa\n",
            baseURL: base, sourceID: "s", sourceName: "n").apps[0].developerName == "Jane <j@x.com>")
}

// MARK: - Stanza edge cases

do {
    let empty = BruAPTParser.parsePackages("", baseURL: base, sourceID: "s", sourceName: "n")
    check("empty packages", empty.apps.isEmpty && empty.tweaks.isEmpty)
    // Base URL without a trailing slash still joins correctly.
    let noSlash = URL(string: "https://repo.example.com")!
    let r = BruAPTParser.parsePackages(
        "Package: com.a.b\nName: AB\nFilename: x.ipa\n",
        baseURL: noSlash, sourceID: "s", sourceName: "n")
    check("base without slash joins", r.apps.count == 1
        && r.apps[0].downloadURL?.absoluteString == "https://repo.example.com/x.ipa")
    // Name falls back to Package when absent.
    let r2 = BruAPTParser.parsePackages(
        "Package: com.a.c\nFilename: y.deb\n",
        baseURL: base, sourceID: "s", sourceName: "n")
    check("name falls back to Package", r2.tweaks.count == 1 && r2.tweaks[0].name == "com.a.c")
}

print("PASS \(passed)/\(total)")
if failed > 0 {
    print("FAILED \(failed) checks")
    exit(1)
}
    }
}

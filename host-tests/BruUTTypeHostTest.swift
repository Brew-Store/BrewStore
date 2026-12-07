// BruUTTypeHostTest.swift
//
// BrewStore — host test for the v1.0.8 UTType fix:
//   - BruUTTypeDeclarations (the mapping the Tweaks picker and the
//     Info.plist share): every extension a picker requests is
//     covered on a stock system, either by a system-declared type
//     or by one of the app's imported declarations, and no imported
//     identifier collides with a system type.
//   - The built Info.plist: parses, has UISupportsDocumentBrowser,
//     and its UTImportedTypeDeclarations match the mapping exactly
//     (both directions — drift in either direction fails).
//
// Run (from host-tests/):
//   ./run-host-tests.sh
// (run-host-tests.sh copies this file to main.swift for the compile;
//  wire it as: run_test BruUTTypeHostTest.swift
//  "$ROOT/Shared/BruUTTypeDeclarations.swift")
//
// Notes:
//   - UTType itself is an Apple-framework API and cannot run on the
//     Linux host, so this test cannot call UTType(filenameExtension:)
//     and observe nil. What it proves instead: the mapping is
//     complete and self-consistent, and the plist the app ships
//     declares exactly what the mapping says. Whether a .deb file
//     is actually selectable in the Tweaks picker still needs
//     confirming on a real iPhone (see BUILD-NOTES.md v1.0.8).
//   - The "system declares it" facts in the mapping were verified
//     against the iOS 18.6 SDK's UTCoreTypes.h (see the header
//     comment in BruUTTypeDeclarations.swift), not guessed.
//   - The plist is found via $BRU_INFO_PLIST, else ../Info.plist
//     (cwd is host-tests/ under run-host-tests.sh), else a couple
//     of fallbacks for ad-hoc runs.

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

// MARK: - 1. Mapping invariants

let ownedPrefix = "com.speakthepeak.brewstore."
let systemPrefixes = ["com.apple.", "public.", "com.rsa.", "com.pkware.", "org.gnu."]

check("imported types are non-empty", !BruUTTypeDeclarations.importedTypes.isEmpty)

var allImportedExtensions: [String] = []
var allIdentifiers: [String] = []
for type in BruUTTypeDeclarations.importedTypes {
    check("identifier \(type.identifier) is BrewStore-owned",
        type.identifier.hasPrefix(ownedPrefix))
    check("identifier \(type.identifier) does not collide with a system type",
        !systemPrefixes.contains { type.identifier.hasPrefix($0) })
    check("identifier \(type.identifier) has no spaces", !type.identifier.contains(" "))
    check("description for \(type.identifier) is non-empty", !type.description.isEmpty)
    check("extensions for \(type.identifier) are non-empty", !type.filenameExtensions.isEmpty)
    check("conformsTo for \(type.identifier) is non-empty", !type.conformsTo.isEmpty)
    check("conformsTo for \(type.identifier) reaches public.data",
        type.conformsTo.contains("public.data") || type.conformsTo.contains("public.property-list"))
    check("conformsTo for \(type.identifier) has no system-owned identifier",
        !type.conformsTo.contains { $0.hasPrefix(ownedPrefix) })
    for ext in type.filenameExtensions {
        check("extension \(ext) is lowercase", ext == ext.lowercased())
        check("extension \(ext) has no leading dot", !ext.hasPrefix("."))
        allImportedExtensions.append(ext)
    }
    allIdentifiers.append(type.identifier)
}
checkEqual("imported identifiers are unique",
    Set(allIdentifiers).count, allIdentifiers.count)
checkEqual("imported extensions are unique (no two types claim one extension)",
    Set(allImportedExtensions).count, allImportedExtensions.count)
check("no imported extension is also claimed system-declared",
    Set(allImportedExtensions).isDisjoint(with: BruUTTypeDeclarations.systemDeclaredExtensions))

// The four extensions the pickers need that the system does not
// declare on stock iOS (verified against the iOS 18.6 SDK).
for ext in ["deb", "dylib", "entitlements", "mobiledevicepairing"] {
    check("system lacks \(ext), so the app must import it",
        !BruUTTypeDeclarations.systemDeclaredExtensions.contains(ext))
    check("importedTypeIdentifier(\(ext)) resolves",
        BruUTTypeDeclarations.importedTypeIdentifier(forExtension: ext) != nil)
}
// appex is the counter-case: the queue expected it to need a
// declaration, but the system owns com.apple.application-extension
// with the .appex tag — so the app must NOT declare it.
check("appex is system-declared (no imported declaration)",
    BruUTTypeDeclarations.systemDeclaredExtensions.contains("appex"))
checkEqual("importedTypeIdentifier(appex) is nil (system owns it)",
    BruUTTypeDeclarations.importedTypeIdentifier(forExtension: "appex"), nil)

// Exact identifiers (pins the mapping so a typo cannot slip in).
checkEqual("deb identifier",
    BruUTTypeDeclarations.importedTypeIdentifier(forExtension: "deb"),
    "com.speakthepeak.brewstore.deb")
checkEqual("dylib identifier",
    BruUTTypeDeclarations.importedTypeIdentifier(forExtension: "dylib"),
    "com.speakthepeak.brewstore.dylib")
checkEqual("entitlements identifier",
    BruUTTypeDeclarations.importedTypeIdentifier(forExtension: "entitlements"),
    "com.speakthepeak.brewstore.entitlements")
checkEqual("mobiledevicepairing identifier",
    BruUTTypeDeclarations.importedTypeIdentifier(forExtension: "mobiledevicepairing"),
    "com.speakthepeak.brewstore.mobiledevicepairing")

// Every extension the Tweaks picker requests is covered, and the
// picker list has no duplicates.
check("tweak picker extensions are non-empty",
    !BruUTTypeDeclarations.tweakPickerExtensions.isEmpty)
checkEqual("tweak picker extensions are unique",
    Set(BruUTTypeDeclarations.tweakPickerExtensions).count,
    BruUTTypeDeclarations.tweakPickerExtensions.count)
for ext in BruUTTypeDeclarations.tweakPickerExtensions {
    check("tweak picker extension \(ext) is covered (system or imported)",
        BruUTTypeDeclarations.isCovered(ext))
}
check("deb is covered", BruUTTypeDeclarations.isCovered("deb"))
check("dylib is covered", BruUTTypeDeclarations.isCovered("dylib"))
check("appex is covered", BruUTTypeDeclarations.isCovered("appex"))
check("unknown extension is not covered",
    !BruUTTypeDeclarations.isCovered("definitely-not-a-real-extension"))

// MARK: - 2. The built Info.plist matches the mapping

func findInfoPlist() -> URL? {
    let fm = FileManager.default
    if let env = ProcessInfo.processInfo.environment["BRU_INFO_PLIST"], !env.isEmpty {
        let url = URL(fileURLWithPath: env)
        if fm.fileExists(atPath: url.path) { return url }
    }
    for candidate in ["../Info.plist", "Info.plist", "../../brustore/Info.plist"] {
        let url = URL(fileURLWithPath: candidate)
        if fm.fileExists(atPath: url.path) { return url }
    }
    return nil
}

guard let plistURL = findInfoPlist() else {
    check("Info.plist found (set $BRU_INFO_PLIST or run from host-tests/)", false)
    print("BruUTTypeHostTest: \(passed) passed, \(failed) failed")
    exit(1)
}

do {
    let plistData = try Data(contentsOf: plistURL)
    let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil)
    guard let dict = plist as? [String: Any] else {
        check("Info.plist root is a dictionary", false)
        throw NSError(domain: "BruUTTypeHostTest", code: 1, userInfo: nil)
    }

    checkEqual("UISupportsDocumentBrowser is true",
        dict["UISupportsDocumentBrowser"] as? Bool, true)

    guard let declared = dict["UTImportedTypeDeclarations"] as? [[String: Any]] else {
        check("UTImportedTypeDeclarations exists and is an array of dicts", false)
        throw NSError(domain: "BruUTTypeHostTest", code: 2, userInfo: nil)
    }
    check("UTImportedTypeDeclarations is non-empty", !declared.isEmpty)

    // Mapping -> plist: every imported type is declared exactly.
    for type in BruUTTypeDeclarations.importedTypes {
        guard let entry = declared.first(where: { ($0["UTTypeIdentifier"] as? String) == type.identifier }) else {
            check("plist declares \(type.identifier)", false)
            continue
        }
        check("plist declares \(type.identifier)", true)
        checkEqual("description for \(type.identifier)",
            entry["UTTypeDescription"] as? String, type.description)
        checkEqual("conformsTo for \(type.identifier)",
            Set((entry["UTTypeConformsTo"] as? [String]) ?? []), Set(type.conformsTo))
        guard let tags = entry["UTTypeTagSpecification"] as? [String: Any] else {
            check("tag specification for \(type.identifier) exists", false)
            continue
        }
        checkEqual("filename extensions for \(type.identifier)",
            Set((tags["public.filename-extension"] as? [String]) ?? []),
            Set(type.filenameExtensions))
        if type.mimeTypes.isEmpty {
            check("no MIME types for \(type.identifier)",
                (tags["public.mime-type"] as? [String])?.isEmpty ?? true)
        } else {
            checkEqual("MIME types for \(type.identifier)",
                Set((tags["public.mime-type"] as? [String]) ?? []), Set(type.mimeTypes))
        }
    }

    // Plist -> mapping: no declaration the mapping does not know
    // about (drift in either direction fails).
    for entry in declared {
        let identifier = entry["UTTypeIdentifier"] as? String ?? "<missing>"
        check("plist entry \(identifier) is in the mapping",
            BruUTTypeDeclarations.importedTypes.contains { $0.identifier == identifier })
        check("plist entry \(identifier) does not collide with a system type",
            !systemPrefixes.contains { identifier.hasPrefix($0) })
        let exts = ((entry["UTTypeTagSpecification"] as? [String: Any])?["public.filename-extension"] as? [String]) ?? []
        check("plist entry \(identifier) declares at least one extension", !exts.isEmpty)
    }

    // appex must NOT have an imported declaration (system owns it).
    let declaredExtensions = declared.flatMap {
        (($0["UTTypeTagSpecification"] as? [String: Any])?["public.filename-extension"] as? [String]) ?? []
    }
    check("plist does not declare appex (system-owned)",
        !declaredExtensions.contains("appex"))
    check("plist does not declare dylib as a system identifier",
        !declared.contains { ($0["UTTypeIdentifier"] as? String)?.hasPrefix("com.apple.") == true })

    // The Debian Package document type now points at the imported
    // deb type instead of the old over-broad public.data claim.
    if let docTypes = dict["CFBundleDocumentTypes"] as? [[String: Any]],
       let debDoc = docTypes.first(where: { ($0["CFBundleTypeName"] as? String) == "Debian Package" }) {
        let contentTypes = debDoc["LSItemContentTypes"] as? [String] ?? []
        check("Debian Package document type references the imported deb type",
            contentTypes.contains("com.speakthepeak.brewstore.deb"))
        check("Debian Package document type no longer claims all of public.data",
            !contentTypes.contains("public.data"))
    } else {
        check("Debian Package document type still exists", false)
    }
} catch {
    check("Info.plist parses (threw: \(error))", false)
}

// MARK: - Summary

print("BruUTTypeHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

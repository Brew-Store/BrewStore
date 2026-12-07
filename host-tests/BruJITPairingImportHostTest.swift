// BruJITPairingImportHostTest.swift
//
// BrewStore v1.1.7 host test — Settings → JIT pairing-file Import
// does nothing (Devon, 2026-12-06 15:28 CST).
//
// THE BUG: in the JIT section the "Pairing file / Present|Missing"
// row was followed by ONE cramped HStack holding a plain-text
// "Import" button, a plain-text "Export" button AND the status
// message (jitPairingMessage). Import read as dead text, its tap
// target was a bare label, and the only success/failure feedback
// was squeezed out of that row — a failed import showed nothing
// at all. Worse, the Present/Missing flip waited on
// refreshJITStatus(), which awaits probeTunnel() (a real
// LocalDevVPN tunnel open + RSD handshake, no timeout) and
// checkDDIMounted() — when the VPN is off that stalls, so the row
// stayed "Missing" long after a successful import. From Devon's
// seat: tap Import, nothing changes. The signing sheet proves the
// right pattern — it re-reads BruInstaller.pairingFileExists
// synchronously right after import.
//
// THE FIX (v1.1.7):
//   1. Two SEPARATE full-width Label buttons, each on its own row
//      ("Import pairing file" / "Export pairing file"), status
//      message on its own caption row underneath.
//   2. The fileImporter completion flips the Present/Missing row
//      from the on-disk file synchronously (jitStatus snapshot
//      updated from BruInstaller.pairingFileExists) BEFORE the
//      probe-bound full refresh runs.
//   3. importJITPairingFile returns WHICH step failed (copy vs
//      install) instead of a bare Bool, so the message says what
//      broke; the temp staging file is cleaned up afterwards.
//   4. Both pairing pickers (Settings + signing sheet) resolve
//      their types through the shared 3-step fallback
//      (BruUTTypeDeclarations.resolvePickerTypes — the v1.0.8
//      pattern): the old `UTType(filenameExtension:
//      "mobiledevicepairing") ?? .data` never consulted the app's
//      declared imported type for an extension the system does
//      not declare. Export behaviour is unchanged (confirm alert
//      when a file is present, plain refusal when not).
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// SwiftUI views cannot compile on Linux, so this test cannot
// instantiate SettingsView or drive a real Files picker. It
// proves instead:
//   §1 — the shared resolver logic (the REAL
//        BruUTTypeDeclarations.resolvePickerTypes) with a
//        stand-in type: extension hit, imported-identifier
//        fallback, .data appended exactly once, order preserved.
//   §2 — the pairing-picker declarations: the extensions list,
//        the imported identifier for mobiledevicepairing, and
//        coverage for both requested extensions.
//   §3 — source-level facts for SettingsView: two separate Label
//        button rows, no shared HStack / bare-text buttons, the
//        message on its own row, the synchronous disk re-read
//        before the async refresh, and the specific failure
//        messages.
//   §4 — source-level facts for BrewSigningFlowView: the same
//        shared resolver (no bare helper left), layout untouched.
// Whether the picker actually opens and the buttons work on a
// real iPhone is only verifiable on device — see the queue
// file's on-device steps.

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

// MARK: - §1. The shared resolver logic (real code, stand-in type)

// Extension resolves -> used; identifier fallback -> used;
// both miss -> .data exactly once; order preserved.
let resolved = BruUTTypeDeclarations.resolvePickerTypes(
    forExtensions: ["plist", "mobiledevicepairing", "deb", "unknown"],
    data: "DATA",
    resolveExtension: { ext in ext == "plist" ? "PLIST-TYPE" : nil },
    resolveIdentifier: { ext in
        ext == "mobiledevicepairing" ? "IMPORTED-PAIRING" : nil
    }
)
checkEqual("resolver: system hit + identifier fallback + .data once, in order",
           resolved, ["PLIST-TYPE", "IMPORTED-PAIRING", "DATA"])

let allMiss = BruUTTypeDeclarations.resolvePickerTypes(
    forExtensions: ["a", "b", "c"],
    data: "DATA",
    resolveExtension: { _ in nil as String? },
    resolveIdentifier: { _ in nil as String? }
)
checkEqual("resolver: .data appended once for several misses",
           allMiss, ["DATA"])

let allHit = BruUTTypeDeclarations.resolvePickerTypes(
    forExtensions: ["x", "y"],
    data: "DATA",
    resolveExtension: { "TYPE-\($0)" },
    resolveIdentifier: { _ in nil as String? }
)
checkEqual("resolver: no .data when every extension resolves",
           allHit, ["TYPE-x", "TYPE-y"])

let identifierPreferredOverData = BruUTTypeDeclarations.resolvePickerTypes(
    forExtensions: ["mobiledevicepairing"],
    data: "DATA",
    resolveExtension: { _ in nil as String? },
    resolveIdentifier: { _ in "IMPORTED-PAIRING" }
)
checkEqual("resolver: identifier fallback beats .data",
           identifierPreferredOverData, ["IMPORTED-PAIRING"])

// MARK: - §2. Pairing-picker declarations

checkEqual("pairing picker extensions",
           BruUTTypeDeclarations.pairingPickerExtensions,
           ["plist", "mobiledevicepairing"])
checkEqual("mobiledevicepairing imported identifier",
           BruUTTypeDeclarations.importedTypeIdentifier(forExtension: "mobiledevicepairing"),
           "com.speakthepeak.brewstore.mobiledevicepairing")
check("mobiledevicepairing is covered", BruUTTypeDeclarations.isCovered("mobiledevicepairing"))
check("plist is covered", BruUTTypeDeclarations.isCovered("plist"))

// MARK: - Locate the repo tree (same convention as the toolbar test)

let fm = FileManager.default
let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
let candidateRoots = [envRoot, "../", ".", "../../brustore"]
    .compactMap { $0 }
    .map { ($0 as NSString).expandingTildeInPath }
var sourcesDir: String?
for root in candidateRoots {
    let dir = (root as NSString).appendingPathComponent("Sources/BrewStore")
    if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("Views/SourcesView.swift")) {
        sourcesDir = dir
        break
    }
}
check("Sources/BrewStore found (set $BRU_REPO or run from host-tests/)",
      sourcesDir != nil)

if let sourcesDir {
    func read(_ relative: String) -> String? {
        let path = (sourcesDir as NSString).appendingPathComponent(relative)
        return try? String(contentsOfFile: path, encoding: .utf8)
    }

    // MARK: - §3. SettingsView: separate buttons + live feedback

    if let settings = read("Settings/SettingsView.swift") {
        // Scope to the JIT section so the rest of Settings cannot
        // satisfy (or trip) these assertions.
        let sectionStart = settings.range(of: "private var jitSection")
        let sectionEnd = settings.range(of: "private var jitPairingPresent")
        var jit = ""
        if let start = sectionStart, let end = sectionEnd, start.lowerBound < end.lowerBound {
            jit = String(settings[start.lowerBound..<end.lowerBound])
        }
        check("jit section found", !jit.isEmpty)

        check("jit: Import is its own Label button row",
              jit.contains("Label(\"Import pairing file\", systemImage: \"square.and.arrow.down\")"))
        check("jit: Export is its own Label button row",
              jit.contains("Label(\"Export pairing file\", systemImage: \"square.and.arrow.up\")"))
        check("jit: no bare-text Import button left",
              !jit.contains("Button(\"Import\")"))
        check("jit: no bare-text Export button left",
              !jit.contains("Button(\"Export\")"))
        if let importLabel = jit.range(of: "Label(\"Import pairing file\""),
           let exportLabel = jit.range(of: "Label(\"Export pairing file\"") {
            let between = String(jit[importLabel.upperBound..<exportLabel.lowerBound])
            check("jit: Import and Export are separate Button blocks",
                  between.contains("}\n            Button {"))
        } else {
            check("jit: both Label buttons found for the separation check", false)
        }
        check("jit: status message is its own caption row",
              jit.contains("if let jitPairingMessage {\n                Text(jitPairingMessage)"))
        check("jit: Export still asks to confirm when a file is present",
              jit.contains("if jitPairingPresent {\n                    showingJITExportConfirm = true"))
        check("jit: Export still refuses plainly when no file is present",
              jit.contains("jitExportRefusal = true"))

        // The fileImporter completion: synchronous disk re-read
        // BEFORE the probe-bound async refresh, and specific
        // failure messages instead of one generic line.
        let importerStart = settings.range(of: ".fileImporter(")
        let importerEnd = settings.range(of: ".sheet(isPresented: $jitPreparing)")
        var importer = ""
        if let start = importerStart, let end = importerEnd, start.lowerBound < end.lowerBound {
            importer = String(settings[start.lowerBound..<end.lowerBound])
        }
        check("fileImporter block found", !importer.isEmpty)
        check("importer: picker types come from the shared resolver",
              importer.contains("allowedContentTypes: Self.pairingTypes"))
        check("importer: success message kept",
              importer.contains("jitPairingMessage = \"Pairing file imported.\""))
        check("importer: copy failure says the file could not be read",
              importer.contains("jitPairingMessage = \"Could not read that pairing file.\""))
        check("importer: install failure says the file could not be saved",
              importer.contains("jitPairingMessage = \"Could not save that pairing file.\""))
        check("importer: no generic failure message left",
              !importer.contains("Could not import that pairing file."))
        if let flip = importer.range(of: "status.pairingFilePresent = BruInstaller.pairingFileExists"),
           let refresh = importer.range(of: "Task { await refreshJITStatus() }") {
            check("importer: status flips from disk BEFORE the async refresh",
                  flip.lowerBound < refresh.lowerBound)
        } else {
            check("importer: sync disk flip + async refresh both present", false)
        }

        check("settings: import result distinguishes copy vs install failure",
              settings.contains("enum JITPairingImportResult")
                && settings.contains("case copyFailed")
                && settings.contains("case installFailed"))
        check("settings: temp staging file is cleaned up",
              settings.contains("defer { try? FileManager.default.removeItem(at: temp) }"))
        check("settings: pairing types use the shared resolver",
              settings.contains("BruUTTypeDeclarations.resolvePickerTypes(")
                && settings.contains("forExtensions: BruUTTypeDeclarations.pairingPickerExtensions"))
        check("settings: no bare mobiledevicepairingType helper left",
              !settings.contains("mobiledevicepairingType"))
    } else {
        check("SettingsView.swift readable", false)
    }

    // MARK: - §4. Signing sheet: same resolver, layout untouched

    if let sheet = read("Signing/Views/BrewSigningFlowView.swift") {
        check("sheet: picker types come from the shared resolver",
              sheet.contains("allowedContentTypes: Self.pairingTypes"))
        check("sheet: pairing types use the shared resolver",
              sheet.contains("BruUTTypeDeclarations.resolvePickerTypes("))
        check("sheet: no bare mobiledevicepairingType helper left",
              !sheet.contains("mobiledevicepairingType"))
        // Layout + behaviour untouched: the sheet already updated
        // its status synchronously and its message row stays as it
        // was — this release only changes its type resolution.
        check("sheet: sync status update after import intact",
              sheet.contains("hasPairingFile = BruInstaller.pairingFileExists"))
        check("sheet: pairing message row intact",
              sheet.contains("if let pairingMessage {"))
    } else {
        check("BrewSigningFlowView.swift readable", false)
    }

    // MARK: - §5. No bare pairing-type lookup anywhere in the tree

    var bareLookupFound = false
    var swiftFilesScanned = 0
    if let enumerator = fm.enumerator(atPath: sourcesDir) {
        for case let file as String in enumerator {
            guard file.hasSuffix(".swift") else { continue }
            let path = (sourcesDir as NSString).appendingPathComponent(file)
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            swiftFilesScanned += 1
            if text.contains("UTType(filenameExtension: \"mobiledevicepairing\")") {
                bareLookupFound = true
            }
        }
    }
    check("tree scanned for bare lookups", swiftFilesScanned > 0)
    check("no bare UTType(filenameExtension: \"mobiledevicepairing\") left anywhere",
          !bareLookupFound)
}

// MARK: - Summary

print("BruJITPairingImportHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

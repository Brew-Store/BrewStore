// BruAppRowTapHostTest.swift
//
// BrewStore v1.2.0 host test — tapping ANYWHERE on an Apps-tab row
// opens the Sign/Edit menu (the confirmationDialog).
//
// THE BUG (Devon, 2026-12-06): only tapping the app TITLE opened
// the Sign/Edit menu; tapping the app icon did nothing. Devon
// confirmed the same for signed rows (18:45 CST): "same with
// signed".
//
// THE CAUSE: the row IS one Button wrapping the whole HStack
// (AppsView.swift `appRow`, `Button { actionApp = app }` with
// `.buttonStyle(.plain)`), but it had NO `.contentShape` anywhere
// — the classic List + plain-Button hit-testing gap: a plain-style
// Button in a List only registers taps on the text, not on the
// image or the transparent areas.
//
// THE FIX (v1.2.0): `.contentShape(Rectangle())` on the row Button,
// so the full row rect (icon, title, subtitle, pills, chevron,
// empty space) is tappable. The Button + `.buttonStyle(.plain)`
// stay; it is NOT replaced with an `.onTapGesture` (that would
// fight the Button / contextMenu). The long-press contextMenu is
// untouched. One row builder serves signed and unsigned rows, so
// the fix covers both.
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// SwiftUI views cannot compile on Linux, so this test cannot
// instantiate AppsView or drive a real tap. It proves the
// source-level facts instead, and is explicit about the split:
//   §1 — the row Button in the real AppsView.swift carries a
//        Rectangle content shape, placed on the Button (after
//        .buttonStyle(.plain)).
//   §2 — the tap path is unchanged: the Button still sets
//        `actionApp`, still uses .plain, has no .onTapGesture,
//        the contextMenu is still there, and the
//        confirmationDialog is still bound to `actionApp` with
//        its Sign / Edit / Install / Cancel buttons.
//   §3 — one row builder serves both: a single `appRow(app)`
//        call site feeds every library row, no separate signed /
//        unsigned row builder exists, and the row body branches
//        on `app.isSigned` (signed rows go through the same
//        Button).
// Whether a tap on the icon actually opens the menu on a real
// iPhone is only verifiable on device — see the queue file's
// on-device steps.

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

// MARK: - Locate the repo tree
//
// Same convention as BruToolbarAddSourceHostTest's $BRU_REPO (else
// the usual relative layouts). Fails loudly if the tree is not found.

let fm = FileManager.default
let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
let candidateRoots = [envRoot, "../", ".", "../../brustore"]
    .compactMap { $0 }
    .map { ($0 as NSString).expandingTildeInPath }
var sourcesDir: String?
for root in candidateRoots {
    let dir = (root as NSString).appendingPathComponent("Sources/BrewStore")
    if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("Views/AppsView.swift")) {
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

    if let apps = read("Views/AppsView.swift") {
        // Scope the row: from the appRow definition to the next
        // top-level view builder after it (statusPills). Scoping
        // keeps checks on the row from matching the same words
        // elsewhere in the file (e.g. other Buttons).
        let rowStart = apps.range(of: "private func appRow(_ app: BruLibraryApp)")
        let rowEnd = apps.range(of: "@ViewBuilder\n    private func statusPills")
        var row = ""
        if let start = rowStart, let end = rowEnd, start.lowerBound < end.lowerBound {
            row = String(apps[start.lowerBound..<end.lowerBound])
        }
        check("appRow function found", !row.isEmpty)

        // MARK: - §1. The fix: full-rectangle hit shape

        check("row: Button sets actionApp = app",
              row.contains("Button { actionApp = app }"))
        check("row: Button uses .buttonStyle(.plain)",
              row.contains(".buttonStyle(.plain)"))
        check("row: .contentShape(Rectangle()) present",
              row.contains(".contentShape(Rectangle())"))
        if let plain = row.range(of: ".buttonStyle(.plain)"),
           let shape = row.range(of: ".contentShape(Rectangle())") {
            check("row: contentShape is on the Button (after .buttonStyle(.plain))",
                  plain.lowerBound < shape.lowerBound)
        } else {
            check("row: contentShape is on the Button (after .buttonStyle(.plain))", false)
        }
        check("row: icon is inside the Button label",
              row.contains("BruAppIconView(localIconURL: app.iconFileURL"))
        check("row: no .onTapGesture in the row (Button owns the tap)",
              !row.contains(".onTapGesture"))
        check("row: long-press contextMenu still present",
              row.contains(".contextMenu {"))

        // MARK: - §2. The dialog path is unchanged

        check("dialog: confirmationDialog still bound to actionApp",
              apps.contains(".confirmationDialog(")
                && apps.contains("presenting: actionApp"))
        check("dialog: Sign button still present",
              apps.contains("Button(\"Sign\")"))
        check("dialog: Edit button still present",
              apps.contains("Button(\"Edit\")"))
        check("dialog: Install button still present",
              apps.contains("Button(\"Install\")"))
        check("dialog: Cancel button still present",
              apps.contains("Button(\"Cancel\", role: .cancel)"))

        // MARK: - §3. One row builder for signed and unsigned

        let callSites = apps.components(separatedBy: "appRow(app)").count - 1
        check("single appRow(app) call site feeds every library row",
              callSites == 1)
        check("no separate signed/unsigned row builder",
              !apps.contains("signedRow") && !apps.contains("unsignedRow"))
        check("row body branches on app.isSigned (signed rows use the same Button)",
              row.contains("if app.isSigned"))
    } else {
        check("Views/AppsView.swift readable", false)
    }
}

print("BruAppRowTapHostTest: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)

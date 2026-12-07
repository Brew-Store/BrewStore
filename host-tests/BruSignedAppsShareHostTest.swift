// BruSignedAppsShareHostTest.swift
//
// BrewStore v1.1.5 host test — Signed Apps Share fix (Worker B).
//
// THE BUG (Devon, 2026-12-06): Settings → Signed Apps → swipe →
// Share does nothing — no share sheet, no file handed to another
// app. The Share action was a ShareLink inside `.swipeActions`,
// which has no presentation context on iOS, so the sheet silently
// never appears. Second suspect: the old `signedAppURL(for:)` just
// built a path and never checked the file exists, so a stale
// record handed ShareLink a missing file — also nothing.
//
// THE FIX (v1.1.5, view side — this worker): the swipe-action
// ShareLink is replaced by a plain Button that checks the file
// exists FIRST via the store (`signedAppExists` / `shareURL(for:)`,
// Worker A's store side) and presents the proven BruActivityView
// via `.sheet(item:)` — the pairing export's mechanism, reused,
// no third share mechanism invented. A missing file shows a plain
// "Signed file is gone" alert naming the app, with a Delete button
// that deletes the stale record (same immediate reconcile as the
// Delete swipe action) and a Cancel — never a silent nothing.
// The Delete swipe action and the rest of the view are untouched.
//
// THE AUDIT (same release): the other two ShareLinks were checked
// and LEFT ALONE — AppsView.swift:361 sits in a `.contextMenu`
// and BrewSigningFlowView.swift:527 is a normal button in a
// VStack; both have a real presentation context, unlike
// swipeActions, and neither is reported broken. This test pins
// both unchanged so a later "fix" cannot silently convert them.
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// SwiftUI views cannot compile on Linux, so this test cannot
// instantiate BruSignedAppsView or drive a real share sheet. It
// proves the source-level facts instead, and is explicit about
// the split:
//   §1 — zero ShareLink remain inside any `.swipeActions`
//        anywhere under Sources/BrewStore/ (tree-wide grep from
//        the test, brace-matched per block, comments stripped so
//        a comment explaining why ShareLink is NOT used cannot
//        trip it), and at least one swipeActions block was
//        actually scanned (no vacuous pass).
//   §2 — BrewSignedAppsView presents BruActivityView via
//        `.sheet(item:)`; the Share swipe action is a Button
//        calling shareSignedApp; shareSignedApp guards on
//        signedAppExists, shares via shareURL(for:), and arms
//        the missing-file alert otherwise; the alert names the
//        app, offers Delete (deleteSignedApp + immediate
//        reconcile) and Cancel; the Delete swipe action is
//        untouched.
//   §3 — the audited ShareLinks are unchanged (AppsView context
//        menu, SigningFlowView normal button) and the pairing
//        export's deliberate-no-ShareLink note is intact.
// Whether the share sheet actually appears and hands the file to
// another app on a real iPhone is only verifiable on device —
// see the queue file's on-device steps.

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
    if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("Signing/Views/BrewSignedAppsView.swift")) {
        sourcesDir = dir
        break
    }
}
check("Sources/BrewStore found (set $BRU_REPO or run from host-tests/)",
      sourcesDir != nil)

/// Extract every `.swipeActions { ... }` block from one file's
/// source, brace-matched from the opening `{` after `.swipeActions`.
func swipeActionsBlocks(in source: String) -> [String] {
    var blocks: [String] = []
    var searchFrom = source.startIndex
    while let hit = source.range(of: ".swipeActions", range: searchFrom..<source.endIndex),
          let open = source[hit.upperBound...].firstIndex(of: "{") {
        var depth = 0
        var i = open
        var end: String.Index? = nil
        while i < source.endIndex {
            let c = source[i]
            if c == "{" { depth += 1 }
            if c == "}" {
                depth -= 1
                if depth == 0 { end = source.index(after: i); break }
            }
            i = source.index(after: i)
        }
        if let end {
            blocks.append(String(source[open..<end]))
            searchFrom = end
        } else {
            break
        }
    }
    return blocks
}

/// Strip // line comments and /* */ block comments from Swift
/// source, string-aware (a "//" inside a string literal is not a
/// comment). Used for the ShareLink-absence checks: the word
/// ShareLink legitimately appears in comments explaining why it
/// is NOT used — only a ShareLink in code counts.
func stripComments(_ source: String) -> String {
    var out = ""
    var i = source.startIndex
    var inString = false
    var escaped = false
    while i < source.endIndex {
        let c = source[i]
        if inString {
            out.append(c)
            if escaped { escaped = false }
            else if c == "\\" { escaped = true }
            else if c == "\"" { inString = false }
            i = source.index(after: i)
            continue
        }
        if c == "\"" {
            inString = true
            out.append(c)
            i = source.index(after: i)
            continue
        }
        let next = source.index(after: i)
        if c == "/" && next < source.endIndex && source[next] == "/" {
            // Skip to end of line, keeping the newline.
            while i < source.endIndex && source[i] != "\n" {
                i = source.index(after: i)
            }
            continue
        }
        if c == "/" && next < source.endIndex && source[next] == "*" {
            i = source.index(after: next)
            while i < source.endIndex {
                if source[i] == "*" {
                    let after = source.index(after: i)
                    if after < source.endIndex && source[after] == "/" {
                        i = source.index(after: after)
                        break
                    }
                }
                i = source.index(after: i)
            }
            continue
        }
        out.append(c)
        i = next
    }
    return out
}

if let sourcesDir {
    func read(_ relative: String) -> String? {
        let path = (sourcesDir as NSString).appendingPathComponent(relative)
        return try? String(contentsOfFile: path, encoding: .utf8)
    }

    // MARK: - §1. Zero ShareLink inside any .swipeActions, tree-wide

    var swiftFiles: [String] = []
    if let enumerator = fm.enumerator(atPath: sourcesDir) {
        for case let rel as String in enumerator where rel.hasSuffix(".swift") {
            swiftFiles.append((sourcesDir as NSString).appendingPathComponent(rel))
        }
    }
    check("scanned at least one .swift file under Sources/BrewStore", !swiftFiles.isEmpty)

    var blocksScanned = 0
    var shareLinksInSwipeActions: [String] = []
    for path in swiftFiles {
        guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
        for block in swipeActionsBlocks(in: source) {
            blocksScanned += 1
            // Comments stripped: a comment explaining why
            // ShareLink is NOT used must not trip this check.
            if stripComments(block).contains("ShareLink") {
                shareLinksInSwipeActions.append((path as NSString).lastPathComponent)
            }
        }
    }
    check("at least one .swipeActions block scanned (no vacuous pass)", blocksScanned >= 1)
    check("zero ShareLink inside any .swipeActions anywhere under Sources/BrewStore",
          shareLinksInSwipeActions.isEmpty)
    if !shareLinksInSwipeActions.isEmpty {
        print("  ShareLink in .swipeActions found in: \(shareLinksInSwipeActions)")
    }

    // MARK: - §2. BrewSignedAppsView — the fix

    if let view = read("Signing/Views/BrewSignedAppsView.swift") {
        // Code only: the file's comments explain why ShareLink
        // is NOT used, so check the comment-stripped source.
        let viewCode = stripComments(view)
        check("SignedAppsView: no ShareLink anywhere in the file",
              !viewCode.contains("ShareLink"))

        // The Share swipe action is still a swipe action: a Button
        // with the same label + icon + blue tint, calling the
        // existence-gated helper.
        if let swipe = view.range(of: ".swipeActions") {
            let swipeBlock = String(view[swipe.lowerBound...])
            check("SignedAppsView: Share swipe action is a Button calling shareSignedApp(app)",
                  swipeBlock.contains("Button {") && swipeBlock.contains("shareSignedApp(app)"))
            check("SignedAppsView: Share label + icon kept",
                  swipeBlock.contains("Label(\"Share\", systemImage: \"square.and.arrow.up\")"))
            check("SignedAppsView: Share still tinted blue",
                  swipeBlock.contains(".tint(.blue)"))
        } else {
            check("SignedAppsView: .swipeActions block found", false)
        }

        // The share sheet: item-driven BruActivityView, the
        // pairing export's mechanism.
        check("SignedAppsView: share sheet is .sheet(item: $shareItem)",
              view.contains(".sheet(item: $shareItem)"))
        check("SignedAppsView: sheet presents BruActivityView with the file URL",
              view.contains("BruActivityView(activityItems: [item.url])"))
        check("SignedAppsView: shareItem is a BruPairingExportItem (reused, no new mechanism)",
              view.contains("@State private var shareItem: BruPairingExportItem?"))

        // The existence gate: check first, share only when present.
        // shareURL(for:) returns URL? (nil when the file is gone),
        // so the guard unwraps it too — the two agree, and a nil
        // can only land in the alert path.
        check("SignedAppsView: shareSignedApp guards on store.signedAppExists(app)",
              view.contains("guard store.signedAppExists(app),"))
        check("SignedAppsView: shareSignedApp unwraps store.shareURL(for: app) (URL?)",
              view.contains("let url = store.shareURL(for: app) else"))
        check("SignedAppsView: present file shared via the unwrapped URL",
              view.contains("BruPairingExportItem(url: url)"))
        check("SignedAppsView: missing file arms missingShareApp (never a silent nothing)",
              view.contains("missingShareApp = app"))

        // Cross-check against the store's landed signatures
        // (Worker A): the view's calls must match them, or the
        // view would not compile.
        if let store = read("Signing/BrewCertificateStore.swift") {
            check("Store: signedAppExists(_:) -> Bool exists",
                  store.contains("func signedAppExists(_ app: BruSignedApp) -> Bool"))
            check("Store: shareURL(for:) -> URL? exists",
                  store.contains("func shareURL(for app: BruSignedApp) -> URL?"))
        } else {
            check("BrewCertificateStore.swift readable", false)
        }

        // The missing-file alert: names the app, Delete + Cancel.
        check("SignedAppsView: \"Signed file is gone\" alert exists",
              view.contains(".alert(\"Signed file is gone\""))
        check("SignedAppsView: alert message names the app via displayName",
              view.contains("missingShareApp?.displayName"))
        if let alert = view.range(of: ".alert(\"Signed file is gone\"") {
            let alertBlock = String(view[alert.lowerBound...])
            // Scope to the alert: cut at the next .alert (the
            // re-sign one) so the re-sign OK button cannot satisfy
            // the Delete/Cancel checks.
            let scoped: String
            if let next = alertBlock.range(of: ".alert(\"Could not re-sign\"") {
                scoped = String(alertBlock[..<next.lowerBound])
            } else {
                scoped = alertBlock
            }
            check("SignedAppsView: alert Delete deletes the stale record",
                  scoped.contains("Button(\"Delete\", role: .destructive)")
                    && scoped.contains("store.deleteSignedApp(app)"))
            check("SignedAppsView: alert Delete reconciles immediately (same as Delete swipe action)",
                  scoped.contains("state.reconcileLibrary(force: true)"))
            check("SignedAppsView: alert has a Cancel that keeps the record",
                  scoped.contains("Button(\"Cancel\", role: .cancel)"))
        } else {
            check("SignedAppsView: missing-file alert block found", false)
        }

        // The Delete swipe action is untouched.
        check("SignedAppsView: Delete swipe action untouched (deleteSignedApp + immediate reconcile)",
              view.contains("Button(\"Delete\", role: .destructive) {")
                && view.contains("store.deleteSignedApp(app)")
                && view.contains("Task { await state.reconcileLibrary(force: true) }"))
    } else {
        check("BrewSignedAppsView.swift readable", false)
    }

    // MARK: - §3. Audit — the other two ShareLinks unchanged

    if let apps = read("Views/AppsView.swift") {
        check("AppsView: context-menu ShareLink unchanged (Share / Export, app.fileURL)",
              apps.contains("ShareLink(item: app.fileURL)")
                && apps.contains("Label(\"Share / Export\""))
        if let menu = apps.range(of: ".contextMenu {") {
            let menuBlock = String(apps[menu.lowerBound...])
            check("AppsView: ShareLink sits in a .contextMenu (real presentation context)",
                  menuBlock.contains("ShareLink(item: app.fileURL)"))
        } else {
            check("AppsView: .contextMenu block found", false)
        }
    } else {
        check("AppsView.swift readable", false)
    }

    if let flow = read("Signing/Views/BrewSigningFlowView.swift") {
        check("SigningFlowView: normal-button ShareLink unchanged (Share Signed IPA)",
              flow.contains("ShareLink(item: result.signedIPAURL)")
                && flow.contains("Label(\"Share Signed IPA\""))
        check("SigningFlowView: pairing export still deliberately avoids ShareLink",
              flow.contains("ShareLink is deliberately NOT used here"))
        check("SigningFlowView: pairing export still presents BruActivityView via .sheet(item:)",
              flow.contains(".sheet(item: $exportItem)")
                && flow.contains("BruActivityView(activityItems: [item.url])"))
    } else {
        check("BrewSigningFlowView.swift readable", false)
    }
}

// MARK: - Summary

print("BruSignedAppsShareHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

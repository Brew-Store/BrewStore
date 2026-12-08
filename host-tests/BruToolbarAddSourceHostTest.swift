// BruToolbarAddSourceHostTest.swift
//
// BrewStore v1.1.4 host test — Sources-tab toolbar "Add Source"
// button must show a red "+" AND the text "Add Source".
//
// THE BUG (Devon, 2026-12-06): the top-right button in the Sources
// tab should be "just a + sign with text". In source it ALREADY was
// an HStack of a red plus + Text("Add Source") — but on Devon's
// iPhone only the "+" showed. The toolbar environment defaults
// toolbar labels to icon-only, which collapsed the label.
//
// THE FIX (v1.1.4): the toolbar button's label is now a
// `Label("Add Source", systemImage: "plus")` with an explicit
// `.labelStyle(.titleAndIcon)` forced on it, which overrides the
// toolbar's icon-only default. The red-plus-only rule (v1.0.11) is
// kept: the red foreground is applied to the Image inside the
// Label's icon closure, never to the Label as a whole (which would
// recolour the text too). The empty-state "Add Source" button is
// untouched, and the tap behaviour (opens the same Add Source
// sheet) is unchanged.
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// SwiftUI views cannot compile on Linux, so this test cannot
// instantiate SourcesView or drive a real toolbar. It proves the
// source-level facts instead, and is explicit about the split:
//   §1 — the toolbar button in the real SourcesView.swift uses a
//        Label with a title + a red-plus icon and forces
//        .labelStyle(.titleAndIcon); the old HStack label is gone
//        from the toolbar; the button still opens the Add Source
//        sheet.
//   §2 — the empty-state button is untouched (same HStack, red
//        plus, bordered style).
//   §3 — the version bump (1.3.1 build 29) is in all three places.
// Whether the text actually renders next to the "+" on a real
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
// Same convention as BruAppsDialogHostTest's $BRU_REPO (else the
// usual relative layouts). Fails loudly if the tree is not found.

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
    // Repo root is Sources/BrewStore's grandparent (holds
    // ipeddle.toml and Info.plist).
    let repoRoot = ((sourcesDir as NSString).deletingLastPathComponent as NSString)
        .deletingLastPathComponent

    // MARK: - §1. Toolbar button (the fix)

    if let sources = read("Views/SourcesView.swift") {
        // The toolbar block: from the primaryAction item to the
        // .refreshable that follows it. Scoping the checks to this
        // region keeps the empty-state button's HStack from
        // satisfying (or tripping) the toolbar assertions.
        let toolbarStart = sources.range(of: "ToolbarItem(placement: .primaryAction)")
        let toolbarEnd = sources.range(of: ".refreshable {")
        var toolbar = ""
        if let start = toolbarStart, let end = toolbarEnd, start.lowerBound < end.lowerBound {
            toolbar = String(sources[start.lowerBound..<end.lowerBound])
        }
        check("toolbar block found", !toolbar.isEmpty)

        check("toolbar: label is a Label with the \"Add Source\" title",
              toolbar.contains("Label {") && toolbar.contains("Text(\"Add Source\")"))
        check("toolbar: Label icon is the plus image",
              toolbar.contains("Image(systemName: \"plus\")"))
        check("toolbar: plus is red (BrewStore.red, #FF3B30)",
              toolbar.contains(".foregroundStyle(BrewStore.red)"))
        check("toolbar: Label forces .labelStyle(.titleAndIcon)",
              toolbar.contains(".labelStyle(.titleAndIcon)"))
        check("toolbar: old HStack label is gone",
              !toolbar.contains("HStack(spacing: 4)"))
        check("toolbar: red is applied only once (to the icon, not the Label)",
              toolbar.components(separatedBy: ".foregroundStyle(BrewStore.red)").count - 1 == 1)
        check("toolbar: button still opens the Add Source sheet",
              toolbar.contains("Button { showingAdd = true }")
                && sources.contains(".sheet(isPresented: $showingAdd)"))

        // MARK: - §2. Empty-state button untouched

        if let emptyRange = sources.range(of: "private var emptyState") {
            let emptyState = String(sources[emptyRange.lowerBound...])
            check("empty state: still an HStack with red plus + \"Add Source\"",
                  emptyState.contains("HStack(spacing: 4)")
                    && emptyState.contains("Image(systemName: \"plus\")")
                    && emptyState.contains(".foregroundStyle(BrewStore.red)")
                    && emptyState.contains("Text(\"Add Source\")"))
            check("empty state: still .bordered (not prominent)",
                  emptyState.contains(".buttonStyle(.bordered)"))
            check("empty state: no Label/titleAndIcon crept in",
                  !emptyState.contains(".labelStyle(.titleAndIcon)"))
        } else {
            check("empty-state section found", false)
        }
    } else {
        check("SourcesView.swift readable", false)
    }

    // MARK: - §3. Version bump in all three places

    func readRoot(_ name: String) -> String? {
        let path = (repoRoot as NSString).appendingPathComponent(name)
        return try? String(contentsOfFile: path, encoding: .utf8)
    }
    if let toml = readRoot("ipeddle.toml") {
        check("ipeddle.toml: version 1.3.1", toml.contains("version = \"1.3.1\""))
        check("ipeddle.toml: build 29", toml.contains("build = \"29\""))
    } else {
        check("ipeddle.toml readable", false)
    }
    if let plist = readRoot("Info.plist") {
        check("Info.plist: CFBundleShortVersionString 1.3.1",
              plist.contains("<string>1.3.1</string>"))
        check("Info.plist: CFBundleVersion 29",
              plist.contains("<string>29</string>"))
    } else {
        check("Info.plist readable", false)
    }
    if let models = read("BrewModels.swift") {
        check("BrewModels: version 1.3.1",
              models.contains("static let version = \"1.3.1\""))
        check("BrewModels: build 29",
              models.contains("static let build = \"29\""))
    } else {
        check("BrewModels.swift readable", false)
    }
}

// MARK: - Summary

print("BruToolbarAddSourceHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

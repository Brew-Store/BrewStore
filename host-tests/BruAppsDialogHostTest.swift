// BruAppsDialogHostTest.swift
//
// BrewStore v1.1.0 host test — dialog-dismissal staleness fix
// (Worker C).
//
// THE BUG (Devon, 2026-12-06): after cancelling a sign, switching
// tabs and back to the Apps tab immediately re-showed the
// Sign/Edit options. Cause: the "App options" confirmationDialog
// in AppsView.swift used `isPresented: .constant(actionApp !=
// nil)` — a CONSTANT binding — and only its Cancel button cleared
// `actionApp`. The Sign button (presentSigning, no clear) and the
// Edit button (sets editingApp, no clear) both left actionApp
// non-nil, so when the Apps view re-appeared after a tab switch,
// SwiftUI re-presented the dialog unprompted.
//
// THE FIX (v1.1.0): every `.constant(x != nil)` presentation in
// the app now uses a real Binding whose setter nils the state on
// ANY dismissal (`set: { if !$0 { x = nil } }`), and the dialog's
// Sign/Edit/Install buttons clear `actionApp` first. The same
// latent staleness (a system/tab-switch dismissal leaving the
// state set, re-presenting on return) applied to every alert in
// the app, so all 17 sites were converted — see the audit table
// in this file's §3.
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// SwiftUI views cannot compile on Linux, so this test cannot
// instantiate AppsView or drive a real confirmationDialog. It
// proves two things instead, and is explicit about the split:
//   §1 — STATE SEMANTICS: the exact binding pattern the
//        production code now uses (get: state != nil, set:
//        nil-on-false), re-implemented generically against the
//        REAL BruLibraryApp type, behaves correctly on every
//        dismissal path (Sign/Edit/Install/Cancel taps, system
//        dismiss), and the OLD constant pattern provably leaves
//        the state set on those same paths (the test would have
//        FAILED on v1.0.12 behaviour). The mirror is labelled as
//        a mirror wherever it appears — it is not the view.
//   §2 — SOURCE PROOF: the real production files actually use
//        that pattern — no `.constant(` remains anywhere under
//        Sources/, the dialog binding's setter nils actionApp,
//        and Sign/Edit/Install each clear actionApp.
//   NOT proven on host: that SwiftUI on a real iPhone re-presents
//   (or stops re-presenting) the dialog on tab return. That needs
//   the on-device steps in BUILD-NOTES.md: open App options,
//   tap Sign, cancel the sign, switch tabs, return — the dialog
//   must NOT re-appear.
//
// SOURCES: the real BrewModels.swift (for BruLibraryApp) via
// COMMON_SOURCES, as in BruJITHostTest.swift. No fixtures, no
// network, no disk writes (source reads only).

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

// MARK: - §1. State semantics (mirror of the production pattern)
//
// TestBinding mirrors SwiftUI.Binding's get/set contract only:
// a get closure and a set closure. It is NOT SwiftUI.Binding and
// nothing here claims the view was compiled.

struct TestBinding<Value> {
    var get: () -> Value
    var set: (Value) -> Void
    var wrappedValue: Value {
        get { get() }
        nonmutating set { set(newValue) }
    }
}

/// Mirror of the AppsView dialog state: the @State vars plus the
/// exact button handlers the production code now uses (clear
/// actionApp FIRST, then do the button's own work).
final class AppsDialogState {
    var actionApp: BruLibraryApp?
    var editingApp: BruLibraryApp?
    /// Stands in for signingCoordinator.presentSigning(for:).
    var signPresentedFor: URL?
    /// Stands in for installSigned(app).
    var installStartedFor: String?

    /// The v1.1.0 production binding, verbatim in structure:
    /// `Binding(get: { actionApp != nil },
    ///         set: { if !$0 { actionApp = nil } })`.
    var dialogBinding: TestBinding<Bool> {
        TestBinding(
            get: { [weak self] in self?.actionApp != nil },
            set: { [weak self] newValue in
                if !newValue { self?.actionApp = nil }
            }
        )
    }

    /// The v1.0.12 production binding, verbatim in structure:
    /// `.constant(actionApp != nil)` — a setter that does
    /// nothing, so no dismissal path can ever clear the state.
    var oldConstantBinding: TestBinding<Bool> {
        TestBinding(
            get: { [weak self] in self?.actionApp != nil },
            set: { _ in }
        )
    }

    func tapSign(app: BruLibraryApp) {
        actionApp = nil
        signPresentedFor = app.fileURL
    }

    func tapEdit(app: BruLibraryApp) {
        actionApp = nil
        editingApp = app
    }

    func tapInstall(app: BruLibraryApp) {
        actionApp = nil
        installStartedFor = app.id
    }

    func tapCancel() {
        actionApp = nil
    }
}

/// The same pattern, generically, for the `T?`-driven alerts
/// (deleteApp / importError / installFailure / ...): get reads
/// non-nil, set nils on false.
final class OptionalPresentation<T> {
    var value: T?
    var binding: TestBinding<Bool> {
        TestBinding(
            get: { [weak self] in self?.value != nil },
            set: { [weak self] newValue in
                if !newValue { self?.value = nil }
            }
        )
    }
}

func makeTestApp(signed: Bool = false) -> BruLibraryApp {
    BruLibraryApp(
        id: "test-app-id",
        name: "Test App",
        bundleID: "com.example.test",
        version: "1.0",
        fileName: "Test.ipa",
        isSigned: signed,
        expiryDate: nil,
        iconFileName: nil,
        dateAdded: Date(),
        sourceName: "Test",
        selectedTweakIDs: [],
        signingOptions: nil
    )
}

// --- §1a. The reported bug, fixed: Sign tap path ---

do {
    let state = AppsDialogState()
    let app = makeTestApp()
    state.actionApp = app
    check("dialog reads presented while actionApp set", state.dialogBinding.wrappedValue == true)
    state.tapSign(app: app)
    check("Sign tap clears actionApp", state.actionApp == nil)
    check("dialog binding reads false after Sign tap", state.dialogBinding.wrappedValue == false)
    check("Sign still presents the signing sheet for the app",
          state.signPresentedFor == app.fileURL)
    // Tab switch + return: the view re-reads the binding.
    check("no re-present on tab return after Sign", state.dialogBinding.wrappedValue == false)
}

// --- §1b. Edit tap path ---

do {
    let state = AppsDialogState()
    let app = makeTestApp()
    state.actionApp = app
    state.tapEdit(app: app)
    check("Edit tap clears actionApp", state.actionApp == nil)
    check("dialog binding reads false after Edit tap", state.dialogBinding.wrappedValue == false)
    check("Edit still opens the edit sheet for the app", state.editingApp == app)
    check("no re-present on tab return after Edit", state.dialogBinding.wrappedValue == false)
}

// --- §1c. Install tap path (signed row; same flaw as Sign/Edit) ---

do {
    let state = AppsDialogState()
    let app = makeTestApp(signed: true)
    state.actionApp = app
    state.tapInstall(app: app)
    check("Install tap clears actionApp", state.actionApp == nil)
    check("dialog binding reads false after Install tap", state.dialogBinding.wrappedValue == false)
    check("Install still starts for the app", state.installStartedFor == app.id)
    check("no re-present on tab return after Install", state.dialogBinding.wrappedValue == false)
}

// --- §1d. Cancel tap + system dismiss (binding set false) ---

do {
    let state = AppsDialogState()
    let app = makeTestApp()
    state.actionApp = app
    state.tapCancel()
    check("Cancel tap clears actionApp", state.actionApp == nil)
    check("dialog binding reads false after Cancel", state.dialogBinding.wrappedValue == false)

    // System dismiss: SwiftUI calls the binding setter with
    // false when the dialog goes away without a button tap
    // (tab switch, view disappearance). This is the path the
    // constant binding could never handle.
    state.actionApp = app
    check("dialog reads presented before system dismiss", state.dialogBinding.wrappedValue == true)
    state.dialogBinding.wrappedValue = false
    check("system dismiss clears actionApp", state.actionApp == nil)
    check("dialog binding reads false after system dismiss", state.dialogBinding.wrappedValue == false)
    check("no re-present on tab return after system dismiss",
          state.dialogBinding.wrappedValue == false)
}

// --- §1e. Setting the binding true must NOT clear anything ---

do {
    let state = AppsDialogState()
    let app = makeTestApp()
    state.actionApp = app
    state.dialogBinding.wrappedValue = true
    check("binding set true leaves actionApp set", state.actionApp == app)
    check("dialog still reads presented after set true", state.dialogBinding.wrappedValue == true)
}

// --- §1f. The old pattern provably exhibits the bug ---
//
// Same state, same taps, but the v1.0.12 constant binding: the
// Sign/Edit taps still clear (they are the button fix), but a
// system dismiss — or any tap that relied on the binding —
// leaves actionApp set and the dialog re-presents. This is the
// control arm: it MUST show the stale state, or this test could
// not discriminate fixed from broken.

do {
    let state = AppsDialogState()
    let app = makeTestApp()
    state.actionApp = app
    // Pre-button-fix behaviour: Sign without the clear (v1.0.12
    // button body) leaves actionApp set under EITHER binding.
    // Here we show the binding half: even if the button cleared,
    // a system dismiss under the constant binding cannot clear.
    state.oldConstantBinding.wrappedValue = false
    check("OLD pattern: system dismiss leaves actionApp set (the bug)",
          state.actionApp == app)
    check("OLD pattern: dialog still reads presented after dismiss (re-show)",
          state.oldConstantBinding.wrappedValue == true)
}

// --- §1g. The alert pattern, generically (delete/import/install) ---

do {
    let alert = OptionalPresentation<String>()
    check("alert binding reads false while nil", alert.binding.wrappedValue == false)
    alert.value = "boom"
    check("alert binding reads true while set", alert.binding.wrappedValue == true)
    alert.binding.wrappedValue = false  // system dismiss
    check("alert system dismiss clears the error", alert.value == nil)
    check("alert binding reads false after system dismiss", alert.binding.wrappedValue == false)

    // The JIT alerts' computed gets (isSuccess / isFailure):
    // setting false must still nil the whole outcome.
    enum Outcome { case success; case failure }
    let jit = OptionalPresentation<Outcome>()
    jit.value = .success
    let successBinding = TestBinding<Bool>(
        get: { jit.value == .success },
        set: { if !$0 { jit.value = nil } }
    )
    check("JIT success alert reads true while outcome is success",
          successBinding.wrappedValue == true)
    successBinding.wrappedValue = false
    check("JIT success dismiss nils the whole outcome", jit.value == nil)
    check("JIT success alert reads false after dismiss", successBinding.wrappedValue == false)
}

// MARK: - §2. Source proof (the real production files)
//
// Reads the repo tree (found via $BRU_REPO, else the usual
// relative layouts — same convention as BruUTTypeHostTest's
// $BRU_INFO_PLIST). Fails loudly if the tree is not found.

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

    // --- §2a. AppsView: the reported dialog ---
    if let apps = read("Views/AppsView.swift") {
        check("AppsView: no .constant( presentation remains",
              !apps.contains(".constant("))
        check("AppsView: dialog uses a real Binding",
              apps.contains("isPresented: Binding("))
        check("AppsView: dialog binding setter nils actionApp",
              apps.contains("set: { if !$0 { actionApp = nil } }"))
        check("AppsView: dialog still presents the actionApp",
              apps.contains("presenting: actionApp"))
        check("AppsView: Sign button clears actionApp before presenting signing",
              apps.contains("actionApp = nil\n                signingCoordinator.presentSigning"))
        check("AppsView: Edit button clears actionApp",
              apps.contains("actionApp = nil\n            editingApp = app"))
        check("AppsView: Install button clears actionApp",
              apps.contains("actionApp = nil\n                Task { await installSigned(app) }"))
        check("AppsView: Cancel button still clears actionApp",
              apps.contains("Button(\"Cancel\", role: .cancel) { actionApp = nil }"))
        // Setter + Install + Sign + Edit + Cancel = 5 clears.
        let clears = apps.components(separatedBy: "actionApp = nil").count - 1
        checkEqual("AppsView: exactly 5 actionApp = nil clears (setter, Install, Sign, Edit, Cancel)",
                   clears, 5)
        // All eight AppsView presentations converted (v1.3.1
        // build 31 adds the two Updates alerts, same pattern).
        let bindingCount = apps.components(separatedBy: "isPresented: Binding(").count - 1
        checkEqual("AppsView: 8 real-Binding presentations (dialog + Delete + 2 JIT + import + install + 2 updates)",
                   bindingCount, 8)
    } else {
        check("AppsView.swift readable", false)
    }

    // --- §2b. Audit table: every other .constant site, fixed ---
    // (file, state var, presentations) — each must now use a real
    // Binding whose setter nils that var, with no .constant( left.
    let audit: [(file: String, stateVar: String, sites: Int)] = [
        ("Views/SourcesView.swift", "addError", 1),
        ("Views/TodayView.swift", "downloadError", 2),
        ("Views/TweaksView.swift", "tweakError", 1),
        ("Views/TweaksView.swift", "downloadError", 1),
        ("Views/BrewSourceDetailView.swift", "downloadError", 1),
        ("Signing/Views/BrewSignedAppsView.swift", "resignError", 1),
        ("Signing/Views/BrewSigningFlowView.swift", "signError", 1),
        ("Signing/Views/BrewSigningFlowView.swift", "installFailure", 1),
        ("Settings/SettingsView.swift", "clearError", 1),
        ("Settings/SettingsView.swift", "jitPrepareFailure", 1),
    ]
    for entry in audit {
        guard let text = read(entry.file) else {
            check("\(entry.file) readable", false)
            continue
        }
        check("\(entry.file): no .constant( remains", !text.contains(".constant("))
        let setter = "set: { if !$0 { \(entry.stateVar) = nil } }"
        let hits = text.components(separatedBy: setter).count - 1
        check("\(entry.file): \(entry.stateVar) binding setter nils on dismiss (\(hits) site(s), expected \(entry.sites))",
              hits == entry.sites)
    }

    // --- §2c. Repo-wide sweep: no .constant( in ANY Swift source ---
    var constantFiles: [String] = []
    var swiftCount = 0
    if let enumerator = fm.enumerator(atPath: sourcesDir) {
        for case let item as String in enumerator where item.hasSuffix(".swift") {
            swiftCount += 1
            let path = (sourcesDir as NSString).appendingPathComponent(item)
            if let text = try? String(contentsOfFile: path, encoding: .utf8),
               text.contains(".constant(") {
                constantFiles.append(item)
            }
        }
    }
    check("repo-wide sweep scanned Swift sources (\(swiftCount) files)", swiftCount > 0)
    check("repo-wide: no .constant( in any Swift source (\(constantFiles.joined(separator: ", ")))",
          constantFiles.isEmpty)

    // --- §2d. The signing sheet itself is untouched ---
    if let content = read("ContentView.swift") {
        check("ContentView: signing sheet still bound to isPresentingSigning",
              content.contains("isPresentingSigning"))
        check("ContentView: signing sheet untouched (no actionApp here)",
              !content.contains("actionApp"))
    } else {
        check("ContentView.swift readable", false)
    }
}

// MARK: - Summary

print("BruAppsDialogHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

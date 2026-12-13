// BruSelfUpdateHostTest.swift
//
// BrewStore v1.3.0 host test — self-update: the GitHub release
// check, the Settings "Update BrewStore" button's decisions, the
// self-install countdown (3→2→1 + suspend), and the launch
// "Update Found" popup.
//
// v1.3.1 build 29: the countdown no longer starts when the
// install is handed off — the installer ARMS a prompt watcher
// (BruSelfInstallPromptWatch) and the countdown starts only
// after the system prompt's outcome is known: Install (the app
// backgrounded after the prompt) runs the countdown/suspend
// path; Cancel (prompt dismissed, app active again, never
// backgrounded) starts no countdown and suspends nothing.
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// The pure logic (release decode, version compare, check-result
// mapping, trigger detection, countdown state machine, button
// pre-flight, prompt-outcome state machine) runs for real — it
// is Foundation-only. The UIKit halves (the countdown
// UIAlertController + suspend, the SwiftUI alerts, the
// sign/install flow, the scene-phase feed) cannot compile on
// Linux, so those are source proof, stated as such in each
// section:
//   §1 — GitHub release decode (real decode).
//   §2 — Version comparison (real compare).
//   §3 — Launch-check result mapping (real mapping).
//   §4 — Self-install trigger detection (real detection).
//   §5 — Countdown state machine (real ticks).
//   §6 — Update-button pre-flight (real decisions).
//   §7 — Source proof: repo identity in one place, Devon's exact
//        popup strings, the suspend call after the install
//        handoff, the launch-check wiring, no auto-download from
//        the popup, the Settings flow's no-certificate message and
//        unsigned-IPA deletion, the prompt-watcher arming +
//        lifecycle feed.
//   §8 — Prompt-outcome state machine (real decisions).
// Whether the countdown actually shows and the app actually
// suspends on a real iPhone — and whether the real GitHub release
// round-trips — is only verifiable on device AFTER the publish
// step (the repo does not exist yet at build time).
// NOTE (build 29, honest limit): the lifecycle alone cannot
// tell Install from Cancel when tapping Install leaves the app
// in the foreground — the app stays frontmost while the new
// version downloads, never backgrounding — so the watcher ALSO
// listens for the installd fetch: installd only fetches the
// .ipa from BrewStore's own embedded OTA server after the user
// taps Install, so a fetch observed while armed IS Install,
// whatever the app does on screen (see §8j + §7h). Cancel
// produces no fetch, so no countdown ever starts on a Cancel.
// Only Devon can confirm on device that tapping Install shows
// the countdown and tapping Cancel shows nothing.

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

func decodeRelease(_ json: String) -> BruGitHubRelease? {
    try? JSONDecoder().decode(BruGitHubRelease.self, from: Data(json.utf8))
}

// MARK: - §1. GitHub release decode

let releaseJSON = """
{
  "tag_name": "v1.4.0",
  "assets": [
    { "name": "BrewStore-1.4.0-source.zip", "browser_download_url": "https://github.com/Brew-Store/BrewStore/releases/download/v1.4.0/BrewStore-1.4.0-source.zip" },
    { "name": "BrewStore-v1.4.0.ipa", "browser_download_url": "https://github.com/Brew-Store/BrewStore/releases/download/v1.4.0/BrewStore-v1.4.0.ipa" }
  ]
}
"""
if let release = decodeRelease(releaseJSON) {
    check("§1: tag v1.4.0 decodes to version 1.4.0", release.version == "1.4.0")
    check("§1: IPA asset is the .ipa, not the source zip",
          release.ipaAsset?.name == "BrewStore-v1.4.0.ipa")
    check("§1: IPA asset carries the browser_download_url",
          release.ipaAsset?.downloadURL?.absoluteString == "https://github.com/Brew-Store/BrewStore/releases/download/v1.4.0/BrewStore-v1.4.0.ipa")
} else {
    check("§1: release JSON decodes", false)
}

let noIpaJSON = """
{ "tag_name": "v1.4.0", "assets": [
  { "name": "BrewStore-1.4.0-source.zip", "browser_download_url": "https://example.com/x.zip" }
] }
"""
if let release = decodeRelease(noIpaJSON) {
    check("§1: release with no .ipa asset has no IPA asset", release.ipaAsset == nil)
} else {
    check("§1: no-IPA release JSON decodes", false)
}

let bareTagJSON = """
{ "tag_name": "1.4.0", "assets": [
  { "name": "other-1.4.0.ipa", "browser_download_url": "https://example.com/other.ipa" }
] }
"""
if let release = decodeRelease(bareTagJSON) {
    check("§1: tag without leading v decodes as-is", release.version == "1.4.0")
    check("§1: any .ipa asset is picked when no BrewStore-prefixed one exists",
          release.ipaAsset?.name == "other-1.4.0.ipa")
} else {
    check("§1: bare-tag release JSON decodes", false)
}

// MARK: - §2. Version comparison

check("§2: 1.4.0 is newer than 1.3.0", BruSelfUpdate.isNewer(latest: "1.4.0", than: "1.3.0"))
check("§2: 1.3.0 is not newer than 1.3.0", !BruSelfUpdate.isNewer(latest: "1.3.0", than: "1.3.0"))
check("§2: 1.2.0 is not newer than 1.3.0", !BruSelfUpdate.isNewer(latest: "1.2.0", than: "1.3.0"))
check("§2: numeric, not lexicographic (1.10.0 > 1.9.0)", BruSelfUpdate.isNewer(latest: "1.10.0", than: "1.9.0"))
check("§2: 1.3 == 1.3.0 (missing components are 0)", BruSelfUpdate.compareVersions("1.3", "1.3.0") == .orderedSame)
check("§2: leading v is ignored (v1.4.0 > 1.3.0)", BruSelfUpdate.isNewer(latest: "v1.4.0", than: "1.3.0"))
check("§2: 2.0.0 is newer than 1.9.9", BruSelfUpdate.isNewer(latest: "2.0.0", than: "1.9.9"))

// MARK: - §3. Launch-check result mapping

func result(_ release: BruGitHubRelease?, current: String) -> BruSelfUpdate.CheckResult {
    BruSelfUpdate.checkResult(release: release, currentVersion: current)
}

if case .unavailable = result(nil, current: "1.3.0") {
    check("§3: no release (fetch failed / none published yet) is silent (.unavailable)", true)
} else {
    check("§3: no release (fetch failed / none published yet) is silent (.unavailable)", false)
}
if let release = decodeRelease(releaseJSON) {
    if case .updateAvailable(let version, let url) = result(release, current: "1.3.0") {
        check("§3: newer release is updateAvailable with its version", version == "1.4.0")
        check("§3: newer release is updateAvailable with the IPA download URL",
              url.absoluteString.contains("BrewStore-v1.4.0.ipa"))
    } else {
        check("§3: newer release is updateAvailable", false)
    }
    if case .upToDate = result(release, current: "1.4.0") {
        check("§3: same version is upToDate", true)
    } else {
        check("§3: same version is upToDate", false)
    }
    if case .upToDate = result(release, current: "1.5.0") {
        check("§3: older release is upToDate (never a downgrade prompt)", true)
    } else {
        check("§3: older release is upToDate (never a downgrade prompt)", false)
    }
}
if let noIpa = decodeRelease(noIpaJSON) {
    if case .unavailable = result(noIpa, current: "1.3.0") {
        check("§3: newer release with no IPA asset is silent (.unavailable)", true)
    } else {
        check("§3: newer release with no IPA asset is silent (.unavailable)", false)
    }
}

// MARK: - §4. Self-install trigger detection (bundle-ID match only)

check("§4: BrewStore's own bundle ID triggers", BruSelfUpdate.isSelfInstall(bundleID: "com.speakthepeak.brewstore"))
check("§4: any other bundle ID does not trigger", !BruSelfUpdate.isSelfInstall(bundleID: "com.example.app"))
check("§4: empty bundle ID does not trigger", !BruSelfUpdate.isSelfInstall(bundleID: ""))
check("§4: lookalike bundle ID does not trigger", !BruSelfUpdate.isSelfInstall(bundleID: "com.speakthepeak.brewstore2"))
check("§4: case differs — does not trigger (exact match)", !BruSelfUpdate.isSelfInstall(bundleID: "COM.SPEAKTHEPEAK.BREWSTORE"))
check("§4: trailing space does not trigger (exact match)", !BruSelfUpdate.isSelfInstall(bundleID: "com.speakthepeak.brewstore "))
check("§4: trigger constant is BrewStore.bundleID", BruSelfUpdate.selfBundleID == "com.speakthepeak.brewstore")

// MARK: - §5. Countdown state machine (3→2→1, then suspend)

var countdown = BruCountdownState()
check("§5: countdown starts at 3", countdown.title == "3")
check("§5: countdown start constant is 3", BruCountdownState.startCount == 3)
var shown: [Int] = [Int(countdown.title) ?? -1]
var ticks = 0
while let next = countdown.tick() {
    shown.append(next)
    ticks += 1
}
check("§5: titles shown are exactly 3, 2, 1 in that order", shown == [3, 2, 1])
check("§5: countdown ends after the 1 (nil tick = suspend)", countdown.tick() == nil)
check("§5: countdown subtitle is Devon's exact words",
      BruSelfUpdate.countdownSubtitle == "app will close in 3 seconds")

// MARK: - §6. Update-button pre-flight

let updateCheck = BruSelfUpdate.CheckResult.updateAvailable(
    version: "1.4.0",
    downloadURL: URL(string: "https://github.com/Brew-Store/BrewStore/releases/download/v1.4.0/BrewStore-v1.4.0.ipa")!
)
if case .noCertificate = BruSelfUpdate.precheck(hasCertificate: false, check: updateCheck, currentVersion: "1.3.0") {
    check("§6: no certificate → noCertificate (plain message, no download)", true)
} else {
    check("§6: no certificate → noCertificate (plain message, no download)", false)
}
if case .noCertificate = BruSelfUpdate.precheck(hasCertificate: false, check: .upToDate, currentVersion: "1.3.0") {
    check("§6: no certificate wins over up-to-date (the message is about the certificate)", true)
} else {
    check("§6: no certificate wins over up-toDate (the message is about the certificate)", false)
}
if case .upToDate(let current) = BruSelfUpdate.precheck(hasCertificate: true, check: .upToDate, currentVersion: "1.3.0") {
    check("§6: already-latest → upToDate (no download)", current == "1.3.0")
} else {
    check("§6: already-latest → upToDate (no download)", false)
}
if case .ready(let version, let url) = BruSelfUpdate.precheck(hasCertificate: true, check: updateCheck, currentVersion: "1.3.0") {
    check("§6: cert + newer release → ready with version + IPA URL",
          version == "1.4.0" && url.absoluteString.contains("BrewStore-v1.4.0.ipa"))
} else {
    check("§6: cert + newer release → ready with version + IPA URL", false)
}
check("§6: failed check + cert → nil (button reports the check failure, never downloads)",
      BruSelfUpdate.precheck(hasCertificate: true, check: .unavailable, currentVersion: "1.3.0") == nil)

// MARK: - §8. Prompt-outcome state machine (v1.3.1 build 29, real logic)
//
// The decision (triggered → prompt-shown → cancelled |
// install-started) is pure and host-testable; only the UIKit
// presenter + the scene-phase feed are source proof (§7b/§7c/§7g).

let selfID = "com.speakthepeak.brewstore"

// §8a. Idle: every event is a no-op — no countdown, no cancel.
var watch = BruSelfInstallPromptWatch()
check("§8a: idle watcher starts idle, prompt not shown", watch.state == .idle && !watch.promptShown)
check("§8a: idle + background → none (no countdown)", watch.noteBackgrounded() == .none && watch.state == .idle)
check("§8a: idle + became-active → none", watch.noteBecameActive() == .none && watch.state == .idle)
check("§8a: idle + confirmCancel → none", watch.confirmCancel() == .none && watch.state == .idle)
watch.notePromptShown()
check("§8a: idle + prompt-shown is a no-op", watch.state == .idle && !watch.promptShown)

// §8b. Arming: only BrewStore's own bundle ID arms the watcher.
check("§8b: arming with another app's bundle ID leaves the watcher idle",
      watch.arm(bundleID: "com.example.app") == .none && watch.state == .idle)
check("§8b: arming with an empty bundle ID leaves the watcher idle",
      watch.arm(bundleID: "") == .none && watch.state == .idle)
watch.arm(bundleID: selfID)
check("§8b: arming with BrewStore's bundle ID arms the watcher",
      watch.state == .armed && !watch.promptShown)

// §8c. Install path: backgrounded after the trigger → countdown.
var installWatch = BruSelfInstallPromptWatch()
installWatch.arm(bundleID: selfID)
installWatch.notePromptShown()
check("§8c: prompt shown while armed records it", installWatch.promptShown && installWatch.state == .armed)
check("§8c: backgrounded after the trigger → startCountdown",
      installWatch.noteBackgrounded() == .startCountdown && installWatch.state == .installStarted)
check("§8c: installStarted + became-active → none (reopening mid-download does not cancel)",
      installWatch.noteBecameActive() == .none && installWatch.state == .installStarted)
check("§8c: installStarted + background → none (already decided)",
      installWatch.noteBackgrounded() == .none && installWatch.state == .installStarted)
check("§8c: installStarted + confirmCancel → none",
      installWatch.confirmCancel() == .none && installWatch.state == .installStarted)

// §8d. Cancel path: prompt dismissed, app active again, never backgrounded.
var cancelWatch = BruSelfInstallPromptWatch()
cancelWatch.arm(bundleID: selfID)
cancelWatch.notePromptShown()
check("§8d: became-active after the prompt → beginCancelConfirmation (NOT cancelled yet)",
      cancelWatch.noteBecameActive() == .beginCancelConfirmation && cancelWatch.state == .confirmingCancel)
check("§8d: grace timer fires with the app still active → cancelled (no countdown, no suspend)",
      cancelWatch.confirmCancel() == .cancelled && cancelWatch.state == .cancelled)
check("§8d: cancelled + background → none (a later backgrounding is not an Install)",
      cancelWatch.noteBackgrounded() == .none && cancelWatch.state == .cancelled)
check("§8d: cancelled + became-active → none",
      cancelWatch.noteBecameActive() == .none && cancelWatch.state == .cancelled)

// §8e. A transient active blip on the Install path must not fake a Cancel.
var blipWatch = BruSelfInstallPromptWatch()
blipWatch.arm(bundleID: selfID)
blipWatch.notePromptShown()
check("§8e: brief active moment → beginCancelConfirmation (candidate only, not a Cancel)",
      blipWatch.noteBecameActive() == .beginCancelConfirmation && blipWatch.state == .confirmingCancel)
check("§8e: backgrounded inside the grace window → startCountdown (Install wins)",
      blipWatch.noteBackgrounded() == .startCountdown && blipWatch.state == .installStarted)
check("§8e: the late grace timer is a no-op once Install decided",
      blipWatch.confirmCancel() == .none && blipWatch.state == .installStarted)

// §8f. The prompt never appeared: disarm at once, no countdown.
var noPromptWatch = BruSelfInstallPromptWatch()
noPromptWatch.arm(bundleID: selfID)
check("§8f: became-active with the prompt never shown → cancelled (nothing to watch)",
      noPromptWatch.noteBecameActive() == .cancelled && noPromptWatch.state == .cancelled)
check("§8f: that disarm never starts a countdown",
      noPromptWatch.noteBackgrounded() == .none && noPromptWatch.state == .cancelled)

// §8g. The countdown never starts before the prompt outcome is known.
var armedOnly = BruSelfInstallPromptWatch()
armedOnly.arm(bundleID: selfID)
check("§8g: arming alone never starts the countdown", armedOnly.state == .armed)
armedOnly.notePromptShown()
check("§8g: the prompt showing alone never starts the countdown", armedOnly.state == .armed)
check("§8g: only backgrounding starts the countdown",
      armedOnly.noteBackgrounded() == .startCountdown)

// §8h. Re-arming and reset: a terminal watcher can watch again.
var rearmWatch = BruSelfInstallPromptWatch()
rearmWatch.arm(bundleID: selfID)
rearmWatch.notePromptShown()
_ = rearmWatch.noteBecameActive()
_ = rearmWatch.confirmCancel()
rearmWatch.arm(bundleID: selfID)
check("§8h: cancelled watcher re-arms for a later self-install (prompt flag reset)",
      rearmWatch.state == .armed && !rearmWatch.promptShown)
var resetWatch = BruSelfInstallPromptWatch()
resetWatch.arm(bundleID: selfID)
resetWatch.notePromptShown()
_ = resetWatch.noteBackgrounded()
resetWatch.reset()
check("§8h: reset returns a terminal watcher to idle",
      resetWatch.state == .idle && !resetWatch.promptShown)

// §8i. The Cancel grace delay is the documented 1.5 s.
check("§8i: Cancel grace delay is 1.5 s", BruSelfInstallPromptWatch.cancelConfirmationDelay == 1.5)

// §8j. The installd fetch (v1.3.1 build 29): installd only
// fetches the .ipa from the embedded OTA server after the user
// taps Install, so a fetch observed while armed IS Install —
// whatever the app does on screen. Cancel produces no fetch.
var fetchWatch = BruSelfInstallPromptWatch()
fetchWatch.arm(bundleID: selfID)
fetchWatch.notePromptShown()
check("§8j: fetch while armed → startCountdown (Install, app still foreground)",
      fetchWatch.noteInstallFetch() == .startCountdown && fetchWatch.state == .installStarted)
check("§8j: the fetch is recorded on the watcher", fetchWatch.installFetchObserved)
check("§8j: fetch after Install decided → none (already decided)",
      fetchWatch.noteInstallFetch() == .none && fetchWatch.state == .installStarted)
var fetchBlipWatch = BruSelfInstallPromptWatch()
fetchBlipWatch.arm(bundleID: selfID)
fetchBlipWatch.notePromptShown()
_ = fetchBlipWatch.noteBecameActive()
check("§8j: fetch inside the Cancel grace window → startCountdown (fetch wins, not Cancel)",
      fetchBlipWatch.noteInstallFetch() == .startCountdown && fetchBlipWatch.state == .installStarted)
check("§8j: the late grace timer is a no-op once the fetch decided Install",
      fetchBlipWatch.confirmCancel() == .none && fetchBlipWatch.state == .installStarted)
var fetchIdleWatch = BruSelfInstallPromptWatch()
check("§8j: fetch while idle → none (no self-install armed)",
      fetchIdleWatch.noteInstallFetch() == .none && fetchIdleWatch.state == .idle)
check("§8j: an idle fetch is not recorded", !fetchIdleWatch.installFetchObserved)
var fetchOtherWatch = BruSelfInstallPromptWatch()
fetchOtherWatch.arm(bundleID: "com.example.other")
check("§8j: fetch for a non-BrewStore install → none (watcher never armed)",
      fetchOtherWatch.noteInstallFetch() == .none && fetchOtherWatch.state == .idle)
var fetchCancelledWatch = BruSelfInstallPromptWatch()
fetchCancelledWatch.arm(bundleID: selfID)
fetchCancelledWatch.notePromptShown()
_ = fetchCancelledWatch.noteBecameActive()
_ = fetchCancelledWatch.confirmCancel()
check("§8j: fetch after Cancel confirmed → none (a later fetch is not this install)",
      fetchCancelledWatch.noteInstallFetch() == .none && fetchCancelledWatch.state == .cancelled)
var fetchRearmWatch = BruSelfInstallPromptWatch()
fetchRearmWatch.arm(bundleID: selfID)
fetchRearmWatch.notePromptShown()
_ = fetchRearmWatch.noteInstallFetch()
fetchRearmWatch.reset()
check("§8j: reset clears the fetch flag for the next install",
      fetchRearmWatch.state == .idle && !fetchRearmWatch.installFetchObserved)
fetchRearmWatch.arm(bundleID: selfID)
check("§8j: re-armed watcher has no stale fetch flag", !fetchRearmWatch.installFetchObserved)

// MARK: - §7. Source proof (SwiftUI / UIKit halves — see the header)

// Same convention as BruAppRowTapHostTest's $BRU_REPO (else the
// usual relative layouts). Fails loudly if the tree is not found.
let fm = FileManager.default
let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
let candidateRoots = [envRoot, "../", ".", "../../brustore"]
    .compactMap { $0 }
    .map { ($0 as NSString).expandingTildeInPath }
var sourcesDir: String?
var repoRoot: String?
for root in candidateRoots {
    let dir = (root as NSString).appendingPathComponent("Sources/BrewStore")
    if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("Sources/BrewSelfUpdate.swift")) {
        sourcesDir = dir
        repoRoot = root
        break
    }
}
check("Sources/BrewStore found (set $BRU_REPO or run from host-tests/)", sourcesDir != nil)

if let sourcesDir, let repoRoot {
    func read(_ relative: String) -> String? {
        let path = (sourcesDir as NSString).appendingPathComponent(relative)
        return try? String(contentsOfFile: path, encoding: .utf8)
    }
    func readRoot(_ name: String) -> String? {
        let path = (repoRoot as NSString).appendingPathComponent(name)
        return try? String(contentsOfFile: path, encoding: .utf8)
    }

    // §7a. Repo identity in exactly one place.
    if let enumerator = fm.enumerator(atPath: sourcesDir) {
        var namingRepo: [String] = []
        var namingEndpoint: [String] = []
        for case let file as String in enumerator where file.hasSuffix(".swift") {
            let path = (sourcesDir as NSString).appendingPathComponent(file)
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            if text.contains("Brew-Store") { namingRepo.append(file) }
            if text.contains("api.github.com") { namingEndpoint.append(file) }
        }
        check("§7a: org \"Brew-Store\" is named in exactly one source file (BrewSelfUpdate.swift)",
              namingRepo == ["Sources/BrewSelfUpdate.swift"])
        check("§7a: the GitHub API endpoint is named in exactly one source file",
              namingEndpoint == ["Sources/BrewSelfUpdate.swift"])
    } else {
        check("§7a: Sources/BrewStore enumerable", false)
    }
    if let selfUpdate = read("Sources/BrewSelfUpdate.swift") {
        check("§7a: endpoint is built from the repo constants, not a hardcoded string",
              selfUpdate.contains("api.github.com/repos/\\(repoOwner)/\\(repoName)/releases/latest")
                && !selfUpdate.contains("api.github.com/repos/Brew-Store/BrewStore"))
        check("§7a: repoOwner constant is Brew-Store", selfUpdate.contains("static let repoOwner = \"Brew-Store\""))
        check("§7a: repoName constant is BrewStore", selfUpdate.contains("static let repoName = \"BrewStore\""))
        check("§7: countdown subtitle constant is Devon's exact words",
              selfUpdate.contains("countdownSubtitle = \"app will close in 3 seconds\""))
        check("§7: update-found title constant is Devon's exact words",
              selfUpdate.contains("updateFoundTitle = \"Update Found\""))
        check("§7: update-found message constant is Devon's exact words",
              selfUpdate.contains("updateFoundMessage = \"Go to settings to Update BrewStore\""))
        check("§7: fetch returns nil on any failure (silent launch check)",
              selfUpdate.contains("static func fetchLatestRelease") && selfUpdate.contains("return nil"))
    } else {
        check("Sources/BrewSelfUpdate.swift readable", false)
    }

    // §7b. The countdown presenter: suspend trick + 1-second ticks
    // + the build-34 prompt watcher (arm, don't start).
    if let countdownFile = read("Signing/BrewSelfInstallCountdown.swift") {
        check("§7b: presenter suspends with the standard trick (NSSelectorFromString(\"suspend\"))",
              countdownFile.contains("NSSelectorFromString(\"suspend\")"))
        check("§7b: presenter does NOT use #selector on the private method (it cannot compile in Swift)",
              !countdownFile.contains("#selector(NSXPCConnection.suspend)")
                && !countdownFile.contains("#selector(UIApplication.suspend)"))
        check("§7b: presenter arms the watcher for BrewStore itself (armIfSelf guards on isSelfInstall)",
              countdownFile.contains("func armIfSelf(bundleID: String)")
                && countdownFile.contains("guard BruSelfUpdate.isSelfInstall(bundleID: bundleID)"))
        check("§7b: arming never starts the countdown directly (no beginIfSelf anywhere; begin() is called exactly twice — the two Install paths: backgrounded and install-fetch)",
              !countdownFile.contains("beginIfSelf")
                && countdownFile.components(separatedBy: "\n        begin()\n").count - 1 == 2)
        check("§7b: presenter holds the pure prompt-outcome watcher",
              countdownFile.contains("private var watch = BruSelfInstallPromptWatch()"))
        check("§7b: presenter feeds the watcher the three lifecycle events",
              countdownFile.contains("func notePromptShown()")
                && countdownFile.contains("func noteBackgrounded()")
                && countdownFile.contains("func noteBecameActive()"))
        check("§7b: presenter feeds the watcher the installd-fetch event too (second Install signal)",
              countdownFile.contains("func noteInstallFetch()")
                && countdownFile.contains("watch.noteInstallFetch() == .startCountdown"))
        check("§7b: backgrounded while armed runs the countdown path (Install wins)",
              countdownFile.contains("watch.noteBackgrounded() == .startCountdown"))
        check("§7b: became-active starts only a Cancel confirmation (grace delay, not a Cancel)",
              countdownFile.contains("watch.noteBecameActive() == .beginCancelConfirmation")
                && countdownFile.contains("BruSelfInstallPromptWatch.cancelConfirmationDelay"))
        check("§7b: the grace timer confirms Cancel only if the app never backgrounded",
              countdownFile.contains("func confirmCancel()")
                && countdownFile.contains("watch.confirmCancel() == .cancelled"))
        check("§7b: a pending Cancel confirmation is dropped when the app backgrounds",
              countdownFile.contains("cancelConfirmationTask?.cancel()"))
        check("§7b: begin() skips the popup when already backgrounded and suspends at once",
              countdownFile.contains("if UIApplication.shared.applicationState == .background {"))
        if let bgRange = countdownFile.range(of: "if UIApplication.shared.applicationState == .background {"),
           let alertRange = countdownFile.range(of: "let alert = UIAlertController(") {
            check("§7b: the background check runs before any popup is built",
                  bgRange.lowerBound < alertRange.lowerBound)
            let bgBlock = String(countdownFile[bgRange.lowerBound..<alertRange.lowerBound])
            check("§7b: the backgrounded path suspends (no alert, no timer)",
                  bgBlock.contains("Self.suspendApp()") && bgBlock.contains("return"))
        } else {
            check("§7b: background check + alert found in begin()", false)
        }
        check("§7b: presenter ticks once per second (two 1-second sleeps: 3→2→1, then the final hold)",
              countdownFile.components(separatedBy: "Task.sleep(for: .seconds(1))").count - 1 == 2)
        check("§7b: presenter updates the popup title each tick",
              countdownFile.contains("alert?.title = \"\\(next)\""))
        check("§7b: presenter presents on the top-most view controller (works over the signing sheet)",
              countdownFile.contains("func topViewController()") && countdownFile.contains("presentedViewController"))
        check("§7b: presenter dismisses the popup before suspending",
              countdownFile.contains("alert?.dismiss(animated: true)") && countdownFile.contains("suspendApp()"))
    } else {
        check("Signing/BrewSelfInstallCountdown.swift readable", false)
    }

    // §7c. The hook: install handoff first, watcher armed second,
    // countdown only after the prompt outcome confirms Install.
    if let ota = read("Signing/BrewDirectOTAInstall.swift") {
        let hookCount = ota.components(separatedBy: "BruSelfInstallCountdown.shared.armIfSelf(bundleID: bundleID)").count - 1
        check("§7c: installer arms the watcher on both handoff paths (direct open + Safari fallback)",
              hookCount == 2)
        if let openRange = ota.range(of: "UIApplication.shared.open(installURL)"),
           let hookRange = ota.range(of: "BruSelfInstallCountdown.shared.armIfSelf(bundleID: bundleID)") {
            check("§7c: the watcher is armed AFTER the itms-services open (handoff first, countdown later)",
                  openRange.lowerBound < hookRange.lowerBound)
        } else {
            check("§7c: the watcher is armed AFTER the itms-services open (handoff first, countdown later)", false)
        }
        check("§7c: no install path starts a countdown directly (no beginIfSelf, no begin(), no suspend here)",
              !ota.contains("beginIfSelf") && !ota.contains(".begin()")
                && !ota.contains("suspendApp()") && !ota.contains("NSSelectorFromString"))
    } else {
        check("Signing/BrewDirectOTAInstall.swift readable", false)
    }

    // §7d. Launch check wiring: once per launch, popup with the
    // exact words, Go to Settings + Dismiss, never auto-download.
    // v1.3.2 build 36: the check runs concurrently with the
    // launch source refresh (async let) instead of after it, so
    // either wiring form proves the check runs on launch.
    if let app = read("BrewStoreApp.swift") {
        check("§7d: app runs the self-update check on launch",
              (app.contains("await state.checkSelfUpdateOnLaunch()")
                  || app.contains("async let updateCheck: Void = state.checkSelfUpdateOnLaunch()")))
    } else {
        check("BrewStoreApp.swift readable", false)
    }
    if let state = read("Sources/BrewStores.swift") {
        check("§7d: state holds the found update for the popup",
              state.contains("@Published var updateFound: BruSelfUpdateInfo?"))
        check("§7d: state check sets updateFound only for a real newer version",
              state.contains("func checkSelfUpdateOnLaunch()") && state.contains("case .updateAvailable"))
    } else {
        check("Sources/BrewStores.swift readable", false)
    }
    if let content = read("ContentView.swift") {
        check("§7d: popup title is the exact-words constant",
              content.contains("BruSelfUpdate.updateFoundTitle"))
        check("§7d: popup message is the exact-words constant",
              content.contains("BruSelfUpdate.updateFoundMessage"))
        check("§7d: popup has a Go to Settings button that jumps to the Settings tab",
              content.contains("Button(\"Go to Settings\")") && content.contains("selectedTab = 4"))
        check("§7d: popup has a Dismiss button",
              content.contains("Button(\"Dismiss\", role: .cancel)"))
        // Scope the alert block so the no-download check does not
        // match unrelated code elsewhere in the file.
        if let alertStart = content.range(of: ".alert(\"\\(BruSelfUpdate.updateFoundTitle)\""),
           let sheetStart = content.range(of: ".sheet(isPresented: $signingCoordinator.isPresentingSigning)") {
            let alertBlock = String(content[alertStart.lowerBound..<sheetStart.lowerBound])
            check("§7d: the popup never downloads or installs (no download / sign / install call in the alert)",
                  !alertBlock.contains("download") && !alertBlock.contains("BruSignEngine")
                    && !alertBlock.contains("directInstaller") && !alertBlock.contains("URLSession"))
        } else {
            check("§7d: the popup never downloads or installs (alert block found)", false)
        }
        check("§7d: popup dismissal nils updateFound (real binding, not .constant)",
              content.contains("get: { state.updateFound != nil }"))
    } else {
        check("ContentView.swift readable", false)
    }

    // §7e. The Settings flow: plain no-certificate message,
    // already-latest never downloads, unsigned IPA deleted after
    // the install handoff — never the signed file.
    if let settings = read("Settings/SettingsView.swift") {
        check("§7e: Settings has the Update BrewStore button",
              settings.contains("\"Update BrewStore\""))
        check("§7e: button says plainly when no certificate is configured",
              settings.contains("No certificate configured"))
        check("§7e: button says so when already on the latest version",
              settings.contains("You're on the latest version"))
        check("§7e: flow downloads the release IPA asset (browser_download_url), not the source zip",
              settings.contains("URLSession.shared.download(from: downloadURL)"))
        check("§7e: flow refuses a downloaded file that is not BrewStore",
              settings.contains("The downloaded file is not BrewStore"))
        check("§7e: flow signs with the stored certificate (default cert + Keychain password)",
              settings.contains("defaultCertificate") && settings.contains("password(for: cert)"))
        check("§7e: flow installs through the direct OTA installer",
              settings.contains("updateInstaller.install("))
        if let flowStart = settings.range(of: "private func runSelfUpdate()"),
           let flowEnd = settings.range(of: "// MARK: - Signing defaults") {
            let flow = String(settings[flowStart.lowerBound..<flowEnd.lowerBound])
            let deletes = flow.components(separatedBy: "removeItem(at: unsignedURL)").count - 1
            check("§7e: the downloaded unsigned IPA is deleted on every path past the download (4 deletes: stale file before the move, wrong file, sign failure, after install)",
                  deletes == 4)
            check("§7e: the signed file is never deleted (no removeItem on the signed IPA)",
                  !flow.contains("removeItem(at: signed"))
            if let installRange = flow.range(of: "updateInstaller.install("),
               let lastDelete = flow.range(of: "removeItem(at: unsignedURL)", options: .backwards) {
                check("§7e: the unsigned IPA is deleted AFTER the install handoff, not before",
                      installRange.lowerBound < lastDelete.lowerBound)
            } else {
                check("§7e: the unsigned IPA is deleted AFTER the install handoff, not before", false)
            }
        } else {
            check("§7e: runSelfUpdate flow found", false)
        }
    } else {
        check("Settings/SettingsView.swift readable", false)
    }

    // §7f. Version bump in all three places (1.3.2 build 36).
    if let toml = readRoot("ipeddle.toml") {
        check("§7f: ipeddle.toml version 1.3.2", toml.contains("version = \"1.3.2\""))
        check("§7f: ipeddle.toml build 36", toml.contains("build = \"36\""))
    } else {
        check("ipeddle.toml readable", false)
    }
    if let plist = readRoot("Info.plist") {
        check("§7f: Info.plist CFBundleShortVersionString 1.3.2",
              plist.contains("<string>1.3.2</string>"))
        check("§7f: Info.plist CFBundleVersion 36",
              plist.contains("<string>36</string>"))
    } else {
        check("Info.plist readable", false)
    }
    if let models = read("BrewModels.swift") {
        check("§7f: BrewModels version 1.3.2",
              models.contains("static let version = \"1.3.2\""))
        check("§7f: BrewModels build 36",
              models.contains("static let build = \"36\""))
    } else {
        check("BrewModels.swift readable", false)
    }

    // §7h. Installd-fetch wiring (build 29): the OTA server's
    // /app.ipa fetch is the countdown's second Install signal.
    // installd fetches the manifest BEFORE the system prompt and
    // the .ipa ONLY after the user taps Install, so the hook
    // must fire on the .ipa route and on no other route — and
    // the installer must set it when the server starts, for
    // every install (the watcher gates on the armed self bundle
    // ID, so other apps' installs are no-ops).
    if let server = read("Signing/BrewOTAServer.swift") {
        check("§7h: server has the install-fetch hook",
              server.contains("var onIPAFetch: (() -> Void)?"))
        check("§7h: hook fires on the /app.ipa route (installd downloading the .ipa)",
              server.contains("case \"/app.ipa\":"))
        if let ipaRange = server.range(of: "case \"/app.ipa\":"),
           let manifestRange = server.range(of: "case \"/manifest.plist\":") {
            let ipaEnd = server.index(ipaRange.lowerBound, offsetBy: 400, limitedBy: server.endIndex) ?? server.endIndex
            let ipaBlock = String(server[ipaRange.lowerBound..<ipaEnd])
            check("§7h: the .ipa handler calls the hook",
                  ipaBlock.contains("self.onIPAFetch?()"))
            let manifestEnd = server.index(manifestRange.lowerBound, offsetBy: 400, limitedBy: server.endIndex) ?? server.endIndex
            let manifestBlock = String(server[manifestRange.lowerBound..<manifestEnd])
            check("§7h: the manifest handler does NOT call the hook (manifest is fetched before the prompt)",
                  !manifestBlock.contains("onIPAFetch"))
        } else {
            check("§7h: /app.ipa + /manifest.plist routes found", false)
        }
        check("§7h: the hook fires on the main queue (countdown presents UI)",
              server.contains("DispatchQueue.main.async {\n                self.ipaServed = true"))
    } else {
        check("Signing/BrewOTAServer.swift readable", false)
    }
    if let installer = read("Signing/BrewDirectOTAInstall.swift") {
        check("§7h: installer sets the fetch hook when the server starts",
              installer.contains("otaServer.onIPAFetch = { BruSelfInstallCountdown.shared.noteInstallFetch() }"))
        if let startRange = installer.range(of: "try otaServer.start("),
           let hookRange = installer.range(of: "otaServer.onIPAFetch = ") {
            check("§7h: the hook is set right after the server starts (before the manifest resolves)",
                  startRange.lowerBound < hookRange.lowerBound)
        } else {
            check("§7h: server start + hook assignment found", false)
        }
        check("§7h: installer still arms the watcher on the handoff (both Install signals live)",
              installer.contains("BruSelfInstallCountdown.shared.armIfSelf(bundleID: bundleID)"))
    } else {
        check("Signing/BrewDirectOTAInstall.swift readable", false)
    }

    // §7g. Lifecycle wiring (build 29): BrewStoreApp forwards
    // every scene-phase change to the prompt watcher, so the
    // countdown starts only after the prompt outcome is known.
    // The launch update check (§7d) and the stale-source refresh
    // are untouched by the same edit.
    if let app = read("BrewStoreApp.swift") {
        check("§7g: app forwards .active to the watcher (Cancel candidate)",
              app.contains("BruSelfInstallCountdown.shared.noteBecameActive()"))
        check("§7g: app forwards .inactive to the watcher (prompt shown)",
              app.contains("BruSelfInstallCountdown.shared.notePromptShown()"))
        check("§7g: app forwards .background to the watcher (Install path)",
              app.contains("BruSelfInstallCountdown.shared.noteBackgrounded()"))
        check("§7g: the phase switch handles all three phases",
              app.contains("case .inactive:") && app.contains("case .background:"))
        check("§7g: the stale-source refresh on .active is preserved",
              app.contains("refreshStale()"))
        check("§7g: the launch update check is preserved",
              (app.contains("await state.checkSelfUpdateOnLaunch()")
                  || app.contains("async let updateCheck: Void = state.checkSelfUpdateOnLaunch()")))
    } else {
        check("BrewStoreApp.swift readable", false)
    }
}

print("BruSelfUpdateHostTest: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)

// BruSelfUpdateHostTest.swift
//
// BrewStore v1.3.0 host test — self-update: the GitHub release
// check, the Settings "Update BrewStore" button's decisions, the
// self-install countdown (3→2→1 + suspend), and the launch
// "Update Found" popup.
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// The pure logic (release decode, version compare, check-result
// mapping, trigger detection, countdown state machine, button
// pre-flight) runs for real — it is Foundation-only. The UIKit
// halves (the countdown UIAlertController + suspend, the SwiftUI
// alerts, the sign/install flow) cannot compile on Linux, so
// those are source proof, stated as such in each section:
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
//        unsigned-IPA deletion.
// Whether the countdown actually shows and the app actually
// suspends on a real iPhone — and whether the real GitHub release
// round-trips — is only verifiable on device AFTER the publish
// step (the repo does not exist yet at build time).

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

    // §7b. The countdown presenter: suspend trick + 1-second ticks.
    if let countdownFile = read("Signing/BrewSelfInstallCountdown.swift") {
        check("§7b: presenter suspends with the standard trick (NSSelectorFromString(\"suspend\"))",
              countdownFile.contains("NSSelectorFromString(\"suspend\")"))
        check("§7b: presenter does NOT use #selector on the private method (it cannot compile in Swift)",
              !countdownFile.contains("#selector(NSXPCConnection.suspend)")
                && !countdownFile.contains("#selector(UIApplication.suspend)"))
        check("§7b: presenter only starts for BrewStore itself (beginIfSelf guards on isSelfInstall)",
              countdownFile.contains("func beginIfSelf(bundleID: String)")
                && countdownFile.contains("guard BruSelfUpdate.isSelfInstall(bundleID: bundleID)"))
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

    // §7c. The hook: install handoff first, countdown second.
    if let ota = read("Signing/BrewDirectOTAInstall.swift") {
        let hookCount = ota.components(separatedBy: "BruSelfInstallCountdown.shared.beginIfSelf(bundleID: bundleID)").count - 1
        check("§7c: installer calls beginIfSelf on both handoff paths (direct open + Safari fallback)",
              hookCount == 2)
        if let openRange = ota.range(of: "UIApplication.shared.open(installURL)"),
           let hookRange = ota.range(of: "BruSelfInstallCountdown.shared.beginIfSelf(bundleID: bundleID)") {
            check("§7c: the countdown starts AFTER the itms-services open (handoff first, suspend later)",
                  openRange.lowerBound < hookRange.lowerBound)
        } else {
            check("§7c: the countdown starts AFTER the itms-services open (handoff first, suspend later)", false)
        }
        check("§7c: no other install path starts a countdown (only beginIfSelf, bundle-ID gated)",
              !ota.contains("suspendApp()") && !ota.contains("NSSelectorFromString"))
    } else {
        check("Signing/BrewDirectOTAInstall.swift readable", false)
    }

    // §7d. Launch check wiring: once per launch, popup with the
    // exact words, Go to Settings + Dismiss, never auto-download.
    if let app = read("BrewStoreApp.swift") {
        check("§7d: app runs the self-update check on launch",
              app.contains("await state.checkSelfUpdateOnLaunch()"))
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

    // §7f. Version bump in all three places (1.3.0 build 25).
    if let toml = readRoot("ipeddle.toml") {
        check("§7f: ipeddle.toml version 1.3.0", toml.contains("version = \"1.3.0\""))
        check("§7f: ipeddle.toml build 25", toml.contains("build = \"25\""))
    } else {
        check("ipeddle.toml readable", false)
    }
    if let plist = readRoot("Info.plist") {
        check("§7f: Info.plist CFBundleShortVersionString 1.3.0",
              plist.contains("<string>1.3.0</string>"))
        check("§7f: Info.plist CFBundleVersion 25",
              plist.contains("<string>25</string>"))
    } else {
        check("Info.plist readable", false)
    }
    if let models = read("BrewModels.swift") {
        check("§7f: BrewModels version 1.3.0",
              models.contains("static let version = \"1.3.0\""))
        check("§7f: BrewModels build 25",
              models.contains("static let build = \"25\""))
    } else {
        check("BrewModels.swift readable", false)
    }
}

print("BruSelfUpdateHostTest: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)

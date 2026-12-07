// BrewSelfUpdate.swift
//
// BrewStore — self-update: the GitHub release check, the Settings
// "Update BrewStore" button's decisions, and the self-install
// countdown's pure state machine. Written for BrewStore v1.3.0.
//
// Repo identity lives in EXACTLY ONE place here (BruSelfUpdate):
// org `Brew-Store`, repo `BrewStore`. If Devon renames the repo at
// publish time, change the two constants below — nothing else in
// the app names the repo. The update-check endpoint is the public
// GitHub Releases API latest-release endpoint; no API key needed.
//
// Design notes:
// - The launch check is silent on every failure (no network, no
//   release yet — the repo does not exist until the publish step,
//   so a first-run check MUST fail silently, never error-popup).
// - The countdown popup + suspend live in
//   Signing/BrewSelfInstallCountdown.swift (UIKit-only, not
//   host-compiled — the host UIKit stub is UIImage-only). The pure
//   countdown state machine lives here so the host tests can prove
//   the 3→2→1 sequence and the exact subtitle.
// - Nothing here downloads or installs on its own: the launch
//   popup never auto-downloads, and the Settings flow only runs
//   from the button tap.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Everything the self-update feature needs to know about the
/// GitHub repo, in one place.
enum BruSelfUpdate {
    /// GitHub org the public repo lives under.
    static let repoOwner = "Brew-Store"
    /// GitHub repo name (source + releases).
    static let repoName = "BrewStore"
    /// BrewStore's own bundle ID — the self-install trigger
    /// matches on this and nothing else.
    static let selfBundleID = BrewStore.bundleID

    /// The public latest-release endpoint. No API key needed.
    static var latestReleaseURL: URL {
        URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!
    }

    /// Devon's exact words — the self-install countdown popup's
    /// subtitle. Do not reword.
    static let countdownSubtitle = "app will close in 3 seconds"
    /// Devon's exact words — the launch update popup's title.
    static let updateFoundTitle = "Update Found"
    /// Devon's exact words — the launch update popup's subtitle.
    static let updateFoundMessage = "Go to settings to Update BrewStore"

    /// True only when the installed app IS BrewStore itself.
    /// Exact match — a lookalike bundle ID never triggers the
    /// countdown, and no other app ever gets it.
    static func isSelfInstall(bundleID: String) -> Bool {
        bundleID == selfBundleID
    }

    // MARK: - Version comparison

    /// Numeric, component-wise comparison ("1.10.0" > "1.9.0";
    /// "1.3" == "1.3.0"). A leading "v" (GitHub tags) is ignored.
    /// Non-numeric components compare as 0.
    static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        let pa = versionComponents(a)
        let pb = versionComponents(b)
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x < y { return .orderedAscending }
            if x > y { return .orderedDescending }
        }
        return .orderedSame
    }

    static func isNewer(latest: String, than current: String) -> Bool {
        compareVersions(latest, current) == .orderedDescending
    }

    private static func versionComponents(_ version: String) -> [Int] {
        let stripped = version.hasPrefix("v") ? String(version.dropFirst()) : version
        return stripped.split(separator: ".").map { Int($0) ?? 0 }
    }

    // MARK: - GitHub release

    /// The outcome of a launch update check. `.unavailable` is the
    /// silent path: no network, no release yet, or an unparsable
    /// answer — the launch popup never appears for it.
    enum CheckResult {
        case updateAvailable(version: String, downloadURL: URL)
        case upToDate
        case unavailable
    }

    /// Decide a launch check from a decoded release (nil = the
    /// fetch failed / no release exists yet). Pure — host-tested.
    static func checkResult(release: BruGitHubRelease?, currentVersion: String) -> CheckResult {
        guard let release else { return .unavailable }
        guard let asset = release.ipaAsset, let downloadURL = asset.downloadURL else { return .unavailable }
        guard isNewer(latest: release.version, than: currentVersion) else { return .upToDate }
        return .updateAvailable(version: release.version, downloadURL: downloadURL)
    }

    /// The Settings "Update BrewStore" button's pre-flight, decided
    /// before any download: no certificate is a plain message, not
    /// a silent failure; already-latest never downloads. Nil when
    /// the check itself failed — the button reports that separately
    /// ("Could not check for updates…"), never as a download.
    enum Precheck {
        case noCertificate
        case upToDate(currentVersion: String)
        case ready(version: String, downloadURL: URL)
    }

    static func precheck(hasCertificate: Bool, check: CheckResult, currentVersion: String) -> Precheck? {
        guard hasCertificate else { return .noCertificate }
        switch check {
        case .updateAvailable(let version, let downloadURL):
            return .ready(version: version, downloadURL: downloadURL)
        case .upToDate:
            return .upToDate(currentVersion: currentVersion)
        case .unavailable:
            return nil
        }
    }

    // MARK: - Network (any failure is nil — silent, never a popup)

    /// Fetch + decode the latest GitHub release. Any failure (no
    /// network, no release yet, non-2xx, unparsable answer) is nil.
    static func fetchLatestRelease(session: URLSession = .shared) async -> BruGitHubRelease? {
        var request = URLRequest(url: latestReleaseURL, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("BrewStore", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            return try? JSONDecoder().decode(BruGitHubRelease.self, from: data)
        } catch {
            return nil
        }
    }

    /// One launch update check: fetch, decide, and nothing else.
    static func checkForUpdate(currentVersion: String, session: URLSession = .shared) async -> CheckResult {
        checkResult(release: await fetchLatestRelease(session: session), currentVersion: currentVersion)
    }
}

/// The info the launch popup + Settings flow carry for one
/// available update.
struct BruSelfUpdateInfo: Equatable {
    let version: String
    let downloadURL: URL
}

/// One GitHub release (the latest-release endpoint's answer).
/// Only the fields the update flow needs are decoded.
struct BruGitHubRelease: Decodable {
    let tag_name: String
    let assets: [BruGitHubReleaseAsset]

    /// Tag without the leading "v" ("v1.4.0" → "1.4.0").
    var version: String {
        tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name
    }

    /// The release's BrewStore IPA asset (browser_download_url),
    /// NOT the source zip. Prefers an asset whose name starts
    /// with "BrewStore"; any .ipa asset otherwise.
    var ipaAsset: BruGitHubReleaseAsset? {
        let ipas = assets.filter { $0.name.lowercased().hasSuffix(".ipa") }
        return ipas.first { $0.name.hasPrefix("BrewStore") } ?? ipas.first
    }
}

struct BruGitHubReleaseAsset: Decodable {
    let name: String
    let browser_download_url: String

    var downloadURL: URL? { URL(string: browser_download_url) }
}

/// The self-install countdown's pure state machine: the popup
/// shows "3", then each tick shows the next count, then the
/// countdown is done (nil) and the app suspends. Titles shown:
/// 3 → 2 → 1, one second each; the "1" shows for its full second
/// before the suspend (the presenter sleeps once more after the
/// last tick returns nil).
struct BruCountdownState {
    static let startCount = 3
    private(set) var remaining = startCount

    /// The title currently shown.
    var title: String { "\(remaining)" }

    /// Advance one second: the next title to show, or nil when the
    /// countdown is finished and the app should suspend.
    mutating func tick() -> Int? {
        guard remaining > 0 else { return nil }
        remaining -= 1
        return remaining > 0 ? remaining : nil
    }
}

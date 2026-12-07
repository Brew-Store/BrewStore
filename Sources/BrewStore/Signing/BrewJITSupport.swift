// BruJITSupport.swift
//
// BrewStore — pure JIT helpers for v1.0.4. Pure Foundation: no UIKit
// / SwiftUI / IDeviceKit / StikJIT imports, so this file compiles on
// the Linux host and is exercised directly by
// host-tests/BruJITHostTest.swift (no mirrors — the test compiles
// the real file). Same pattern as BruPairingSupport.swift.
//
// Everything here is a pure decision over data the caller already
// has (an entitlements dict, an iOS version, a bundle ID, a device
// name). The live work — tunnels, DDI download/mount, debugger
// attach — lives in BruJITManager.swift and is NOT host-testable.

import Foundation

// MARK: - get-task-allow detection

/// True when an installed app's Entitlements dict carries
/// `get-task-allow` as true. Mirrors the check StikDebug's
/// IdeviceFFIBridge.hasGetTaskAllow performs over the
/// installation_proxy app dictionary: Bool true, or NSNumber 1.
/// Missing key, false, or any other shape is false.
public func bruHasGetTaskAllow(_ dictionary: [String: Any]) -> Bool {
    guard let entitlements = dictionary["Entitlements"] as? [String: Any] else {
        return false
    }
    if let flag = entitlements["get-task-allow"] as? Bool {
        return flag
    }
    if let flag = entitlements["get-task-allow"] as? NSNumber {
        return flag.boolValue
    }
    return false
}

// MARK: - Eligibility gate (pure preflight)

/// Why Enable JIT refuses, in the order the manager checks them.
/// The order matters: the first failure is the message the user sees.
public enum BruJITBlockReason: Equatable {
    /// iOS below 17.4.
    case osTooOld
    /// The target is not a BrewStore-signed library app (or is not
    /// installed at all — the manager cannot tell those apart from
    /// the library alone, and both refuse the same way).
    case notSignedByBrewStore
    /// Installed but its entitlements lack get-task-allow.
    case noGetTaskAllow
    /// No pairing file on disk.
    case noPairingFile
}

/// Pure eligibility gate: iOS >= 17.4, signed by BrewStore,
/// get-task-allow present, pairing file present. VPN reachability
/// and DDI state are live checks and are NOT part of this gate —
/// the manager checks them after, on the serial queue.
public func bruJITEligibility(osMajor: Int, osMinor: Int,
                              signedByBrewStore: Bool,
                              hasGetTaskAllow: Bool,
                              pairingFilePresent: Bool) -> BruJITBlockReason? {
    if osMajor < 17 || (osMajor == 17 && osMinor < 4) {
        return .osTooOld
    }
    guard signedByBrewStore else { return .notSignedByBrewStore }
    guard hasGetTaskAllow else { return .noGetTaskAllow }
    guard pairingFilePresent else { return .noPairingFile }
    return nil
}

/// iOS 17.4+ check on its own (the Settings JIT section shows it
/// even when nothing else applies).
public func bruJITRequiresOS(osMajor: Int, osMinor: Int) -> Bool {
    osMajor > 17 || (osMajor == 17 && osMinor >= 4)
}

// MARK: - Failure messages (exact user-facing strings, plan §5)

/// Every way Enable JIT can fail, with the exact message the user
/// sees. No raw `localizedDescription` ever leaks into the UI; the
/// technical detail rides in the log only (or in parentheses where
/// the plan's message includes a device reason).
public enum BruJITFailure: Error, Equatable {
    case osTooOld
    case noPairingFile
    case appNotInstalled
    case noGetTaskAllow
    case launchFailed(appName: String)
    case vpnNotConnected(detail: String)
    case ddiFailed(detail: String)
    case deviceRefused(appName: String, detail: String)

    public var message: String {
        switch self {
        case .osTooOld:
            return "JIT needs iOS 17.4 or later. This device is on an older iOS."
        case .noPairingFile:
            return "No pairing file. Import a .mobiledevicepairing file made on a computer, or pair on this iPhone (iOS 27+), then try again."
        case .appNotInstalled:
            return "That app isn't installed, or wasn't signed by BrewStore. Only apps signed here can use Enable JIT."
        case .noGetTaskAllow:
            return "This app wasn't signed with get-task-allow, so iOS won't let a debugger attach. Re-sign it with 'JIT-ready' turned on in the signing options (needs a development provisioning profile), then try again."
        case .launchFailed(let appName):
            return "Couldn't launch \(appName). Make sure it's still installed and try again."
        case .vpnNotConnected:
            return "LocalDevVPN isn't connected. Open LocalDevVPN, turn the VPN on, then try again."
        case .ddiFailed(let detail):
            return "Couldn't download/mount the Developer Disk Image (\(detail)). Check your connection and try again — or use Reset Developer Disk Image in Settings → JIT."
        case .deviceRefused(let appName, let detail):
            return "The device refused JIT for \(appName). (\(detail)) If this is iOS 26+, the app may not support StikDebug-style JIT yet — check the app's own notes."
        }
    }
}

/// Success wording (plan §5): JIT is per-process, never persistent.
public func bruJITSuccessMessage(appName: String) -> String {
    "JIT enabled for \(appName). It stays on until \(appName) is closed or the phone restarts."
}

// MARK: - Enabled marks vs reboot (v1.0.11)

/// Drop JIT-enabled marks that predate the current boot.
///
/// JIT is per-process: it dies when the target app closes or the
/// phone reboots. The marks live in UserDefaults and used to be
/// reloaded verbatim on every launch, so after a reboot the Apps
/// tab still showed "JIT on" for apps that had definitively lost
/// it — a stale snapshot presented as live state (same class as
/// the v1.0.9 reconcile clobber). A mark set before the current
/// boot started cannot still be true; a mark set after the boot
/// started survives (BrewStore may have restarted while the
/// target app kept running with JIT). `bootDate` is the start of
/// the current boot (`Date(timeIntervalSinceNow:
/// -ProcessInfo.processInfo.systemUptime)` on device); marks
/// within 5 s of it are kept, so clock skew at boot cannot drop
/// a fresh mark. Pure, so the host test exercises it directly.
public func bruJITMarksSurvivingReboot(
    marks: [String: Date], bootDate: Date
) -> [String: Date] {
    marks.filter { _, date in
        date >= bootDate.addingTimeInterval(-5)
    }
}

// MARK: - Script selection (developer-controlled, never a user setting)

/// Which StikJIT script a target app gets. `.none` means no script
/// runs at all (TXM absent → attach alone suffices; TXM unknown →
/// refuse, per StikJITError.txmDetectionUnavailable).
public enum BruJITScriptChoice: Equatable {
    case universal
    case legacy
    case none
}

/// Bundle IDs whose JIT allocator needs the legacy script, per
/// StikDebug's supported-apps list (INTEGRATION.md: legacy.js for
/// ARMSX2, DolphiniOS, Flycast, UTM). Verified 2026-12-05 against
/// the StikDebug source clone (names) plus each app's own bundle
/// ID: DolphiniOS lowercase `me.oatmealdome.dolphinios` (2.2.1
/// release notes — the 2.0.0 capital-D ID was superseded); UTM
/// `com.utmapp.UTM` (UTM's own AltStore repo JSON); Flycast
/// `com.flyinghead.Flycast` (upstream CMakeLists.txt
/// PRODUCT_BUNDLE_IDENTIFIER); ARMSX2 `com.armsx2.ios` (stable)
/// and `com.armsx2.ios.nightly` (nightly, separate app).
/// Everything else gets universal on TXM.
public let bruJITLegacyScriptBundleIDs: Set<String> = [
    // DolphiniOS — me.oatmealdome.dolphinios
    "me.oatmealdome.dolphinios",
    // UTM — com.utmapp.UTM
    "com.utmapp.UTM",
    // Flycast — com.flyinghead.Flycast
    "com.flyinghead.Flycast",
    // ARMSX2 iOS — com.armsx2.ios
    "com.armsx2.ios",
    // ARMSX2 Nightly — com.armsx2.ios.nightly
    "com.armsx2.ios.nightly",
]

/// Script for one target app. `txmPresent == nil` (unknown) refuses
/// with `.none` — the manager turns that into the txm-detection
/// error instead of guessing.
public func bruJITScript(forBundleID bundleID: String, txmPresent: Bool?) -> BruJITScriptChoice {
    guard let txmPresent else { return .none }
    guard txmPresent else { return .none }
    if bruJITLegacyScriptBundleIDs.contains(bundleID) { return .legacy }
    return .universal
}

// MARK: - Developer Disk Image catalog (mirrors StikJIT's own catalog)

/// Which DDI format the running iOS needs: cryptex on iOS >= 26.4
/// (5 files), personalized below that (3 files). Mirrors
/// StikJIT's DDIMountMethod.current exactly.
public enum BruDDIMountMethod: Equatable {
    case cryptex
    case personalized

    public static func current(osMajor: Int, osMinor: Int) -> BruDDIMountMethod {
        (osMajor > 26 || (osMajor == 26 && osMinor >= 4)) ? .cryptex : .personalized
    }
}

/// One DDI file to download, as StikJIT's DeveloperDiskImageService
/// lists it (doronz88 mirror — third-party, see BUILD-NOTES.md).
public struct BruDDIDownloadItem: Equatable {
    public var name: String
    public var url: URL
    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }
}

/// The DDI file list for this iOS version (3 files ≤ 26.3, 5 files
/// ≥ 26.4). The actual download is StikJIT's job
/// (prepareDevice); this list is what the UI shows and the tests
/// pin down, so a mirror layout change is caught.
public func bruDDIDownloadItems(osMajor: Int, osMinor: Int) -> [BruDDIDownloadItem] {
    let method = BruDDIMountMethod.current(osMajor: osMajor, osMinor: osMinor)
    let directory = method == .cryptex ? "Xcode_iOS_DDI_Cryptex" : "Xcode_iOS_DDI_Personalized"
    let base = URL(string: "https://github.com/doronz88/DeveloperDiskImage/raw/refs/heads/main/PersonalizedImages/\(directory)")!
    var items = [
        BruDDIDownloadItem(name: "BuildManifest.plist", url: base.appendingPathComponent("BuildManifest.plist")),
        BruDDIDownloadItem(name: "Image.dmg", url: base.appendingPathComponent("Image.dmg")),
        BruDDIDownloadItem(name: "Image.dmg.trustcache", url: base.appendingPathComponent("Image.dmg.trustcache")),
    ]
    if method == .cryptex {
        items.append(BruDDIDownloadItem(name: "Image.dmg.cryptex_info", url: base.appendingPathComponent("Image.dmg.cryptex_info")))
        items.append(BruDDIDownloadItem(name: "Image.dmg.root_hash", url: base.appendingPathComponent("Image.dmg.root_hash")))
    }
    return items
}

// MARK: - Pairing-file export filename

/// Export filename for the pairing file: `<DeviceName>
/// .mobiledevicepairing` — the convention StikDebug, SideStore,
/// JitterbugPair and `idevice_pair` all accept on import.
/// Sanitized: apostrophes dropped, spaces become `-`, anything
/// that is not a letter, digit, `-`, `_` or `.` is dropped.
/// Empty result falls back to `pairingFile.mobiledevicepairing`.
public func bruPairingExportFileName(deviceName: String) -> String {
    var cleaned = ""
    for ch in deviceName {
        switch ch {
        case " ": cleaned.append("-")
        case "'", "’": break // dropped, not replaced
        case _ where ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".":
            cleaned.append(ch)
        default: break // /, :, control chars, other punctuation: dropped
        }
    }
    // Collapse runs of '-' and trim leading/trailing ones.
    while cleaned.contains("--") { cleaned = cleaned.replacingOccurrences(of: "--", with: "-") }
    cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    guard !cleaned.isEmpty else { return "pairingFile.mobiledevicepairing" }
    return "\(cleaned).mobiledevicepairing"
}

// MARK: - JIT-ready entitlements merge

/// The entitlements dict a sign produces when the JIT-ready option
/// is considered. `jitReady == false` returns `base` untouched
/// (nil stays nil — the caller keeps its existing fallback).
/// `jitReady == true` forces `get-task-allow = true` over whatever
/// the base carried (profile, user file, or the empty-profile
/// fallback), and when there is no base at all builds the minimal
/// dict from the profile's application identifier. Every other key
/// is untouched. Used by BruSigningEngine.buildEntitlements and by
/// the empty-profile fallback path (FPProvisioning), so both agree.
public func bruJITEntitlements(jitReady: Bool, base: [String: Any]?,
                               applicationIdentifier: String) -> [String: Any]? {
    guard jitReady else { return base }
    var dict = base ?? ["application-identifier": applicationIdentifier]
    dict["get-task-allow"] = true
    return dict
}

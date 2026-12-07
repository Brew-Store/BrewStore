// BruPairingSupport.swift
//
// BrewStore — on-device pairing support for v1.0.2. Pure Foundation:
// no UIKit / SwiftUI / IDeviceKit imports, so this file compiles on
// the Linux host and is exercised directly by
// host-tests/PairingHostTest.swift (no mirrors — the test compiles
// the real file).
//
// The actual pairing flow lives in OnDevicePairing.swift (a port of
// Feather's OnDevicePairing, iOS 27+ only); this file holds the parts
// that are pure decisions / pure data so they can be host-tested:
//   - which route a given iOS version gets (on-device vs import-only),
//   - the Bonjour service constants,
//   - the TXT-record builder for the advertised service.

import Foundation

/// Which pairing route a given iOS version gets. iOS 27 is where the
/// phone can pair with itself on-device (pairable_host_* FFI);
/// below that the only route is a pairing file made on a computer.
public enum BruPairingRoute: Equatable {
    /// iOS 27+: "Pair on This iPhone" — no computer.
    case onDevice
    /// Below iOS 27: import a .mobiledevicepairing file made on a
    /// computer with a pairing tool (e.g. JitterbugPair or
    /// idevice_pair Remote Pairing), then no computer is needed
    /// to install.
    case importOnly
}

public func bruPairingRoute(osVersion: OperatingSystemVersion) -> BruPairingRoute {
    osVersion.majorVersion >= 27 ? .onDevice : .importOnly
}

public func bruOnDevicePairingAvailable(osVersion: OperatingSystemVersion) -> Bool {
    bruPairingRoute(osVersion: osVersion) == .onDevice
}

/// Constants for the advertised `_remotepairing-pairable-host._tcp`
/// Bonjour service. Ported from Feather's OnDevicePairing, adapted:
/// host name "FeatherPlus" -> "BrewStore", notification ID
/// "RyukSign.pairing" -> "BrewStore.pairing".
public enum BruPairingConstants {    /// Bonjour service type the phone advertises while pairing.
    public static let serviceType = "_remotepairing-pairable-host._tcp"
    /// Human-readable name shown on the device during pairing.
    public static let hostName = "BrewStore"
    /// User-notification identifier for the pairing PIN / result.
    public static let notificationID = "BrewStore.pairing"
    /// Pairing attempt budget (Feather: 600s). Past this the attempt
    /// fails with "Pairing timed out" instead of waiting forever.
    public static let timeoutSeconds: TimeInterval = 600
}

/// Build the DNS TXT record for the advertised pairing service from
/// the XML plist dictionary `pairable_host_prepare` returns.
/// Ported from Feather's OnDevicePairing._txtRecord: entries sorted
/// by key, each `key=value` length-prefixed (one length byte, so an
/// entry over 255 bytes fails the whole record).
public func bruPairingTXTRecord(fromPlist plist: Data) -> Data? {
    guard let entries = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any] else {
        return nil
    }
    var record = Data()
    for (key, value) in entries.sorted(by: { $0.key < $1.key }) {
        let bytes: Data
        switch value {
        case let data as Data: bytes = data
        case let string as String: bytes = Data(string.utf8)
        default: bytes = Data("\(value)".utf8)
        }
        let entry = Data(key.utf8) + Data("=".utf8) + bytes
        guard entry.count <= 255 else { return nil }
        record.append(UInt8(entry.count))
        record.append(entry)
    }
    return record
}

// MARK: - Pairing diagnostics (v1.0.3)
//
// Devon is on iOS 27.0.1 with Developer Mode ON, and the "Pair with
// BrewStore" entry still does not appear in Settings > Privacy &
// Security > Developer Mode. So the version gate and Developer Mode
// are ruled out, and the failure is in the advertisement /
// permission path. The pairing section therefore shows a
// diagnostics line built from these values, so the next report can
// say exactly which step failed instead of guessing.
//
// What the app can and cannot know (honest limits, stated in the
// line itself where they apply):
//   - DNSServiceRegister result: known — v1.0.2 swallowed it.
//     v1.0.3 records it and fails fast on error.
//   - Local Network permission: iOS gives apps NO public API to
//     read it. The line reports whether the permission prompt was
//     triggered (a Bonjour browse/register does that, once the
//     NSLocalNetworkUsageDescription key exists — it did not in
//     v1.0.2) and tells the user where to check it in Settings.
//   - Developer Mode: iOS gives apps NO API to read it either. The
//     line says so plainly and asks the user to confirm it in
//     Settings; it never claims a value it cannot read.
//   - PIN notification: the authorization state is readable via
//     UNUserNotificationCenter and is reported.

/// Result of the Bonjour advertisement step.
public enum BruPairingAdvertiseStatus: Equatable {
    /// Pairing has not been started in this session.
    case notStarted
    /// DNSServiceRegister was called and is live; Settings should
    /// list the entry while this holds (if the permission and
    /// Developer Mode conditions are met).
    case advertising
    /// DNSServiceRegister returned an error. `code` is the raw
    /// DNSServiceErrorType; `message` is the plain-words reading.
    case failed(code: Int32, message: String)

    public var label: String {
        switch self {
        case .notStarted: return "not started"
        case .advertising: return "on — service registered"
        case .failed(let code, let message): return "FAILED (\(message), code \(code))"
        }
    }
}

/// Plain-words reading of a DNSServiceRegister error code.
/// kDNSServiceErr_NoError is 0; the common failures are the
/// negative kDNSServiceErr_* values from <dns_sd.h>.
public func bruDNSServiceErrorDescription(_ code: Int32) -> String {
    switch code {
    case 0: return "no error"
    case -65537: return "unknown error"
    case -65538: return "no such name"
    case -65539: return "no memory"
    case -65540: return "bad parameter"
    case -65541: return "bad reference"
    case -65542: return "bad state"
    case -65543: return "bad flags"
    case -65544: return "unsupported"
    case -65545: return "not initialized"
    case -65548: return "already registered"
    case -65549: return "name conflict"
    case -65551: return "invalid"
    case -65553: return "not permitted"
    case -65792: return "no router / no network"
    default: return "DNS error \(code)"
    }
}

/// Everything the pairing section's diagnostics line reports.
public struct BruPairingDiagnostics: Equatable {
    public var iosVersion: String
    public var advertising: BruPairingAdvertiseStatus
    /// True once the app has triggered the Local Network prompt
    /// (Bonjour browse/register). Does NOT mean granted — iOS has
    /// no API to read the grant; the user checks Settings.
    public var localNetworkPromptTriggered: Bool
    /// Notification authorization, as read from the system:
    /// "allowed", "denied", "not asked yet", or "unknown".
    public var notificationStatus: String
    /// Pairing state label ("idle", "waiting", "PIN shown",
    /// "paired", or the failure message).
    public var pairingState: String

    public init(iosVersion: String, advertising: BruPairingAdvertiseStatus, localNetworkPromptTriggered: Bool, notificationStatus: String, pairingState: String) {
        self.iosVersion = iosVersion
        self.advertising = advertising
        self.localNetworkPromptTriggered = localNetworkPromptTriggered
        self.notificationStatus = notificationStatus
        self.pairingState = pairingState
    }
}

/// One diagnostics line for the pairing section. Each field is
/// labelled so a screenshot / copy-paste of the line answers the
/// four-way split: advertising failed vs. permission vs.
/// Developer Mode vs. everything fine but iOS still not listing it.
public func bruPairingDiagnosticsLine(_ d: BruPairingDiagnostics) -> String {
    "iOS \(d.iosVersion) · Advertising: \(d.advertising.label) · Local Network prompt: \(d.localNetworkPromptTriggered ? "requested — check Settings › BrewStore › Local Network is on" : "not requested yet — tap Pair to request it") · PIN notifications: \(d.notificationStatus) · Developer Mode: cannot be read by apps — confirm it is on in Settings › Privacy & Security › Developer Mode · Pairing: \(d.pairingState)"
}

/// The four-way plain-words verdict for the next report, from the
/// facts the app can actually know. Developer Mode is the one
/// input the app cannot read, so it is always a "confirm it"
/// outcome, never a verdict.
public func bruPairingDiagnosisSummary(advertising: BruPairingAdvertiseStatus, localNetworkPromptTriggered: Bool) -> String {
    switch advertising {
    case .failed(let code, let message):
        return "Advertising failed (\(message), code \(code)) — the pairing service never reached Bonjour, so Settings cannot list it. Check Settings › BrewStore › Local Network is on, then try again."
    case .advertising:
        return localNetworkPromptTriggered
            ? "Advertising is on and the Local Network prompt was requested. If Settings still shows no entry, confirm Developer Mode is on in Settings › Privacy & Security › Developer Mode and that Settings › BrewStore › Local Network is on."
            : "Advertising is on. If Settings still shows no entry, confirm Developer Mode is on and Local Network is allowed for BrewStore in Settings."
    case .notStarted:
        return "Pairing has not started — tap “Pair on This iPhone” and read the diagnostics line again."
    }
}

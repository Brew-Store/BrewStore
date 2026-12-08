// BruDirectOTAInstall.swift
//
// BrewStore — direct OTA install for v1.0.5.
//
// v1.0.5 removes the install progress-bar screen entirely (Devon's
// explicit flow change): there is no install popup, no progress view
// model, no pairing-channel install, no Cancel / timeout / watchdog
// UI. The Install tap goes STRAIGHT to the iOS system install prompt:
//
//   1. Start the embedded OTA server (BruOTAServer — 0.0.0.0 bind,
//      LAN-IP URLs, own background task) serving the signed .ipa.
//   2. Resolve the manifest URL from the PUBLIC genPlist service
//      (BruManifestService, Feather's port — v1.0.4), with fetchurl
//      = the .ipa served from this phone at the LAN IP. The .ipa
//      itself never leaves the phone; only the manifest is
//      generated remotely.
//   3. Open itms-services:// with that public manifest URL — iOS
//      shows the system "Install app?" prompt at once. No
//      intermediate screen, no progress bar, no popup before it.
//   4. The server stays alive for a 120s grace period (and the
//      install holds a background task) so installd can fetch the
//      .ipa after the prompt.
//
// There is NO local-manifest fallback in the happy path: when the
// public service returns a link, that link is used. If the manifest
// cannot be resolved at all, or the server cannot start, the tap
// fails with a plain-words alert (reason + the manifest / payload
// URL when known) — never a dead bar, never a stuck screen.
//
// The pairing channel is NOT part of this flow: Install never
// requires a pairing file and never shows the pairing-file error.
// BruInstaller.swift still exists (the pairing section in the
// signing sheet imports / reports the pairing file), but nothing
// in this file calls it or gates on it.
//
// The pure decision (which itms-services URL to open, or which
// failure to report) is plain Foundation so it compiles on the
// Linux host and is exercised directly by
// host-tests/InstallHostTest.swift. The UIKit installer class
// below it is device-only.

import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Pure decision (host-testable)

// The outcome of an Install tap, decided before any UI is shown.
public enum BruDirectOTAInstallDecision {
    /// Open this itms-services URL — it carries the PUBLIC manifest,
    /// so iOS shows the system "Install app?" prompt at once.
    case openInstallURL(URL)
    /// The install could not start. Shown as a plain alert: the
    /// reason in plain words, plus the manifest / payload URL when
    /// known. Never a progress screen.
    case failure(BruDirectOTAInstallFailure)
}

/// A failed Install tap, in plain words, for the alert.
public struct BruDirectOTAInstallFailure: Identifiable {
    public let id = UUID()
    /// Plain-words reason, e.g. "Could not start the install server…".
    public let message: String
    /// The manifest URL that was (or would have been) handed to iOS,
    /// when known.
    public let manifestURLString: String?
    /// The payload URL installd downloads the .ipa from, when known.
    public let payloadURLString: String?

    public init(message: String, manifestURLString: String? = nil, payloadURLString: String? = nil) {
        self.message = message
        self.manifestURLString = manifestURLString
        self.payloadURLString = payloadURLString
    }

    /// The alert body: the reason first, then the URLs iOS / installd
    /// needed, so Devon can report exactly what it says and names.
    public var alertText: String {
        var text = message
        if let manifestURLString, !manifestURLString.isEmpty {
            text += "\n\nManifest: \(manifestURLString)"
        }
        if let payloadURLString, !payloadURLString.isEmpty {
            text += "\nApp download: \(payloadURLString)"
        }
        return text
    }
}

/// The itms-services URL for a resolved manifest URL — or nil when
/// there is no manifest URL at all (no candidates could be built).
/// The manifest MUST be a public one (BruManifestService): handing
/// itms-services a local-HTTP manifest is why installd said "can't
/// connect" in v1.0.3. There is no local-manifest fallback here —
///
/// a nil manifest is a failure, reported as a plain alert, not a
/// silent downgrade to a URL iOS will refuse.
public func bruDirectOTAInstallURL(manifestURL: URL?) -> URL? {
    guard let manifestURL else { return nil }
    return URL(string: bruOTAInstallURLString(manifestURLString: manifestURL.absoluteString))
}

/// Decide the Install tap from the resolved manifest URL:
/// a public manifest URL becomes the itms-services URL to open;
/// a missing manifest becomes a plain-words failure naming the
/// payload URL (so the alert can say exactly what installd would
/// have fetched). No progress state is produced on either path.
public func bruDirectOTAInstallDecision(manifestURL: URL?, payloadURLString: String?) -> BruDirectOTAInstallDecision {
    guard let installURL = bruDirectOTAInstallURL(manifestURL: manifestURL) else {
        return .failure(BruDirectOTAInstallFailure(
            message: "Could not build the install link: the public manifest service did not return a link for this app. Check your connection and try again — the signed IPA is saved and can be shared in the meantime.",
            manifestURLString: nil,
            payloadURLString: payloadURLString
        ))
    }
    return .openInstallURL(installURL)
}

// The outcome of the tap once the installer has acted on the
// decision above: either the system prompt was opened, or the
// failure to show as a plain alert.
public enum BruDirectOTAInstallResult {
    /// The system prompt was opened (itms-services, or the Safari
    /// redirect page when a direct open was refused). Nothing more
    /// to show — iOS takes it from here.
    case systemPromptOpened
    /// The install could not start. Shown as a plain alert.
    case failure(BruDirectOTAInstallFailure)
}

// MARK: - Device installer (UIKit only)

#if canImport(UIKit)

/// Owns the OTA server for one Install tap and opens the system
/// prompt directly. Held as a @StateObject by the signing sheet so
/// the server (and its background task) outlive the tap itself.
@MainActor
final class BruDirectOTAInstaller: ObservableObject {
    /// The embedded server serving the signed .ipa at the LAN IP.
    /// Kept alive by this object until the 120s grace period ends.
    let otaServer = BruOTAServer()

    /// v1.0.4 keep-alive (Feather's AppInstaller wraps the install
    /// in a BackgroundTaskManager so iOS cannot suspend the app
    /// mid-install): begun when the tap starts, ended when the
    /// grace period ends or the attempt fails. The OTA server
    /// already holds its own background task while serving.
    private var installBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var otaStopTask: Task<Void, Never>?

    /// Install tap: start the server, resolve the PUBLIC manifest
    /// URL, open itms-services straight away. Returns
    /// .systemPromptOpened when iOS took the link, or .failure with
    /// a plain-words reason (shown as an alert by the caller).
    func install(signedIPAURL: URL, appName: String, bundleID: String, version: String) async -> BruDirectOTAInstallResult {
        // A fresh tap replaces any previous server / grace timer.
        otaStopTask?.cancel()
        otaStopTask = nil
        otaServer.stop()
        beginInstallBackgroundTask()

        // 1. Start the server serving this signed .ipa.
        do {
            try otaServer.start(ipaURL: signedIPAURL, bundleID: bundleID, version: version, title: appName)
        } catch {
            endInstallBackgroundTask()
            return .failure(BruDirectOTAInstallFailure(
                message: "Could not start the install server on this iPhone: \(error.localizedDescription). The signed IPA is saved — try again, or share it to install from a computer.",
                manifestURLString: nil,
                payloadURLString: nil
            ))
        }
        // v1.3.1 build 29: installd fetches the .ipa from this
        // server only after the user taps Install on the system
        // prompt — that fetch is the countdown's definitive
        // Install signal (it resolves the case where tapping
        // Install leaves the app in the foreground and the
        // lifecycle alone would conclude Cancel). The watcher
        // ignores the call unless armed for a self-install, so
        // this is set for every install, not just BrewStore's.
        otaServer.onIPAFetch = { BruSelfInstallCountdown.shared.noteInstallFetch() }

        let payloadURLString = bruOTAPayloadURLString(port: otaServer.port, host: otaServer.advertisedHost)
        let payloadURL = URL(string: payloadURLString)

        // 2. Resolve the PUBLIC manifest URL (Feather's genPlist
        //    endpoints). Only the manifest is generated remotely —
        //    the .ipa is served from this phone (fetchurl above).
        otaServer.setManifestResolving(true)
        let manifest = await BruManifestService.resolve(
            bundleID: bundleID, name: appName, version: version, payloadURL: payloadURL
        )
        otaServer.setPublicManifestURL(manifest)
        otaServer.setManifestResolving(false)

        // 3. No public manifest = plain alert, not a local fallback.
        switch bruDirectOTAInstallDecision(manifestURL: manifest, payloadURLString: payloadURLString) {
        case .failure(let failure):
            stopServerNow()
            return .failure(failure)
        case .openInstallURL(let installURL):
            // 4. Straight to the system prompt — no screen in between.
            //    Keep the server alive for installd (120s grace).
            scheduleOTAStopAfterGrace()
            if await UIApplication.shared.open(installURL) {
                // v1.3.1 build 29: the install is handed off to iOS
                // now — but the countdown does NOT start here. The
                // prompt watcher is armed instead: the countdown
                // starts only after the prompt outcome confirms
                // Install (the app backgrounded), and a Cancel
                // (prompt dismissed, app active again, never
                // backgrounded) starts no countdown and suspends
                // nothing. Only for BrewStore itself.
                BruSelfInstallCountdown.shared.armIfSelf(bundleID: bundleID)
                return .systemPromptOpened
            }
            // iOS 18 fallback: a direct itms-services open can be
            // refused, but opening the same link from a Safari
            // navigation works — the server's /install page redirects
            // to the same itms-services URL.
            if let pageURL = otaServer.installPageURL, await UIApplication.shared.open(pageURL) {
                // v1.3.1 build 29: same arming as above (see the
                // direct-open path) — the countdown starts only
                // after the prompt outcome confirms Install, and
                // only for BrewStore itself.
                BruSelfInstallCountdown.shared.armIfSelf(bundleID: bundleID)
                return .systemPromptOpened
            }
            return .failure(BruDirectOTAInstallFailure(
                message: "iOS would not open the install link. The signed IPA is saved — try again, or share it to install from a computer.",
                manifestURLString: manifest?.absoluteString,
                payloadURLString: payloadURLString
            ))
        }
    }

    /// Stop the OTA server now (explicit stop / failed tap).
    func stopServerNow() {
        otaStopTask?.cancel()
        otaStopTask = nil
        otaServer.stop()
        endInstallBackgroundTask()
    }

    /// Stop the OTA server after a grace period instead of at once.
    /// installd may only fetch the .ipa seconds after the prompt
    /// appears, so the server gets 120s (v1.0.3) after the tap.
    func scheduleOTAStopAfterGrace(seconds: TimeInterval = 120) {
        otaStopTask?.cancel()
        guard otaServer.isRunning else { return }
        otaStopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.stopServerNow() }
        }
    }

    private func beginInstallBackgroundTask() {
        guard installBackgroundTask == .invalid else { return }
        installBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "BrewStore Install") { [weak self] in
            Task { @MainActor [weak self] in self?.endInstallBackgroundTask() }
        }
    }

    private func endInstallBackgroundTask() {
        guard installBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(installBackgroundTask)
        installBackgroundTask = .invalid
    }
}

#endif

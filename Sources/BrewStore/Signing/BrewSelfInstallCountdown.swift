// BrewSelfInstallCountdown.swift
//
// BrewStore — self-install countdown popup + suspend. Written for
// BrewStore v1.3.0.
//
// When BrewStore is installed THROUGH BrewStore (a BrewStore IPA
// file, or the Settings "Update BrewStore" button), the install is
// handed off to iOS first (itms-services opened — see
// BruDirectOTAInstaller.install), and then this shows a native
// popup counting down "3" → "2" → "1", one second each, with the
// subtitle "app will close in 3 seconds" (Devon's exact words),
// and suspends the app so the replacement can carry on.
//
// iOS has no public "minimize" API. The suspend is the standard
// trick sideloaded stores use: UIApplication has a private
// -suspend method; the selector is formed with
// NSSelectorFromString because #selector cannot name a private
// method in Swift. The OTA server keeps serving the signed .ipa
// after the suspend (it holds a background task + the 120s grace
// period — see BruDirectOTAInstaller), so installd can still
// fetch it.
//
// UIKit-only: NOT compiled in the Linux host tests (the host UIKit
// stub is UIImage-only). The countdown sequence itself is the pure
// BruCountdownState in BrewSelfUpdate.swift, which the host tests
// do prove.

#if canImport(UIKit)
import UIKit

@MainActor
final class BruSelfInstallCountdown {
    static let shared = BruSelfInstallCountdown()

    private var alert: UIAlertController?
    private var countdownTask: Task<Void, Never>?

    /// Start the countdown after an install was handed off to iOS —
    /// but ONLY when the installed app is BrewStore itself. Any
    /// other bundle ID is a no-op: the countdown never fires for
    /// another app.
    func beginIfSelf(bundleID: String) {
        guard BruSelfUpdate.isSelfInstall(bundleID: bundleID) else { return }
        begin()
    }

    /// Show the 3→2→1 popup, then suspend. A running countdown is
    /// replaced, never stacked.
    func begin() {
        countdownTask?.cancel()
        countdownTask = nil
        alert?.dismiss(animated: false)
        let alert = UIAlertController(
            title: "\(BruCountdownState.startCount)",
            message: BruSelfUpdate.countdownSubtitle,
            preferredStyle: .alert
        )
        self.alert = alert
        // Present on the top-most view controller, so the popup
        // appears over the signing sheet too (a SwiftUI .alert on
        // ContentView cannot present while a sheet is up).
        if let top = topViewController() {
            top.present(alert, animated: true)
        }
        countdownTask = Task { [weak self] in
            var state = BruCountdownState()
            // Titles 3 → 2 → 1, one second each; the "1" shows for
            // its full second before the suspend.
            while let next = state.tick() {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.alert?.title = "\(next)"
            }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.alert?.dismiss(animated: true)
            self?.alert = nil
            Self.suspendApp()
        }
    }

    /// Suspend (minimize) the app — see the file header for why
    /// this is the standard trick and why NSSelectorFromString is
    /// used instead of #selector.
    static func suspendApp() {
        _ = UIApplication.shared.perform(NSSelectorFromString("suspend"))
    }

    private func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: { $0.isKeyWindow })
            ?? scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })
        guard var top = window?.rootViewController else { return nil }
        while let presented = top.presentedViewController { top = presented }
        return top
    }
}
#endif

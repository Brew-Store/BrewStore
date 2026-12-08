// BrewSelfInstallCountdown.swift
//
// BrewStore — self-install countdown popup + suspend. Written for
// BrewStore v1.3.0, reworked in v1.3.1 build 29 (prompt
// watcher + installd-fetch Install signal).
//
// When BrewStore is installed THROUGH BrewStore (a BrewStore IPA
// file, or the Settings "Update BrewStore" button), the install is
// handed off to iOS first (itms-services opened — see
// BruDirectOTAInstaller.install), and the countdown starts ONLY
// after the system prompt's outcome is known:
//
//   * The installer ARMS the prompt watcher (armIfSelf) when the
//     itms-services link is opened. Nothing counts down yet.
//   * The system prompt makes the app resign active. If the
//     prompt is dismissed and the app becomes active again
//     WITHOUT having been backgrounded since the trigger, that
//     is Cancel: no countdown starts, nothing suspends, the app
//     stays exactly where it was.
//   * If the app is backgrounded after the trigger, that is
//     Install: the countdown/suspend path runs so the user ends
//     up on the home screen watching the install.
//
// iOS gives the app NO callback for the prompt choice, so the
// outcome is inferred from the lifecycle alone — the pure
// BruSelfInstallPromptWatch in BrewSelfUpdate.swift (host-tested)
// makes the decision; this file only feeds it scene-phase events
// (BrewStoreApp forwards them) and acts on its outcomes. A
// Cancel is only confirmed after a short grace delay with the
// app still active, so a transient active blip on the Install
// path (prompt dismissed, then the app backgrounds) is not
// misread as Cancel.
//
// On the Install path the app may already be backgrounded
// when the outcome is known, so the 3-2-1 popup cannot be
// shown — presenting an alert from a backgrounded app fails,
// and a stale alert could surface if the old app is reopened
// before the replacement lands. begin() therefore skips the
// popup and suspends at once when the app is backgrounded (the
// suspend is the point there: it guarantees the app is not
// frontmost while the replacement installs). When the app is
// in the foreground the popup shows exactly as before: title
// "3" → "2" → "1", one second each, subtitle "app will close
// in 3 seconds" (Devon's exact words), then the app suspends.
// The second Install signal (v1.3.1 build 29) is the installd
// fetch: installd only fetches the .ipa from BrewStore's own
// embedded OTA server after the user taps Install, so a fetch
// observed while the watcher is armed IS Install — even when
// tapping Install leaves the app in the foreground and the
// lifecycle alone would have concluded Cancel. See
// BruSelfInstallPromptWatch.noteInstallFetch() and
// BruOTAServer.onIPAFetch.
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
// BruCountdownState in BrewSelfUpdate.swift, and the prompt
// outcome is the pure BruSelfInstallPromptWatch in the same file,
// which the host tests do prove.

#if canImport(UIKit)
import UIKit

@MainActor
final class BruSelfInstallCountdown {
    static let shared = BruSelfInstallCountdown()

    private var alert: UIAlertController?
    private var countdownTask: Task<Void, Never>?
    /// The pure prompt-outcome watcher (BrewSelfUpdate.swift).
    private var watch = BruSelfInstallPromptWatch()
    /// The Cancel confirmation timer (see noteBecameActive).
    private var cancelConfirmationTask: Task<Void, Never>?

    /// Arm the prompt watcher after a self-install was handed
    /// off to iOS — but ONLY when the installed app is BrewStore
    /// itself. Any other bundle ID is a no-op: the watcher never
    /// arms, and the countdown never fires for another app.
    /// The countdown does NOT start here: it starts only when
    /// the watcher confirms Install (the app backgrounded after
    /// the prompt). A fresh arm replaces any previous watch
    /// (and any pending Cancel confirmation or countdown).
    func armIfSelf(bundleID: String) {
        guard BruSelfUpdate.isSelfInstall(bundleID: bundleID) else { return }
        cancelConfirmationTask?.cancel()
        cancelConfirmationTask = nil
        countdownTask?.cancel()
        countdownTask = nil
        alert?.dismiss(animated: false)
        alert = nil
        watch.arm(bundleID: bundleID)
    }

    /// The system prompt appeared (the app resigned active).
    /// Fed from BrewStoreApp's scenePhase .inactive.
    func notePromptShown() {
        watch.notePromptShown()
    }

    /// The app entered the background while the watcher is
    /// armed: the Install path. Any pending Cancel confirmation
    /// is dropped (Install wins), the countdown/suspend path
    /// runs, and the watcher resets.
    /// Fed from BrewStoreApp's scenePhase .background.
    func noteBackgrounded() {
        cancelConfirmationTask?.cancel()
        cancelConfirmationTask = nil
        guard watch.noteBackgrounded() == .startCountdown else { return }
        begin()
        watch.reset()
    }

    /// installd fetched the .ipa from the embedded OTA server
    /// while the watcher is armed: the Install path. Any pending
    /// Cancel confirmation is dropped (a fetch during the grace
    /// window is Install, not Cancel), the countdown/suspend
    /// path runs, and the watcher resets. Fed from
    /// BruOTAServer.onIPAFetch (set by BruDirectOTAInstaller).
    func noteInstallFetch() {
        cancelConfirmationTask?.cancel()
        cancelConfirmationTask = nil
        guard watch.noteInstallFetch() == .startCountdown else { return }
        begin()
        watch.reset()
    }

    /// The app became active again while the watcher is armed:
    /// possibly Cancel — but only a candidate until the grace
    /// delay confirms it (see BruSelfInstallPromptWatch). The
    /// timer fires confirmCancel() unless the app backgrounds
    /// first, in which case noteBackgrounded() cancels it and
    /// the Install path runs instead.
    /// Fed from BrewStoreApp's scenePhase .active.
    func noteBecameActive() {
        guard watch.noteBecameActive() == .beginCancelConfirmation else { return }
        cancelConfirmationTask?.cancel()
        cancelConfirmationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(BruSelfInstallPromptWatch.cancelConfirmationDelay))
            guard !Task.isCancelled else { return }
            self?.confirmCancel()
        }
    }

    /// The Cancel confirmation timer fired with the app still
    /// active: Cancel is confirmed — start no countdown,
    /// suspend nothing, stay exactly where the app is.
    private func confirmCancel() {
        cancelConfirmationTask = nil
        guard watch.confirmCancel() == .cancelled else { return }
        watch.reset()
    }

    /// Show the 3→2→1 popup, then suspend. A running countdown is
    /// replaced, never stacked. When the app is already
    /// backgrounded (the Install path) the popup cannot be
    /// seen, so it is skipped and the app suspends at once —
    /// see the file header.
    func begin() {
        countdownTask?.cancel()
        countdownTask = nil
        alert?.dismiss(animated: false)
        alert = nil
        if UIApplication.shared.applicationState == .background {
            Self.suspendApp()
            return
        }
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

// BrewStoreApp.swift
//
// BrewStore — app entry point. v1.0.0.
//
// Owns the shared BrewStoreState and the SigningCoordinator that drives
// the signing sheet. Certificate-only signing. No account sign-in.

import SwiftUI
import FilePickerFix

@main
struct BrewStoreApp: App {
    init() {
        // v1.0.7: install BrewStore's own file-picker fix before any
        // picker can appear — copy-mode forcing + relocate (Feather's
        // fix) and the host-identity rewrite for re-signed installs.
        // Self-gating: on a correctly-signed install (signed app ID
        // == bundle ID) the host-identity half does nothing.
        BrewFilePickerFixInstall()
    }

    @StateObject private var state = BrewStoreState()
    @StateObject private var signingCoordinator = SigningCoordinator()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .environmentObject(signingCoordinator)
                .preferredColorScheme(state.settings.appearance.colorScheme)
                .onAppear {
                    BruPaths.ensureDirectories()
                }
                .task {
                    // v1.3.2 build 36: the launch update check runs
                    // CONCURRENTLY with the source refresh instead
                    // of after it — with 70+ sources the refresh
                    // can take a minute, and the "Update Found"
                    // popup used to wait behind all of it (then
                    // interrupt whatever Devon was doing). Same
                    // check, same popup, same silence on failure.
                    async let updateCheck: Void = state.checkSelfUpdateOnLaunch()
                    if state.settings.autoRefreshSourcesOnLaunch {
                        await state.sources.refreshAll()
                    }
                    await updateCheck
                }
                // v1.0.3: a failed launch fetch used to stay failed
                // until relaunch — refresh stale/failed sources
                // when the app becomes active again. refreshStale
                // only touches sources with an error, never
                // refreshed, or older than 15 min, and throttles
                // attempts to one per 60 s.
                //
                // v1.3.1 build 29: the same phase changes feed the
                // self-install prompt watcher, so the 3-2-1
                // countdown starts only after the system prompt's
                // outcome is known — Cancel (prompt dismissed,
                // app active again, never backgrounded) starts
                // no countdown and suspends nothing; Install
                // (app backgrounded after the prompt) runs the
                // countdown/suspend path. See
                // BruSelfInstallPromptWatch (BrewSelfUpdate.swift)
                // for the decision and its honest limits.
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        Task { await state.sources.refreshStale() }
                        #if canImport(UIKit)
                        BruSelfInstallCountdown.shared.noteBecameActive()
                        #endif
                    case .inactive:
                        #if canImport(UIKit)
                        BruSelfInstallCountdown.shared.notePromptShown()
                        #endif
                    case .background:
                        #if canImport(UIKit)
                        BruSelfInstallCountdown.shared.noteBackgrounded()
                        #endif
                    @unknown default:
                        break
                    }
                }
                .onOpenURL { url in
                    _ = state.handleOpenURL(url)
                }
        }
    }
}

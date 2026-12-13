// ContentView.swift
//
// BrewStore — root tab bar. Plain system TabView, five tabs.
// No custom tab bar styling beyond the orange accent.

import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var state: BrewStoreState
    @EnvironmentObject private var signingCoordinator: SigningCoordinator

    /// v1.3.0: the selected tab — the "Update Found" popup's
    /// "Go to Settings" button jumps here (Settings = tag 4).
    @State private var selectedTab = 0

    /// The library app the signing sheet is open for, if the
    /// pending .ipa is a library file. Resolved live so the sheet
    /// gets the app's tweaks/options and reports the sign back.
    private var pendingLibraryApp: BruLibraryApp? {
        guard let url = signingCoordinator.pendingIPAURL else { return nil }
        return state.library.apps.first { $0.fileURL == url }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            TodayView()
                .tabItem {
                    Label("Today", systemImage: "star.fill")
                }
                .tag(0)
            AppsView()
                .tabItem {
                    Label("Apps", systemImage: "square.stack.3d.up.fill")
                }
                .tag(1)
            TweaksView()
                .tabItem {
                    Label("Tweaks", systemImage: "wrench.and.screwdriver.fill")
                }
                .tag(2)
            SourcesView()
                .tabItem {
                    Label("Sources", systemImage: "globe")
                }
                .tag(3)
            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(4)
        }
        .tint(BrewStore.orange)
        // v1.3.2 build 37: the refresh spinning wheel sits
        // badge-style on the Sources tab icon's top-right
        // corner (Devon's placement), visible from every tab
        // while sources refresh and gone when they finish.
        // Driven by the same refresh state as build 36's
        // toolbar wheels, which this replaces. The host view
        // renders nothing itself; it overlays the wheel on the
        // UITabBar (see BruTabRefreshSpinner.swift).
        .background(
            BruTabRefreshSpinnerHost(
                isRefreshing: state.sources.isRefreshing))
        // v1.3.1: the payment sheet asked to jump to Settings →
        // Patreon (Patreon login is mandatory for Patreon apps).
        // Same jump pattern as the "Update Found" popup above.
        .onChange(of: state.goToPatreonSettings) { _, goTo in
            if goTo {
                selectedTab = 4
                state.goToPatreonSettings = false
            }
        }
        // v1.3.0: the launch update popup — title + subtitle are
        // Devon's exact words. "Go to Settings" jumps to the
        // Settings tab (where the Update BrewStore button lives);
        // Dismiss just closes it. Never auto-downloads.
        // v1.1.0: real binding — nils updateFound on any
        // dismissal; `.constant` would leave it set and re-show
        // the popup.
        .alert("\(BruSelfUpdate.updateFoundTitle)", isPresented: Binding(
            get: { state.updateFound != nil },
            set: { if !$0 { state.updateFound = nil } }
        )) {
            Button("Go to Settings") {
                selectedTab = 4
                state.updateFound = nil
            }
            Button("Dismiss", role: .cancel) { state.updateFound = nil }
        } message: {
            Text(BruSelfUpdate.updateFoundMessage)
        }
        .sheet(isPresented: $signingCoordinator.isPresentingSigning) {
            // v1.0.2: the sheet used to be presented bare (no
            // library app, no onSigned) — so a successful sign
            // never reached the Apps tab. Now it gets the library
            // app + tweaks + defaults, and onSigned upserts the
            // signed record into the library at once.
            BruSigningFlowView(
                libraryApp: pendingLibraryApp,
                tweaks: state.tweaks.tweaks,
                signingOptions: state.settings.defaultSigningOptions,
                onSigned: { libraryApp, result in
                    state.handleSigned(libraryApp: libraryApp, result: result)
                },
                onLibraryAppChanged: { updated in
                    state.library.updateApp(updated)
                }
            )
        }
    }
}

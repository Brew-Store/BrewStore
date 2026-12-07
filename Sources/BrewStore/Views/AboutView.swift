// AboutView.swift
//
// BrewStore — About: what BrewStore is, who built the pieces it
// stands on, and the source-format docs.

import SwiftUI

struct AboutView: View {
    @State private var showingFullSpec = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("BrewStore")
                        .font(.title3).bold()
                    Text("An alternative app store for iPhone. Add sources, get apps, add tweaks to the apps you choose, and sign them with your own certificate.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
                HStack {
                    Text("Version")
                    Spacer()
                    Text("\(BrewStore.version) (\(BrewStore.build))")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Bundle ID")
                    Spacer()
                    Text(BrewStore.bundleID)
                        .foregroundColor(.secondary)
                }
            }
            Section(header: Text("Signing")) {
                Text("Certificate-only signing. No account sign-in.")
                    .font(.subheadline)
                Text("Tweaks never inject system-wide. A tweak only goes into an app you pick for it in the Apps tab.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Section(header: Text("Credits")) {
                creditRow(name: "Feather", note: "Signing system — GPL-3.0")
                creditRow(name: "Zsign", note: "Upstream zsign — MIT")
                creditRow(name: "ElleKit", note: "Bundled ellekit.deb (CydiaSubstrate replacement) — BSD-3-Clause, copyright (c) 2022 Évelyne Bélanger — https://github.com/evelyneee/ellekit")
                creditRow(name: "StikDebug", note: "JIT approach reference — https://github.com/StikDebug/StikDebug — AGPL-3.0, no code copied")
                creditRow(name: "StikJIT", note: "MPL-2.0 library that powers Enable JIT — https://github.com/StikDebug/StikJIT")
                Text("BrewStore is released under the GPL-3.0. Enable JIT uses the StikJIT library (MPL-2.0); no StikDebug code is copied, so BrewStore stays GPL-3.0. See the LICENSE file in the BrewStore repository for the full text.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Section(header: Text("Source format")) {
                Text("A BrewStore source is one JSON file with an apps list and a tweaks list. BrewStore also reads AltStore, Feather, Scarlet, ESign, MapleSign, KravaSign and Cydia/Sileo repos, and opens brewstore://, scarlet://, esign:// and altstore:// links.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text("HTTP sources load, but they are unencrypted — anyone on the same network can see what you download from them.")
                    .font(.subheadline)
                    .foregroundColor(.orange)
                Button("View full spec") {
                    showingFullSpec = true
                }
                .foregroundColor(BrewStore.orange)
            }
        }
        .navigationTitle("About")
        .sheet(isPresented: $showingFullSpec) {
            NavigationStack {
                ScrollView {
                    Text(Self.specText)
                        .font(.system(.subheadline, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle("Source Format")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { showingFullSpec = false }
                    }
                }
            }
        }
    }

    private func creditRow(name: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.headline)
            Text(note).font(.subheadline).foregroundColor(.secondary)
        }
    }

    // MARK: - Condensed source-format spec (same text as SOURCE-FORMAT.md)

    static let specText = """
    BrewStore source format — version 1

    A source is one JSON file. "bruStoreVersion" marks it as a
    native BrewStore source. It has an "apps" array and a "tweaks"
    array. Apps need name, bundleID, version, versionDescription
    and downloadURL. Tweaks need name, bundleID and downloadURL.

    Example:
    {
      "bruStoreVersion": 1,
      "name": "My Repo",
      "identifier": "com.example.myrepo",
      "subtitle": "A few favourite apps",
      "apps": [
        {
          "name": "Example App",
          "bundleID": "com.example.app",
          "version": "1.2.3",
          "versionDate": "2026-12-01T00:00:00Z",
          "versionDescription": "What changed in this version.",
          "downloadURL": "https://example.com/app-1.2.3.ipa",
          "iconURL": "https://example.com/icon.png",
          "subtitle": "A short tagline",
          "description": "A longer description of the app.",
          "category": "Utilities",
          "size": 12345678,
          "minimumOSVersion": "16.0",
          "screenshots": ["https://example.com/shot1.png"]
        }
      ],
      "tweaks": [
        {
          "name": "Example Tweak",
          "bundleID": "com.example.tweak",
          "version": "1.0.0",
          "downloadURL": "https://example.com/tweak-1.0.0.dylib",
          "description": "What the tweak does.",
          "type": "dylib",
          "category": "Tweaks",
          "size": 12345
        }
      ]
    }

    App fields: name (required), bundleID (required),
    version (required), versionDescription (required),
    downloadURL (required), versionDate (optional),
    iconURL (optional), subtitle (optional),
    description (optional, default ""),
    category (optional, default ""), size (optional, bytes),
    minimumOSVersion (optional, default ""),
    screenshots (optional, default []).

    Tweak fields: name (required), bundleID (required),
    downloadURL (required), version (optional, default ""),
    description (optional, default ""), type (optional,
    dylib / deb / appex / framework / bundle / zip,
    default from the file name), category (optional),
    size (optional, bytes).

    Compatibility: BrewStore reads BrewStore, AltStore, Feather,
    Scarlet, ESign, MapleSign, KravaSign, Cydia and Sileo
    repos. Link codes: brewstore://source?url=…,
    scarlet://add-repo?url=…, esign://addsource?url=…,
    altstore://source?url=…

    HTTP sources load, but they are unencrypted — anyone on the
    same network can see what you download from them.
    """
}

// BruCertificatesView.swift
//
// BrewStore — certificate management. Written for BrewStore v1.0.0
// (not a copy; adapted in spirit from Feather's BruCertificatesView,
// rebuilt on BruCertificateStore instead of Feather's Core Data).
//
// Import a .p12 + .mobileprovision pair, list them with expiry,
// set the default, delete. Certificate-only — no account sign-in
// anywhere in this app.

import SwiftUI
import UniformTypeIdentifiers

struct BruCertificatesView: View {
    @ObservedObject var store: BruCertificateStore
    @State private var showingAdd = false

    var body: some View {
        List {
            if store.certificates.isEmpty {
                Text("No certificates yet. Add a .p12 signing certificate and its .mobileprovision provisioning profile.")
                    .foregroundColor(.secondary)
            }
            ForEach(store.certificates) { cert in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(cert.displayName).font(.headline)
                        if cert.isDefault {
                            Text("Default").font(.caption).padding(4)
                                .background(Color.accentColor.opacity(0.15)).cornerRadius(4)
                        }
                    }
                    if !cert.teamName.isEmpty {
                        Text(cert.teamName).font(.subheadline).foregroundColor(.secondary)
                    }
                    Text("Allows: \(cert.bundlePattern)").font(.caption).foregroundColor(.secondary)
                    if let exp = cert.expirationDate {
                        Text("Expires \(exp.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundColor(cert.isExpired ? .red : .secondary)
                    }
                }
                .swipeActions {
                    if !cert.isDefault {
                        Button("Set Default") { store.setDefault(cert) }.tint(.blue)
                    }
                    Button("Delete", role: .destructive) { store.deleteCertificate(cert) }
                }
            }
        }
        .navigationTitle("Certificates")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showingAdd = true } label: {
                    Label("Add", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAdd) {
            BruAddCertificateView(store: store)
        }
    }
}

// MARK: - Add certificate

struct BruAddCertificateView: View {
    @ObservedObject var store: BruCertificateStore
    @Environment(\.dismiss) private var dismiss

    @State private var p12URL: URL?
    @State private var provisionURL: URL?
    @State private var password = ""
    @State private var nickname = ""
    @State private var showingP12Picker = false
    @State private var showingProvisionPicker = false
    @State private var errorMessage: String?
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Files") {
                    Button(p12URL?.lastPathComponent ?? "Choose .p12 file") {
                        showingP12Picker = true
                    }
                    Button(provisionURL?.lastPathComponent ?? "Choose .mobileprovision file") {
                        showingProvisionPicker = true
                    }
                }
                Section("Certificate") {
                    SecureField(".p12 password", text: $password)
                    TextField("Nickname (optional)", text: $nickname)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundColor(.red)
                    }
                }
                Section {
                    Button {
                        Task { await importCertificate() }
                    } label: {
                        if isImporting { ProgressView() } else { Text("Import Certificate") }
                    }
                    .disabled(p12URL == nil || provisionURL == nil || password.isEmpty || isImporting)
                } footer: {
                    Text("The .p12 password is stored in the Keychain. The files are copied into BrewStore's Documents and never leave the device except when you sign an app with them.")
                }
            }
            .navigationTitle("Add Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingP12Picker,
                allowedContentTypes: [Self.p12Type],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    p12URL = copyToTemp(url)
                }
            }
            .fileImporter(
                isPresented: $showingProvisionPicker,
                allowedContentTypes: [Self.provisionType],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    provisionURL = copyToTemp(url)
                }
            }
        }
    }

    private static var p12Type: UTType {
        UTType(tag: "p12", tagClass: .filenameExtension, conformingTo: .data) ?? .data
    }

    private static var provisionType: UTType {
        UTType(tag: "mobileprovision", tagClass: .filenameExtension, conformingTo: .data) ?? .data
    }

    /// Copy a security-scoped picked file into a temp file we own, so
    /// the import (which copies it again into the store) does not
    /// depend on the picker's access grant.
    private func copyToTemp(_ url: URL) -> URL? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    private func importCertificate() async {
        guard let p12URL, let provisionURL else { return }
        isImporting = true
        errorMessage = nil
        do {
            _ = try await store.importCertificate(
                p12URL: p12URL,
                provisionURL: provisionURL,
                password: password,
                nickname: nickname
            )
            await MainActor.run { dismiss() }
        } catch {
            await MainActor.run {
                errorMessage = error.localizedDescription
                isImporting = false
            }
        }
    }
}

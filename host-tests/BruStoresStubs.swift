// BrewStoresStubs.swift
//
// TEST-ONLY stubs for the two types BrewStores.swift references that
// cannot compile on Linux. The REAL BrewStores.swift is compiled
// untouched; only its un-compilable dependencies are stubbed, the
// same pattern as SwiftUIStub.swift / UIKitStub.swift.
//
//   BruSignEngine — the real signing engine
//   (Signing/BruSigningEngine.swift) needs Zsign (vendored C++/Swift
//   target, iOS-only link) and never compiles on Linux.
//   BrewStores.swift only ever names
//   the type `BruSignEngine.Result`, so the stub mirrors exactly
//   that nested type (fields copied from BruSigningEngine.swift:60).
//   If the real Result gains a field, mirror it here.
//   BruCertificateStore — the real store
//   (Signing/BruCertificateStore.swift) imports Security (Keychain)
//   and never compiles on Linux. BrewStores.swift only ever reads
//   `BruCertificateStore.shared.signedApps`, so the stub used to
//   provide exactly that — but v1.1.0's parent-forwarding proof
//   must also cover the certificates child store (add/remove on
//   BOTH of its @Published arrays), so the stub now mirrors the
//   real store's full published surface: `certificates` +
//   `signedApps`, load/save, `addSignedApp` / `deleteSignedApp` /
//   `setDefault` / `deleteCertificate`, with bodies copied from
//   the real store. v1.1.5 adds the share gate verbatim:
//   `signedAppURL(for:)` / `signedAppExists(_:)` /
//   `shareURL(for:)` (see the mirror below). DEVIATIONS from the real store, all
//   Keychain-shaped (Security never compiles on Linux):
//   `importCertificate` is NOT mirrored (it needs SecPKCS12Import
//   + provisioning parsing) — the `certificates` add path is
//   therefore exercised on host via a seeded certificates.json
//   file + `setDefault` / `deleteCertificate`, which mutate the
//   same @Published array through the same publisher, so the
//   forwarding proof covers the array either way;
//   `deleteCertificate` omits the Keychain `deletePassword` call;
//   `password(for:)` is not mirrored (nothing host-compiled
//   calls it).
//   BruJITManager — the real manager (Signing/BruJITManager.swift)
//   imports StikJIT + IDevice and never compiles on Linux.
//   BrewStores.swift only ever calls
//   `BruJITManager.shared.clearEnabled(bundleID:)` from removeApp,
//   so the stub provides exactly that (no-op).
//
// NOT part of the app and must never be added to Package.swift or
// any app target.

import Foundation
import Combine

/// Mirror of the real BruSignEngine.Result (BruSigningEngine.swift).
enum BruSignEngine {
    struct Result {
        var signedIPAURL: URL
        var signedApp: BruSignedApp
        var engineUsed: String
    }

    typealias BruSignResult = Result
}

/// Mirror of the real store's published surface (see header):
/// both @Published arrays plus the file-backed load/save and the
/// add/remove/setDefault methods, bodies copied from the real
/// store (Signing/BruCertificateStore.swift) except the Keychain
/// parts noted above. v1.1.5 also mirrors `signedAppURL(for:)` /
/// `signedAppExists(_:)` / `shareURL(for:)` verbatim — the share
/// gate: `signedAppURL` builds Signed/<signedFileName> with no
/// existence check (that is the v1.1.5 suspect-(b) behaviour), and
/// `shareURL` returns nil when the file is missing.
@MainActor
final class BruCertificateStore: ObservableObject {
    static let shared = BruCertificateStore()

    @Published private(set) var certificates: [BruCertificate] = []
    @Published private(set) var signedApps: [BruSignedApp] = []

    private var certificatesURL: URL { BruPaths.rootURL.appendingPathComponent("certificates.json") }
    private var signedAppsURL: URL { BruPaths.rootURL.appendingPathComponent("signed-apps.json") }

    init() {
        let fm = FileManager.default
        try? fm.createDirectory(at: BruPaths.rootURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: BruPaths.rootURL.appendingPathComponent("Certificates", isDirectory: true), withIntermediateDirectories: true)
        try? fm.createDirectory(at: BruPaths.rootURL.appendingPathComponent("Signed", isDirectory: true), withIntermediateDirectories: true)
        load()
    }

    private func load() {
        if let data = try? Data(contentsOf: certificatesURL),
           let decoded = try? JSONDecoder().decode([BruCertificate].self, from: data) {
            certificates = decoded
        }
        if let data = try? Data(contentsOf: signedAppsURL),
           let decoded = try? JSONDecoder().decode([BruSignedApp].self, from: data) {
            signedApps = decoded
        }
    }

    private func saveCertificates() {
        guard let data = try? JSONEncoder().encode(certificates) else { return }
        try? data.write(to: certificatesURL, options: .atomic)
    }

    private func saveSignedApps() {
        guard let data = try? JSONEncoder().encode(signedApps) else { return }
        try? data.write(to: signedAppsURL, options: .atomic)
    }

    func certificate(id: String) -> BruCertificate? {
        certificates.first(where: { $0.id == id })
    }

    /// Real body, verbatim: element-wise isDefault flip on the
    /// @Published array, then save.
    func setDefault(_ cert: BruCertificate) {
        for i in certificates.indices {
            certificates[i].isDefault = (certificates[i].id == cert.id)
        }
        saveCertificates()
    }

    /// Real body minus the Keychain `deletePassword` call (see
    /// header): remove from the @Published array, drop the folder,
    /// save.
    func deleteCertificate(_ cert: BruCertificate) {
        certificates.removeAll { $0.id == cert.id }
        try? FileManager.default.removeItem(
            at: BruPaths.rootURL.appendingPathComponent("Certificates", isDirectory: true)
                .appendingPathComponent(cert.id, isDirectory: true)
        )
        saveCertificates()
    }

    /// Real body, verbatim.
    func addSignedApp(_ app: BruSignedApp) {
        signedApps.removeAll { $0.id == app.id }
        signedApps.insert(app, at: 0)
        saveSignedApps()
    }

    /// Real body, verbatim.
    func deleteSignedApp(_ app: BruSignedApp) {
        signedApps.removeAll { $0.id == app.id }
        try? FileManager.default.removeItem(
            at: BruPaths.rootURL.appendingPathComponent("Signed", isDirectory: true)
                .appendingPathComponent(app.signedFileName)
        )
        saveSignedApps()
    }

    /// Real body, verbatim (v1.1.5 mirror — the real store's
    /// signedAppURL builds Signed/<signedFileName> with NO
    /// existence check; that is exactly the suspect-(b) behaviour
    /// the v1.1.5 share test probes).
    func signedAppURL(for app: BruSignedApp) -> URL {
        BruPaths.rootURL.appendingPathComponent("Signed", isDirectory: true)
            .appendingPathComponent(app.signedFileName)
    }

    /// v1.1.5 mirror, body copied from the real store: true only
    /// when the signed file exists on disk and is a file, not a
    /// directory.
    func signedAppExists(_ app: BruSignedApp) -> Bool {
        var isDir: ObjCBool = false
        let url = signedAppURL(for: app)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    /// v1.1.5 mirror, body copied from the real store: the URL to
    /// hand to the share sheet, or nil when the signed file is
    /// missing (alert path, never a share attempt). The filename
    /// is never renamed.
    func shareURL(for app: BruSignedApp) -> URL? {
        signedAppExists(app) ? signedAppURL(for: app) : nil
    }
}

/// Mirror of the real JIT manager's host-visible surface only
/// (see header). No-op: host tests never enable JIT.
final class BruJITManager {
    static let shared = BruJITManager()
    private init() {}

    func clearEnabled(bundleID: String) {}
}

/// Mirror of the real SigningLog (Signing/SigningLog.swift), which
/// imports OSLog and never compiles on Linux. BrewStores.swift
/// logs save/load failures through it (v1.0.9). The stub records
/// lines in memory so host tests can assert a failure was logged;
/// it never touches OSLog or NotificationCenter.
final class SigningLog {
    static let shared = SigningLog()
    private init() {}

    private var lines: [String] = []

    func info(_ message: String) {
        lines.append(message)
        if lines.count > 500 { lines.removeFirst(lines.count - 500) }
    }

    func snapshot() -> [String] { lines }

    func clear() { lines.removeAll() }
}

// MARK: - Linux-only Foundation shim

extension URL {
    /// `URL.startAccessingSecurityScopedResource()` /
    /// `stopAccessingSecurityScopedResource()` do not exist in
    /// swift-corelibs-foundation (Apple-platform APIs).
    /// BrewStores.swift's `handleOpenURL` calls them, so the stub
    /// provides them for host-test compilation only. The v1.1.0
    /// test DOES call `handleOpenURL` (file-import flow); the stub
    /// returns false (no scope to hold on Linux) and the staged
    /// copy proceeds as an ordinary file copy.
    func startAccessingSecurityScopedResource() -> Bool { false }
    func stopAccessingSecurityScopedResource() {}
}

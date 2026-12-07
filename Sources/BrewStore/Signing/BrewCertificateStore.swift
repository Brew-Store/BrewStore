// BruCertificateStore.swift
//
// BrewStore — certificate + signed-app store. Written for BrewStore
// v1.0.0 (not a copy).
//
// Replaces Feather's Storage+Certificate / Storage+Signed (Core Data)
// with JSON + Keychain, per the task decision. Same data, lighter store:
//   - Documents/BrewStore/certificates.json — [BruCertificate]
//   - Documents/BrewStore/signed-apps.json — [BruSignedApp]
//   - Documents/BrewStore/Certificates/<uuid>/cert.p12 +
//     profile.mobileprovision — the imported files
//   - Keychain (service com.speakthepeak.brewstore.signing,
//     account = certificate id) — the .p12 password only
//   - Documents/BrewStore/Signed/<file>.ipa — signed outputs
//
// No account-based signing anywhere: only .p12 + .mobileprovision.

import Foundation
import Security

@MainActor
final class BruCertificateStore: ObservableObject {
    @Published private(set) var certificates: [BruCertificate] = []
    @Published private(set) var signedApps: [BruSignedApp] = []

    static let shared = BruCertificateStore()

    /// Pure path computations — nonisolated so the background signing
    /// engine can resolve output paths off the main actor.
    /// BruPaths (BruModels.swift) is the single source of truth for
    /// the Documents/BrewStore/ root; there is no AppState dependency.
    nonisolated static var baseURL: URL {
        BruPaths.rootURL
    }
    nonisolated static var certificatesDir: URL {
        baseURL.appendingPathComponent("Certificates", isDirectory: true)
    }
    nonisolated static var signedDir: URL {
        baseURL.appendingPathComponent("Signed", isDirectory: true)
    }

    private var certificatesURL: URL { Self.baseURL.appendingPathComponent("certificates.json") }
    private var signedAppsURL: URL { Self.baseURL.appendingPathComponent("signed-apps.json") }

    private static let keychainService = "com.speakthepeak.brewstore.signing"

    init() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.baseURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: Self.certificatesDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: Self.signedDir, withIntermediateDirectories: true)
        load()
    }

    // MARK: - Load / save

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

    var defaultCertificate: BruCertificate? {
        certificates.first(where: { $0.isDefault && !$0.isExpired })
            ?? certificates.first(where: { !$0.isExpired })
    }

    func certificate(id: String) -> BruCertificate? {
        certificates.first(where: { $0.id == id })
    }

    func p12URL(for cert: BruCertificate) -> URL {
        Self.certificatesDir
            .appendingPathComponent(cert.id, isDirectory: true)
            .appendingPathComponent(cert.p12FileName)
    }

    func provisionURL(for cert: BruCertificate) -> URL {
        Self.certificatesDir
            .appendingPathComponent(cert.id, isDirectory: true)
            .appendingPathComponent(cert.provisionFileName)
    }

    // MARK: - Keychain (.p12 password only)

    private static func keychainAccount(for id: String) -> String { id }

    func password(for cert: BruCertificate) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount(for: cert.id),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func savePassword(_ password: String, for id: String) {
        let data = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount(for: id),
        ]
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
            SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        } else {
            var add = query
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private func deletePassword(for id: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount(for: id),
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Import

    enum ImportError: LocalizedError {
        case unreadableProfile(String)
        case unreadableP12(String)
        case badP12Password
        case expiredProfile

        var errorDescription: String? {
            switch self {
            case .unreadableProfile(let m): return "Could not read the provisioning profile: \(m)"
            case .unreadableP12(let m): return "Could not read the .p12 file: \(m)"
            case .badP12Password: return "Could not open the .p12 with that password — check the password and try again."
            case .expiredProfile: return "That provisioning profile is expired — get a fresh one before importing."
            }
        }
    }

    /// Import a .p12 + .mobileprovision pair. Validates the profile
    /// (CertificateReader, copied from Feather) and the .p12 password
    /// (SecPKCS12Import) before anything is stored.
    func importCertificate(p12URL: URL, provisionURL: URL, password: String, nickname: String) throws -> BruCertificate {
        let id = UUID().uuidString
        let dir = Self.certificatesDir.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            // Validate the profile first, from the source file.
            guard let decoded = CertificateReader(provisionURL).decoded else {
                throw ImportError.unreadableProfile("not a valid .mobileprovision file")
            }
            if decoded.ExpirationDate < Date() { throw ImportError.expiredProfile }
            guard let p12Data = try? Data(contentsOf: p12URL) else {
                throw ImportError.unreadableP12("could not read the file")
            }
            guard BruCertificateStore.validateP12(data: p12Data, password: password) else {
                throw ImportError.badP12Password
            }
            let profile: FPProvisioningProfile
            do {
                profile = try FPProvisioningParser.parse(data: Data(contentsOf: provisionURL))
            } catch {
                throw ImportError.unreadableProfile(error.localizedDescription)
            }
            try fm.copyItem(at: p12URL, to: dir.appendingPathComponent("cert.p12"))
            try fm.copyItem(at: provisionURL, to: dir.appendingPathComponent("profile.mobileprovision"))
            let cert = BruCertificate(
                id: id,
                nickname: nickname,
                profileName: decoded.Name,
                teamName: decoded.TeamName,
                teamIdentifier: decoded.TeamIdentifier.first ?? profile.teamIdentifier,
                bundlePattern: profile.bundlePattern,
                expirationDate: decoded.ExpirationDate,
                isDefault: certificates.isEmpty,
                p12FileName: "cert.p12",
                provisionFileName: "profile.mobileprovision"
            )
            _ = profile
            certificates.append(cert)
            savePassword(password, for: id)
            saveCertificates()
            return cert
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }

    /// SecPKCS12Import check: does this password open the .p12?
    static func validateP12(data: Data, password: String) -> Bool {
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        return status == errSecSuccess
    }

    // MARK: - Manage

    func setDefault(_ cert: BruCertificate) {
        for i in certificates.indices {
            certificates[i].isDefault = (certificates[i].id == cert.id)
        }
        saveCertificates()
    }

    func deleteCertificate(_ cert: BruCertificate) {
        certificates.removeAll { $0.id == cert.id }
        deletePassword(for: cert.id)
        try? FileManager.default.removeItem(
            at: Self.certificatesDir.appendingPathComponent(cert.id, isDirectory: true)
        )
        saveCertificates()
    }

    // MARK: - Signed apps

    func addSignedApp(_ app: BruSignedApp) {
        signedApps.removeAll { $0.id == app.id }
        signedApps.insert(app, at: 0)
        saveSignedApps()
    }

    func deleteSignedApp(_ app: BruSignedApp) {
        signedApps.removeAll { $0.id == app.id }
        try? FileManager.default.removeItem(
            at: Self.signedDir.appendingPathComponent(app.signedFileName)
        )
        saveSignedApps()
    }

    func signedAppURL(for app: BruSignedApp) -> URL {
        Self.signedDir.appendingPathComponent(app.signedFileName)
    }

    /// v1.1.5: does the signed file for this record still exist on
    /// disk? A record whose file is gone (deleted outside the app,
    /// reinstall, stale record) must never reach a share sheet —
    /// `signedAppURL(for:)` builds the path blindly, so callers
    /// that hand the file to another app must gate on this first.
    /// A directory at that path does not count as the file.
    func signedAppExists(_ app: BruSignedApp) -> Bool {
        var isDir: ObjCBool = false
        let url = signedAppURL(for: app)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    /// v1.1.5: share-prep helper — the URL to hand to the share
    /// sheet, or nil when the signed file is missing (alert path,
    /// never a share attempt). The filename is never renamed: the
    /// exact Signed/<signedFileName> URL, .ipa and .tipa alike.
    func shareURL(for app: BruSignedApp) -> URL? {
        signedAppExists(app) ? signedAppURL(for: app) : nil
    }
}

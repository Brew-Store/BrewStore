// BruPatreonAuth.swift
//
// BrewStore v1.3.1 — Patreon login state + OAuth flow + pledge
// verification against Patreon's API. Apple-only: Combine,
// AuthenticationServices and Security never compile on the Linux
// host, so this file is NOT in any host-test compile block.
// The pure logic (URL builders, JSON decode, pledge matching)
// lives in BruPatreon.swift and IS host-tested.
//
// SECURITY — read this before touching this file:
// - The OAuth client ID + client secret are entered by the user
//   in Settings → Patreon and live in the Keychain ONLY. The app
//   ships NO Patreon secret anywhere: not in the repo, not in
//   the binary, not in a log line, not in a host-test fixture.
// - The access + refresh tokens live in the Keychain ONLY and
//   in memory for the current session. They are never written
//   to UserDefaults, a file, or a log. Log out wipes them.
// - The client secret travels in exactly ONE place: the POST
//   body of the token exchange, over HTTPS (see
//   BruPatreon.tokenRequest). It never appears in a URL.
// - A Patreon pledge is verified by Patreon's own API. The
//   download URL is still public in the source, so this
//   verifies the payment; it is not DRM.

import Foundation
import Combine
import AuthenticationServices
import Security

/// Patreon login state, owned by the app as a shared singleton
/// (same pattern as BruCertificateStore.shared /
/// BruDownloader.shared). SettingsView and BruPaymentSheet
/// observe it; BrewStoreState only routes the
/// `brewstore://patreon-auth` callback into it.
@MainActor
final class BruPatreonAuth: NSObject, ObservableObject {

    static let shared = BruPatreonAuth()

    /// OAuth credentials, entered in Settings → Patreon.
    /// Backed by the Keychain (loaded in init, saved on
    /// every change); never UserDefaults, never a file.
    @Published var clientID: String = "" {
        didSet { saveKeychain(clientID, account: Self.clientIDAccount) }
    }
    @Published var clientSecret: String = "" {
        didSet { saveKeychain(clientSecret, account: Self.clientSecretAccount) }
    }

    /// True once both OAuth credentials are entered. Login is
    /// impossible without them — the button stays disabled
    /// with a plain explanation instead of failing obscurely.
    var hasCredentials: Bool { !clientID.isEmpty && !clientSecret.isEmpty }

    /// Logged-in user, from the last identity fetch.
    @Published private(set) var isLoggedIn = false
    @Published private(set) var displayName = ""
    @Published private(set) var isBusy = false
    /// Plain-words status for the Settings section (login
    /// result, errors, logout). Never contains a token, a
    /// secret, or a code.
    @Published var statusMessage: String?

    /// True when the last pledge check failed on the network
    /// (not "no pledge" — the API couldn't be reached). The
    /// payment sheet shows "try again" for this instead of
    /// "no pledge". Reset on every check.
    @Published private(set) var lastPledgeCheckFailed = false

    /// The identity from the last fetch, kept in memory for
    /// the session only. Log out clears it.
    private(set) var cachedIdentity: BruPatreonIdentity?

    /// Verified pledges this session, by bundle ID. The
    /// payment sheet ALWAYS re-checks against the API when it
    /// opens (see verifyPledge) — this cache only records what
    /// the last check found, so other UI can read it without
    /// another fetch. Log out clears it.
    private(set) var verifiedMemberships: [String: BruPatreonMembership] = [:]

    /// The OAuth `state` of the login currently in flight.
    /// The callback is only consumed when its state matches
    /// this — and this is cleared BEFORE the code exchange, so
    /// a duplicate delivery (ASWebAuthenticationSession AND
    /// onOpenURL both firing) can never exchange one code twice.
    private var pendingState: String?

    private var accessToken: String?
    private var refreshToken: String?
    private var authSession: ASWebAuthenticationSession?

    override private init() {
        clientID = Self.readKeychain(account: Self.clientIDAccount) ?? ""
        clientSecret = Self.readKeychain(account: Self.clientSecretAccount) ?? ""
        accessToken = Self.readKeychain(account: Self.accessTokenAccount)
        refreshToken = Self.readKeychain(account: Self.refreshTokenAccount)
        super.init()
        if let accessToken, !accessToken.isEmpty {
            isLoggedIn = true
            Task { await refreshIdentitySilently() }
        }
    }

    // MARK: - Login

    /// Start the Patreon login in the system browser sheet.
    /// The user signs in to Patreon (their Safari session is
    /// shared, so they are usually already signed in) and
    /// Patreon redirects back to brewstore://patreon-auth.
    func beginLogin() {
        guard hasCredentials else {
            statusMessage = "Enter your Patreon Client ID and Client Secret first — create an OAuth app at patreon.com/portal/registration/register-clients."
            return
        }
        guard !isBusy else { return }
        let state = UUID().uuidString
        pendingState = state
        guard let url = BruPatreon.authorizeURL(clientID: clientID, state: state) else {
            pendingState = nil
            statusMessage = "Could not start the Patreon login — check the Client ID."
            return
        }
        isBusy = true
        statusMessage = nil
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "brewstore") { [weak self] callbackURL, error in
            Task { @MainActor in
                guard let self else { return }
                self.isBusy = false
                self.authSession = nil
                if let error {
                    if (error as NSError).code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                        self.statusMessage = "Patreon login was cancelled."
                    } else {
                        self.statusMessage = "Patreon login failed: \(error.localizedDescription)"
                    }
                    self.pendingState = nil
                    return
                }
                guard let callbackURL else {
                    self.statusMessage = "Patreon login failed — no answer came back."
                    self.pendingState = nil
                    return
                }
                await self.completeLogin(url: callbackURL)
            }
        }
        session.presentationContextProvider = self
        authSession = session
        if !session.start() {
            isBusy = false
            pendingState = nil
            authSession = nil
            statusMessage = "Could not open the Patreon login — try again."
        }
    }

    /// Consume a `brewstore://patreon-auth` callback — from the
    /// ASWebAuthenticationSession completion OR from the app's
    /// onOpenURL (both can fire; the state guard + clearing
    /// make a duplicate delivery a no-op). Returns true when
    /// the URL was a login callback for the in-flight login.
    func handleCallback(url: URL) -> Bool {
        guard let state = pendingState,
              let code = bruParsePatreonAuthCallback(url: url, expectedState: state) else {
            return false
        }
        Task { await completeLogin(code: code) }
        return true
    }

    private func completeLogin(url: URL) async {
        // No pending login: this callback was already consumed
        // (e.g. via onOpenURL) — stay silent, do not overwrite
        // the login result with a mismatch error.
        guard let state = pendingState else { return }
        guard let code = bruParsePatreonAuthCallback(url: url, expectedState: state) else {
            statusMessage = "Patreon login failed — the answer didn't match this login attempt."
            pendingState = nil
            return
        }
        await completeLogin(code: code)
    }

    private func completeLogin(code: String) async {
        // Clear the pending state FIRST: a second delivery of
        // the same callback now finds nothing to consume.
        pendingState = nil
        isBusy = true
        defer { isBusy = false }
        guard let request = BruPatreon.tokenRequest(clientID: clientID,
                                                    clientSecret: clientSecret, code: code) else {
            statusMessage = "Patreon login failed — check the Client ID and Client Secret."
            return
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status),
                  let tokens = bruParsePatreonTokenResponse(data: data) else {
                statusMessage = "Patreon login failed — Patreon didn't accept the login. Check the Client ID and Client Secret."
                return
            }
            saveTokens(access: tokens.accessToken, refresh: tokens.refreshToken)
            await refreshIdentity()
            if isLoggedIn {
                statusMessage = displayName.isEmpty
                    ? "Logged in with Patreon."
                    : "Logged in with Patreon as \(displayName)."
            } else {
                statusMessage = "Patreon login failed — couldn't read your Patreon account."
            }
        } catch {
            statusMessage = "Patreon login failed — check your connection and try again."
        }
    }

    /// Log out: tokens + identity + verified pledges are wiped
    /// (Keychain items deleted, memory cleared). The OAuth
    /// credentials stay — logging back in needs no retyping.
    func logOut() {
        saveTokens(access: nil, refresh: nil)
        cachedIdentity = nil
        verifiedMemberships = [:]
        displayName = ""
        isLoggedIn = false
        statusMessage = "Logged out of Patreon."
    }

    // MARK: - Identity + pledge check

    /// Fetch the logged-in user's identity (fresh from the
    /// API, not the cache). A 401 refreshes the access token
    /// once and retries. Returns false when there is no usable
    /// identity afterwards.
    @discardableResult
    func refreshIdentity() async -> Bool {
        guard let accessToken, !accessToken.isEmpty else {
            isLoggedIn = false
            return false
        }
        guard let url = BruPatreon.identityURL() else { return false }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, await refreshAccessToken() {
                return await refreshIdentity()
            }
            guard (200..<300).contains(status),
                  let identity = bruParsePatreonIdentity(data: data) else {
                return false
            }
            cachedIdentity = identity
            displayName = identity.fullName
            isLoggedIn = true
            return true
        } catch {
            return false
        }
    }

    private func refreshIdentitySilently() async {
        _ = await refreshIdentity()
    }

    /// The payment sheet's check, run fresh against the API
    /// every time it opens (never trusted from the cache):
    /// - not logged in → .needsLogin
    /// - logged in, no qualifying pledge → .needsPledge
    /// - qualifying pledge → .verified, and the membership is
    ///   recorded in this session's verifiedMemberships.
    /// A network failure is reported as .needsPledge with the
    /// error kept in statusMessage — the sheet shows "try
    /// again" rather than unlocking on a failed check.
    func verifyPledge(for app: BruApp) async -> BruPatreonGate {
        lastPledgeCheckFailed = false
        guard isLoggedIn else { return .needsLogin }
        let ok = await refreshIdentity()
        guard ok, let identity = cachedIdentity else {
            lastPledgeCheckFailed = true
            statusMessage = "Couldn't reach Patreon — check your connection and try again."
            return .needsPledge
        }
        if let membership = bruPatreonQualifyingMembership(for: app, in: identity) {
            verifiedMemberships[app.bundleID] = membership
            return .verified(membership)
        }
        verifiedMemberships.removeValue(forKey: app.bundleID)
        return .needsPledge
    }

    // MARK: - Tokens

    private func saveTokens(access: String?, refresh: String?) {
        accessToken = access
        refreshToken = refresh
        saveKeychain(access, account: Self.accessTokenAccount)
        saveKeychain(refresh, account: Self.refreshTokenAccount)
        if access == nil { isLoggedIn = false }
    }

    /// In-flight token refresh, shared by concurrent callers
    /// (see BruPatreonRefreshCoalescer): two simultaneous 401s
    /// must not each spend the refresh token.
    private let refreshCoalescer = BruPatreonRefreshCoalescer()

    private func refreshAccessToken() async -> Bool {
        await refreshCoalescer.refresh { [weak self] in
            guard let self else { return false }
            return await self.performRefreshAccessToken()
        }
    }

    /// The actual refresh request (one network call). Split out
    /// of refreshAccessToken so the coalescer owns the "who runs
    /// it" decision and this owns the request.
    private func performRefreshAccessToken() async -> Bool {
        guard let refreshToken, !refreshToken.isEmpty,
              let request = BruPatreon.refreshTokenRequest(clientID: clientID,
                                                           clientSecret: clientSecret,
                                                           refreshToken: refreshToken) else {
            return false
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status),
                  let tokens = bruParsePatreonTokenResponse(data: data) else {
                return false
            }
            saveTokens(access: tokens.accessToken, refresh: tokens.refreshToken ?? refreshToken)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Keychain

    private static let keychainService = "com.speakthepeak.brewstore.patreon"
    private static let clientIDAccount = "patreon-client-id"
    private static let clientSecretAccount = "patreon-client-secret"
    private static let accessTokenAccount = "patreon-access-token"
    private static let refreshTokenAccount = "patreon-refresh-token"

    private static func readKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        let text = String(data: data, encoding: .utf8)
        return (text?.isEmpty == false) ? text : nil
    }

    private func saveKeychain(_ value: String?, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account,
        ]
        guard let value, !value.isEmpty else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
            SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        } else {
            var add = query
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

// MARK: - ASWebAuthenticationSession anchor

extension BruPatreonAuth: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // The key window is the sheet's anchor (same pattern as
        // the pairing export's share sheet anchor).
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }
}

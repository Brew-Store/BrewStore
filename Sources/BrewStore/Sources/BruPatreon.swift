// BruPatreon.swift
//
// BrewStore v1.3.1 — Patreon login + pledge verification, pure logic.
// Foundation only: no SwiftUI / Combine / WebKit / UIKit / Security /
// AuthenticationServices, so this file compiles under plain swiftc
// on Linux and is exercised directly by
// host-tests/BruPatreonHostTest.swift. Same pattern as
// BrewPayment.swift.
//
// What this file does NOT do (by design):
// - It holds no credentials and no tokens. The OAuth client ID +
//   client secret are entered by the user in Settings and live in
//   the Keychain only (BruPatreonAuth.swift); the access + refresh
//   tokens live in the Keychain only. No secret ships in the repo,
//   the binary, a log line, or a host-test fixture.
// - It performs no network calls. The auth store
//   (BruPatreonAuth.swift, Apple-only) does the ASWebAuth
//   session, the code exchange and the identity fetch; this file
//   only builds the URLs/requests and decodes/matches the answers.
//
// Honesty (do not weaken): a Patreon pledge is verified by
// Patreon's own API — the logged-in user's memberships, checked
// against the app's creator URL, monthly price and tier list.
// That verifies the payment; it is not DRM — the IPA
// downloadURL is still public in the source JSON.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Endpoints + constants

enum BruPatreon {
    /// The redirect URI the app registers with its Patreon OAuth
    /// app. Patreon requires an exact match at registration, so
    /// this string is shown verbatim in Settings → Patreon.
    /// This MUST be an https URL: Patreon refused the
    /// custom-scheme redirect `brewstore://patreon-auth` at
    /// registration on 2026-12-07 ("Redirect URI
    /// brewstore://patreon-auth is not supported by client").
    /// The page at this URL is a dumb bounce — it receives
    /// ?code= from Patreon and hands it straight back to
    /// `brewstore://patreon-auth`, which the app still parses
    /// (see bruParsePatreonAuthCallback); no code, token or
    /// secret is ever stored there. The page lives at
    /// patreon-callback.html in the source tree and is hosted
    /// on the BrewStore Pages site.
    static let redirectURI = "https://brew-store.github.io/patreon-callback.html"

    /// Scopes the login asks for: who the user is, their email,
    /// and their memberships (the only way to verify a pledge).
    /// Nothing is ever posted to Patreon on the user's behalf.
    static let scopes = "identity identity[email] campaigns identity.memberships"

    static let authorizeURLString = "https://www.patreon.com/oauth2/authorize"
    static let tokenURLString = "https://www.patreon.com/api/oauth2/token"
    static let identityURLString = "https://www.patreon.com/api/oauth2/v2/identity"

    /// The identity fetch: the user, their memberships, each
    /// membership's campaign and entitled tiers. `fields[tier]`
    /// is title so a source's tier NAMES can be matched (the
    /// API hands back tier IDs; the source lists names).
    static func identityURL() -> URL? {
        var components = URLComponents(string: identityURLString)
        components?.queryItems = [
            URLQueryItem(name: "include", value: "memberships.campaign,memberships.currently_entitled_tiers"),
            URLQueryItem(name: "fields[user]", value: "full_name,email"),
            URLQueryItem(name: "fields[member]", value: "patron_status,currently_entitled_amount_cents"),
            URLQueryItem(name: "fields[campaign]", value: "url"),
            URLQueryItem(name: "fields[tier]", value: "title"),
        ]
        return components?.url
    }

    /// The Patreon login page. The client secret is NEVER in
    /// this URL — the authorize step needs only the public
    /// client ID; the secret is used once, server-side style,
    /// in the code exchange (see tokenRequest).
    static func authorizeURL(clientID: String, state: String) -> URL? {
        guard !clientID.isEmpty, !state.isEmpty,
              var components = URLComponents(string: authorizeURLString) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "state", value: state),
        ]
        return components.url
    }

    /// POST the authorization code for tokens. Form-encoded,
    /// like every OAuth token exchange. The secret travels in
    /// the POST body over HTTPS only — never in a URL, a log,
    /// or storage outside the Keychain.
    static func tokenRequest(clientID: String, clientSecret: String, code: String) -> URLRequest? {
        formRequest(grant: "authorization_code",
                    clientID: clientID, clientSecret: clientSecret,
                    extra: [URLQueryItem(name: "code", value: code),
                            URLQueryItem(name: "redirect_uri", value: redirectURI)])
    }

    /// POST the refresh token for a fresh access token.
    static func refreshTokenRequest(clientID: String, clientSecret: String,
                                    refreshToken: String) -> URLRequest? {
        formRequest(grant: "refresh_token",
                    clientID: clientID, clientSecret: clientSecret,
                    extra: [URLQueryItem(name: "refresh_token", value: refreshToken)])
    }

    private static func formRequest(grant: String, clientID: String, clientSecret: String,
                                    extra: [URLQueryItem]) -> URLRequest? {
        guard !clientID.isEmpty, !clientSecret.isEmpty,
              let url = URL(string: tokenURLString) else { return nil }
        var items = [
            URLQueryItem(name: "grant_type", value: grant),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "client_secret", value: clientSecret),
        ]
        items.append(contentsOf: extra)
        var components = URLComponents()
        components.queryItems = items
        guard let body = components.percentEncodedQuery else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        return request
    }
}

// MARK: - Token response

/// What the token endpoint returns. Only the tokens are kept,
/// and only in the Keychain (BruPatreonAuth) — never here.
struct BruPatreonTokenResponse: Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresIn: Int?
}

/// Tolerant decode: a missing/empty access_token (or unparseable
/// JSON) is not a token — returns nil, never a crash.
func bruParsePatreonTokenResponse(data: Data) -> BruPatreonTokenResponse? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let access = json["access_token"] as? String, !access.isEmpty else {
        return nil
    }
    let refresh = json["refresh_token"] as? String
    var expires: Int?
    if let number = json["expires_in"] as? NSNumber {
        expires = number.intValue
    } else if let text = json["expires_in"] as? String {
        expires = Int(text)
    }
    return BruPatreonTokenResponse(accessToken: access,
                                   refreshToken: (refresh?.isEmpty == false) ? refresh : nil,
                                   expiresIn: expires)
}

// MARK: - Identity (JSON:API shape)

/// One entitled tier on a membership: the API hands back IDs,
/// the source lists names — both are kept so either matches.
struct BruPatreonTier: Equatable {
    var id: String
    var title: String
}

/// One membership from the logged-in user's identity.
struct BruPatreonMembership: Equatable {
    var id: String
    var campaignID: String
    var campaignURL: URL?
    var patronStatus: String
    var entitledAmountCents: Int
    var entitledTiers: [BruPatreonTier]
}

/// The logged-in user + their memberships. Memberships with no
/// campaign link are kept (their campaignURL is nil) — they
/// simply never match an app.
struct BruPatreonIdentity: Equatable {
    var userID: String
    var fullName: String
    var email: String
    var memberships: [BruPatreonMembership]
}

/// Tolerant decode of Patreon's JSON:API identity document.
/// Unknown shapes degrade to empty memberships, never a throw.
/// A document with no usable user id is not an identity.
func bruParsePatreonIdentity(data: Data) -> BruPatreonIdentity? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let dataObject = json["data"] as? [String: Any],
          let userID = dataObject["id"] as? String, !userID.isEmpty else {
        return nil
    }
    let attributes = dataObject["attributes"] as? [String: Any] ?? [:]
    let fullName = attributes["full_name"] as? String ?? ""
    let email = attributes["email"] as? String ?? ""

    // Included resources, keyed by "type:id".
    var campaigns: [String: URL?] = [:]
    var tiers: [String: String] = [:]
    var members: [[String: Any]] = []
    if let included = json["included"] as? [[String: Any]] {
        for item in included {
            guard let type = item["type"] as? String,
                  let id = item["id"] as? String else { continue }
            let itemAttributes = item["attributes"] as? [String: Any] ?? [:]
            switch type {
            case "campaign":
                if let urlString = itemAttributes["url"] as? String {
                    campaigns[id] = URL(string: urlString)
                } else {
                    campaigns[id] = nil
                }
            case "tier":
                tiers[id] = itemAttributes["title"] as? String ?? ""
            case "member":
                members.append(item)
            default:
                break
            }
        }
    }

    var memberships: [BruPatreonMembership] = []
    for member in members {
        guard let memberID = member["id"] as? String else { continue }
        let memberAttributes = member["attributes"] as? [String: Any] ?? [:]
        let status = memberAttributes["patron_status"] as? String ?? ""
        var amountCents = 0
        if let number = memberAttributes["currently_entitled_amount_cents"] as? NSNumber {
            amountCents = number.intValue
        } else if let text = memberAttributes["currently_entitled_amount_cents"] as? String {
            amountCents = Int(text) ?? 0
        }
        let relationships = member["relationships"] as? [String: Any] ?? [:]
        var campaignID = ""
        if let campaign = relationships["campaign"] as? [String: Any],
           let campaignData = campaign["data"] as? [String: Any],
           let id = campaignData["id"] as? String {
            campaignID = id
        }
        var entitledTiers: [BruPatreonTier] = []
        if let tierRel = relationships["currently_entitled_tiers"] as? [String: Any],
           let tierData = tierRel["data"] as? [[String: Any]] {
            for tier in tierData {
                guard let tierID = tier["id"] as? String else { continue }
                entitledTiers.append(BruPatreonTier(id: tierID, title: tiers[tierID] ?? ""))
            }
        }
        memberships.append(BruPatreonMembership(
            id: memberID,
            campaignID: campaignID,
            campaignURL: campaigns[campaignID] ?? nil,
            patronStatus: status,
            entitledAmountCents: amountCents,
            entitledTiers: entitledTiers))
    }
    return BruPatreonIdentity(userID: userID, fullName: fullName, email: email,
                              memberships: memberships)
}

// MARK: - Pledge qualification

/// Campaign-URL match: host + path only, scheme ignored,
/// host case-insensitive, trailing slash ignored. The app's
/// `patreonURL` ("https://www.patreon.com/creator") and the
/// campaign's `url` are the same creator page in either
/// spelling. Either side missing → no match.
func bruPatreonCampaignURLMatches(_ campaignURL: URL?, _ patreonURL: URL?) -> Bool {
    guard let campaignURL, let patreonURL,
          let campaignHost = campaignURL.host?.lowercased(), !campaignHost.isEmpty,
          let patreonHost = patreonURL.host?.lowercased(), !patreonHost.isEmpty,
          campaignHost == patreonHost else {
        return false
    }
    let campaignPath = campaignURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    let patreonPath = patreonURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    return !campaignPath.isEmpty && campaignPath == patreonPath
}

/// The membership that unlocks this Patreon app, or nil.
/// ALL of these must hold:
/// - patron_status is exactly "active_patron" (a former,
///   declined or pending pledge is not a pledge);
/// - the membership's campaign is the app's creator
///   (campaign URL match above) — a pledge to any other
///   creator never counts;
/// - the entitled amount is at least the app's monthly price
///   (price * 100 cents; no price set counts as $0, so any
///   active pledge qualifies on amount);
/// - when the app lists tiers, the user is entitled to at
///   least one of them — matched by tier ID or tier title
///   (case-insensitive), since sources list names and the API
///   hands back IDs.
func bruPatreonQualifyingMembership(for app: BruApp, in identity: BruPatreonIdentity) -> BruPatreonMembership? {
    guard let patreonURL = app.patreonURL else { return nil }
    let requiredCents = Int((app.price ?? 0) * 100)
    let wantedTiers = app.patreonTiers.map { $0.lowercased() }
    for membership in identity.memberships {
        guard membership.patronStatus == "active_patron" else { continue }
        guard bruPatreonCampaignURLMatches(membership.campaignURL, patreonURL) else { continue }
        guard membership.entitledAmountCents >= requiredCents else { continue }
        if !wantedTiers.isEmpty {
            let held = membership.entitledTiers.flatMap { [$0.id.lowercased(), $0.title.lowercased()] }
            guard wantedTiers.contains(where: { held.contains($0) }) else { continue }
        }
        return membership
    }
    return nil
}

// MARK: - OAuth callback

/// Parse a `brewstore://patreon-auth?code=...&state=...`
/// callback. Returns the code when the scheme is brewstore,
/// the host is patreon-auth, the code is non-empty, and the
/// state matches `expectedState` (when one is given — the
/// auth store always passes its pending state, so a mismatch
/// means the callback belongs to another login attempt and
/// must not be consumed). Anything else yields nil.
func bruParsePatreonAuthCallback(url: URL, expectedState: String?) -> String? {
    guard url.scheme?.lowercased() == "brewstore",
          url.host?.lowercased() == "patreon-auth",
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let items = components.queryItems else {
        return nil
    }
    let code = items.first(where: { $0.name == "code" })?.value
    guard let code, !code.isEmpty else { return nil }
    if let expectedState {
        let state = items.first(where: { $0.name == "state" })?.value
        guard state == expectedState else { return nil }
    }
    return code
}

// MARK: - Token-refresh coalescing

/// Coalesces concurrent token refreshes into one network call.
/// Patreon rotates refresh tokens on use, so two simultaneous
/// refreshes race: the second presents an already-consumed
/// refresh token, fails with invalid_grant, and the caller
/// surfaces a bogus "couldn't reach Patreon" error — while a
/// retry (now holding the fresh token) succeeds. That is the
/// "first attempt fails, try again fixes it" shape (v1.3.1
/// build 28). While a refresh is in flight, additional callers
/// await its result instead of starting their own. After it
/// completes the coalescer resets, so a later refresh (e.g.
/// after the new token also expires) runs fresh.
/// Pure Swift, no network of its own — the performer does the
/// request — so host tests drive it directly with a counting
/// performer.
///
/// This MUST be an actor, not a class: as a plain class, two
/// callers on different pool threads could both read
/// `inFlight == nil` before either wrote it, and the race the
/// coalescer exists to prevent happened anyway (caught by the
/// §11 host test: the failing-refresh pair ran the performer
/// twice). Actor isolation makes the check-and-set atomic —
/// the first caller stores the task before its first await,
/// so every later caller sees it.
actor BruPatreonRefreshCoalescer {
    private var inFlight: Task<Bool, Never>?

    /// Run `perform` unless a refresh is already running, in
    /// which case await that one and return its result.
    func refresh(_ perform: @escaping @Sendable () async -> Bool) async -> Bool {
        if let inFlight { return await inFlight.value }
        let task = Task { await perform() }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }
}

// MARK: - Payment-sheet gating (pure decision)

/// What the payment sheet does for a Patreon app. The sheet
/// itself adds the checking / network-error states around this;
/// the decision itself is pure so host tests can pin it:
/// - not logged in → the sheet offers login, never a download;
/// - logged in, no qualifying membership → the sheet says so,
///   never a download;
/// - logged in with a qualifying membership → the download
///   unlocks as Patreon-verified.
/// There is NO trust state for Patreon apps (v1.3.1: login is
/// mandatory — the "I paid — download" path is gone for them).
enum BruPatreonGate: Equatable {
    case needsLogin
    case needsPledge
    case verified(BruPatreonMembership)
}

func bruPatreonGate(isLoggedIn: Bool, membership: BruPatreonMembership?) -> BruPatreonGate {
    if !isLoggedIn { return .needsLogin }
    if let membership { return .verified(membership) }
    return .needsPledge
}

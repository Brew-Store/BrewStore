// BruPatreonHostTest.swift
//
// BrewStore v1.3.1 host test — Patreon login + mandatory pledge
// verification for Patreon payments: authorize/token URL + request
// building, token-response parsing, identity (JSON:API) decode,
// campaign-URL matching, pledge qualification (status, amount,
// tiers, creator), OAuth callback parsing, parser `tiers`
// round-trip, the payment-sheet gating decision, and source proof
// for the Settings section, the sheet's Patreon branch (no trust
// fallback), and the no-shipped-secret rule. v1.3.1 build 28
// adds §11 (refresh coalescing) and §12 (sheet trigger +
// 401-retry source proof) for the "first purchase attempt fails,
// Try again fixes it" bug (Devon, 2026-12-07 16:32 CST): the
// check ran on a .task whose view disappeared the moment the
// check started (SwiftUI cancels it mid-flight), and concurrent
// 401s could both spend the rotating refresh token.
//
// Run: swiftc BruModelsHostStub.swift
//        ../Sources/BrewStore/Sources/BrewPayment.swift
//        ../Sources/BrewStore/Sources/BrewSourceParser.swift
//        ../Sources/BrewStore/Sources/BruPatreon.swift
//        BruPatreonHostTest.swift -o /tmp/bru-patreon-test
//        && /tmp/bru-patreon-test
// (from ~/workspace/brewstore/host-tests/, with the toolchain
// swiftc.) Foundation only; no UIKit / SwiftUI.
//
// WHAT THIS TEST CAN AND CANNOT PROVE ON THE LINUX HOST:
// The ASWebAuthenticationSession login, the Keychain storage, the
// live Patreon API calls and the SwiftUI sheet are Apple-only and
// cannot run here — they are source proof (§9) plus the v1.3.1
// on-device steps. Everything pure (URLs, parsing, matching,
// gating) runs for real below.

import Foundation

var passed = 0
var failed = 0
var total = 0

func check(_ label: String, _ condition: @autoclosure () -> Bool) {
    total += 1
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(label)")
    }
}

func data(_ json: String) -> Data { Data(json.utf8) }

func patreonApp(price: Double? = 5.0, patreonURL: String = "https://www.patreon.com/creatorone",
                tiers: [String] = []) -> BruApp {
    BruApp(name: "Patreon App", bundleID: "com.test.patreonapp", price: price,
           currency: "USD", paymentType: .patreon,
           patreonURL: URL(string: patreonURL), patreonTiers: tiers)
}

// MARK: - Fixtures

let identityJSON = """
{
  "data": {
    "id": "user-1", "type": "user",
    "attributes": {"full_name": "Devon Test", "email": "devon@example.com"},
    "relationships": {"memberships": {"data": [{"id": "mem-1", "type": "member"}, {"id": "mem-2", "type": "member"}]}}
  },
  "included": [
    {"id": "mem-1", "type": "member",
     "attributes": {"patron_status": "active_patron", "currently_entitled_amount_cents": 500},
     "relationships": {
       "campaign": {"data": {"id": "camp-1", "type": "campaign"}},
       "currently_entitled_tiers": {"data": [{"id": "tier-1", "type": "tier"}, {"id": "tier-2", "type": "tier"}]}}},
    {"id": "mem-2", "type": "member",
     "attributes": {"patron_status": "former_patron", "currently_entitled_amount_cents": 1000},
     "relationships": {
       "campaign": {"data": {"id": "camp-2", "type": "campaign"}},
       "currently_entitled_tiers": {"data": []}}},
    {"id": "camp-1", "type": "campaign", "attributes": {"url": "https://www.patreon.com/creatorone"}},
    {"id": "camp-2", "type": "campaign", "attributes": {"url": "https://www.patreon.com/creatortwo"}},
    {"id": "tier-1", "type": "tier", "attributes": {"title": "Supporter"}},
    {"id": "tier-2", "type": "tier", "attributes": {"title": "Gold"}}
  ]
}
"""

let tokenJSON = """
{"access_token": "access-abc", "refresh_token": "refresh-def", "expires_in": 3600, "token_type": "Bearer"}
"""

@main struct BruPatreonHostTestMain {
    static func main() async {

// MARK: - §0. Positive control

do {
    check("§0 identity parses", bruParsePatreonIdentity(data: data(identityJSON)) != nil)
    check("§0 token parses", bruParsePatreonTokenResponse(data: data(tokenJSON)) != nil)
    check("§0 authorize builds", BruPatreon.authorizeURL(clientID: "cid", state: "s1") != nil)
}

// MARK: - §1. Authorize URL

do {
    let url = BruPatreon.authorizeURL(clientID: "test-client-id", state: "state-123")
    check("§1 authorize non-nil", url != nil)
    if let url {
        check("§1 authorize scheme", url.scheme == "https")
        check("§1 authorize host", url.host == "www.patreon.com")
        check("§1 authorize path", url.path == "/oauth2/authorize")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        check("§1 response_type=code", value("response_type") == "code")
        check("§1 client_id", value("client_id") == "test-client-id")
        check("§1 redirect_uri", value("redirect_uri") == "https://brew-store.github.io/patreon-callback.html")
        check("§1 redirect_uri is https (Patreon refused the brewstore:// scheme on 2026-12-07)",
              (value("redirect_uri") ?? "").hasPrefix("https://"))
        check("§1 scope has identity", (value("scope") ?? "").contains("identity"))
        check("§1 scope has memberships", (value("scope") ?? "").contains("identity.memberships"))
        check("§1 state", value("state") == "state-123")
        check("§1 no secret in URL", !url.absoluteString.contains("secret"))
    }
    check("§1 empty client id -> nil", BruPatreon.authorizeURL(clientID: "", state: "s") == nil)
    check("§1 empty state -> nil", BruPatreon.authorizeURL(clientID: "cid", state: "") == nil)
    check("§1 redirect URI constant", BruPatreon.redirectURI == "https://brew-store.github.io/patreon-callback.html")
}

// MARK: - §2. Token response parsing

do {
    let tokens = bruParsePatreonTokenResponse(data: data(tokenJSON))
    check("§2 access token", tokens?.accessToken == "access-abc")
    check("§2 refresh token", tokens?.refreshToken == "refresh-def")
    check("§2 expires_in", tokens?.expiresIn == 3600)
    check("§2 no access token -> nil",
          bruParsePatreonTokenResponse(data: data("{\"refresh_token\": \"x\"}")) == nil)
    check("§2 empty access token -> nil",
          bruParsePatreonTokenResponse(data: data("{\"access_token\": \"\"}")) == nil)
    check("§2 bad JSON -> nil", bruParsePatreonTokenResponse(data: data("not json")) == nil)
    check("§2 expires_in as string",
          bruParsePatreonTokenResponse(data: data("{\"access_token\": \"a\", \"expires_in\": \"7200\"}"))?.expiresIn == 7200)
    check("§2 no refresh token is ok",
          bruParsePatreonTokenResponse(data: data("{\"access_token\": \"a\"}"))?.refreshToken == nil)
}

// MARK: - §3. Identity decode (JSON:API)

do {
    if let identity = bruParsePatreonIdentity(data: data(identityJSON)) {
    check("§3 user id", identity.userID == "user-1")
    check("§3 full name", identity.fullName == "Devon Test")
    check("§3 email", identity.email == "devon@example.com")
    check("§3 membership count", identity.memberships.count == 2)
    let active = identity.memberships.first(where: { $0.id == "mem-1" })
    check("§3 active status", active?.patronStatus == "active_patron")
    check("§3 active amount", active?.entitledAmountCents == 500)
    check("§3 active campaign id", active?.campaignID == "camp-1")
    check("§3 active campaign URL", active?.campaignURL?.absoluteString == "https://www.patreon.com/creatorone")
    check("§3 active tiers count", active?.entitledTiers.count == 2)
    check("§3 tier title decoded",
          active?.entitledTiers.contains(where: { $0.id == "tier-2" && $0.title == "Gold" }) == true)
    let former = identity.memberships.first(where: { $0.id == "mem-2" })
    check("§3 former status", former?.patronStatus == "former_patron")
    check("§3 former campaign URL", former?.campaignURL?.absoluteString == "https://www.patreon.com/creatortwo")
    check("§3 bad JSON -> nil", bruParsePatreonIdentity(data: data("[]")) == nil)
    check("§3 no user id -> nil",
          bruParsePatreonIdentity(data: data("{\"data\": {\"type\": \"user\"}}")) == nil)
    check("§3 no included -> zero memberships",
          bruParsePatreonIdentity(data: data("{\"data\": {\"id\": \"u\", \"type\": \"user\", \"attributes\": {}}}"))?.memberships.isEmpty == true)
    } else {
        check("§3 identity parses", false)
    }
}

// MARK: - §4. Campaign URL matching

do {
    let creator = URL(string: "https://www.patreon.com/creatorone")!
    check("§4 exact match",
          bruPatreonCampaignURLMatches(creator, URL(string: "https://www.patreon.com/creatorone")))
    check("§4 trailing slash",
          bruPatreonCampaignURLMatches(creator, URL(string: "https://www.patreon.com/creatorone/")))
    check("§4 scheme ignored",
          bruPatreonCampaignURLMatches(creator, URL(string: "http://www.patreon.com/creatorone")))
    check("§4 host case-insensitive",
          bruPatreonCampaignURLMatches(creator, URL(string: "https://WWW.patreon.com/creatorone")))
    check("§4 path case-insensitive",
          bruPatreonCampaignURLMatches(creator, URL(string: "https://www.patreon.com/CreatorOne")))
    check("§4 different creator",
          !bruPatreonCampaignURLMatches(creator, URL(string: "https://www.patreon.com/creatortwo")))
    check("§4 different host",
          !bruPatreonCampaignURLMatches(creator, URL(string: "https://www.example.com/creatorone")))
    check("§4 empty path never matches",
          !bruPatreonCampaignURLMatches(creator, URL(string: "https://www.patreon.com/")))
    check("§4 nil campaign -> false", !bruPatreonCampaignURLMatches(nil, creator))
    check("§4 nil patreonURL -> false", !bruPatreonCampaignURLMatches(creator, nil))
}

// MARK: - §5. Pledge qualification

do {
    if let identity = bruParsePatreonIdentity(data: data(identityJSON)) {
    // mem-1: active, creatorone, 500 cents, tiers Supporter + Gold.
    check("§5 amount at price qualifies",
          bruPatreonQualifyingMembership(for: patreonApp(price: 5.0), in: identity)?.id == "mem-1")
    check("§5 amount above price qualifies",
          bruPatreonQualifyingMembership(for: patreonApp(price: 3.0), in: identity)?.id == "mem-1")
    check("§5 amount below price fails",
          bruPatreonQualifyingMembership(for: patreonApp(price: 10.0), in: identity) == nil)
    check("§5 no price: any active pledge qualifies",
          bruPatreonQualifyingMembership(for: patreonApp(price: nil), in: identity)?.id == "mem-1")
    check("§5 other creator fails (former patron only)",
          bruPatreonQualifyingMembership(for: patreonApp(patreonURL: "https://www.patreon.com/creatortwo"), in: identity) == nil)
    check("§5 trailing-slash creator URL qualifies",
          bruPatreonQualifyingMembership(for: patreonApp(patreonURL: "https://www.patreon.com/creatorone/"), in: identity)?.id == "mem-1")
    check("§5 no creator URL fails",
          bruPatreonQualifyingMembership(for: {
              var app = patreonApp()
              app.patreonURL = nil
              return app
          }(), in: identity) == nil)
    check("§5 tier by name qualifies",
          bruPatreonQualifyingMembership(for: patreonApp(tiers: ["Gold"]), in: identity)?.id == "mem-1")
    check("§5 tier name case-insensitive",
          bruPatreonQualifyingMembership(for: patreonApp(tiers: ["gold"]), in: identity)?.id == "mem-1")
    check("§5 tier by id qualifies",
          bruPatreonQualifyingMembership(for: patreonApp(tiers: ["tier-1"]), in: identity)?.id == "mem-1")
    check("§5 unheld tier fails",
          bruPatreonQualifyingMembership(for: patreonApp(tiers: ["Platinum"]), in: identity) == nil)
    check("§5 one held tier among many qualifies",
          bruPatreonQualifyingMembership(for: patreonApp(tiers: ["Platinum", "Supporter"]), in: identity)?.id == "mem-1")
    // A declined pledge to the same creator must not qualify.
    let declinedJSON = identityJSON.replacingOccurrences(of: "\"active_patron\"", with: "\"declined_patron\"")
    if let declined = bruParsePatreonIdentity(data: data(declinedJSON)) {
        check("§5 declined status fails",
              bruPatreonQualifyingMembership(for: patreonApp(), in: declined) == nil)
    } else {
        check("§5 declined fixture parses", false)
    }
    } else {
        check("§5 identity parses", false)
    }
}

// MARK: - §6. OAuth callback parsing

do {
    let good = URL(string: "brewstore://patreon-auth?code=auth-code-1&state=state-123")!
    check("§6 valid callback", bruParsePatreonAuthCallback(url: good, expectedState: "state-123") == "auth-code-1")
    check("§6 nil expected state accepts",
          bruParsePatreonAuthCallback(url: good, expectedState: nil) == "auth-code-1")
    check("§6 wrong state rejected",
          bruParsePatreonAuthCallback(url: good, expectedState: "other") == nil)
    check("§6 missing code rejected",
          bruParsePatreonAuthCallback(url: URL(string: "brewstore://patreon-auth?state=state-123")!, expectedState: "state-123") == nil)
    check("§6 empty code rejected",
          bruParsePatreonAuthCallback(url: URL(string: "brewstore://patreon-auth?code=&state=state-123")!, expectedState: "state-123") == nil)
    check("§6 wrong host rejected",
          bruParsePatreonAuthCallback(url: URL(string: "brewstore://payment-result?code=x&state=state-123")!, expectedState: "state-123") == nil)
    check("§6 https scheme rejected",
          bruParsePatreonAuthCallback(url: URL(string: "https://patreon-auth?code=x&state=state-123")!, expectedState: "state-123") == nil)
    check("§6 missing state rejected when expected",
          bruParsePatreonAuthCallback(url: URL(string: "brewstore://patreon-auth?code=x")!, expectedState: "state-123") == nil)
}

// MARK: - §7. Parser `tiers` round-trip (real BruSourceParser)

do {
    let nativeJSON = """
    {
      "bruStoreVersion": 1, "name": "Patreon Repo", "identifier": "store.patreon.test",
      "apps": [{
        "name": "Tiered App", "bundleID": "com.test.tiered", "version": "1.0",
        "downloadURL": "https://example.com/tiered.ipa",
        "patreon": {"pledge": 3, "currency": "EUR", "benefit": "Early builds", "tiers": ["Gold", "Supporter"]},
        "patreonURL": "https://www.patreon.com/creatorone"
      }]
    }
    """
    let native = BruSourceParser.parse(data: data(nativeJSON),
                                       sourceURL: URL(string: "https://example.com/repo.json"),
                                       sourceID: "src", sourceName: "Patreon Repo")
    check("§7 native format", native.format == .bruStore)
    check("§7 native app count", native.apps.count == 1)
    if let app = native.apps.first {
        check("§7 native patreon type", app.paymentType == .patreon)
        check("§7 native pledge", app.price == 3)
        check("§7 native tiers", app.patreonTiers == ["Gold", "Supporter"])
        check("§7 native patreonURL", app.patreonURL?.absoluteString == "https://www.patreon.com/creatorone")
    }
    let altJSON = """
    {
      "name": "Patreon Repo", "identifier": "store.patreon.test",
      "apps": [{
        "name": "Tiered App", "bundleIdentifier": "com.test.tiered", "version": "1.0",
        "downloadURL": "https://example.com/tiered.ipa",
        "patreon": {"pledge": 3, "currency": "EUR", "tiers": ["Gold"]},
        "patreonURL": "https://www.patreon.com/creatorone"
      }]
    }
    """
    let alt = BruSourceParser.parse(data: data(altJSON),
                                    sourceURL: URL(string: "https://example.com/repo.json"),
                                    sourceID: "src", sourceName: "Patreon Repo")
    check("§7 altstore format", alt.format == .altStore)
    check("§7 altstore tiers", alt.apps.first?.patreonTiers == ["Gold"])
    let noTiersJSON = """
    {
      "bruStoreVersion": 1, "name": "R", "identifier": "i",
      "apps": [{
        "name": "A", "bundleID": "com.test.a", "version": "1.0",
        "downloadURL": "https://example.com/a.ipa",
        "patreon": {"pledge": 3}, "patreonURL": "https://www.patreon.com/c"
      }]
    }
    """
    let noTiers = BruSourceParser.parse(data: data(noTiersJSON),
                                        sourceURL: nil, sourceID: "src", sourceName: "R")
    check("§7 missing tiers -> []", noTiers.apps.first?.patreonTiers == [])
    let singleTierJSON = noTiersJSON.replacingOccurrences(
        of: "\"patreon\": {\"pledge\": 3}",
        with: "\"patreon\": {\"pledge\": 3, \"tiers\": \"Gold\"}")
    let single = BruSourceParser.parse(data: data(singleTierJSON),
                                       sourceURL: nil, sourceID: "src", sourceName: "R")
    check("§7 single-string tiers", single.apps.first?.patreonTiers == ["Gold"])
}

// MARK: - §8. Gating decision

do {
    check("§8 not logged in -> needsLogin",
          bruPatreonGate(isLoggedIn: false, membership: nil) == .needsLogin)
    check("§8 logged in, no pledge -> needsPledge",
          bruPatreonGate(isLoggedIn: true, membership: nil) == .needsPledge)
    if let identity = bruParsePatreonIdentity(data: data(identityJSON)),
       let member = identity.memberships.first {
    check("§8 logged in + pledge -> verified",
          bruPatreonGate(isLoggedIn: true, membership: member) == .verified(member))
    } else {
        check("§8 identity parses", false)
    }
}

// MARK: - §9. Source proof (views + auth store are Apple-only)

do {
    let fm = FileManager.default
    let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
    let candidateRoots = [envRoot, "../", ".", "../../brustore"]
        .compactMap { $0 }
        .map { ($0 as NSString).expandingTildeInPath }
    var sourcesDir: String?
    for root in candidateRoots {
        let dir = (root as NSString).appendingPathComponent("Sources/BrewStore")
        if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("Views/BruPaymentSheet.swift")) {
            sourcesDir = dir
            break
        }
    }
    check("§9 Sources/BrewStore found", sourcesDir != nil)
    if let sourcesDir {
    func read(_ relative: String) -> String? {
        let path = (sourcesDir as NSString).appendingPathComponent(relative)
        return try? String(contentsOfFile: path, encoding: .utf8)
    }
    let repoRoot = ((sourcesDir as NSString).deletingLastPathComponent as NSString)
        .deletingLastPathComponent
    func readRoot(_ name: String) -> String? {
        let path = (repoRoot as NSString).appendingPathComponent(name)
        return try? String(contentsOfFile: path, encoding: .utf8)
    }

    if let settings = read("Settings/SettingsView.swift") {
        check("§9 Settings has Patreon section", settings.contains("patreonSection"))
        check("§9 Settings login button", settings.contains("Log in with Patreon"))
        check("§9 Settings logout button", settings.contains("Log out of Patreon"))
        check("§9 Settings Client ID field", settings.contains("Client ID"))
        check("§9 Settings Client Secret field", settings.contains("Client Secret"))
        check("§9 Settings portal link", settings.contains("patreon.com/portal/registration/register-clients"))
        check("§9 Settings portal link destination",
              settings.contains("https://www.patreon.com/portal/registration/register-clients"))
        check("§9 Settings redirect URI shown", settings.contains("https://brew-store.github.io/patreon-callback.html"))
        check("§9 Settings login disabled without credentials",
              settings.contains("!patreon.hasCredentials"))
    } else {
        check("§9 SettingsView.swift readable", false)
    }

    if let sheet = read("Views/BruPaymentSheet.swift") {
        check("§9 sheet has Patreon branch", sheet.contains("patreonContent"))
        check("§9 sheet Patreon uses verified gate",
              sheet.contains("case .verified"))
        check("§9 sheet Patreon records patreonVerified",
              sheet.contains("verification: .patreonVerified"))
        check("§9 sheet Patreon goes to Settings",
              sheet.contains("state.goToPatreonSettings = true"))
        // The trust button must not be reachable from the
        // Patreon branch: slice the file from patreonContent
        // to the Confirmation mark and forbid it there.
        if let start = sheet.range(of: "private var patreonContent"),
           let end = sheet.range(of: "MARK: - Confirmation") {
            let branch = String(sheet[start.lowerBound..<end.lowerBound])
            check("§9 no trust button in Patreon branch",
                  !branch.contains("I paid — download"))
            check("§9 no userConfirmed in Patreon branch",
                  !branch.contains(".userConfirmed"))
        } else {
            check("§9 Patreon branch slice found", false)
        }
        check("§9 sheet honesty updated for Patreon",
              sheet.contains("Patreon login is required for Patreon apps"))
    } else {
        check("§9 BruPaymentSheet.swift readable", false)
    }

    if let payment = read("Sources/BrewPayment.swift") {
        check("§9 patreonVerified case", payment.contains("case patreonVerified"))
        check("§9 patreonVerified display text",
              payment.contains("Verified with Patreon."))
    } else {
        check("§9 BrewPayment.swift readable", false)
    }

    if let auth = read("Sources/BruPatreonAuth.swift") {
        check("§9 auth uses ASWebAuthenticationSession",
              auth.contains("ASWebAuthenticationSession"))
        check("§9 auth stores tokens in Keychain",
              auth.contains("kSecClassGenericPassword"))
        check("§9 auth has its own Keychain service",
              auth.contains("com.speakthepeak.brewstore.patreon"))
        check("§9 auth never logs a secret or token",
              !auth.contains("print("))
        check("§9 auth holds no literal client secret",
              !auth.contains("client_secret = \""))
        check("§9 auth refreshes on 401", auth.contains("status == 401"))
        check("§9 logout wipes tokens", auth.contains("func logOut()"))
    } else {
        check("§9 BruPatreonAuth.swift readable", false)
    }

    if let pure = read("Sources/BruPatreon.swift") {
        check("§9 pure file has no Keychain import",
              !pure.contains("import Security"))
        check("§9 pure file has no auth session import",
              !pure.contains("import AuthenticationServices"))
        check("§9 pure file has no literal secret",
              !pure.contains("client_secret = \""))
    } else {
        check("§9 BruPatreon.swift readable", false)
    }

    if let stores = read("Sources/BrewStores.swift") {
        check("§9 state routes patreon-auth callback",
              stores.contains("patreon-auth"))
        check("§9 state has goToPatreonSettings flag",
              stores.contains("goToPatreonSettings"))
    } else {
        check("§9 BrewStores.swift readable", false)
    }

    if let content = read("ContentView.swift") {
        check("§9 ContentView jumps to Settings for Patreon",
              content.contains("goToPatreonSettings"))
    } else {
        check("§9 ContentView.swift readable", false)
    }

    if let callback = readRoot("patreon-callback.html") {
        check("§9 fallback callback page exists",
              callback.contains("brewstore://patreon-auth"))
        check("§9 fallback page reads code", callback.contains("params.get(\"code\")"))
        check("§9 fallback page not deployed note",
              callback.contains("NOT DEPLOYED"))
    } else {
        check("§9 patreon-callback.html readable", false)
    }

    if let spec = readRoot("SOURCE-FORMAT.md") {
        check("§9 spec documents Patreon login",
              spec.contains("Patreon login (v1.3.1)"))
        check("§9 spec says login is mandatory",
              spec.contains("REQUIRE"))
    } else {
        check("§9 SOURCE-FORMAT.md readable", false)
    }
    } else {
        check("§9 Sources/BrewStore readable", false)
    }
}

// MARK: - §10. BruApp Codable round-trip with tiers

do {
    let app = patreonApp(tiers: ["Gold", "Supporter"])
    let encoded = try? JSONEncoder().encode(app)
    check("§10 app with tiers encodes", encoded != nil)
    if let encoded,
       let decoded = try? JSONDecoder().decode(BruApp.self, from: encoded) {
        check("§10 tiers survive round-trip", decoded.patreonTiers == ["Gold", "Supporter"])
    } else {
        check("§10 app with tiers decodes", false)
    }
    let oldJSON = """
    {"name": "Old", "bundleID": "com.test.old", "version": "1.0"}
    """
    if let decoded = try? JSONDecoder().decode(BruApp.self, from: data(oldJSON)) {
        check("§10 old JSON without tiers decodes to []", decoded.patreonTiers == [])
    } else {
        check("§10 old JSON decodes", false)
    }
    check("§10 patreonVerified display",
          BruPaymentVerification.patreonVerified.displayText == "Verified with Patreon.")
    check("§10 userConfirmed display unchanged",
          BruPaymentVerification.userConfirmed.displayText.contains("couldn't verify"))
}

// MARK: - §11. Refresh coalescing (v1.3.1 build 28)

do {
    // The coalescer is the only piece of the 401 race that can
    // run on the host: it takes a performer closure, so the
    // network is out of the picture. Concurrent callers must
    // share ONE performer call; a failed refresh must fail
    // every waiter; a later refresh must run fresh. This runs
    // as structured concurrency directly in the async main —
    // NOT via Task + semaphore: blocking this sync @main main
    // on a semaphore starves the cooperative pool (the Task
    // never runs; verified with a repro, 2026-12-07).
    //
    // The concurrent pairs use a slow performer (300 ms sleep
    // before recording): the performer must outlive scheduling
    // latency, or the second caller can arrive after the first
    // refresh already completed and cleared — which is correct
    // behaviour (a fresh refresh), not a coalescing failure.
    // In production the performer is a network round-trip, so
    // joiners always land inside the window; here the sleep
    // stands in for it.
    actor RefreshCounter { private(set) var calls = 0; func record() { calls += 1 } }

    // (a) Two concurrent refreshes share one performer call
    //     and both callers get the result.
    let counter = RefreshCounter()
    let coalescer = BruPatreonRefreshCoalescer()
    async let first = coalescer.refresh {
        try? await Task.sleep(for: .milliseconds(300))
        await counter.record(); return true
    }
    async let second = coalescer.refresh {
        try? await Task.sleep(for: .milliseconds(300))
        await counter.record(); return true
    }
    let pair = await (first, second)
    let callsAfterPair = await counter.calls
    check("§11 concurrent refresh runs the performer once", callsAfterPair == 1)
    check("§11 both concurrent callers succeed", pair.0 && pair.1)

    // (b) A refresh AFTER the first one completes runs the
    //     performer again — the coalescer is not a latch.
    let again = await coalescer.refresh { await counter.record(); return true }
    let callsAfterAgain = await counter.calls
    check("§11 sequential refresh runs again", callsAfterAgain == 2)
    check("§11 sequential refresh succeeds", again)

    // (c) A failing refresh fails every waiter, once.
    let failCounter = RefreshCounter()
    let failing = BruPatreonRefreshCoalescer()
    async let failFirst = failing.refresh {
        try? await Task.sleep(for: .milliseconds(300))
        await failCounter.record(); return false
    }
    async let failSecond = failing.refresh {
        try? await Task.sleep(for: .milliseconds(300))
        await failCounter.record(); return false
    }
    let failPair = await (failFirst, failSecond)
    let failCallsAfterPair = await failCounter.calls
    check("§11 failing refresh runs the performer once", failCallsAfterPair == 1)
    check("§11 both concurrent callers fail", !failPair.0 && !failPair.1)

    // (d) A failed refresh does not poison the coalescer:
    //     the next refresh runs fresh and can succeed.
    let recovered = await failing.refresh { await failCounter.record(); return true }
    let failCallsAfterRecovery = await failCounter.calls
    check("§11 refresh after failure runs again", failCallsAfterRecovery == 2)
    check("§11 refresh after failure can succeed", recovered)
}

// MARK: - §12. Sheet trigger + 401-retry source proof (v1.3.1 build 28)

do {
    // Same discovery as §9: the sheet and the auth store are
    // Apple-only (SwiftUI / ASWebAuthenticationSession), so the
    // trigger and the retry are proven from their source.
    let fm = FileManager.default
    let envRoot = ProcessInfo.processInfo.environment["BRU_REPO"]
    let candidateRoots = [envRoot, "../", ".", "../../brustore"]
        .compactMap { $0 }
        .map { ($0 as NSString).expandingTildeInPath }
    var sourcesDir: String?
    for root in candidateRoots {
        let dir = (root as NSString).appendingPathComponent("Sources/BrewStore")
        if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("Views/BruPaymentSheet.swift")) {
            sourcesDir = dir
            break
        }
    }
    check("§12 Sources/BrewStore found", sourcesDir != nil)
    if let sourcesDir {
    func read(_ relative: String) -> String? {
        let path = (sourcesDir as NSString).appendingPathComponent(relative)
        return try? String(contentsOfFile: path, encoding: .utf8)
    }

    if let sheet = read("Views/BruPaymentSheet.swift") {
        check("§12 root task triggers the pledge check once",
              sheet.contains(".task(id: app.id)") && sheet.contains("await checkPatreonPledge()"))
        // Slice patreonContent to the Confirmation mark: the
        // branch must carry NO .task modifier of its own — the
        // old two-.task shape cancelled the first check the
        // moment it started (v1.3.1 build 28 root cause).
        if let start = sheet.range(of: "private var patreonContent"),
           let end = sheet.range(of: "MARK: - Confirmation") {
            let branch = String(sheet[start.lowerBound..<end.lowerBound])
            check("§12 no .task modifier inside patreonContent",
                  !branch.contains(".task {") && !branch.contains(".task(") && !branch.contains(".task(id"))
            check("§12 branch shows a checking state instead",
                  branch.contains("Checking your Patreon pledge"))
            check("§12 check still guarded against re-entry",
                  branch.contains("guard !patreonChecking"))
        } else {
            check("§12 Patreon branch slice found", false)
        }
    } else {
        check("§12 BruPaymentSheet.swift readable", false)
    }

    if let auth = read("Sources/BruPatreonAuth.swift") {
        check("§12 refresh delegates to the coalescer",
              auth.contains("refreshCoalescer.refresh"))
        check("§12 401 still retries the original request",
              auth.contains("if status == 401, await refreshAccessToken()"))
    } else {
        check("§12 BruPatreonAuth.swift readable", false)
    }

    if let pure = read("Sources/BruPatreon.swift") {
        check("§12 coalescer type exists", pure.contains("BruPatreonRefreshCoalescer"))
    } else {
        check("§12 BruPatreon.swift readable", false)
    }
    } else {
        check("§12 Sources/BrewStore readable", false)
    }
}

print("PASS \(passed)/\(total)")
if failed > 0 {
    print("FAILED \(failed) checks")
    exit(1)
}

    }
}

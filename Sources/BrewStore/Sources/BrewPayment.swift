// BrewPayment.swift
//
// BrewStore v1.0.6 — pure payment logic. Foundation only: no
// SwiftUI / Combine / WebKit / UIKit, so this file compiles under
// plain swiftc on Linux and is exercised directly by
// host-tests/BruPaymentHostTest.swift. Same pattern as
// BrewJITSupport.swift.
//
// HARD RULES (see v1.0.6 queue brief + format research):
// - No card data ever exists in app code: no PAN, expiry, CVV or
//   full payment-method fields anywhere in this file. Payment
//   happens on the processor's own hosted page (WKWebView) or an
//   external URL; the only thing BrewStore ever holds is a
//   single-use receipt REFERENCE (e.g. a Stripe Checkout session
//   id) plus the amount and date.
// - Honesty: no function here returns a "verified" state for
//   anything but a processor redirect (in-app route). The
//   external-URL and Patreon routes record `userConfirmed` or
//   `developerConfirmed` — the UI copy for those must NEVER say
//   "verified". The Pay gate is voluntary, not DRM: the IPA
//   downloadURL is public in the source JSON.
// - Payment-method info is stored ONCE, only for that single
//   payment, then completely wiped: the ephemeral
//   `BruPaymentSession` holds at most a receipt reference and
//   `discard()` zeroes it; the web view's data is wiped on
//   dismiss (BruPaymentSheet.swift). Nothing payment-related is
//   written to UserDefaults or the Keychain.

import Foundation

// MARK: - Verification states

/// How a purchase was confirmed. The names are deliberate:
/// only `processorConfirmed` comes from the payment processor
/// itself (the in-app route's success redirect). The other two
/// are weaker and the UI must say so in plain words — never
/// render "verified" for them.
enum BruPaymentVerification: String, Codable, Equatable {
    /// The processor's own success redirect
    /// (`brewstore://payment-result?status=success`) fired.
    /// In-app route only.
    case processorConfirmed = "processor-confirmed"
    /// The source's `paymentVerificationURL` returned 2xx with
    /// `{"paid": true}` (or `verified` / `success`). The
    /// endpoint is the developer's own server asserting its own
    /// sale — BrewStore cannot authenticate that assertion.
    case developerConfirmed = "developer-confirmed"
    /// The user said they paid after the external-URL / Patreon
    /// route. BrewStore cannot see whether a payment happened.
    case userConfirmed = "user-confirmed"
    /// v1.3.1: Patreon itself confirmed an active pledge to the
    /// app's creator at or above the monthly price (via the
    /// logged-in user's Patreon API memberships). This IS a real
    /// verification — Patreon's own API asserted the pledge — so
    /// the UI may say "Verified". The download URL is still
    /// public in the source, so this verifies the payment; it
    /// is not DRM. Patreon login is mandatory for Patreon apps:
    /// this is the ONLY way a Patreon app unlocks.
    case patreonVerified = "patreon-verified"

    /// UI copy for this state. Never contains the word
    /// "verified" except for the processor route, where the
    /// processor itself confirmed the payment — and the Patreon
    /// route (v1.3.1), where Patreon's own API confirmed the
    /// pledge.
    var displayText: String {
        switch self {
        case .processorConfirmed:
            return "Payment confirmed by the payment processor."
        case .developerConfirmed:
            return "Confirmed by the developer's page."
        case .userConfirmed:
            return "Unlocked on your confirmation — BrewStore couldn't verify this payment."
        case .patreonVerified:
            return "Verified with Patreon."
        }
    }
}

// MARK: - Purchase record

/// One recorded purchase. Persisted in `purchases.json` under
/// Documents/BrewStore/ — a file of its own, NOT inside the
/// `BruLibraryApp` record, so deleting a library app does NOT
/// delete the purchase record (v1.0.6 decision, see
/// BUILD-NOTES.md). There is no delete-purchase UI in v1.0.6;
/// `BruPurchaseStore.remove(bundleID:)` exists for an explicit
/// user delete in a later version.
/// Contains NO card data by construction: the only
/// payment-method-adjacent field is `receiptReference`, a
/// processor-issued single-use reference (e.g. a Stripe
/// Checkout session id) — never a PAN, expiry, CVV or token.
struct BruPurchase: Codable, Equatable {
    var bundleID: String
    var appName: String
    var amount: Double?
    var currency: String?
    var paymentType: BruPaymentType
    var receiptReference: String?
    var verification: BruPaymentVerification
    var date: Date
    var sourceID: String

    /// The only keys a persisted purchase may ever carry. The
    /// host test asserts the written JSON has exactly these.
    static let persistedKeys: Set<String> = [
        "bundleID", "appName", "amount", "currency",
        "paymentType", "receiptReference", "verification",
        "date", "sourceID",
    ]
}

// MARK: - Ephemeral session

/// Ephemeral, in-memory-only payment session. Holds at most a
/// receipt reference string (set when the processor's success
/// redirect fires); `discard()` zeroes it. Contains NO card
/// fields at all — processor-hosted checkout means card data
/// never touches app code, so there is nothing here to wipe
/// beyond the reference.
struct BruPaymentSession {
    private(set) var receiptReference: String?

    mutating func setReceiptReference(_ reference: String?) {
        receiptReference = reference
    }

    /// Zero the only thing this session ever held. Called on
    /// finish AND on cancel.
    mutating func discard() {
        receiptReference = nil
    }
}

// MARK: - Purchase store

/// Persists `purchases.json` (atomic write, tolerant load: bad
/// JSON -> empty, never a crash). Plain class, NO Combine — the
/// app's `BrewStoreState` owns one instance and calls
/// `objectWillChange.send()` after recording so rows re-render.
/// Tests inject a temp directory; the app passes
/// `BruPaths.rootURL`.
final class BruPurchaseStore {
    let directory: URL
    private(set) var purchases: [BruPurchase] = []

    var fileURL: URL { directory.appendingPathComponent("purchases.json") }

    init(directory: URL) {
        self.directory = directory
        load()
    }

    func isPurchased(bundleID: String) -> Bool {
        purchases.contains(where: { $0.bundleID == bundleID })
    }

    func purchase(for bundleID: String) -> BruPurchase? {
        purchases.first(where: { $0.bundleID == bundleID })
    }

    /// Record a purchase, upserting by bundleID: a second record
    /// for the same app replaces the first, never duplicates.
    func record(_ purchase: BruPurchase) {
        purchases = Self.upsert(purchase, into: purchases)
        save()
    }

    /// Explicit user delete only. No UI calls this in v1.0.6.
    func remove(bundleID: String) {
        purchases.removeAll(where: { $0.bundleID == bundleID })
        save()
    }

    /// Pure upsert/dedupe, static so host tests can exercise it
    /// without disk.
    static func upsert(_ purchase: BruPurchase, into existing: [BruPurchase]) -> [BruPurchase] {
        var out = existing
        if let idx = out.firstIndex(where: { $0.bundleID == purchase.bundleID }) {
            out[idx] = purchase
        } else {
            out.append(purchase)
        }
        return out
    }

    private func load() {
        // v1.0.11: per-record tolerant load — the old whole-array
        // decode threw for the ENTIRE file on one malformed
        // record, wiping every purchase (same hole as v1.0.9(c)
        // for sources/library: a paid app would show "Pay" again
        // after a restart). Bad records are skipped, good ones kept.
        guard let data = try? Data(contentsOf: fileURL),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            purchases = []
            return
        }
        var kept: [BruPurchase] = []
        let decoder = JSONDecoder()
        for dict in raw {
            guard let itemData = try? JSONSerialization.data(withJSONObject: dict),
                  let record = try? decoder.decode(BruPurchase.self, from: itemData) else {
                continue
            }
            kept.append(record)
        }
        purchases = kept
    }

    private func save() {
        // v1.0.11: a failed save used to be a silent `try?` — the
        // purchase record vanished with no trace (same class as
        // v1.0.9(d)). This file is Foundation-only (host-tested),
        // so the failure goes to stdout like BruDownloader.log
        // instead of SigningLog (OSLog, Apple-only).
        guard let data = try? JSONEncoder().encode(purchases) else {
            print("[BruPurchaseStore] save failed: could not encode purchases")
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            print("[BruPurchaseStore] save failed: \(error) (\(fileURL.path))")
        }
    }
}

// MARK: - Button label

/// Pure Pay/Get label logic (Devon, 2026-12-05):
/// - free app -> nil (caller shows Get)
/// - already purchased -> nil (caller shows Get for re-download)
/// - price set -> the formatted amount ("/mo" for Patreon)
/// - paid but no price -> "Pay"
func payButtonLabel(for app: BruApp, isPurchased: Bool) -> String? {
    guard app.isPaid, !isPurchased else { return nil }
    if let text = app.priceText { return text }
    return "Pay"
}

// MARK: - Price parsing helper

/// A price from a source JSON dict: NSNumber or a numeric
/// string ("2.99"). Anything else -> nil, never a crash.
func priceValue(from dict: [String: Any], keys: [String] = ["price"]) -> Double? {
    for key in keys {
        if let number = dict[key] as? NSNumber {
            return number.doubleValue
        }
        if let text = dict[key] as? String,
           let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return value
        }
    }
    return nil
}

// MARK: - Developer verification endpoint

/// Pure decision for the source-provided `paymentVerificationURL`
/// response: a 2xx status whose JSON body has `paid`, `verified`
/// or `success` set to true counts as developer-confirmed.
/// Anything else (non-2xx, bad JSON, false/missing flags) is NOT
/// confirmed and falls back to the user-confirmation flow.
/// This never yields "verified" — the caller records
/// `.developerConfirmed` and says "The developer's page
/// confirmed this purchase".
func bruPaymentVerificationConfirmed(data: Data, statusCode: Int) -> Bool {
    guard (200..<300).contains(statusCode) else { return false }
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return false
    }
    for key in ["paid", "verified", "success"] {
        if let flag = json[key] as? Bool, flag { return true }
        if let number = json[key] as? NSNumber, number.boolValue { return true }
    }
    return false
}

// MARK: - In-app redirect parsing

/// Parse a `brewstore://payment-result` URL from the in-app
/// checkout web view. Returns the status + session id + unlock
/// code + bundle id, or nil when the URL is not a
/// payment-result navigation. The `session_id` is a receipt
/// reference, not card data. `code` is the one-time unlock code
/// the developer's success page redirected with (v1.0.10);
/// an empty `code=` counts as absent. `bundleID` is nil when
/// the redirect didn't carry one.
func bruParsePaymentResult(url: URL) -> (status: String, sessionID: String?, code: String?, bundleID: String?)? {
    guard url.scheme?.lowercased() == "brewstore",
          url.host?.lowercased() == "payment-result",
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let status = components.queryItems?.first(where: { $0.name == "status" })?.value,
          !status.isEmpty else {
        return nil
    }
    let sessionID = components.queryItems?.first(where: { $0.name == "session_id" })?.value
    let rawCode = components.queryItems?.first(where: { $0.name == "code" })?.value
    let code = (rawCode?.isEmpty == false) ? rawCode : nil
    let rawBundleID = components.queryItems?.first(where: { $0.name == "bundle_id" })?.value
    let bundleID = (rawBundleID?.isEmpty == false) ? rawBundleID : nil
    return (status, sessionID, code, bundleID)
}

// MARK: - Unlock codes (v1.0.10)

/// A payment-result deep link that arrived from the browser
/// carrying a one-time unlock code. `bundleID` is nil when the
/// developer's redirect didn't include one; `receivedAt` is
/// the arrival time (the sheet uses it for a staleness check).
/// Holds the code only in memory — it is never persisted.
struct BruPendingUnlockCode: Equatable {
    var bundleID: String?
    var code: String
    var receivedAt: Date
}

/// The verification request URL for an unlock code: the
/// developer's `paymentVerificationURL` with
/// `?code=<url-encoded code>` appended via URLComponents.
/// Existing query items are preserved; an existing `code`
/// param is replaced so there is exactly one.
/// HTTPS ONLY: returns nil for any endpoint whose scheme is
/// not `https`, so a code is never sent in the clear.
func bruVerificationURL(for endpoint: URL, code: String) -> URL? {
    guard endpoint.scheme?.lowercased() == "https",
          var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
        return nil
    }
    var items = (components.queryItems ?? []).filter { $0.name != "code" }
    items.append(URLQueryItem(name: "code", value: code))
    components.queryItems = items
    return components.url
}

/// The code as typed/pasted: trimmed of whitespace/newlines,
/// non-empty, at most 128 characters. Deliberately lenient
/// about characters — developers issue codes in their own
/// format.
func bruIsValidUnlockCode(_ code: String) -> Bool {
    let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && trimmed.count <= 128
}

/// What a code-verified purchase stores as its receipt
/// reference: `"code:…"` + the last 4 characters when the code
/// is longer than 4 chars; `"code:••••"` when it is 4 or
/// fewer (a short code's last 4 ARE the full code, so they
/// must never be stored). The full code never reaches a
/// purchase record.
func bruCodeReceiptReference(_ code: String) -> String {
    let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > 4 else { return "code:••••" }
    return "code:…" + trimmed.suffix(4)
}

/// Ephemeral, in-memory-only holder for the unlock code being
/// verified, mirroring `BruPaymentSession`. The sheet clears
/// the text field as soon as the code moves here and discards
/// in a defer around the network call, so the full code never
/// outlives the verification attempt.
struct BruUnlockCodeSession {
    private(set) var code: String?

    mutating func set(_ code: String?) {
        self.code = code
    }

    /// Zero the only thing this session ever held. Called in a
    /// defer around the verification call, on success AND on
    /// failure.
    mutating func discard() {
        code = nil
    }
}

// MARK: - Unlock-code attempt limiting

/// Failed unlock-code attempts for one app. Persisted only as
/// counts and timestamps — NEVER a code.
struct BruUnlockCodeAttemptState: Codable, Equatable {
    var failures: Int = 0
    var lockedUntil: Date? = nil
}

/// Failed unlock-code attempts per app, persisted to
/// `unlock-code-attempts.json` under the same directory as
/// purchases.json so a relaunch doesn't reset the lockout.
/// Same tolerant-load / atomic-save pattern as
/// `BruPurchaseStore` (bad JSON -> empty, never a crash).
final class BruUnlockCodeAttemptStore {
    static let maxFailures = 5
    static let lockoutInterval: TimeInterval = 15 * 60

    let directory: URL
    private(set) var attempts: [String: BruUnlockCodeAttemptState] = [:]

    var fileURL: URL { directory.appendingPathComponent("unlock-code-attempts.json") }

    init(directory: URL) {
        self.directory = directory
        load()
    }

    /// Tries left before a lockout (0 while locked).
    func remainingAttempts(bundleID: String) -> Int {
        if lockedUntil(bundleID: bundleID) != nil { return 0 }
        let failures = attempts[bundleID]?.failures ?? 0
        return max(0, Self.maxFailures - failures)
    }

    /// When the lockout ends, or nil when not locked. An
    /// expired lockout clears itself (failures reset to 0,
    /// entry removed, saved).
    func lockedUntil(bundleID: String) -> Date? {
        guard let until = attempts[bundleID]?.lockedUntil else { return nil }
        if until > Date() { return until }
        attempts.removeValue(forKey: bundleID)
        save()
        return nil
    }

    /// Record a failed attempt; returns true when THIS failure
    /// triggered a lockout (failures reached 5 -> lockedUntil
    /// = now + lockoutInterval). Recording while already locked
    /// does NOT extend the lockout.
    @discardableResult
    func recordFailure(bundleID: String) -> Bool {
        if lockedUntil(bundleID: bundleID) != nil { return false }
        var state = attempts[bundleID] ?? BruUnlockCodeAttemptState()
        state.failures += 1
        if state.failures >= Self.maxFailures {
            state.lockedUntil = Date().addingTimeInterval(Self.lockoutInterval)
            attempts[bundleID] = state
            save()
            return true
        }
        attempts[bundleID] = state
        save()
        return false
    }

    /// Clear all attempts for the app (after a successful
    /// verification).
    func reset(bundleID: String) {
        attempts.removeValue(forKey: bundleID)
        save()
    }

    private func load() {
        // v1.0.11: per-entry tolerant load — the old whole-dict
        // decode threw for the ENTIRE file on one malformed
        // entry, wiping every lockout (a corrupt file would have
        // cleared an active 15-minute lockout). Bad entries are
        // skipped, good ones kept.
        guard let data = try? Data(contentsOf: fileURL),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            attempts = [:]
            return
        }
        var kept: [String: BruUnlockCodeAttemptState] = [:]
        let decoder = JSONDecoder()
        for (key, value) in raw {
            // Only dict values are re-encodable records: calling
            // data(withJSONObject:) on a bare string/number traps
            // in swift-corelibs-foundation instead of throwing,
            // so the cast guards the call on every platform.
            guard let dict = value as? [String: Any],
                  let itemData = try? JSONSerialization.data(withJSONObject: dict),
                  let record = try? decoder.decode(BruUnlockCodeAttemptState.self, from: itemData) else {
                continue
            }
            kept[key] = record
        }
        attempts = kept
    }

    private func save() {
        // v1.0.11: silent `try?` before — a failed save lost the
        // lockout with no trace (same class as v1.0.9(d)). See
        // BruPurchaseStore.save for why this logs to stdout.
        guard let data = try? JSONEncoder().encode(attempts) else {
            print("[BruUnlockCodeAttemptStore] save failed: could not encode attempts")
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            print("[BruUnlockCodeAttemptStore] save failed: \(error) (\(fileURL.path))")
        }
    }
}

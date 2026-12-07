// BruUnlockCodeHostTest.swift
//
// BrewStore v1.0.10 host test — one-time unlock codes for the
// browser payment route: verification-URL building (HTTPS-only),
// payment-result redirect parsing with code + bundle_id, code
// validity + receipt-reference truncation, attempt limiting
// (5 failures -> 15-minute lockout, persisted), session
// discard, and the purchase record never containing the full
// code. All codes are obviously fake test values.
// Run: swiftc BruModelsHostStub.swift
//        ../Sources/BrewStore/Sources/BrewPayment.swift
//        BruUnlockCodeHostTest.swift -o /tmp/bru-unlock-code-test
//        && /tmp/bru-unlock-code-test
// (from ~/workspace/brewstore/host-tests/, with the toolchain
// swiftc.) Foundation only; no UIKit / SwiftUI.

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

func tempDir(_ label: String) -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("bru-unlock-code-\(label)-\(UUID().uuidString)", isDirectory: true)
}

@main struct BruUnlockCodeHostTestMain {
    static func main() {

// MARK: - bruVerificationURL

do {
    let endpoint = URL(string: "https://example.com/verify")!
    let url = bruVerificationURL(for: endpoint, code: "TEST-CODE-1234")
    check("verify URL built", url != nil)
    check("verify URL scheme https", url?.scheme == "https")
    check("verify URL host", url?.host == "example.com")
    if let url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
        check("verify URL exactly one code param", items.filter { $0.name == "code" }.count == 1)
        check("verify URL code value", items.first(where: { $0.name == "code" })?.value == "TEST-CODE-1234")
    } else {
        check("verify URL query parses", false)
    }

    // Percent-encoding: a code with a space and a slash
    // round-trips through URLComponents queryItems.
    let tricky = bruVerificationURL(for: endpoint, code: "AB 12/34")
    if let tricky, let items = URLComponents(url: tricky, resolvingAgainstBaseURL: false)?.queryItems {
        check("verify URL tricky code round-trips",
              items.first(where: { $0.name == "code" })?.value == "AB 12/34")
        check("verify URL tricky code encoded in raw string",
              tricky.absoluteString.contains("AB%2012/34")
              && !tricky.absoluteString.contains(" "))
    } else {
        check("verify URL tricky code parses", false)
    }

    // HTTP endpoint: refused outright, no code in the clear.
    check("verify URL http refused",
          bruVerificationURL(for: URL(string: "http://example.com/verify")!, code: "TEST-CODE-1234") == nil)
    check("verify URL uppercase HTTP refused",
          bruVerificationURL(for: URL(string: "HTTP://example.com/verify")!, code: "TEST-CODE-1234") == nil)
    check("verify URL uppercase HTTPS allowed",
          bruVerificationURL(for: URL(string: "HTTPS://example.com/verify")!, code: "TEST-CODE-1234") != nil)
    check("verify URL no-scheme refused",
          bruVerificationURL(for: URL(string: "example.com/verify")!, code: "TEST-CODE-1234") == nil)

    // Existing query items preserved, code appended.
    let withQuery = bruVerificationURL(
        for: URL(string: "https://example.com/verify?app=com.test.app&lang=en")!,
        code: "TEST-CODE-1234")
    if let withQuery, let items = URLComponents(url: withQuery, resolvingAgainstBaseURL: false)?.queryItems {
        check("verify URL preserves existing params",
              items.first(where: { $0.name == "app" })?.value == "com.test.app"
              && items.first(where: { $0.name == "lang" })?.value == "en")
        check("verify URL appends code", items.first(where: { $0.name == "code" })?.value == "TEST-CODE-1234")
        check("verify URL total params", items.count == 3)
    } else {
        check("verify URL with query parses", false)
    }

    // Existing code param replaced, still exactly one.
    let replaced = bruVerificationURL(
        for: URL(string: "https://example.com/verify?code=OLD-CODE&app=com.test.app")!,
        code: "TEST-CODE-1234")
    if let replaced, let items = URLComponents(url: replaced, resolvingAgainstBaseURL: false)?.queryItems {
        check("verify URL replaces existing code",
              items.filter { $0.name == "code" }.count == 1
              && items.first(where: { $0.name == "code" })?.value == "TEST-CODE-1234")
        check("verify URL keeps other param after replace",
              items.first(where: { $0.name == "app" })?.value == "com.test.app")
    } else {
        check("verify URL replace parses", false)
    }
}

// MARK: - bruParsePaymentResult with code / bundle_id

do {
    let withCode = bruParsePaymentResult(url: URL(string: "brewstore://payment-result?status=success&code=TEST-CODE-1234")!)
    check("redirect code parsed", withCode?.code == "TEST-CODE-1234")
    check("redirect code status", withCode?.status == "success")
    check("redirect code no bundle", withCode?.bundleID == nil)
    check("redirect code no session", withCode?.sessionID == nil)

    let full = bruParsePaymentResult(url: URL(string: "brewstore://payment-result?status=success&session_id=cs_test_abc&code=TEST-CODE-1234&bundle_id=com.test.app")!)
    check("redirect full session", full?.sessionID == "cs_test_abc")
    check("redirect full code", full?.code == "TEST-CODE-1234")
    check("redirect full bundle", full?.bundleID == "com.test.app")
    check("redirect full status", full?.status == "success")

    let noCode = bruParsePaymentResult(url: URL(string: "brewstore://payment-result?status=success&session_id=cs_test_abc")!)
    check("redirect no code nil", noCode?.code == nil)
    check("redirect no code bundle nil", noCode?.bundleID == nil)
    check("redirect no code session kept", noCode?.sessionID == "cs_test_abc")

    let emptyCode = bruParsePaymentResult(url: URL(string: "brewstore://payment-result?status=success&code=")!)
    check("redirect empty code nil", emptyCode?.code == nil)

    // Existing guards still hold.
    check("redirect wrong scheme nil",
          bruParsePaymentResult(url: URL(string: "http://payment-result?status=success&code=TEST-CODE-1234")!) == nil)
    check("redirect wrong host nil",
          bruParsePaymentResult(url: URL(string: "brewstore://other?status=success&code=TEST-CODE-1234")!) == nil)
    check("redirect no status nil",
          bruParsePaymentResult(url: URL(string: "brewstore://payment-result?code=TEST-CODE-1234")!) == nil)

    // BruPendingUnlockCode carries the redirect's code.
    if let full {
        let pending = BruPendingUnlockCode(bundleID: full.bundleID, code: full.code ?? "", receivedAt: Date())
        check("pending code matches", pending.code == "TEST-CODE-1234")
        check("pending bundle matches", pending.bundleID == "com.test.app")
        let noBundle = BruPendingUnlockCode(bundleID: nil, code: "TEST-CODE-1234", receivedAt: Date())
        check("pending bundle nil allowed", noBundle.bundleID == nil)
    } else {
        check("pending built from redirect", false)
    }
}

// MARK: - bruCodeReceiptReference

do {
    let longRef = bruCodeReceiptReference("TEST-CODE-1234")
    check("receipt ref long is code:…1234", longRef == "code:…1234")
    check("receipt ref long hides full code", !longRef.contains("TEST-CODE-1234"))
    check("receipt ref long hides prefix", !longRef.contains("TEST-CODE"))
    check("receipt ref 5-char is last 4", bruCodeReceiptReference("ABCDE") == "code:…BCDE")
    check("receipt ref 4-char is bullets", bruCodeReceiptReference("ABCD") == "code:••••")
    check("receipt ref 4-char hides code", !bruCodeReceiptReference("ABCD").contains("ABCD"))
    check("receipt ref 1-char is bullets", bruCodeReceiptReference("A") == "code:••••")
    check("receipt ref trims before last 4", bruCodeReceiptReference("  TEST-CODE-1234  ") == "code:…1234")
}

// MARK: - bruIsValidUnlockCode

do {
    check("valid normal code", bruIsValidUnlockCode("TEST-CODE-1234"))
    check("valid code with spaces inside", bruIsValidUnlockCode("AB 12 34"))
    check("valid trims surrounding whitespace", bruIsValidUnlockCode("  TEST-CODE-1234  "))
    check("invalid empty", !bruIsValidUnlockCode(""))
    check("invalid whitespace-only", !bruIsValidUnlockCode("   \n\t  "))
    check("invalid 129 chars", !bruIsValidUnlockCode(String(repeating: "A", count: 129)))
    check("valid 128 chars", bruIsValidUnlockCode(String(repeating: "A", count: 128)))
    check("valid 1 char", bruIsValidUnlockCode("A"))
}

// MARK: - Attempt store

do {
    let dir = tempDir("attempts")
    defer { try? FileManager.default.removeItem(at: dir) }
    let bundleID = "com.test.app"

    let store = BruUnlockCodeAttemptStore(directory: dir)
    check("attempts fresh 5 remaining", store.remainingAttempts(bundleID: bundleID) == 5)
    check("attempts fresh not locked", store.lockedUntil(bundleID: bundleID) == nil)
    check("attempts file name", store.fileURL.lastPathComponent == "unlock-code-attempts.json")

    // 4 failures: 1 left, not locked.
    for i in 1...4 {
        check("attempts failure \(i) no lockout", store.recordFailure(bundleID: bundleID) == false)
    }
    check("attempts 4 failures 1 remaining", store.remainingAttempts(bundleID: bundleID) == 1)
    check("attempts 4 failures not locked", store.lockedUntil(bundleID: bundleID) == nil)

    // 5th failure: lockout triggers.
    let beforeLock = Date()
    check("attempts 5th failure locks", store.recordFailure(bundleID: bundleID) == true)
    let afterLock = Date()
    check("attempts locked 0 remaining", store.remainingAttempts(bundleID: bundleID) == 0)
    if let until = store.lockedUntil(bundleID: bundleID) {
        let expectedLow = beforeLock.addingTimeInterval(BruUnlockCodeAttemptStore.lockoutInterval)
        let expectedHigh = afterLock.addingTimeInterval(BruUnlockCodeAttemptStore.lockoutInterval)
        check("attempts lockedUntil ~15 min ahead", until >= expectedLow && until <= expectedHigh)
    } else {
        check("attempts lockedUntil set", false)
    }

    // Recording while locked does NOT extend the lockout.
    let lockedUntilBefore = store.lockedUntil(bundleID: bundleID)
    check("attempts failure while locked no retrigger", store.recordFailure(bundleID: bundleID) == false)
    check("attempts lockedUntil unchanged while locked",
          store.lockedUntil(bundleID: bundleID) == lockedUntilBefore)

    // Reset after lock: unlocked, 5 remaining.
    store.reset(bundleID: bundleID)
    check("attempts reset unlocks", store.lockedUntil(bundleID: bundleID) == nil)
    check("attempts reset 5 remaining", store.remainingAttempts(bundleID: bundleID) == 5)

    // Persistence across reload: fail twice, new store on the
    // same dir sees 3 remaining.
    _ = store.recordFailure(bundleID: bundleID)
    _ = store.recordFailure(bundleID: bundleID)
    let reloaded = BruUnlockCodeAttemptStore(directory: dir)
    check("attempts persist across reload", reloaded.remainingAttempts(bundleID: bundleID) == 3)
    check("attempts reload not locked", reloaded.lockedUntil(bundleID: bundleID) == nil)

    // Other apps are independent.
    check("attempts other app unaffected", reloaded.remainingAttempts(bundleID: "com.test.other") == 5)

    // Tolerant load: bad JSON -> empty, never a crash.
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? Data("not json".utf8).write(to: dir.appendingPathComponent("unlock-code-attempts.json"))
    check("attempts bad JSON loads empty",
          BruUnlockCodeAttemptStore(directory: dir).remainingAttempts(bundleID: bundleID) == 5)

    // The attempts file never contains a code.
    let dir2 = tempDir("nocode")
    defer { try? FileManager.default.removeItem(at: dir2) }
    let store2 = BruUnlockCodeAttemptStore(directory: dir2)
    _ = store2.recordFailure(bundleID: bundleID)
    let written = (try? String(contentsOf: store2.fileURL, encoding: .utf8)) ?? ""
    check("attempts file has content", !written.isEmpty)
    check("attempts file has no code", !written.contains("TEST-CODE-1234"))
    check("attempts file has no code word", !written.lowercased().contains("code"))
}

// MARK: - Expired lockout clears itself

do {
    let dir = tempDir("expired")
    defer { try? FileManager.default.removeItem(at: dir) }
    let bundleID = "com.test.app"
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // Fixture: a lockout that ended an hour ago, with 5 failures.
    // Written with JSONEncoder so the date uses the same
    // encoding the store itself reads back.
    let fixtureState = BruUnlockCodeAttemptState(
        failures: 5, lockedUntil: Date().addingTimeInterval(-3600))
    if let fixtureData = try? JSONEncoder().encode([bundleID: fixtureState]) {
        try? fixtureData.write(to: dir.appendingPathComponent("unlock-code-attempts.json"))
    }
    let store = BruUnlockCodeAttemptStore(directory: dir)
    check("expired lockout unlocked", store.lockedUntil(bundleID: bundleID) == nil)
    check("expired lockout failures reset", store.remainingAttempts(bundleID: bundleID) == 5)
    check("expired lockout entry removed", store.attempts[bundleID] == nil)
    // And the cleared state persists to disk.
    let reloaded = BruUnlockCodeAttemptStore(directory: dir)
    check("expired lockout cleared on disk", reloaded.attempts[bundleID] == nil)
}

// MARK: - Session discard

do {
    var session = BruUnlockCodeSession()
    check("unlock session starts nil", session.code == nil)
    session.set("TEST-CODE-1234")
    check("unlock session holds code", session.code == "TEST-CODE-1234")
    session.discard()
    check("unlock session discard wipes (success path)", session.code == nil)
    session.set("TEST-CODE-1234")
    session.discard()
    check("unlock session discard wipes (failure path)", session.code == nil)
    session.set(nil)
    check("unlock session set nil", session.code == nil)
}

// MARK: - Purchase record never contains the full code

do {
    let purchase = BruPurchase(
        bundleID: "com.test.app", appName: "Test App", amount: 2.99, currency: "USD",
        paymentType: .url, receiptReference: bruCodeReceiptReference("TEST-CODE-1234"),
        verification: .developerConfirmed, date: Date(timeIntervalSince1970: 1_700_000_000),
        sourceID: "src-paid")
    let encoded = try? JSONEncoder().encode(purchase)
    if let encoded, let json = String(data: encoded, encoding: .utf8) {
        check("purchase JSON has last-4 reference", json.contains("code:…1234"))
        check("purchase JSON has no full code", !json.contains("TEST-CODE-1234"))
        check("purchase JSON has no code prefix", !json.contains("TEST-CODE"))
    } else {
        check("purchase encodes", false)
    }
}

// MARK: - Verification decision reuse

do {
    check("verify paid true", bruPaymentVerificationConfirmed(data: data("{\"paid\": true}"), statusCode: 200))
    check("verify paid false", !bruPaymentVerificationConfirmed(data: data("{\"paid\": false}"), statusCode: 200))
}

print("PASS \(passed)/\(total)")
if failed > 0 {
    print("FAILED \(failed) checks")
    exit(1)
}
    }
}

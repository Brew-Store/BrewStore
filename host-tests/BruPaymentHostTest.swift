// BruPaymentHostTest.swift
//
// BrewStore v1.0.6 host test — paid apps: price parsing per
// format, button-label logic, purchase-store state transitions,
// wipe verification, and the BruApp Codable regression (old
// sources.json without payment keys must still decode).
// Run: swiftc BruModelsHostStub.swift
//        ../Sources/BrewStore/Sources/BrewPayment.swift
//        ../Sources/BrewStore/Sources/BrewSourceParser.swift
//        ../Sources/BrewStore/Sources/BrewAPTParser.swift
//        BruPaymentHostTest.swift -o /tmp/bru-payment-test
//        && /tmp/bru-payment-test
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

func app(name: String = "Test App", bundleID: String = "com.test.app",
         price: Double? = nil, currency: String? = nil,
         paymentType: BruPaymentType? = nil,
         paymentURL: URL? = nil, patreonURL: URL? = nil) -> BruApp {
    BruApp(name: name, bundleID: bundleID, price: price, currency: currency,
           paymentType: paymentType, paymentURL: paymentURL, patreonURL: patreonURL)
}

// MARK: - Fixtures

let nativePaidJSON = """
{
  "bruStoreVersion": 1,
  "name": "Paid Repo",
  "identifier": "store.paid.test",
  "apps": [
    {
      "name": "Priced URL App",
      "bundleID": "com.test.pricedurl",
      "version": "1.0",
      "downloadURL": "https://example.com/priced.ipa",
      "price": 2.99,
      "currency": "USD",
      "paymentType": "url",
      "paymentURL": "https://pay.example.com/checkout",
      "paymentVerificationURL": "https://example.com/verify"
    },
    {
      "name": "Priced In-App App",
      "bundleID": "com.test.pricedinapp",
      "version": "1.0",
      "downloadURL": "https://example.com/inapp.ipa",
      "price": "4.99",
      "currency": "EUR",
      "paymentType": "in-app",
      "paymentURL": "https://checkout.stripe.com/pay/test"
    },
    {
      "name": "Priced Patreon App",
      "bundleID": "com.test.pricedpatreon",
      "version": "1.0",
      "downloadURL": "https://example.com/patreon.ipa",
      "price": 5,
      "currency": "GBP",
      "paymentType": "patreon",
      "patreonURL": "https://www.patreon.com/creator"
    },
    {
      "name": "Paid No Price",
      "bundleID": "com.test.noprice",
      "version": "1.0",
      "downloadURL": "https://example.com/noprice.ipa",
      "paymentType": "url",
      "paymentURL": "https://pay.example.com/checkout"
    },
    {
      "name": "Free App",
      "bundleID": "com.test.free",
      "version": "1.0",
      "downloadURL": "https://example.com/free.ipa"
    },
    {
      "name": "Unknown Route",
      "bundleID": "com.test.unknownroute",
      "version": "1.0",
      "downloadURL": "https://example.com/unknown.ipa",
      "paymentType": "bitcoin",
      "paymentURL": "https://pay.example.com/checkout"
    },
    {
      "name": "Relative Pay URL",
      "bundleID": "com.test.relativepay",
      "version": "1.0",
      "downloadURL": "https://example.com/relative.ipa",
      "price": 1.5,
      "paymentType": "url",
      "paymentURL": "/pay/checkout"
    }
  ]
}
"""

let altStorePatreonJSON = """
{
  "name": "Alt Patreon Repo",
  "identifier": "com.alt.patreon",
  "patreonURL": "https://www.patreon.com/creator",
  "apps": [
    {
      "name": "Pledge App",
      "bundleIdentifier": "com.alt.pledge",
      "version": "2.0",
      "downloadURL": "https://example.com/pledge.ipa",
      "patreon": { "pledge": 3, "currency": "EUR", "benefit": "90zyx87", "tiers": ["12abc34"] }
    },
    {
      "name": "Pledge No Amount",
      "bundleIdentifier": "com.alt.pledgenoamount",
      "version": "2.0",
      "downloadURL": "https://example.com/pledgenoamount.ipa",
      "patreon": { "benefit": "90zyx87" }
    },
    {
      "name": "No Patreon Object",
      "bundleIdentifier": "com.alt.nopatreon",
      "version": "2.0",
      "downloadURL": "https://example.com/nopatreon.ipa"
    }
  ]
}
"""

let scarletJSON = """
{
  "META": { "repoName": "Scarlet Repo", "repoIcon": "https://example.com/scarlet.png" },
  "Tweaked": [
    { "name": "Scarlet App", "version": "4.0",
      "down": "https://example.com/scarlet.ipa", "dev": "Scarlet Dev",
      "icon": "https://example.com/scarlet.png", "category": "Games",
      "bundleID": "com.scarlet.app" }
  ]
}
"""

let esignArrayJSON = """
[
  { "name": "ESign App", "bundleIdentifier": "com.esign.app",
    "version": "5.0", "downloadURL": "https://example.com/esign.ipa" }
]
"""

let aptPackages = """
Package: com.test.aptapp
Name: APT App
Version: 1.0
Description: An APT app
Filename: pool/aptapp_1.0.ipa
Size: 1234
Section: Games
Author: APT Dev

"""

@main struct BruPaymentHostTestMain {
    static func main() {

// MARK: - Native priced apps

do {
    let r = BruSourceParser.parse(data: data(nativePaidJSON),
                                  sourceURL: URL(string: "https://example.com/repo.json"),
                                  sourceID: "src-paid", sourceName: "Paid Repo")
    check("native format", r.format == .bruStore)
    check("native app count", r.apps.count == 7)

    let urlApp = r.apps[0]
    check("native url price", urlApp.price == 2.99)
    check("native url currency", urlApp.currency == "USD")
    check("native url type", urlApp.paymentType == .url)
    check("native url paymentURL", urlApp.paymentURL?.absoluteString == "https://pay.example.com/checkout")
    check("native url verificationURL", urlApp.paymentVerificationURL?.absoluteString == "https://example.com/verify")
    check("native url isPaid", urlApp.isPaid)
    check("native url priceText", urlApp.priceText == "$2.99")
    check("native url label", payButtonLabel(for: urlApp, isPurchased: false) == "$2.99")

    let inApp = r.apps[1]
    check("native in-app price from string", inApp.price == 4.99)
    check("native in-app currency", inApp.currency == "EUR")
    check("native in-app type", inApp.paymentType == .inApp)
    check("native in-app priceText", inApp.priceText == "€4.99")
    check("native in-app label", payButtonLabel(for: inApp, isPurchased: false) == "€4.99")

    let patreon = r.apps[2]
    check("native patreon price", patreon.price == 5)
    check("native patreon currency", patreon.currency == "GBP")
    check("native patreon type", patreon.paymentType == .patreon)
    check("native patreon priceText", patreon.priceText == "£5.00/mo")
    check("native patreon label", payButtonLabel(for: patreon, isPurchased: false) == "£5.00/mo")

    let noPrice = r.apps[3]
    check("native paid-no-price isPaid", noPrice.isPaid)
    check("native paid-no-price price nil", noPrice.price == nil)
    check("native paid-no-price priceText nil", noPrice.priceText == nil)
    check("native paid-no-price label Pay", payButtonLabel(for: noPrice, isPurchased: false) == "Pay")

    let free = r.apps[4]
    check("native free not paid", !free.isPaid)
    check("native free fields nil", free.price == nil && free.paymentType == nil
        && free.paymentURL == nil && free.patreonURL == nil && free.paymentVerificationURL == nil)
    check("native free label nil (Get)", payButtonLabel(for: free, isPurchased: false) == nil)

    let unknown = r.apps[5]
    check("unknown paymentType nil no crash", unknown.paymentType == nil)
    check("unknown paymentType not paid", !unknown.isPaid)
    check("unknown paymentType label nil (Get)", payButtonLabel(for: unknown, isPurchased: false) == nil)

    let relative = r.apps[6]
    check("relative paymentURL resolves", relative.paymentURL?.absoluteString == "https://example.com/pay/checkout")
    check("relative price", relative.price == 1.5)
}

// MARK: - AltStore Patreon

do {
    let r = BruSourceParser.parse(data: data(altStorePatreonJSON), sourceURL: nil,
                                  sourceID: "src-alt", sourceName: "Alt Patreon Repo")
    check("alt format", r.format == .altStore)
    check("alt app count", r.apps.count == 3)

    let pledge = r.apps[0]
    check("alt pledge price", pledge.price == 3)
    check("alt pledge currency", pledge.currency == "EUR")
    check("alt pledge type patreon", pledge.paymentType == .patreon)
    check("alt pledge patreonURL from source", pledge.patreonURL?.absoluteString == "https://www.patreon.com/creator")
    check("alt pledge priceText /mo", pledge.priceText == "€3.00/mo")
    check("alt pledge label /mo", payButtonLabel(for: pledge, isPurchased: false) == "€3.00/mo")

    let noAmount = r.apps[1]
    check("alt patreon no pledge type", noAmount.paymentType == .patreon)
    check("alt patreon no pledge price nil", noAmount.price == nil)
    check("alt patreon no pledge isPaid", noAmount.isPaid)
    check("alt patreon no pledge label Pay", payButtonLabel(for: noAmount, isPurchased: false) == "Pay")
    check("alt patreon no pledge fallback URL", noAmount.patreonURL?.absoluteString == "https://www.patreon.com/creator")

    let none = r.apps[2]
    check("alt bare patreonURL is not a price", !none.isPaid)
    check("alt bare patreonURL no type", none.paymentType == nil)
    check("alt bare patreonURL label nil (Get)", payButtonLabel(for: none, isPurchased: false) == nil)
}

// MARK: - Formats with no payment field stay Get-only

do {
    let scarlet = BruSourceParser.parse(data: data(scarletJSON), sourceURL: nil,
                                        sourceID: "src-scarlet", sourceName: "Scarlet")
    check("scarlet format", scarlet.format == .scarlet)
    check("scarlet app count", scarlet.apps.count == 1)
    check("scarlet no payment", scarlet.apps[0].price == nil && scarlet.apps[0].paymentType == nil
        && !scarlet.apps[0].isPaid)
    check("scarlet label nil (Get)", payButtonLabel(for: scarlet.apps[0], isPurchased: false) == nil)

    let esign = BruSourceParser.parse(data: data(esignArrayJSON), sourceURL: nil,
                                      sourceID: "src-esign", sourceName: "ESign")
    check("esign app count", esign.apps.count == 1)
    check("esign no payment", esign.apps[0].price == nil && esign.apps[0].paymentType == nil
        && !esign.apps[0].isPaid)
    check("esign label nil (Get)", payButtonLabel(for: esign.apps[0], isPurchased: false) == nil)

    let apt = BruAPTParser.parsePackages(aptPackages, baseURL: URL(string: "https://example.com/")!,
                                         sourceID: "src-apt", sourceName: "APT")
    check("apt app count", apt.apps.count == 1)
    check("apt no payment", apt.apps[0].price == nil && apt.apps[0].paymentType == nil
        && !apt.apps[0].isPaid)
    check("apt label nil (Get)", payButtonLabel(for: apt.apps[0], isPurchased: false) == nil)
}

// MARK: - priceValue helper

do {
    check("priceValue NSNumber", priceValue(from: ["price": NSNumber(value: 2.99)]) == 2.99)
    check("priceValue numeric string", priceValue(from: ["price": "2.99"]) == 2.99)
    check("priceValue int", priceValue(from: ["price": NSNumber(value: 5)]) == 5)
    check("priceValue garbage nil", priceValue(from: ["price": "free"]) == nil)
    check("priceValue missing nil", priceValue(from: [:]) == nil)
    check("priceValue pledge key", priceValue(from: ["pledge": NSNumber(value: 3)], keys: ["pledge"]) == 3)
}

// MARK: - Button-label logic (direct)

do {
    check("label purchased is nil (Get)", payButtonLabel(for: app(price: 2.99, paymentType: .url), isPurchased: true) == nil)
    check("label free purchased nil", payButtonLabel(for: app(), isPurchased: true) == nil)
    check("label price only (no type) shows amount", payButtonLabel(for: app(price: 1.99, currency: "USD"), isPurchased: false) == "$1.99")
    check("label zero price is free", payButtonLabel(for: app(price: 0), isPurchased: false) == nil)
    check("label zero price not paid", !app(price: 0).isPaid)
}

// MARK: - Verification copy honesty

do {
    check("userConfirmed copy has no verified",
          !BruPaymentVerification.userConfirmed.displayText.lowercased().contains("verified"))
    check("developerConfirmed copy has no verified",
          !BruPaymentVerification.developerConfirmed.displayText.lowercased().contains("verified"))
    check("processorConfirmed names processor",
          BruPaymentVerification.processorConfirmed.displayText.lowercased().contains("processor"))
}

// MARK: - Developer verification endpoint decision

do {
    check("verify paid true", bruPaymentVerificationConfirmed(data: data("{\"paid\": true}"), statusCode: 200))
    check("verify verified true", bruPaymentVerificationConfirmed(data: data("{\"verified\": true}"), statusCode: 200))
    check("verify success true", bruPaymentVerificationConfirmed(data: data("{\"success\": true}"), statusCode: 201))
    check("verify paid false", !bruPaymentVerificationConfirmed(data: data("{\"paid\": false}"), statusCode: 200))
    check("verify no flag", !bruPaymentVerificationConfirmed(data: data("{\"ok\": true}"), statusCode: 200))
    check("verify non-2xx", !bruPaymentVerificationConfirmed(data: data("{\"paid\": true}"), statusCode: 404))
    check("verify garbage JSON", !bruPaymentVerificationConfirmed(data: data("not json"), statusCode: 200))
}

// MARK: - Payment-result redirect parsing

do {
    let success = bruParsePaymentResult(url: URL(string: "brewstore://payment-result?status=success&session_id=cs_test_abc")!)
    check("redirect success", success?.status == "success")
    check("redirect session id", success?.sessionID == "cs_test_abc")
    let cancelled = bruParsePaymentResult(url: URL(string: "brewstore://payment-result?status=cancelled")!)
    check("redirect cancelled", cancelled?.status == "cancelled")
    check("redirect cancelled no session", cancelled?.sessionID == nil)
    check("redirect other URL nil", bruParsePaymentResult(url: URL(string: "https://example.com/")!) == nil)
    check("redirect wrong scheme nil", bruParsePaymentResult(url: URL(string: "http://payment-result?status=success")!) == nil)
    check("redirect no status nil", bruParsePaymentResult(url: URL(string: "brewstore://payment-result?session_id=x")!) == nil)
}

// MARK: - Purchase store: state transitions

do {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bru-payment-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = BruPurchaseStore(directory: dir)
    check("store starts empty", !store.isPurchased(bundleID: "com.test.app"))
    check("store purchase(for:) nil", store.purchase(for: "com.test.app") == nil)

    let purchase = BruPurchase(
        bundleID: "com.test.app", appName: "Test App", amount: 2.99, currency: "USD",
        paymentType: .url, receiptReference: "cs_test_abc",
        verification: .processorConfirmed, date: Date(timeIntervalSince1970: 1_700_000_000),
        sourceID: "src-paid")
    store.record(purchase)
    check("record -> isPurchased", store.isPurchased(bundleID: "com.test.app"))
    check("record -> purchase(for:)", store.purchase(for: "com.test.app") == purchase)

    // Second record for the same app upserts, never duplicates.
    var updated = purchase
    updated.amount = 3.99
    store.record(updated)
    check("upsert no duplicate", store.purchases.count == 1)
    check("upsert replaces amount", store.purchase(for: "com.test.app")?.amount == 3.99)

    // Pure upsert helper, no disk.
    let upserted = BruPurchaseStore.upsert(purchase, into: [])
    check("static upsert inserts", upserted.count == 1)
    check("static upsert dedupes", BruPurchaseStore.upsert(purchase, into: upserted).count == 1)

    // Purchase persists across a store reload from disk — and
    // the store is independent of any library record: reloading
    // with no library involvement keeps the purchase.
    let reloaded = BruPurchaseStore(directory: dir)
    check("purchase survives reload", reloaded.isPurchased(bundleID: "com.test.app"))
    check("reloaded purchase matches", reloaded.purchase(for: "com.test.app") == updated)

    // Explicit delete only.
    reloaded.remove(bundleID: "com.test.app")
    check("remove clears", !reloaded.isPurchased(bundleID: "com.test.app"))
    check("remove persists", !BruPurchaseStore(directory: dir).isPurchased(bundleID: "com.test.app"))

    // Tolerant load: bad JSON -> empty, never a crash.
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? Data("not json".utf8).write(to: dir.appendingPathComponent("purchases.json"))
    check("bad JSON loads empty", BruPurchaseStore(directory: dir).purchases.isEmpty)
}

// MARK: - Wipe verification

do {
    // Ephemeral session: set a receipt reference, discard,
    // assert nothing remains — after finish AND after cancel
    // (both paths call discard()).
    var session = BruPaymentSession()
    session.setReceiptReference("cs_test_abc")
    check("session holds reference", session.receiptReference == "cs_test_abc")
    session.discard()
    check("session discard wipes (finish)", session.receiptReference == nil)
    session.setReceiptReference("cs_test_xyz")
    session.discard()
    check("session discard wipes (cancel)", session.receiptReference == nil)

    // Persisted store: a fake card number exists ONLY in memory
    // and is never handed to the store. The written
    // purchases.json must contain no PAN-like run, no
    // expiry/CVV strings, and only the allowed keys.
    let fakePAN = "4111111111111111" // NEVER written; memory only
    let fakeExpiry = "12/28"        // NEVER written; memory only
    let fakeCVV = "cvv987"          // NEVER written; memory only
    _ = fakePAN; _ = fakeExpiry; _ = fakeCVV

    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("bru-payment-wipe-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = BruPurchaseStore(directory: dir)
    store.record(BruPurchase(
        bundleID: "com.test.app", appName: "Test App", amount: 2.99, currency: "USD",
        paymentType: .url, receiptReference: "cs_test_abc",
        verification: .processorConfirmed, date: Date(timeIntervalSince1970: 1_700_000_000),
        sourceID: "src-paid"))
    let written = (try? String(contentsOf: store.fileURL, encoding: .utf8)) ?? ""
    check("persisted JSON has content", !written.isEmpty)
    check("persisted JSON has no PAN", !written.contains(fakePAN))
    check("persisted JSON has no expiry", !written.contains(fakeExpiry))
    check("persisted JSON has no CVV", !written.contains(fakeCVV))
    let panRun = try? NSRegularExpression(pattern: "\\d{13,19}")
    let panMatches = panRun?.numberOfMatches(in: written, range: NSRange(written.startIndex..., in: written)) ?? -1
    check("persisted JSON has no PAN-like digit run", panMatches == 0)
    check("persisted JSON has no card words",
          !written.lowercased().contains("card") && !written.lowercased().contains("cvv")
          && !written.lowercased().contains("expiry") && !written.lowercased().contains("pan"))

    // Only the allowed keys, by construction.
    if let jsonData = written.data(using: .utf8),
       let parsed = try? JSONSerialization.jsonObject(with: jsonData) as? [[String: Any]],
       let first = parsed.first {
        check("persisted keys exactly allowed", Set(first.keys) == BruPurchase.persistedKeys)
    } else {
        check("persisted JSON parses as array", false)
    }

    // BruPurchase JSON itself carries no card fields.
    let encoded = try? JSONEncoder().encode(BruPurchase(
        bundleID: "com.test.app", appName: "Test App", amount: 2.99, currency: "USD",
        paymentType: .inApp, receiptReference: "cs_test_abc",
        verification: .userConfirmed, date: Date(timeIntervalSince1970: 1_700_000_000),
        sourceID: "src-paid"))
    if let encoded,
       let parsed = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] {
        check("BruPurchase JSON keys exactly allowed", Set(parsed.keys) == BruPurchase.persistedKeys)
    } else {
        check("BruPurchase encodes", false)
    }
}

// MARK: - Codable regression (old sources.json)

do {
    // v1.0.5-era app JSON: no payment keys at all.
    let oldJSON = """
    {
      "id": "com.test.old@1.0",
      "name": "Old App",
      "bundleID": "com.test.old",
      "developerName": "Old Dev",
      "version": "1.0",
      "versionDescription": "Old notes",
      "downloadURL": "https://example.com/old.ipa",
      "screenshots": [],
      "subtitle": "",
      "category": "",
      "minimumOSVersion": "",
      "sourceID": "src-old",
      "sourceName": "Old Repo"
    }
    """
    let decoded = try? JSONDecoder().decode(BruApp.self, from: data(oldJSON))
    check("old JSON decodes", decoded != nil)
    check("old JSON payment nil", decoded?.price == nil && decoded?.paymentType == nil
        && decoded?.paymentURL == nil && decoded?.patreonURL == nil
        && decoded?.paymentVerificationURL == nil)
    check("old JSON not paid", decoded?.isPaid == false)

    // Unknown paymentType string decodes to nil, not a throw.
    let unknownTypeJSON = """
    {
      "name": "Weird App",
      "bundleID": "com.test.weird",
      "version": "1.0",
      "paymentType": "bitcoin",
      "price": 9.99,
      "screenshots": []
    }
    """
    let weird = try? JSONDecoder().decode(BruApp.self, from: data(unknownTypeJSON))
    check("unknown paymentType JSON decodes", weird != nil)
    check("unknown paymentType JSON nil", weird?.paymentType == nil)
    check("unknown paymentType JSON keeps price", weird?.price == 9.99)

    // Round-trip with payment fields set.
    let paid = app(name: "Round Trip", bundleID: "com.test.roundtrip",
                   price: 2.99, currency: "USD", paymentType: .url,
                   paymentURL: URL(string: "https://pay.example.com/checkout"))
    if let encoded = try? JSONEncoder().encode(paid),
       let roundTripped = try? JSONDecoder().decode(BruApp.self, from: encoded) {
        check("round-trip equal", roundTripped == paid)
    } else {
        check("round-trip encodes/decodes", false)
    }

    // Memberwise init still exists (the extension init must not
    // have suppressed it — the v1.0.4 BruSigningOptions lesson).
    let manual = BruApp(name: "Manual", bundleID: "com.test.manual")
    check("memberwise init works", manual.name == "Manual" && manual.price == nil)
}

print("PASS \(passed)/\(total)")
if failed > 0 {
    print("FAILED \(failed) checks")
    exit(1)
}
    }
}

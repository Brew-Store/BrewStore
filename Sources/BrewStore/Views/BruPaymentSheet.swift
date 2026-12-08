// BruPaymentSheet.swift
//
// BrewStore v1.0.6 — payment sheet, in-app checkout web view, and
// the shared Get / Pay button used by Today (row + detail sheet)
// and the source detail page. All three Get-button sites behave
// identically because they all render `BruGetPayButton`.
//
// v1.0.10 — unlock codes for the browser payment route: when the
// source provides a `paymentVerificationURL`, the sheet checks a
// one-time code with the developer's server instead of taking the
// user's word for it. The code is never stored and is discarded
// after the check, success or failure.
//
// HONESTY (do not weaken this copy): for the external-URL route
// BrewStore cannot see whether a payment happened. The sheet says
// so in plain words and never shows a "verified" state for that
// route. Only the in-app route's processor success redirect
// counts as processor-confirmed — and, since v1.3.1, a Patreon
// pledge confirmed by Patreon's own API counts as
// Patreon-verified. Patreon login is mandatory for Patreon apps:
// the trust fallback is gone for them. The Pay gate is voluntary,
// not DRM — the IPA downloadURL is public in the source JSON.
//
// SECURITY: no card data ever touches this code. The in-app route
// loads the processor's own hosted checkout page in a WKWebView;
// card entry happens entirely on the processor's page. On dismiss
// (success OR cancel) the web view's data is wiped and the
// ephemeral session is discarded. No custom card form exists.

import SwiftUI
import WebKit

// MARK: - Shared Get / Pay button

/// One button for all three Get-button sites. Free apps and
/// already-purchased apps show Get (which starts the existing
/// download); paid-and-unpurchased apps show the price (or
/// "Pay") and present the payment sheet. Tapping Pay never
/// downloads directly — `onDownload` runs only from the sheet's
/// `onPaid`, after a purchase was recorded.
struct BruGetPayButton: View {
    let app: BruApp
    let isPurchased: Bool
    var prominent: Bool = false
    let onDownload: () -> Void

    @State private var showingPayment = false

    var body: some View {
        Group {
            if let payLabel = payButtonLabel(for: app, isPurchased: isPurchased) {
                payButton(label: payLabel)
            } else {
                getButton
            }
        }
        .sheet(isPresented: $showingPayment) {
            BruPaymentSheet(app: app, onPaid: { onDownload() }, onCancel: {})
        }
    }

    @ViewBuilder
    private func payButton(label: String) -> some View {
        if prominent {
            Button { showingPayment = true } label: {
                Label(label, systemImage: "creditcard.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(BrewStore.orange)
            .disabled(app.downloadURL == nil)
        } else {
            Button(label) { showingPayment = true }
                .font(.subheadline).bold()
                .padding(.horizontal, 18).padding(.vertical, 6)
                .background(BrewStore.gradient)
                .foregroundColor(.white)
                .cornerRadius(16)
                .disabled(app.downloadURL == nil)
        }
    }

    @ViewBuilder
    private var getButton: some View {
        if prominent {
            Button { onDownload() } label: {
                Label("Get", systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(BrewStore.orange)
            .disabled(app.downloadURL == nil)
        } else {
            Button("Get") { onDownload() }
                .font(.subheadline).bold()
                .padding(.horizontal, 18).padding(.vertical, 6)
                .background(BrewStore.gradient)
                .foregroundColor(.white)
                .cornerRadius(16)
                .disabled(app.downloadURL == nil)
        }
    }
}

// MARK: - Payment sheet

struct BruPaymentSheet: View {
    @EnvironmentObject private var state: BrewStoreState
    @Environment(\.dismiss) private var dismiss

    /// v1.3.1: Patreon login state (shared singleton — Settings
    /// observes the same instance). Patreon apps are gated on
    /// this, never on trust.
    @ObservedObject private var patreon = BruPatreonAuth.shared

    let app: BruApp
    let onPaid: () -> Void
    let onCancel: () -> Void

    private enum Phase {
        case intro
        case awaitingReturn
    }

    @State private var phase: Phase = .intro
    @State private var session = BruPaymentSession()
    @State private var verificationMessage: String?
    @State private var isCheckingVerification = false

    /// v1.3.1: the Patreon pledge check for this sheet. nil
    /// until the first check runs; the sheet re-checks against
    /// the API every time it opens (never trusts the cache).
    @State private var patreonGate: BruPatreonGate?
    @State private var patreonChecking = false

    /// v1.0.10: unlock-code entry for the browser payment route.
    /// The code itself lives only in `codeSession` while a check
    /// is running and is discarded afterwards (success OR
    /// failure); the text field is cleared the moment the code
    /// moves into the session. `attemptStore` caps guessing at
    /// 5 failed attempts per app, then a 15-minute cooldown.
    @State private var unlockCodeText = ""
    @State private var codeSession = BruUnlockCodeSession()
    @State private var attemptStore = BruUnlockCodeAttemptStore(directory: BruPaths.rootURL)
    /// When this sheet entered the awaiting-return phase. A code
    /// arriving by redirect is only consumed if it arrived at or
    /// after this moment — a stale code from an earlier payment
    /// for a different app must never be verified here.
    @State private var awaitingReturnSince: Date?

    /// The checkout URL for this app's route. Patreon apps open
    /// the creator/membership URL the source provides (a tier
    /// checkout URL is never built — the source's patreonURL is
    /// the link, per the AltStore spec).
    private var checkoutURL: URL? {
        switch app.paymentType {
        case .inApp, .url: return app.paymentURL
        case .patreon: return app.patreonURL
        case nil: return app.paymentURL ?? app.patreonURL
        }
    }

    private var priceLine: String {
        if let text = app.priceText {
            return app.paymentType == .patreon ? "\(text) per month" : text
        }
        return "Pay"
    }

    private var routeExplanation: String {
        switch app.paymentType {
        case .inApp:
            return "You'll pay on the payment processor's checkout page, inside BrewStore. Your card details go only to the processor — BrewStore never sees them."
        case .patreon:
            return "This is a monthly pledge. You'll join on Patreon, outside BrewStore. BrewStore checks your pledge with Patreon after you log in — login is required, and the app unlocks only for an active pledge to this creator."
        case .url, nil:
            return "You'll pay on the developer's checkout page, outside BrewStore."
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    Text(routeExplanation)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    honestyNote
                    switch phase {
                    case .intro:
                        introContent
                    case .awaitingReturn:
                        confirmationContent
                    }
                }
                .padding()
            }
            .navigationTitle("Purchase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancel() }
                }
            }
            .onDisappear { wipe() }
            // v1.3.1 build 28: the Patreon check has ONE trigger,
            // here on the sheet root. The old .task modifiers lived
            // on patreonContent branches that disappear when the
            // check starts (patreonChecking flips), so SwiftUI
            // cancelled the check mid-flight and every first
            // attempt surfaced a bogus "couldn't reach Patreon"
            // error — while the "Try again" button's plain Task
            // (tied to no view) always succeeded. The root task
            // fires once on appear (app.id never changes) and is
            // never cancelled by its own state change.
            .task(id: app.id) { await checkPatreonPledge() }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            BruAppIconView(remoteIconURL: app.iconURL, name: app.name, size: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.title3).bold().lineLimit(2)
                Text(app.developerName).font(.subheadline).foregroundColor(.secondary)
                Text(priceLine)
                    .font(.headline)
                    .foregroundColor(BrewStore.orange)
            }
            Spacer()
        }
    }

    /// The honesty copy — shown on every payment, every route.
    /// v1.0.10: when the developer provides a verification
    /// endpoint the sheet checks a one-time unlock code instead
    /// of taking the user's word for it — but the download link
    /// is still public in the source, so the code stops casual
    /// bypasses; it isn't copy protection.
    private var honestyNote: some View {
        Text(honestyNoteText)
            .font(.subheadline)
            .foregroundColor(.secondary)
            .padding()
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(12)
    }

    private var honestyNoteText: String {
        // v1.3.1: Patreon apps are verified by Patreon's own
        // API — the old "BrewStore can't see whether a payment
        // happened" line is no longer true for them, and the
        // trust flow it described is gone for Patreon apps.
        if app.paymentType == .patreon {
            return "Patreon login is required for Patreon apps. BrewStore checks your pledge with Patreon — it never takes your word for it. The download link is still public in the source, so this verifies the payment; it isn't copy protection."
        }
        if app.paymentVerificationURL != nil {
            return "This app checks a one-time unlock code with the developer's server. BrewStore never stores the code. The download link is still public in the source, so the code stops casual bypasses — it isn't copy protection."
        }
        return "BrewStore can't see whether a payment happened. The download link is public in the source — paying is on trust, and BrewStore never claims a payment is verified unless the payment processor itself confirmed it."
    }

    /// Remaining code attempts for this app (5 max). Zero means
    /// locked out until `lockedUntil` passes.
    private var codeAttemptsLeft: Int {
        attemptStore.remainingAttempts(bundleID: app.bundleID)
    }

    private var isCodeLockedOut: Bool {
        attemptStore.lockedUntil(bundleID: app.bundleID) != nil
    }

    // MARK: - Intro

    @ViewBuilder
    private var introContent: some View {
        // v1.3.1: Patreon apps NEVER reach the branches below —
        // no checkout link to open, no trust confirmation. The
        // only way in is a verified pledge (see patreonContent).
        if app.paymentType == .patreon {
            patreonContent
        } else if app.paymentType == .inApp, let url = checkoutURL {
            BruCheckoutWebView(url: url, onResult: handleCheckoutResult)
                .frame(height: 420)
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1))
            Text("Closing this sheet without a successful payment leaves the app unpaid — the Pay button stays.")
                .font(.caption)
                .foregroundColor(.secondary)
            Button("I've finished paying") {
                // Checkouts that don't redirect to the brewstore://
                // scheme fall through to the same user-confirmation
                // flow as the external route (and say so).
                awaitingReturnSince = Date()
                phase = .awaitingReturn
            }
            .buttonStyle(.borderedProminent)
            .tint(BrewStore.orange)
            .frame(maxWidth: .infinity)
        } else if let url = checkoutURL {
            Button("Continue to payment") {
                UIApplication.shared.open(url)
                awaitingReturnSince = Date()
                phase = .awaitingReturn
            }
            .buttonStyle(.borderedProminent)
            .tint(BrewStore.orange)
            .frame(maxWidth: .infinity)
        } else {
            // Paid, but the source gave no checkout link at all:
            // nothing to open — go straight to the confirmation
            // choice (unlock code when the source provides a
            // verification endpoint, otherwise paying is on trust).
            Text("The source didn't provide a payment link for this app.")
                .font(.subheadline)
                .foregroundColor(.secondary)
            confirmationContent
        }
    }

    // MARK: - Patreon (v1.3.1)

    /// The Patreon-only flow. Login is mandatory: there is no
    /// "I paid — download" trust button anywhere in this
    /// branch, and the generic confirmationContent below is
    /// never reached for a Patreon app. The pledge is re-checked
    /// against Patreon's API every time this sheet opens.
    @ViewBuilder
    private var patreonContent: some View {
        if let gate = patreonGate {
            switch gate {
            case .needsLogin:
                VStack(alignment: .leading, spacing: 12) {
                    Text("Log in with Patreon to continue.")
                        .font(.headline)
                    Text(patreon.hasCredentials
                         ? "This app unlocks only for an active Patreon pledge — log in so BrewStore can check yours."
                         : "Add your Patreon Client ID and Client Secret in Settings → Patreon first, then log in.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Button("Log in with Patreon") {
                        wipe()
                        dismiss()
                        state.goToPatreonSettings = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(BrewStore.orange)
                    .frame(maxWidth: .infinity)
                    Button("Not now") { cancel() }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
            case .needsPledge:
                VStack(alignment: .leading, spacing: 12) {
                    Text(patreon.lastPledgeCheckFailed
                         ? "Couldn't reach Patreon."
                         : "No active pledge found.")
                        .font(.headline)
                    Text(patreon.lastPledgeCheckFailed
                         ? "BrewStore couldn't check your pledge — check your connection and try again."
                         : "This app needs an active pledge of \(app.priceText ?? "the listed amount") a month to \(patreonCreatorText). Your Patreon account has no pledge that qualifies.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    if patreon.lastPledgeCheckFailed {
                        Button("Try again") {
                            Task { await checkPatreonPledge() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BrewStore.orange)
                        .frame(maxWidth: .infinity)
                    } else if let url = app.patreonURL {
                        Button("Become a patron") {
                            UIApplication.shared.open(url)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BrewStore.orange)
                        .frame(maxWidth: .infinity)
                        Button("Check again") {
                            Task { await checkPatreonPledge() }
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    }
                    Button("Not now") { cancel() }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
            case .verified(let membership):
                VStack(alignment: .leading, spacing: 12) {
                    Text("Verified pledge")
                        .font(.headline)
                    Text("Patreon confirmed your active pledge to \(patreonCreatorText).")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    if membership.entitledAmountCents > 0 {
                        Text("Pledge: $\(String(format: "%.2f", Double(membership.entitledAmountCents) / 100))/mo")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    Button("Download") {
                        completePurchase(verification: .patreonVerified, receiptReference: nil)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(BrewStore.orange)
                    .frame(maxWidth: .infinity)
                    Button("Not now") { cancel() }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            // No result yet: the check is running, or about to —
            // the root .task fires on appear. No .task here: a
            // task on this branch would cancel itself the moment
            // the check flips patreonChecking (v1.3.1 build 28).
            HStack {
                ProgressView()
                Text("Checking your Patreon pledge…")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
    }

    /// Re-check the pledge against Patreon's API (fresh fetch,
    /// never the session cache). Sets patreonGate; a network
    /// failure lands in .needsPledge with
    /// lastPledgeCheckFailed set, so the sheet offers a retry
    /// instead of unlocking on a failed check. Triggered once by
    /// the root .task (sheet appear) and by the Try again /
    /// Check again buttons; the guard keeps two triggers from
    /// running the check twice at once.
    private func checkPatreonPledge() async {
        guard !patreonChecking else { return }
        patreonChecking = true
        defer { patreonChecking = false }
        patreonGate = await patreon.verifyPledge(for: app)
    }

    /// "patreon.com/creator" for messages, or "this creator"
    /// when the source gave no creator URL.
    private var patreonCreatorText: String {
        guard let url = app.patreonURL,
              let host = url.host, !host.isEmpty else {
            return "this creator"
        }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.isEmpty ? host : "\(host)/\(path)"
    }

    // MARK: - Confirmation (external-URL / in-app fallback)

    /// v1.3.1: Patreon apps NEVER reach this section — their
    /// only path is the verified pledge in patreonContent above.
    /// The trust flow below is for the external-URL route only.

    @ViewBuilder
    private var confirmationContent: some View {
        if app.paymentVerificationURL != nil {
            codeConfirmationContent
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("Did you complete the payment?")
                    .font(.headline)
                if let message = verificationMessage {
                    Text(message)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Button("I paid — download") {
                    completePurchase(verification: .userConfirmed, receiptReference: nil)
                }
                .buttonStyle(.borderedProminent)
                .tint(BrewStore.orange)
                .frame(maxWidth: .infinity)
                Button("Not yet") { cancel() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// v1.0.10: the unlock-code flow, used only when the source
    /// provides a `paymentVerificationURL`. The trust button
    /// ("I paid — download") is GONE in this branch — the
    /// download unlocks only when the developer's server
    /// confirms the code. The no-code "Check with the developer"
    /// button stays as a secondary path (it asks the developer's
    /// server, it is not user trust).
    private var codeConfirmationContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Have an unlock code?")
                .font(.headline)
            Text("After paying, the developer's page shows a one-time unlock code. Enter it here — BrewStore checks it with the developer's server. The code is never stored.")
                .font(.subheadline)
                .foregroundColor(.secondary)
            TextField("Unlock code", text: $unlockCodeText)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .textFieldStyle(.roundedBorder)
                .disabled(isCodeLockedOut || isCheckingVerification)
            Button {
                Task { await verifyUnlockCode(unlockCodeText) }
            } label: {
                HStack {
                    if isCheckingVerification { ProgressView() }
                    Text("Verify code")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(BrewStore.orange)
            .disabled(isCodeLockedOut || isCheckingVerification)
            if isCodeLockedOut {
                Text("Too many wrong codes — try again in 15 minutes.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else if codeAttemptsLeft < 5 && codeAttemptsLeft > 0 {
                Text("\(codeAttemptsLeft) tries left before a 15-minute wait.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            if let message = verificationMessage {
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Button {
                Task { await checkWithDeveloper() }
            } label: {
                HStack {
                    if isCheckingVerification { ProgressView() }
                    Text("Check with the developer")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isCheckingVerification)
            Text("Asks the developer's page whether a payment was recorded. If it doesn't confirm one, you can still enter an unlock code above.")
                .font(.caption)
                .foregroundColor(.secondary)
            Button("Not yet") { cancel() }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
        }
        .onAppear { consumePendingUnlockCode() }
        .onChange(of: state.pendingUnlockCode) { _, _ in consumePendingUnlockCode() }
    }

    /// Consume a code that arrived by browser redirect
    /// (`brewstore://payment-result?...&code=...`) while this
    /// sheet is waiting for the buyer to return. The timestamp
    /// guard stops a stale code — e.g. from an earlier payment
    /// for a different app — being verified against this app.
    /// The pending code is cleared BEFORE verifying, so a
    /// re-render can never verify the same code twice.
    private func consumePendingUnlockCode() {
        guard phase == .awaitingReturn,
              app.paymentVerificationURL != nil,
              let pending = state.pendingUnlockCode,
              pending.bundleID == nil || pending.bundleID == app.bundleID,
              pending.receivedAt >= (awaitingReturnSince ?? .distantPast) else { return }
        state.pendingUnlockCode = nil
        Task { await verifyUnlockCode(pending.code) }
    }

    // MARK: - Verification endpoint

    /// GET the source's `paymentVerificationURL`. A 2xx JSON
    /// `{"paid": true}` (or `verified` / `success`) records
    /// `.developerConfirmed` — "The developer's page confirmed
    /// this purchase", never "verified". Anything else shows the
    /// plain failure line and falls back to user confirmation.
    private func checkWithDeveloper() async {
        guard let url = app.paymentVerificationURL else { return }
        isCheckingVerification = true
        defer { isCheckingVerification = false }
        do {
            let (data, response) = try await BruDownloader.shared.fetchData(from: url)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if bruPaymentVerificationConfirmed(data: data, statusCode: code) {
                verificationMessage = "The developer's page confirmed this purchase."
                completePurchase(verification: .developerConfirmed, receiptReference: nil)
            } else {
                verificationMessage = "The developer's page didn't confirm a payment yet."
            }
        } catch {
            verificationMessage = "The developer's page didn't confirm a payment yet."
        }
    }

    /// v1.0.10: verify a one-time unlock code with the
    /// developer's server. The code lives in `codeSession` only
    /// for the duration of the network call and is discarded by
    /// the defer on success OR failure; the text field is
    /// cleared as soon as the code moves into the session. Only
    /// a server-confirmed code unlocks: a wrong code counts one
    /// of 5 attempts (then a 15-minute lockout), a network
    /// failure counts nothing — it is not a wrong code. The
    /// purchase record stores only a truncated reference (last
    /// 4 chars), never the code.
    private func verifyUnlockCode(_ rawCode: String) async {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard bruIsValidUnlockCode(code) else {
            verificationMessage = "Enter the code from the developer's page."
            return
        }
        guard let endpoint = app.paymentVerificationURL else { return }
        guard let verificationURL = bruVerificationURL(for: endpoint, code: code) else {
            verificationMessage = "The developer's verification page must use HTTPS — this one doesn't, so the code can't be checked."
            return
        }
        guard !isCodeLockedOut else {
            verificationMessage = "Too many wrong codes — try again in 15 minutes."
            return
        }
        codeSession.set(code)
        unlockCodeText = ""
        defer { codeSession.discard() }
        isCheckingVerification = true
        defer { isCheckingVerification = false }
        do {
            let (data, response) = try await BruDownloader.shared.fetchData(from: verificationURL)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            if bruPaymentVerificationConfirmed(data: data, statusCode: statusCode) {
                attemptStore.reset(bundleID: app.bundleID)
                completePurchase(verification: .developerConfirmed,
                                 receiptReference: bruCodeReceiptReference(code))
            } else {
                _ = attemptStore.recordFailure(bundleID: app.bundleID)
                if isCodeLockedOut {
                    verificationMessage = "Too many wrong codes — try again in 15 minutes."
                } else {
                    verificationMessage = "That code didn't work — check it and try again."
                }
            }
        } catch {
            verificationMessage = "Couldn't reach the developer's server — check your connection and try again."
        }
    }

    // MARK: - Checkout result (in-app route)

    /// The processor's redirect is the verification for this
    /// route only: success records `.processorConfirmed` with
    /// the checkout session id as the receipt reference.
    /// Cancelled — or closing the sheet without success — leaves
    /// the app unpaid with no record.
    /// v1.0.10: a success redirect carrying a `code` AND a
    /// developer verification endpoint verifies the code
    /// instead — the code check replaces the processor-confirmed
    /// path in that case. Success without a code (or without an
    /// endpoint) keeps the processor-confirmed path unchanged.
    private func handleCheckoutResult(status: String, sessionID: String?, code: String?) {
        switch status.lowercased() {
        case "success":
            if let code, app.paymentVerificationURL != nil {
                Task { await verifyUnlockCode(code) }
            } else {
                session.setReceiptReference(sessionID)
                completePurchase(verification: .processorConfirmed,
                                 receiptReference: session.receiptReference)
            }
        case "cancelled":
            cancel()
        default:
            break // Still in checkout; ignore.
        }
    }

    // MARK: - Finish / cancel / wipe

    private func completePurchase(verification: BruPaymentVerification,
                                  receiptReference: String?) {
        let purchase = BruPurchase(
            bundleID: app.bundleID,
            appName: app.name,
            amount: app.price,
            currency: app.currency,
            paymentType: app.paymentType ?? .url,
            receiptReference: receiptReference,
            verification: verification,
            date: Date(),
            sourceID: app.sourceID)
        state.recordPurchase(purchase)
        wipe()
        dismiss()
        onPaid()
    }

    private func cancel() {
        wipe()
        dismiss()
        onCancel()
    }

    /// Wipe everything the payment touched: the ephemeral session
    /// (receipt reference only — card data never existed) and the
    /// web view's stored data (cookies, caches, autofill). Runs
    /// on finish AND on cancel, and again on disappear.
    private func wipe() {
        session.discard()
        codeSession.discard()
        unlockCodeText = ""
        BruPaymentWipe.wipeWebData()
    }
}

// MARK: - Web-data wipe

enum BruPaymentWipe {
    static func wipeWebData() {
        WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast) {}
    }
}

// MARK: - In-app checkout web view

/// Processor-hosted checkout in a WKWebView. Card entry happens
/// entirely on the processor's page; BrewStore only watches
/// navigations for the `brewstore://payment-result` redirect the
/// developer configures as the processor's success/cancel URL
/// (see SOURCE-FORMAT.md). The redirect is intercepted and
/// cancelled — it never loads.
struct BruCheckoutWebView: UIViewRepresentable {
    let url: URL
    let onResult: (String, String?, String?) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onResult: onResult)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onResult: (String, String?, String?) -> Void

        init(onResult: @escaping (String, String?, String?) -> Void) {
            self.onResult = onResult
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url,
               let result = bruParsePaymentResult(url: url) {
                decisionHandler(.cancel)
                onResult(result.status, result.sessionID, result.code)
                return
            }
            decisionHandler(.allow)
        }
    }
}

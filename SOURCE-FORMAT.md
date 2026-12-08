# BrewStore Source Format

BrewStore v1.0.0 — the native JSON format for BrewStore sources, plus
the compatibility table for every other repo format BrewStore reads.
Paid apps arrived in v1.0.6 (see [Paid apps](#paid-apps) below).

A BrewStore source is one JSON file served over HTTPS. The presence of
`"bruStoreVersion"` at the root marks the document as a native
BrewStore source. BrewStore detects the format on its own: JSON is
tried first, then APT (`Release` / `Packages`) for Cydia and Sileo
repos.

Example repo URL:
`https://example.com/repo.json`

## Full example

```json
{
  "bruStoreVersion": 1,
  "name": "My Repo",
  "identifier": "com.example.myrepo",
  "subtitle": "A few favourite apps",
  "iconURL": "https://example.com/repo-icon.png",
  "apps": [
    {
      "name": "Example App",
      "bundleID": "com.example.app",
      "version": "1.2.3",
      "versionDate": "2026-12-01T00:00:00Z",
      "versionDescription": "What changed in this version.",
      "downloadURL": "https://example.com/app-1.2.3.ipa",
      "iconURL": "https://example.com/icon.png",
      "subtitle": "A short tagline",
      "description": "What the app does, in full.",
      "category": "Utilities",
      "size": 12345678,
      "minimumOSVersion": "16.0",
      "screenshots": [
        "https://example.com/shot1.png",
        "https://example.com/shot2.png"
      ]
    }
  ],
  "tweaks": [
    {
      "name": "Example Tweak",
      "bundleID": "com.example.tweak",
      "version": "1.0.0",
      "downloadURL": "https://example.com/tweak-1.0.0.dylib",
      "description": "What the tweak does.",
      "type": "dylib",
      "category": "Tweaks",
      "size": 12345
    }
  ]
}
```

## Field tables

### Source (root)

| Field | Required | Default | Notes |
|---|---|---|---|
| `bruStoreVersion` | Yes (for native) | — | `1`. Marks the document as BrewStore native. |
| `name` | Yes | URL string | Display name shown in the Sources tab. |
| `identifier` | No | source ID | Reverse-domain id, e.g. `com.example.myrepo`. |
| `subtitle` | No | `""` | One-line description. |
| `iconURL` | No | none | Repo icon. |
| `apps` | No | `[]` | App entries (see below). |
| `tweaks` | No | `[]` | Tweak entries (see below). |

### App

| Field | Required | Default | Notes |
|---|---|---|---|
| `name` | Yes | — | Display name. |
| `bundleID` | Yes | — | e.g. `com.example.app`. |
| `version` | Yes | — | e.g. `1.2.3`. |
| `versionDescription` | Yes | — | Changelog / description shown on the detail page. |
| `downloadURL` | Yes | — | Direct link to the `.ipa` or `.tipa`. v1.1.2: a `.tipa` is a TrollStore package — a zip with exactly the same structure as an `.ipa` (Payload/*.app), distinguished only by the extension. A repo may list a `.tipa` download URL; BrewStore downloads, signs and installs it exactly like an `.ipa`, and keeps the `.tipa` extension on the stored file (never renamed to `.ipa`). |
| `versionDate` | No | none | ISO 8601 date, e.g. `2026-12-01T00:00:00Z`. |
| `iconURL` | No | none | App icon. |
| `subtitle` | No | `""` | Short tagline. |
| `description` | No | `""` | Full app description, shown on the detail page as its own "Description" section above the screenshots. Distinct from `subtitle` (one-line tagline) and from `versionDescription` (per-version changelog, shown under "About" below the screenshots). Empty or absent = no Description section at all. v1.1.1. v1.1.3: `localizedDescription` is accepted as an alias and is read FIRST (it is the standard long-description key in AltStore-family repos — the official AltStore spec — and in the ESign flat catalogue); when both are present the `localizedDescription` text is shown. When the app carries no top-level description, the current (first) `versions` entry's `localizedDescription` / `description` fills it. `description` / `localizedDescription` never fall back into `versionDescription`. |
| `localizedDescription` | No | `""` | Alias for `description` (see above) — preferred over `description` when both exist. v1.1.3. |
| `category` | No | `""` | e.g. `Utilities`, `Games`. Drives the Today tab chips. v1.1.3: also read from a `categories` array (first non-empty element) and from `genre`; when the top level carries none, the current (first) `versions` entry's category fills it. |
| `size` | No | none | Bytes, e.g. `12345678`. |
| `minimumOSVersion` | No | `""` | e.g. `16.0`. v1.1.3: also read as `minOSVersion` (AltStore's official per-version key — the only min-OS key in the AltStore spec), `minimumOsVersion`, and `minimumIOSVersion`. When a `versions` entry carries a min-OS value, the current (first) entry's floor wins over a top-level one. |
| `minOSVersion` | No | `""` | Alias for `minimumOSVersion` (see above). v1.1.3. |
| `screenshots` | No | `[]` | Array of image URLs. v1.1.3: three forms — plain URL strings, Screenshot objects (`{ "imageURL": ..., "width": ..., "height": ... }`, the AltStore spec's standard form, mixed with plain strings), and a universal-app dict (`{ "iphone": [...], "ipad": [...] }`, iPhone first). `screenshotUrls` / `ipadScreenshotUrls` are accepted as fallbacks. v1.1.6: `screenshotURLs` (capital URLS — the AltStore Classic key, used by CyPwn, RetroArch, BitcoreWallet and SideStore's docs) is read as well, plus defensive aliases `screenshotsURL`, `screenshot` (singular), `ipadScreenshotURLs`, `iphoneScreenshotUrls` / `iphoneScreenshotURLs`; Screenshot objects also accept a `"url"` field; grouped dicts accept capitalised `"iPhone"` / `"iPad"` device keys. When the top level carries none, the current (first) `versions` entry's screenshots fill them. URLs with spaces are percent-encoded (`Power Warriors 18.0` → `Power%20Warriors%2018.0`); already-encoded URLs are never double-encoded. |
| `price` | No | none | One-time price, number or numeric string, e.g. `2.99` or `"2.99"`. Absent = free (Get). v1.0.6. |
| `currency` | No | `"USD"` | ISO 4217 code, e.g. `"USD"`, `"EUR"`. v1.0.6. |
| `paymentType` | No | none | `"url"` \| `"in-app"` \| `"patreon"` — the route the developer chose. An unknown value is ignored (app stays free). v1.0.6. |
| `paymentURL` | No | none | Processor-hosted checkout URL for `url` and `in-app` (e.g. a Stripe Payment Link or Checkout Session URL). v1.0.6. |
| `patreonURL` | No | none | Creator/membership URL for `patreon`. v1.0.6. |
| `paymentVerificationURL` | No | none | Optional developer endpoint BrewStore GETs after checkout; a 2xx response with `{"paid": true}` (or `verified` / `success`) means "the developer's page confirmed this purchase". v1.0.10: BrewStore appends `?code=<code>` (GET, HTTPS only) to check a one-time unlock code — see [Unlock codes (v1.0.10)](#unlock-codes-v1010). See [Paid apps](#paid-apps). v1.0.6. |

### Tweak

| Field | Required | Default | Notes |
|---|---|---|---|
| `name` | Yes | — | Display name. |
| `bundleID` | Yes | — | e.g. `com.example.tweak`. |
| `downloadURL` | Yes | — | Direct link to the tweak file. |
| `version` | No | `""` | e.g. `1.0.0`. |
| `description` | No | `""` | What the tweak does. |
| `type` | No | from file name | One of `dylib`, `deb`, `appex`, `framework`, `bundle`, `zip`. |
| `category` | No | `""` | Grouping in the Tweaks tab. |
| `size` | No | none | Bytes. |

Tweaks only inject into apps the user picks for them in the Apps
tab Edit sheet. Nothing is injected system-wide.

## Paid apps (v1.0.6)

A paid app shows a Pay button instead of Get. The button shows the
amount when the developer set a price (e.g. `$2.99`); a paid app with
no price shows `Pay`; free apps keep `Get`. After a completed payment
the app shows Get again and re-downloads without paying again.

**Honesty — read this first.** The Pay gate is voluntary, not DRM:
every app's `downloadURL` is printed in the public source JSON, so
anyone can fetch the IPA directly. BrewStore is not enforcing payment;
it gives the developer a way to ask for it and the user a way to pay.
For the external-URL route BrewStore cannot see whether
a payment happened — there is no developer server to ask, unless the
source provides a `paymentVerificationURL` (see
[Unlock codes (v1.0.10)](#unlock-codes-v1010)) — so the app
never shows a "Payment verified" state for that route. It records
the user's own confirmation ("Unlocked on your confirmation — BrewStore
couldn't verify this payment") or, when the source provides a
`paymentVerificationURL` that confirms, "Confirmed by the developer's
page". Only the in-app route's processor success redirect counts as
confirmed by the payment processor. Since v1.3.1 the Patreon route
is different: Patreon login is mandatory and the pledge is verified
against Patreon's own API — see [Patreon login (v1.3.1)](#patreon-login-v131)
below — so a Patreon app DOES show a "Verified with Patreon" state.

### Priced app (one-time, external URL)

```json
{
  "name": "Paid App",
  "bundleID": "com.example.paidapp",
  "version": "1.0.0",
  "versionDescription": "A paid app.",
  "downloadURL": "https://example.com/paidapp-1.0.0.ipa",
  "price": 2.99,
  "currency": "USD",
  "paymentType": "url",
  "paymentURL": "https://buy.stripe.com/test_abc123",
  "paymentVerificationURL": "https://example.com/verify-purchase"
}
```

Tap Pay → the checkout URL opens outside BrewStore → on return the
flow depends on whether `paymentVerificationURL` is set:

- **With a verification URL (v1.0.10 unlock codes):** after paying,
  the developer's page shows a one-time unlock code. The sheet
  offers "Enter unlock code": the buyer types the code, BrewStore
  sends it to the verification endpoint, and the download unlocks
  ONLY when the server answers that the code is valid. "I paid —
  download" is gone in this case — there is no trust button when a
  server exists to ask. The no-code "Check with the developer"
  button remains as a secondary path (it asks the developer's
  server whether a payment was recorded). "Not yet" leaves the app
  unpaid. A code that arrives by redirect
  (`brewstore://payment-result?status=success&code=<code>`) is
  verified automatically, no typing needed — see
  [Unlock codes (v1.0.10)](#unlock-codes-v1010).
- **Without a verification URL:** the v1.0.6 trust flow is
  unchanged — the app asks "Did you complete the payment?", and
  "I paid — download" records the purchase as user-confirmed and
  the download proceeds on trust. "Not yet" leaves the app unpaid.

### Unlock codes (v1.0.10)

The v1.0.6 external-URL flow was trust-based: BrewStore asked "Did
you complete the payment?" and took the user's word for it. Anyone
could tap yes without paying. Unlock codes close that casual bypass
— they do not make the Pay gate copy protection (the download URL is
still public in the source JSON; see the honesty note above).

**The flow.** After a successful payment, the developer's payment
page shows the buyer a one-time unlock code (on the success page
and/or by email — the developer's processor/server issues it;
BrewStore cannot generate codes). Back in BrewStore, the payment
sheet offers "Enter unlock code". The buyer types the code;
BrewStore sends it to the developer's `paymentVerificationURL` and
unlocks the download ONLY when the server answers that the code is
valid. If the developer's success page redirects to BrewStore
instead, the code is verified automatically:

- success with a code →
  `brewstore://payment-result?status=success&code=<code>&bundle_id=<bundleID>`

`bundle_id` is recommended so the code routes to the right app; if
it is omitted, the payment sheet that is currently open consumes the
code. A code that arrived before that sheet opened its
awaiting-return step is ignored (stale codes never verify against a
later purchase). Cancelling or closing the sheet without a code
leaves the app unpaid.

**The endpoint contract.** The request is a GET, HTTPS only:

```
GET {paymentVerificationURL}?code=<url-encoded code>
```

The code is URL-encoded into the query. A non-HTTPS verification
URL is refused outright — BrewStore attempts no verification and
says so. Success is HTTP 2xx + JSON `{"paid": true}` (accepting
`"verified": true` / `"success": true` as aliases, same as v1.0.6).
Anything else — non-2xx, `{"paid": false}`, malformed JSON, network
error — means NOT unlocked, with a plain message ("That code didn't
work — check it and try again" / "Couldn't reach the developer's
server — check your connection and try again"). The code is
**single-use**: the developer's server must mark a code used on
first successful verification and answer `{"paid": false}` for it
afterwards. A reused code is invalid.

**What the developer's server must do.**

1. Issue a code when a payment succeeds (show it on the success
   page, email it, and/or redirect to BrewStore with `&code=`).
2. On a verification GET, check the submitted code against the
   codes it issued.
3. On the first successful verification, mark that code used.
4. Answer the documented JSON: 2xx + `{"paid": true}` for a valid,
   unused code; `{"paid": false}` (or a non-2xx status) for an
   unknown, already-used, or expired code.

**Test-mode example.** A developer can try the flow without a real
processor by pointing `paymentVerificationURL` at a test endpoint
that answers `{"paid": true}` for one obviously fake code:

```
paymentVerificationURL: https://example.com/verify-purchase
buyer enters: TEST-CODE-1234
GET https://example.com/verify-purchase?code=TEST-CODE-1234
→ 200 {"paid": true}
```

Any other code must answer `{"paid": false}`. Never use a real
code in a test fixture, log, or documentation.

**Security notes.** Verification requests go over HTTPS only; an
`http://` endpoint is refused with no request made. The full code
is never logged or stored — after verification (success OR failure)
it is discarded from memory, and the purchase record stores only a
truncated reference (the last 4 characters), never the code itself.
Guessing is limited: at most 5 failed code attempts per app, then
a 15-minute cooldown with a plain message. Deleting the purchase
record still means paying again / needing a new code — the purchase
record in `purchases.json` is what unlocks re-downloads.

**Honesty note.** Unlock codes stop the casual "tap yes" bypass;
they are not DRM. The download URL is public in the source, so a
determined person who reads the source file can still fetch the IPA
directly. BrewStore says this in the sheet itself.

### Patreon app (monthly pledge)

```json
{
  "name": "Patreon App",
  "bundleID": "com.example.patreonapp",
  "version": "1.0.0",
  "versionDescription": "A Patreon-supported app.",
  "downloadURL": "https://example.com/patreonapp-1.0.0.ipa",
  "price": 3,
  "currency": "EUR",
  "paymentType": "patreon",
  "patreonURL": "https://www.patreon.com/creator"
}
```

A Patreon price is a **monthly pledge**, always shown with `/mo`
(e.g. `€3.00/mo`), never as a one-time price.

### Patreon login (v1.3.1)

Since v1.3.1, Patreon payments REQUIRE login — there is no
pay-on-trust option for Patreon apps. Tap Pay on a Patreon app:

- **Not logged in** → the sheet offers "Log in with Patreon",
  which jumps to Settings → Patreon. No download is possible
  until login.
- **Logged in, no qualifying pledge** → the sheet says so
  plainly, names the creator and the required monthly amount,
  and offers a "Become a patron" button to the creator's page.
- **Logged in with a qualifying pledge** → the sheet shows
  "Verified pledge" and the download unlocks. The purchase is
  recorded as Patreon-verified ("Verified with Patreon").

A pledge qualifies when Patreon's API says the logged-in user
has an **active** pledge to the app's creator (`patreonURL`),
for at least the monthly price — and, when the app's `patreon`
object lists `tiers`, the user is entitled to at least one of
those tiers (matched by tier name or tier id). A pledge to any
other creator never counts. The check runs fresh against
Patreon's API every time the payment sheet opens.

**How login works.** Settings → Patreon holds a "Log in with
Patreon" button and two fields: the OAuth **Client ID** and
**Client Secret** of the user's own Patreon OAuth app, created
at https://www.patreon.com/portal/registration/register-clients with redirect
URI `https://brew-store.github.io/patreon-callback.html`. BrewStore ships NO Patreon
secret — it cannot, or anyone could pull it out of the app —
so login stays disabled until both fields are filled. The
credentials and the access/refresh tokens live in the Keychain
only; the secret is used exactly once per login, in the POST
body of the token exchange, over HTTPS. Patreon REFUSED the
`brewstore://patreon-auth` custom-scheme redirect URI at
registration (2026-12-07: "not supported by client"), so since
v1.3.1 build 27 the registered redirect URI is the https
callback page, which is live on the Pages site and hands the
code straight back to the app (`patreon-callback.html`).

AltStore-format sources support Patreon too, with no native fields:
a per-app `patreon` object (`{ "pledge": 3, "currency": "EUR",
"benefit": "...", "tiers": ["..."] }`) plus a source-level
`patreonURL`. The pledge maps to the monthly price; an object with no
`pledge` is still a paid app (button `Pay`, no amount). A bare source
`patreonURL` with no per-app `patreon` object is a donation link only
— no Pay button. Since v1.3.1 the `tiers` array is read and used
for verification (see above); `benefit` is display text only and
is not stored.

### In-app payment (processor-hosted checkout in BrewStore)

```json
{
  "name": "In-App Paid App",
  "bundleID": "com.example.inapppaid",
  "version": "1.0.0",
  "versionDescription": "Pay inside BrewStore.",
  "downloadURL": "https://example.com/inapppaid-1.0.0.ipa",
  "price": 4.99,
  "currency": "USD",
  "paymentType": "in-app",
  "paymentURL": "https://checkout.stripe.com/pay/test_abc123"
}
```

`paymentURL` must be a **processor-hosted checkout URL** (e.g. a
Stripe Payment Link or Checkout Session URL). BrewStore loads it in
a WKWebView; card entry happens entirely on the processor's page —
BrewStore never sees card data and never builds a card form. The
developer configures the processor's redirect URLs to BrewStore's
custom scheme:

- success → `brewstore://payment-result?status=success&session_id={CHECKOUT_SESSION_ID}`
- success with an unlock code (v1.0.10, only when the app also has a
  `paymentVerificationURL`) →
  `brewstore://payment-result?status=success&code=<code>&bundle_id=<bundleID>`
  — the code is verified with the developer's server instead of
  recording the processor confirmation; success without a code keeps
  the processor-confirmed path
- cancel → `brewstore://payment-result?status=cancelled`

(`{CHECKOUT_SESSION_ID}` is Stripe's placeholder, replaced with the
real Checkout session id after payment; the session id is stored only
as a receipt reference, never as payment-method data.) BrewStore
intercepts the redirect, records the purchase as processor-confirmed,
and unlocks the download. Closing the sheet without a success
redirect leaves the app unpaid. Checkouts that don't redirect to the
`brewstore://` scheme can use the "I've finished paying" button,
which falls through to the same user-confirmation flow as the external
route. When the sheet closes (success or cancel) the web view's stored
data is wiped and the ephemeral session is discarded.

Caveat (from Stripe's own docs): don't rely on the redirect to the
success URL alone to detect payment — a user could open the success
URL directly, or close the tab before the redirect. The stakes here
are low because the IPA URL is public anyway, so the redirect is an
acceptable signal; a server-side webhook check would be the
bulletproof version and BrewStore has no server.

### Which formats support payment

| Format | Payment support |
|---|---|
| BrewStore native | Full: `price` + `currency` + `paymentType` (`url` / `in-app` / `patreon`) + `paymentURL` / `patreonURL` / `paymentVerificationURL` |
| AltStore (+ ESign / MapleSign / KravaSign / Feather feeds, same schema) | Patreon only: per-app `patreon` object + source-level `patreonURL`; monthly pledge, shown with `/mo` |
| Scarlet, ESign flat form, Cydia / Sileo APT | None — no price field exists in those schemas; apps stay Get-only |

## Compatibility

| Format | Detected by | Apps | Tweaks |
|---|---|---|---|
| BrewStore | root has `bruStoreVersion` | Yes | Yes |
| AltStore | root has `apps` array | Yes | No |
| Feather | root has `apps` array | Yes | No |
| Scarlet | root has `META` + `Tweaked` | Yes | Yes |
| ESign | root has `apps` array, or root is an array | Yes | No |
| MapleSign | root has `apps` array | Yes | No |
| KravaSign | root has `apps` array | Yes | No |
| Cydia | APT `Release` / `Packages` | Yes | Yes |
| Sileo | APT `Release` / `Packages` | Yes | Yes |

Anything else parses as `Unknown` with empty lists — BrewStore
never crashes on a source it cannot read; the source shows an
error message in the Sources tab instead.

## URL codes

Tapping one of these links opens BrewStore and adds the repo:

| Scheme | Example |
|---|---|
| `brewstore://` | `brewstore://source?url=https://example.com/repo.json` |
| `scarlet://` | `scarlet://add-repo?url=https://example.com/repo.json` |
| `esign://` | `esign://addsource?url=https://example.com/repo.json` |
| `altstore://` | `altstore://source?url=https://example.com/repo.json` |

The old `brustore://` scheme still works as an alias.

HTTP sources load, but they are unencrypted — anyone on the same
network can see what you download from them.

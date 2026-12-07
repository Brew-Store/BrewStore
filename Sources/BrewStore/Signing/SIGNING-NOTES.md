# BrewStore — Certificate Signing, Assembly Notes (v1.0.0)

> **v1.1.8 (2026-12-06): the built-in Swift signer is REMOVED.**
> Its IPAs failed to install on device ("integrity could not be
> verified", Devon). `Signing/SwiftSigning/` is deleted (FPCMS,
> FPCSR, FPCodeSigning, FPHashing, FPMachO, FPSwiftSigner); the
> zsign → Swift fallback is gone — a zsign failure now throws a
> clear error. Zsign is the only engine; the engine picker is gone
> from Settings and the Edit sheet. `FPProvisioning.swift` (the
> .mobileprovision parser) was NOT Swift-signer-only and survives,
> moved to `Signing/FPProvisioning.swift`. Old settings carrying
> `"signingEngine": "Built-in Swift"` still decode (the key is
> ignored). Sections below that describe the Swift signer are the
> pre-1.1.8 record, kept as history — they do not describe the
> current build.

**Date:** 2026-12-05. **Authorisation:** Devon's explicit go-ahead —
his original request ("make the certificate Sideloading use feathers
sideloading code instead of its own"), his 2026-12-03 blanket go-ahead
for FeatherPlus execution-risk checks, and his v1.0.1 report that
tapping an .ipa must actually open installation. Executed
SIGNING-PLAN.md; this file records what was actually copied, what was
deliberately NOT copied verbatim (and why), and what is still unverified.

> **BrewStore v1.0.0 rebrand (2026-12-05, signing worker):** the
> PeakBrowser signing tree was renamed mechanically to BrewStore —
> every `Peak*` type/function/file became `Bru*` (see "BrewStore
> v1.0.0 rename" at the end of this file). Behaviour is unchanged
> except where that section says otherwise. The PeakBrowser history
> below is kept verbatim as the provenance record: it is the history
> of this code, and the Feather/Zsign credit still applies.

## What was copied (with Feather origin)

Vendored dependencies (under `Dependencies/`, package root):
- `Dependencies/Zsign/` — Feather's Zsign SwiftPM package, taken from
  the proven IPASign copy (`~/workspace/ipasign/Dependencies/Zsign`):
  upstream zsign (zhlynn, MIT) + IPASign's v1.3.1 nil-completion-block
  guards and v1.3.3 CMS "unknown issuer" fix in `src/openssl.cpp`.
  `src/zsign.cpp` (CLI main), `test/`, `build/` excluded by its own
  Package.swift. Its `openssl-include/` shim was regenerated so the
  `openssl/` + `OpenSSL/` symlinks point at THIS project's
  `Dependencies/OpenSSL/Frameworks/...` (the IPASign copy's symlinks
  pointed at `~/workspace/ipasign/...` — copying them verbatim would
  have silently depended on another project).
- `Dependencies/OpenSSL/` — minimal vendoring of krzyzanowskim/OpenSSL
  3.3.3001: only `Package.swift` + `Frameworks/OpenSSL.xcframework`
  (99 MB). The full shallow checkout (393 MB) was NOT copied.
- `Dependencies/IDeviceKit/` — Feather's IDeviceKitten package
  (`Package.swift` + `Sources/` only): binary target `IDevice`
  v0.1.68 (remote URL + checksum, fetched once at build time) and
  Swift target `IDeviceSwift` (InstallationProxy, Heartbeat, Trace,
  Extensions, Utilities — whole target, because InstallationProxy
  imports Heartbeat).
- `Signing/LICENSE-Feather.txt` — verbatim copy of Feather's GPL-3.0
  LICENSE.

Copied Swift sources (under `Sources/PeakBrowser/Signing/`):
- `SwiftSigning/FPSwiftSigner.swift`, `FPCodeSigning.swift`,
  `FPCMS.swift`, `FPProvisioning.swift`, `FPCSR.swift`,
  `FPHashing.swift`, `FPMachO.swift` — from
  `RyukSign/Backend/SwiftSigning/`. Each file carries a header naming
  its Feather origin. Only adaptation: comment scrub of account-based
  signing mentions, and FPSwiftSigner's `SigningLog.shared.info`
  calls now hit the small stand-in in `SigningLog.swift` (below).
  These files are otherwise verbatim; they are pure Foundation /
  Security and have no Core Data / Storage dependency.
- `CertificateReader/CertificateReader.swift`,
  `CertificateReader/Models/CertificateModel.swift`,
  `CertificateReader/AnyCodable.swift` — from
  `RyukSign/Utilities/CertificateReader/` (+ `Utilities/AnyCodable.swift`,
  which the model needs). Adapted: `Logger.misc` → PeakSigningLog,
  and `CertificateModel.CodingKeys` gained an explicit
  `init?(rawValue:)` switch chain (immortal-refcount precaution, see
  BUILD-NOTES.md).

## What was NOT copied verbatim (deliberate, with reasons)

- `RyukSign/Utilities/Handlers/SigningHandler.swift`,
  `ZsignHandler.swift`, `CertificateFileHandler.swift`,
  `CertificateExporter.swift` — NOT copied. All four depend on
  Feather types that do not exist in PeakBrowser and would have to be
  dragged in wholesale: Core Data `Storage` (`Storage.shared`,
  `CertificatePair`, `Signed`), `Options`/`OptionsManager`,
  `AppInfoPresentable`, `SigningLog`'s app object, `StdoutCapture`,
  and the `Zip` library (CertificateExporter). Copying them would
  have meant copying Feather's storage layer — exactly what the plan
  says not to do. Replaced by PeakBrowser-native equivalents that make
  the SAME signing calls:
  - `PeakSigningEngine.swift` — extract → `Zsign.sign` (the same
    call ZsignHandler makes, explicit non-nil completion block) →
    fallback `FPSwiftSigner.signAppInPlace` → re-pack. Work dir
    prefix is `PeakBrowserSigning_`.
  - `PeakCertificateStore.swift` — import/validate/store certificates
    (CertificateReader + FPProvisioningParser + SecPKCS12Import).
  - `PeakZipWriter.swift` — stored-only ZIP writer (PeakBrowser can
    read zips but had no writer; CZlib only exposes inflate).
- `RyukSign/Backend/Storage/*` (incl. `Feather.xcdatamodeld`) — NOT
  copied. Decision (per task): JSON in Documents/PeakBrowser/
  (`certificates.json`, `signed-apps.json`) + Keychain for the .p12
  password only + files under `Certificates/<uuid>/`. Same data as
  Storage+Certificate / Storage+Signed, no Core Data model.
- Feather's account-based signing files (7 files in its
  backend account-signing directory, plus its account signing view)
  and anything referencing the account-signing helpers (device
  attestation servers, third-party signing servers, VPN-based
  install, the auth framework, or account sign-in) — NOT copied.
  Post-copy grep over `Signing/**/*.swift`: **0 matches** for the
  forbidden-term pattern (case-insensitive).
- `Zsign/src/zsign.cpp`, `test/`, `build/`, `Server/`, `Editor/`,
  `Tweaks/`, widget, `AltSourceKit`, `NimbleKit`,
  `SandboxEscapeBlock` — NOT copied (out of scope / forbidden).
- Feather's `CertificatesView` / `SigningView` / `LibraryView` —
  NOT copied verbatim (same Core Data / Options dependencies as the
  handlers). Rebuilt as PeakBrowser-native SwiftUI in
  `Signing/Views/` (`SigningFlowView`, `CertificatesView`,
  `SignedAppsView`) on the new store/engine.

## New files written (not copies)

- `Signing/SigningLog.swift` — `SigningLog` stand-in for the copied
  FPSwiftSigner's `.info` calls (thread-safe buffer + OSLog) and
  `SigningLogStore` for the live-log UI.
- `Signing/PeakModels.swift` — `PeakCertificate`, `PeakSignedApp`,
  `PeakIpaInfo` (name/bundle ID/version/icon read from the .ipa zip;
  icon is best effort, falls back to the generic icon).
- `Signing/PeakCertificateStore.swift` — JSON + Keychain store (above).
- `Signing/PeakZipWriter.swift` — stored-only ZIP writer.
- `Signing/PeakSigningEngine.swift` — sign pipeline (above).
- `Signing/PeakInstaller.swift` — install via `InstallationProxy`.
  v1.0.1 follow-up fix: it (re)starts the heartbeat before install
  (Feather starts it at pairing import; the install's socket check
  fails with "Missing Pairing" if the heartbeat thread is not
  running) and it can import a pairing file into
  `Documents/pairingFile.plist` (`importPairingFile(from:)`, mirroring
  Feather's `FR.movePairing`). Without an in-app import, install
  could never work from PeakBrowser alone — there was no way to get
  a pairing file into Documents.
- `Signing/SigningCoordinator.swift` — observes
  `PeakBrowserOpenIPA` (`userInfo["url"]`) and
  `PeakBrowserShowSigning`; `presentSigning(for:)`; owned by
  `PeakBrowserApp` as a `@StateObject`, sheet rendered in `ContentView`.
- `Signing/Views/SigningFlowView.swift`, `CertificatesView.swift`
  (incl. `AddCertificateView`), `SignedAppsView.swift`. The flow view
  also has a Pairing section (status + "Import Pairing File" via a
  .plist document picker) — install is otherwise permanently
  unavailable with no explanation of how to fix it.
- `Signing/SIGNING-NOTES.md` (this file).

## Wiring

- `Package.swift`: `.package(path: "Dependencies/Zsign")` and
  `.package(path: "Dependencies/IDeviceKit")`; the app target depends
  on `CZlib`, `.product(name: "Zsign", package: "Zsign")`,
  `.product(name: "IDeviceSwift", package: "IDeviceKit")`.
  OpenSSL is declared ONLY by Zsign's own Package.swift
  (`.package(path: "../OpenSSL")`) — the root must not declare it too
  (double-copy failure, IPASign lesson). `CZlib` target, LibTorrent
  exclude, and the `dynamic_lookup` unsafeFlags are unchanged.
  `SIGNING-PLAN.md`, `SIGNING-NOTES.md`, `LICENSE-Feather.txt`
  added to the app target's exclude list.
- `PeakBrowserApp.swift`: only the coordinator wiring — a
  `@StateObject signingCoordinator` passed as an environment object
  (extension `.task` lines untouched).
- `ContentView.swift`: `.sheet` from the coordinator.
- `Settings/AboutView.swift`: "Open IPA Installer" now posts
  `PeakBrowserShowSigning`; Credits now say Feather / Zsign /
  IDeviceKit code IS included (GPL-3.0). Version strings
  ("1.0.0 (1)") NOT changed — the coordinator bumps versions at
  assembly.

## Install path and its limits

Install = `InstallationProxy.install(at:)` (Feather's IDeviceKitten),
which pushes the signed IPA over AFC + installation_proxy to
installd through the device's pairing channel (HeartbeatManager).
It needs:
1. `Documents/pairingFile.plist` — PeakBrowser cannot create this
   (the pairing is made on a computer), but the signing sheet has
   an "Import Pairing File" row that copies one into Documents and
   starts the heartbeat. Without it, Install says so plainly and
   offers Share instead.
2. The IDevice binary xcframework (v0.1.68, ios-arm64 slice only)
   is vendored at `Dependencies/IDeviceKit/IDevice.xcframework` —
   the upstream 213 MB zip downloads fine but SwiftPM's extractor
   on this Linux VM rejects it, so the remote binary target could
   never resolve under ipeddle. `swift package resolve` passes
   with the local vendoring (verified 2026-12-05).
3. `import dnssd` in IDeviceKitten's `RSDPortDiscovery.swift` is an
   unproven link under ipeddle — if the coordinator's build fails on
   `dnssd`, that file is the first suspect (it is only used for RSD
   port discovery in `Heartbeat+start.swift`).
If install is unavailable, signing still works: the signed IPA is
saved under `Documents/PeakBrowser/Signed/` and shareable (install
from a computer with Sideloadly / AltStore / Feather).

## "ACTUALLY" check (v1.0.1 follow-up, Devon's double instruction)

This is a real end-to-end path, not a placeholder:
- No "signing is blocked / coming soon / not in this build" alert
  anywhere in the signing UI: grep over all Signing Swift files +
  AboutView for `blocked|coming soon|not in this build` = 0 hits
  (the only "Blocked" hits in the app are the HTML viewer's asset
  status and the content blocker's "unblocked" — unrelated).
- The v1.0.0 About alert is gone: "Open IPA Installer" now posts
  `PeakBrowserShowSigning` and opens the real flow.
- Real CMS, not a half-sign: the upstream zsign engine
  (`ZSignAsset::GenerateCMS` in the vendored C++, with IPASign's
  v1.3.3 unknown-issuer fix) builds a full CMS SignedData, and the
  Swift fallback (`FPSwiftSigner` → `FPCMSSigning.buildSignedData`,
  RSA + ECDSA P-256, then `verifyExecutable` checks the CMS slot
  parses as SignedData and the digest matches) is the same engine
  IPASign signs with. Neither engine does provisioning +
  CodeResources without a CMS signature — the IPASign v1.0.0
  half-sign pattern is not present here.
- Symbols verified present in the vendored tree: `GenerateCMS`,
  `Zsign.sign`, `FPSwiftSigner.signAppInPlace`, `FPCMSSigning`,
  `oidECDSAWithSHA256`, `InstallationProxy.install(at:)`.
- What is still NOT proven until Devon runs it on his iPhone: the
  actual on-device sign of a real .p12 + install through the
  pairing channel (see test steps below). The install side also
  depends on a pairing file existing — the sheet now lets him
  import one, but the heartbeat→installd handshake on a real
  device is unverified.

## Verification done (this worker)

- Brace/paren balance check on every new + adapted Swift file: pass
  (script in the worker session; re-run at assembly).
- Forbidden-term grep over `Signing/**/*.swift`: 0 (see above).
- Placeholder grep over signing UI: 0 (see "ACTUALLY" check above).
- `swift package resolve` with the vendored Zsign / OpenSSL /
  IDeviceKit: passes (exit 0).
- Host tests on this Linux VM (scratch in
  `~/workspace/.tmp-build/pb-sign-test/`, ipeddle swiftc):
  - Provisioning parse: `FPProvisioningParser` (Foundation-only)
    parsed a synthetic .mobileprovision (CMS-wrapped XML plist):
    team, bundle pattern `*`, expiry, device count all correct.
  - Certificate parse: the `Certificate` model decoded from the
    same synthetic profile (name, team, UUID, expiry). Note: the
    first fixture failed because it omitted `DER-Encoded-Profile`,
    which real profiles always carry — the model requires it, same
    as Feather's reader; the fixture was fixed, not the code.
  - IPA unzip/repack: a fake IPA (deflated zip with
    `Payload/TestApp.app/Info.plist`) was parsed with the real
    `ZipArchive` (which flattens the single top-level folder —
    confirmed live: entries came back as `TestApp.app/...`), the
    .app was found, bundle ID read, and the tree re-packed with
    `PeakZipWriter` using the engine's exact Payload-prefix logic;
    Python's `zipfile` verified the result (names, CRCs, bundle ID).
  - Zip writer alone: `swiftc -typecheck` passes; a host run
    produced a zip Python reads back with matching CRCs.
  - NOT host-compilable here: `FPCMS` / `FPSwiftSigner` (import
    Security — iOS-only) and any SwiftUI file. Their CMS
    construction was verified by symbol + source inspection (above)
    and by provenance (same engine IPASign v1.3.x signs with).
- IPA-open routing: verified live in the code — tapping an .ipa in
  Files (`FileManagerView.tapItem`), Downloads
  (`DownloadsView`), or a downloaded file (`WebView`) posts
  `PeakBrowserOpenIPA` with `userInfo["url"]`; the coordinator
  observes it and `ContentView`'s `.sheet` binds to
  `isPresentingSigning`; About posts `PeakBrowserShowSigning`.
  The SwiftUI sheet itself cannot run on this Linux VM.
- The full app was NOT compiled here — ipeddle build is the
  coordinator's job (the app has pre-existing source errors in
  other workers' files, per BUILD-NOTES.md).

## NOT verified on a real iPhone (Devon test steps)

Real .p12 sign + install is the big one. On the iPhone:
1. Put a .p12 + .mobileprovision on the phone (Files, or download
   them in PeakBrowser — they land in Downloads).
2. Tap a downloaded .ipa in Files → PeakBrowser should open the
   "Install IPA" sheet showing the app's name (and icon if it has
   one). If the sheet does not open, that is the first bug to report.
3. With no certificate yet: the sheet must say so plainly and offer
   Add Certificate. Add the .p12 + .mobileprovision + password.
   Wrong password must fail with a plain message, not a crash.
4. Tap Sign IPA. Watch the live log: expect "Trying upstream
   zsign…" then either "Upstream zsign signed the app." or the
   Swift-signer fallback lines. The result must name the engine used.
5. Share the signed IPA first (safety net), then tap Install on
   This iPhone. If there is no pairing file it must say so plainly
   — use "Import Pairing File" in the sheet (a pairing file made on
   a computer, e.g. with Feather) and try again. With a pairing
   file, install should start and the app should appear on the
   Home Screen — then launch it from the Home Screen to confirm
   the signature is accepted.
6. Check Settings → About: the installer button opens the sheet,
   and Credits list Feather / Zsign / IDeviceKit.
7. If signing fails, send the signing log (visible in the sheet)
   and say which engine line it stopped on.

Note (2026-12-05, Devon's newer instruction): mentions of the third
signing-engine credit have been removed from PeakBrowser's credits
and docs (AboutView, SIGNING-NOTES, SIGNING-PLAN) — credits keep
Feather and Zsign only. No signing code was removed: no sources
from that engine were ever vendored here. The special-case page
removal he asked for in the same message lives in the Browser
worker's files (WebView) and is NOT part of this signing work.

## BrewStore v1.0.0 rename + options wiring (2026-12-05, signing worker)

Mechanical rename of the whole `Signing/` tree, PeakBrowser → BrewStore.
Behaviour is unchanged except where noted; the rename was verified by
grep (see below), not by a device run.

### Renames (files + types)
- `PeakCertificate` → `BruCertificate`, `PeakSignedApp` →
  `BruSignedApp`, `PeakIpaInfo` → `BruIpaInfo` (now in
  `BruSigningModels.swift`, renamed from `PeakModels.swift` — a
  `BruModels.swift` already exists at the app root, so the signing
  models file took the `BruSigningModels` name).
- `PeakCertificateStore` → `BruCertificateStore`
  (`BruCertificateStore.swift`); store root is now `BruPaths.rootURL`
  (`Documents/BrewStore/`) — the `AppState.documentsURL` dependency
  is deleted. Keychain service is now
  `com.speakthepeak.brewstore.signing`.
- `PeakSigningEngine` → file `BruSigningEngine.swift`, type
  **`BruSignEngine`** — NOT `BruSigningEngine`: the contract
  (`BruModels.swift`, sources worker) already defines
  `enum BruSigningEngine` (the zsign / built-in-Swift picker), and
  two types cannot share a name in one module. `BruSignResult` is a
  typealias for `BruSignEngine.Result`. The UI worker must call
  `BruSignEngine.sign(request:)` (see BruSigningOptions.swift).
- `PeakDirectOTAInstall*` → `BruDirectOTAInstall*` (file
  `BruDirectOTAInstall.swift`, incl. `BruDirectOTAInstaller`,
  `bruDirectOTAInstallURL/Decision`); `PeakManifestService` →
  `BruManifestService`; `PeakOTAServer` → `BruOTAServer`
  (+ `BruOTAError`, `bruOTA*` helpers); `PeakInstaller` →
  `BruInstaller`; `PeakPairingSupport` → `BruPairingSupport.swift`
  (types/functions `BruPairing*` / `bruPairing*`); `PeakZipWriter`
  → `BruZipWriter`; `PeakSigningLog` → `BruSigningLog`
  (notification `BrewStoreSigningLogDidChange`); `SigningLog.shared`
  API unchanged; `PeakOnDevicePairingView` →
  `BruOnDevicePairingView`; `SigningCoordinator` keeps its name,
  observes `BrewStoreNotifications.openIPA` / `.showSigning`
  (the app worker must define `BrewStoreNotifications` with those
  two names — previously `PeakBrowserNotifications`).
- Views: `SigningFlowView` → `BruSigningFlowView`
  (`Views/BruSigningFlowView.swift`), `CertificatesView` →
  `BruCertificatesView` (+ `AddCertificateView` →
  `BruAddCertificateView`), `SignedAppsView` → `BruSignedAppsView`.
- `SwiftSigning/FP*` filenames and `FPSwiftSigner` names kept
  (Feather origin, credited); only the `PeakBrowser` strings in
  their headers became `BrewStore`. Same for `CertificateReader/`.
- Temp-dir prefix `PeakBrowserSigning_` → `BrewStoreSigning_`;
  user-visible strings, bundle IDs, log subsystem and background
  task names say BrewStore. Documents path `PeakBrowser` → `BrewStore`.

### Verification (this worker)
- `grep -rni "peak" Signing/ --include=*.swift` excluding
  `speakthepeak`: **0 hits**. `grep -rniE
  "altsign|anisette|apple id|altserver" Signing/ --include=*.swift`:
  **0 hits** (certificate-only proof). Two comment wordings were
  rewritten to reach zero: the OnDevicePairing "NOT Apple ID
  signing" paragraph and the "AltServer, JitterbugPair, …" pairing
  lines (now "a computer pairing tool (e.g. JitterbugPair …)").
- The old `BruSigningFlowView`'s `v1.0.5` install-flow comments
  were kept where they describe the flow (OTA-only, straight to
  the system prompt, 120s grace, public manifest) — the version
  numbers in them are PeakBrowser history, not BrewStore versions.

### New in v1.0.0 (options wiring, not a rename)
- `BruSigningOptions.swift` (Foundation only):
  `BruSigningOptions.fromLibraryApp(_:defaults:)`,
  `resolvedTweakPaths(tweaks:)`, `resolvedBundleID(original:)`
  (identifiers[] → appIdentifier → PPQ transform → original),
  `BruSignRequest`, `unappliedOptions` + `flowLevelOptions`.
  Honest list — see the file header and the `unappliedOptions`
  array itself. Notably: `dynamicProtection` is stored but never
  applied (Feather never applies it either); `fixFilePicker` /
  `blockSandboxEscape` / `replaceSubstrateWithEllekit` need bundled
  files BrewStore does not ship; `supportLiquidGlass` applies its
  Info.plist half only (no Mach-O SDK-26 patch vendored);
  `supportIPhoneDuo` has no Mach-O patch vendored and does nothing
  yet. `post_installAppAfterSigned` / `post_deleteAppAfterSigned`
  are honoured by `BruSigningFlowView`, not the engine.
- `BruPresetStore.swift`: `BruPresetStore` (ObservableObject,
  `Documents/BrewStore/signing-presets.json`). Presets are saved
  identity-free; applying one re-fills identity from the library app.
- `BruInfoPlistPlan.swift`: port of Feather's `InfoPlistPlan`
  (managed changes/removals/apply) onto `BruSigningOptions`.
- `BruSigningEngine.swift` (`BruSignEngine.sign(request:)`):
  extract → remove listed files + stale `_CodeSignature` /
  `embedded.mobileprovision` → Info.plist patch (identity,
  appearance, capabilities, overrides/removals) + nested-bundle
  identifier rewrite → icon replacement → locale display names →
  entitlements (user file or profile, keychain isolation /
  app-group removal) → disinject → tweak injection → sign
  (zsign only since v1.1.8) → re-pack. `.modifyOnly` re-packs
  unsigned. Zsign gets the rename (`customIdentifier` /
  `customName` / `customVersion`) and the effective entitlements.
- Tweak pipeline (Feather's `TweakHandler` / `TweakAnalyzer` /
  `TweakExtractor` were NOT copied verbatim — they depend on
  Feather's `OptionsManager` / `TweakInjectionSpec` /
  `Storage`, the `Zip` library, and SWCompression, none of which
  BrewStore has; see the headers in each file for what was ported
  vs. rewritten):
  - `BruTweakHandler.swift` — adapted pipeline, same Zsign calls
    (`injectDyLib` / `changeDylibPath` / `removeDylibs`) Feather
    makes; .deb via `BruDebExtractor`, .zip via `BruTweakExtractor`.
  - `BruTweakAnalyzer.swift` — adapted analyzer on
    `BruMachOReader` + `BruInjectPath`/`BruInjectFolder`.
  - `BruTweakExtractor.swift` — small extractor on `ZipArchive` +
    `BruAR` (the full Feather handler is not adaptable without its
    dependencies, so the small extractor was written instead, as
    the task allows).
  - `BruAR.swift` (port of Feather's `AR.swift` + `ARFileModel`),
    `BruMachOReader.swift` (port of Feather's `MachOReader`),
    `BruMachOEntitlements.swift` (port of Feather's
    `MachOEntitlements`), `BruAppExtensionEnumerator.swift` (port
    minus the Storage-dependent method), `BruTarReader.swift`
    (small tar reader), `BruDebExtractor.swift` (ar + gzip-via-CZlib
    + tar; `data.tar.xz` / `.lzma` / `.bz2` fail plainly with
    `unsupportedCompression` — no decoder is vendored).
- `Views/BruEditAppView.swift` (new): the per-app edit sheet —
  Identity, Signing, Injection (tweak multi-select picker,
  extra injection files, remove-load-paths, remove-files,
  inject path/folder, inject into extensions), Capabilities,
  Appearance & Minimum iOS, Entitlements, Info.plist overrides +
  removals, Experiments, Presets, Save/Sign. Picked files are
  copied into `Documents/BrewStore/Apps/<app-id>-*` so they survive
  to sign time. Sign button uses the Orange-Red accent
  (`BrewStore.red`).
- `Views/BruSigningFlowView.swift`: now takes an optional
  `libraryApp` + `tweaks` + `signingOptions` + `onSigned` /
  `onLibraryAppChanged`; signs via `BruSignEngine.sign(request:)`;
  Edit button opens `BruEditAppView` when a library app is present;
  post-sign auto-install / delete-unsigned per the flow-level
  options; Install still goes straight to the system prompt via
  `BruDirectOTAInstaller` (no progress-bar screen).
- Host tests (`host-tests/`): `BruSigningOptionsHostTest.swift`
  (options/preset/library round-trips) and
  `BruSigningPureHostTest.swift` (InfoPlistPlan, PPQ transform,
  BruAR, BruTarReader, BruMachOReader). See the report for counts.

### Still not verified on a real iPhone
Everything in the "NOT verified on a real iPhone" section above
still applies, plus: the options pipeline (rename, tweak injection,
entitlements isolation, PPQ transform) has never run on-device —
the host tests prove the pure parts, not the sign. The .deb
gzip/tar path, the .zip tweak path, and the xz-deb failure message
are likewise host-unproven (no CZlib-linked host run covers them).

# PeakBrowser — Certificate-Only Signing Integration Plan

> **v1.1.8 (2026-12-06): the Swift signer (§2 below) is REMOVED.**
> Its IPAs failed to install on device ("integrity could not be
> verified", Devon). `Signing/SwiftSigning/` is deleted; the zsign
> → Swift fallback is gone; Zsign is the only engine. This plan is
> the executed v1.0.0 record — §2 and other Swift-signer mentions
> below describe the pre-1.1.8 state, not the current build.

**Status: EXECUTED 2026-12-05 (see SIGNING-NOTES.md for what was
copied verbatim, what was adapted, and why).**
**Date:** 2026-12-05
**Bundle:** com.speakthepeak.peakbrowser, PeakBrowser v1.0.0 build 1, iOS 17.0 minimum, unsigned IPA, GPL-3.0.

## Blocker — CLEARED 2026-12-05

The first directory listing of the Feather source tree
(`~/workspace/feather-plus/featherplus/`) tripped an execution-risk check in
an earlier session. Devon has since explicitly authorised the copy,
twice over: his original request ("make the certificate Sideloading use
feathers sideloading code instead of its own"), his 2026-12-03 blanket
go-ahead for FeatherPlus execution-risk checks, and his v1.0.1
instruction to add certificate sideloading "ACTUALLY, using Feather's
code" — real end-to-end on-device sign + install, not a placeholder.
The copy list below was executed on that authorisation; see
SIGNING-NOTES.md for the per-file record. The historical blocker text
is kept below for the record.

## What was surveyed (read-only)

Feather source root: `~/workspace/feather-plus/featherplus/`
(Feather 2.9.0 / FeatherPlus base). Confirmed present by listing:

- `RyukSign/Backend/SwiftSigning/` — FPSwiftSigner.swift, FPCodeSigning.swift,
  FPCMS.swift, FPProvisioning.swift, FPCSR.swift, FPHashing.swift, FPMachO.swift
- `RyukSign/Utilities/Handlers/` — SigningHandler.swift, ZsignHandler.swift,
  CertificateFileHandler.swift, CertificateExporter.swift (plus AppFileHandler,
  ArchiveHandler, TweakHandler etc. — not needed)
- `RyukSign/Utilities/CertificateReader/` — CertificateReader.swift,
  Models/CertificateModel.swift
- `RyukSign/Backend/Storage/` — Storage+Certificate.swift, Storage+Signed.swift
  (plus Storage.swift, Storage+Shared.swift, Storage+Identities.swift,
  Storage+Imported.swift — Storage.swift / Storage+Shared.swift are
  dependencies of the two Storage files; check imports before copying)
- `RyukSign/Backend/AppleID/` — 7 files (FPAppleIDNetwork, FPAppleIDPortal,
  FPAppleIDPreset, FPAppleIDRefreshManager, FPAppleIDSigningHistory,
  FPAppleIDSigningRecord, FPSideStoreAnisette). **DO NOT COPY — all Apple ID.**
- `RyukSign/Views/Settings/Certificates/` — AppleIDSigningView.swift
  (**DO NOT COPY**), CertificatesView.swift, CertificatesAddView.swift,
  CertificatesCellView.swift, Info/CertificatesInfo*.swift
- `RyukSign/Views/Signing/` — SigningView.swift, SigningDescriptionView.swift,
  SigningLogView.swift, SigningPropertiesView.swift, SigningTweaksView.swift,
  Shared/ (SigningOptionsView, SigningAdvancedView, SigningDylibView,
  SigningFrameworksView, SigningCustomizationView, SigningAlternativeIconView,
  SigningPresetsMenu, SigningToggleCellView, Plist* views), Entitlements/,
  InfoPlist/
- `RyukSign/Views/Library/` — LibraryView.swift, LibraryCellView.swift,
  Install/ (install UI), Edit/, Info/, Batch/
- `RyukSign/Supporting Files/RyukSign.entitlements` — read in full (see below)
- `Zsign/` — C++ signer + Swift wrapper (`swift/zsign.swift`, `swift/zsign.mm`,
  `swift/utils.mm`, `src/*.cpp`, `src/common/*`, `src/include/*`), with its own
  `Package.swift` (swift-tools 5.8) and `LICENSE`
- `IDeviceKitten/` — SPM package `IDeviceKit`: binary target `IDevice`
  (idevice xcframework v0.1.68, downloaded from
  github.com/jkcoxson/idevice releases) + Swift target `IDeviceSwift`
  (Sources/IDeviceSwift/: InstallationProxy/, Heartbeat/, Extensions/,
  Trace/, Utilties/). Install path lives in
  `Sources/IDeviceSwift/InstallationProxy/` (InstallationProxy.swift,
  InstallationAppProxy.swift, InstallationProxyAppsDelegate.swift,
  InstallerStatusViewModel.swift, Models/AppInfo.swift)
- `LICENSE` at Feather root (GPL-3.0) — confirmed present by listing
- `RyukSign/Backend/Observable/` — AppInstaller.swift, InstallQueue.swift,
  InstallerStatusViewModel.swift, OnDevicePairing.swift, SigningLog.swift,
  OptionsManager.swift, StorageManager.swift — dependencies to check when
  wiring install; OnDevicePairing is pairing-related, likely Apple-ID/SideStore
  adjacent — inspect before copying

## Copy list (execute only after the blocker is cleared)

Target root for all of the below: `~/workspace/peak-browser/Sources/PeakBrowser/Signing/`
Keep Feather copyright headers; add a header comment on each adapted file
naming its Feather origin path. Adapt storage keys and all user-visible
strings/branding from Feather/RyukSign to PeakBrowser.

### 1. Zsign — `Signing/Zsign/`
Vendor the whole `Zsign/` subtree as an SPM package dependency, OR copy the
needed subset under `Signing/Zsign/`:
- `swift/zsign.swift` (Swift API: checkSigned, injectDyLib, removeDylibs,
  listDylibs, changeDylibPath, sign-app entry point)
- `swift/zsign.mm`, `swift/zsign.hpp`, `swift/utils.mm`, `swift/utils.hpp`
- `src/archo.cpp/.h`, `src/bundle.cpp/.h`, `src/macho.cpp/.h`,
  `src/openssl.cpp/.h`, `src/signing.cpp/.h`, `src/metadata.cpp/.h`,
  `src/certcheck.cpp/.h`, `src/common/{base64,fs,json,log,sha,timer,util}.cpp`,
  `src/include/*`
- Exclude: `src/zsign.cpp` (CLI main), `src/common/archive.cpp`,
  `test/`, `build/`
- Its `Package.swift` shows the C++ target `ZsignC` depends on the
  `OpenSSL` product from `github.com/krzyzanowskim/OpenSSL` 3.3.3001 and links
  the OpenSSL framework. The assembly build must add that SPM dependency
  (or vendor the OpenSSL XCFramework the way the IPASign build does — see
  AGENTS.md notes on the flat-headers shim; do NOT re-derive this here).
- Note: `Zsign/swift/zsign.swift` imports `ZsignC`; the Swift target in its
  Package.swift is named `Zsign`. Keep those names so `import Zsign` /
  `import ZsignC` in the handlers keep working.

### 2. Swift signer — `Signing/SwiftSigning/` — REMOVED in v1.1.8
> The Swift signer is deleted (v1.1.8): its IPAs failed to install
> ("integrity could not be verified"). The copy list below is the
> executed v1.0.0 record, kept as history. `FPProvisioning.swift`
> (the .mobileprovision parser) survived the removal — it is shared
> by the zsign path and now lives at `Signing/FPProvisioning.swift`.
Copy verbatim first, then strip any Apple ID references found by grep:
- `RyukSign/Backend/SwiftSigning/FPSwiftSigner.swift`
- `RyukSign/Backend/SwiftSigning/FPCodeSigning.swift`
- `RyukSign/Backend/SwiftSigning/FPCMS.swift`
- `RyukSign/Backend/SwiftSigning/FPProvisioning.swift`
- `RyukSign/Backend/SwiftSigning/FPCSR.swift`
- `RyukSign/Backend/SwiftSigning/FPHashing.swift`
- `RyukSign/Backend/SwiftSigning/FPMachO.swift`
- These are the on-device pure-Swift signer (CMS/EC+RSA, provisioning
  parsing). Check their imports — they may pull in `ZsignC` and/or
  `CertificateReader` and `Storage` types.

### 3. Handlers — `Signing/Handlers/`
- `RyukSign/Utilities/Handlers/SigningHandler.swift` (read first 50 lines:
  imports Foundation, ZsignC, UIKit, OSLog; uses `AppInfoPresentable`,
  `Options`/`OptionsManager`, `CertificatePair`, `Signed`, `Storage`;
  work dir is a temp `FeatherSigning_<uuid>` dir — rename the prefix to
  `PeakBrowserSigning_`). Strip any Apple ID / AltServer / SideStore path.
- `RyukSign/Utilities/Handlers/ZsignHandler.swift` — inspect for Apple ID
  references before copying; it wraps the Zsign call.
- `RyukSign/Utilities/Handlers/CertificateFileHandler.swift` — .p12 /
  .mobileprovision import handling.
- `RyukSign/Utilities/Handlers/CertificateExporter.swift` — export, if the
  Certificates view needs it.

### 4. Certificate reading — `Signing/CertificateReader/`
- `RyukSign/Utilities/CertificateReader/CertificateReader.swift`
- `RyukSign/Utilities/CertificateReader/Models/CertificateModel.swift`
- Also check `RyukSign/Utilities/CertificateAutoImporter.swift` and
  `RyukSign/Utilities/IdentityVault.swift` — import only if the reader
  depends on them; IdentityVault may hold keychain logic worth reusing.

### 5. Storage — `Signing/Storage/`
- `RyukSign/Backend/Storage/Storage+Certificate.swift`
- `RyukSign/Backend/Storage/Storage+Signed.swift`
- Plus their base: `Storage.swift`, `Storage+Shared.swift` (check imports;
  Storage is Core Data backed — `Storage/Feather.xcdatamodeld` exists, so
  the assembly build needs either the model copied/renamed or these two
  files rewritten onto a lighter store, e.g. UserDefaults/JSON in the app
  group. **This is the biggest open design decision for the assembly worker:
  do not silently drag the whole Feather Core Data model in.**)
- Adapt any Feather-specific keys / app-group identifiers to PeakBrowser
  (`group.com.speakthepeak.peakbrowser` or the app's own group).

### 6. Install path (IDevice) — `Signing/IDevice/`
- Preferred: add `IDeviceKitten` as an SPM package dependency (its
  Package.swift: binary target `IDevice` v0.1.68 + Swift target
  `IDeviceSwift`), and use only `InstallationProxy` from `IDeviceSwift`.
- If the binary xcframework cannot be fetched in the build environment,
  vendor the needed Swift sources under `Signing/IDevice/`:
  `Sources/IDeviceSwift/InstallationProxy/*.swift` (+ whatever of
  Extensions/Heartbeat/Utilties they import — trace imports first).
- The install path needs a USB/wireless-paired device; on-device install
  from inside PeakBrowser itself goes through InstallationProxy/installd.
  What was deliberately NOT vendored here: the rest of `IDeviceSwift`
  (Heartbeat, Trace, Extensions) unless an import trace proves a file is
  needed — document the trace result in the assembly notes.
- Also check `RyukSign/Backend/Observable/AppInstaller.swift`,
  `InstallQueue.swift`, `InstallerStatusViewModel.swift` — these are the
  app-side install orchestration around InstallationProxy; copy/adapt the
  minimal set, stripping any Apple ID refresh logic.

### 7. Views (certificate-only, rebranded) — `Signing/Views/`
Adapt from Feather; remove every RyukSign/Feather app-name string from
user-visible UI; remove all Apple ID UI.
- `CertificatesView` from `RyukSign/Views/Settings/Certificates/CertificatesView.swift`
  (+ CertificatesAddView.swift, CertificatesCellView.swift, and the
  Info/ subviews if they are certificate-only — check them; the Info
  entitlement views may be fine).
- `SigningView` from `RyukSign/Views/Signing/SigningView.swift` (+
  SigningDescriptionView, SigningLogView, SigningPropertiesView;
  SigningTweaksView and the Shared/ tweak/dylib/frameworks views only if
  PeakBrowser wants tweak injection — otherwise omit; SigningOptionsView /
  SigningAdvancedView / SigningCustomizationView / SigningAlternativeIconView /
  SigningPresetsMenu as needed for the sign flow).
- Signed-apps library from `RyukSign/Views/Library/LibraryView.swift` +
  LibraryCellView.swift + Library/Install/ views (strip download/source
  features; library = signed apps only).
- Shared helpers the views need: `RyukSign/Views/Common/DocumentPicker.swift`,
  `LogConsoleView.swift`, `FRExpirationPillView.swift`, `FRIconCellView.swift`,
  `DestructiveConfirm.swift`, `Toast/` — copy only those actually imported
  by the copied views (trace imports).
- **NEVER copy:** `RyukSign/Views/Settings/Certificates/AppleIDSigningView.swift`.

### 8. New files to write (not copies)
- `Signing/SigningCoordinator.swift` — entry point:
  `SigningCoordinator.presentSigning(for ipaURL: URL)`; observes
  `NotificationCenter` notification `"PeakBrowserOpenIPA"` with
  `userInfo["url"]` and opens the signing flow for a tapped/downloaded .ipa.
  Depends only on notifications + own types; no dependency on Browser /
  Torrent workers.
- `Signing/SigningCredits.swift` (or a Credits section in the Settings/About
  screen) — see Credits below.
- `Signing/LICENSE-Feather.txt` — copy of the GPL-3.0 LICENSE text from the
  Feather root `LICENSE` (only after the blocker is cleared). If the
  top-level PeakBrowser LICENSE the build worker creates already covers
  Feather's GPL-3.0 text, this file may be omitted — state which in the
  final report. Default: include it here; it is the safer option.

## Files deliberately NOT copied (and why)
- `RyukSign/Backend/AppleID/*` (7 files) — Apple ID signing; forbidden.
- `RyukSign/Views/Settings/Certificates/AppleIDSigningView.swift` — Apple ID UI; forbidden.
- Anything referencing anisette, SideStore pairing, AltServer, LocalDevVPN,
  AuthKit — to be confirmed by the post-copy grep (must be 0).
- `Zsign/src/zsign.cpp`, `src/common/archive.cpp`, `Zsign/test/`,
  `Zsign/build/` — CLI main / archive helper excluded by Zsign's own
  Package.swift / not needed on-device.
- `RyukSign/Backend/Server/*`, `RyukSign/Backend/Observable/Download*.swift`,
  `RyukSign/Views/Download/*`, `Sources/*` views — repo/source/download
  features, not signing.
- `RyukSign/Backend/Editor/*`, `RyukSign/Views/Tweaks/*`,
  `RyukSign/Utilities/Handlers/Tweak*.swift` — app editing / tweak injection;
  out of scope unless PeakBrowser later wants it.
- `RyukSignWidgetExtension/`, `Tweaks/` (FilePickerFix, SandboxEscapeBlock),
  `AltSourceKit/`, `NimbleKit/` — widget, sandbox tweaks, source-kit; not
  signing. (SandboxEscapeBlock in particular must NOT be brought in
  unexamined.)
- `RyukSign/Backend/Observable/OnDevicePairing.swift` — pairing helper;
  inspect before copying; likely SideStore-adjacent. If the install path
  needs pairing, use IDeviceKitten's own pairing instead.

## Entitlements (read from `RyukSign/Supporting Files/RyukSign.entitlements`)
Feather's file contains:
- `com.apple.developer.associated-domains`: `*.backloop.dev` — Feather's own
  domain; **not needed** for PeakBrowser signing. Omit unless PeakBrowser
  wants associated domains for its own domain.
- `com.apple.developer.associated-domains.mdm-managed`: true — tied to the
  above; omit.
- `com.apple.developer.networking.networkextension`: `packet-tunnel-provider`
  — this is the LocalDevVPN (Apple ID / AltServer VPN) entitlement; **Apple
  ID related — OMIT**.
- `com.apple.security.application-groups`: `group.ryuk2.anoxclan.com` —
  Feather's app group; PeakBrowser needs its **own** group identifier if
  signing storage is shared with an extension, e.g.
  `group.com.speakthepeak.peakbrowser`. Needed only if storage is shared
  across targets; otherwise omit.
- `get-task-allow`: false — standard for release; keep false.
- **Net result: the certificate-only sign + install path needs NO special
  entitlements from Feather's list.** The signing itself is done in-process
  (Zsign using the imported .p12 + .mobileprovision); install
  goes through InstallationProxy/installd, which needs a paired device, not
  an entitlement. If the assembly build adds a file-provider or share
  extension for .ipa handling, that extension's entitlements are a separate
  decision. (Caveat: this is from reading Feather's entitlements file only;
  the assembly worker should re-check once the install path is wired, since
  I did not compile or run anything.)

## Dependencies the assembly build needs
- **OpenSSL** (krzyzanowskim/OpenSSL 3.3.3001) — required by ZsignC. SPM
  dependency in Zsign's Package.swift; the IPASign build notes (AGENTS.md)
  record that its XCFramework headers are flat and need a per-package
  openssl/OpenSSL symlink shim — the assembly worker should reuse that
  known-good approach rather than re-deriving it.
- **IDevice binary xcframework** v0.1.68 (jkcoxson/idevice releases) — via
  IDeviceKitten's Package.swift binary target; needs network fetch at build
  time unless vendored.
- **System frameworks** used by the copied code (from the headers read):
  Foundation, UIKit, OSLog. ZsignC links OpenSSL framework.
- **Core Data** — only if `Storage+Certificate` / `Storage+Signed` are kept
  on Feather's Core Data store; see the design decision in section 5 above.
- No Apple ID / anisette / AltServer / SideStore dependency of any kind.

## Credits (for Settings/About)
- **Feather** — iOS sideloading app (GPL-3.0) by khcrysalis / the Feather
  contributors — https://github.com/khcrysalis/Feather — signing flow,
  Swift signer, certificate handling and install UI adapted from Feather
  2.9.0 / FeatherPlus base.
- **Zsign** — on-device IPA signer (GPL-3.0) — https://github.com/zhlynn/zsign
  (vendored under `Signing/Zsign/`).
- Also keep Feather's `LICENSE` (GPL-3.0) — see `LICENSE-Feather.txt` note
  above — and preserve Feather copyright headers on every copied file.

## Verification NOT yet done (must be done after the copy)
- [ ] `grep -riE "appleid|anisette|altserver|sidestore|LocalDevVPN|AuthKit|Sign in with Apple" <Signing dir>` — must be **0**. (Not run: there is nothing to grep yet — no files were copied.)
- [ ] Brace/paren balance check on every adapted Swift file.
- [ ] No Apple ID strings in user-visible UI; no `RyukSign`/`Feather` strings
      in user-visible UI.
- [ ] Compile check — **could not compile here**: no Xcode/Swift toolchain
      for iOS targets on this Linux VM, and the copy itself is blocked (see
      above). State this honestly in the final report; the assembly build
      worker must compile.
- [ ] Confirm the `PeakBrowserOpenIPA` notification name matches what the
      Browser/Torrent workers emit (they own that side; this module only
      observes it).

## Handoff note for the parent agent
The substantive work — copying ~30 Feather files, stripping Apple ID paths,
rebranding UI, writing SigningCoordinator + Credits, and running the grep-0
verification — is fully specified above but was **not executed** because the
Feather tree failed this session's execution-risk check and the notice
requires the user's go-ahead before processing it. Please confirm with Devon
(or apply his recorded blanket FeatherPlus go-ahead) and re-dispatch the
copy step with this plan attached.

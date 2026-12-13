# BruStore v1.0.2 — build notes (coordinator, 2026-12-05/06)

## v1.3.2 build 37 — refresh wheel on the Sources tab icon (2026-12-13)

- **What Devon clarified.** Build 36 put the refresh spinning
  wheel in the Sources and Today toolbars. Devon (2026-12-13):
  "i meant the spinning wheel would be on the top right of the
  sources tab's icon" — badge-style, overlaying the top-right
  corner of the Sources icon in the tab bar, visible from any
  tab while sources refresh, gone when finished. Build 37
  moves the one wheel there and removes both toolbar wheels.
  Per-row spinners in the Sources list and the source-detail
  "Refreshing…" row (pre-existing) are unchanged.
- **Implementation** (`Shared/BruTabRefreshSpinner.swift`, new).
  SwiftUI's TabView has no tab-icon overlay, so the wheel is a
  `UIActivityIndicatorView` added over the `UITabBar`:
  - Driven by the unchanged build-36 state
    (`BruRefreshActivity` -> `BruSourceStore.isRefreshing`),
    wired in `ContentView` as a TabView background host.
  - Tab bar found by breadth-first search from the host view's
    own hierarchy (cached + re-resolved on every relayout, so
    a rebuilt tab bar is picked up); tab buttons are the bar's
    `UIControl` subviews sorted left-to-right, Sources picked
    by pure-logic sanity checks (exactly 5, real sizes, left
    edges strictly increasing, overlapping the bar) — if the
    layout does not look like the five-tab bar the wheel stays
    hidden rather than badging the wrong tab.
  - Positioned from the Sources button's icon image view frame
    (fallback: synthesized icon frame if the private hierarchy
    surprises): 16 pt wheel, centre 2 pt inside the icon's
    top-right corner, `.medium` indicator scaled 0.8,
    BrewStore orange (#FF6A00) — readable on the tab bar
    material in light and dark.
  - `isUserInteractionEnabled = false` (taps pass through),
    exactly one overlay (tagged; stale wheels from a previous
    controller are cleared), hidden via `stopAnimating` +
    `hidesWhenStopped` when refresh ends, error paths
    included (same state machine as build 36).
  - Reposition triggers: representable update (state flip),
    host `layoutSubviews`/`didMoveToWindow` (rotation, iPad
    resize), KVO on the tab bar's bounds; bounded retries
    (12 x 0.15 s) if the tab bar is not in the hierarchy yet
    at early launch. Never crashes on a surprise hierarchy.
  - Geometry/tab-selection logic is pure Foundation and
    host-tested; the UIKit half is `#if os(iOS)`. One host
    catch: `CGRect.intersects` counts edge-touching as
    intersecting in swift-corelibs-foundation but not on Apple
    platforms, so the overlap check is spelled out strictly —
    same meaning in the suite and on device.
- **Version.** 1.3.2 build 37 in all three places
  (`ipedde.toml`, `Info.plist`, `BrewModels.swift`); toolbar
  test §3, self-update test §7f and orientation test pins
  updated 36 -> 37.
- **Host tests.** `BruBootLagHostTest` 60 -> 81 checks: §4
  source proof now pins the tab-icon wiring in ContentView,
  the toolbar wheels' removal, and the overlay's
  non-interactive indicator; new §5 pins the geometry (badge
  frame math, fallback icon frame, tab selection incl.
  shuffled/wide bars and wrong-count/zero-size/stacked/
  outside rejections). Full suite: 2431 passed, 0 failed
  across all 42 test files (`HOST TESTS: ALL PASSED`, no SKIP
  lines). First full run caught the `intersects` divergence
  above (1 failure); fixed, IPA rebuilt, suite re-run clean.
- **Deliverable.**
  `~/workspace/your_files/BrewStore-v1.3.2-build37.ipa`,
  8,049,183 bytes, MD5 `532ece7672275c8d780f29979ca0b5cd`,
  Info.plist read back 1.3.2/37, bundle
  `com.speakthepeak.brewstore`, min iOS 17.0, unsigned,
  `unzip -t` + testzip clean, ipedle inspect OK (same
  pre-existing StikJIT/flat-namespace/CoreFoundation
  warnings), App Store-style icon embedded (byte-identical to
  `Icon.png`), contents byte-identical to the ipedle build
  output (repackaged Info-ZIP `zip -r -X -9` style, 26
  entries). Binary strings: `BruTabRefreshSpinner` x94,
  `BruTabSpinnerHostView` x24, `BruTabSpinnerGeometry` x5.
  Committed locally; NOT pushed, NOT published — Devon
  decides.

### Honest gaps (v1.3.2 build 37 — host-proven only, NOT verified on a real iPhone)

- Exact corner placement, size and colour need Devon's eyes
  on device: wheel on the Sources icon's top-right while
  refreshing (launch, pull-to-refresh, per-row), visible from
  other tabs, gone when done, taps on Sources still land,
  and after rotating on iPad. The tab bar's private subview
  layout cannot be exercised on the Linux host; if UIKit's
  hierarchy differs from the assumptions here, the wheel
  hides rather than misplacing — Devon would see no wheel at
  all, which is the report to send back.
- Everything else from build 36 stands (boot-lag on-device
  feel, refresh batch killed mid-flight loses that batch's
  data until next launch).

## v1.3.2 build 36 — boot-lag fix + refresh spinning wheel (2026-12-12)

- **Which 1.3.2 this is.** Devon bumped the version to 1.3.2 for
  this build. This 1.3.2 is the published 1.3.1 line (build 31)
  + the App Store-style icon (build 32, committed locally first
  as `5971cfb`) + this boot-lag fix and refresh spinner. It is
  NOT the abandoned file-management 1.3.2 (builds 29–35) in the
  dirty `~/workspace/brustore/` tree, which stays untouched and
  unpublished; build 36 was chosen to avoid any build/filename
  collision with those delivered IPAs. Version 1.3.2 build 36 in
  all three places (`ipedde.toml`, `Info.plist`,
  `BrewModels.swift`); the toolbar test §3, self-update test §7f
  and orientation test pins updated 1.3.1/32 -> 1.3.2/36.
- **What Devon asked for.** "fix the lag when booting it up"
  (70+ sources) and "a spinning wheel when refreshing sources
  that disappears when it's done refreshing sources."
- **Causes found in BrewStore's own code** (host benchmark,
  synthetic 70 sources x 200 apps, sources.json ~11 MB; Linux
  host numbers — device will differ, orders of magnitude are
  the point):
  1. Boot load decoded sources.json record-by-record
     (JSONSerialization whole file + per-record re-encode +
     decode) synchronously before the first frame: ~9.4 s.
     Whole-array decode of the same file: ~1.3 s.
  2. `refreshAll` fetched all 70+ sources unbounded in
     parallel, and EVERY completion re-encoded + atomically
     wrote the whole ~11 MB sources.json on the main thread
     (~815 ms per save, ~49 s across the batch), plus a
     `lastSaveAt` publish each time.
  3. `allApps` re-ran flatMap + dedupe (~84 ms) on every
     access; Today's body reached it ~4x per render (~214 ms),
     categories were an O(apps x categories) scan per render,
     search lowercased three fields per app per keystroke
     (~92 ms), AppsView recomputed update detection 3x per
     render — and every refresh publish (~140 invalidations)
     re-rendered through all of it via the forwarded
     objectWillChange.
  4. Date parsing allocated + mutated an ISO8601DateFormatter
     and a DateFormatter per app with a string date, in both
     the tolerant decoder and the source parser.
  5. The launch self-update check waited behind the entire
     source refresh before it could show the popup.
- **Fixes.**
  - Load: whole-array fast path in `BruStorePersistence.
    loadRecords`; anything it rejects (non-object record,
    wrapper dict, corrupt JSON) falls through to the v1.0.12
    record-by-record path unchanged — damaged rows, drop
    reporting, unreadable handling identical. Two pathological
    hand-edited-file divergences, both strictly more tolerant
    and impossible in a file BrewStore itself wrote: a `1e400`
    number now loads with that field nil instead of the whole
    file being reported unreadable (V112 test updated), and
    duplicate JSON keys resolve first-wins (direct decode)
    instead of last-wins (the old JSONSerialization round-trip;
    V112 fixture de-duplicated). One cosmetic difference:
    fast-path nested/field drop details carry no `record[N]`
    prefix (dropped records still do; they only come from the
    fallback).
  - Refresh: bounded concurrency (6 in flight, was unbounded);
    each source still publishes the moment its fetch lands;
    write-back saves defer to ONE save at the end of the batch
    (`saveAfterRefresh`); explicit user actions (toggle,
    remove, add) still save immediately, batch or not.
  - Save: per-source encode cache (value-validated) — a save
    re-encodes only changed sources; the joined result is the
    same JSON array the old whole-array encode produced
    (host-asserted as parsed JSON — corelibs JSONEncoder key
    order is nondeterministic, so byte identity was never a
    property of the old file either).
    `lastSaveError` publishes only on change.
  - Catalogue cache: `BruCatalogue` (deduped apps + precomputed
    lowercase search text + categories) built once per sources
    change; `allApps`/`allTweaks` read the cache. Today reads
    the catalogue once per render and passes lists down;
    search is a `contains` over precomputed text (field
    boundaries preserved with a `\u{1}` separator, so results
    are exactly the old three-field OR). AppsView computes
    update detection once per render pass.
  - Date formatters: one immutable cached instance per format
    in both `BruTolerantDecode.parseDateString` and
    `BruSourceParser.parseDate`.
  - Launch: self-update check runs concurrently with the
    source refresh instead of after it. Same check, same
    popup wording, same silence on failure.
  - Behaviour otherwise unchanged: same features, same UI,
    same data; tolerant/non-destructive persistence rules
    stand; sources still refresh on launch/foreground/manual
    exactly as before.
- **Spinning wheel.** `BruRefreshActivity` (pure state machine:
  batch depth + in-flight source ids) drives
  `BruSourceStore.isRefreshing`, published only on the
  false<->true flip. Visible while any refresh runs — launch,
  foreground, pull-to-refresh, per-row refresh — including the
  gaps between concurrency waves and overlapping batches;
  hides when everything finishes, error paths included (every
  finish is in a `defer`). Placement: Sources toolbar leading
  (wheel + "Refreshing…") and Today toolbar trailing (wheel).
  Non-blocking; per-row spinners unchanged.
- **Host tests.** New `BruBootLagHostTest` (activity state
  machine incl. overlapping/all-failed/stray finishes,
  catalogue build, fast-path load + damaged fallback,
  catalogue-cache invalidation, save-encode cache JSON
  equivalence, loopback refresh: wheel visible during/hidden
  after incl. a failing source, concurrency peak <= 6 and
  >= 2, batched save landed, no-enabled-sources shows no
  wheel, single-row refresh drives the wheel, view wiring
  source proof). Full suite: 2410 passed, 0 failed across all 42 test files
  (single uninterrupted run, `HOST TESTS: ALL PASSED`; no
  SKIP lines — every disk section ran). This run also
  covers the build-32 icon change (build 32 skipped the suite).
- **Deliverable.** `~/workspace/your_files/BrewStore-v1.3.2-build36.ipa`,
  8,038,928 bytes, MD5 `261efcb3cef8663d04e126c45ed93666`,
  Info.plist read back 1.3.2/36, bundle
  `com.speakthepeak.brewstore`, min iOS 17.0, unsigned,
  `unzip -t` + testzip clean, ipedle inspect OK (same
  pre-existing StikJIT/flat-namespace/CoreFoundation warnings),
  App Store-style icon embedded (byte-identical to `Icon.png`),
  contents byte-identical to the ipedle build output
  (repackaged Info-ZIP `zip -r -X -9` style, 26 entries).
  Binary strings: `BruRefreshActivity` x18, `BruCatalogue` x24,
  `isRefreshing` x6. Committed locally; NOT pushed, NOT
  published — Devon decides.

### Honest gaps (v1.3.2 build 36 — host-proven only, NOT verified on a real iPhone)

- Actual boot-time improvement only Devon can feel on device
  with his 70+ sources; host benchmark numbers are Linux-host
  magnitudes, not device timings. On-device steps: (1) cold
  launch — Today should be scrollable immediately, wheel
  spinning top-right until refresh lands, then gone;
  (2) Sources tab during refresh — wheel + "Refreshing…" top
  left, toggles/Add Source still usable, wheel disappears
  when done; (3) pull-to-refresh — wheel shows and hides;
  (4) per-row refresh — wheel shows for that one source;
  (5) search Today — results same as before, typing smooth;
  (6) toggle a source off/on — apps drop/return in the same
  tap, and the toggle survives a relaunch.
- A refresh batch killed mid-flight (app swiped away) loses
  that batch's refreshed data — the next launch refreshes
  again. Toggles/removes/adds during a batch still save
  immediately.
- SwiftUI spinner placement is source proof + logic tests;
  Devon to confirm it reads clearly on device.

## v1.3.1 build 31 — update apps (2026-12-08)

- Version 1.3.1 build 31 in all three places (`ipedle.toml` —
  double d —, `Info.plist`, `BrewModels.swift`). The v1.1.4 toolbar
  test, the self-update test §7f and the orientation test all
  hard-pin the build number — updated 30 -> 31 in all three.
- **What it does.** The Apps tab has a new **Updates** section at
  the top — only when updates exist; when nothing is updatable the
  section is absent, so the tab stays uncluttered. No new tab.
  Each row shows the app's name/icon, installed version ->
  available version, and an **Update** button; the section header
  shows the update count ("1 update" / "N updates") and an
  **Update All** button.
  - Detection: each library app's installed version against the
    NEWEST listing of the same bundle ID across ENABLED sources
    only (the section reads `BruSourceStore.allApps`, which is
    enabled-sources-only — a disabled source's listing never
    reaches detection). Matching is by bundle ID regardless of
    where the library app came from (source download or IPA
    import). Version comparison is numeric per component ("1.10"
    > "1.9", "2.0" > "1.9.9", "1.0" == "1.0.0") — never plain
    string comparison. An app counts only when the source version
    is strictly newer. A source listing with an unparseable version
    ("1.0-beta", "v1.2", "") or no download URL is never listed;
    an installed version that is unparseable, equal, or newer than
    every source version is never listed. `.tipa` exactly like
    `.ipa` (the download file name keeps the extension).
  - Update flow: tapping Update downloads the new version through
    the same downloader as Get (retry + Range resume + live
    progress + Cancel, same Downloads/ folder, same file-name
    rule), then `BruLibraryStore.updateAppFile` swaps it into the
    SAME library record in place (same id, dateAdded kept, chosen
    tweaks + signing options carried over, icon refreshed from the
    new file when it has one). The updated app lands UNSIGNED,
    ready to sign/install from its row through the normal Sign/Edit
    flow — never auto-signed, never auto-installed. The old file is
    deleted (from Apps/ or Signed/), the replacement always lands
    in Apps/. If the download fails, a plain alert names the app
    and the reason ("Could not update <name>: <reason>") and the
    old version is left untouched — the store only replaces after
    the new file is in place and readable; an unreadable package
    (corrupt download, HTML error page saved as .ipa) is refused
    the same way, and a record deleted mid-download reports
    plainly instead of crashing.
  - Update All downloads the updates one by one in order
    (sequential — parallel downloads would fight over the same
    downloader state and the same record) and reports the outcome
    in a plain alert ("Updated N apps." + which failed and why +
    which need payment + whether it was stopped). Per-row Update
    buttons are disabled while Update All runs, and Update All is
    disabled while any per-row update runs, so the queue is never
    double-driven. Cancelling stops the run; apps already updated
    stay updated.
  - Paid apps: an update for an app already purchased (a record in
    purchases.json) is FREE — it never asks to pay again. A paid
    app never purchased shows its price / "Pay" button instead of
    Update and opens the same payment sheet Get uses (Pay / unlock
    code / Patreon); the update starts only after a successful
    payment. Update All SKIPS apps that need payment (it never
    opens a payment sheet mid-run) and names them in its report,
    so the user can pay for them one by one. First-time Get
    behaviour is untouched.
  - Refresh: the list recomputes from the live library + sources
    stores, so it refreshes whenever sources refresh and whenever
    the Apps tab appears (onAppear -> reconcile). No separate
    background polling, no new scheduled work.
- **Logic.** Pure `BruAppUpdates`
  (`Sources/BrewStore/Sources/BruAppUpdates.swift`, Foundation
  only): `parseVersion` (nil for anything but dot-separated
  ASCII digits; leading zeros stripped), `compareVersions`
  (digit-length then lexicographic per component, so a 30-digit
  component cannot overflow an Int; missing trailing components
  count as zero), `availableUpdates(libraryApps:sourceApps:)`
  (newest parseable listing per bundle ID wins, first wins on a
  tie), `needsPayment(for:purchasedBundleIDs:)`,
  `resolveUpdateInfo` (file values win, then source listing,
  then old record — an update never blanks a field),
  `applyUpdate` (same record, unsigned, expiry cleared),
  `summary(updated:failed:skippedPayment:cancelled:)` (plain
  language). `BruLibraryStore.updateAppFile` (in BrewStores.swift)
  mirrors `importIPA`'s move/copy + plist/icon read, then applies
  the swap and clears the JIT mark with the signed binary.
- **Host tests.** New `BruAppUpdatesHostTest` (127 checks):
  version comparison (1.10 vs 1.9, equal, multi-component,
  leading zeros, 30-digit no-overflow, unparseable), detection
  (newer / same / older / installed-newer / no match / no
  download URL / unparseable either side / newest-of-two
  listings / library order), the paid-app gate (paid unpurchased
  / paid purchased / free / price-0 / Patreon / another app's
  purchase), resolve + applyUpdate (file-wins, fallbacks, same id,
  dateAdded kept, tweaks + options carried, expiry cleared, icon
  kept when the new file has none), the Update All summary
  strings, `.tipa` == `.ipa`, source proof the Apps tab wires the
  section / count / Update All / enabled-only detection / payment
  sheet / failure alert / outcome report, and a real disk section
  (import v1.0 -> update to 2.0 on the real store: same id,
  version bumped, unsigned, old file gone, new file in Apps/,
  tweaks + options carried; missing file / unreadable package
  leave the old version; a signed record's Signed/ file is
  deleted and the replacement lands in Apps/ unsigned; missing
  record throws). `make-small-ipa.py` takes an optional version
  argument for the update-v2.ipa (2.0) fixture.
- **Two fixes the suite caught while building.**
  - `BrewStores.swift` now references `BruAppUpdates`, so all 13
    host-test compile blocks that build the real store had to add
    `BruAppUpdates.swift` — the first full-suite run failed to
    compile `BruSignedAppIconV119HostTest` until that was done.
    (Any future file `BrewStores.swift` references needs the same
    treatment in `run-host-tests.sh`.)
  - The AppsDialog host test counts real-Binding presentations in
    AppsView (6 -> 8: the two new Updates alerts use the same
    real-Binding pattern).
  - The orientation test compares the delivered IPA against the
    source build, so it fails until the new IPA is delivered —
    build the IPA first, then run the suite.
- **Type-checker split (AppsView).** Adding the section + two
  alerts + payment sheet pushed `libraryContent` and then `body`
  past what the compiler type-checks in reasonable time. Split
  the same way the file already splits: the Updates section is
  its own `updatesSection` property, the in-flight import row is
  its own `importingRow(_:)` function, and the navigation stack +
  first presentations (edit sheet, App options dialog, Delete
  alert) are their own `appsNavigationContent` property, with the
  remaining sheets/alerts chained onto it in `body`. No behaviour
  changed — sheets/alerts attached to an ancestor work the same.
- **Deliverable.** `~/workspace/your_files/BrewStore-v1.3.1-build31.ipa`,
  7,914,017 bytes, MD5 `a95865cbca3f943ff6bca6aa0cd0fc4a`,
  Info.plist read back 1.3.1/31, bundle
  `com.speakthepeak.brewstore`, min iOS 17.0, unsigned,
  `unzip -t` clean, Python testzip clean, ipedle inspect OK.
  Binary strings: `BruAppUpdates` x158, `BruAppUpdateError` x41,
  `BruSelfInstallPromptWatch` x34 (build-29 countdown fix),
  `BruSourceBackup` x4 (build 30), zero v1.3.2-only symbols
  (`BruFileManager`, `BruArchive`, `BruPlist`, `BruFileNavigator`,
  `BruFileOps`, `BruImageViewer`, `BruVideoPlayer`,
  `BruCertificateMatch` all 0). "Update All" does not appear as
  contiguous bytes in the binary — it is a 10-character Swift
  string literal stored in small-string form (same documented
  encoding as other short literals); the Updates code is proven
  in by `Updates` x183 and `updateAppFile` x12, and the label is
  asserted in source by the host test. Builds 28/29/30 MD5s
  unchanged. Nothing published — IPA only, Devon decides.
- **Full host suite: 1751 passed, 0 failed** (32 test binaries,
  incl. the new updates test 127/127; the orientation test passes
  now the build-31 IPA is delivered).

### Honest gaps (v1.3.1 build 31 — host-proven only, NOT verified on a real iPhone)

- The Updates UI is source proof + logic tests (SwiftUI does not
  compile on the Linux host). On-device steps: (1) add a source
  with a newer version of an installed app — the Updates section
  appears at the top of the Apps tab with the count, showing
  installed -> available; (2) tap Update — it downloads with
  progress, the row becomes the new version UNSIGNED, the old
  file is gone, and signing/installing from the row works as
  normal; (3) Update All with two updates — both land, alert
  reports "Updated 2 apps."; (4) an already-purchased paid app
  updates without asking to pay; a paid app never purchased shows
  Pay and opens the payment sheet; (5) no section when nothing is
  updatable, and no update listed for a same/older version, a
  disabled source, or an app in no source.
- Host icon note: the Linux UIImage stub's `pngData()` returns
  nil, so host imports never cache icons — the disk test proves
  the icon bytes are readable from the fixture and that an
  existing icon name survives the swap, but the on-device
  icon-refresh path (new file's icon overwriting `<id>.png`)
  still needs Devon's phone to confirm.
- The build-29 countdown fix, build-30 backup, Patreon login and
  the build-28 scroll fix still await the same on-device checks
  as before.

## v1.3.1 build 30 — source backup export / import (2026-12-08)

- Version 1.3.1 build 30 in all three places (`ipedle.toml` —
  double d —, `Info.plist`, `BrewModels.swift`). The v1.1.4 toolbar
  test, the self-update test §7f and the orientation test all
  hard-pin the build number — updated 29 -> 30 in all three.
- **What it does.** The Add Source sheet has a new Backup section
  with Export Sources… and Import Sources… — no new tab, no other
  entry point.
  - Export writes every source URL in the list (all of them, not
    only enabled ones, in list order, one URL per line) to
    `BrewStore-sources-backup.txt` and offers it through a
    ShareLink, so it can be saved to Files. Only http(s) URLs are
    written: a local file:// source (an imported repo JSON) has no
    URL another device could re-add, so it is skipped, as is any
    source with an empty or unparseable URL — and the sheet says
    plainly how many URLs it wrote ("Exported N source URLs").
  - Import opens a .txt file picker (`.plainText`), reads the
    file top to bottom, and adds each URL one by one through the
    normal store flow (`BruSourceStore.addSources` — the same
    validation/fetch the Add Source menu uses). Blank lines are
    skipped; a URL already in the list is skipped as a duplicate
    (including a repeat inside the same file); an invalid line is
    counted, not fatal. Import only adds — it never wipes or
    replaces the existing list. When it finishes, an "Import
    finished" alert says plainly what happened, e.g. "Added 3
    sources. Skipped 2 duplicates. 1 line was not a valid source
    URL." HTTP sources import without the sheet's HTTP warning
    gate (the backup is the user's own file); each HTTP source
    still shows its "HTTP — not encrypted" label in the list.
- **Logic.** Pure `BruSourceBackup` (`Sources/BruSourceBackup.swift`,
  Foundation only): `render(urlStrings:)` -> (text, written),
  `parse(text:existingURLs:)` -> ordered `toAdd` + duplicate /
  invalid counts (handles CRLF and a leading UTF-8 BOM),
  `decode(_:)` (UTF-8, UTF-16 fallback), `summary(added:
  duplicates: invalid:)` (plain language). The view calls parse,
  then `addSources(urlStrings: parsed.toAdd)`, then reports the
  summary — the picker/share UI is source proof + logic tests.
- **Host tests.** New `BruSourceBackupHostTest` (39 checks):
  render order + skipping, parse blanks / duplicates / invalid /
  CRLF + BOM, summary strings, render -> parse round-trip
  (including re-importing the same file being all duplicates),
  UTF-8 / UTF-16 decode, and source proof that the sheet wires
  Export / Import, passes ALL sources to render, offers the file
  through a ShareLink, imports through the normal add flow, and
  never removes or wipes anything in the import path.

### Honest gaps (v1.3.1 build 30 — host-proven only, NOT verified on a real iPhone)

- The picker and share-sheet UI are source proof + logic tests
  (SwiftUI does not compile on the Linux host). On-device steps:
  (1) add 2–3 sources, export, save the .txt to Files, check it
  holds one URL per line in list order; (2) delete a source,
  import the backup, check it comes back and the alert reports
  "Added 1 source."; (3) import the same file again — nothing
  added, duplicates reported; (4) import a file with a blank line,
  a bad line, and a good URL — good one added, bad one counted.

## v1.3.1 build 29 — Patreon login + countdown fix (reconstructed source, 2026-12-08)

- Version 1.3.1 build 29 in all three places (`ipedle.toml` —
  double d —, `Info.plist`, `BrewModels.swift`). The v1.1.4 toolbar
  test, the self-update test §7f and the orientation test all
  hard-pin the build number — updated 28 -> 29 in all three.
- **Reconstruction.** This tree is NOT a continuation of the
  v1.3.2 working tree. The public repo held only the v1.3.0 commit
  (2a69cbb) and the working tree had moved on to v1.3.2
  build-35-partial, so the exact v1.3.1 source existed nowhere
  clean. This tree was rebuilt from the v1.3.0 commit plus ONLY
  the v1.3.1 changes, extracted from the dirty tree (read-only)
  and verified hunk by hunk:
  - Included: Patreon login in Settings (mandatory for Patreon
    payments, no trust fallback) — new `BruPatreon.swift` +
    `BruPatreonAuth.swift` (clean copies), `BruApp.patreonTiers`,
    Patreon-verified purchase state, Settings Patreon section,
    payment-sheet Patreon check (incl. the build-28 single-root
    `.task` fix and `BruPatreonRefreshCoalescer` actor), HTTPS
    callback redirect
    `https://brew-store.github.io/patreon-callback.html`, tutorial
    URL
    `https://www.patreon.com/portal/registration/register-clients`,
    no shipped client secret; duplicate-app dedup
    (`BruSourceParser.dedupedApps`, `BruSourceStore.allApps`,
    load-time in-memory dedup); Patreon + identity host tests.
  - Deliberately left out (v1.3.2 line, stays unpublished):
    file management, navigation rework, ZipLimits/streaming
    extract, plist/text editors, media viewers, build-35 partial
    files, and the v1.3.2 C targets (CBZip2/CLZMA/CUnrar).
  - The dirty v1.3.2 tree (`~/workspace/brustore/`) was NOT
    touched by this reconstruction and is preserved as-is.
- **Countdown fix (the build-34 watcher + the build-36
  installd-fetch signal, ported onto v1.3.1).** Triggering a
  self-install arms the pure `BruSelfInstallPromptWatch` and does
  NOT start the countdown. Two Install signals, either one
  starts the countdown/suspend path:
  - Lifecycle: the app backgrounded after the prompt (build 34).
  - installd fetch (build 36, NEW): installd only fetches the
    `.ipa` from BrewStore's own embedded OTA server AFTER the
    user taps Install (the manifest is fetched before the
    prompt), so a fetch observed while armed IS Install —
    even when tapping Install leaves the app in the foreground
    and the lifecycle alone would have concluded Cancel. The
    server fires `onIPAFetch` from its `/app.ipa` handler only
    (never from `/manifest.plist`); `BruDirectOTAInstaller`
    sets the hook when the server starts; the watcher ignores
    it unless armed for BrewStore's own bundle ID. A fetch
    during the 1.5 s Cancel grace window wins over Cancel,
    exactly like backgrounding.
  - Cancel (prompt dismissed, app active again, never
    backgrounded, no fetch, grace delay elapsed) starts no
    countdown and suspends nothing. The countdown itself is
    unchanged: title "3" → "2" → "1", one second each,
    subtitle exactly "app will close in 3 seconds", suspend via
    the standard `perform(suspend)` trick, only for
    `com.speakthepeak.brewstore`, never for another app. No
    "did you tap Install?" prompt was added.
- **Publish note.** This build REPLACES the build-28 asset on
  the v1.3.1 GitHub release (same tag, same asset name
  `BrewStore-v1.3.1.ipa`); BrewStore-Source's size/versionDate
  were updated for it. A phone already on 1.3.2 will not be
  offered 1.3.1 by self-update (lower version) — install the
  new 1.3.1 IPA manually.
- Honest limits (host-proven only, NOT verified on a real
  iPhone): the countdown's Install signal is the installd
  fetch — only Devon can confirm on device that tapping
  Install shows the countdown and tapping Cancel shows
  nothing. The SwiftUI/UIKit halves are source proof + logic
  tests (they don't compile on the Linux host).

## v1.3.0 — self-update + countdown + launch update check (2026-12-06)

- Version 1.3.0 build 25 in all three places (`ipedle.toml` —
  double d —, `Info.plist`, `BrewModels.swift`). Devon's request
  (2026-12-06 19:38 CST, also his go-ahead for the publish plan,
  with this feature included in the GitHub release): Settings gets
  an "Update BrewStore" button; installing BrewStore through
  BrewStore (IPA file or Update button) shows a 3-2-1 countdown
  popup then minimizes the app; the app checks for updates every
  launch and pops up "Update Found" when one exists.
- Repo identity in exactly ONE place: `BruSelfUpdate` in
  `Sources/BrewStore/Sources/BrewSelfUpdate.swift` — org
  `Brew-Store`, repo `BrewStore`, endpoint
  `https://api.github.com/repos/Brew-Store/BrewStore/releases/latest`
  built from those two constants (no hardcoded string anywhere
  else). No API key needed. If Devon renames the repo at publish
  time, the two constants are a one-line change.
- Settings → "Update BrewStore" (`SettingsView.swift`
  `updateSection` + `runSelfUpdate`): fetches the latest release,
  pre-flight first (no certificate = plain message "No
  certificate configured — add a certificate in Settings →
  Certificates first"; already-latest = "You're on the latest
  version", no download), downloads the release IPA asset
  (`browser_download_url`, NOT the source zip) to Downloads/,
  defensively refuses any downloaded file whose bundle ID is not
  `com.speakthepeak.brewstore`, signs with the default certificate
  + Keychain password (Settings defaults, no tweaks — same
  `BruSignEngine` as the signing sheet), upserts the signed record
  into the library, installs via the direct OTA path
  (`BruDirectOTAInstaller` — genPlist → itms-services), then
  deletes the downloaded UNSIGNED .ipa (never the signed file,
  never the running app). Status line under the button reports
  each step in plain words.
- Self-install countdown (`Signing/BrewSelfInstallCountdown.swift`,
  UIKit-only): triggered from `BruDirectOTAInstaller.install`
  AFTER the itms-services link is opened (both the direct open
  and the iOS 18 Safari fallback) — the install is handed off to
  iOS before anything counts down. `beginIfSelf(bundleID:)` fires
  ONLY when the installed bundle ID is exactly
  `com.speakthepeak.brewstore`; any other app is a no-op. The
  popup is a real UIAlertController presented on the top-most view
  controller (so it appears over the signing sheet too — a
  SwiftUI .alert on ContentView cannot present while a sheet is
  up), title "3" → "2" → "1", one second each (the "1" shows for
  its full second), subtitle exactly "app will close in 3 seconds"
  (Devon's exact words), then the popup dismisses and the app
  suspends. Covers BOTH routes with one hook: a BrewStore IPA
  file (import → sign → Install/auto-install) and the Update
  button both go through `BruDirectOTAInstaller.install`.
- THE SUSPEND MECHANISM (state it plainly): iOS has no public
  "minimize" API. This uses the standard trick sideloaded stores
  use: `UIApplication.shared.perform(NSSelectorFromString("suspend"))`.
  UIApplication has a private -suspend method; the selector is
  formed with NSSelectorFromString because #selector cannot name
  a private method in Swift. The OTA server keeps serving the
  signed .ipa after the suspend (it holds a background task + the
  120s grace period — see BruDirectOTAInstall.swift), so installd
  can still fetch it.
- Launch update check: `BrewStoreApp` runs
  `state.checkSelfUpdateOnLaunch()` once per launch
  (`BrewStoreState.updateFound`, `BrewStores.swift`). Any failure
  — no network, no release yet (the repo does not exist until the
  publish step), unparsable answer — is silent: no popup, no
  error. When a newer version exists, ContentView shows a native
  alert titled "Update Found" with the message "Go to settings to
  Update BrewStore" (Devon's exact words), buttons "Go to
  Settings" (jumps to the Settings tab — TabView now has a
  selection binding) and "Dismiss". The popup NEVER auto-downloads
  or auto-installs; the real binding nils `updateFound` on any
  dismissal (v1.1.0 lesson).
- Linux host note: `BrewSelfUpdate.swift` needs
  `#if canImport(FoundationNetworking)` / `import
  FoundationNetworking` for URLSession on Linux (same guarded
  form as BrewDownloader.swift). The countdown presenter file is
  NOT compiled in host tests (the host UIKit stub is UIImage-only).
- Orientation lock (Devon, 2026-12-06 20:05 CST, folded in
  BEFORE the final build): iPhone portrait-only, iPad portrait +
  landscape left + landscape right, no upside-down anywhere.
  Where the keys live: the source Info.plist is used as-is by
  ipeddle — proved by comparing the delivered v1.2.0 IPA's plist
  (iPhone Portrait+LandscapeLeft+LandscapeRight, iPad +UpsideDown)
  against the source file (identical values); ipedle.toml has no
  orientation keys. So the edit is in the source Info.plist:
  `UISupportedInterfaceOrientations` = [Portrait],
  `UISupportedInterfaceOrientations~ipad` = [Portrait,
  LandscapeLeft, LandscapeRight]. New host test
  `BruOrientationHostTest` parses BOTH the source plist and the
  DELIVERED IPA's Info.plist (unzip -p + PropertyListSerialization);
  it fails loudly if the IPA is missing, so it runs AFTER the
  ipeddle build + repackage step, not before — see the test header.
  The IPA path's version is read from the source plist, so no
  per-bump hardcoding.
- New host test `BruSelfUpdateHostTest` (81 checks): real logic
  for release decode, version compare (incl. 1.10.0 > 1.9.0 and
  leading-v tags), check-result mapping (nil release / no IPA
  asset / same / older = silent or upToDate), trigger detection
  (exact bundle-ID match only), countdown machine (titles exactly
  3, 2, 1), button pre-flight (no cert / up-to-date / ready /
  failed check); source proof for repo identity in one place,
  Devon's exact strings, the suspend call, hook-after-handoff
  ordering, launch-check wiring, no auto-download from the popup,
  and the Settings flow (no-cert message, unsigned deletion on
  every path past the download, signed file never deleted).
  Assembly: `BrewStores.swift` now references `BruSelfUpdate`,
  so `BrewSelfUpdate.swift` had to be added to ALL ELEVEN inline
  compile blocks in run-host-tests.sh that list BrewStores.swift
  (the first full run failed only on BruSignedAppIconV119HostTest's
  compile for exactly this) — any future file BrewStores.swift
  references needs the same treatment.
- Full suite: 1940 passed, 0 failed (1842 v1.2.0 + 81 self-update
  + 17 orientation), exit 0, ALL PASSED.
- Honest gaps: host-proven only, NOT verified on a real iPhone.
  The countdown, the suspend, the launch popup and the real update
  round-trip are only verifiable on device AFTER the publish step
  (the GitHub repo does not exist yet at build time, so the launch
  check currently returns silent/unavailable on every launch).
  Do NOT do any GitHub publishing in this build — that is separate
  work after v1.3.0 lands.

## v1.2.0 — tap-anywhere app rows (2026-12-06)

- Version 1.2.0 build 24 in all three places (`ipedle.toml`,
  `Info.plist`, `BrewModels.swift`). (Devon renamed it from
  v1.1.10 mid-queue, 2026-12-06 18:42 CST; build kept
  incrementing, not reset.)
- Devon's request (2026-12-06 18:41 CST, confirmed for signed
  rows too 18:45 CST): "make it so clicking anywhere on an
  unsigned app icon makes the Sign/Edit menu popup, rn it only
  shows up when clicking the title of the app icon".
- Cause: the Apps-tab row IS one Button wrapping the whole
  HStack (`AppsView.swift` `appRow`, `Button { actionApp = app }`
  with `.buttonStyle(.plain)`), but it had NO `.contentShape`
  anywhere — the classic List + plain-Button hit-testing gap:
  taps only land on the text, not on the icon or the
  transparent areas.
- Fix: `.contentShape(Rectangle())` on the row Button, so the
  full row rect (icon, title, subtitle, pills, chevron, empty
  space) opens the Sign/Edit confirmationDialog. The Button +
  `.buttonStyle(.plain)` stay; NOT replaced with an
  `.onTapGesture`. Long-press contextMenu untouched. One row
  builder serves signed and unsigned rows, so the fix covers
  both.
- New host test `BruAppRowTapHostTest` (source proof only —
  SwiftUI views cannot compile on the Linux host): Rectangle
  content shape present on the Button (after .plain), Button
  still sets `actionApp`, no `.onTapGesture`, contextMenu
  still present, dialog still bound to `actionApp` with Sign /
  Edit / Install / Cancel, single `appRow(app)` call site, no
  separate signed/unsigned row builder.

## v1.1.9 — signed-app icon fix attempt + Edit-sheet one-line row (2026-12-06)

- Version 1.1.9 build 23 in all three places (`ipedle.toml`,
  `Info.plist`, `BrewModels.swift`).
- Devon's requests (2026-12-06 17:35–17:36 CST): "could you
  just try to fix it" (signed apps still show the letter tile on
  1.1.7) + "can you make the Extra Injection Files + Add
  dylib/deb in one line" (in the Edit menu). Fix attempt, no more
  diagnostics — belt and braces, every link hardened.
- (1a) SIGN-TIME FALLBACK: new `resolveSignedIconPNG` in
  `BrewStores.swift` — priority: signed file → library app's
  cached icon bytes → library app's unsigned file → unsigned
  sibling (same bundleID) cached bytes → sibling file; returns
  the bytes + a source tag. `upsertSigned` now resolves the icon
  through it in every branch (insert, flip, re-sign), so no
  branch can produce a signed record with nil icon while any
  copy of the icon is reachable.
- (1b) BACKFILL FALLBACK: the reconcile icon backfill now reads
  the signed file via `BruIpaInfo.iconData` (raw bytes — the old
  `read().icon?.pngData()` needs a real UIImage and could never
  be proved on the Linux host), adopts an already-cached
  `<recordID>.png` FIRST, then falls back per bundleID to an
  unsigned sibling's cached bytes, then the sibling's file.
  Fallback rescues are logged.
- (1c) SIGN-TIME LOGGING: new `logSignedIconOutcome` — one
  signing-log line per sign (byte count, which source the bytes
  came from, the record's icon name, or cache-write failure /
  letter-tile outcome). A future failure leaves evidence.
- (1d) DUPLICATE-ROW AUDIT — two real holes found and closed:
  a bundle-ID change at sign time misses BOTH upsertSigned
  branch 3 and `BruLibraryReconcile.merge` step 2 (both match
  unsigned rows by the SIGNED bundleID), so a new signed record
  was created with nil icon while the unsigned row kept the
  icon; and merge's insert uses iconFileName nil (rescued only
  by a later reconcile's backfill, which runs on the pre-merge
  snapshot). Closed by the sign-time resolver (all branches) +
  the backfill sibling fallback. Also closed: the
  empty-bundleID fall-through — branches 2/3 need a non-empty
  bundleID and the insert guard fails when the record exists,
  so a second sign did nothing at all; a final `else` now
  updates the existing signed record by fileName in place and
  fills its icon. `fillMissingIcon` now returns the resulting
  name and clears a stale name (file gone) before re-filling.
- (1e) VIEW LOADER re-verified, NOT changed: `BruAppIconView`
  taskID changes letter → file:<path>, loader marks only on
  success, `resolvedImage` returns loader.image for .localFile,
  nil for .letter — the audit proves the break is upstream.
- (2) EDIT SHEET: `BrewEditAppView.swift` Injection section —
  "Extra injection files" + a compact `Label("Add",
  systemImage: "plus")` button (same pattern as the Tweaks row),
  `.lineLimit(1)` on the row text and the button; empty-state
  caption stays its own line; picker behaviour unchanged (same
  fileImporter).
- Host tests: new `BruSignedAppIconV119HostTest` (41 checks,
  PASS 41/41 in the full run; §0 positive control, §1
  `<recordID>.png` adoption, §2 insert-branch library-app
  cached-bytes fallback + bundle-ID-change duplicate-row end
  state, §3 sibling cached-bytes fallback + §3b sibling file
  path, §4 backfill fallback per bundleID (cached-bytes AND
  file sub-cases), §5 backfill adoption, §6 empty-bundleID
  close, §7 existing icon survives re-sign, §8 Edit-sheet
  one-line row source proof, plus log-line assertions).
  HOST LIMITATION (documented in the test): `importIPA`
  cannot extract an icon on Linux — the UIKit stub's
  `UIImage(data:)` always returns nil — so the "unsigned row
  shows its icon" state is seeded by hand (write the @2x bytes
  to Cache/Icons/<id>.png + set iconFileName); the on-device
  import path is covered by the v1.0.2-era tests and by Devon's
  own report (unsigned shows its icon on device). Full suite
  green: **1825 passed, 0 failed** (1784 in v1.1.8 + 41 new;
  reconciled across all three count formats in the log —
  1407 colon-format + 418 PASS n/n + 96 BruParserV113HostTest
  "96/96 passed" — no regressions, no lost checks). Log:
  `~/workspace/goals/brustore-ios-alternative-app-store/hidden_files/v1.1.9-full-suite.log`.
  Updated: v1.1.7 icon test §3 (fillMissingIcon now returns the
  name; four call sites, "never overwrites" now asserts the
  early return), toolbar §3 → 1.1.9/23.
- BINARY VERIFICATION NOTE (do not re-investigate): the
  first literal segments "Icon backfill (" and "Signed icon ("
  do NOT appear in `strings`/grep of the delivered binary, and
  that is NOT a missing-log bug. Swift emits the ≤15-byte first
  segment of an interpolated string as an inline small-string
  immediate, not as a data-section C string — proven with a
  minimal repro (x86_64 stores "Icon bac" + "kfill (" as 8-byte
  `mov` immediates; arm64 splits them into movz/movk
  halfwords, so no contiguous bytes exist to grep). The code
  IS in the binary: the host suite's §4 log assertions read
  the LIVE signing-log snapshot (not the source) and passed,
  and `BrewStores.swift.o` carries both copies of the
  backfill/resolver sibling strings ("unsigned sibling cached
  icon" / "unsigned sibling file" ×2 each). Future binary
  checks for interpolated log lines must use the live log or
  the later segments, never a grep for the first segment.
- DELIVERED: `~/workspace/your_files/BrewStore-v1.1.9.ipa`,
  7,744,568 bytes, md5 cb49384b72dff4c2bbdd4c8f610ddef6, 1.1.9
  build 23, ipeddle inspect OK (Info.plist reads back 1.1.9/23,
  bundle com.speakthepeak.brewstore, min iOS 17.0, arm64,
  SDK 18.6, Result OK — same warnings as v1.1.8: StikJIT
  17.4 vs min 17.0, flat-namespace symbol, CoreFoundation
  re-export), unzip -t + testzip clean, Info-ZIP repack (same
  26-entry set, all size+CRC identical). Delivered binary has
  the new `resolveSignedIconPNG` / `fillMissingIcon` symbols,
  "unsigned sibling" source tags, and the 1.1.7 "Import/Export
  pairing file" strings.
- Honest gaps: host-proven only, NOT verified on a real iPhone —
  the signed-row icon and the one-line Injection row are only
  verifiable on device (queue file's on-device steps). If the
  icon still shows the letter on 1.1.9, Devon should send the
  new signing-log icon-outcome lines.

## v1.1.8 — Swift signer REMOVED, Zsign only (2026-12-06)

- Version 1.1.8 build 22 in all three places (`ipedle.toml`,
  `Info.plist`, `BrewModels.swift`).
- Devon's report (2026-12-06 17:24 CST): "does the swift signer
  actually work? for me it says integrity could not be verified,
  just remove it" + "keep zsign". IPAs the built-in Swift signer
  produced failed to install on device. The fix is removal, not
  repair.
- DELETED `Sources/BrewStore/Signing/SwiftSigning/` (6 files:
  FPCMS, FPCSR, FPCodeSigning, FPHashing, FPMachO, FPSwiftSigner).
  One file SURVIVED the deletion by moving, not by exception:
  `FPProvisioning.swift` (the .mobileprovision parser) is shared
  by the zsign path (`BruSigningEngine.sign`,
  `BruCertificateStore`) — it now lives at
  `Signing/FPProvisioning.swift`, code unchanged, header notes the
  move. If a future worker wonders why a file called "FP*" sits
  outside SwiftSigning/, this is why.
- `BruSigningEngine` enum (BrewModels.swift) DELETED, and the
  `signingEngine` field removed from `BruSigningOptions` (struct
  field, `.default`, and the decode line). The engine picker is
  gone from Settings (`signingDefaultsSection`) and the per-app
  Edit sheet (`signingSection`). There is nothing to pick: Zsign
  is the only engine.
- FALLBACK REMOVED: `BruSignEngine.sign` no longer tries zsign
  then falls back to the Swift signer, and no longer has a
  Swift-only branch. A zsign failure throws
  `SignError.signFailed("Upstream zsign failed to sign the app — ...")`;
  a build without Zsign linked throws instead of signing with
  anything else. A failed sign is now a visible error, never a
  silent sign with the broken engine. `entitlementsData` (only the
  Swift signer consumed it) and the now-unused `p12Data` local
  are removed; zsign takes the .p12 path, not the bytes.
- OLD SETTINGS KEEP WORKING (v1.0.9/v1.0.11 lesson): the custom
  `init(from:)` simply does not decode `signingEngine` anymore —
  JSONDecoder ignores the unknown key — so settings / per-app
  options saved with `"signingEngine": "Built-in Swift"` (or
  "Zsign") still decode with every other field intact, and
  re-encoding drops the dead key. Proven by the new host test
  (§1). No migration mapping was kept: there is nothing to map
  TO — the field is gone, not renamed.
- `BruSignedApp.engineUsed` is a historical record string, NOT a
  live engine reference: old signed records keep their
  `"Built-in Swift signer"` value, and the reconcile/share host
  fixtures keep it too. Only new signs record `"Upstream zsign"`
  (or `"Modified only (unsigned)"`). Do not "fix" those strings.
- Comments: the remaining `FPSwiftSigner` / "Built-in Swift" /
  `SwiftSigning` mentions in Sources/ are DELIBERATE removal
  notes (why it is gone) in `BrewSigningEngine.swift`,
  `BrewModels.swift` (decode site) and the `FPProvisioning.swift`
  Feather-origin header. The new host test strips `//` comments
  before grepping, same convention as the v1.1.5 ShareLink test,
  so the notes cannot trip it. SIGNING-NOTES.md / SIGNING-PLAN.md
  got v1.1.8 removal notices at the top plus the one current-state
  pipeline description each; their older sections are the
  pre-1.1.8 record, kept as history.
- Host tests: new `BruSigningEngineRemovalHostTest` (25 checks,
  PASS 25/25 standalone in the full run; §1 old-JSON
  decode both values + re-encode drops the key; §2 comment-aware
  zero-reference grep + SwiftSigning/ gone + parser survived;
  §3 zsign-failure throw guard — source-level, not a behavioural
  sign test: a real zsign failure is only verifiable on device).
  Full suite green: 1784 passed, 0 failed (1759 in v1.1.7 + 25
  new; reconciled across all three count formats in the log —
  1270 colon-format + 418 PASS n/n + 96 BruParserV113HostTest
  "96/96 passed" — no regressions, no lost checks). Log:
  `~/workspace/goals/brustore-ios-alternative-app-store/hidden_files/v1.1.8-full-suite.log`.
  Updated: BruSigningOptionsHostTest, BruFromLibraryAppHostTest,
  BruJITHostTest (the v1.0.3 JSON fixture KEEPS its
  `"signingEngine": "Built-in Swift"` key — that is the migration
  proof now), toolbar §3 → 1.1.8/22.
- DELIVERED: `~/workspace/your_files/BrewStore-v1.1.8.ipa`,
  7,737,293 bytes, md5 83aff01f3660b8ac793f0e60b5728f89, 1.1.8
  build 22, ipeddle inspect OK (Info.plist reads back 1.1.8/22),
  unzip -t + testzip clean, Info-ZIP repack (same 26-entry set,
  all size+CRC identical). Delivered binary has ZERO
  `FPSwiftSigner` / "Built-in Swift" strings. v1.1.7 md5
  re-verified unchanged.
- Honest gaps: host-proven only, NOT verified on a real iPhone —
  installability of a Zsign-signed app after this removal is only
  verifiable on device (queue file's on-device steps).

## v1.1.7 — JIT pairing-file Import/Export separate buttons (2026-12-06)

- Version 1.1.7 build 21 in all three places (`ipedle.toml`,
  `Info.plist`, `BrewModels.swift`).
- Devon's report (2026-12-06 15:28 CST): remove the "import" text
  in Settings below the pairing file text because it does nothing —
  make Export and Import separate buttons in the Settings JIT
  pairing file section.
- WHICH CAUSE IT WAS — a feedback failure, not one broken tap.
  Established from the code (the picker itself cannot be driven
  on the Linux host, so the cause is stated as what the code
  proves, not as a device repro):
  1. **Main cause — feedback invisible + delayed.** The only
     success/failure message (`jitPairingMessage`) was crammed
     into the same HStack as the two bare-text buttons, where List
     layout squeezes/clips it — a failed import showed nothing at
     all. And the Present/Missing flip waited on
     `refreshJITStatus()`, which awaits `probeTunnel()` (a real
     LocalDevVPN tunnel open + RSD handshake, NO timeout) and
     `checkDDIMounted()` — when the VPN is off that stalls, so
     the row stayed "Missing" long after a successful import. The
     signing sheet proves the right pattern: it re-reads
     `BruInstaller.pairingFileExists` synchronously right after
     import.
  2. **Secondary (latent, code-proven vs v1.0.8):** both pairing
     pickers resolved their types with a bare
     `UTType(filenameExtension: "mobiledevicepairing") ?? .data`
     — a single step + over-broad fallback — for an extension the
     system does NOT declare (verified in
     `BruUTTypeDeclarations.swift`'s header comment against the
     iOS 18.6 SDK). The app's declared imported type
     (`com.speakthepeak.brewstore.mobiledevicepairing`) was never
     consulted: the v1.0.8 3-step fallback the Tweaks/Apps pickers
     got was never applied to the pairing pickers.
  3. **Tertiary:** `importJITPairingFile` returned only a Bool —
     copy vs install failure were indistinguishable in the
     message — and the temp staging file was leaked (one per
     import).
- THE FIX (SettingsView.swift, plus the same type fix in the
  signing sheet):
  - Two SEPARATE full-width Label buttons, each on its own row
    like the other buttons in the section ("Import pairing file",
    `square.and.arrow.down`; "Export pairing file",
    `square.and.arrow.up`). The status message is its own caption
    row underneath, never crammed into a button row. Export
    behaviour unchanged (confirm alert when a file is present,
    plain refusal when not).
  - The fileImporter completion flips the Present/Missing row
    from the on-disk file synchronously (the `jitStatus`
    snapshot's `pairingFilePresent` is updated from
    `BruInstaller.pairingFileExists`) BEFORE the probe-bound
    full refresh runs for VPN/DDI/TXM.
  - `importJITPairingFile` now returns `JITPairingImportResult`
    (`.success` / `.copyFailed` / `.installFailed`) with a
    specific message per step, and the temp file is removed in a
    `defer`.
  - Both pairing pickers (Settings + signing sheet) resolve
    types through the new shared
    `BruUTTypeDeclarations.resolvePickerTypes` (generic over the
    picker type so the host test exercises the exact logic with
    a stand-in type) over `pairingPickerExtensions`
    (`["plist", "mobiledevicepairing"]`). The signing sheet's
    layout and behaviour are otherwise untouched.
- Host tests: new `BruJITPairingImportHostTest.swift` (36 checks)
  — resolver logic (extension hit, identifier fallback, `.data`
  exactly once, order), pairing-picker declarations, and
  source-level proof for both views (separate Label rows, sync
  disk flip before the async refresh, specific failure
  messages, no bare `UTType(filenameExtension:
  "mobiledevicepairing")` left anywhere in the tree).
- FOLD-IN (Devon, 2026-12-06 16:47 CST — same build, small
  contained change): signed apps in the Apps tab show no icon.
  Cause (determined from the code + a host probe, not guessed):
  `upsertSigned` hardcoded `iconFileName: nil` in the bare-.ipa
  insert branch and no branch ever filled a missing icon, so a
  signed record showed the letter tile until the next
  reconcile's backfill happened to rescue it. The backfill's
  read is NOT broken — probed on host with the real
  `BruIpaInfo.iconData` on a `BruZipWriter`-repacked fixture
  (the exact shape a signed IPA has): the icon bytes come back
  exactly. Fix: `upsertSigned` extracts the icon from the
  just-signed file at sign time (`BruIpaInfo.iconData`, same
  fast read the backfill uses) and caches it via the new
  `BruIpaInfo.cacheIconPNG` (`<recordID>.png` under Cache/Icons/,
  same naming as importIPA/backfill) — insert branch stores it,
  flip branches fill it only when the record has none (an
  existing icon is never overwritten). The backfill stays as the
  safety net for records the merge inserts. Host tests: new
  `BruSignedAppIconHostTest.swift` (19 checks) — real iconData
  on a repacked fixture (exact @2x bytes), real cacheIconPNG,
  source proof for the real upsertSigned. HONEST LIMIT: an .app
  with no AppIcon PNG (icons only in Assets.car) yields no icon
  bytes from either path, so those apps still show the letter
  tile — Assets.car is never decoded; that needs a .car decoder
  (v1.1.8 candidate, not this release).
- Honest gaps: host-proven only, NOT verified on a real iPhone —
  the picker opening and the buttons working on device are only
  verifiable there.
- On-device steps (give Devon these): (1) install over v1.1.6;
  (2) Settings → JIT — the pairing-file section shows two
  separate buttons, "Import pairing file" and "Export pairing
  file", no inline Import text; (3) tap Import — the Files
  picker opens, pick a .mobiledevicepairing file — status changes
  to Present with a confirmation; (4) tap Export — the share
  sheet offers the file; (5) ICON CHECK — sign a bare .ipa from
  Files (or re-sign an app whose row shows the letter tile): the
  signed row in the Apps tab shows the app's real icon
  immediately, without leaving the tab or relaunching. If any
  step fails, send what happened
  + the log. (Diagnostics was removed in v1.1.6, so there is no
  Diagnostics copy to send anymore.)

## v1.1.6 — "screenshotURLs" alias + Diagnostics removal (2026-12-06)

- Version 1.1.6 build 20 in all three places (`ipedle.toml`,
  `Info.plist`, `BrewModels.swift`).
- Cause: PARSER (confirmed on device by Devon's Diagnostics
  "Stored app fields" screenshots count of 0, and confirmed
  against the live files). BrewStore's parser only read
  `"screenshots"` (+ the iTunes `"screenshotUrls"` /
  `"ipadScreenshotUrls"`), but the repos Devon actually uses
  carry screenshots under `"screenshotURLs"` (capital URLS).
  The test repo worked because it uses `"screenshots"` objects;
  CyPwn uses `"screenshotURLs"`; AppTesters carries no
  screenshot field at all.
- Screenshot-shape survey (v1.1.6, checked against published
  repos + Feather's AltSourceKit):

  | Key / shape | Where it is used | Read? |
  |---|---|---|
  | `"screenshots"` — string array, Screenshot objects `{imageURL, width, height}`, mixed arrays, `{iphone, ipad}` dict, single string | AltStore spec (official), iTweakHub example | Yes (v1.1.1/v1.1.3) |
  | `"screenshotURLs"` — plain string arrays | AltStore Classic key: CyPwn (every app), RetroArch altstore.json, BitcoreWallet AltStore guide, SideStore app-source docs; Feather's AltSourceKit decodes it as the fallback to `"screenshots"` | Yes — NEW in v1.1.6 (the fix) |
  | `"screenshotUrls"` / `"ipadScreenshotUrls"` | Apple iTunes Search API lookup | Yes (v1.1.3) |
  | `"screenshotsURL"`, `"screenshot"` (singular), `"ipadScreenshotURLs"`, `"iphoneScreenshotUrls"` / `"iphoneScreenshotURLs"` | No published usage found in the survey — defensive aliases, harmless (a key that never appears never fires) | Yes — NEW in v1.1.6 |
  | Screenshot-object `"url"` field | AltSourceKit's `Screenshots` CodingKeys | Yes — NEW in v1.1.6 (fallback after `"imageURL"`) |
  | Grouped-dict `"iPhone"` / `"iPad"` (capitalised) device keys | Defensive (spec uses lowercase) | Yes — NEW in v1.1.6 |
  | AppTesters: NO screenshot key at all | https://repository.apptesters.org (zero `"screenshot"` hits in the whole file) | Nothing to read — stays screenshot-less BY DEVON'S CHOICE (he said NO to the App Store enrichment 2026-12-06 16:03 CST; no enrichment built) |
  | `"images"` / `"previews"` / other generic keys | Not a screenshot key in any published repo found | Deliberately NOT read (too generic — would grab non-screenshot images) |

- The fix (`BrewSourceParser.swift`, all JSON paths funnel
  through `buildApp`, so one edit covers BrewStore native,
  AltStore family, Scarlet and ESign flat + per-version
  placement): `screenshotKeys` extended with the table above;
  `screenshotURLsForValue` accepts `"url"` in Screenshot
  objects and capitalised device keys in grouped dicts.
- Spaced URLs (found while proving the CyPwn shape — the
  proof-case app "Power Warriors 18.0" has spaces in its
  screenshot AND download URLs): `resolveURL` now
  percent-encodes characters illegal in a URL before calling
  `URL(string:)`, which rejects spaces on Apple Foundation —
  without this the alias fix would still drop CyPwn's spaced
  URLs on device. The allowed set is every character that may
  legally appear in a URL plus `"%"`, so an already-encoded
  `"%20"` is preserved, never double-encoded to `"%2520"`, and
  a string that parses today is unchanged (all its characters
  are allowed). A malformed scheme (`"ht tp://…"`) is rejected
  BEFORE encoding — encoding the space would otherwise rescue
  it into a bogus `"ht%20tp://"` URL that Foundation parses
  (caught by the new test: the mixed-array check failed 1/35
  before this guard, 35/35 after).
- Host tests: new `BruScreenshotsV116HostTest.swift` (35 checks,
  standalone run PASS 35/35 before the Diagnostics removal):
  the live CyPwn apps as published, `"screenshotURLs"` in every
  parse path and every value shape, per-version placement,
  precedence (`"screenshots"` wins), all defensive aliases,
  no-invention for the AppTesters shape, spaced-URL encoding /
  no double-encoding, and refresh refill per new shape
  (AltStore family + native, in memory + on disk + second
  refresh).
- Diagnostics removal (Devon, 2026-12-06 14:42 CST: "after you
  fix that remove the diagnostics menu"), done AFTER the parser
  fix was proven by the test above:
  - DELETED: `Settings/BruDiagnostics.swift`,
    `Settings/BruDiagnosticsView.swift`, the Settings → Logs →
    Diagnostics navigation link, and the three Diagnostics host
    tests (`BruDiagnosticsHostTest`,
    `BruDiagnosticsV112HostTest`, `BruDiagnosticsV113HostTest`)
    + their `run-host-tests.sh` blocks.
  - REMOVED from `BrewStores.swift`: `BruDiskSourceApps` struct
    + `diskStoredApps()`, `BruSourceRefreshFill` struct +
    `lastRefreshFieldFill` + its refresh write (the "Last
    refresh" state — nothing else read it).
  - KEPT (and why — per the queue's "unless something else
    reads it" rule): `diskSources()` / `diskRawRecordCount()` /
    `diskLibraryCount()` / `diskTweaksCount()` — the v1.1.1 /
    v1.1.2 host suites use them as the on-disk verification
    mechanism; `lastSaveError` / `lastSaveAt` — SourcesView's
    red save-failure banner reads them; `lastLoadDropped` /
    `lastLoadDropDetail` + `damagedSources` — retained load
    state, SourcesView's damaged rows, and asserted by the
    v1.0.9–v1.1.2 host suites. Stale "Diagnostics" comments in
    `BrewStores.swift` / `BrewModels.swift` reworded to
    "retained load state". The red save-failure banner in
    SourcesView is untouched.
  - The v1.1.1 stores test's `diskLibraryCount` check still
    passes (method kept); no earlier suite was weakened.
- `SOURCE-FORMAT.md` screenshots row updated with the v1.1.6
  keys + spaced-URL rule.
- Assembly note (carried from v1.1.5): the v1.1.4 toolbar test
  §3 hardcodes the version — its expectations were updated to
  1.1.6/20 in this release; every future bump must update it
  the same way.

## v1.1.5 — Signed Apps share fix (coordinator, 2026-12-06)

- Version 1.1.5 build 19 in all three places (`ipedle.toml`,
  `Info.plist`, `BrewModels.swift`).
- The bug (Devon, 2026-12-06): Settings → Signed Apps → swipe →
  Share did nothing — no share sheet, no file handed to another
  app.
- Reproduce verdict (Worker A): BOTH suspects bite.
  - (a) ShareLink-in-swipeActions not presenting — CONFIRMED by
    presentation-context analysis (SwiftUI views cannot compile
    on the Linux host, so this half is analysis, not a runnable
    probe): `ShareLink` presents its `UIActivityViewController`
    from the view that hosts it, but a swipe action's content
    lives in a transient overlay that is dismissed the moment the
    action fires — the anchor view is torn down before the sheet
    can present, so UIKit drops the presentation silently: no
    sheet, no error, exactly Devon's "does nothing".
    Corroborated in-code: v1.0.4 deliberately did NOT use
    ShareLink for the pairing-file export
    (`BrewSigningFlowView.swift:676`, "ShareLink is deliberately
    NOT used here") and instead presents `BruActivityView` via
    `.sheet(item:)` on the enclosing view.
  - (b) `signedAppURL` handing a missing file — PROVEN on host
    with a pre-fix probe: a store fixture with a record whose
    file is absent returned
    `…/Documents/BrewStore/Signed/MissingApp-1.0.ipa` from
    `signedAppURL(for:)` with `fileExists` false, while the
    record persisted in `signed-apps.json`. A ShareLink handed
    that URL has no file to share — also shows nothing. Kept as
    §0 of the new store test as a regression check.
- The fix (Worker A: store; Worker B: view):
  - `BrewCertificateStore.swift`: `signedAppURL(for:)` unchanged;
    added `signedAppExists(_:) -> Bool` (true only when the
    signed file exists on disk and is a file, not a directory)
    and `shareURL(for:) -> URL?` (`signedAppExists` ?
    `signedAppURL` : nil). Filename never renamed; `.ipa` and
    `.tipa` alike. `signedAppURL`'s only caller was the
    swipe-action ShareLink, so no other caller is affected.
    Mirrored verbatim in `host-tests/BruStoresStubs.swift`
    (the real store imports Security and never compiles on
    Linux; the mirror follows the repo's established pattern).
  - `BrewSignedAppsView.swift`: the swipe-action ShareLink is
    replaced by a plain `Button { shareSignedApp(app) }` with the
    same "Share" label/icon/blue tint — the swipe action stays a
    swipe action, only its share mechanism changes. A new
    `shareSignedApp(_:)` guards on `signedAppExists` +
    `shareURL(for:)`; when present it sets `shareItem` and the
    view presents the proven `BruActivityView` via
    `.sheet(item: $shareItem)` (the pairing export's mechanism —
    no third share mechanism invented); when missing it sets
    `missingShareApp` and shows a plain "Signed file is gone"
    alert naming the app, with Delete (deletes the stale record
    + the same immediate library reconcile the Delete swipe
    action does) and Cancel. Never a silent nothing. Delete swipe
    action and the rest of the view untouched.
- Audit (Worker B): the other two ShareLinks are UNCHANGED, with
  reason — `AppsView.swift:361` sits in a `.contextMenu` on a
  list row (real presentation context, unlike swipeActions);
  `BrewSigningFlowView.swift:527` is a normal button in a VStack
  in the signing sheet (full presentation context, and the file
  was just written by the sign engine, so the missing-file
  suspect does not apply either). Neither was reported broken.
  Both are pinned unchanged by the host test so a later "fix"
  cannot silently convert them.
- Host tests: new `BruSignedAppsShareHostTest.swift` (28 checks,
  view-side source proof: zero ShareLink inside any
  `.swipeActions` tree-wide, BruActivityView sheet, missing-file
  alert, audited ShareLinks unchanged) + new
  `BruSignedAppsShareStoreHostTest.swift` (32 checks, store gate:
  missing → nil, present → exact `Signed/<signedFileName>` URL
  with extension kept, directory-at-path rejected, live
  delete/re-create gate, relaunch persistence, `signedAppURL`
  unchanged for existing callers). Full suite run by the
  coordinator at assembly.
- Assembly fix (coordinator): the v1.1.4 toolbar test's §3
  hardcoded the version ("1.1.4"/"18") in all three places, so
  the 1.1.5 bump failed 6 of its checks with nothing else wrong
  (the coordinator's first full-suite run caught it — no other
  suite failed). §3 now expects "1.1.5"/"19". Every future
  version bump must update this §3 (and any other test that
  hardcodes the current version) the same way.
- Honest gap: the share sheet actually appearing from the swipe
  action and handing the signed file to another app is only
  verifiable on a real iPhone; see the queue file's on-device
  steps.

## v1.1.4 — Sources toolbar "Add Source" button (coordinator, 2026-12-06)

- Version 1.1.4 build 18 in all three places (`ipedle.toml`,
  `Info.plist`, `BrewModels.swift`).
- The fix (Devon, 2026-12-06): the top-right button in the Sources
  tab must be "just a + sign with text". The old label was an
  HStack of a red plus + `Text("Add Source")` — in source it
  already was a "+" with text, but on Devon's iPhone only the "+"
  showed: the toolbar environment defaults toolbar labels to
  icon-only, which collapsed the label. The label is now a
  `Label { Text("Add Source") } icon: { Image(systemName: "plus")
  .foregroundStyle(BrewStore.red) }` with an explicit
  `.labelStyle(.titleAndIcon)` forced on it — the explicit style
  overrides the toolbar's icon-only default, so the red "+" AND
  the text both show. The red-plus-only rule (v1.0.11) is kept:
  the red foreground lives on the Image inside the icon closure,
  never on the Label as a whole (which would recolour the text
  too). Tap behaviour unchanged (opens the same Add Source sheet).
- Scope discipline: ONLY the toolbar button changed
  (`SourcesView.swift` toolbar block). The empty-state "Add Source"
  button is untouched (same HStack, red plus, `.bordered`), the
  sheet is untouched, nothing else in the app changed.
- Host tests: new `BruToolbarAddSourceHostTest.swift` (18 checks,
  source proof only — SwiftUI views cannot compile on the Linux
  host, so rendering on a real iPhone is the honest gap; see the
  queue file's on-device steps). Full suite run by the coordinator
  at assembly.
- Honest gap: whether the text actually renders next to the "+"
  is only verifiable on a real iPhone.

## v1.1.3 — assembly (coordinator, 2026-12-06)

- Version 1.1.3 build 17 in all three places (`ipedle.toml`,
  `Info.plist`, `BrewModels.swift`). Full suite run by the
  coordinator at assembly (see log below); workers ran only their
  own new test files standalone.
- Assembly addition (Worker A flagged, coordinator took it):
  AltStore versions entries use `"date"`, not `"versionDate"`,
  for the release date — the parser read only `"versionDate"`,
  so a strict AltStore repo's `versionDate` stayed nil. The
  versions merge now maps the latest entry's `"date"` into
  `versionDate` when the entry carries no `"versionDate"` of its
  own (explicit `versionDate` still wins). Covered by new tests
  in `BruParserV113HostTest.swift` §3b (+4 checks).
- No conflicts between workers: Worker B's only touch in shared
  code is the one-line refresh hook in `BruSourceStore.refreshSource`
  (after the `sources[fresh] = updated` write-back, before `save()`);
  Worker A made no `BrewStores.swift` change (refresh replaces apps
  wholesale via `apply(parsed:to:)`, no merge fix needed).

## v1.1.3 — descriptions / screenshots / category / minimum iOS (Diagnostics, Worker B, 2026-12-06)

Worker B scope only: the Diagnostics arbiter for "data missing"
vs "UI broken" (item 4 of the v1.1.3 queue). Worker A owns the
parser expansion + refresh-merge fixes in parallel
(`BrewSourceParser.swift`, `BrewAPTParser.swift`); the one
refresh hook below is the ONLY logging call this worker added
to code Worker A is changing, so assembly can reconcile it.
No version bump, no build, no IPA from this worker — the
coordinator assembles, bumps, builds and verifies.

### What changed

- **"Stored app fields" section (`Settings/BruDiagnostics.swift`
  + `BruDiagnosticsView.swift`):** counts from the on-disk
  stored apps — the same fresh `sources.json` re-read
  `diskSources()` uses, now with the apps kept
  (`BruSourceStore.diskStoredApps()` → `[BruDiskSourceApps]`,
  mapped by the view to `[BruDiagnosticsStoredApp]` so the
  snapshot stays Foundation-only). Rows:
  "Apps stored in sources.json" (total), "With description",
  "With screenshots", "With category", "With minimum iOS" —
  each "N / total" — plus one row per source that has at least
  one stored app ("descriptions a/T · screenshots b/T ·
  categories c/T · min iOS d/T"). If the counts are 0 and the
  detail view shows nothing, the data is not in the records;
  if they are >0 and the detail view still shows nothing, it
  is a UI bug. Both sections are part of the snapshot, so they
  render in the view and in the "Copy diagnostics" text.
- **"Last refresh" section (same files + `Sources/BrewStores.swift`):**
  `BruSourceStore.lastRefreshFieldFill`
  (`BruSourceRefreshFill`, counted by
  `BruSourceRefreshFill.counting(sourceName:at:apps:)` over the
  freshly parsed apps) records what the last source refresh
  filled. Rows: "Source", "Refreshed" (date), "Apps refreshed",
  "Descriptions filled", "Screenshots filled", "Categories
  filled", "Minimum iOS filled" — each "N / total", so a
  refresh that fills 0 screenshots shows "0 / N" instead of
  staying silent. Before any refresh the section reads
  "not recorded — refresh a source to record how many apps got
  each field filled". The hook is in `refreshSource(id:)`, after
  the `sources[fresh] = updated` write-back and before `save()`,
  and only on a successful fetch (`updated.errorMessage == nil`)
  — on failure the apps are the stale ones and the failure is
  shown on the source itself, so the previous fill record stays.
  A first-time source ADD is not logged as a refresh (the
  counts section covers it, since the apps are stored);
  re-adding a known URL goes through `refreshSource` and is
  logged. Not persisted across launches: the fill is in-memory
  only, like the other last-operation Diagnostics state.
- **Host tests:** new `host-tests/BruDiagnosticsV113HostTest.swift`
  (39 checks, wired into `run-host-tests.sh` right after the
  V112 section, same Foundation-only compile): counts match a
  fake 5-app / 2-source store (2/5 each field; Alpha 2/4, 2/4,
  2/4, 1/4; Beta 0/1, 0/1, 0/1, 1/1), the all-empty shape
  (0/2 everywhere), the no-apps shape (0, "0 / 0", no
  per-source rows), a refresh fill with a 0-fill screenshots
  case ("0 / 3" visible, in the copy text too), a zero-app
  refresh, and "not recorded" before any refresh. The
  store-side counter was also probe-verified standalone against
  real `BruApp` values (8/8, scratch probe in /tmp, not
  committed). Two older count assertions updated for the two
  new sections: `BruDiagnosticsHostTest.swift` and
  `BruDiagnosticsV112HostTest.swift` now expect 7 sections
  (was 5); V112 re-run standalone 41/41.

### Honest gaps (v1.1.3 Diagnostics — host-proven only, NOT verified on a real iPhone)

- `BruDiagnosticsView.swift` is SwiftUI and cannot compile on
  the Linux host; the ipeddle build at assembly is the first
  compile of the view wiring (memberwise-init order checked by
  hand: the two new snapshot fields are last, matching their
  declaration order).
- End-to-end refresh → Diagnostics wiring (a real `refreshSource`
  run setting `lastRefreshFieldFill`, and `diskStoredApps()`
  reading a real `sources.json`) is not covered by a committed
  store test — the full suite at assembly is the first run of
  it. On-device steps: Settings → Diagnostics shows "Stored app
  fields" with counts >0 for each field the repo carries (0
  where the repo carries none), and after a refresh "Last
  refresh" shows the source name, date, and per-field fills;
  a repo that truly carries no screenshots shows
  "Screenshots filled: 0 / N" there. If any step fails, send
  the Diagnostics copy.

## v1.1.3 — description / screenshots / category / minimum-iOS parser expansion (Worker A: parser + refresh, 2026-12-06)

Worker A scope only: `Sources/BrewStore/Sources/BrewSourceParser.swift`,
`Sources/BrewStore/Sources/BrewAPTParser.swift`, the new host test
`host-tests/BruParserV113HostTest.swift` (+ its `run-host-tests.sh`
block), `SOURCE-FORMAT.md` (the `localizedDescription` alias), and
this section. Worker B owns Diagnostics in parallel
(`BruDiagnostics*.swift` / `BruDiagnosticsView.swift` / `SettingsView.swift`
/ views) — untouched here. No version bump, no build, no IPA from
this worker — the coordinator assembles, bumps (1.1.3 build 17),
builds and verifies.

Devon's report (2026-12-06 13:15 CST, on v1.1.1, after refreshing the
source): description and screenshots still empty, and Category /
Minimum iOS show nothing. The v1.1.1 detail view was verified
correct, so the parser was missing his repos' keys. Two root
causes, both in the parser:

1. `localizedDescription` was NEVER read — the standard
   long-description key in AltStore-family repos (official AltStore
   spec; also the ESign flat catalogue's per-app key). Any repo
   describing its apps that way could never show a description.
2. Screenshots were read ONLY as a plain-string array under
   `"screenshots"`. AltStore's official spec also allows Screenshot
   objects (`{ "imageURL": ..., "width": ..., "height": ... }`) —
   the spec's standard form — and a universal-app dict
   (`{ "iphone": [...], "ipad": [...] }`). A repo using the
   official object form showed NO screenshots at all.

### What changed — `BrewSourceParser.swift` (`buildApp`)

- **Description:** `"localizedDescription"` first, then
  `"description"`, in the one builder every JSON family funnels
  through (native, AltStore family, Scarlet, ESign object/array,
  Feather / MapleSign / KravaSign) — so both parse paths are
  covered. `buildTweak` reads it first too (the second parse
  path). v1.1.1 rule KEPT: `versionDescription` NEVER falls back
  to `"description"` / `"localizedDescription"`, top-level or
  per-version — the text moved to `description`, it is not lost,
  and the same text never appears in both sections.
- **Per-version placement:** when the top level carries no
  description / screenshots / category, the CURRENT (first)
  `"versions"` entry's values fill them. Top-level always wins
  when present — EXCEPT minimum iOS, where the latest entry's
  floor wins over a stale top-level value (the current release's
  floor is the current floor). The versions merge now also copies
  every min-OS spelling from the latest entry. The stale v1.1.1
  comment claiming versions entries carry no description is
  corrected: they can, and it is now hoisted into `description`
  only, never into `versionDescription`.
- **minimumOSVersion variants:** `"minOSVersion"` (AltStore's
  official per-version key, also used top-level by some repos),
  `"minimumOSVersion"`, `"minimumOsVersion"` (Apple iTunes
  lookup spelling), `"minimumIOSVersion"`; numeric values coerce.
  Absent stays `""`.
- **Category variants:** `"category"` (AltStore spec key),
  `"Section"`, a `"categories"` array (first non-empty element),
  `"genre"`; same chain on the current versions entry. Absent
  stays `""`.
- **Screenshots shapes:** new `screenshotURLs` / `screenshotURLsForValue`
  helpers — plain-string arrays, Screenshot-object arrays
  (`imageURL`, mixed with plain strings), the `{iphone, ipad}`
  dict (iPhone first, then iPad), a lone Screenshot object, a
  single string; bad / imageless elements skipped, good ones kept.
  Fallback keys `"screenshotUrls"` / `"ipadScreenshotUrls"`
  (Apple iTunes lookup keys, used by repos mirroring App Store
  metadata), then the current versions entry's screenshots.
  Absent stays `[]`. Never invents values; tolerant decode
  (no throws on bad shapes).

### What changed — `BrewAPTParser.swift`

- **Minimum iOS from `Depends`:** new
  `minimumOSVersion(fromDepends:)` — the firmware floor in e.g.
  `"firmware (>= 15.0)"` among comma-separated dependencies
  (alternatives separated by `|` tried in order). Only a floor
  relation (`>=`, `>>`, `=`) yields a value; a ceiling (`<=`,
  `<<`), a bare `firmware` with no version, and no firmware
  dependency at all yield `""`. Matching is case-insensitive
  (`Firmware` counts). Screenshots stay `[]` (Packages has none);
  `Description:` / `Section` handling is unchanged.

### Refresh repopulate — no merge fix needed

Verified by host test end to end: `refreshSource` replaces a
source's apps wholesale via `apply(parsed:to:)` in
`BrewStores.swift` — there is NO merge that could keep stored
empties over fresh values (the only field carried across a
refresh write-back is the live `isEnabled` toggle, v1.0.9).
A v1.0.11-wiped stored record (all four fields empty) refreshed
from an AltStore-shaped repo (localizedDescription + object-form
screenshots + category + per-version minOSVersion) is refilled
on all four fields, in memory AND in `sources.json` on disk,
and a second refresh keeps them. No `BrewStores.swift` change.

### Key survey table (format → keys read for each field)

Surveyed against real shapes only: AltStore's official spec
(https://faq.altstore.io/developers/make-a-source — app keys
`localizedDescription`, `category`, `screenshots` in all three
forms, versions-entry keys `localizedDescription`,
`minOSVersion`; `date` is the versions-entry date key, NOT
`versionDate`), the ESign flat catalogue shape
(`apps_esign.json`: `localizedDescription` per app), the live
Scarlet repo field inventory from the v1.0.6 research
(`description`, `category`, `screenshots`, …), Feather /
MapleSign / KravaSign as AltStore-schema feeds (no own keys),
and Apple iTunes lookup keys (`minimumOsVersion`,
`screenshotUrls`, `ipadScreenshotUrls`, `genres`). No key was
added that no real shape uses. Devon has not shared his repo
URL/JSON — if he does, parse THAT file against this table.

| Format | description | screenshots | category | minimumOSVersion |
|---|---|---|---|---|
| BrewStore native | `localizedDescription` (preferred) → `description`; per-version entry as fallback | `screenshots` (string array / object array / `{iphone,ipad}` dict / single string) → `screenshotUrls` → `ipadScreenshotUrls`; per-version entry as fallback | `category` → `categories[]` (first non-empty) → `genre`; per-version entry as fallback | `minOSVersion` → `minimumOSVersion` → `minimumOsVersion` → `minimumIOSVersion`; per-version entry wins |
| AltStore (+ Feather / MapleSign / KravaSign feeds, same schema) | `localizedDescription` (spec key) → `description`; per-version `localizedDescription` as fallback | `screenshots` in all three spec forms; per-version entry as fallback | `category` (spec key, one of developer/entertainment/games/lifestyle/other/photo-video/social/utilities); per-version entry as fallback | versions entry `minOSVersion` (spec key — the ONLY min-OS key in the spec); top-level variants as fallback |
| Scarlet | `localizedDescription` → `description` (live repo uses `description`) | `screenshots` (live repo key) in all forms | `category` (live repo key) | same variants (no Scarlet-specific key) |
| ESign (object + flat array forms) | `localizedDescription` (flat catalogue key) → `description` | `screenshots` in all forms | `category` → `categories[]` → `genre` | same variants |
| Cydia / Sileo APT | `Description:` stanza field | — (Packages has none; stays `[]`) | `Section:` stanza field | `Depends: firmware (>= X)` (`>=` / `>>` / `=` only; ceiling / bare / absent → `""`) |

### Host tests — `BruParserV113HostTest.swift` (92 checks, all passing standalone)

`BruParserV113HostTest: 92/92 passed` (standalone run; the
coordinator runs the full suite at assembly). Coverage:
localizedDescription per format (native, AltStore, Scarlet,
ESign array + object, Feather-labelled) + prefer-over-description;
versionDescription never falling back (top-level or per-version);
per-version-only placement filling all four fields + top-level
wins (except minOS, latest entry wins); each minOSVersion variant
+ numeric coercion + per-version spellings; category variants
(incl. `categories[]` first-non-empty and per-version);
screenshot shapes (object form, mixed, `{iphone,ipad}` dict,
`screenshotUrls` / `ipadScreenshotUrls`, single string,
per-version); APT Depends firmware (11 shapes incl.
multi-dependency, alternatives, bare, ceiling, capitalised,
patch version, `>>` / `=` / `<<`); refresh repopulates all four
fields into a wiped record (memory + disk + second refresh).
Regression-checked standalone against the unchanged suites:
`BruSourceParserHostTest` 73/73, `BruAPTParserHostTest` 29/29,
`BruPaymentHostTest` 118/118, `BruScreenshotsDescriptionsHostTest`
47/47 — all still pass. Test bug caught during iteration (not a
parser bug): the APT helper's multi-line stanza literal ends
without a trailing newline, so the appended `Depends:` line glued
onto the `Author:` line — fixed with a leading `"\n"`, and the
fix is commented in the test.

### Honest gaps (host-proven only, NOT verified on a real iPhone)

- On-device steps: install over v1.1.2, refresh the source, open
  an app — Description shows (from `localizedDescription` where
  the repo uses it), screenshots show as images (incl. repos
  using the object form), Category and Minimum iOS show real
  values instead of "—". An app whose repo truly carries none of
  these still shows no Description/Screenshots sections and "—"
  for Category/Minimum iOS (correct, not a bug).
- Not in scope / still open: versions entries use `"date"`, not
  `"versionDate"`, for the release date in AltStore's spec — the
  parser still reads only `"versionDate"` from versions entries,
  so a strict AltStore repo's `versionDate` stays nil. Flagged
  for the coordinator, not changed here (versionDate is not one
  of the four v1.1.3 fields). Devon's actual repo URL/JSON is
  still unknown — if he shares it, verify this table against
  THAT file.

## v1.1.2 — .tipa file support (Worker B: UI/pickers + plist + docs, 2026-12-06)

Worker B scope only: the Apps-tab importer and every other file
picker (`AppsView.swift`, `BruUTTypeDeclarations.swift`), the
shipped `Info.plist` (UTImportedTypeDeclarations +
CFBundleDocumentTypes), `SOURCE-FORMAT.md` (`.tipa` download
URLs), and this section. Worker A owns the logic + host tests
in parallel (`BrewStores.swift` router + reconcile,
`BrewModels.swift`, `BrewAPTParser.swift`, `TodayView.swift`,
`BrewSourceDetailView.swift`, the central extension helper, all
host-test files). No version bump, no build, no IPA from this
worker — the coordinator assembles, bumps, builds and verifies.

A `.tipa` is a TrollStore package: a zip identical in structure
to an `.ipa` (Payload/*.app), distinguished only by the
extension. It is treated exactly like an `.ipa` everywhere, and
its extension is kept as-is — never renamed to `.ipa`.

### What changed

- **Apps-tab importer (`Views/AppsView.swift`):** the old
  single `ipaType` (`UTType(filenameExtension: "ipa") ?? .data`)
  is replaced by `packageTypes: [UTType]`, built from
  `BruUTTypeDeclarations.appPickerExtensions` (`["ipa", "tipa"]`)
  with the same three-layer resolution the Tweaks picker has
  used since v1.0.8: `UTType(filenameExtension:)` → the declared
  imported type (`UTType(identifier)`) → `.data`. The
  `.fileImporter` now takes `allowedContentTypes:
  Self.packageTypes`. A requested type can never be silently
  dropped from the picker again.
- **Duplicate keeps its extension (`AppsView.duplicate`):**
  the staged copy used to be hard-named `duplicate-<uuid>.ipa`.
  `importIPA` names the library file from the staged filename,
  so staging a `.tipa` as `.ipa` would have silently converted
  it. The staged name now uses the original's extension
  (`duplicate-<uuid>.<original extension>`, falling back to
  `ipa` only if the original has none).
- **Empty-state copy:** "Tap + to import an .ipa or .tipa file,
  or get an app from the Today tab." The toolbar / empty-state
  button still reads "Import IPA" (established label; renaming
  it is a product call, not made here).
- **Type declarations
  (`Shared/BruUTTypeDeclarations.swift`):** new imported type
  `com.speakthepeak.brewstore.tipa` ("TrollStore Package",
  `["tipa"]`, MIME `application/octet-stream`, conforms to
  `public.data` + `public.zip-archive`) and new
  `appPickerExtensions = ["ipa", "tipa"]`. This file stays the
  single source of truth the host test pins against the plist.
  "ipa" is deliberately NOT imported: the system document type
  `com.apple.itunes.ipa` already owns it for "Open With", and
  the picker falls back to `.data` for it — over-broad, but
  nothing is dropped. Header + NOTE comments updated with the
  v1.1.2 verification (see below).
- **Shipped `Info.plist`** (repo root — the plist the builder
  ships; version keys untouched, still 1.1.1 build 15):
  `UTImportedTypeDeclarations` gains the `tipa` entry above,
  and `CFBundleDocumentTypes` gains a "TIPA Package" entry
  (Viewer, Alternate, `LSItemContentTypes:
  [com.speakthepeak.brewstore.tipa]`) alongside the existing
  "IPA Package" (`com.apple.itunes.ipa`), so Files "Open With"
  offers BrewStore for `.tipa` too.
- **`SOURCE-FORMAT.md`:** the App `downloadURL` row now reads
  "Direct link to the `.ipa` or `.tipa`" with a v1.1.2 note
  that a repo may list a `.tipa` download URL and BrewStore
  downloads, signs and installs it exactly like an `.ipa`,
  keeping the `.tipa` extension on the stored file.

### Pickers audited (all 10 `.fileImporter` sites in `Sources/`)

Only the Apps-tab importer accepts `.ipa`, so only it needed
changing. The rest were checked and left alone:

- `Views/TweaksView.swift` — dylib/deb/appex/framework/bundle/
  zip. A `.tipa` is not a tweak; `addLocalTweak` would not know
  what to do with it. No change.
- `Signing/Views/BrewEditAppView.swift` — icon `.png`, tweak
  dylib/deb, entitlements + `.propertyList`. No package picker.
  No change.
- `Signing/Views/BrewSigningFlowView.swift` — `.propertyList` +
  `mobiledevicepairing` only; the sheet receives its package as
  a URL (library row or Files open), it never picks one. No
  change.
- `Signing/Views/BrewCertificatesView.swift` — `.p12` and
  `.mobileprovision` only. No change.
- `Views/SourcesView.swift` — `.json` only (source files).
  No change.
- `Settings/SettingsView.swift` — `.propertyList` +
  `mobiledevicepairing` (JIT pairing). No change.
- No `UIDocumentPickerViewController` or other import path
  exists anywhere in `Sources/` (grep confirms).

### UTType resolution findings (verified on host, 2026-12-06)

Checked against the iOS 18.6 SDK on this host (ipeddle SDK,
`UniformTypeIdentifiers.framework/Headers/UTCoreTypes.h`):

- **"ipa": 0 occurrences. "tipa": 0 occurrences.
  "com.apple.itunes.ipa": 0 occurrences** anywhere in the
  SDK's UTI headers. Neither extension is system-declared, so
  `UTType(filenameExtension:)` can only resolve them via an
  installed app's own declaration — otherwise it returns nil.
  This re-confirms the v1.0.8 finding (which listed `ipa` as
  not declared) and extends it to `tipa`.
- The same header DOES declare the types the existing
  `systemDeclaredExtensions` list relies on (`public.zip-archive`
  as `UTTypeZIP`, `com.rsa.pkcs-12` as `UTTypePKCS12`,
  `public.json`, `public.png`, `public.property-list`), so the
  mapping's system side is consistent with the SDK.
- Caveat, same class as v1.0.8: the filename-extension tags
  live in the runtime LaunchServices database, not in the SDK,
  so a header grep is the evidence available on host — it
  cannot by itself prove what `UTType(filenameExtension:)`
  returns at runtime on a device. That is exactly why the
  picker carries all three layers (system lookup → imported
  identifier → `.data`) instead of trusting any one of them,
  and why on-device picker confirmation is still required (see
  Honest gaps).
- **Decisions:** (1) declare `tipa` as an imported type —
  nothing else owns it; (2) do NOT declare `ipa` as imported —
  `com.apple.itunes.ipa` already owns it for "Open With" and a
  second claim on the extension risks colliding with it; (3)
  keep the `.data` fallback in the picker so a type is never
  silently dropped even if both lookups fail; (4) keep the
  extension as-is through import, duplicate, sign and install
  (no rename to `.ipa` anywhere in Worker B's files).

### Verification (Worker B, host only)

- `Info.plist` parses (python `plistlib`): 5 imported types
  (deb, dylib, entitlements, mobiledevicepairing, tipa), 6
  document types (IPA Package + new TIPA Package + the 4
  pre-existing); `CFBundleShortVersionString` 1.1.1 /
  `CFBundleVersion` 15 untouched.
- Existing `BruUTTypeHostTest` run in isolation against the
  changed mapping + plist (ipeddle swiftc 6.4.1):
  **126 passed, 0 failed** — the plist ↔ mapping exact match
  (both directions) holds with `tipa` in both. Note the test as
  it stands pins the deb/dylib/entitlements/mobiledevicepairing
  identifiers explicitly but not `tipa` or
  `appPickerExtensions` yet; Worker A may extend it.
- No `ipaType` references remain anywhere in `Sources/` or the
  plist. No other file was touched: `BrewStores.swift`,
  `BrewModels.swift`, `BrewAPTParser.swift`, `TodayView.swift`,
  `BrewSourceDetailView.swift`, host tests, `ipedle.toml` and
  all version numbers are exactly as found.

### Honest gaps (host-proven only, NOT verified on a real iPhone)

- The file picker's on-device behaviour with a `.tipa` UTType
  is only verifiable on a real iPhone: the three-layer fallback
  guarantees the type is never dropped from the allowed list,
  but whether Files shows `.tipa` files as selectable (not
  greyed out) through the imported declaration, and whether
  "Open With" offers BrewStore for a `.tipa`, can only be
  confirmed on device.
- The OTA install of a `.tipa` URL and the full round-trip
  (import → library → sign → install → kill + reopen) are
  Worker A / coordinator territory and likewise need the
  on-device steps from the v1.1.2 queue: (1) install over
  v1.1.1; (2) import a `.tipa` from Files — selectable, appears
  in the Apps tab with name/icon; (3) sign the `.tipa` and
  install it; (4) Get an app from a source whose download URL
  ends in `.tipa`; (5) kill + reopen — the `.tipa` app is still
  listed. If any step fails, send the exact behaviour + the
  Diagnostics copy + the log.

### Worker A — logic + host tests (2026-12-06)

- **Central helper (`BrewModels.swift`, `BruInstallablePackage`):**
  `extensions = ["ipa", "tipa"]`, `packageExtension(of:)` (String +
  URL overloads, lowercases, strips query/fragment, leading-dot
  names have no extension), `isInstallablePackage(_:)` (String +
  URL overloads), `downloadFileName(for:bundleID:version:)`. Every
  logic site routes through it — no direct `"ipa"` gates remain
  in logic (source-proof checks in the test assert this). The next
  extension is a one-line change to `extensions`.
- **Router (`BrewStores.swift:1447`):** `case "ipa":` replaced by
  an `if BruInstallablePackage.isInstallablePackage(url)` guard
  before the switch; deb/dylib/zip, mobileprovision/p12 and default
  branches audited, unchanged. Log `"Open .ipa failed"` →
  `"Open package failed"`.
- **Reconcile (`BrewStores.swift:1188`):** orphan scan now
  `BruInstallablePackage.isInstallablePackage(file)` — signed
  `.tipa` orphans are picked up, `.ipa` still is, `notes.txt` is not.
- **Download naming (`TodayView.swift:301, :521`,
  `BrewSourceDetailView.swift:333`):** all three sites now call
  `BruInstallablePackage.downloadFileName(...)` — a `.tipa`
  download URL keeps its `.tipa` filename (case preserved, query
  stripped), fallback `<bundleID>-<version>.ipa`.
- **APT (`BrewAPTParser.swift:78`):** `hasSuffix(".ipa")` →
  helper; `.tipa`/`.TIPA` packages parse as apps.
- **Verified extension-agnostic (read + runtime-proved):** Zsign
  engine (signs the extracted `.app` dir), built-in Swift signer
  (same), `BruSignEngine.sign` (raw `Data`, no extension check),
  ZipArchive/ZipInflate (raw `Data`), `BruIpaInfo.read` + icon
  extractor (match entries inside the zip by path). A `.tipa`
  fixture reads back name / bundle ID / version / icon bytes.
  `importIPA`, `BruLibraryReconcile.merge` and `BruDownloader`
  were already extension-agnostic; `BrewSourceParser` has no
  download-URL extension gate; `BrewOTAServer`'s `/app.ipa` path
  is an internal serving path, not the stored file's extension.
- **Host tests (`host-tests/BruTipaHostTest.swift`, NEW, 112
  checks):** helper case variants + rejections, router claims
  `.tipa`/`.TIPA` with the name kept, reconcile `.tipa` orphans,
  download naming, APT `.tipa`, round-trip import → library →
  fresh-store relaunch → reconcile (`.tipa` name on disk and in
  `library.json`), Get from a loopback source serving `.tipa`
  bytes (byte-exact download, `.tipa` kept), one-place proof
  (accepted set == `extensions` list). Fixture is the `race.ipa`
  zip bytes copied to `race.tipa`. Full suite at Worker A sign-off:
  **1598 checks, 0 failed, HOST TESTS: ALL PASSED** (27 files).

### Coordinator assembly — signed-output extension fix

Worker A flagged (and the queue requires) that the extension be
kept as-is through signing: `BrewSigningEngine.signedFileName(for:)`
hardcoded `"<name>-signed.ipa"`, so signing a `.tipa` produced a
`.ipa` output. Fixed at assembly: the extension is now derived
from `info.fileName` (the original package name — `readAppInfo`
only mutates displayName/bundleID/version) via
`BruInstallablePackage`, falling back to the default (`ipa`) when
it is not a package extension. Worker B's duplicate fix
(`AppsView.duplicate` keeps the original's extension, verified
in code at assembly) covers the other flagged item, so both
extension-preservation gaps are closed.

## v1.1.1 — screenshots gallery + app descriptions (coordinator, 2026-12-06)

**Version:** 1.1.1 build 15 in ALL THREE places (`ipedle.toml`,
source `Info.plist` `CFBundleShortVersionString` /
`CFBundleVersion`, `BrewStore.version` / `BrewStore.build` in
`Sources/BrewStore/BrewModels.swift`).

Detail sheet finally renders what sources already carried:
screenshots were parsed and stored (`BruApp.screenshots`) but
never shown as images anywhere — the sheet only printed the
count — and apps had no long description at all. Worker B owns
the view + docs; Worker A owns the model + parsers in parallel
(`description: String`, default `""`, on `BruApp`; parser
wiring). Coordinator did the 1.1.1 / build 15 bump, the
`AboutView.swift` format-reference touch-up, the ipeddle build,
inspect, repack and delivery — see the delivery section at the
end of this section.

### What changed

- **Screenshot gallery (`Views/TodayView.swift`,
  `BruAppDetailView.screenshotsGallery` + new `BruScreenshotView`):**
  horizontal `ScrollView` of `AsyncImage` cells, shown only
  when the app has ≥1 screenshot URL
  (`if !app.screenshots.isEmpty` in the body). Each cell is a
  fixed 320 pt height with width following the image's own
  aspect (`scaledToFit`), so portrait and landscape shots are
  never cropped. Phase handling is explicit: `.empty` shows a
  `ProgressView` tile, `.failure` shows the same-sized tile
  with a photo icon + "Couldn't load" — a dead URL never
  collapses the row, leaves a blank hole, or takes the other
  screenshots with it, and there is no crash path (every
  `AsyncImagePhase`, including `@unknown default`, renders a
  view). `ForEach` is enumerated by index, not `id: \.self`:
  a repo may list the same screenshot URL twice, and duplicate
  ids would drop the second cell. Relative screenshot URLs
  are resolved against the source URL in the parser (Worker A),
  so `AsyncImage` always receives absolute URLs.
- **Description section (same file, same sheet):** the full
  `app.description` as its own section ("Description" heading),
  only when non-empty (`if !app.description.isEmpty`) — empty
  means no section and no placeholder text.
- **Removed:** the `infoRow("Screenshots", …)` count row
  (was TodayView.swift:391) — the count is now visible as the
  gallery itself. No other view referenced that row (grep for
  `Screenshots` under `Sources/` finds only the gallery heading
  and comments; the `AboutView.swift` hits are its format
  documentation example).
- **Untouched on purpose:** `subtitle` and `versionDescription`
  are exactly as they were; the "About" heading is not renamed.
  The header, info rows, and Get/Pay button are unchanged.

### Section order (decision, also in a code comment in the body)

header → Description → Screenshots gallery → About
(`versionDescription`) → infoRows → Get button. Description
comes first because it is the app's own words about what it
does; the gallery follows as visual proof; About stays the
per-version changelog, unchanged below the gallery.

### Caching — why the icon disk cache was NOT reused

`AsyncImage` loads through `URLSession.shared`, whose shared
`URLCache` caches responses in memory and on disk, so the
gallery has caching without a second cache being invented.
`BruIconCache` (`Shared/BrewAppIconView.swift`, `Cache/Icons/`,
FNV-1a filenames) is a `UIImage` loader keyed for square icons;
routing screenshots through it would store the same URLs a
second time under icon filenames and bypass `AsyncImage`'s own
cache. Deliberate deviation from the "reuse the icon cache"
prompt, documented in the `screenshotsGallery` comment: the
cache that fits here is the shared `URLCache` `AsyncImage`
already uses, not the icon-specific disk store.

### Model + parsers (Worker A)

- **`BruApp.description: String` (default `""`)** in
  `BrewModels.swift`: struct field after `versionDescription`,
  defaulted init parameter (existing call sites compile
  unchanged), tolerant decode (`missing` / null / number all
  degrade to `""`, never a throw); synthesized encode picks it
  up, so it round-trips through `sources.json`.
- **JSON parser** (`BrewSourceParser.swift:buildApp`):
  `description` reads key `"description"` in every JSON family
  reaching `buildApp` (BrewStore native, AltStore family incl.
  Feather/MapleSign/KravaSign/ESign, Scarlet, ESign object/array
  forms). A `"versions"` entry's description is intentionally
  NOT hoisted — versions entries don't carry one; the top-level
  app dict's `"description"` is read.
- **APT parser** (`BrewAPTParser.swift:parsePackages`): APT
  `Description:` now lands in the new `description`
  (multi-line continuations still folded with `\n`).
- **Behaviour change — `versionDescription` no longer falls back
  to `"description"`:** JSON was `["versionDescription",
  "description"]`, now `["versionDescription"]` only; APT
  `Description:` no longer goes into `versionDescription`
  (APT has no per-version notes, so it is now `""` for APT
  entries). Otherwise the same text would appear in both the
  new Description section and the About section. A repo whose
  apps carry only `"description"` now yields
  `versionDescription == ""` — the text is NOT lost, it moved
  to `description`. No existing test asserted the old fallback.
- **Refresh restores wiped fields — no merge fix needed:**
  host-tested against the real `BruSourceStore` + loopback
  server: stored record with `screenshots: []`,
  `description: ""` (the v1.0.11-wipe shape) → refresh from a
  repo carrying 2 screenshot URLs + a description → stored
  record has 2 screenshots and the description, in memory AND
  in `sources.json` on disk (re-read bypassing the store, the
  way a relaunch sees it); a second refresh keeps the fields.
  The refresh path replaces apps wholesale
  (`apply(parsed:to:)`, `live.apps = source.apps`), so no merge
  keeps wiped values over the fresh parse. `BrewStores.swift`
  unchanged.

### Files touched (this worker only)

- `Sources/BrewStore/Views/TodayView.swift` — body order,
  Description section, `screenshotsGallery`, removed
  Screenshots count row, new `BruScreenshotView` struct at end
  of file.
- `SOURCE-FORMAT.md` — `description` field documented for the
  BrewStore native format (field table row + full-example entry):
  optional string, default `""`, renders as its own
  "Description" section above the screenshots; distinct from
  `subtitle` (tagline) and `versionDescription` (changelog under
  "About"). No claim is made about other formats — Worker A
  documents whichever parsers map a description.
- `BUILD-NOTES.md` — this section.

Not touched by Worker B: `BrewModels.swift`, `BrewSourceParser.swift`,
`BrewAPTParser.swift`, `BrewStores.swift`, host tests,
`ipedle.toml` / `Info.plist` / version numbers (coordinator at
assembly). Worker A touched: `BrewModels.swift` (`description`
field + decode), `BrewSourceParser.swift`, `BrewAPTParser.swift`,
`BruModelsHostStub.swift` (contract mirror kept in lockstep —
same field/init/decode, required because parser tests compile
the real parsers against it), new
`host-tests/BruScreenshotsDescriptionsHostTest.swift` (47
checks), `host-tests/run-host-tests.sh` (wiring). Coordinator
at assembly: version bump 1.1.1 build 15 in all three places,
`AboutView.swift` in-app format reference (app example JSON +
field list now mention `description`), ipeddle build + inspect
+ repack + delivery.

### Verification (read-only — SwiftUI cannot compile on the Linux host)

No compile was attempted (SwiftUI views cannot compile on the
Linux host harness). Verified by reading the landed code:
the body reads header → Description gate → Screenshots gate →
About gate → `infoRows` → `getButton` in that order; the
Description section is gated on `!app.description.isEmpty`;
the gallery is gated on `!app.screenshots.isEmpty` and its
`ForEach` iterates `app.screenshots` into `BruScreenshotView`;
the Screenshots count `infoRow` is gone (grep); no other view
references the removed row; `BruScreenshotView` handles all
four `AsyncImagePhase` cases (`.success` / `.failure` /
`.empty` / `@unknown default`); brace/paren/bracket balance
of the whole file is 0 (scripted strip of strings/comments);
the file still has exactly 3 top-level structs (`TodayView`,
`BruAppDetailView`, `BruScreenshotView`).

### Honest gaps (host-read only, NOT verified on a real iPhone)

- The gallery and Description section are proven only by
  reading SwiftUI source on the Linux host. On-device rendering
  (image sizing, horizontal scroll feel, placeholder/failure
  tiles, empty-state absence) is verifiable only on a real
  iPhone. `app.description` landed in `BruApp` (Worker A) and
  the view compiles against it in the ipeddle build — see the
  delivery section below for the build verdict.
- The in-app format reference in `Views/AboutView.swift`
  (example JSON + field list) now mentions `description` too
  (coordinator at assembly), matching `SOURCE-FORMAT.md`.
- No host test was added for the gallery / Description section
  themselves: they are pure SwiftUI, and the host harness has
  no view coverage for `TodayView.swift`. The model/parser half
  (`description` decode, screenshot URL resolution, refresh
  restore) is host-tested in
  `BruScreenshotsDescriptionsHostTest` (47 checks).

### On-device steps (give Devon these)

(1) install over 1.1.0; (2) open an app with screenshots in
its source — the detail sheet shows a horizontal row of the
actual images under a "Screenshots" heading, swipeable; (3)
open an app with a `description` — it shows as its own
"Description" section above the screenshots; (4) open an app
with neither — no Description section, no Screenshots section,
no "Screenshots: None" row; (5) with one screenshot URL broken
(offline or bad URL) — that tile shows "Couldn't load" and the
rest still load. If any step fails, send which app/source and
what the sheet showed.

### Delivery (coordinator)

- **Deliverable:** `~/workspace/your_files/BrewStore-v1.1.1.ipa`,
  7,838,387 bytes, md5
  `2ef3a67b8351895475cb4d40b525987c`, unsigned.
- **Build:** `ipedle build` exit 0 (warnings only: pre-existing
  unnecessary-try/await + NSLock-in-async-context notes, StikJIT
  17.4 note). `ipedle inspect`: BrewStore.app,
  `com.speakthepeak.brewstore`, 1.1.1 build 15, min iOS 17.0,
  SDK 18.6, arm64, 22.8 MB uncompressed, Result OK.
  Delivered IPA's Info.plist reads back 1.1.1 / 15.
  `unzip -t` clean, python testzip clean, 26 entries, all
  size+CRC byte-identical to the build output (Info-ZIP
  repack). v1.0.5–v1.1.0 md5s re-verified unchanged.
- **Binary check:** `BruScreenshotView` 35 hits,
  `screenshotsGallery` 26 hits in the delivered binary —
  the gallery code is in the shipped app. Note: the short
  `Text` literals ("Screenshots" heading, "Couldn't load")
  are NOT recoverable by a raw byte scan of this Swift 6.4
  build (small-string/codegen storage); that is a scan
  artifact, not missing code — the struct/property symbols
  and the successful compile of the view against the new
  model field are the proof.
- **Host tests:** 1468 passed, 0 failed (was 1421 in v1.1.0;
  +47 new `BruScreenshotsDescriptionsHostTest`), full suite
  re-run independently by the coordinator: `HOST TESTS: ALL
  PASSED`, exit 0. No regressions.
- **Honest gaps:** host-proven only, NOT verified on a real
  iPhone — gallery rendering, scroll feel, placeholder/failure
  tiles and the Description section on device are only
  verifiable on a real iPhone.

## v1.1.0 — parent-forwards-child fix (Worker A, 2026-12-06)

**Version:** 1.1.0 build 14 in ALL THREE places (`ipedle.toml`,
source `Info.plist` `CFBundleShortVersionString` /
`CFBundleVersion`, `BrewStore.version` / `BrewStore.build` in
`Sources/BrewStore/BrewModels.swift`). Renamed from 1.0.13 by
Devon 2026-12-06 ~11:50 CST, corrected to 1.1.0 ~11:51 CST; the
build number kept incrementing (14, not reset). **Deliverable
name is `~/workspace/your_files/BrewStore-v1.1.0.ipa`. No .ipa
was built by this worker — the ipeddle build + inspect +
repack + delivery is the coordinator's step; the tree is
version-bumped and host-verified ready for it.**

Devon's report, 2026-12-06 11:36–11:37 CST, two symptoms, same
class: (1) adding a source does not update the Today tab without
restarting the app; (2) source toggles do not visibly flip until
a restart, which then shows the right state. Follow-up the same
day: apps must ALSO show up in the Apps tab AS SOON AS they are
obtained, BOTH via Get from a source (download completes →
`state.library.importIPA`, TodayView.swift:300 and :475) AND via
IPA file import (`BrewStores.swift:1427` →
`state.library.importIPA`).

### Root cause (proven, not assumed)

`BrewStoreState` (`Sources/BrewStore/Sources/BrewStores.swift`
~:1318) held its child stores (`sources`, `tweaks`, `library`,
`certificates = BruCertificateStore.shared`) as plain `let`
properties with no objectWillChange forwarding. Every view
observes only `state` via @EnvironmentObject and reads THROUGH
it (`state.sources.allApps` on Today, `state.sources.sources`
in Sources, `state.library.apps` in Apps, …). When a child
store's @Published property changed, only the CHILD emitted
objectWillChange; the parent never did, so no view that
observes only `state` ever re-rendered. The VALUE still saved
(`save()` works), which is why a restart showed the correct
state — exactly Devon's report. Some flows LOOKED live only
because unrelated @State churn re-rendered the view (e.g. the
add sheet's isAdding flip); the toggle has no such churn, and
Today has none at all.

### Proof (host test, before the fix — the bug, reproduced)

New suite `host-tests/BruStoresV113HostTest.swift` (wired into
`run-host-tests.sh` after the V112 block; fixture
`race.ipa` from `make-small-ipa.py` via `BRU_FIXTURES`, loopback
server for the refresh fetch). It subscribes to
`state.objectWillChange` AND to each child store's
objectWillChange, mutates each child, and asserts TWO things
per mutation: the child emitted (>= 1) AND the parent
forwarded exactly the child's emissions (parent delta ==
child delta — also the no-double-fire check). A no-op
mutation asserts zero emissions on both. Against UNMODIFIED
v1.0.12 code it failed exactly as the root cause predicts —
**44 passed, 20 failed** (full failing output saved at
`~/workspace/goals/brustore-ios-alternative-app-store/hidden_files/v1.1.0-proof-before.log`):

- every "parent forwarded" check failed with `parent +0`
  while the child emitted (`child +3` for a plain add/toggle,
  `+6` add-via-fetch, `+5` refresh / Get upsert / file import,
  `+1`–`+2` certificate ops);
- every VALUE check passed (the values land — that is why a
  restart fixes it) and every child-emission check passed;
- the no-op toggle emitted nothing on either side.

Coverage: sources add (sync + via fetch) / toggle off/on /
refresh / remove / no-op; library Get-completion upsert
(`importIPA`, the exact call TodayView's download completion
makes), file-import upsert (`handleOpenURL` .ipa branch →
`importIPA` with sourceName `"Files"`, polled until the app
appears), signed upsert (`handleSigned`), delete
(`removeApp`); tweaks add (repo) / toggle / remove;
certificates `addSignedApp` / `deleteSignedApp` /
`setDefault` / `deleteCertificate` (seeded from a
certificates.json fixture — `importCertificate` needs the
Keychain and is not host-testable); Today regression (toggle
OFF drops the source's apps from `state.sources.allApps` AND
the parent emits; toggle ON brings them back).

Both Apps flows were traced, not assumed: the Get completion
in TodayView (:300 row download, :475 detail-sheet download)
and the file-import branch in `handleOpenURL` both funnel
into the single `BruLibraryStore.importIPA`, which ends with
`apps.append(app)` on the @Published `apps` array (plus
`importing` append/remove) — no path bypasses the store's
@Published, so no separate fix was needed for either flow.
The proof test covers each flow explicitly (Get upsert AND
file-import upsert, each with its own parent-emission
assertion).

### The fix (one central forwarding point)

`BrewStoreState.init` (`BrewStores.swift`, `private var
cancellables = Set<AnyCancellable>()` just above it)
subscribes to every ObservableObject child store's
objectWillChange and re-emits the parent's own — the standard
parent-forwards-child pattern, four lines:

`sources` / `tweaks` / `library` / `certificates`, each
`.objectWillChange.sink { [weak self] in
self?.objectWillChange.send() }.store(in: &cancellables)`.

Subscriptions are retained for the app's lifetime (the
cancellables live on the state); dropping one would silently
unregister it (real Combine cancels on deinit). No
`objectWillChange.send()` was sprinkled into mutation sites,
and no view was changed to observe a child store directly.
`purchases` is deliberately NOT forwarded — it is not
ObservableObject, and `recordPurchase` already broadcasts the
parent's own objectWillChange. `import Combine` was already
at the top of BrewStores.swift; the fix uses only standard
Combine (`sink` + `store(in:)`).

### After the fix

Same suite, same tree, only the forwarding added:
**BruStoresV113HostTest: 64 passed, 0 failed** (log at
`~/workspace/goals/brustore-ios-alternative-app-store/hidden_files/v1.1.0-proof-after.log`).
**Full suite: 1356 passed, 0 failed — HOST TESTS: ALL PASSED**
(log at `.../hidden_files/v1.1.0-full-suite.log`; 1292 in
v1.0.12 + 64 new, no regressions: per-suite counts
V113 64, V112 93, V111 53, V109 33, V105 73, stores 31,
diagnostics 62 + 41, UTType 108, downloader 118, JIT 98,
signing options 37 + 50, signing pure 38, IPA info 34,
reconcile 21, from-library 26, file picker 25, zip 15,
parsers 29 + 73, payment 118, unlock 87, URL code 29).

### Host harness changes (test-only, never in the app)

- `host-tests/CombineStub.swift` grew a REAL publisher
  (v1.1.0): the pre-existing stub's `send()` was a no-op with
  no `.sink`, and `@Published` never emitted, so no host test
  could observe a child store changing at all — the proof
  would have been vacuous. The stub now mirrors the real
  Combine behaviour the app relies on: one subscriber list
  per object instance (shared box behind every
  `objectWillChange` access), synchronous `send()`,
  `sink(receiveValue:)` returning an `AnyCancellable` that
  unregisters on cancel/deinit (`store(in:)` retains it), and
  `@Published` emitting on every set via the
  enclosing-instance subscript. Verified against real Combine
  semantics by a standalone probe first (assign, in-place
  append, didSet still fires, manual send, drop-cancels —
  all as expected). The stub still carries no other Combine
  API. The app code is untouched by this: on iOS the real
  Combine provides the same API.
- `host-tests/BruStoresStubs.swift`: `BruCertificateStore`
  stub now mirrors the real store's full published surface
  (`@Published certificates` + `signedApps`, file-backed
  load/save, `addSignedApp` / `deleteSignedApp` /
  `setDefault` / `deleteCertificate` with bodies copied from
  the real store). Documented deviations, all Keychain-shaped:
  `importCertificate` is NOT mirrored (needs SecPKCS12Import
  + provisioning parsing) and `deleteCertificate` omits the
  Keychain `deletePassword` call. The URL security-scope shim
  comment was corrected (the v1.1.0 test DOES call
  `handleOpenURL`).

### Honest gaps (v1.1.0 — host-proven only, NOT verified on a real iPhone)

- Forwarding is proven at the model layer on the Linux host.
  SwiftUI views cannot compile on the Linux host, so
  on-device rendering is only verifiable on a real iPhone.
- The stub sends @Published notifications AFTER the
  assignment; real Combine sends willChange BEFORE it. The
  test asserts only that an emission happened, never its
  order relative to the value, so the difference is
  unobservable here.
- `importCertificate` / `deleteCertificate`'s Keychain half
  is not host-testable; the certificates-array forwarding is
  proven via the seeded fixture + `setDefault` /
  `deleteCertificate`, which mutate the same @Published
  array through the same publisher.
- Views audit (Worker B, parallel): the view-side audit and
  any stale-comment corrections live with that worker, not
  in this section.

### On-device steps (give Devon these)

(1) install over 1.0.12; (2) add a source → switch to Today
immediately — its apps are there, no restart; (3) in Sources,
tap a toggle OFF → the toggle visibly flips at once AND the
source's apps vanish from Today at once; tap ON → both come
back at once; (4) tap Get on a source app → when the download
finishes, the app is in the Apps tab immediately, no restart;
(5) open an .ipa from Files → the app is in the Apps tab
immediately; (6) import an IPA → Apps tab shows it
immediately; (7) remove a source → Today updates immediately;
(8) kill + reopen — everything still matches. If any step
fails, send the exact behaviour + the Diagnostics copy + the
log.

### Rename residue (resolved by the coordinator at assembly)

Devon's rename (1.0.13 → 1.1.0) was applied to the version in
all three places, to this section's heading, and to every
"1.0.13" string in Worker A's files (BrewStores.swift
comments, CombineStub, BruStoresStubs, run-host-tests.sh,
BruStoresV113HostTest). The coordinator then ran a `sed`
(1.0.13 → 1.1.0) over the remaining release-annotation
comments in the parallel workers' files — `Views/AppsView.swift`,
`Views/TodayView.swift`, `Views/TweaksView.swift`,
`Views/BrewSourceDetailView.swift`, `Views/SourcesView.swift`,
`Settings/SettingsView.swift`,
`Signing/Views/BrewSigningFlowView.swift`,
`Signing/Views/BrewSignedAppsView.swift`, and
`host-tests/BruAppsDialogHostTest.swift` — and reworded the one
stale UI-liveness claim left in `BrewStores.swift`
(`upsertSigned`: "The Apps tab updates live — no relaunch")
to the forwarding mechanism. No "1.0.13" remains under
`Sources/` or `host-tests/` except this historical rename note
and the queue filename `v1.0.13-queue.md`, which stays as-is per
the parent. No bare "1.1" BrewStore version string remains
anywhere (the only "1.1" hits are vendored OpenSSL headers:
TLSv1.1, `OSSL_DEPRECATEDIN_1_1_0`). The "live toggle" remarks
in `addSource`/`refreshSource` were left as written: "live"
there means the current in-memory toggle value carried across
a write-back (data semantics), not a UI re-render claim.

## v1.0.12 — DELIVERED (coordinator, 2026-12-06)

**Deliverable:** `~/workspace/your_files/BrewStore-v1.0.12.ipa`, 7,821,460 bytes, md5 `70d067fd128065a405c3b836a92b6148`, 1.0.12 build 13, bundle `com.speakthepeak.brewstore`, min iOS 17.0, SDK 18.6, arm64, unsigned. `ipedle inspect` on the delivered file: Result OK. `unzip -t` clean, python testzip clean. Info-ZIP repack (26 entries, same set as the build output, all size+CRC byte-identical). Binary strings confirm the new code is in the delivered IPA (`BruDamagedSource`, `Delete damaged source`, `Records in sources.json (raw)`). v1.0.5–v1.0.11 md5s re-verified unchanged. Host tests: **1292 passed, 0 failed** (re-verified by the coordinator with a full-suite run: BruStoresV112HostTest 93 + BruDiagnosticsV112HostTest 41 on top of the 1158 from v1.0.11). Build warnings only: pre-existing unnecessary-try/await + the StikJIT 17.4 note + the NSLock-in-async-context warnings from the v1.0.11 downloader guard.

Devon's report, 1.0.11: sources.json HAS sources but the Sources tab is
empty. The v1.0.11 tolerant decode + purge removal are in the build, so
load() still drops his records at decode with some field shape the
v1.0.11 probe did not cover — and the drop was invisible. The
Diagnostics "last load drops" detail has NOT arrived; this work proceeds
from the coordinator's audit + a fresh 74-case host probe against the
real v1.0.11 code paths (real `BruSourceStore` relaunch per shape).
Version NOT bumped here (coordinator does the 1.0.12 / build 13 bump +
ipedle build); no IPA delivered by this worker.

### Probe results — hostile shape → before → after

| Shape | Before (v1.0.11) | After (v1.0.12) |
|---|---|---|
| app `size: 12345678.0` / `1.5e9` | kept (12345678 / 1500000000) | unchanged |
| app `size: 1e30` / `-1e30` | **CRASH — `Int64(Double)` traps (SIGILL, host-proven)** | clamps to `Int64.max` / `Int64.min`, no trap |
| app `size: 1e400` | whole file rejected by JSONSerialization | whole file still rejected (see limits); now reported as 1 drop with the reason instead of invisible |
| app `size: "1,234,567"` | kept, size nil | `1234567` (thousands separators stripped) |
| app `size: -5` / `" 12345 "` | kept (-5 / 12345) | unchanged |
| app `price: "$2.99"` / `"2.99 USD"` / `"€4.50"` | kept, price nil | `2.99` / `2.99` / `4.5` (currency symbols + trailing codes stripped) |
| app `price: 2` (int) / `"free"` | 2.0 / nil | unchanged (`"free"` stays nil) |
| app `versionDate` RFC 2822 | kept, date nil | parses (2024-05-01T12:00:00Z) |
| app `versionDate` millis / `yyyy/MM/dd` | parsed | unchanged |
| app `versionDate: "2024"` (bare year) | **mis-coerced: epoch + 2024 s (1970-01-01)** | 2024-01-01 |
| app `versionDate: "1714560000"` | epoch 2024-05-01 | unchanged |
| app `versionDate: "789000000"` | epoch 1995-01-01 | reference-date 2026-01-01 (same >1e9 epoch / <1e9 reference rule as JSON numbers) |
| app `iconURL: ""` | nil | unchanged |
| app `iconURL: " "` | **a %20 URL on Linux** (JSONDecoder's URL decode calls `URL(string:)` raw; corelibs accepts what Apple Foundation rejects) | nil (strings decoded + trimmed first) |
| app `iconURL` / `downloadURL` relative (`/icons/x.png`) | kept as a relative URL | unchanged (not a drop; relative URLs still load as URL values) |
| source `isEnabled` as `"true"` / `"false"` / `"yes"` / `"1"` / 0 / 1 / 2 | all correct | unchanged |
| source `apps: null` / `[null]` / `[string, good]` / `[number, good]` / `[bool, good]` | `[]` / good kept | unchanged |
| source `apps` as a single object | `[]` (object lost) | wrapped to a one-element array |
| source `tweaks: null` | `[]` | unchanged |
| source `tweaks` as a single object | `[]` (object lost) | wrapped to a one-element array |
| source `format: "BruStore"` / `"altstore"` / `"ALTSTORE"` | `.unknown` (no drop, format lost) | `.bruStore` / `.altStore` / `.altStore` (case-insensitive + old spelling) |
| source `format: 123` / `null` / `"BrewStore"` | `.unknown` / `.unknown` / `.bruStore` | unchanged |
| app `version: true`, `name`/`subtitle` as numbers, `minimumOSVersion: 17.0` | coerced ("true" / "123" / "17") | unchanged |
| app `paymentType: "URL"` / `"bogus"` | `.url` / nil | unchanged |
| tweak `tweakType: "DYLIB"` | `.dylib` | unchanged |
| app `screenshots` single string | `[url]` | unchanged |
| app `screenshots: [123]` | `[]` | unchanged |
| app `screenshots: [good, 123, good]` | **`[]` (good URLs lost)** | both good URLs kept |
| extra unknown keys (record + app level) | ignored | unchanged |
| library `selectedTweakIDs` single string | `["tw-abc"]` | unchanged |
| top-level `{"sources": [...]}` | **0 sources, 0 drops, no detail — invisible** | loads the array |
| top-level single object | **0 sources, 0 drops, no detail — invisible** | loads as one record |
| top-level UTF-8 BOM prefix | loads (Linux JSONSerialization tolerates a BOM) | loads (BOM stripped before parsing — do not rely on corelibs on iOS) |
| top-level trailing whitespace/newlines | loads | unchanged |
| top-level empty file (0 bytes) / `"null"` / garbage | **0 sources, 0 drops, no detail — invisible** | `lastLoadDropped = 1`, detail = `"sources.json is not valid JSON"`; file bytes unchanged |
| top-level `"[]"` / `"[null]"` / `["x"]` | 0 / 1 drop with detail / 1 drop with detail | unchanged (now also surfaced as damaged rows) |
| record missing `urlString` | kept, `urlString ""` | unchanged |
| duplicate `id` in two records | both kept | unchanged (no dedup) |
| CyPwn source (`https://ipa.cypwn.xyz/cypwn.json` / `xyz.cypwn.ipa`) | **memory 0, disk 1, dropped 0 — silently filtered** | loads and stays (filter removed, see below) |

### What changed

- **Overflow clamp (`BrewModels.swift`, `BruTolerantDecode.int64(fromDouble:)`):**
  `Int64(Double)` traps on out-of-range / NaN / inf, so `size: 1e30`
  crashed the app on load. Finite out-of-range values now clamp to
  `Int64.min`/`Int64.max`; NaN/inf yield nil. Deliberate split: a
  huge-but-finite size is still a size (the app stays listed); a
  non-finite one is not.
- **Numeric strings (`numericString`):** strips thousands separators,
  leading currency symbols/codes (`$€£` etc.) and trailing codes
  (`"2.99 USD"`) before `Double`/`Int64` parsing; `"free"` still
  yields nil. Used by `int64` and `double` (size + price).
- **Dates (`parseDateString`):** a bare year (`"2024"`) is parsed as
  the year BEFORE the numeric branch (it used to become epoch+2024s);
  numeric strings now use the same >1e9 epoch / <1e9 reference-date
  rule as JSON numbers; RFC 2822 (`EEE, dd MMM yyyy HH:mm:ss Z` /
  `zzz`) and `yyyy-MM-dd'T'HH:mm:ss[.SSS]` added.
- **URLs (`url` / `urlArray` / `stringArray`):** decode strings first
  and trim, so `""` / `" "` are nil on both platforms instead of
  depending on corelibs-vs-Apple `URL(string:)` behaviour;
  `urlArray`/`stringArray` walk mixed arrays element by element
  (good elements survive a non-string neighbour).
- **Single-object arrays (`BruSource.decodeElements`):** `apps` /
  `tweaks` given as one object wrap to a one-element array.
- **Format (`BruSourceFormat.init?(rawValue:)`):** case-insensitive,
  accepts the old `"BruStore"` spelling.
- **`loadRecords` (`BrewStores.swift`, new return tuple):**
  `(kept, dropped, unreadable, nestedDropped, dropDetail, rawCount,
  unreadableDetail, droppedRaw)`. Strips a leading UTF-8 BOM; a
  top-level dict decodes its `"sources"` array (BruSource loads
  only — a tweaks/library file shaped that way is pathological) or
  itself as one record; `rawCount` is the number of candidate
  records found (array elements, the inner `"sources"` array, or 1
  for a lone dict record — 0 when missing/unreadable/not a
  container); `unreadableDetail` is `"sources.json is not valid
  JSON"` / `"sources.json is not a JSON array"` (file name from the
  URL, so tweaks/library read their own names); `droppedRaw` is one
  `(preview: String, dict: [String: Any])` per dropped record in
  file order — preview is the first 200 chars of the record's
  re-encoded JSON (or its raw text when re-encoding failed, `"?"`
  only when neither is available), dict is `[:]` for a non-object
  element. `previewJSON` wraps scalars before `data(withJSONObject:)`
  (a bare string/number FATALS that call — caught by the probe run).
  All call sites updated (BruSourceStore, BruTweakStore,
  BruLibraryStore, `diskSources` / `diskLibraryCount` /
  `diskTweaksCount`).
- **CyPwn filter REMOVED (`BruSourceStore.load()`):** the v1.0.5
  removal was about the BUILT-IN pre-installed library, which no
  longer ships; the load-time filter was a one-time migration that
  has had six versions to run, and as a permanent rule it silently
  hid any source a user deliberately added with that URL — exactly
  the "file has it, tab doesn't" symptom class (probe: memory 0,
  disk 1, dropped 0). A CyPwn source present now is user-added and
  loads normally. No replacement filter. (Forced test update:
  `BruStoresV105HostTest` section (4) now asserts all four rows load
  and stay, and the `BruStoresHostTest` comment was updated — the old
  test asserted the removed behaviour, so the suite could not stay
  green without it.)
- **Unreadable files are visible:** when `unreadable` is true,
  `BruSourceStore.load()` (and the same rule in BruTweakStore /
  BruLibraryStore) sets `lastLoadDropped = 1` and
  `lastLoadDropDetail = unreadableDetail`, so Diagnostics shows a
  drop with the reason instead of "no records dropped". The file is
  still left in place, never rewritten.
- **Damaged-row plumbing (for Worker B — exact API):**
  - `struct BruDamagedSource: Equatable, Identifiable { let id: String; let name: String; let urlString: String; let errorDetail: String; let rawPreview: String }` — in BrewStores.swift next to `BruDiskSource`.
  - `BruSourceStore.@Published var damagedSources: [BruDamagedSource] = []` — one row per dropped record, in file order. `id`/`name`/`urlString` are the record's raw strings when present; fallbacks: id `"damaged-<index>"` (index among dropped rows), name = urlString if present else `"Damaged source"`, urlString `""` if absent. `errorDetail` is the matching record-level dropDetail entry (`"record[N]: …"`) or `"could not be read"` when the detail was capped away; `rawPreview` is the droppedRaw preview.
  - `private var preservedRawRecords: [Any] = []` — the raw records behind `damagedSources`, same order: the raw dict for a dict record, the raw element itself (string / number / null / array) for a non-object record. **Deviation from the task spec (deliberate, see below): the type is `[Any]`, not `[[String: Any]]`.**
  - `func removeDamagedSource(id: String)` — removes the row AND its preserved raw record (same index), then `save()`.
  - `func diskRawRecordCount() -> Int` — top-level element count in sources.json via JSONSerialization only (BOM stripped first); 0 when missing/unreadable/not an array. A disk count above the in-memory count is the visible signature of dropped/damaged records. Note: a dict file returns 0 here even though `loadRecords` loads its records (`rawCount` counts them) — the dict-file case is an edge; Diagnostics should treat a 0 from this call on a dict-shaped file as "not an array", not "empty".
  - `save()` merges: with no damaged rows the original path runs unchanged; otherwise it encodes `sources`, parses them back to JSON values, appends `preservedRawRecords`, re-encodes and atomic-writes. If the merge fails for any reason it falls back to writing `sources` alone AND logs via SigningLog (`"Sources save: damaged-record merge failed …"` / `"… write failed … — falling back to sources only"`).
  - `addSource(urlString:)` and `addSource(from:)` remove a damaged row with the same `urlString` (row + preserved raw) when the new source is appended — re-adding a URL replaces the damaged row instead of duplicating it.
  - `BruStorePersistence.recordDropReasons(from detail: String?) -> [String]` (file-private helper): extracts the `"record[N]: <reason>"` entries from a joined dropDetail string, in order, for the damaged-row `errorDetail` (nested/field entries read `"record[N] app[5]: …"` and are skipped).
  - Note for Worker B: after this fix a dict record cannot fail `BruSource` decode at all (the tolerant init only throws when the value is not a keyed container, and `loadRecords` only decodes dicts), so in practice damaged rows are non-object top-level elements. A damaged row's `urlString` is therefore usually `""` and its name `"Damaged source"`; the dict-carrying side (urlString extraction, re-add replacement) is defensive for future model changes.

### Deliberate deviation from the task spec — `preservedRawRecords` is `[Any]`, not `[[String: Any]]`

The spec's `[[String: Any]]` cannot faithfully hold a non-object
element (a string / number / null / array has no dict). Storing
`[:]` for one round-trips as `{}`, and `{}` decodes as a BruSource
with all defaults — so the damaged row would resurrect on the next
launch as a phantom "Unknown Source" instead of staying a damaged
row. That was caught live: the first V112 test run saved `[good,
{}]` (the `"x"` had become `{}`) and then crashed on the relaunch
assertion. `[Any]` holds the raw dict for dict records and the raw
element otherwise, so `"x"` round-trips as `"x"`. The public API
Worker B builds on (`BruDamagedSource`, `damagedSources`,
`removeDamagedSource(id:)`, `diskRawRecordCount()`) is exactly as
specified; only this private store's element type differs. The
recovery of a non-object element goes through its preview (the
preview IS the full re-encoded JSON when it fits in 200 chars,
proved by `preview.count < 200`) and parses it with
`.allowFragments` — without that option a top-level string/number
is rejected by `jsonObject` and the recovery silently falls through
to `[:]` (that was the actual bug in the first run). A longer
element whose preview was truncated cannot be parsed back and falls
back to `[:]` (documented in the code).

### iOS-vs-Linux notes (cannot run the iOS path on this host)

- `URL(string: "")` is nil on both (host probe); `URL(string: " ")`
  is NON-nil on Linux (a %20 URL) — the `url()`/`urlArray` rewrite
  (decode strings, trim first) removes that divergence for empty /
  whitespace-only values. A URL string with an interior space
  (`"https://example.com/my icon.png"`) still depends on the
  platform's `URL(string:)` — Linux accepts it, iOS is believed to
  reject it; the tolerant decode degrades it to nil on either side,
  but which side keeps the URL is unproven on device.
- JSONSerialization on Linux tolerates a UTF-8 BOM and rejects a
  top-level scalar (`"null"`, `42`) and out-of-range numbers
  (`1e400`) at parse time; the BOM is stripped explicitly and the
  rejections surface as the unreadable reason, so behaviour should
  match iOS, but the BOM tolerance on iOS is assumed, not proven.
- `JSONDecoder` integer decoding of `1e30`/`-1e30` does not trap on
  Linux (it throws or clamps before `int64(fromDouble:)` runs); the
  clamp itself is plain Swift and platform-independent. The
  `Int64(Double)` trap is Swift-runtime behaviour, identical on iOS.
- `DateFormatter` RFC 2822 parsing (`EEE, dd MMM yyyy HH:mm:ss Z`)
  and the `yyyy` bare-year parse use `en_US_POSIX` + GMT explicitly,
  so they should agree on iOS; unproven on device.
- `Double(Int64.max)` rounds to 2^63 on both platforms, so the clamp
  boundary is the same.

### Known limits (not fixed here)

- A file containing an out-of-range JSON number (`size: 1e400`)
  is rejected WHOLE by JSONSerialization ("data is not in the
  correct format") — no per-record recovery is possible in
  `loadRecords` without a custom JSON parser. The store now reports
  it as one drop with the reason and preserves the file.
- `rawCount` counts records found in the file (array elements, inner
  `"sources"` array, or 1 for a lone dict) rather than the spec's
  literal "0 when the file does not parse as an array" for the dict
  cases — a 0 for a file that yielded records would be a false
  mismatch signal in Diagnostics. Documented here for Worker B.
- Duplicate source `id`s are both kept (no dedup in load).

### Worker B — damaged rows + Diagnostics (v1.0.12, 2026-12-06 — assembled + built by coordinator)

Builds on Worker A's exact API (`BruDamagedSource`, `damagedSources`,
`removeDamagedSource(id:)`, `diskRawRecordCount()`). No version bump
here (coordinator does the 1.0.12 / build 13 bump + ipedle build).

**Sources tab (`Views/SourcesView.swift`) — what a damaged row looks like:**
- Damaged rows render in the SAME List as the good sources, right
  after them: orange warning-triangle icon (`exclamationmark.triangle.fill`)
  instead of the app icon, the name as headline (in practice
  `"Damaged source"` — a dict record cannot fail the tolerant decode
  now, so damaged rows are non-object elements with no URL), the
  `errorDetail` as a caption (e.g. `record[1]: not an object`), and
  the raw preview truncated to two lines in monospace. No toggle, no
  refresh button, no swipe-to-delete — there is nothing to fetch
  until the record is fixed or deleted.
- Tapping a damaged row opens a detail sheet (same sheet pattern as
  the add-source sheet): "Why this source could not be read" (full
  `errorDetail`), "Raw record" (full 200-char `rawPreview`), a
  destructive "Delete damaged source" button (calls
  `removeDamagedSource(id:)`, which also removes the preserved raw
  record from sources.json), and a "Fixing it" hint — if the row has
  a URL: "re-adding the same source URL replaces the damaged row";
  if not: the record is not a source object at all, delete it and
  add the repo again from its URL.
- The empty state ("No sources yet") now shows ONLY when BOTH
  `sources` and `damagedSources` are empty — a damaged row must
  never hide behind "No sources yet". Normal source rows, the red
  plus buttons, the save-failure banner, and add/toggle/remove
  behaviour are untouched.

**Diagnostics (`Settings/BruDiagnostics.swift` + `BruDiagnosticsView.swift`) — new lines:**
- New snapshot fields (additive, all defaulted — the existing
  `BruDiagnosticsHostTest` still compiles and passes untouched):
  `rawRecordCount: Int = 0`, `damagedSources: [BruDiagnosticsDamagedSourceRow] = []`
  (new row type: name / urlString / errorDetail / rawPreview).
  The view passes `state.sources.diskRawRecordCount()` and maps
  `state.sources.damagedSources` into it.
- "Sources on disk" section, after the decoded count:
  - `"Records in sources.json (raw)": N` — the raw top-level
    element count, next to `"Sources in sources.json"` (decoded).
  - `"Raw vs decoded": "MISMATCH — R raw records, D decoded"` when
    raw != decoded.
  - One `"Damaged source N"` row per damaged source (numbered
    labels, never the name — two rows with the same fallback name
    would collide, since the view uses the label as the ForEach
    id): value is `"<name>[ — <url>] — <errorDetail>[ — <truncated preview>]"`,
    the preview cut to 120 chars + "…" in the row.
  - The existing "Last load" row is unchanged (it already renders
    `lastLoadDropDetail`, including the unreadable-file reason).
- `text()` (Copy diagnostics) includes all new lines, plus a
  trailing `"Damaged sources — full record previews"` block with
  the FULL 200-char preview per damaged source (`"Raw: …"`) — the
  section rows carry only the truncated preview, so the copy is
  where the failing field is fully visible without a Mac.

**Raw-vs-decoded count asymmetry — read this before "fixing" it:**
`diskRawRecordCount()` counts top-level ARRAY elements only
(JSONSerialization, BOM stripped); `loadRecords`' internal
`rawCount` also counts records inside a top-level DICT file (inner
`"sources"` array, or 1 for a lone dict). So for a dict-shaped
sources.json the raw row reads `0` while the decoded row reads N —
that is NOT a real mismatch, and Diagnostics says so instead of
crying wolf: the "Raw vs decoded" row reads `"0 raw records, N
decoded — the file is a top-level object, not an array (raw count
is 0 for dict files)"` (no "MISMATCH" wording). Any other raw !=
decoded pair IS flagged MISMATCH. Do not "fix" the asymmetry in
the store — the two calls deliberately answer different questions
(raw file shape vs decoded records).

### Host tests (v1.0.12) — Worker B

New `host-tests/BruDiagnosticsV112HostTest.swift` (wired into
`run-host-tests.sh` right after the existing Diagnostics block;
compiles `Settings/BruDiagnostics.swift` only — Foundation-only,
no store sources; store-level damaged-row behaviour stays in
BruStoresV112HostTest): 41 checks — raw == decoded shows no flag,
raw != decoded shows MISMATCH with both counts (in the row and in
`text()`), empty file (0/0) shows no flag, dict-file case (raw 0,
decoded 2) gets the object-not-array wording with no MISMATCH,
damaged rows render with name / error / truncated preview (120
chars + "…", full tail absent from the row), two same-named damaged
rows get distinct labels, a short preview shows whole with no
ellipsis, `text()` carries the full 200-char preview in the
full-preview block, no damaged rows → no rows and no block, and
the unreadable-file last-load detail renders
(`"dropped 1 unreadable record(s) — sources.json is not valid JSON"`).
Full suite: **1292 passed, 0 failed** (was 1251 after Worker A;
V112 Diagnostics adds 41).

### Honest gaps (host-proven only, NOT verified on a real iPhone)

- On-device steps (give Devon these): (1) install over the existing
  1.0.11 (same container — sources.json must survive); (2) open the
  Sources tab — every source from sources.json is listed, including
  any CyPwn source he added; (3) Settings → Diagnostics — disk
  count == listed count, load drops 0 (or 1 with the unreadable
  reason if his file is corrupt); (4) kill + reopen — still listed;
  (5) if a source was previously invisible, it now appears (or
  appears as a damaged row with its error shown). If any step fails, send the Diagnostics copy + the
  log.

## v1.0.11 — DELIVERED (coordinator, 2026-12-06)

**Deliverable:** `~/workspace/your_files/BrewStore-v1.0.11.ipa`, 7,792,631 bytes, md5 `5cbe3442bccc38eedd4801ce9fa2b2ec`, 1.0.11 build 12, bundle `com.speakthepeak.brewstore`, min iOS 17.0, SDK 18.6, arm64, unsigned. `ipedle inspect` on the delivered file: Result OK. `unzip -t` clean, python testzip clean. Info-ZIP repack (26 entries, all size+CRC byte-identical to the build output). Binary strings confirm the new code is in the delivered IPA (`BruDiagnosticsView`, `Copy diagnostics`, `Sources load: skipped`, `Open .ipa failed`, `alreadyDownloading`, `bruJITMarksSurvivingReboot`). v1.0.5–v1.0.10 md5s re-verified unchanged. Host tests: **1158 passed, 0 failed** (1096 in Worker A's full run + 62 new BruDiagnosticsHostTest in the coordinator's full run; was 1037 in v1.0.10).

### Reproduced cause — why NO sources saved (Worker A, proved on host before the fix)

A probe compiling the real v1.0.9 models showed each of these nested field shapes fails the WHOLE `BruSource` decode, dropping the entire source at load — and v1.0.9's `load()` then re-saved the kept list, rewriting `sources.json` to `[]` (exactly what Devon found on his phone):

| Failing field | Error |
|---|---|
| app `size` as string `"12345678"` | `typeMismatch Int64 @ apps[0].size` |
| app `versionDate` as ISO string `"2024-05-01T12:00:00Z"` | `typeMismatch Double @ apps[0].versionDate` |
| app `iconURL` / `downloadURL` `"ht tp://bad"` | `dataCorrupted "Invalid URL string" @ apps[0].iconURL` |
| one bad URL inside app `screenshots` | `dataCorrupted @ apps[0].screenshots[1]` |
| app `price` as string `"2.99"` | `typeMismatch Double @ apps[0].price` |
| app `version` as number, `name`/`subtitle` as numbers | `typeMismatch String` |
| tweak missing `isEnabled` / `version` / `tweakType` (BruTweak had no custom init) | `keyNotFound` |
| tweak `size` as string, tweak `downloadURL` unparseable | `typeMismatch Int64` / `dataCorrupted` |
| source missing `isEnabled` / `apps`, ISO-string `lastRefresh`, bad top-level `iconURL` | `keyNotFound` / `typeMismatch Double` / `dataCorrupted` |
| library record missing `selectedTweakIDs`, ISO `dateAdded`/`expiryDate` | `keyNotFound` / `typeMismatch Double` |

Any ONE of these in a source record dropped the whole source; the purge then destroyed the record and the evidence. After the fix every shape above decodes (size `"12345678"` → `12345678`, ISO date → real date, bad URL → `nil`, bad screenshot skipped with good ones kept), and a non-object element in `apps`/`tweaks` is skipped individually with neighbours kept in order. NOT provable on host: how such a value got into Devon's file in the first place (the parser normalises every repo field before saving and a parser-built round-trip is clean — likely an older build's save, an imported/edited file, or an iOS-vs-Linux `URL` parsing difference). The drop mechanism and the purge are both fixed regardless of entry path.

### What changed

- **Sources persistence (Worker A):** `BruTolerantDecode` helpers (Int64/Double/String/Bool/URL/date coercions; dates accept ISO8601, `yyyy-MM-dd`, epoch numbers, encoder reference-date doubles); `BruDecodeDropLog` (nested + field drops with `DecodingError` key-path descriptions); `BruApp` fully non-throwing per field; new tolerant `BruTweak`, `BruSource` (per-element `apps`/`tweaks` decode via unkeyed-container walk, bad element consumed so neighbours survive), and `BruLibraryApp` inits. `loadRecords` returns `nestedDropped` + capped `dropDetail` and treats non-object top-level elements as single dropped records. **Destructive purge removed from all three `load()`s** (sources, tweaks, library — verified no other store purges on load). New published Diagnostics state on all three stores (`lastSaveError`, `lastSaveAt`, `lastLoadDropped`, `lastLoadDropDetail`) + `diskSources()` / `diskLibraryCount()` / `diskTweaksCount()` (fresh disk re-reads). `BruDiskSource` gained `urlString` (brief said id/name/isEnabled only; Worker B's Diagnostics view renders it). V109/V105 host tests updated to the new semantics (records load tolerantly; file bytes unchanged after load; CyPwn still filtered in memory only) — V109 now 33 checks, V105 73.
- **Red plus + Diagnostics + verification pass (Worker B):** see the section below. Holes found + fixed: icon loader never retrying failed loads; downloader concurrent-same-destination corruption (new `.alreadyDownloading`); JIT marks surviving reboots in UserDefaults (new `bruJITMarksSurvivingReboot`, 5 s tolerance); purchase + unlock-attempt stores whole-file decode wiping all records on one bad entry (now per-record tolerant); repo-tweak download leaving a second full copy in `Tweaks/<repo-id>/` (removed after `addLocalTweak` copies it).
- **Assembly fixes (coordinator):** (a) `handleOpenURL` .ipa/.deb/.dylib/.zip paths: bare `catch {}` now logs via `SigningLog` ("Open .ipa failed: …", "Open tweak failed: …"). (b) `upsertSigned`: re-signing a bare .ipa whose bundleID is already signed inserted a duplicate signed record (flip branch only matches unsigned, insert only dedupes by fileName) — a signed record with the same bundleID is now updated in place. (c) Worker B's reported hole #1 (concurrent duplicate adds racing the pre-append URL check) is NOT real and was NOT applied: `BruSourceStore` is `@MainActor` and there is no suspension point between the duplicate check and the append, so the second caller always sees the placeholder and takes the refresh branch.
- **Known consequence (not a hole):** since `load()` no longer rewrites the file, dropped CyPwn rows now stay in `sources.json` forever (filtered in memory each launch, never purged). Harmless; documented here rather than re-adding a write on load.
- **Honest gaps:** host-proven only, NOT verified on a real iPhone. Diagnostics cannot show the last reconcile outcome (no result is retained) or the last picker outcome (v1.0.7 fix logs only to the device console) — both lines say so explicitly instead of inventing a value. The downloader in-flight guard uses `NSLock` in an async context (compiler warnings only, builds fine; would be an error in Swift 6 language mode).

### On-device test steps

(1) Add a source, kill the app, reopen — source still there, and Settings → Diagnostics shows the same count from disk. (2) Screenshot the Add Source buttons — plus is red and readable. (3) Open Settings → Diagnostics and confirm every line matches reality (toggle a source off, reopen Diagnostics — the stored value changed). (4) Import an IPA + Get an app — both appear immediately. (5) Tap a toggle once — flips and stays. If any step fails, send the exact behaviour + the Diagnostics copy + the log.

## v1.0.11 — verification pass + red plus + Diagnostics (Worker B, 2026-12-06)

Worker B's three jobs for v1.0.11 (Worker A owns the persistence fix in
`BrewStores.swift` / `BrewModels.swift` / `BrewSourceParser.swift`):
red plus on the Add Source buttons, the read-only Settings →
Diagnostics screen, and a verification pass over every earlier fix
(v1.0.2–v1.0.9) hunting holes of the SAME class as the ones that
slipped through (silent `try?`, stale snapshots, write-back races,
toggles that save but don't apply). No version bump, no IPA build
(coordinator does both). No delivery section here — the coordinator
writes it at assembly.

### 1. Red plus on the Add Source buttons

`Views/SourcesView.swift`: both Add Source buttons rebuild their
label as an HStack with a red plus image + the text — ONLY the plus
is red (`BrewStore.red`, #FF3B30); a plain `.foregroundStyle` on the
Label would have recoloured the text too. The empty-state button was
`.borderedProminent` tinted orange — a red icon on an orange fill is
unreadable — so it is now `.buttonStyle(.bordered)` (non-filled),
red plus visible on the app background, text readable. The sheet's
Add button is text-only (no plus) and is untouched. Layout is not
host-testable — verify visually on device.

### 2. Settings → Diagnostics (read-only)

New `Settings/BruDiagnostics.swift` (Foundation-only snapshot +
copyable text rendering, host-tested) and
`Settings/BruDiagnosticsView.swift` (SwiftUI view, row added in
`SettingsView.swift` Logs section). Every line is a fact read from
disk or from the last operation's retained result when the screen
opens (on appear + Refresh button); nothing is a hardcoded "OK", and
a fact with no retained value reads "not recorded". A "Copy
diagnostics" button copies the whole block as text (UIPasteboard).
Lines shown:

| Line | Source |
|---|---|
| Sources on disk: count + names, each stored `isEnabled` as read from disk | `sources.diskSources()` (Worker A, returns `[BruDiskSource]` with `id` / `name` / `urlString` / `isEnabled`) |
| Sources in memory + disk-vs-memory mismatch flag | `state.sources.sources.count` |
| Last save: `FAILED — <error>` (+ last good save time) or `saved OK — <time>` | `sources.lastSaveError` / `lastSaveAt` (Worker A: `lastSaveAt` is the last SUCCESSFUL save only) |
| Last load: dropped count + detail | `sources.lastLoadDropped` / `lastLoadDropDetail` (Worker A: whole records + nested drops combined) |
| Library on disk vs in memory + mismatch flag | `library.diskLibraryCount()` (Worker A) vs `state.library.apps.count` |
| Last reconcile | NOT RECORDED — `BruLibraryStore` retains no reconcile result; the disk-vs-memory counts above are the check (do NOT edit `BrewStores.swift` to add it — out of scope for this worker) |
| Last import | Most recent library app's name + `dateAdded` — no import/Get result is retained anywhere (`TodayView` / `BrewSourceDetailView` keep `downloadingIDs` as local `@State` and discard the `importIPA` return); "Importing now" count from `library.importing` |
| Last picker outcome | NOT RECORDED — the v1.0.7 fix logs only to the device console (`[BrewFilePickerFix]` / `[FilePickerFix]` NSLog lines); no outcome is retained in Swift |
| JIT readiness | Live `BruJITManager.shared.refreshStatus()` (pairing / VPN / DDI / TXM / iOS) + marked JIT-enabled apps from `enabledApps` |
| Purchases | `state.purchases.purchases.count` + most recent purchase (app, date, verification text) |

Also wired: `SourcesView` shows a visible banner (top of the Sources
list) whenever `state.sources.lastSaveError` is non-nil, with the
error and the last successful save time — a failure that only lives
in the log is not a fix Devon can see. Assumes Worker A's
`lastSaveError` / `lastSaveAt` are `@Published` (they are, in the
landed `BrewStores.swift`).

### 3. Verification pass — what held, what was found + fixed

| Fix | Re-checked | Result |
|---|---|---|
| v1.0.2 icons | `BruAppIconView` / `BruIconCache` / `BruIconLoader`; `importIPA` icon extract; reconcile icon backfill | HOLE FOUND + FIXED: `BruIconLoader.load` set `loadedFor` BEFORE the await, so a failed fetch (offline, bad URL) marked the icon done and the letter tile stuck until the row was rebuilt with a new taskID — a failed load that never retries (same class as the v1.0.3 "failed fetch stays failed" bug). Now `loadedFor` is set only on a successful load, so a later `.task` re-run retries. `Shared/BrewAppIconView.swift`. Icon extract + backfill hold. |
| v1.0.2 signed apps appear | `onSigned` always called; `upsertSigned`; `reconcile` | HOLDS, except one hole in Worker A's file — see §4. |
| v1.0.2 input delay | Grep for `Data(contentsOf:)` / `copyItem` / `BruIpaInfo.read` / `contentsOfDirectory` in views + signing | HOLDS — heavy work is off-main everywhere; `BruTweakDetailView` loads its file list off-main in `.task`. |
| v1.0.3 downloader resume | `BruDownloader.download` / delegate / sidecar / `fetchData` | HOLE FOUND + FIXED: the row Get button and the detail sheet's Get button keep SEPARATE `downloadingIDs` state, and the same app can be listed by two sources — so two callers could download the same destination concurrently, both appending to the one `.part` file (interleaved/corrupt bytes, each attempt's size check then failing against the shared file). `download()` now claims the destination path in a locked static set; a second caller gets new `BruDownloadError.alreadyDownloading` ("This file is already downloading.") at once. Claim released in a `defer`. `Sources/BrewDownloader.swift`. |
| v1.0.3 more instant / no restart | `shouldMove`, TaskGroup `refreshAll`, `refreshStale`, signing-sheet cert re-select, post-sign flags from live defaults, delete → forced reconcile, icon `.task(id:)` | HOLDS — `buildRequest` overrides the two post-sign flags from the Settings defaults passed at sheet presentation (v1.0.3 fix intact); cert re-select `onChange` intact; `BruSignedAppsView` delete forces `reconcileLibrary(force: true)`. |
| v1.0.4 JIT | `BruJITManager` marks, `refreshStatus`, pairing import, `clearEnabled` callers | HOLE FOUND + FIXED: enabled marks lived in UserDefaults and were reloaded verbatim, so after a reboot the Apps tab still showed "JIT on" for apps that had definitively lost it (stale snapshot as live state). Pure helper `bruJITMarksSurvivingReboot(marks:bootDate:)` in `Signing/BrewJITSupport.swift` drops marks predating the current boot (5 s tolerance); `BruJITManager.loadEnabled` applies it on every load. Marks from this boot survive (BrewStore may have restarted while the target kept running). Also fixed the stale comment that claimed marks are "cleared when … the pairing file changes" — no such code exists. `Signing/BrewJITManager.swift`. |
| v1.0.5 toggle / Today / detail / CyPwn / HTTP | Toggle audit; `TodayView.enabledApps`; `BrewSourceDetailView` live lookup; CyPwn filter; HTTP gate | HOLDS — all toggles are value-driven (no flip-only setter left); Today reads the live `@Published` store; detail resolves live via `store.source(id:)`; CyPwn filter still in `load()`; HTTP gate is case-insensitive. Consequence of Worker A's v1.0.11 change (not a hole): `load()` no longer rewrites the file, so dropped CyPwn rows now stay in `sources.json` forever (filtered in memory each launch, never purged). |
| v1.0.6 payments | `BruPurchaseStore`, `BruUnlockCodeAttemptStore`, `BruPaymentSheet` verify/unlock flows | HOLES FOUND + FIXED: both stores decoded the whole file as one array — one malformed record wiped ALL purchases (a paid app would show "Pay" again after a restart) or ALL lockout state (a corrupt file would have cleared an active 15-minute lockout) — the exact v1.0.9(c) class. Both loads are now per-record / per-entry tolerant (bad entries skipped, good ones kept). Both saves were silent `try?` — failures now print to stdout (this file is Foundation-only/host-tested, so no `SigningLog`/OSLog; same pattern as `BruDownloader.log`). `Sources/BrewPayment.swift`. Sheet flows hold (network failure counts no unlock attempt; code discarded in a defer on success AND failure; purchase stores only a truncated receipt reference). |
| v1.0.7 picker | `BrewScopedFile.stage`, all picker call sites, ObjC fix logs | HOLDS — scope + copy share one synchronous operation in every staged path; the already-correct pickers (certificates, pairing, Edit, Settings JIT) still copy inline on one thread. Picker outcome is not retained anywhere — Diagnostics says so (§2). |
| v1.0.8 signing toggles | `BruSignEngine.applyOptions` helper gating; `BruTweakHandler` missing-helper logging; `unappliedOptions` | HOLDS — the handler runs when ONLY a bundled-helper option is on; a missing helper is logged and skipped, never faked (`BruTweakHandler.swift:93,110,228`); `unappliedOptions` is still empty. |
| v1.0.9 library / sources | Non-store parts (banner is §2); store internals are Worker A's | HOLDS except three holes in Worker A's files — see §4. |
| (new, same class) repo-tweak download | `TweaksView` + `BrewSourceDetailView` `downloadRepoTweak` | HOLE FOUND + FIXED: the download landed in `Tweaks/<repo-tweak-id>/` and `addLocalTweak` COPIED it into `Tweaks/<uuid>/` — leaving a second full copy of every downloaded tweak on disk forever (nothing ever cleaned it). The original + its empty folder are now removed after the store owns its copy. Both view files. |

### 4. Holes found in Worker A's files (NOT edited — for the coordinator to apply at assembly)

1. `BrewStores.swift` `BruSourceStore.addSource(urlString:)` — concurrent duplicate add: two concurrent calls for the same URL (deep link racing the sheet) both pass the pre-append `sources.first(where: { $0.urlString == trimmed })` check, then both append → two records with different ids for one repo. The write-back re-checks by id only, never by URL. Fix: re-check by URL before appending (or dedupe on the write-back).
2. `BrewStores.swift` `BrewStoreState.handleOpenURL` `.ipa` / `.deb` / `.dylib` / `.zip` paths — `catch {}` swallows import failures silently: tapping a deep link for a broken IPA shows the user NOTHING. Fix: log the failure via `SigningLog.shared.info` (visible in Settings → Logs).
3. `BrewStores.swift` `BruLibraryStore.upsertSigned` — bare-`.ipa` re-sign of an already-signed bundleID inserts a duplicate signed record: the second branch only flips an UNSIGNED same-bundle record, and the third branch only dedupes by `fileName` (which differs per sign). Fix: when a signed record with the same bundleID already exists, update its file/version/expiry instead of inserting.

### 5. Host tests

New `host-tests/BruDiagnosticsHostTest.swift` (62 checks, standalone
**62 passed, 0 failed** — verified against the real tree including
Worker A's landed `BrewStores.swift`, with the same compile
invocation pattern as the `BruStoresV109HostTest` block plus
`$ROOT/Settings/BruDiagnostics.swift` +
`$ROOT/Signing/BrewJITSupport.swift` + `LoopbackTestServer.swift`;
the coordinator wires it into `run-host-tests.sh` — this worker did
not edit the runner). Sections: snapshot rendering 27 (counts,
names, stored `isEnabled`, failure/mismatch/`not recorded` lines,
copy text); store disk APIs 15 (`diskSources()` matches the file —
count, names, stored `isEnabled`, including after a toggle;
corrupt non-object record skipped with `lastLoadDropped == 1` and a
detail string; `diskLibraryCount()` matches); purchase-store
tolerant load 4; attempt-store tolerant load + lockout survival 5;
downloader in-flight guard 5 (second same-destination download
refused with `.alreadyDownloading`; claim released for a later
download; different destinations still run concurrently); JIT
boot filter 6; never-saved line 1. Disk sections use the same guard
as `BruStoresV109HostTest` (run only when no `BrewStore`/`BruStore`
tree exists under Documents/, tree deleted afterwards).

Caught while verifying: `JSONSerialization.data(withJSONObject:)`
on a bare string traps (fatal error) in swift-corelibs-foundation
instead of throwing — the attempt-store load now guards the call
with an `as? [String: Any]` cast first. Also caught: a new
`BruDownloadError` case needs covering in BOTH `userMessage` and
`underlyingError` (exhaustive switches).

Full existing suite re-run after these changes (with
`TMPDIR=~/workspace/.tmp-build` — the plain `/tmp` run failed
environmentally when the service restart wiped the runner's mktemp
work dir mid-run; every failure was the missing work dir, not code):
**HOST TESTS: ALL PASSED** (downloader 118, JIT 98, payment +
unlock-code suites green, V105 73, V109 33, V111 53 — Worker A's
v1.0.11 additions included). SwiftUI view files parse-checked
(`swiftc -parse` with the stub modules); the iOS build itself is
the coordinator's job.

### 6. Files changed/added (Worker B)

- Added: `Sources/BrewStore/Settings/BruDiagnostics.swift`,
  `Sources/BrewStore/Settings/BruDiagnosticsView.swift`,
  `host-tests/BruDiagnosticsHostTest.swift`.
- Edited: `Sources/BrewStore/Views/SourcesView.swift` (red plus ×2,
  save-failure banner), `Sources/BrewStore/Settings/SettingsView.swift`
  (Diagnostics row), `Sources/BrewStore/Sources/BrewPayment.swift`
  (tolerant loads + save logging),
  `Sources/BrewStore/Sources/BrewDownloader.swift` (in-flight guard
  + `.alreadyDownloading`),
  `Sources/BrewStore/Shared/BrewAppIconView.swift` (loader retry),
  `Sources/BrewStore/Signing/BrewJITSupport.swift` (boot filter),
  `Sources/BrewStore/Signing/BrewJITManager.swift` (apply filter +
  comment), `Sources/BrewStore/Views/TweaksView.swift` +
  `Sources/BrewStore/Views/BrewSourceDetailView.swift` (orphan
  cleanup).
- NOT edited (per task): `BrewStores.swift`, `BrewModels.swift`,
  `BrewSourceParser.swift`, `run-host-tests.sh`, `ipedle.toml`,
  `Info.plist`, `~/workspace/your_files`. No version bump, no IPA.

### 7. Honest gaps (device-only — Devon to verify)

- Red plus + bordered empty-state button: layout only, needs his eyes.
- Diagnostics lines need a real 1.0.11 install with real
  `sources.json` / `library.json` to check against: the disk counts
  and the save/load lines are only meaningful on device.
- The save-failure banner only shows when a save actually fails.
- Downloader guard, icon retry, JIT reboot filter, tweak orphan
  cleanup, and payment tolerant loads are host-proven only.

## v1.0.9 — sources/library fixes: add durability, toggle race, load tolerance, reconcile clobber (coordinator, 2026-12-06)

Devon's report (2026-12-06 00:21 CST): (1) Add Source button text not
centered, (2) sources not saving, (3) source toggle not toggling in one
click, (4) import IPA / Get an app requires a restart before the app
shows in the library. All four fixed; every one below has a reproduced
cause, not a guess. Host tests: new `BruStoresV109HostTest` **28/28**
(full suite count at assembly below).

### Reproduced causes

** (4) Library race — CONFIRMED MECHANISM, reproduced in a host test.**
`BruLibraryStore.reconcile` captured `existing = apps` BEFORE its
detached directory scan, merged from that stale snapshot, then did
`apps = merged` + `save()`. An import/Get landing mid-scan was not in
the snapshot, so the publish clobbered the just-appended record and
the save made the drop permanent. The next reconcile re-added the
file as an orphan — exactly why the app "appeared after a restart".
Proof: `BruStoresV109HostTest` runs import + reconcile concurrently
(scan slowed with 150 orphan IPAs) — against the v1.0.8 reconcile it
fails 0/3 ("import survives a concurrent reconcile"), with the fix
it passes 3/3. The merge-level pair is deterministic: old semantics
(no protected set) drop the record, new semantics keep it.
Fix (`BrewStores.swift` `reconcile`, `BrewModels.swift`
`BruLibraryReconcile.merge`): publish from the LIVE list at publish
time; re-stat files the stale scan says are missing; protect records
added since the scan started (`protectedFileNames`, new merge
parameter, default `[]` so old callers keep compiling); serialize
concurrent reconciles (`isReconciling` guard — the in-flight run
publishes from live state). Genuinely deleted files still disappear
(not in the scan, not on disk, not protected) — host-tested.

** (3) Toggle — reproduced cause is the refresh write-back race.**
`refreshSource` copied the record BEFORE the fetch and wrote the
stale copy back after it (`sources[fresh] = updated`), so a toggle
tapped mid-fetch (foreground `refreshStale`, manual refresh, slow
repo) was reverted when the fetch landed — and `save()` persisted
the revert. The setter was already value-driven and correct (v1.0.5);
the write-back was the bug. Reproduced in a host test (2 s slow
loopback fetch, toggle at 0.7 s): old code reverts, new code keeps
the tap through the landing fetch, on disk too.
Fix: carry the live `isEnabled` across the write-back (and across
the new add write-back below). Second suspect, the List-row
first-tap swallow: the Toggle had no `.buttonStyle(.borderless)`,
so the row's tap gesture could eat the first tap — added to the
Sources row Toggle and the detail view's "Enabled" Toggle
(`SourcesView.swift`, `BrewSourceDetailView.swift`). That half is
a known SwiftUI pattern, not host-provable — Devon must confirm
one tap flips it on device (on-device step 2).

** (2) Sources not saving — three reproduced persistence holes.**
(a) Add was not durable until the fetch landed: `addSource` appended
+ saved only AFTER `await fetch`. On a slow/flaky connection that is
tens of seconds; killing the app (or iOS reclaiming it) in that
window lost the source entirely. Reproduced: with a 2 s slow
loopback fetch, the record is now on disk 0.5 s in (before the
fetch completes); v1.0.8 had nothing on disk until the fetch
landed. Fix: append + save the placeholder FIRST (name = URL, no
apps yet — visible immediately), then fill in the parsed fields
by id, carrying the live toggle (user may have tapped it during
the fetch). A re-check by id before the write-back covers a
concurrent duplicate add.
(b) The refresh write-back race above (same fix) — it reverted
`isEnabled`, which reads as "the source didn't save".
(c) All-or-nothing load: `load()` decoded the whole file as one
array, so ONE malformed record threw for the entire file and the
fallback was `sources = []` — every source gone on next launch.
Probed with the real models: a tweak with an invalid URL string,
a wrong-typed `size`, and a source missing `isEnabled` each fail
the whole `sources.json` decode; a library record missing
`selectedTweakIDs` fails `library.json` the same way. (Unknown
`paymentType` and the old `"BruStore"` format string are tolerant
— v1.0.6 / the format enum already handle those.) Fix: all three
stores now decode record-by-record (`BruStorePersistence.loadRecords`
— JSONSerialization split + per-record decode), skip only the bad
records, log the skip to Settings → Logs, and re-save to purge
them. Host-tested for sources + library.
(d) Save failures were silent `try?` everywhere. All three
stores' `save()` now logs failures via `SigningLog` (encode
failure + write failure with the path). Success stays silent —
saves happen on every toggle/refresh. Host tests use a recording
`SigningLog` stub in `BruStoresStubs.swift` (the real one imports
OSLog and never compiles on Linux).

** (1) Add Source button text not centered — believed the device.**
The sheet's Add button was `Text("Add Source").frame(maxWidth:
.infinity)` in a Form section and the empty-state button a
bordered-prominent Label in a full-width VStack — both SHOULD
center, and Devon says the text is not centered, so centering is
now explicit on both (`frame(maxWidth: .infinity, alignment:
.center)` + `.multilineTextAlignment(.center)` on the sheet
button; explicit frame on the empty-state button). Same-pattern
fix applied to the Apps tab empty-state "Import IPA" button.
Layout is not host-testable — verify visually on device
(on-device step 4: screenshot the sheet + the empty state).

### Files changed
- `Sources/BrewStore/BrewModels.swift` — version 1.0.9 build 10;
  `BruLibraryReconcile.merge` gains `protectedFileNames`.
- `Sources/BrewStore/Sources/BrewStores.swift` — add durability,
  refresh write-back carry, per-record tolerant loads (3 stores),
  save-failure logging, reconcile live-publish + guard.
- `Sources/BrewStore/Views/SourcesView.swift` — explicit button
  centering (sheet + empty state), `.buttonStyle(.borderless)` on
  the row Toggle.
- `Sources/BrewStore/Views/BrewSourceDetailView.swift` —
  `.buttonStyle(.borderless)` on the "Enabled" Toggle.
- `Sources/BrewStore/Views/AppsView.swift` — explicit centering on
  the empty-state "Import IPA" button (same pattern).
- `ipedle.toml` (double d), `Info.plist` — 1.0.9 build 10.
- `host-tests/BruStoresV109HostTest.swift` (new, 28 checks),
  `host-tests/BruStoresStubs.swift` (recording `SigningLog` stub),
  `host-tests/make-small-ipa.py` (one small fixture IPA for the
  race test), `host-tests/run-host-tests.sh` (v1.0.9 block).

### Toolchain notes (caught live)
- swiftc 6.4.1 segfaults in IRGen (`@async_Main`) on a `let found
  = await MainActor.run { ... }` binding inside the race test's
  `async let` + do/catch + for loop (top-level). The
  trailing-closure-in-`if` form compiles fine — do NOT "clean up"
  that line; the test file carries the warning comment.
- `ipedle.toml` is double-d (`ipedle.toml`); the single-d spelling
  does not exist. Use glob/repr, never retype it from memory.

### Host tests (v1.0.9, re-run at assembly)
- New `BruStoresV109HostTest`: 28/28 (merge protected 6,
  add durability 5, toggle-during-refresh 6, round-trip 4,
  corrupt-record tolerance 7, import-vs-reconcile race 1 — the
  race check itself runs the import 3 times).
- Full suite: **950 passed, 0 failed** (v1.0.8's 922 + 28 new).
  Breakdown: options 37, FromLibrary 26, downloader 118, APT 29,
  parser 73, payment 118, URL codes 29, signing pure 38, JIT 98,
  Zip 15, IpaInfo 34, reconcile 21, stores 31, V105 72, V109 28,
  file picker 25, V108 options 50, UTType 108.
- No regressions: downloader, JIT, payment, picker, signing-options
  tests all green.

## v1.0.8 — dead signing-option toggles fixed (Worker B, 2026-12-06)

All six toggles from `BruSigningOptions.unappliedOptions` are now
applied or removed (that list is EMPTY in v1.0.8 — kept as the honesty
hook for future stored-only options). Per-toggle outcome:

| Toggle | Outcome | Mechanism (verified from source, not guessed) |
|---|---|---|
| fixFilePicker | FIXED | Bundled `FilePickerFix.dylib` injected by BruTweakHandler when ON |
| blockSandboxEscape | FIXED | Bundled `SandboxEscapeBlock.dylib` injected into main + every .appex when ON |
| replaceSubstrateWithEllekit | FIXED | Bundled `ellekit.deb` (Feather's copy, BSD-3-Clause) swaps/adds ElleKit; sign log names which tweaks were swapped |
| supportLiquidGlass | FIXED | Info.plist half (already worked) + Mach-O SDK→26.0 patch on the main executable, both engines |
| supportIPhoneDuo | FIXED | Mach-O SDK→27.1 patch (raise-only) on the main executable, both engines |
| dynamicProtection | REMOVED | Feather stores it but never applies it (zero uses in SigningHandler/TweakHandler/OptionsManager — grepped); no on-device mechanism exists. Toggle removed from the Edit sheet; old JSON with the key still decodes (key ignored) |

### 1. Bundled helpers (`Sources/BrewStore/Signing/BundledTweaks/`)

Shipped as a bundle resource (`Package.swift`: `resources:
[.copy("Signing/BundledTweaks")]`). Build script:
`scripts/build-bundled-dylibs.sh` (+ `scripts/BundledDylibEntry.m`,
the constructor entry for the picker dylib). Checksums (sha256,
verified identical inside the built .app — see §6):

- `FilePickerFix.dylib` — `0fe5bde3fd17045086858e2ab024ac27bd34ff74c9a55646b17f685516a90e5a`
  (71,600 bytes). Feather/RyukSign's picker fix (GPL-3.0) + BrewStore's
  host-identity half (HostIdentityFix.m), built from the vendored
  `FilePickerFix.m` + `HostIdentityFix.m` + the constructor entry.
  Verified: MH_MAGIC_64 arm64 MH_DYLIB, `__init_offsets` constructor
  present, `_BRWInstallFilePickerFix` / `_BRWInstallHostIdentityFix`
  exported, links Foundation/UIKit/Security.
- `SandboxEscapeBlock.dylib` — `ae379c507b0796a827b2b58156c9a8becca207673838ddb38e735e23cd0b5b4f`
  (68,400 bytes). Feather/RyukSign's guard, built verbatim from the
  Feather clone (GPL-3.0; source NOT copied into this repo — the build
  script reads it from `FEATHER_UPSTREAM`, default
  `~/workspace/feather-plus/ryuksign-upstream`). Verified: MH_MAGIC_64
  arm64 MH_DYLIB, `__DATA,__interpose` present.
- `ellekit.deb` — `588ad56c5de5585ca2d66e385cc8f25b4c1d77d5e8fc52baec6d69cb3fa3343d`
  (114,288 bytes). Copied verbatim from Feather's
  `RyukSign/Resources/ellekit.deb` (control: Package ell.kit, Version
  1.0). Contents: one `CydiaSubstrate.framework` (ElleKit 0.9, bundle
  id `com.saurik.CydiaSubstate` — the typo is upstream's). Licence:
  BSD-3-Clause, copyright (c) 2022 Évelyne Bélanger — full text in
  `BundledTweaks/LICENSE-ELLEKIT`, credited in AboutView. No ElleKit
  source vendored or modified; the .deb is redistributed as-is, which
  the licence permits (binary redistribution with the notice kept).
- `VENDORED-FROM.txt` next to them records provenance + build
  commands + these checksums.

Build toolchain notes (caught live): the Swift toolchain's `clang`
invokes the host `/usr/bin/ld` (ELF) by default, and its `ld.lld`
"does not support linking for platform iOS" — compile with the
ipedle clang (`-c` only) and link with the darwin-tools `ld64.lld`
(`~/.local/share/ipeddle/toolchains/darwin-tools-1.1.0/ld64.lld`,
`-platform_version ios 14.0 18.6`). That linker still prints the
"does not support linking" warning but produces a valid dylib.
`SandboxEscapeBlock` needs `-undefined dynamic_lookup`: it interposes
the private libsystem symbol `container_query_operation_set_part_domain`,
which has no .tbd in the trimmed ipeddle SDK (strict link fails);
on a real Mac with the full Xcode SDK it links normally. At runtime
the symbol resolves from libsystem_containermanager (loaded by any
process using container queries); the other interposes are plain
libSystem. The dylibs ship UNSIGNED (no codesign/ldid on this Linux
host) — the signer re-signs everything it injects when the target app
is signed, and BrewStore's own sideload signing signs the bundle.

### 2. Mach-O SDK patches (`Sources/BrewStore/Signing/BrewMachOPatch.swift`)

A Swift reimplementation of Feather's `LCPatchMachOForSDK26` /
`LCPatchMachOForIPhoneDuo` (MachOUtils.m), written from that file's
behaviour: find the first `LC_BUILD_VERSION` or
`LC_VERSION_MIN_IPHONEOS` load command in each slice (thin + fat)
and rewrite its `sdk` field. SDK26 sets 26.0 (0x1A0000)
unconditionally — it LOWERS a newer SDK too, exactly like Feather's.
Duo sets 27.1 (0x1B0100) only when the current SDK is lower
(raiseOnly); an already-27.1 binary is reported, not rewritten.
Applied in `BruSignEngine.applyOptions` after the plist/files work
and before tweak injection, main executable only, Liquid Glass
first then Duo (Feather's order) — engine-independent, so both
signers sign the patched binary. File writes are in place (same
inode, so the executable bit survives). Host test reads the patched
artefact's SDK bytes back (thin/fat, both load-command kinds,
raise-only, no-SDK, junk input, file-level + permission check).

### 3. Tweak-handler wiring (`BrewTweakHandler.swift`, `BrewBundledTweaks.swift`)

Mirrors Feather's `TweakHandler`: the picker fix joins the normal
injection job; the sandbox guard gets its own job into the main
binary AND every .appex (`targeting: .all`); ElleKit follows
Feather's `_checkEllekit` rules as a pure decision
(`BruBundledTweaks.elleKitDecision`, host-tested): app ships
`CydiaSubstrate.framework` + toggle on → remove it, inject
`ellekit.deb` (swapAndInject); no framework + tweaks being injected
→ add `ellekit.deb` (injectElleKit); toggle on + nothing to serve →
nothing; toggle on + .deb missing → log plainly, inject as-is
(defensive — the .deb IS bundled). The sign log names which injected
tweaks link CydiaSubstrate (`BruBundledTweaks.linksSubstrate` over
`BruMachOReader` load commands, read back from the injected files).
The engine now runs the handler when ONLY a bundled-helper option is
on (previously it only ran with user tweaks — the helpers would never
have fired). A helper that is ON but missing from the bundle is
logged and skipped, never faked.

### 4. dynamicProtection removal

`dynamicProtection` field removed from `BruSigningOptions`
(`BrewModels.swift`: field + `.default` + decoder line), toggle +
footnote removed from `BrewEditAppView`. Old JSON is safe: the
custom decoder ignores unknown keys, so a stored `true` decodes
without throwing and re-encoding drops the key (host-tested).
Required knock-ons updated: `BruSigningOptionsHostTest` §1/§7 and
`BruFromLibraryAppHostTest` (both referenced the field);
`BruJITHostTest`'s v1.0.3-era JSON still carries the key and still
decodes — left untouched, it now also proves old-JSON tolerance.

### 5. Files changed/added (Worker B)

- Added: `Sources/BrewStore/Signing/BrewMachOPatch.swift`,
  `Sources/BrewStore/Signing/BrewBundledTweaks.swift`,
  `Sources/BrewStore/Signing/BundledTweaks/{FilePickerFix.dylib,
  SandboxEscapeBlock.dylib, ellekit.deb, LICENSE-ELLEKIT,
  VENDORED-FROM.txt}`, `scripts/build-bundled-dylibs.sh`,
  `scripts/BundledDylibEntry.m`,
  `host-tests/BruSigningOptionsV108HostTest.swift`.
- Edited: `Signing/BrewTweakHandler.swift`,
  `Signing/BrewSigningEngine.swift`,
  `Signing/BrewSigningOptions.swift`, `BrewModels.swift`
  (dynamicProtection removal), `Signing/Views/BrewEditAppView.swift`
  (toggle removal + footnotes), `Signing/BrewTweakAnalyzer.swift`
  (notes now say ElleKit is bundled but needs the toggle ON),
  `Views/AboutView.swift` (one ElleKit credit row — BSD attribution),
  `Package.swift` (resources: BundledTweaks — required so the files
  ship in the bundle; NOT in the original may-edit list, flagged for
  the coordinator), `host-tests/BruSigningOptionsHostTest.swift` §1/§7
  + `BruFromLibraryAppHostTest.swift` (field references, see §4).
- NOT edited (per task): `Info.plist` (Worker C), `run-host-tests.sh`
  (coordinator wires the new test file in — sources:
  COMMON_SOURCES + `Signing/BrewMachOPatch.swift` +
  `Signing/BrewMachOReader.swift` +
  `Signing/BrewBundledTweaks.swift`), `Views/TweaksView.swift`,
  TodayView/SourcesView/BrewSourceDetailView, payment/JIT/downloader.
- CAUGHT DURING VERIFICATION: SwiftPM puts executable-target
  resources in a `BrewStore_BrewStore.bundle` sub-bundle, NOT at the
  app bundle root — `Bundle.main.url(forResource:)` does NOT find
  them. `BruBundledTweaks.bundledURL` resolves by file path instead
  (resource-bundle layout first, then flat fallbacks); host-tested
  against all three layouts. The first ipeddle build exposed this;
  the fix is in the shipped code, not worked around.

### 6. Verification (host only — NOT verified on a real iPhone)

- New `BruSigningOptionsV108HostTest.swift`: **50 passed, 0 failed**
  (run standalone; NOT yet wired into `run-host-tests.sh` — the
  coordinator wires it in).
- Full suite `./run-host-tests.sh`: **ALL PASSED** (SigningOptions
  37/37, FromLibraryApp 26/26 — was 27, the removed
  dynamicProtection check — SigningPure 38, JIT 98, Downloader 118,
  Payment 118, FilePicker 25, StoresV105 72, rest unchanged).
- `ipedle build` (with `~/.local/bin` on PATH for libtool):
  **OK** — `.build/BrewStore.ipa`, 7.4 MB unsigned,
  `ipedle inspect` OK (22.2 MB uncompressed, 44 libraries, same
  pre-existing warnings as v1.0.7). The built .app contains all five
  `BundledTweaks` files under
  `BrewStore.app/BrewStore_BrewStore.bundle/BundledTweaks/` with
  checksums identical to §1; the bundled `FilePickerFix.dylib` still
  shows `__init_offsets` (constructor) and `SandboxEscapeBlock.dylib`
  still shows `__interpose`; 11 `BruMachOPatch`/`BruBundledTweaks`
  symbols in the app binary.

### 7. Honest gaps (device-only — Devon to verify)

- None of the six fixes has run against a real iPhone from this
  build: the picker fix / sandbox guard injection into a signed app,
  the ElleKit swap (does the swapped app launch and do its tweaks
  hook?), and the Liquid Glass / iPhone Duo SDK patches (does the
  patched app launch and render/behave as expected?) are all
  host-proven only. If a sign with one of these on fails or the app
  misbehaves, send the sign log — it now names what was injected /
  swapped / patched per slice.
- The `container_query_operation_set_part_domain` interpose resolves
  by dynamic lookup at runtime (see §1); if a target app never loads
  libsystem_containermanager, that one interpose is inert — the
  symlink/rename/clonefile guards still apply.
- The bundled dylibs ship unsigned in BrewStore's own bundle; they
  are re-signed when injected into a signed app. If BrewStore's own
  sideload signer refuses an unsigned resource dylib, that is a
  BrewStore-signing issue to report, not a target-app issue.

## v1.0.8 — coordinator: deliverable, audit, UTType, assembly fixes (2026-12-06)

## Deliverable (v1.0.8, coordinator)

`~/workspace/your_files/BrewStore-v1.0.8.ipa` — 7,705,614 bytes,
md5 f9c4821bc0c5ebbb8bb86006fd5dba9d.
Bundle **com.speakthepeak.brewstore**, 1.0.8 build 9, min iOS 17.0,
SDK 18.6, arm64, unsigned. `ipedle inspect` OK (22.2 MB uncompressed,
44 libraries, 1715 symbols, OpenSSL.framework + StikJIT.framework
embedded; same warnings as v1.0.5–v1.0.7: StikJIT wants iOS 17.4+,
1 flat-namespace symbol, CoreFoundation re-export).
`unzip -t` clean, python testzip clean, repackaged Info-ZIP
(`zip -r -X -9`, 26 files, all names+sizes+CRCs byte-identical to the
build output) the same way v1.0.0–v1.0.7 were. v1.0.4–v1.0.7
untouched (md5s re-verified 9fccd76ce6833b77637754784d3abeb5 /
90a5e307c618571c2487bf169f96e876 / 8b6556d853a01b399dc4e4aa4007a02b /
8b7e5a68cb06183d329523c34a660f83). Built Info.plist read back from
the delivered IPA: BrewStore, 1.0.8 build 9,
`UISupportsDocumentBrowser = true`, 4 `UTImportedTypeDeclarations`.
Bundled dylibs/deb in the delivered .app match the §1 checksums.

Version bumped in all three places: `ipedle.toml` (1.0.8 build 9),
`Info.plist` (CFBundleShortVersionString 1.0.8, CFBundleVersion 9),
`BrewModels.swift` (`BrewStore.version`/`build`).

## v1.0.8 — audit (Worker A, read-only; every toggle traced through BOTH engines)

Injection + plist/entitlement prep are shared pre-sign steps in
`BruSignEngine.applyOptions` (`BrewSigningEngine.swift`), so most
toggles are engine-independent. Only the final signing call differs:
`.zsign` tries upstream zsign then falls back to Swift (`:208-256`);
`.builtInSwift` goes straight to Swift (`:191-207`); `.modifyOnly`
skips signing (`:186-189`). Zsign is linked in the real app, so all
`#if canImport(Zsign)` branches are live on device.

| Toggle | Section | Engines | Effect in signed output | Status |
|---|---|---|---|---|
| App name / Version / Bundle ID | Identity | both | CFBundleDisplayName/Name, ShortVersion/Version, Identifier (main + nested) | WORKS |
| App icon (.png) | Identity | both | Two resized PNGs + CFBundleIcons rewritten | WORKS (partial: .car icons left alone, no log line) |
| Engine picker / Modify only / PPQ protection + string | Signing | both | Path taken / unsigned re-pack / bundle-ID transform | WORKS (caveats: "Zsign" = try-then-fallback, not exclusive; empty PPQ string yields trailing `.`, unvalidated; modify-only still requires a cert/profile in the request) |
| **Dynamic protection** | Signing | neither | Nothing | **DEAD → REMOVED** (zero reads in BrewStore or Feather) |
| JIT-ready (get-task-allow) | Signing | both | Entitlements get-task-allow=true | WORKS (device caveat: install acceptance on distribution profiles unproven) |
| Tweaks / Extra injection files / Remove load paths / Remove files / Inject path / Inject folder / Inject into extensions | Injection | both | See injection table below | WORKS (with gaps; remove-load-paths + extensions need Zsign linked — true in app) |
| File sharing / iTunes file sharing / ProMotion / Game Mode / iPad fullscreen | Capabilities | both | UISupportsDocumentBrowser / UIFileSharingEnabled / CADisableMinimumFrameDurationOnPhone / GCSupportsGameMode / UIRequiresFullScreen = true | WORKS (one-way: OFF leaves a pre-existing key untouched — see follow-ups) |
| Remove URL scheme | Capabilities | both | CFBundleURLTypes removed | WORKS |
| **Remove provisioning** | Capabilities | **zsign only** | embedded.mobileprovision excluded | **BROKEN on Swift → FIXED by coordinator (see below)** |
| Keychain isolation | Capabilities | both | keychain-access-groups re-prefixed | PARTIAL (silent no-op if no team ID derivable or no base entitlements) |
| **Fix file picker** | Capabilities | neither | Nothing | **DEAD → FIXED** (bundled dylib) |
| **Block sandbox escape** | Capabilities | neither | Nothing | **DEAD → FIXED** (bundled dylib) |
| Remove app groups | Capabilities | both | application-groups removed from entitlements | WORKS (silent if no base entitlements) |
| Change display-name language files | Capabilities | both | CFBundleDisplayName in top-level .lproj InfoPlist.strings | WORKS |
| Appearance / Minimum iOS | Appearance | both | UIUserInterfaceStyle / MinimumOSVersion | WORKS |
| Entitlements file | Entitlements | both | Base entitlements for both signers | WORKS (silent fallback to profile entitlements if unreadable) |
| Info.plist overrides / removals | Info.plist | both | Arbitrary keys set/removed, applied last | WORKS |
| **Support Liquid Glass** | Experiments | plist: both; Mach-O: neither | Plist UIDesignRequiresCompatibility=false; Mach-O: nothing | **PARTIAL → FIXED** (Mach-O SDK patch added) |
| Disable Liquid Glass | Experiments | both | UIDesignRequiresCompatibility=true | WORKS (both-on: Support silently won — fixed: Disable is now greyed out when Support is on) |
| **Support iPhone Duo** | Experiments | neither | Nothing | **DEAD → FIXED** (Mach-O SDK patch, raise-only) |
| **Replace Substrate with ElleKit** | Experiments | neither | Nothing; Substrate tweaks injected as-is | **DEAD → FIXED** (bundled ellekit.deb) |
| Presets (Save/Apply) | Presets | both | Saved options re-applied, identity stripped | WORKS (no Delete button in the Edit sheet though deletePreset exists; presets also carried the dead toggles) |

Not on the Edit screen but in the model: `identifiers`/`displayNames`
(no UI anywhere; honoured via resolvedBundleID — WORKS if set via
presets/defaults); `tweakInjections` (engine reads it but nothing in
app code ever sets it — dead plumbing, only host tests set it);
`post_installAppAfterSigned`/`post_deleteAppAfterSigned` (Settings
toggles, honoured by the flow view — WORKS).

### Injection audit (per tweak type × engine)

Injection is engine-independent (pre-sign in `applyOptions`) provided
Zsign is linked — true in the shipped app. The v1.0.0 fallback
STILL EXISTS (`BrewTweakHandler.swift:42-46`, `:295-313`, `:325-341`,
`:498-510`, `:161-169`): when `canImport(Zsign)` is false the dylib
is copied in but NO `LC_LOAD_DYLIB` is added, with the log "tweak
copied but load command not added — injection unverified". In the
shipped app this branch should never fire; in host tests it always
does.

| Tweak type | Lands where | Load command | Extensions | Log |
|---|---|---|---|---|
| .dylib | App root or Frameworks/, per Inject folder; name clash → -2/-3 suffix; hardcoded CydiaSubstrate link rewritten to @rpath | Yes, main exe | Yes, same name re-injected per .appex | "Injected <name>" — v1.0.8 coordinator fix: now only logged when injectDyLib actually succeeded (it used to log unconditionally) |
| .deb | Unpacked (ar+gzip/tar); only Library/MobileSubstrate/DynamicLibraries/*.dylib, Library/Frameworks/*.framework, Library/Application Support/*.bundle (+ var/jb/ variants) collected; anything else silently dropped | Yes, for collected dylibs/frameworks | Yes, for collected names | Unpack failure + unsupported-type lines exist |
| .framework | Frameworks/ | Yes, hardcoded @executable_path/Frameworks/<Fw>/<exe> | Yes | Same as .dylib (also fixed by the coordinator change) |
| .bundle | App root | None (correct) | No | NO log line at all — silent success |
| .appex | PlugIns/, bundle ID rewritten to <hostID>.<suffix> | None (correct) | n/a | "Placed app extension …" |
| .zip | Extracted, contents processed as their own types | Per contained type | Per contained type | Empty zip logged |
| unknown | Dropped | None | No | "Unsupported file type …, skipping." |

Silent drops with NO sign-log entry: a tweak that is disabled or not
yet downloaded (filtered in `resolvedTweakPaths` — the Edit sheet
shows an orange warning but the log never names it); `.bundle`
placement (above).

## v1.0.8 — UTType / plist (Worker C)

Full inventory of all 8 `fileImporter` sites (whole `Sources/` tree),
checked against the iOS 18.6 SDK's `UTCoreTypes.h` (authoritative
system-declared list). The system declares: appex
(`com.apple.application-and-system-extension`), framework, bundle,
zip, json, property-list, p12 (`com.rsa.pkcs-12`). It does NOT
declare: **dylib, deb, entitlements, mobiledevicepairing,
mobileprovision, ipa** (macOS declares `com.apple.mach-o-dylib`;
iOS does not). Only TweaksView had the silent-drop pattern
(`UTType(filenameExtension:)` loop with `if let`); every other site
already had a `?? .data` fallback. **BUG confirmed by code + SDK
evidence: `dylib` and `deb` resolved to nil and the `if let`
silently dropped them → .deb/.dylib files greyed out in the Tweaks
picker.**

- `Info.plist`: `UISupportsDocumentBrowser = true`;
  `UTImportedTypeDeclarations` (4 entries, BrewStore-owned
  identifiers, none collides with a system type):
  `com.speakthepeak.brewstore.deb` (Debian Package, public.data +
  public.archive, `deb`, MIME application/x-debian-package +
  application/x-deb), `.dylib` (Dynamic Library, public.data +
  public.executable, `dylib`, MIME application/octet-stream),
  `.entitlements` (Entitlements, public.property-list,
  `entitlements`), `.mobiledevicepairing` (Mobile Device Pairing
  File, public.property-list, `mobiledevicepairing`).
- Deliberate deviation from the queue: `appex` is NOT declared —
  the system owns it, so declaring our own identifier would be
  redundant (the host test pins this). Same rule is why `dylib` IS
  declared.
- Coherence fix: the existing "Debian Package"
  `CFBundleDocumentTypes` entry claimed `public.data` (offering to
  open ANY file as a Debian package); it now references
  `com.speakthepeak.brewstore.deb`.
- `TweaksView.tweakTypes` now iterates
  `BruUTTypeDeclarations.tweakPickerExtensions` with a 3-step
  fallback per extension (system lookup → declared identifier →
  `.data` once), so a requested type can never again be silently
  dropped. `BruUTTypeDeclarations.swift` (Shared, Foundation-only)
  is the single source of truth for both app and test.
- NOT done (deliberate, out of scope): declaring `ipa` and
  `mobileprovision` as imported types — their pickers already fall
  back to `.data`, so nothing breaks; declaring them would only make
  those pickers precise instead of over-broad.

## v1.0.8 — coordinator assembly fixes

1. **Remove provisioning on the Swift signer — FIXED.** The audit
   found it BROKEN on Swift: `FPSwiftSigner` unconditionally wrote
   `embedded.mobileprovision` into main + nested bundles
   (`FPSwiftSigner.swift:173,342`), so default Swift-signed apps
   shipped the profile despite the toggle (default ON). Fix:
   `signAppInPlace(..., removeProvisioning: Bool = false)`; when on,
   the profile is never written and any pre-existing one is removed
   (main + nested via `rewriteNestedBundles(..., embedProfile:)`),
   with a log line. Safe because CodeResources are built AFTER the
   profile step (`FPSwiftSigner.swift:194,208`), so the profile never
   enters the seal. Engine passes
   `removeProvisioning: options.removeProvisioning` at BOTH Swift
   call sites (direct + zsign-fallback). Header comment in
   `BrewSigningOptions.swift` updated (was "zsign removeProvision
   flag" only).
2. **"Injected <name>" log lied — FIXED.** `_handleDylib(at:)`
   returned the name regardless of `injectDyLib`'s result, so the
   caller logged "Injected" even on failure. It now returns nil when
   the load command was not added (both Zsign and no-Zsign branches);
   `_handleDylib(framework:)` now returns Bool and callers collect
   the name only on success. Extension targeting and the ElleKit
   swap-check now only consider genuinely injected dylibs.
3. **Extension failure wording — FIXED.** "tweak copied but load
   command not added — injection unverified (extension X)" now reads
   "load command not added to extension X — injection into that
   extension unverified (nothing was copied into the extension)".
4. **Liquid Glass both-on — FIXED.** The Disable toggle is now greyed
   out when Support is on (like Feather), instead of Support silently
   winning by sequential assignment.
5. Test wiring: `run-host-tests.sh` now runs
   `BruSigningOptionsV108HostTest` (COMMON_SOURCES +
   BrewMachOPatch + BrewMachOReader + BrewBundledTweaks) and
   `BruUTTypeHostTest` (Shared/BruUTTypeDeclarations.swift).

## Host tests (v1.0.8, re-run at assembly after the coordinator fixes)

`./run-host-tests.sh` — **922 passed, 0 failed** (v1.0.7's 765
− 1 FromLibrary check removed with dynamicProtection + new
`BruSigningOptionsV108HostTest` 50 + new `BruUTTypeHostTest` 108).
- `BruSigningOptionsV108HostTest` 50: Mach-O patch ON vs OFF read
  back from synthetic thin/fat binaries (both load-command kinds,
  Duo raise-only, no-SDK, junk, file-level + executable-bit
  preserved), ElleKit decision table + substrate-link detection via
  the real `BruMachOReader`, old-JSON dynamicProtection
  decode/ignore, empty `unappliedOptions`, fixed-toggle round-trip,
  bundle-lookup layouts.
- `BruUTTypeHostTest` 108: mapping invariants (BrewStore-owned
  identifiers, no system collision, unique identifiers/extensions,
  every Tweaks extension covered) + the repo Info.plist parsed from
  disk (UISupportsDocumentBrowser, exact two-way match between
  mapping and UTImportedTypeDeclarations, no appex declaration,
  Debian document-type fix). Negative check: a tampered plist fails
  with exactly the 2 expected failures — the test is not vacuous.
- No regressions: downloader 118, JIT 98, Stores 31, StoresV105 72,
  parser 73, APT 29, options 37, FromLibrary 26 (was 27 — the
  removed dynamicProtection check), SigningPure 38, Zip 15,
  IpaInfo 34, Reconcile 21, URLCode 29, Payment 118, FilePicker 25.

## Honest gaps (v1.0.8 — host-proven only, NOT verified on a real iPhone)

- None of the six fixes has run on hardware: picker-fix /
  sandbox-guard injection into a signed app, the ElleKit swap (does
  the swapped app launch and do tweaks hook?), the Liquid Glass /
  iPhone Duo SDK patches (does the patched app launch/behave?).
  The sign log now names what was injected/swapped/patched per
  slice — if anything misbehaves, that log is the first thing to
  send.
- The coordinator fixes (removeProvisioning on Swift, "Injected"
  log truthfulness, Liquid Glass grey-out) are compile-verified by
  the ipeddle build only — FPSwiftSigner/BrewTweakHandler cannot
  compile on the Linux host (Security/Zsign), so no host test covers
  them. Device verification is the sign log + the signed IPA
  contents (see on-device steps).
- `.deb` selectability in the Tweaks picker still needs confirming
  on a real iPhone — UTType is an Apple-framework API that cannot
  run on the Linux host, so no host test can observe the nil.
- Carried over: keepSignedBackup/showBetaApps are dead settings;
  Assets.car-only icons keep the letter tile; the v1.0.7 picker
  caveats (folder picks left in place; iOS 27 wrinkle unproven).

## Follow-ups (audit findings NOT fixed in v1.0.8)

- One-way plist toggles: OFF should remove the key (File sharing,
  iTunes sharing, ProMotion, Game Mode, iPad fullscreen, Appearance,
  Minimum iOS) — currently OFF leaves a pre-existing key untouched.
  Needs a deliberate behaviour decision; changes default-off signing
  for every app.
- `UISupportedDevices` is stripped from every signed app regardless
  of toggle — deliberate sideloading practice, but undocumented in
  the UI.
- Missing arm64e fixup (`_locateMachosAndFixupArm64eSlice` in
  Feather's SigningHandler) — BrewStore has no equivalent.
- Keychain isolation / Remove app groups / Entitlements file: silent
  fallbacks with no log line when no team ID / no base entitlements /
  unreadable file.
- Presets: no Delete button in the Edit sheet (store method exists).
- Engine picker: "Zsign" means try-then-fallback, not exclusive;
  no exclusive-zsign choice.
- `tweakInjections` model field: engine reads it, nothing in app
  code ever sets it (dead plumbing).
- `.bundle` tweak placement has no log line; disabled/not-downloaded
  tweaks are never named in the sign log.

## On-device test steps (v1.0.8 — give Devon these)

1. Sign one app with EACH fixed toggle on (one at a time where they
   interact), install it, confirm the effect is real: file picker
   works in the signed app; sandbox escape blocked; ElleKit used
   instead of Substrate (check the sign log names the swap + the app
   launches with its tweaks working); Liquid Glass appearance;
   iPhone Duo behaviour.
2. Dynamic protection: confirm the toggle is GONE from the Edit
   Signing Options screen.
3. Remove provisioning: sign with the BUILT-IN SWIFT engine and
   Remove provisioning ON, then open the signed .ipa — `Payload/*.app`
   AND `PlugIns/*.appex` must contain NO `embedded.mobileprovision`;
   the sign log must contain "Removed embedded.mobileprovision".
   Repeat with the Zsign engine as a control.
4. Tweaks: inject a .dylib and confirm the sign log says "Injected
   <name>" AND the tweak works; then sign with a tweak that fails
   injection and confirm the log does NOT say "Injected" for it.
5. Confirm a .deb file is selectable in the Tweaks picker (and a
   .dylib too), plus the injection picker in Edit Signing Options
   and the pairing-file pickers.
6. If any effect can't be observed, send the exact sign-log text +
   which toggle, what was expected, and what happened.

## v1.0.7 — file-picker fix (2026-12-06)

## Deliverable (v1.0.7)

`~/workspace/your_files/BrewStore-v1.0.7.ipa` — 7,567,132 bytes,
md5 8b7e5a68cb06183d329523c34a660f83.
Bundle **com.speakthepeak.brewstore**, 1.0.7 build 8, min iOS 17.0,
SDK 18.6, arm64, unsigned. `ipedle inspect` OK (22.0 MB uncompressed,
44 libraries, 1711 symbols, OpenSSL.framework + StikJIT.framework
embedded; same warnings as v1.0.5/v1.0.6: StikJIT wants iOS 17.4+,
1 flat-namespace symbol, CoreFoundation re-export).
`unzip -t` clean, python testzip clean, repackaged Info-ZIP
(`zip -r -X -9`, 19 files, all CRCs match the build output — entry
order differs only) the same way v1.0.0–v1.0.6 were. v1.0.5/v1.0.6
untouched (md5s re-verified 90a5e307c618571c2487bf169f96e876 /
8b6556d853a01b399dc4e4aa4007a02b).

Version bumped in all three places: `ipedle.toml` (1.0.7 build 8),
`Info.plist` (CFBundleShortVersionString 1.0.7, CFBundleVersion 8),
`BrewModels.swift` (`BrewStore.version`/`build`).

## v1.0.7 — research (read this before v1.0.8)

Devon's request: a fresh sideloaded BrewStore install must have a
working file picker with NO "fix file picker" signing option. Two
independent failure modes were found, both fixed here. A third route
was ruled out.

### F1 — host-identity mismatch (signing-time, the picker opens empty)
When an IPA is re-signed with an explicit (non-wildcard) provisioning
profile while keeping its bundle ID, the app's bundle ID and its signed
`application-identifier` entitlement (`<TEAMID>.<appID>`) disagree.
UIKit fills the document picker's host identity from the bundle ID
(`-[DOCConfiguration setHostIdentifier:]`), which the system checks
against the signed app ID — so `UIDocumentPickerViewController`,
SwiftUI `.fileImporter`/`.fileExporter`, and
`UIDocumentBrowserViewController` open empty or return nothing.
Separately, open-in-place picks hand the app a File Provider bookmark
minted for the bundle ID that `fileproviderd` resolves for the signed
app ID, failing with "you don't have permission".
Established by: VoidyWay/FilePickerFixer README (created 2026-12-01,
AGPL-3.0, port of LiveContainer's `TweakLoader/DocumentPicker.m`,
AGPL-3.0), LiveContainer's own docs, and ScarletNX docs ("without
it, the picker shows the files, but Open gives none back").
Correction to the old premise: current upstream Feather
(cloration/Feather) has NO `fixFilePicker` field — BrewStore's option
came from the fork/older Feather. Scarlet and ESign are closed-source;
no public picker-fix dylib or toggle of theirs was found. Husk's
`libFilePickerFix.dylib` is compiled-only, internals unproven.

### F2 — security-scope lifetime bug in BrewStore's own import code
SwiftUI `.fileImporter` returns security-scoped URLs (Apple's docs:
call `startAccessingSecurityScopedResource()` to access them). The
scope must wrap the actual read on the same execution context. Three
BrewStore paths started the scope on the main actor and read the file
inside a `Task.detached` (AppsView.importResult's staging copy,
`BruLibraryStore.importIPA`'s move/copy, `addLocalTweak`'s copy, and
the open-URL handler that feeds both) — a documented broken pattern
(theswift.dev: "starting access in the picker callback, launching a
task, and immediately stopping access when the callback returns… Put
the lifetime inside the operation that actually uses the file"; mqdir:
"the actual read after startAccessing should be on a queue that you
control, not random Task.detached"). The copy then fails with a
permission error and the import looks like "the file picker doesn't
work". The other pickers were audited and are correct: SourcesView's
JSON import does scope + read + copy inside ONE detached task;
certificates `copyToTemp`, signing-flow `importPairingFile`, edit
`copyPickedFile`, settings `importJITPairingFile` all do scope + copy
synchronously on one thread.

### Ruled out
- (a) Entitlement / Info.plist key in BrewStore's own build: no
  entitlement fixes the host-identity mismatch — the fix is a runtime
  hook. The app already declares UIFileSharingEnabled,
  LSSupportsOpeningDocumentsInPlace and CFBundleDocumentTypes.
- FilePickerFixer (VoidyWay) as a vendored dependency: AGPL-3.0.
  GPLv3 §13 permits combining it with GPL-3.0 BrewStore, but the
  AGPL network-source condition would attach to the combination —
  not taken unilaterally. Its mechanism was used as research only;
  BrewStore's host-identity code was written from the published
  description, not copied. LiveContainer's DocumentPicker.m is also
  AGPL-3.0 (same reason).
- iOS 27 wrinkle (unproven): Oct–Nov 2026 reports of the picker
  failing on iOS 27.0.1 even without a bundle-ID change (Kernarium/
  Andarium #20, Husk #52/#60); maintainer inference only, not a
  proven mechanism change. If Devon still sees a broken picker with
  matching IDs on 27.0.1, that is the next lead.

## v1.0.7 — what changed

### 1. Picker fix bundled into BrewStore's own binary (route b)
New C target `FilePickerFix` in Package.swift (mirrors the CZlib
pattern: `Sources/BrewStore/FilePickerFix/`, `publicHeadersPath:
"include"`, excluded from the Swift target, linked as a dependency).
`BrewStoreApp.init()` calls `BrewFilePickerFixInstall()` before any
picker can appear. Verified in the built binary with llvm-nm:
`_BrewFilePickerFixInstall`, `_BRWInstallFilePickerFix`,
`_BRWInstallHostIdentityFix` all present as global text symbols, plus
the `[BrewFilePickerFix] …` / `[FilePickerFix] …` log strings,
`DOCConfiguration`, the SecTask imports, and the
`BrewScopedFile.stage` Swift symbols.
- `FilePickerFix.m`: Feather/RyukSign's fix, vendored verbatim
  (GPL-3.0, "Created by Ryuk", source
  `~/workspace/feather-plus/ryuksign-upstream/Tweaks/FilePickerFix/FilePickerFix.m`).
  Forces `UIDocumentPickerViewController` into copy mode (Open →
  Import, `asCopy: YES`) and relocates picked files that land outside
  the sandbox into `tmp/FilePickerFix/<uuid>/` before the app sees
  them. Two deliberate changes, both noted in VENDORED-FROM.txt:
  the `__attribute__((constructor))` entry point is now the plain
  exported `BRWInstallFilePickerFix()` (an explicit call — a
  constructor in a statically-linked SwiftPM archive would not
  reliably run, since the linker only pulls archive members that
  resolve a referenced symbol), and the picker initialiser
  replacements (re-)install the host-identity half. The legacy
  `initWithDocumentTypes:inMode:` deprecation warnings are expected
  (the file patches that initialiser on purpose).
- `HostIdentityFix.m`: BrewStore's OWN code (GPL-3.0). Reads
  `application-identifier` via SecTask, strips the team prefix, and
  only when it is non-wildcard and differs from the bundle ID,
  swizzles `DOCConfiguration -setHostIdentifier:` (rewrite bundle ID
  → signed app ID), `-encodeWithCoder:` (the archiver reads the
  `_hostIdentifier` ivar directly, so the ivar is fixed before
  encoding), `+configurationForOpeningDocumentsOfApplicationWithBundleIdentifier:`,
  and `FINode +setCurrentHostAppIdentifier:`. Every lookup is
  defensive (missing class/method on an iOS version is skipped, never
  trapped). Self-gating: matching IDs / missing / wildcard entitlement
  → no-op with a log line. The DocumentManager classes may not be
  loaded at launch, so the install is retried from the picker
  initialisers (deliberately NOT marked installed when
  `DOCConfiguration` is absent). Logs `[BrewFilePickerFix]
  hostIdentifier <bundle ID> -> <app ID>` on device so Devon can
  confirm it ran.
- SDK quirk, caught at build: the ipeddle iOS 18.6 SDK ships
  `Security.h` but NOT `SecTask.h`, so SecTask is forward-declared in
  HostIdentityFix.m (public-API signatures). The symbols exist in
  Security.tbd (verified), so the link succeeds; if they ever
  disappear, the link fails loudly instead of silently skipping the
  fix. ARC is forced on for the target (`.unsafeFlags(["-fobjc-arc"])`
  in cSettings) because the vendored file is ARC code.
- The decision rule is specified + host-tested in Swift as
  `BrewPickerIdentity.correctedHostIdentifier`
  (`Shared/BrewPickerIdentity.swift`); the ObjC implements the same
  rule. The Swift function is the spec — it is dead-stripped from the
  app binary (unused at runtime; the ObjC does the work), which is
  expected.

### 2. Security-scope threading fix (Swift, no injection)
New `Shared/BrewScopedFile.swift`: `stage(_:into:prefix:)` (async)
and `stageSync(_:into:prefix:)` do startAccessing + copy +
stopAccessing inside ONE synchronous operation, so the scope and the
read share a thread. Rewired the three broken paths to stage first
and hand the in-sandbox staged file to the async pipeline:
AppsView.importResult (was: scope on MainActor + copy in
Task.detached), `BruLibraryStore.handleOpenURL` .ipa/.deb/.dylib/.zip
(was: scope in a Task + importIPA/addLocalTweak detached copy),
TweaksView (was: scope on main + addLocalTweak detached copy).
Staged files are removed after the import; `shouldMove` still only
moves files already under Downloads/, so a picked file is never
moved out of the user's Files. No behaviour change for the
already-correct pickers (listed in the research above).

### 3. Per-app `fixFilePicker` option: NOT changed (v1.0.8's job)
The signing option for OTHER apps is still stored-and-logged only.
The research for it is in this section + `FilePickerFix/
VENDORED-FROM.txt`: to make it work, build a compiled
`FilePickerFix.dylib` from `FilePickerFix.m` (clang -target
arm64-apple-ios -dynamiclib, ARC on, -framework Foundation
-framework UIKit, ad-hoc sign; the signer re-signs it with the app)
and ship it as a bundle resource — `BrewTweakHandler` already looks
it up via `Bundle.main.url(forResource: "FilePickerFix",
withExtension: "dylib")`. Do NOT reuse FilePickerFixer/LiveContainer
code for that dylib without a licence check (both AGPL-3.0).

## Host tests (v1.0.7)

`./run-host-tests.sh` — **765 passed, 0 failed** (v1.0.6's 740 + new
`BruFilePickerHostTest` 25: identity rule 12, staging 13).
- `BruFilePickerHostTest.swift` (new): the REAL
  `BrewScopedFile.swift` + `BrewPickerIdentity.swift`
  (Foundation-only) + `LinuxURLScopeStub.swift` (new, minimal URL
  scope shim — the same shim lives inside BruStoresStubs.swift for
  the BrewStores tests; duplicated rather than shared because that
  file drags in the signing-engine stubs + Combine). Staging checks:
  bytes identical for a small file and a 5 MB file, staged file
  inside the given dir, filename keeps the original name, two stages
  give distinct destinations, missing source throws, original
  unmodified, stageSync same contract.
- Assembly fix: `BruStoresHostTest` + `BruStoresV105HostTest` failed
  to compile after the BrewStores.swift edit — they compile the REAL
  BrewStores.swift but not the new Shared file. Added
  `"$ROOT/Shared/BrewScopedFile.swift"` to both blocks in
  run-host-tests.sh. No app change needed (SwiftPM compiles the whole
  target dir); the host runner lists sources explicitly.
- Not host-testable (stated honestly): the ObjC half cannot run on
  the Linux host — verified by the ipeddle build + llvm-nm symbol
  check above. The picker itself can only be truly verified on a
  real iPhone.

## Honest gaps (host-proven only — NOT verified on a real iPhone)

- The picker fix (both halves) and the staging fix have never run
  against a real phone from this build. If any picker still fails,
  Devon should send WHICH picker, what it shows (blank? crash?
  nothing happens? import error text?), and the log — the
  `[BrewFilePickerFix]` log line says whether the host-identity
  half ran, skipped (matching IDs), or deferred.
- Folder/directory picks are left in place by the fix (UIKit refuses
  to copy a folder); a folder picker with a mismatched signature
  still returns nothing — sign with "use profile's bundle ID" or a
  wildcard profile instead (FilePickerFixer README).
- Picked files are copies: edits go to the copy, not the original.
- The iOS 27 wrinkle (research above) is unproven — if the picker
  still fails with matching IDs on 27.0.1, that is the next lead, not
  a signing mistake.
- Carried from v1.0.6: keepSignedBackup/showBetaApps are dead
  settings; Assets.car-only icons keep the letter tile; the per-app
  fixFilePicker option is still a no-op (v1.0.8).

## On-device test steps (give Devon these)

1. Delete BrewStore, sideload a FRESH 1.0.7 install with NO extra
   options/tweaks, and confirm every picker works first try: Import
   IPA in Apps, Browse JSON in Sources, .p12/.mobileprovision in
   Certificates, Import Pairing File in the signing sheet,
   icon/injection/entitlements pickers in Edit.
2. Import a large IPA (150 MB+) and confirm it lands in the library
   (the old scope bug would fail the copy with a permission error).
3. If any picker still fails, send which picker, what it shows, and
   the log — look for the `[BrewFilePickerFix]` line.

## v1.0.6 — paid apps (2026-12-06)

## Deliverable (v1.0.6)

`~/workspace/your_files/BrewStore-v1.0.6.ipa` — 7,559,527 bytes,
md5 8b6556d853a01b399dc4e4aa4007a02b.
Bundle **com.speakthepeak.brewstore**, 1.0.6 build 7, min iOS 17.0,
SDK 18.6, arm64, unsigned. `ipedle inspect` OK (21.9 MB uncompressed,
44 libraries, 1685 symbols, OpenSSL.framework + StikJIT.framework
embedded; same warnings as v1.0.5: StikJIT wants iOS 17.4+,
1 flat-namespace symbol, CoreFoundation re-export).
`unzip -t` clean, python testzip clean, repackaged Info-ZIP
(`zip -r -X -9`, 19 files, all CRCs match the build output — entry
order differs only, as with every Info-ZIP repack) the same way
v1.0.0–v1.0.5 were. v1.0.5 untouched (md5 re-verified
90a5e307c618571c2487bf169f96e876); v1.0.0–v1.0.4 are not present in
`~/workspace/your_files/` (only v1.0.5 was there), so nothing
earlier to re-verify.

Version bumped in all three places: `ipedle.toml` (1.0.6 build 7),
`Info.plist` (CFBundleShortVersionString 1.0.6, CFBundleVersion 7),
`BrewModels.swift` (`BrewStore.version`/`build`).

## v1.0.6 — what changed

### 1. Per-format payment support (from `hidden_files/v1.0.6-format-research.md` — not re-litigated)

| Format | Payment support | Why |
|---|---|---|
| BrewStore native | Full: `price` (number or numeric string), `currency`, `paymentType` (`url` \| `in-app` \| `patreon`), `paymentURL`, `patreonURL`, `paymentVerificationURL` (new fields, this release) | Own format; fields added by v1.0.6 |
| AltStore (+ ESign / MapleSign / KravaSign / Feather — all parsed by the shared `buildApp`) | Patreon ONLY: per-app `patreon` object `{pledge, currency, benefit, tiers}` + source-level `patreonURL` → monthly pledge, rendered with `/mo` | Only price-like field in the real AltStore schema. A bare `patreonURL`/donation link with no `patreon` object is NOT a price — no Pay button |
| Scarlet | None — Get-only | Live `scarlet.json` carries no price/payment key |
| ESign (own flat form) | None of its own — Get-only | `apps_esign.json` entries carry no price field; an AltStore-schema ESign feed inherits the shared `patreon` path only |
| MapleSign, KravaSign | None of their own — Get-only | No own schema; AltStore-format feeds, same `patreon` caveat as ESign |
| Cydia / Sileo APT | None — Get-only, no parser change | Debian control has no `Price` field; paid packages are sold through each repo's own account + payment API, not `Packages`. No depictions are fetched |

Never invent a price: any format above with no payment field stays
Get-only. APT needs no parser change (its `BruApp` construction
gains the new optional params defaulting to nil).

### 2. Model (`BrewModels.swift`, mirrored in `host-tests/BruModelsHostStub.swift`)

`BruApp` gains Optional payment fields, all defaulting to nil in
the existing explicit init: `price: Double?`, `currency: String?`,
`paymentType: BruPaymentType?`, `paymentURL: URL?`,
`patreonURL: URL?`, `paymentVerificationURL: URL?`.
`BruPaymentType` (`url` | `in-app` | `patreon`) uses the same
tolerant `init?(rawValue:)` pattern as the other enums, except an
unknown string returns nil (not `.unknown`).
Computed helpers: `isPaid` (paymentType != nil OR price > 0) and
`priceText` (NumberFormatter currency, en_US_POSIX locale, `/mo`
suffix for Patreon). Locale note: Linux ICU inserts a NBSP between
the currency symbol and the amount ("$ 2.99"), iOS does not —
`priceText` strips NBSP/plain spaces so host and device agree.
Codable safety: the tolerant `init(from:)` lives in an EXTENSION
(the v1.0.4 `BruSigningOptions` lesson — declaring it in the struct
body suppresses the memberwise init). Every field decodes with
`decodeIfPresent` + defaults, and `paymentType` decodes with
`try?`, so old `sources.json` (no payment keys) loads and an
unknown `paymentType` string degrades to nil instead of failing
the whole sources load. Host test proves both + round-trip.

### 3. Pure payment logic (`Sources/BrewStore/Sources/BrewPayment.swift`, Foundation-only)

- `BruPaymentVerification`: `processorConfirmed` /
  `developerConfirmed` / `userConfirmed`. UI copy NEVER renders
  "verified" for the latter two ("Confirmed by the developer's
  page" / "Unlocked on your confirmation — BrewStore couldn't
  verify this payment."). Only the processor route may say
  confirmed by the processor.
- `BruPurchase` (Codable, Equatable): bundleID, appName, amount,
  currency, paymentType, receiptReference (processor reference
  ONLY — never card data), verification, date, sourceID. The
  persisted JSON carries exactly `BruPurchase.persistedKeys` —
  host test asserts the key set and greps the written file.
- `BruPaymentSession`: ephemeral, in-memory only, holds at most a
  receipt reference string; `discard()` zeroes it. Contains NO
  card fields at all.
- `BruPurchaseStore` (plain class, NO Combine): `init(directory:)`
  (app passes `BruPaths.rootURL`; tests inject a temp dir),
  `purchases.json` (atomic write, tolerant load: bad JSON →
  empty), `isPurchased`, `purchase(for:)`, `record` (upsert by
  bundleID), `remove` (explicit user delete only). Pure static
  `upsert` for host tests.
- `payButtonLabel(for:isPurchased:)` — free → nil (Get);
  purchased → nil (Get for re-download); price set → formatted
  amount (`/mo` for Patreon); paid but no price → "Pay".
- `priceValue(from:keys:)` — NSNumber or numeric string.
- `bruPaymentVerificationConfirmed(data:statusCode:)` — 2xx +
  JSON `paid` / `verified` / `success` true.
- `bruParsePaymentResult(url:)` — parses
  `brewstore://payment-result?status=…&session_id=…`.

### 4. Parser (`BrewSourceParser.swift`)

`buildApp` reads the native payment fields (via the existing
`urlField`/`stringField` helpers, relative URLs resolved against
the source) and the AltStore `patreon` object: numeric `pledge`
→ price, currency = patreon currency ?? app currency ?? "USD",
paymentType = `.patreon`; an object with no pledge still sets
`.patreon` (button "Pay", no amount). `parseAltStoreFamily`
reads root `patreonURL` and passes it into `buildApp` as a
fallback (new optional parameter, default nil — other call sites
untouched) when the app has a `patreon` object but no own
patreonURL. Native apps go through the same `buildApp`, so no
separate path. `benefit`/`tiers` are membership conditions, not
prices, and are not stored. No tier-checkout URL is built —
the source's `patreonURL` is the link, per the AltStore spec.

### 5. Purchase store wiring (`BrewStores.swift`)

`BrewStoreState` owns `let purchases = BruPurchaseStore(directory:
BruPaths.rootURL)` and `recordPurchase(_:)` records + calls
`objectWillChange.send()` so rows re-render. DEVIATION (queue
file's decision point, decided): the purchase record lives in
its own `purchases.json`, NOT inside the `BruLibraryApp` record
— deleting a library app must NOT delete the purchase record.
No delete-purchase UI in v1.0.6; the record survives app
deletion.

### 6. Payment UI (`Views/BruPaymentSheet.swift`)

- `BruPaymentSheet(app:onPaid:onCancel:)` — app name/icon, price
  text, route explanation, and the honesty copy on every route:
  "BrewStore can't see whether a payment happened. The download
  link is public in the source — paying is on trust, and BrewStore
  never claims a payment is verified unless the payment processor
  itself confirmed it."
- External-URL route (`.url` and `.patreon`): "Continue to
  payment" opens `paymentURL`/`patreonURL` with
  `UIApplication.shared.open` (precedent: AppsView:411,
  SettingsView:324). On return: "Did you complete the payment?"
  with [I paid — download] / [Not yet]. If
  `paymentVerificationURL` is present, "Check with the developer"
  is offered first: `BruDownloader.shared.fetchData` + the pure
  2xx/`paid:true` decision; success records
  `.developerConfirmed` ("The developer's page confirmed this
  purchase"); anything else shows "The developer's page didn't
  confirm a payment yet" and falls back to user confirmation.
  "I paid" without that check records `.userConfirmed` and the
  download proceeds. Cancel leaves the app unpaid, Pay intact.
- In-app route (`.in-app`): `BruCheckoutWebView`
  (UIViewRepresentable + WKNavigationDelegate) loads `paymentURL`
  (a Stripe Payment Link / Checkout URL). Navigation to
  `brewstore://payment-result?status=success&session_id=…` →
  receiptReference = session_id, `.processorConfirmed`, record
  + dismiss + `onPaid`. `status=cancelled` → dismiss as
  cancelled, no record. Closing the sheet without success →
  cancelled, no record. An "I've finished paying" button covers
  checkouts that don't redirect to the brewstore scheme — it
  falls through to the same user-confirmation flow as the
  external route (and says so). On dismiss (success OR cancel)
  the web view's data is wiped
  (`WKWebsiteDataStore.default().removeData(ofTypes: all,
  modifiedSince: .distantPast)`) + `session.discard()`.
- Patreon copy: price renders with `/mo`, sheet says it is a
  monthly pledge and BrewStore cannot verify membership.
- One shared button, `BruGetPayButton` (in BruPaymentSheet.swift):
  all three Get-button sites — TodayView row, `BruAppDetailView`
  sheet, BrewSourceDetailView row — render it. Pay-when-paid-and-
  unpurchased (label from `payButtonLabel`), Get when free or
  purchased, "Signed"/"Sign" states unchanged, download progress
  unchanged. Tapping Pay presents the payment sheet; on `onPaid`
  the site runs its EXISTING download() (same BruDownloader →
  importIPA path, no new download path). Purchased apps
  re-download without paying again.

### 7. External-URL verification design

BrewStore cannot independently verify an external-URL payment:
no developer server, no webhook, no shared secret. Design is
user confirmation on trust, with an optional source-provided
confirmation hook (`paymentVerificationURL`). The hook's answer
is recorded as `developerConfirmed`, never "verified", because
the endpoint is the developer's own server asserting its own
sale and BrewStore has no way to authenticate that assertion
(no shared secret, no signature check). Absence of the hook
never blocks the flow. No unlock-token scheme is built (a token
proves nothing without a server to validate it; out of scope).

### 8. In-app redirect design

Processor-hosted checkout in a WKWebView — no payment SDK, no
custom card form, no card data in app code, ever. Success /
cancel detection is by URL observation only, in
`decidePolicyForNavigationAction`: a `brewstore://payment-result`
navigation is intercepted and cancelled (never loads).
Caveat, from Stripe's own docs: don't rely on the redirect to
the success URL alone — a user could open the success URL
directly, or close the tab before the redirect. Stakes are low
because the IPA URL is public anyway, so the redirect is an
acceptable signal here; a server-side webhook check would be
the bulletproof version and BrewStore has no server.
`Package.swift` gains `.linkedFramework("WebKit")` for the
WKWebView. WKWebView link result: LINKED AND VERIFIED —
`import WebKit` compiled under ipeddle with no vendored SDK, no
fallback needed. The delivered binary links
`/System/Library/Frameworks/WebKit.framework/WebKit` and
`ipedle inspect` reports 44 linked libraries (43 in v1.0.5 —
the +1 is WebKit); `BruCheckoutWebView` / `WKWebView` symbols
are present (15 `WKWebView` string hits). On-device checkout
rendering + redirect interception is still unverified (see §11).
Short literals ("payment-result", "purchases.json",
"creditcard") read 0 in `strings` — the known -O effect where
short strings are materialised as immediates, documented in
the v1.0.2 notes for "BruStoreOpenIPA"; the code paths are
compiled in (BruPaymentSheet / BruPurchaseStore symbols
present) and the logic is host-proven.

### 9. Security handling

- NEVER stored/logged/written: card numbers (PAN), expiry, CVV,
  full payment-method details — not in UserDefaults, files,
  Keychain, logs, BUILD-NOTES, or the repo. No custom card-number
  entry form exists.
- Processor-hosted checkout only (WKWebView) or external URL.
- What IS stored: `purchases.json` — bundleID, appName, amount,
  currency, paymentType, receiptReference (single-use processor
  reference, e.g. Stripe Checkout session id), verification,
  date, sourceID. Nothing else.
- What is wiped: the ephemeral `BruPaymentSession` (receipt
  reference only) via `discard()` on finish AND cancel, plus
  the WKWebView's stored data on sheet dismiss (success or
  cancel). No payment-method data is written to UserDefaults,
  files, or Keychain.
- What never exists: any card field, any Patreon OAuth token or
  client ID/secret (Patreon is URL-route only — OAuth needs a
  client secret that must never ship in a repo or binary).
- Test ONLY with sandbox/test-mode processor URLs.

### 10. Host tests

New `host-tests/BruPaymentHostTest.swift` (Foundation-only,
`run_main_test` block in `run-host-tests.sh`, compiled with
`BruModelsHostStub.swift` + `BrewPayment.swift` +
`BrewSourceParser.swift` + `BrewAPTParser.swift`): 118/118
in the new file; full suite 740/740 (was 622 in v1.0.5 — +118,
all new). Per-file: SigningOptions 37, FromLibraryApp 27,
Downloader 118, APT 29, SourceParser 73, Payment 118, URLCode
29, SigningPure 38, JIT 98, ZipArchive 15, IpaInfo 34,
LibraryReconcile 21, Stores 31, StoresV105 72. No regressions.
Covers: native priced apps (all three routes +
URLs), paid-no-price, free, AltStore `patreon` (pledge + currency
→ `/mo`; no pledge → Pay; bare source patreonURL → no Pay),
Scarlet / ESign-flat / APT → no payment fields, unknown
paymentType → nil (no crash), price as string and as number,
button-label logic (price / "Pay" / nil / purchased → nil),
state transitions (record → purchased; upsert no duplicate;
cancel/no-record → false; persists across reload; survives
without any library involvement; explicit remove; bad JSON →
empty), wipe verification (session discard after finish AND
cancel; persisted JSON contains no PAN-like digit run, no
expiry/CVV strings, no card words, and exactly the allowed
keys), verification-endpoint decisions, payment-result redirect
parsing, verification-copy honesty, and the BruApp Codable
regression (old JSON without payment keys decodes; unknown
paymentType string decodes to nil; round-trip; memberwise init
still exists).

### 11. Honest gaps (host-proven only — NOT verified on a real iPhone)

- Pay flow never run against a real phone: external-URL return
  flow, in-app WKWebView checkout, verification-URL fetch, and
  the Pay → Get transition after purchase are all host-proven
  only.
- WKWebView under ipeddle: links and builds (see §8), but the
  checkout page rendering + redirect interception on a real
  iPhone is unverified.
- No purchases list UI in v1.0.6: the record exists in
  `purchases.json` and drives the Get/Pay button, but there is
  no screen showing past purchases and no delete-purchase UI.
- `paymentVerificationURL` is only as honest as the developer's
  endpoint — it is their server asserting its own sale.
- Forcing nothing: the Pay gate is voluntary, not DRM (see
  SOURCE-FORMAT.md).

### 12. On-device test steps (give Devon these)

1. Add a test source with a priced app — the button shows the
   amount (e.g. `$2.99`); a paid app with no price shows `Pay`;
   a free app still shows `Get`.
2. Tap Pay via the external-URL route (test/sandbox processor
   URL) and confirm what happens after returning: "Did you
   complete the payment?" appears, and no false "verified"
   state appears anywhere.
3. Tap Pay via the in-app route with a sandbox/test processor
   and confirm success unlocks the download.
4. Cancel a payment and confirm the Pay button is back and
   nothing payment-related was saved.
5. Re-download a paid app without paying again (button shows
   Get, no Pay sheet).
6. Confirm a Patreon app shows the price with `/mo` and the
   sheet says it is a monthly pledge BrewStore cannot verify.


## v1.0.5 — delivered (2026-12-06, the rename release)

## Deliverable (v1.0.5)

`~/workspace/your_files/BrewStore-v1.0.5.ipa` — 7,499,950 bytes,
md5 90a5e307c618571c2487bf169f96e876.
Bundle **com.speakthepeak.brewstore**, 1.0.5 build 6, min iOS 17.0,
SDK 18.6, arm64, unsigned. `ipedle inspect` OK (21.7 MB uncompressed,
43 libraries, 1642 symbols, OpenSSL.framework + StikJIT.framework
embedded; same warnings as v1.0.4: StikJIT wants iOS 17.4+,
1 flat-namespace symbol, CoreFoundation re-export).
`unzip -t` clean, python testzip clean, repackaged Info-ZIP
(`zip -r -X -9`, 19 files, all CRCs match the build output — entry
order differs only, as with every Info-ZIP repack) the same way
v1.0.0–v1.0.4 were. v1.0.0–v1.0.4 untouched (md5s re-verified).
**Existing installs must delete + reinstall**: the bundle ID changed,
so the old BruStore install does NOT update to this — library and
certificates start over.

Version bumped in all three places: `ipedle.toml` (1.0.5 build 6),
`Info.plist` (CFBundleShortVersionString 1.0.5, CFBundleVersion 6),
`BrewModels.swift` (`BrewStore.version`/`build`).

## v1.0.5 — what changed

### 1. One-click source toggle (root cause + fix)
`SourcesView` Toggle setter ignored the new value and called
flip-only `toggleSource`; SwiftUI can fire the setter twice around
one tap, flipping it back, so the toggle looked dead. Fixed with
value-driven `BruSourceStore.setEnabled(id:isEnabled:)` (idempotent
set, only when the value differs). Toggle audit of the whole app:
TweaksView rows (already value-driven via `setEnabled`), SettingsView
(direct `$state.settings.…` bindings), BrewEditAppView (~20 toggles,
direct `$options.…` bindings) — no other flip-only pattern exists.

### 2. Today updates immediately
`TodayView.enabledApps` reads `store.allApps`, which already filters
`isEnabled`, straight from the `@Published` store — no cache, throttle
or debounce anywhere in the path (grepped). A toggle tap drops/adds
that source's apps in the same tap. No code change needed here beyond
the lazy render below.

### 3. Source detail view (new file `Views/BrewSourceDetailView.swift`)
Tapping a source row opens its own page: apps + tweaks with working
Get (exact TodayView/TweaksView download patterns — no new download
path), search within the source, Refresh, enable/disable toggle via
`setEnabled`, Delete with confirmation. The row's Toggle sits
**outside** the `NavigationLink`, so toggle taps and navigation taps
cannot fight. Detail resolves live via `store.source(id:)`.

### 4. Polish (scoped to these flows)
Guided empty states (zero sources → "add a source"), in-sheet add
results, HTTP row labels (see §8). No new features. One deliberate
follow-up NOT built: `ContentView`'s `TabView` has no `selection`
binding, so the Today empty state cannot offer a tappable "Go to
Sources" button — text-only guidance for now.

### 5. CyPwn removed
`ensureBuiltInSource` + call deleted. `load()` migrates stored data:
any source with URL `https://ipa.cypwn.xyz/cypwn.json` or identifier
`xyz.cypwn.ipa` is dropped on launch (others kept, file rewritten).
Strings removed from SourcesView/AboutView/TodayView/SOURCE-FORMAT.md
and from host-test fixtures (neutral `https://example.com/repo.json`
instead). Fresh installs open with ZERO sources. Final `cypwn` grep:
remaining hits are ONLY the migration code + migration test (the
literals are functionally required to recognise the rows to drop),
test comments, and the two historical lines in this file (the v1.0.2
"large CyPwn JSON parse on main" note and the v1.0.1 signer-count
line) — all clearly history. No CyPwn anywhere user-visible.

### 6. Rename BruStore → BrewStore (incl. bundle ID)
Display name, all UI copy, About/Settings/signing sheet, pairing host
name, source-format display name, docs. Bundle ID
`com.speakthepeak.brewstore` (`ipedle.toml` + Info.plist +
`BrewModels`). URL scheme `brewstore://`, with `brustore://` kept as
an alias (Info.plist legacy URL type + `BruURLCode.isDeepLinkScheme`).
`BruPaths.migrateLegacyRootIfNeeded()` moves Documents/BruStore/ →
Documents/BrewStore/ on first launch (belt-and-braces — with the
bundle-ID change the old container is normally unreachable anyway).
All 35 `Bru*.swift` source files renamed to `Brew*.swift`; the
`Sources/BrewStore/` directory name stays (SPM target path unchanged).
Intentionally kept: the `bruStoreVersion` JSON key (source-format wire
marker — must not change) and the `bruStore` enum case names.

### 7a. Today crash with lots of apps (root cause + fix)
`TodayView` rendered the whole catalogue eagerly in
`ScrollView`+`VStack` — thousands of rows + icon fetches at once →
jetsam. Fixed with `LazyVStack` (outer container + app list) and the
existing `BruIconCache` (NSCache + disk under `BruPaths.iconsURL`,
per-URL dedup) already coalesces icon fetches — verified, no change
needed there. One observation, not a fix: two rows mounting at the
exact same moment with the same icon URL could each start one fetch
(no in-flight-request dedup); the disk cache dedups every later load.
TweaksView was already a `List` (no unbounded render) — no change.
Host smoke: 5,000-app catalogue parses and filters in < 5 s.

### 7b. Crash pasting 2+ repo URLs into add-source (cause found)
**Cause (as far as it can be proven on host): the store path CANNOT
crash on multi-URL input.** `addSource(urlString:)` trims, then
guards on `URL(string:)` + http/https scheme — a pasted
`"url1\nurl2"` fails the guard and returns early, silently doing
nothing. No force-unwrap, no split, no index in the add path or the
parsers. The crash Devon sees therefore lives in the SwiftUI sheet
layer (single-line `TextField` receiving a multi-line paste, plus the
`.constant()` alert binding), which cannot be reproduced on a Linux
host — no crash log was available and no host repro is claimed.
**Fix regardless:** the sheet now splits pasted text with
`BruURLCode.splitSourceInput` (whitespace/newlines/commas), adds EACH
valid URL via batch `addSources(urlStrings:)` → `(added, failed)`,
and reports the result in-sheet (invalid entries named plainly)
instead of dismissing mid-task. An `.onChange` strips `\n`/`\r` from
the field the moment they arrive, so multi-line content can never sit
in the single-line field again. Host tests cover the split (8 cases)
and the batch add (14 checks).

### 8. HTTP sources + warning
`Info.plist` now sets `NSAppTransportSecurity →
NSAllowsArbitraryLoads = true` (BrewStore is sideloaded, no App Store
review), so `http://` sources load — verified by a host test fetching
a BrewStore-format source JSON from a loopback HTTP server and parsing
it. Warning: entering an `http://` URL in add-source shows an alert
BEFORE adding — "This source uses unencrypted HTTP. Anyone on the same
network can see what you download from it." — with Proceed/Cancel.
HTTP source rows carry a visible "HTTP — not encrypted" label
(`BruSource.isHTTP`), and the note is in About + the add-source
footer + SOURCE-FORMAT.md. HTTPS sources get no warning.

### Build incident (2026-12-06 ~04:47–04:56 UTC) — NOT a filesystem fault
After the content rename, a series of `stat`/`cat`/`muse.read`
failures on paths like `Sources/BrewStore/BrewModels.swift` looked
like an overlayfs directory-rename fault (flip-flopping lookups,
`find`+`diff -r` reading everything fine). Root cause was the
coordinator's own repeated typo: the files were still named
`BruModels.swift` / `BruStores.swift` (the rename script changed file
CONTENTS only, not filenames), and the failing commands typed
`BrewModels` / `BrewStores`. Proof: `touch BrewModels.swift`
created a 0-byte file (deleted since). Lesson: verify every path with
`ls` before use; never conclude the filesystem is broken from a path
typed from memory. No data was ever lost — the recovery tarball
(`/tmp/brewstore-recovery.tgz`, deleted after delivery) was never
needed. The fix applied: all `Bru*.swift` files renamed to `Brew*.swift`
so names now match contents.

### Host tests
Full suite **622 passed, 0 failed** (was 550 in v1.0.4; +72 new in
`BruStoresV105HostTest.swift`: split 8, isHTTP 4, setEnabled/Today/
detail 18, CyPwn migration 5, HTTP loopback 10, batch add 14,
5,000-app smoke 8, legacy-root migration 5). v1.0.3 downloader (118)
and v1.0.4 JIT (98) unregressed. Two pre-existing rename breakages
were repaired to make the suite runnable at all: `run-host-tests.sh`
still referenced renamed-away `Bru*.swift` filenames, and the
ZipArchive deflate fixture was stale (plain text renamed BruStore →
BrewStore without regenerating the base64 payload/CRC — now 148 bytes,
CRC 0x80f523ba). Build note: two new `onChange` deprecation warnings
from the first v1.0.5 build were fixed by switching to the 2-param
`onChange(of:) { _, _ in }` form; remaining build warnings are the
pre-existing unnecessary-try/await ones + the StikJIT version note.

### Honest gaps
Host-proven only, NOT verified on a real iPhone. JIT flow, Delta/Folium
support and the v1.0.4 caveats carry over unchanged. `keepSignedBackup`
/ `showBetaApps` remain dead settings (never read anywhere — pre-existing).

## v1.0.4 — delivered

## Deliverable (v1.0.4)

`~/workspace/your_files/BruStore-v1.0.4.ipa` — 7,413,990 bytes,
md5 9fccd76ce6833b77637754784d3abeb5.
Bundle com.speakthepeak.brustore, 1.0.4 build 5, min iOS 17.0,
SDK 18.6, arm64, unsigned. `ipedle inspect` OK (21.3 MB uncompressed,
43 libraries, 1626 symbols, OpenSSL.framework + StikJIT.framework
embedded; warnings: StikJIT.framework requires a newer iOS than the
app min — expected, it is weak-linked and runtime-gated to 17.4+;
1 flat-namespace symbol — the known `_swiftImmortalRefCount`
dynamic-lookup; CoreFoundation re-export warning as before).
`unzip -t` clean, python testzip clean, repackaged Info-ZIP
(`zip -r -X -9`, 19 files, all CRCs match the build output) the same
way v1.0.0–v1.0.3 were. v1.0.0 (md5 133782c2c321c14faa9abf7a3d03cf1e),
v1.0.1 (md5 407eecd62596e260ad802aae5d9ed07f), v1.0.2
(md5 e1d7f6fc95e29b9133ba86b67d485bad) and v1.0.3
(md5 c5f443915e74aac0b7564d830d29eea6) untouched.

Version bumped in all three places: `ipedle.toml` (1.0.4 build 5),
`Info.plist` (CFBundleShortVersionString 1.0.4, CFBundleVersion 5),
`BruModels.swift` (`BruStore.version`/`build` — About reads it).

## v1.0.4 — JIT enabling via StikJIT + pairing-file export

### StikJIT provenance + licence

- StikJIT **2.0.1** (2026-11-01), fetched from
  `https://github.com/StikDebug/StikJIT/releases/download/2.0.1/StikJIT.xcframework.zip`
  — 3,027,390 bytes,
  sha256 `c376687326a785f5ed1da8caca08adc709b56919019dd751bca059b92b175d95`.
  Vendored at `Dependencies/StikJIT/` (ios-arm64 slice only,
  tvos-arm64 removed, Info.plist rewritten to list just that slice),
  with `Package.swift` (binaryTarget, iOS 17.0 floor so SwiftPM
  accepts it), verbatim MPL-2.0 `LICENSE`, `VENDORED-FROM.txt`.
- The framework is **dynamic** (3,181,296-byte binary, Xcode 27.1,
  min iOS 17.4), bundles universal.js + legacy.js, and statically
  embeds the idevice FFI (stripped — `strings` shows
  `idevice/src/...` Rust paths) so it does not clash with BruStore's
  own IDeviceKit `libidevice_ffi.a`.
- **Licence handling (Devon's decision, 2026-12-05): use StikJIT,
  keep BruStore GPL-3.0.** StikJIT is MPL-2.0 (file-level copyleft
  only — no relicense). StikDebug itself is AGPL-3.0 and **no
  StikDebug code was copied** — only its public behaviour (script
  mapping, DDI catalog shape) was read from its source. AboutView
  credits both (StikJIT MPL-2.0, StikDebug AGPL-3.0, no code
  copied) and states BruStore stays GPL-3.0.
- Link/embed verified in the shipped binary: `LC_LOAD_WEAK_DYLIB`
  `@rpath/StikJIT.framework/StikJIT` (weak-linked via
  `-Xlinker -weak_framework -Xlinker StikJIT` in Package.swift, so
  dyld does not refuse the app on iOS 17.0–17.3), rpath includes
  `@executable_path/Frameworks`, framework embedded in
  `.app/Frameworks/` with both scripts, 71 `StikJIT` string refs in
  the app binary including `$s7StikJITAAO12isTXMPresentSbSgvgZ`
  (`isTXMPresent`) and `$s7StikJIT8DDIPathsVMa` (`DDIPaths`).

### Mechanism (see the plan at `~/workspace/goals/brustore-ios-alternative-app-store/hidden_files/stikdebug-jit-plan.md`)

- **No helper app extension.** INTEGRATION.md's Built-in StikJIT
  section assumes the target IS the host app (self-debug deadlocks).
  BruStore's target is a DIFFERENT app, like StikDebug itself, so
  BruStore calls StikJIT directly from its own process. ipeddle
  cannot build app extensions and none is needed.
- **One serial queue.** StikJIT's APIs are synchronous/blocking, so
  `BruJITManager` (`Sources/BruStore/Signing/BruJITManager.swift`)
  runs ALL live work (StikJIT + FFI tunnels) on one dedicated serial
  queue; the UI awaits it and progress reaches the main thread via
  `DispatchQueue.main.async`. Never Task/concurrent, never MainActor.
- **Flow (Enable JIT):** preflight (iOS ≥17.4 → signed-by-BruStore
  → pairing file) → `prepareDevice` (reachability + DDI
  download/mount) → installation_proxy check (installed +
  get-task-allow, read from the DEVICE, not the signed file) →
  `process_control` launch suspended → `StikJIT.enableJIT`
  (own tunnel + attach + script + detach, which resumes the app).
  Success marks the bundle ID enabled in UserDefaults
  (`BruJITEnabledApps`); the mark is cleared by
  `BruLibraryStore.removeApp`.
- **Own RSD tunnel.** `HeartbeatManager.connectRSD` does the same
  job but is `internal` to IDeviceSwift and unreachable from
  BruStore, so the manager builds its own from the public FFI
  (`rp_pairing_file_read` + `tunnel_create_rppairing` to 10.7.0.1,
  Bonjour-discovered `_remotepairing._tcp` ports then 49152, 3
  attempts with backoff — same shape as the heartbeat's). Port
  discovery is `BruRSDPortBrowser` (NetServiceBrowser, ~2 s,
  cached per launch) because IDeviceSwift's `RSDPortDiscovery` is
  also internal. The handle type names (`AdapterHandle`, …) are
  Swift typealiases for `OpaquePointer` that live INSIDE
  IDeviceSwift — the C header's opaque structs do not import as
  Swift types — so the manager uses `OpaquePointer` directly.
- **JIT-ready signing option.** `BruSigningOptions.jitReady`
  (per-app toggle in BruEditAppView + Settings default) forces
  `get-task-allow = true` in the empty-profile fallback dicts
  (`FPSwiftSigner.rewrittenEntitlements`,
  `FPProvisioning.entitlementsPlistData`) and in
  `BruSigningEngine.buildEntitlements` (which always produces a
  dict, never nil, when jitReady is on). The zsign path is covered
  by the written entitlements.plist. Honest limit (also in the UI
  copy): if the profile is a distribution profile without
  get-task-allow, forcing the entitlement may make iOS refuse the
  install — unproven on device.
- **Script selection** (`BruJITSupport.bruJITScript`): TXM present
  → legacy.js for DolphiniOS, UTM, Flycast, ARMSX2 (+ Nightly),
  universal.js for everything else; TXM absent/unknown → no script
  (attach-only / refuse). Legacy bundle IDs verified 2026-12-05
  against the StikDebug source clone (names) + each app's own
  bundle ID: `me.oatmealdome.dolphinios` (lowercase per the 2.2.1
  notes — the 2.0.0 capital-D ID was superseded),
  `com.utmapp.UTM` (UTM's own AltStore repo JSON),
  `com.flyinghead.Flycast` (upstream CMakeLists.txt
  PRODUCT_BUNDLE_IDENTIFIER), `com.armsx2.ios` /
  `com.armsx2.ios.nightly` (two independent app-store mirrors).
  Delta/Folium are NOT on StikDebug's supported list — the UI never
  claims they work.
- **DDI catalog** mirrors StikJIT: personalized (3 files) below
  iOS 26.4, cryptex (5 files) at/above, from the doronz88 GitHub
  mirror; cache in `Library/StikJIT` (not Caches — a re-download is
  hundreds of MB); Reset in Settings.
- **Pairing-file export:** `BruInstaller.exportPairingFileURL()`
  copies Documents/pairingFile.plist to a temp file named
  `<DeviceName>.mobiledevicepairing` (sanitised per
  `bruPairingExportFileName`), chmod 0600, shared via
  `UIActivityViewController` (`BruActivityView`) behind a
  trust-credential confirmation alert. The live file is never
  moved. Import already existed; the fileImporter now also accepts
  `.mobiledevicepairing`. Pairing-file writes are chmod 0600.
- **Plist additions (both verified needed):**
  `_remotepairing._tcp` in NSBonjourServices (the tunnel's Bonjour
  discovery) and `stikdebug` in LSApplicationQueriesSchemes (the
  "Try in StikDebug" fallback + Settings "Open in StikDebug").
- **UX:** Apps tab long-press / context menu on a signed row →
  Enable JIT (progress sheet with live stage label, success/failure
  alerts with the exact plan messages; `.deviceRefused` offers
  "Try in StikDebug" via `stikdebug://enable-jit?bundle-id=…&pid=…&script-name=…`,
  falling back to a not-installed alert). Settings → JIT section:
  pairing-file status + Import/Export, LocalDevVPN status + App
  Store link, DDI status + Reset, TXM status, iOS version, Prepare
  JIT, Refresh status. Per-app JIT state shows on the signed row.
  Success copy says JIT is on for this run and is lost when the app
  is killed/relaunched or the phone reboots — never persistence.

### Assembly fixes (found while building — all fixed in-tree)

- `BruSigningOptions.init(from:)` declared inside the struct body
  suppressed the synthesized memberwise init, breaking
  `BruSigningOptions.default` (and every host test compiling
  BruModels.swift, plus the app build). Moved to
  `extension BruSigningOptions` — memberwise synthesis survives.
  Caught by the host-test worker; fix + full suite re-run by the
  coordinator.
- `BruJITFailure` did not conform to `Error`, so
  `Result<Void, BruJITFailure>` did not compile. Added in
  BruJITSupport.swift.
- `connectRSD` is internal to IDeviceSwift (see "Own RSD tunnel"
  above) — replaced with `openTunnel()` + `BruRSDPortBrowser`.
- `idevice_plist_array_free` takes `plist_t *` where `plist_t` is
  `UnsafeMutableRawPointer?` (nullable) — bind accordingly, and
  read the array with `load` instead of `bindMemory` (the memory
  belongs to the FFI). `plist_to_xml` returns `plist_err_t`, not
  Int32 — its return is ignored like
  `InstallationAppProxy.listApps` does; a NULL xml means failure.
- AppsView `body` grew past what the type checker handles in
  reasonable time once the JIT sheet + alerts were added — the list
  content, the edit sheet, and the options dialog are now separate
  computed properties/methods (`libraryContent`, `editSheet(app:)`,
  `appOptionsButtons(app:)`).
- `BruJITManager` switches over StikJIT's `PreparationStage` /
  `JITReadiness` now have `@unknown default` cases (a future
  StikJIT version's new case fails plainly instead of trapping).
- `BruStoresHostTest` needed a `BruJITManager` stub in
  `BruStoresStubs.swift` (only `shared.clearEnabled(bundleID:)`
  is used from BruStores.swift).
- `ipedle.toml` naming trap, caught live: the real config is
  **`ipedle.toml`** (double d — matches the `ipedle` binary) and
  the stray is **`ipedle.toml`** (single d — the v1.0.2 builder
  deleted it once; the coordinator briefly recreated it by
  mistyping the name and then removed it again). Only the double-d
  file exists now, 167 bytes, 1.0.4 build 5. When in doubt, check
  the name with `python3 -c "print(repr(name))"` — the two spellings
  are visually indistinguishable in a normal listing.

### Host tests

`./run-host-tests.sh` — **550 passed, 0 failed** (v1.0.3's 452 +
new `BruJITHostTest` 98: hasGetTaskAllow 7, eligibility 11, script
10, DDI catalog 25, export filename 4, entitlements merge 9, error
messages 15, Codable regression 17 — old v1.0.3-era JSON without
`jitReady` decodes with `jitReady == false`). No v1.0.3
regressions (downloader still 118/118).

### Honest gaps (host-proven only — NOT verified on a real iPhone)

- The whole JIT flow (tunnel, DDI download/mount, launch
  suspended, attach, script) is host-compiled only. The tunnel
  code paths (Bonjour discovery, `tunnel_create_rppairing`,
  installation_proxy, process_control) have never run against a
  real phone from this build.
- Delta/Folium JIT is unverified and not promised; the legacy
  script table only covers DolphiniOS, UTM, Flycast, ARMSX2
  (+ Nightly), all confirmed on StikDebug's supported list.
- Forcing get-task-allow on a distribution-profile-signed app may
  make iOS refuse the install (unproven).
- DDI downloads come from the third-party doronz88 GitHub mirror.
- LocalDevVPN must be installed + connected every time JIT is
  enabled; JIT is lost on app kill/relaunch or reboot; DDI must be
  prepared again after a reboot.
- The `stikdebug://enable-jit?bundle-id=…&pid=…&script-name=…`
  deep-link format was not verified against StikDebug's URL
  handling — if StikDebug does not open, the fallback degrades to
  the not-installed alert (no crash, no false success).
- Carried from v1.0.3: keepSignedBackup/showBetaApps are dead
  settings (never read anywhere); Assets.car-only icons still keep
  the letter tile.

### On-device test steps (give Devon these)

1. Install LocalDevVPN, connect it, confirm the Settings → JIT
   section shows it Connected.
2. Pair/import a pairing file, export it, confirm the shared
   `<DeviceName>.mobiledevicepairing` file opens/imports elsewhere.
3. Sign an app with the JIT-ready option on, install it,
   long-press → Enable JIT, confirm the app launches with JIT (use
   an app whose JIT status is observable — DolphiniOS, UTM,
   Flycast or ARMSX2; do NOT claim Delta/Folium work until tested).
4. Kill the app and confirm JIT is gone until re-enabled.
5. Reboot and confirm DDI must be prepared again.
   If any step fails, send the exact error text + Settings → Logs.

## v1.0.3 — delivered

## Deliverable (v1.0.3)

`~/workspace/your_files/BruStore-v1.0.3.ipa` — 5,497,592 bytes,
md5 c5f443915e74aac0b7564d830d29eea6.
Bundle com.speakthepeak.brustore, 1.0.3 build 4, min iOS 17.0,
SDK 18.6, arm64, unsigned. `ipedle inspect` OK (17.4 MB uncompressed,
40 libraries, 1546 symbols, OpenSSL.framework embedded; 1
flat-namespace symbol warning — the known `_swiftImmortalRefCount`
dynamic-lookup; CoreFoundation re-export warning as before).
`unzip -t` clean, python testzip clean, repackaged Info-ZIP
(`zip -r -X -9`, same 14 files, all CRCs match the build output) the same way
v1.0.0/v1.0.1/v1.0.2 were. v1.0.0 (md5 133782c2c321c14faa9abf7a3d03cf1e),
v1.0.1 (md5 407eecd62596e260ad802aae5d9ed07f) and v1.0.2
(md5 e1d7f6fc95e29b9133ba86b67d485bad) untouched.

Version bumped in all three places: `ipedle.toml` (1.0.3 build 4),
`Info.plist` (CFBundleShortVersionString 1.0.3, CFBundleVersion 4),
`BruModels.swift` (`BruStore.version`/`build` — About reads it).

## v1.0.3 — "network connection was lost" + more instant + no restart

### Bug 1 — "network connection was lost" when getting an app

Root cause: every download was a single-shot
`URLSession.shared.download(from:)` with no retry, no resume, no
progress, no `waitsForConnectivity`. Any transient failure
(-1005 very common on cellular/Wi-Fi handoffs and flaky mirrors,
-1001, -1009) killed the whole download and showed the raw
`error.localizedDescription`. A 300 MB IPA restarted from byte
zero every time. Source refresh fetches were the same single-shot
`data(from:)` — a -1005 at launch left Today empty until a manual
refresh or relaunch.
Fix: new shared `BruDownloader` (`Sources/BruDownloader.swift`,
Foundation-only so host tests compile it alone) — session with
`waitsForConnectivity`, 30 s request / 1800 s resource timeouts;
streams via a data-task delegate appending chunks to a `.part`
file (not `download(from:)` — bytes only land in the temp file on
completion there, so a mid-download drop would lose them);
transient classifier retries -1001/-1003/-1004/-1005/-1006/-1009
and -1/unknown (on Linux a mid-body drop surfaces as -1, and an
attempt that received bytes then died retries regardless of code),
never -1202/-999/cancelled/HTTP errors; resume with
`Range: bytes=<already-have>-`, 200-instead-of-206 restarts from
zero in place; up to 3 attempts, backoff 1 s / 3 s / 8 s; sidecar
`<name>.bru-download.json` (URL + bytes + destination) next to
each partial so the next Get tap — even after killing the app —
resumes instead of restarting; live progress (percentage + MB,
"128 MB / 310 MB · 41%") plus Cancel that keeps the partial;
friendly final error ("Download failed. Check your connection
and tap Retry.") with the real error only in Settings → Logs.
All four download sites routed through it (Today row + detail,
TweaksView row + detail); `downloadingIDs` cleanup is
`defer`-based so a failed download returns to Get/Retry at once.
Source fetches get one retry on transient errors via
`BruDownloader.shared.fetchData`. Icon fetches already failed
silently into the letter tile — verified, unchanged.

### Bug 2 — more instant

- Download → import no longer copies the file twice: `importIPA`
  MOVEs a file already in Downloads/ into the library
  (`BruLibraryStore.shouldMove`, pure static) and still copies
  Files-app imports so the original survives; move failure falls
  back to copy-then-delete-source, and the record is only created
  after the destination exists.
- `refreshAll()` now uses a TaskGroup: each source fetches in
  parallel and publishes the moment its own fetch lands
  (per-source `refreshingIDs` in the store, read by SourcesView);
  a slow source no longer blocks the rest.
- Launch paint verified: Today already renders cached lists
  immediately (store init loads `sources.json`, refresh runs in a
  `.task` after first appearance) — no change needed.

### Bug 3 — nothing should need a restart

Restart audit (all found + fixed): (a) source refresh only at
launch + manual pull-to-refresh — new `refreshStale` (errored /
never-refreshed / older than 15 min, throttled to one attempt per
60 s) runs on scenePhase `.active`; (b) signing sheet only picked
a certificate in `.onAppear` — now re-selects on
`.onChange(of: store.certificates.map(\.id))` when the selection
is nil or the cert was deleted (the sheet already read the store
live); (c) install/delete-after-signing toggles and engine/PPQ
defaults were pinned by per-app options blobs seeded from
hard-coded `.default` — the flow now overrides the two post-sign
flags from live Settings defaults on every sign, and the Edit
sheet seeds from Settings defaults (`defaults:` param) instead of
`.default`; appearance and sign-immediately were already live;
(d) deleting a signed app in Signed Apps left a stale Signed row
until the next reconcile — delete now forces
`reconcileLibrary(force: true)`; (e) icon backfill only appeared
after a row rebuild — `BruAppIconView` now uses
`.task(id: source.taskID)` and Edit writes a unique icon file
name per pick. All store `init()` loads audited — every in-app
mutation goes through the store's own publishing methods, so all
are live. Explicitly unfixable in this brief: `keepSignedBackup`
and `showBetaApps` are dead settings (never read anywhere; no
code deletes a signed IPA after install, and `BruApp` carries no
beta flag) — wiring them would invent new behaviour.

### Extra fixes folded into v1.0.3

- SourcesView add-source hint ordering fix: "a BruStore, AltStore, Feather, Scarlet, ESign, MapleSign, KravaSign or Cydia/Sileo repo." (AltStore moved to right after BruStore, matching AboutView).
- Signing-sheet "Edit Signing Options" opened an empty sheet: BruSigningFlowView used a boolean sheet (`.sheet(isPresented: $showingEdit) { if let draft = editableApp ... }`) presented from inside an already-presented sheet, so it could evaluate with a stale/nil app and come up blank. Fixed by using the item-driven pattern exactly like the working Apps-tab Edit button (`.sheet(item: $editableApp) { app in BruEditAppView(app: Binding(get: { app }, ...) }`); the button action is now just `editableApp = resolvedLibraryApp`, and as a fallback `resolvedLibraryApp` resolves the app from `coordinator.pendingIPAURL` against the library the way ContentView's `pendingLibraryApp` does, presenting only when it resolves. The SwiftUI sheet presentation itself cannot be host-tested — the fix is proven by using the identical pattern as the Edit button Devon confirms works. Host test added for the seeding path: `BruSigningOptions.fromLibraryApp` for a library app with nil signingOptions returns every field populated from the passed defaults, and for an app with stored options returns those stored values.

### Assembly fix (coordinator)

- The v1.0.3 `shouldMove` helper was written as a plain `static
  func` on the `@MainActor` `BruLibraryStore` but called from a
  `Task.detached` closure in `importIPA` — a hard compile error
  on every Swift toolchain (Swift 5 mode, Swift 6 mode,
  `-strict-concurrency=minimal`), which would have broken the iOS
  build too. One-word fix at assembly: `nonisolated static func
  shouldMove` (the function is pure — it only reads `BruPaths`).
  The test worker had validated its test file 31/31 against a
  /tmp copy with exactly that word added; the runner block was
  commented out until the fix landed and is now enabled and green
  against the real app source.
- Runner gap found by the test worker: the v1.0.2 "276" total
  counted 8 test files but the runner only executed 5 (145
  checks) — `BruAPTParser` (29), `BruSourceParser` (73) and
  `BruURLCode` (29) existed but were never wired in. They are
  wired in now and pass, so the v1.0.3 total is on a real base.

## Host tests (v1.0.3)

**452 passed, 0 failed** (v1.0.2: 276 claimed, 145 actually run).
New: `BruDownloaderHostTest` 118 (transient classification,
backoff 1/3/8, resume/Range + 200-fallback, progress fractions,
sidecar round-trip/corrupt/mismatch, userMessage/localizedDescription,
progressText, megabytes, plain download, 404 exactly-1-request,
cancel-keeps-partial, fetchData plain/404/one-retry, config
timeouts — flaky-server retry/resume run against a new in-process
loopback HTTP server, no internet); `BruFromLibraryAppHostTest`
27 (full-struct equality, nil-options → all defaults, stored
options verbatim, blank identity filled from app);
`BruStoresHostTest` 31 (shouldMove 12 cases, refreshAll
parallelism — slow-first/fast-lands-while-slow-refreshing).
Existing, all unmodified and green: signing options 37, signing
pure 38, ZipArchive 15, BruIpaInfo 34, library reconcile 21,
source parser 73, APT 29, URL codes 29. Run twice end-to-end via
`./run-host-tests.sh`, exit 0 both times (~100 s per run).

## Honest gaps (NOT verified on a real iPhone)

- Resume behaviour on a real cellular/Wi-Fi handoff, the
  "Connection dropped — retrying…" state, and kill-mid-download
  resume are host-proven against a loopback server only.
- The signing-sheet Edit fix is proven by using the identical
  presentation pattern as the working Apps-tab Edit button;
  SwiftUI sheet presentation cannot be host-tested.
- `keepSignedBackup` / `showBetaApps` remain dead settings (see
  above) — no behaviour change.
- Assets.car-only icons still keep the letter tile (v1.0.2 gap,
  unchanged).
- Signing-sheet "Edit Signing Options" opened an empty sheet: BruSigningFlowView used a boolean sheet (`.sheet(isPresented: $showingEdit) { if let draft = editableApp ... }`) presented from inside an already-presented sheet, so it could evaluate with a stale/nil app and come up blank. Fixed by using the item-driven pattern exactly like the working Apps-tab Edit button (`.sheet(item: $editableApp) { app in BruEditAppView(app: Binding(get: { app }, ...) }`); the button action is now just `editableApp = resolvedLibraryApp`, and as a fallback `resolvedLibraryApp` resolves the app from `coordinator.pendingIPAURL` against the library the way ContentView's `pendingLibraryApp` does, presenting only when it resolves. The SwiftUI sheet presentation itself cannot be host-tested — the fix is proven by using the identical pattern as the Edit button Devon confirms works. Host test added for the seeding path: `BruSigningOptions.fromLibraryApp` for a library app with nil signingOptions returns every field populated from the passed defaults, and for an app with stored options returns those stored values.

## Deliverable (v1.0.2)

`~/workspace/your_files/BruStore-v1.0.2.ipa` — 5,438,839 bytes,
md5 e1d7f6fc95e29b9133ba86b67d485bad.
Bundle com.speakthepeak.brustore, 1.0.2 build 3, min iOS 17.0,
SDK 18.6, arm64, unsigned. `ipedle inspect` OK (17.2 MB uncompressed,
40 libraries, 1493 symbols, OpenSSL.framework embedded; 1
flat-namespace symbol warning — the known `_swiftImmortalRefCount`
dynamic_lookup case from PeakBrowser; resolved by dyld at launch).
Repackaged with Info-ZIP (`zip -r -X -9`, Xcode-style container,
byte-identical contents to the ipeddle build output) the same way
v1.0.0/v1.0.1 were. v1.0.0 (md5 133782c2c321c14faa9abf7a3d03cf1e)
and v1.0.1 (md5 407eecd62596e260ad802aae5d9ed07f) untouched.

Version bumped in all three places: `ipedle.toml` (1.0.2 build 3),
`Info.plist` (CFBundleShortVersionString 1.0.2, CFBundleVersion 3),
`BruModels.swift` (`BruStore.version`/`build` — About reads it).
Stray file `ipedle.toml` (a copy of PeakBrowser's config, wrong
name) found in the project root and deleted — ipeddle reads
`ipedle.toml` only; the stray was never used by a build.

## v1.0.2 — three reported bugs (root causes + fixes)

Devon (2026-12-05 21:01 CST): taps feel laggy with input delay and
he has to reload the app to see changes; signed apps never appear
in the Apps tab; apps never show real icons, only the letter tile.
All three confirmed in code before fixing.

### Bug 1 — icons never show

Root cause: `BruAppIconView` (TodayView.swift:409) rendered only a
gradient + first letter and took no image; `BruIpaInfo.extractIcon`
already read AppIcon PNGs out of an IPA but no view used it;
`BruLibraryStore.importIPA` always set `iconFileName = nil`;
source `BruApp.iconURL`s were never loaded anywhere.

Fix:
- New `Sources/BruStore/Shared/BruAppIconView.swift` — shared
  `BruAppIconView` (letter tile / `UIImage` / local file / remote
  URL), `BruIconCache` (NSCache + disk under `Cache/Icons/`, remote
  files keyed by FNV-1a hash of the URL), `BruIconLoader`
  (dedupes, loads local off-main, remote via cache). Real image
  aspect-fill in a rounded rect when loaded, letter tile as
  placeholder/fallback. Old view deleted from TodayView.swift.
- `BruLibraryStore.importIPA` is now `async throws`: copy + read +
  icon extract run in `Task.detached`; icon PNG saved to
  `Cache/Icons/<app-id>.png`, `iconFileName` set on the record.
  `BruLibraryApp.iconFileURL` checks Cache/Icons first, then the
  legacy Apps/ path (custom icons picked in Edit).
- `BruSigningModels.swift` (Worker A): `BruIpaInfo.read` is now a
  FileHandle fast path (last 64 KiB + 22 bytes, EOCD, central
  directory, then ONLY the Info.plist + one icon entry; ZIP64 EOCD
  + extra fields, data descriptors, deflate via ZipInflate, CRC
  check; falls back to the whole-file `ZipArchive.parse` with
  `.ipa` limits on any fast-path failure) + new `iconData(from:)`
  returning raw PNG bytes. Icon preference, in both: CFBundleIconFiles
  names first (@2x, @3x, plain), then AppIcon60x60@2x, @3x, plain,
  then any other AppIcon*.png (@2x before @3x). Old `extractIcon`
  preferred @3x first — now @2x first. **Assets.car is never
  decoded**: IPAs whose icon lives only in Assets.car keep the
  letter tile (documented gap, see below).
- TodayView (3 call sites), AppsView (1), SourcesView source rows
  now pass the real icon (`remoteIconURL:` for source apps,
  `localIconURL: app.iconFileURL` for library apps). The signing
  sheet already showed `pendingIPAInfo.icon` — it now also shows a
  "Reading app…" loading state while the info loads.
- Backfill: `reconcile()` extracts + caches icons for existing
  library records with `iconFileName == nil`, off-main.

### Bug 2 — signed apps never appear in the Apps tab

Root cause: signed apps lived only in `BruCertificateStore.signedApps`
(signed-apps.json), shown only in Settings → Signed apps and the
signing flow. The sign flow never inserted into `BruLibraryStore`,
and `ContentView` presented `BruSigningFlowView()` bare — no
`libraryApp`, no `onSigned` — so the callback path was never wired.

Fix:
- `BruSigningFlowView.onSigned` is now
  `((BruLibraryApp?, BruSignEngine.Result) -> Void)?` and is called
  ALWAYS after a successful sign (was: only `if let libraryApp`).
  `ContentView` now passes the real `libraryApp` (resolved from
  `pendingIPAURL`), `tweaks`, `signingOptions`, `onSigned` →
  `state.handleSigned`, `onLibraryAppChanged` → `library.updateApp`.
- `BruLibraryStore.upsertSigned(libraryApp:result:)` — flips the
  matching record to signed (same id, tweaks/options carried over),
  else flips an unsigned same-bundle record, else inserts a new
  signed record at the front (deduped by fileName). Same
  @Published update, so the Apps tab shows it immediately.
- `BruLibraryStore.reconcile(signedApps:)` (called on launch via
  `BruStoreState.init` and on Apps appear, throttled to 30 s):
  scans Signed/ + Apps/ off-main, builds orphan records for
  Signed/*.ipa files with no library record (info + icon via
  `BruIpaInfo.read`), backfills missing icons, merges via the pure
  `BruLibraryReconcile.merge` (dedupe by fileName, then bundleID;
  drops records whose file is gone). signed-apps.json stays the
  certificate store's record; the library is the Apps-tab source
  of truth — no competing lists.
- Signed rows install DIRECTLY: `AppsView` holds its own
  `BruDirectOTAInstaller` and `installSigned(app)` reads info
  off-main, then installs via the same direct OTA path as the
  signing sheet's Install button — no sign sheet, no progress
  screen. Confirmation dialog + context menu both changed.
  Settings → Signed apps unchanged. Duplicate of a signed app
  stays unsigned.

### Bug 3 — input delay + having to reload

Root cause: `BruLibraryStore`, `BruSourceStore`, `BruTweakStore`,
`BruStoreState`, `SigningCoordinator` are all `@MainActor`, and
heavy work ran on main: `importIPA` (whole-IPA copy + whole-file
read + zip parse), `SigningCoordinator.presentSigning` (whole-IPA
read + full parse before the sheet appeared), `BruSourceStore.fetch`
(large CyPwn JSON parse on main), `SourcesView.importJSON`
(read + copy + parse in a MainActor `Task`), `TweaksView` tweak
adds, `BruTweakDetailView.containedFiles` (`contentsOfDirectory`
in a computed property = in the body path).

Fix — every heavy call site moved off-main (audit grep for
`Data(contentsOf:)`, `copyItem`, `ZipArchive.parse`,
`BruIpaInfo.read`, `contentsOfDirectory`):
- `BruStores.swift`: `importIPA` async, copy + `BruIpaInfo.read` +
  icon save in `Task.detached`, importing progress row published
  first (`@Published importing: [BruImportingFile]`); `addLocalTweak`
  async, copy + mkdir in `Task.detached`; `fetch`/`fetchAPT` JSON
  parsing in `Task.detached`; `reconcile` scan + reads in
  `Task.detached`; `handleOpenURL` awaits the async import (scope
  held until it returns). `BruZipReader` removed (replaced by
  `BruIpaInfo.read`).
- `SigningCoordinator.presentSigning` presents INSTANTLY
  (`pendingIPAURL` + sheet flag set, info nil) and loads the info
  in `Task.detached`, publishing only if the URL still matches.
- `BruSigningFlowView.install` reads signed-IPA info in
  `Task.detached`; `sign()` already runs the engine off-main
  (`BruSignEngine.sign` is a nonisolated `static async` func — the
  pipeline's file IO runs on the generic executor, verified).
- `AppsView.importResult`/`duplicate`: staging copy in
  `Task.detached`, then `await importIPA`; importing rows render
  at the top of the List; `.task { await state.reconcileLibrary() }`
  on appear.
- `SourcesView.importJSON`: read + copy + parse in `Task.detached`
  (store captured before detaching); lists render from cached JSON,
  refresh runs in background.
- `TweaksView`: fileImporter / repo download / detail download all
  `await addLocalTweak`; `containedFiles` moved to `@State` loaded
  in `.task` via `Task.detached`.
- `BruEditAppView.removeStoredIcon` now removes via
  `app.iconFileURL` (covers Cache/Icons too).
- Remaining `Data(contentsOf:)` / `copyItem` / `contentsOfDirectory`
  sites are small files only (store JSON loads, .p12 /
  .mobileprovision / plist / PNG icon, pairing plist) or inside
  the nonisolated sign pipeline — no synchronous file IO remains
  in any view `body`, `onAppear`, or `presentSigning`. Every tap
  responds at once (button disables + spinner immediately, work in
  background, @Published update when it lands).

## Host tests (v1.0.2)

Full suite: **276 passed, 0 failed** (v1.0.1 baseline 221).
Main runner (`run-host-tests.sh`): 145 — signing options 37,
signing pure 38, ZipArchive 15, BruIpaInfo 34 (new), library
reconcile 21 (new). Standalone: source parser 73/73, APT 29/29,
URL codes 29/29.
- `host-tests/BruIpaInfoHostTest.swift` (new, Worker A) +
  `make-ipa-fixtures.py` (7 fixtures): icon preference (@2x over
  @3x, CFBundleIconFiles first), Assets.car-only → nil icon,
  60 MB stored blob → correct info + icon fast (< 10 s each),
  120 MB total → correct info (v1.0.1 `.ipa` limits regression),
  ZIP64 EOCD + extra fields, data descriptors, missing-file /
  not-a-zip robustness. Icon checks assert `iconData` bytes
  (the UIKit stub's `UIImage.init?(data:)` always returns nil).
- `host-tests/BruLibraryReconcileHostTest.swift` (new) — pure
  `BruLibraryReconcile.merge`: signed flip (same id), signed
  insert at front, absent signed file inserts nothing, orphan
  merge, dedupe by fileName (refresh, keep tweaks), drop record
  whose file is gone, signed + orphan dedupe to one. Compiled
  against the real ZipArchive + ZipInflate + CZlib (the stub lacks
  the `u16/u32/u64/safePath/crc32` helpers `BruSigningModels` now
  calls); `COMMON_SOURCES` in the runner now also compiles the
  real ZipArchive instead of the stub.
- Sign path still uses `.ipa` limits (500 MB / 2 GB) — covered by
  the 120 MB-total fixture above; no regression.

## Honest gaps (NOT verified on a real iPhone)

- On-device sign + install with a real .p12 + .mobileprovision,
  OTA install via the public genPlist manifest, and first-launch
  dyld resolution of `_swiftImmortalRefCount` — all need Devon's
  iPhone test (same unproven-launch caveat as every PeakBrowser).
- **Icons from Assets.car only**: IPAs whose icon lives only in
  Assets.car (no AppIcon*.png in the .app) still show the letter
  tile — no Assets.car decoding in v1.0.2. If an icon is missing
  on-device, Devon should send the app name + whether its icon is
  a PNG or only in Assets.car.
- Tweak injection depth: dylib injection uses Feather's
  `Zsign.injectDyLib`/`changeDylibPath` calls; without Zsign linked
  the engine copies the file and logs \"tweak copied but load
  command not added — injection unverified\". .deb extraction is
  implemented (ar + gzip-via-CZlib + tar; .tar.xz/.lzma/.bz2 fail
  plainly as unsupportedCompression). Real .deb/.dylib injection
  into a signed app is NOT proven on-device.
- Options stored but NOT applied at sign time (see
  `BruSigningOptions.unappliedOptions`): dynamicProtection (Feather
  never applies it either), fixFilePicker / blockSandboxEscape
  (bundled dylibs not shipped), replaceSubstrateWithEllekit
  (ellekit.deb not shipped), supportLiquidGlass Mach-O half
  (Info.plist half IS applied), supportIPhoneDuo (no plist key,
  Mach-O patch not vendored).
- Scarlet / ESign / MapleSign / KravaSign URL-code handling is
  proven by host tests only; tapping a `scarlet://` / `esign://`
  link on a real device (scheme ownership is shared with those
  apps) is NOT proven.
- Repo-tweak download registers a separate local record, so the
  \"From Sources\" row still shows Download after downloading (the
  downloaded copy appears in the main Tweaks list). Cosmetic.
- Torrenting is NOT in scope for BruStore and is not in the build.
- No GitHub repo created, nothing pushed.

## Deliverable (v1.0.1)

`~/workspace/your_files/BruStore-v1.0.1.ipa` — 5,380,901 bytes,
md5 407eecd62596e260ad802aae5d9ed07f.
Bundle com.speakthepeak.brustore, 1.0.1 build 2, min iOS 17.0,
SDK 18.6, arm64, unsigned. `ipedle inspect` OK (16.9 MB uncompressed,
40 libraries, 1484 symbols, OpenSSL.framework embedded; 1
flat-namespace symbol warning — the known `_swiftImmortalRefCount`
dynamic_lookup case from PeakBrowser; resolved by dyld at launch).
Repackaged with Info-ZIP (`zip -r -X -9`, Xcode-style container,
byte-identical contents to the ipeddle build output) the same way
v1.0.0 was fixed after the invalid-archive report. v1.0.0 IPA kept
untouched at `~/workspace/your_files/BruStore-v1.0.0.ipa` (repacked
5,380,420 bytes, md5 133782c2c321c14faa9abf7a3d03cf1e).

## v1.0.1 — signing "not a readable .ipa" bug (root cause + fix)

Devon reported: whenever he tries to sign an app, BruStore says
"That file is not a readable .ipa: not a valid zip archive".

Root cause (proven on host 2026-12-05, repro IPAs in /tmp/bru-repro/):
`BruSigningEngine.sign(request:)` parsed every .ipa with
`ZipArchive.parse`, which was written for small extension/tweak
zips and enforces 50 MB per file / 100 MB total — and the `try?`
swallowed the real reason. Host repro (real ZipArchive.swift):
small.ipa PARSE OK; big-one-file.ipa (one 60 MB stored file) PARSE
FAIL ("…too large to import (limit 50 MB per file)"); big-total.ipa
(3×40 MB = 120 MB) PARSE FAIL ("…too large… (limit 50 MB per
file)" — copy-paste bug, it was the total cap); bzip2.ipa (method
12) PARSE FAIL (unsupported method). Real sideloaded apps routinely
exceed 50 MB for the main executable and 100 MB total, so signing
failed for essentially every real app with a misleading message.

Fix (files changed):
- `Sources/BruStore/Signing/ZipArchive.swift` — new `ZipLimits`
  (`.strict` = 50 MB / 100 MB legacy, `.ipa` = 500 MB / 2 GB);
  `parse(zipData:limits:)` (strict default), `decode(_:maxFileBytes:)`
  (legacy default); whole-archive error is now its own case
  `.totalTooLarge` ("limit 100 MB total", not "per file"); ZIP64
  EOCD now implemented (locator 0x07064B50 + record 0x06064B50),
  falling back to the clear `.zip64EOCDNotSupported` message when
  the record is missing. No bzip2/LZMA support added (real IPAs
  don't use them; the message now names the method).
- `Sources/BruStore/Signing/ZipInflate.swift` — inflate takes a
  `maxFileBytes` limit instead of the global 50 MB cap.
- `Sources/BruStore/Signing/BruSigningEngine.swift` — sign uses
  `.ipa` limits for parse + per-entry decode; `try?` replaced with
  do/catch that logs the underlying ZipError via SigningLog and
  includes it: "not a valid zip archive: \<real reason\>".
- `Sources/BruStore/Signing/BruSigningModels.swift` —
  `BruIpaInfo.read` uses `.ipa` limits (it only decodes the small
  Info.plist + icon, but parse enforced limits over all entries).
- `Sources/BruStore/Signing/BruTweakExtractor.swift` — unchanged
  behaviour, strict limits now passed explicitly.
- `host-tests/ZipArchiveStub.swift` — API mirror of the new
  signatures so the existing suite keeps compiling.
- `host-tests/ZipArchiveHostTest.swift` (new) + `run-host-tests.sh`
  wiring (real ZipArchive + ZipInflate against CZlib, -O).
- `ipedle.toml` + `Info.plist`: 1.0.1 build 2 (both, per the
  PeakBrowser stale-config lesson).

Host tests (full suite, re-run 2026-12-05/06, all green): sources
73/73, APT 29/29, URL codes 29/29, signing options 37/37, signing
pure 38/38, ZipArchive (new) 15/15 — **221 passed, 0 failed.**
ZipArchive cases: small parses strict; 60 MB fails strict / parses
.ipa; 120 MB fails strict with the total message / parses .ipa;
>50 MB stored decode round-trips under .ipa limits (byte-exact);
deflate decodes via real CZlib inflate; ZIP64 EOCD parses;
ZIP64 sentinel without a record throws the clear zip64 error;
bzip2 fails naming method 12.

Binary check note: the interpolated tail fragments (" MB per file",
" MB total") do not appear as contiguous ASCII in the built binary
— Swift stores interpolated-string segments in a non-plain form —
but the host tests assert the rendered `localizedDescription`
strings, and they pass; the non-interpolated fragments ("not a
valid zip archive:", "could not extract ") ARE in the binary.

## Deliverable (v1.0.0)

`~/workspace/your_files/BruStore-v1.0.0.ipa` — 5,395,143 bytes,
md5 9972b960a8eede8fedaaa3dc15d23a73,
sha256 6c49afa574c61acc7ae78671707defc61a2027a78b4919050b938de77ed56262.
Bundle com.speakthepeak.brustore, 1.0.0 build 1, min iOS 17.0,
SDK 18.6, arm64, unsigned. `ipedle inspect` OK (16.9 MB uncompressed,
40 libraries, 1484 symbols, OpenSSL.framework embedded; 1
flat-namespace symbol warning — the known `_swiftImmortalRefCount`
dynamic_lookup case from PeakBrowser; resolved by dyld at launch).

## What was reused (provenance)

- Skeleton: `~/workspace/peak-browser/` copied to `~/workspace/brustore/`,
  then all Browser / Extensions / Torrent / HTMLViewer / Files code
  deleted. Kept: `Dependencies/Zsign`, `Dependencies/IDeviceKit`,
  `Dependencies/OpenSSL`, `Sources/PeakBrowser/Signing/` (renamed to
  `Sources/BruStore/Signing/`, Peak* → Bru*), `CZlib`, ipeddle.toml
  pattern, Info.plist pattern (Local Network keys kept, URL schemes
  changed to brustore/scarlet/esign/altstore, document types .ipa /
  .deb / .mobileprovision / .p12 / .json).
- Feather signing: already-vendored PeakBrowser Signing subtree — NOT
  re-copied from `~/workspace/feather-plus/` from scratch, per the
  task authorisation (Devon's explicit request + blanket go-ahead).
  GPL-3.0 LICENSE + Feather/Zsign credits kept in About and in
  `Signing/LICENSE-Feather.txt`; Feather copyright headers kept on
  copied files. Certificate-only: no Apple ID, no anisette, no
  AltServer, no AltSign code anywhere.
- `ZipArchive.swift` + `ZipInflate.swift` were recovered from
  PeakBrowser's deleted Extensions/ folder (they are generic zip
  utilities, not browser code) and live in `Signing/` now.
- `Package.swift`: BruStore, iOS 17.0, Zsign + IDeviceSwift + IDevice
  + CZlib, dynamic_lookup linker flag. No WebKit, no torrent, no
  WKWebExtension anywhere in the app.

## Assembly fixes (coordinator, not workers)

1. `BruStores.swift:619` referenced `PeakCertificateStore.shared`
   (renamed by the signing worker) → `BruCertificateStore.shared`.
2. Added `BruSourceStore.addSource(from: BruSource)` overload —
   SourcesView's local-JSON import needed it.
3. Created `Sources/BruStore/Shared/BruStoreNotifications.swift`
   (`BruStoreOpenIPA` / `BruStoreShowSigning`) — SigningCoordinator
   referenced it, nobody defined it.
4. `BruSourceStore.refreshSource` passed an actor-isolated element
   `inout` across an await (only build error on first attempt) —
   copy-out / fetch / assign-back.
5. Deleted PeakBrowser leftover `Resources/blocker.json` +
   `start.html` (no resource references remain in Package.swift).
6. Icon regenerated for BruStore (orange-red gradient, white brew
   cup + B), 1024×1024 PNG; ipeddle scales it into the AppIcon set.

## Name collision (found by the signing worker)

The contract's `BruSigningEngine` enum (the zsign/built-in-Swift
picker) collides with an engine type of the same name, so the engine
type is `BruSignEngine` (`BruSignEngine.sign(request:)`), file stays
`BruSigningEngine.swift`. UI calls the `BruSignEngine` name.

## Host tests (v1.0.0, re-run independently at assembly, all green — superseded: v1.0.1 had 221 total, v1.0.2 has 276)

- Sources: 73/73, APT: 29/29, URL codes: 29/29
  (`swiftc BruModelsHostStub.swift <parser> <test>`).
- Signing options: 37/37, signing pure (InfoPlistPlan, BruAR,
  BruTarReader, BruMachOReader): 38/38 (`./run-host-tests.sh`).
- Total: **206 passed, 0 failed.**

## Independent verification (assembly, second pass)

- Plist: bundle com.speakthepeak.brustore, 1.0.0 build 1, min iOS
  17.0, display BruStore, NSLocalNetworkUsageDescription +
  NSBonjourServices `_remotepairing-pairable-host._tcp` present,
  UIFileSharingEnabled true, URL schemes brustore/scarlet/esign/
  altstore, doc types .ipa/.deb/.mobileprovision/.p12/.json.
- No `_CodeSignature`, no provisioning in the bundle.
- AppIcon PNGs are 1024×1024 (ipedle copies the source PNG).
- Binary strings: altsign 0, onion 0, anisette 0, altserver 0,
  appleid 0; FPSwiftSigner 96, Zsign 34, cypwn 7, genPlist 2,
  scarlet 9, "Nothing is injected system-wide" 1, "Brew-Store" 1,
  "tweak copied but load command not added" 2 (the honest
  injection warning). "BruStoreOpenIPA" reads 0 in `strings` but
  "BruStoreShowSigning" (same enum, same shape) reads present —
  the short literal is materialised as immediates by the -O
  compiler (same documented effect as PeakBrowser v1.0.4
  fetchurl/bundleid); the notification code itself compiled and
  linked. "1.0.0 (1)" reads 0 because AboutView interpolates
  version + build separately; "1.0.0" reads 56.
- Source grep: zero WebKit / torrent / WKWeb* code (one comment in
  BruSourceParser says never to add it); the only altsign/anisette/
  Apple ID hits in .swift are comments stating they are NOT
  supported.

## Delivery (v1.0.9, 2026-12-06)
- IPA: `~/workspace/your_files/BrewStore-v1.0.9.ipa` — 7,713,795 bytes,
  md5 `a2557a108741171ee672bd9390177f92`.
- Build output `.build/BrewStore.ipa` was 7,733,370 bytes; repackaged
  with Info-ZIP (`zip -r -X -9`, Xcode-style container, 0755 dirs/execs,
  0644 files). Repack contents byte-identical to the build output
  (19 files, size+CRC match). `unzip -t` clean, python testzip clean.
- ipeddle inspect on the delivered file: BrewStore.app,
  `com.speakthepeak.brewstore`, display BrewStore, 1.0.9 build 10,
  min iOS 17.0, arm64, SDK 18.6, Result OK. (Same warnings as v1.0.8:
  StikJIT framework targets 17.4, one flat-namespace symbol,
  CoreFoundation re-export note — pre-existing, unchanged.)
- v1.0.0–v1.0.8 md5s re-verified unchanged (v1.0.4 is `BruStore-v1.0.4.ipa`,
  md5 `9fccd76ce6833b77637754784d3abeb5`).
- Host tests: 950/950 ALL PASSED (922 carried + 28 new V109).

## v1.0.10 — unlock codes for the browser payment route (Worker B: payment sheet + deep-link routing + docs, 2026-12-06)

Worker B scope only: `BruPaymentSheet.swift`, the `BrewStoreState`
pending-code property + `handleOpenURL` addition in `BrewStores.swift`,
the paid-apps sections of `SOURCE-FORMAT.md`, and this section.
Worker A owns the pure logic in `BrewPayment.swift`
(`bruVerificationURL`, `bruIsValidUnlockCode`,
`bruCodeReceiptReference`, `BruUnlockCodeSession`,
`BruUnlockCodeAttemptStore`, `BruPendingUnlockCode`, the extended
`bruParsePaymentResult` tuple); Worker B uses those exact names and
defines none of them. Version numbers, Package.swift, host tests,
and the build are the coordinator's job.

- IPA: `~/workspace/your_files/BrewStore-v1.0.10.ipa` — 7,743,103 bytes,
  md5 `4ee5fe1354cc9ca1c8f8988c97780088`.
- Build output `.build/BrewStore.ipa` was 7,761,794 bytes; repackaged
  with Info-ZIP (`zip -r -X -9`, Xcode-style container, 0755 dirs/execs,
  0644 files). Repack contents byte-identical to the build output
  (26 files, size+CRC match). `unzip -t` clean, python testzip clean.
- ipeddle inspect on the delivered file: BrewStore.app,
  `com.speakthepeak.brewstore`, display BrewStore, 1.0.10 build 11,
  min iOS 17.0, arm64, SDK 18.6, Result OK. (Same warnings as v1.0.9:
  StikJIT framework targets 17.4, one flat-namespace symbol,
  CoreFoundation re-export note — pre-existing, unchanged.)
- v1.0.5–v1.0.9 md5s re-verified unchanged (v1.0.9
  `a2557a108741171ee672bd9390177f92`, v1.0.8 `f9c4821bc0c5ebbb8bb86006fd5dba9d`,
  v1.0.7 `8b7e5a68cb06183d329523c34a660f83`, v1.0.6 `8b6556d853a01b399dc4e4aa4007a02b`,
  v1.0.5 `90a5e307c618571c2487bf169f96e876`).
- Host tests: 1037/1037 ALL PASSED (950 carried + 87 new
  BruUnlockCodeHostTest), verified by the coordinator running the full
  suite. Worker A note: `BruPaymentHostTest` needed no changes — its
  `bruParsePaymentResult` call sites compile unchanged against the new
  4-tuple. Worker A deviations: `bruCodeReceiptReference` trims first;
  empty `bundle_id=` counts as nil like empty `code=`.

### Decisions

- **GET, not POST.** The code check is
  `GET {paymentVerificationURL}?code=<url-encoded code>`. It
  matches the existing no-code GET (same endpoint, same
  `bruPaymentVerificationConfirmed` 2xx + `{"paid": true}` /
  `verified` / `success` decision), so one endpoint serves both
  paths and developers change nothing server-side except reading
  the `code` query item. A code in the query is fine over HTTPS
  because it is single-use — intercepting it buys nothing once
  the first verification marks it used. POST would need a body
  and adds nothing. Only GET is supported; there is no silent
  POST fallback.
- **Trust-button removal rule.** "I paid — download" is removed
  ONLY when `app.paymentVerificationURL != nil`. Apps without an
  endpoint keep the v1.0.6 trust flow byte-for-byte (same heading,
  same trust button, same honest wording) — never invent a code
  check where there is no server to ask. The no-code "Check with
  the developer" button stays as a secondary path in the code
  branch; it asks the developer's server, it is not user trust.
  Its caption changed from "you can still confirm it yourself
  below" to "you can still enter an unlock code above" because
  the trust button it pointed at no longer exists in that branch.
- **Redirect routing via `state.pendingUnlockCode` + timestamp
  guard.** `handleOpenURL` claims a `brewstore://payment-result`
  redirect only when `status=success` AND a non-empty `code` is
  present, and stores it as `BruPendingUnlockCode(bundleID:,
  code:, receivedAt: Date())`. `status=cancelled` and code-less
  results are NOT claimed — they fall through and return false as
  before. The sheet consumes the pending code only while in the
  `.awaitingReturn` phase, only when the app has a verification
  endpoint, only when `bundleID` is nil or matches the app, and
  only when `receivedAt >= awaitingReturnSince` (set when the
  sheet enters `.awaitingReturn` via either button). That
  timestamp guard is what stops a stale code — e.g. from an
  earlier payment for a different app — being verified against
  this app. The pending code is cleared BEFORE verifying, so a
  re-render can never verify the same code twice. Consumption is
  wired in both `.onAppear` and `.onChange(of:
  state.pendingUnlockCode)` on the confirmation content, so a
  code that arrived just before the phase rendered is caught too.
- **Truncated reference.** On a confirmed code the purchase
  record stores `bruCodeReceiptReference(code)` — `"code:…" +
  last 4 chars`, or `"code:••••"` for short codes — never the
  code itself. The full code lives only in `BruUnlockCodeSession`
  for the duration of the network call: the sheet moves it there,
  clears the text field immediately, and a `defer` discards it on
  success OR failure. `wipe()` also discards the session and
  clears the field, so cancelling or dismissing leaves nothing
  behind. No real code appears in these notes, logs, or fixtures
  — the documented test code is the obviously fake
  `TEST-CODE-1234`.
- **Attempt store file.** `BruUnlockCodeAttemptStore(directory:
  BruPaths.rootURL)` — 5 failed code attempts per app, then a
  15-minute cooldown. A network failure counts NO attempt (it is
  not a wrong code); an invalid/empty code and a non-HTTPS
  endpoint also count nothing and make no request. A confirmed
  code resets the app's attempts. While locked out the field and
  the Verify button are disabled and the sheet shows "Too many
  wrong codes — try again in 15 minutes."; with 1–4 attempts left
  it shows "N tries left before a 15-minute wait."
- **In-app web-view code.** `handleCheckoutResult` now takes
  `(status, sessionID, code)` and `BruCheckoutWebView`'s
  `onResult` is `(String, String?, String?) -> Void`; the
  coordinator passes `result.code` from the extended
  `bruParsePaymentResult` tuple. Success + code + verification
  endpoint → code verification replaces the processor-confirmed
  path; success without a code (or without an endpoint) keeps the
  existing `.processorConfirmed` path unchanged; "cancelled" →
  `cancel()`, unchanged.

### Honest gaps (v1.0.10 — host-proven only, NOT verified on a real iPhone)

- Coordinator assembled and built it: ipeddle build succeeded
  (only the pre-existing unnecessary-try/await warnings + the
  StikJIT 17.4 note), inspect OK on the delivered file, full suite
  1037/1037 re-verified by the coordinator.
- On-device steps (give Devon these): (1) add a test source with
  a priced app + verification URL (test-mode endpoint, fake code
  `TEST-CODE-1234`); (2) pay in the browser, enter a WRONG code —
  stays locked, plain error; (3) enter the RIGHT code — unlocks,
  and the same code a second time fails (single-use); (4)
  cancel/close without a code — stays unpaid; (5) confirm no code
  appears in Settings → Logs; (6) confirm an app with NO
  verification URL still uses the old trust flow with the honest
  wording. If any step fails, send the exact message + the log.

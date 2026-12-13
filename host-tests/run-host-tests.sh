#!/bin/bash
# run-host-tests.sh — BrewStore signing host tests (Linux VM).
#
# BrewModels.swift imports SwiftUI, which does not exist on Linux,
# so the prescribed one-liner
#   swiftc BrewModels.swift BrewSigningOptions.swift <test> -o /tmp/t
# fails here with "no such module 'SwiftUI'". This script builds the
# test-only SwiftUI stub (host-tests/SwiftUIStub.swift — NOT part of
# the app) as a module first, then compiles each test with it.
#
# Usage: ./run-host-tests.sh            (from host-tests/)
# Swift toolchain: the ipeddle one,
#   ~/.local/share/ipeddle/toolchains/swift-6.4.1/usr/bin/swiftc
# (plain `swiftc` on PATH works too when one is installed).

set -u
cd "$(dirname "$0")"

SWIFTC="${SWIFTC:-swiftc}"
if ! command -v "$SWIFTC" >/dev/null 2>&1; then
    CANDIDATE="$HOME/.local/share/ipeddle/toolchains/swift-6.4.1/usr/bin/swiftc"
    if [ -x "$CANDIDATE" ]; then
        SWIFTC="$CANDIDATE"
    else
        echo "no swiftc found (tried PATH and $CANDIDATE)" >&2
        exit 1
    fi
fi

ROOT="$(cd ../Sources/BrewStore && pwd)"
WORK="$(mktemp -d /tmp/bru-host-tests.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

echo "swiftc: $SWIFTC"
# -parse-as-library: a plain -c object still emits a `main` symbol,
# which would collide with the test binary's own main at link time.
"$SWIFTC" -parse-as-library -emit-module -module-name SwiftUI \
    -o "$WORK/SwiftUI.swiftmodule" \
    -c -o "$WORK/SwiftUI.o" SwiftUIStub.swift || exit 1
"$SWIFTC" -parse-as-library -emit-module -module-name UIKit \
    -o "$WORK/UIKit.swiftmodule" \
    -c -o "$WORK/UIKit.o" UIKitStub.swift || exit 1
# v1.0.3: BrewStores.swift imports Combine (ObservableObject /
# @Published), which does not exist on Linux. Same stub pattern.
"$SWIFTC" -parse-as-library -emit-module -module-name Combine \
    -o "$WORK/Combine.swiftmodule" \
    -c -o "$WORK/Combine.o" CombineStub.swift || exit 1

# CZlib C target (v1.0.1): ZipInflate.swift imports CZlib, so every
# test that compiles the real ZipArchive needs the module map + object
# built up front. Needs a C compiler + zlib headers for czlib.c
# (cc + /usr/include/zlib.h on this VM).
CZLIB_DIR="$ROOT/CZlib"
CZLIB_WORK="$WORK/CZlib"
mkdir -p "$CZLIB_WORK"
cp "$CZLIB_DIR/include/CZlib.h" "$CZLIB_WORK/CZlib.h"
cat > "$CZLIB_WORK/module.modulemap" <<'EOF'
module CZlib {
    header "CZlib.h"
    export *
}
EOF
CC="${CC:-cc}"
if ! "$CC" -O2 -I"$CZLIB_DIR/include" -c "$CZLIB_DIR/czlib.c" -o "$WORK/czlib.o"; then
    echo "COMPILE FAILED: CZlib (czlib.c)" >&2
    exit 1
fi

# Sources shared by every test. BrewSigningModels.swift is included
# because BruSignRequest references BruCertificate; it needs the
# UIKit stub above (UIImage) and the REAL ZipArchive + ZipInflate
# (v1.0.2: BruIpaInfo's fast reader uses ZipArchive's little-endian
# readers + CRC-32 and ZipInflate for deflated entries, so the old
# ZipArchiveStub.swift — which provided none of those — no longer
# compiles against BrewSigningModels.swift; the stub's own header
# says to compile the real one once it lands, and it has landed).
COMMON_SOURCES="$ROOT/BrewModels.swift $ROOT/Signing/BrewSigningModels.swift \
    $ROOT/Signing/BrewSigningOptions.swift \
    $ROOT/Signing/ZipArchive.swift $ROOT/Signing/ZipInflate.swift"
STUB_OBJECTS="$WORK/SwiftUI.o $WORK/UIKit.o"

FAIL=0
run_test() {
    local test_file="$1"
    local sources="$2"
    local out="$WORK/$(basename "$test_file" .swift)"
    echo "--- $test_file"
    # swiftc only allows top-level code in a file named main.swift,
    # so the test is copied to that name for the compile.
    cp "$test_file" "$WORK/main.swift"
    # shellcheck disable=SC2086
    if ! "$SWIFTC" -I "$WORK" -I "$CZLIB_WORK" $sources "$WORK/main.swift" $STUB_OBJECTS "$WORK/czlib.o" -lz -o "$out"; then
        echo "COMPILE FAILED: $test_file" >&2
        FAIL=1
        return
    fi
    if ! "$out"; then
        echo "TEST FAILED: $test_file" >&2
        FAIL=1
    fi
}

run_test BruSigningOptionsHostTest.swift \
    "$COMMON_SOURCES"

# fromLibraryApp seeding test (v1.0.3): full-field defaults seeding
# + stored-options passthrough. Same sources as the options test.
run_test BruFromLibraryAppHostTest.swift \
    "$COMMON_SOURCES"

# Swift signer removal test (v1.1.8): old settings with
# "signingEngine": "Built-in Swift" still decode, zero
# Swift-signer references remain in Sources/, no zsign → Swift
# fallback in the engine. Same sources as the options test.
run_test BruSigningEngineRemovalHostTest.swift \
    "$COMMON_SOURCES"

# Downloader test (v1.0.3): the real BrewDownloader.swift
# (Foundation-only) + the test-only in-process loopback server.
# No internet: every live test runs against 127.0.0.1.
run_test BruDownloaderHostTest.swift \
    "$ROOT/Sources/BrewDownloader.swift LoopbackTestServer.swift"

# Parser / URL-code tests (v1.0.0, were never wired into this
# runner): they use @main structs, so they cannot be copied to
# main.swift — compile each under its own filename instead.
run_main_test() {
    local test_file="$1"
    local sources="$2"
    local out="$WORK/$(basename "$test_file" .swift)"
    echo "--- $test_file"
    # shellcheck disable=SC2086
    if ! "$SWIFTC" -I "$WORK" -I "$CZLIB_WORK" $sources "$test_file" $STUB_OBJECTS "$WORK/czlib.o" -lz -o "$out"; then
        echo "COMPILE FAILED: $test_file" >&2
        FAIL=1
        return
    fi
    if ! "$out"; then
        echo "TEST FAILED: $test_file" >&2
        FAIL=1
    fi
}

if [ "$FAIL" -eq 0 ]; then
    run_main_test BruAPTParserHostTest.swift \
        "BruModelsHostStub.swift $ROOT/Sources/BrewAPTParser.swift"
fi
if [ "$FAIL" -eq 0 ]; then
    run_main_test BruSourceParserHostTest.swift \
        "BruModelsHostStub.swift $ROOT/Sources/BrewPayment.swift $ROOT/Sources/BrewSourceParser.swift"
fi
# Payment test (v1.0.6): the REAL BrewPayment.swift (Foundation-only)
# + both parsers against the BruApp stub (which mirrors the new
# payment fields + tolerant init). @main struct, like the parser tests.
if [ "$FAIL" -eq 0 ]; then
    run_main_test BruPaymentHostTest.swift \
        "BruModelsHostStub.swift $ROOT/Sources/BrewPayment.swift \
         $ROOT/Sources/BrewSourceParser.swift $ROOT/Sources/BrewAPTParser.swift"
fi
# Unlock-code test (v1.0.10): the REAL BrewPayment.swift
# (Foundation-only) against the BruApp stub. @main struct, like
# the payment test.
if [ "$FAIL" -eq 0 ]; then
    run_main_test BruUnlockCodeHostTest.swift \
        "BruModelsHostStub.swift $ROOT/Sources/BrewPayment.swift"
fi
# Patreon test (v1.3.1): the REAL BruPatreon.swift
# (Foundation-only: authorize/token URLs, token + identity
# parsing, campaign matching, pledge qualification, callback
# parsing, gating) + the real parser/payment against the
# BruApp stub (which mirrors the new patreonTiers field).
# @main struct, like the payment test.
if [ "$FAIL" -eq 0 ]; then
    run_main_test BruPatreonHostTest.swift \
        "BruModelsHostStub.swift $ROOT/Sources/BrewPayment.swift \
         $ROOT/Sources/BrewSourceParser.swift $ROOT/Sources/BruPatreon.swift"
fi
if [ "$FAIL" -eq 0 ]; then
    run_main_test BruURLCodeHostTest.swift \
        "$ROOT/Sources/BrewURLCodes.swift"
fi
# Source backup test (v1.3.1 build 30): the pure
# BruSourceBackup logic (render / parse / summary / decode) +
# source proof the Add Source sheet wires Export / Import.
# Foundation only, like the URL-code test.
if [ "$FAIL" -eq 0 ]; then
    run_main_test BruSourceBackupHostTest.swift \
        "$ROOT/Sources/BruSourceBackup.swift"
fi

run_test BruSigningPureHostTest.swift \
    "$COMMON_SOURCES \
     $ROOT/Signing/BrewInfoPlistPlan.swift $ROOT/Signing/BrewAR.swift \
     $ROOT/Signing/BrewTarReader.swift $ROOT/Signing/BrewMachOReader.swift"

# JIT test (v1.0.4): the REAL BrewJITSupport.swift (Foundation-only,
# compiles on the Linux host) + the REAL BrewModels.swift (for the
# jitReady Codable regression test) via the SwiftUI stub objects
# that run_test already links in. Uses COMMON_SOURCES (which adds
# BrewSigningModels.swift — BruModels' BruLibraryReconcile references
# BruSignedApp — plus BrewSigningOptions.swift and the real
# ZipArchive/ZipInflate) so BrewModels.swift compiles on host.
run_test BruJITHostTest.swift \
    "$COMMON_SOURCES $ROOT/Signing/BrewJITSupport.swift"

# ZipArchive test (v1.0.1): the REAL ZipArchive.swift + ZipInflate.swift
# against the CZlib C target (built up front, above), so deflate decode
# is the real native inflate. Compiled with -O: the CRC-32 loops over
# the 60 MB / 120 MB fixtures are slow at -O0.
echo "--- ZipArchiveHostTest.swift"
# Top-level code must live in a file named main.swift.
cp ZipArchiveHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$WORK/main.swift" "$WORK/czlib.o" -lz \
            -o "$WORK/ZipArchiveHostTest"; then
        echo "COMPILE FAILED: ZipArchiveHostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/ZipArchiveHostTest"; then
        echo "TEST FAILED: ZipArchiveHostTest.swift" >&2
        FAIL=1
    fi
fi

# BruIpaInfo test (v1.0.2): the REAL BrewSigningModels.swift (fast
# FileHandle reader + iconData) + ZipArchive.swift + ZipInflate.swift
# against the CZlib C target, with -O. Fixtures are generated into a
# temp dir by host-tests/make-ipa-fixtures.py and passed to the test
# binary via BRU_FIXTURES. Needs the UIKit stub module (UIImage) but
# not SwiftUI, and must NOT include ZipArchiveStub.swift (the real
# ZipArchive is compiled here — the stub would duplicate it).
echo "--- BruIpaInfoHostTest.swift"
FIXTURES="$WORK/fixtures"
if [ "$FAIL" -eq 0 ]; then
    if ! python3 make-ipa-fixtures.py "$FIXTURES"; then
        echo "FAILED: make-ipa-fixtures.py" >&2
        FAIL=1
    fi
fi
# CZlib is built up front (above) and shared by every test block.
cp BruIpaInfoHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$WORK/main.swift" "$WORK/UIKit.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruIpaInfoHostTest"; then
        echo "COMPILE FAILED: BruIpaInfoHostTest.swift" >&2
        FAIL=1
    elif ! BRU_FIXTURES="$FIXTURES" "$WORK/BruIpaInfoHostTest"; then
        echo "TEST FAILED: BruIpaInfoHostTest.swift" >&2
        FAIL=1
    fi
fi

# Signed-app icon test (v1.1.7): the REAL BruIpaInfo.iconData +
# cacheIconPNG against BruZipWriter-repacked fixtures (the exact
# shape a signed IPA has) + source proof the real upsertSigned
# extracts the icon at sign time. Same fixtures/setup as the
# BruIpaInfo test above; the real BruLibraryStore cannot compile
# on Linux, so the upsert itself is source proof (see the test
# file's header).
echo "--- BruSignedAppIconHostTest.swift"
cp BruSignedAppIconHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Signing/BrewZipWriter.swift" \
            "$WORK/main.swift" "$WORK/UIKit.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruSignedAppIconHostTest"; then
        echo "COMPILE FAILED: BruSignedAppIconHostTest.swift" >&2
        FAIL=1
    elif ! BRU_FIXTURES="$FIXTURES" "$WORK/BruSignedAppIconHostTest"; then
        echo "TEST FAILED: BruSignedAppIconHostTest.swift" >&2
        FAIL=1
    fi
fi

# Signed-app icon FIX ATTEMPT test (v1.1.9): the REAL
# BruLibraryStore (same harness as BruStoresV113HostTest) —
# sign-time fallback through each source (signed file, library
# app cached icon, unsigned sibling), backfill fallback per
# bundleID, <recordID>.png adoption, the empty-bundleID
# fall-through close, log lines for both outcomes, and the
# Edit-sheet one-line row (source proof). Same fixtures as the
# v1.1.7 icon test above.
echo "--- BruSignedAppIconV119HostTest.swift"
cp BruSignedAppIconV119HostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruSignedAppIconV119HostTest"; then
        echo "COMPILE FAILED: BruSignedAppIconV119HostTest.swift" >&2
        FAIL=1
    elif ! BRU_FIXTURES="$FIXTURES" BRU_REPO="$(pwd)/.." "$WORK/BruSignedAppIconV119HostTest"; then
        echo "TEST FAILED: BruSignedAppIconV119HostTest.swift" >&2
        FAIL=1
    fi
fi

# Library reconcile test (v1.0.2): pure merge of signed apps +
# orphan Signed/*.ipa records into the library. No fixtures
# needed, but BruSigningModels now calls the real ZipArchive
# helpers (u16/u32/u64/safePath/crc32) + ZipInflate, so it
# compiles against the real ZipArchive (NOT ZipArchiveStub.swift,
# which lacks those helpers) with the CZlib objects built above.
echo "--- BruLibraryReconcileHostTest.swift"
cp BruLibraryReconcileHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruLibraryReconcileHostTest"; then
        echo "COMPILE FAILED: BruLibraryReconcileHostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/BruLibraryReconcileHostTest"; then
        echo "TEST FAILED: BruLibraryReconcileHostTest.swift" >&2
        FAIL=1
    fi
fi

# Stores test (v1.0.3): the REAL BrewStores.swift — shouldMove +
# refreshAll parallelism — with the test-only Combine module,
# BruStoresStubs.swift (Security/signing-engine types that cannot
# compile on Linux) and the loopback server helper. The refreshAll
# section runs only when Documents/BrewStore does not already exist
# and deletes the tree it creates; see the test file's header.
#
# Fixed at assembly (2026-12-05/06): `nonisolated static func
# shouldMove` in BrewStores.swift — the one-word app fix. Block
# re-enabled; validated 31/31 against the real app source.
echo "--- BruStoresHostTest.swift"
cp BruStoresHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruStoresHostTest"; then
        echo "COMPILE FAILED: BruStoresHostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/BruStoresHostTest"; then
        echo "TEST FAILED: BruStoresHostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.0.5 stores test: setEnabled idempotence, Today filtering by
# isEnabled, source-detail lookup, CyPwn + legacy-root migrations,
# multi-URL paste splitting, HTTP loopback fetch + parse, addSources
# batch behaviour, and the lazy-list data-path smoke test. Same real
# sources as BruStoresHostTest.swift (BrewStores.swift + parsers +
# downloader + URL codes + LoopbackTestServer). The disk sections
# run only when Documents/BrewStore does not already exist and
# delete the tree they create; see the test file's header.
echo "--- BruStoresV105HostTest.swift"
cp BruStoresV105HostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruStoresV105HostTest"; then
        echo "COMPILE FAILED: BruStoresV105HostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/BruStoresV105HostTest"; then
        echo "TEST FAILED: BruStoresV105HostTest.swift" >&2
        FAIL=1
    fi
fi

# Source-list identity test (v1.3.1 build 28): duplicate
# bundleID@version rows collapse at the parse seam, across
# sources in allApps, and in memory on load — the "apps
# disappear from the list, reappear after scrolling" bug.
# Same real sources as BruStoresV105HostTest.swift. The disk
# sections run only when Documents/BrewStore does not already
# exist and delete the tree they create; see the test file's
# header.
echo "--- BruSourceListIdentityHostTest.swift"
cp BruSourceListIdentityHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruSourceListIdentityHostTest"; then
        echo "COMPILE FAILED: BruSourceListIdentityHostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/BruSourceListIdentityHostTest"; then
        echo "TEST FAILED: BruSourceListIdentityHostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.0.9 stores test: merge protected records, add durability,
# toggle-during-refresh, source round-trip, corrupted-record
# tolerance (sources + library), import-vs-reconcile race. Same
# real sources as BruStoresV105HostTest.swift. The race section
# needs one small .ipa fixture: generated here with
# make-small-ipa.py into $WORK/fixtures109 and passed via
# BRU_FIXTURES (a tiny plist + icon zip — no 180 MB fixtures).
echo "--- BruStoresV109HostTest.swift"
FIXTURES109="$WORK/fixtures109"
if [ "$FAIL" -eq 0 ]; then
    if ! mkdir -p "$FIXTURES109" || ! python3 make-small-ipa.py "$FIXTURES109/race.ipa" >/dev/null; then
        echo "FAILED: make-small-ipa.py" >&2
        FAIL=1
    fi
fi
cp BruStoresV109HostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruStoresV109HostTest"; then
        echo "COMPILE FAILED: BruStoresV109HostTest.swift" >&2
        FAIL=1
    elif ! BRU_FIXTURES="$FIXTURES109" "$WORK/BruStoresV109HostTest"; then
        echo "TEST FAILED: BruStoresV109HostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.0.11 stores test: nested tolerance (bad nested app/tweak
# fields coerce or skip individually instead of dropping the
# whole source), load() never rewriting the file, placeholder
# round-trip with real repo-shaped content, tweaks/library nested
# tolerance, diskSources()/diskLibraryCount()/diskTweaksCount()
# fresh re-reads, and the retained load/save state
# (lastSaveError/lastSaveAt/lastLoadDropped/lastLoadDropDetail —
# v1.1.6: the Diagnostics screen that displayed these is gone,
# the state stays for the SourcesView save-failure banner and
# these assertions).
# Same real sources as BruStoresV109HostTest.swift. No fixtures
# needed — loopback server only.
echo "--- BruStoresV111HostTest.swift"
cp BruStoresV111HostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruStoresV111HostTest"; then
        echo "COMPILE FAILED: BruStoresV111HostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/BruStoresV111HostTest"; then
        echo "TEST FAILED: BruStoresV111HostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.0.12 stores test: hostile-shape coercions (size overflow clamp,
# currency prices, RFC 2822 / bare-year / numeric-string dates,
# whitespace URLs, single-object apps/tweaks, case-insensitive format,
# mixed screenshots), top-level dict + BOM files, unreadable-file
# visibility (lastLoadDropped == 1 + reason), CyPwn filter removal
# (CyPwn rows load and stay), damaged rows (create, save preserves,
# relaunch keeps, removeDamagedSource, re-add replaces), and
# diskRawRecordCount(). Same real sources as BruStoresV109HostTest.swift.
# No fixtures needed — loopback server only.
echo "--- BruStoresV112HostTest.swift"
cp BruStoresV112HostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruStoresV112HostTest"; then
        echo "COMPILE FAILED: BruStoresV112HostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/BruStoresV112HostTest"; then
        echo "TEST FAILED: BruStoresV112HostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.1.0 stores test (Worker A): parent-forwards-child proof —
# BrewStoreState.objectWillChange must emit when ANY child store
# mutates (sources add/toggle/refresh/remove, library
# Get-completion + file-import upserts, signed upsert, delete,
# tweaks add/toggle/remove, certificates add/remove), each
# forwarded exactly once (no double-fire), a no-op emitting
# nothing, and the Today regression (toggle moves allApps AND
# emits). Same real sources as BruStoresV112HostTest.swift, plus
# the loopback server (refresh fetch) and one small .ipa fixture
# (make-small-ipa.py, same as V109's fixtures109) via
# BRU_FIXTURES. The disk sections run only when
# Documents/BrewStore does not already exist and delete the tree
# they create; see the test file's header.
echo "--- BruStoresV113HostTest.swift"
FIXTURES113="$WORK/fixtures113"
if [ "$FAIL" -eq 0 ]; then
    if ! mkdir -p "$FIXTURES113" || ! python3 make-small-ipa.py "$FIXTURES113/race.ipa" >/dev/null; then
        echo "FAILED: make-small-ipa.py" >&2
        FAIL=1
    fi
fi
cp BruStoresV113HostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruStoresV113HostTest"; then
        echo "COMPILE FAILED: BruStoresV113HostTest.swift" >&2
        FAIL=1
    elif ! BRU_FIXTURES="$FIXTURES113" "$WORK/BruStoresV113HostTest"; then
        echo "TEST FAILED: BruStoresV113HostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.1.2 .tipa test (Worker A): the central BruInstallablePackage
# helper (accepts ipa/tipa in all case variants, rejects
# non-packages, download naming keeps .tipa, one-place proof),
# APT .tipa -> app, source proof that every logic site routes
# through the helper, .tipa import round-trip (import -> library
# -> relaunch -> reconcile), the open-URL router claiming .tipa /
# .TIPA, reconcile picking up signed .tipa orphans, Get from a
# source whose download URL ends in .tipa (loopback repo + bytes),
# and BruIpaInfo/icon reads on a .tipa file. Same real sources as
# BruStoresV113HostTest.swift. The .tipa fixture is the race.ipa
# bytes under a .tipa name (a .tipa IS an .ipa zip with a
# different name), generated here with make-small-ipa.py into
# $WORK/fixturesTipa and passed via BRU_FIXTURES. The disk
# sections run only when Documents/BrewStore does not already
# exist and delete the tree they create; see the test file's
# header.
echo "--- BruTipaHostTest.swift"
FIXTURESTIPA="$WORK/fixturesTipa"
if [ "$FAIL" -eq 0 ]; then
    if ! mkdir -p "$FIXTURESTIPA" || ! python3 make-small-ipa.py "$FIXTURESTIPA/race.ipa" >/dev/null; then
        echo "FAILED: make-small-ipa.py" >&2
        FAIL=1
    fi
fi
cp BruTipaHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruTipaHostTest"; then
        echo "COMPILE FAILED: BruTipaHostTest.swift" >&2
        FAIL=1
    elif ! BRU_FIXTURES="$FIXTURESTIPA" "$WORK/BruTipaHostTest"; then
        echo "TEST FAILED: BruTipaHostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.1.1 screenshots + descriptions test (Worker A): description
# parsed per format (native JSON, AltStore family, Scarlet, ESign,
# APT), the versionDescription-fallback removal, tolerant decode
# shapes (missing/null/number) + screenshots (missing/null/bad
# element skipped), Codable round-trip, screenshot URL resolution
# (absolute / relative / bad skipped / single string), and the
# v1.0.11-wipe refresh-restore scenario via the real BruSourceStore
# + loopback server (in-memory AND sources.json on disk). Same real
# sources as BruStoresV113HostTest.swift. The disk section runs
# only when Documents/BrewStore does not already exist and deletes
# the tree it creates; see the test file's header.
echo "--- BruScreenshotsDescriptionsHostTest.swift"
cp BruScreenshotsDescriptionsHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruScreenshotsDescriptionsHostTest"; then
        echo "COMPILE FAILED: BruScreenshotsDescriptionsHostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/BruScreenshotsDescriptionsHostTest"; then
        echo "TEST FAILED: BruScreenshotsDescriptionsHostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.1.3 parser test (Worker A): localizedDescription per format
# (native, AltStore, Scarlet, ESign array/object, Feather) preferred
# over "description"; versionDescription never falling back to it
# (top-level or per-version); per-version-only placement filling
# description/screenshots/minOS/category; every minOSVersion and
# category variant; every screenshot shape (AltStore object form,
# mixed arrays, {iphone,ipad} dict, screenshotUrls fallbacks,
# per-version); APT Depends firmware -> minimumOSVersion; and the
# refresh-repopulate proof (v1.0.11-wiped record refilled on all
# four fields, in memory + on disk + across a second refresh).
# Same real sources as BruScreenshotsDescriptionsHostTest.swift.
# The disk section runs only when Documents/BrewStore does not
# already exist and deletes the tree it creates; see the test
# file's header.
echo "--- BruParserV113HostTest.swift"
cp BruParserV113HostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruParserV113HostTest"; then
        echo "COMPILE FAILED: BruParserV113HostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/BruParserV113HostTest"; then
        echo "TEST FAILED: BruParserV113HostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.1.6 screenshotURLs test: the CyPwn proof shape (live apps, as
# published) + "screenshotURLs" in every parse path (native,
# AltStore, Scarlet, ESign flat) and every value shape (objects
# with imageURL/url, mixed arrays, {iphone,ipad} dict incl.
# capitalised device keys, single string, bad skipped, relative
# resolved), per-version placement, precedence (screenshots wins),
# defensive aliases (screenshot, screenshotsURL,
# ipad/iphoneScreenshotURLs), no-invention for the AppTesters
# shape, spaced URLs percent-encoded (never dropped, never
# double-encoded), and refresh refill per new shape (AltStore +
# native, in memory + on disk + second refresh). Same real sources
# as BruScreenshotsDescriptionsHostTest.swift. The disk section
# runs only when Documents/BrewStore does not already exist and
# deletes the tree it creates; see the test file's header.
echo "--- BruScreenshotsV116HostTest.swift"
cp BruScreenshotsV116HostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruScreenshotsV116HostTest"; then
        echo "COMPILE FAILED: BruScreenshotsV116HostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/BruScreenshotsV116HostTest"; then
        echo "TEST FAILED: BruScreenshotsV116HostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.1.0 dialog-dismissal test (Worker C): the Apps-tab "App
# options" confirmationDialog + all 17 `.constant(x != nil)`
# presentations now use real nil-on-dismiss Bindings. State
# semantics against the real BruLibraryApp + source proof that
# the production files use the pattern. Same sources as
# BruJITHostTest.swift (COMMON_SOURCES).
run_test BruAppsDialogHostTest.swift \
    "$COMMON_SOURCES"

# v1.1.6: the Settings → Diagnostics screen is REMOVED (Devon,
# 2026-12-06) — BruDiagnostics.swift / BruDiagnosticsView.swift
# and the three Diagnostics host tests are deleted with it. The
# store disk APIs the tests also covered (diskSources(),
# diskRawRecordCount(), lastLoadDropped) stay and are covered by
# BruStoresV111HostTest / BruStoresV112HostTest.

# File-picker test (v1.0.7): the REAL BrewScopedFile.swift +
# BrewPickerIdentity.swift (both Foundation-only, no SwiftUI/Combine
# needed). run_test links the stub objects anyway.
run_test BruFilePickerHostTest.swift \
    "$ROOT/Shared/BrewScopedFile.swift $ROOT/Shared/BrewPickerIdentity.swift LinuxURLScopeStub.swift"

# Signing-options test (v1.0.8): Mach-O SDK patch ON vs OFF read back
# from synthetic thin/fat binaries, ElleKit swap decision table,
# dynamicProtection removal decode, empty unappliedOptions.
run_test BruSigningOptionsV108HostTest.swift \
    "$COMMON_SOURCES \
     $ROOT/Signing/BrewMachOPatch.swift $ROOT/Signing/BrewMachOReader.swift \
     $ROOT/Signing/BrewBundledTweaks.swift"

# UTType test (v1.0.8): imported-type mapping invariants + the repo
# Info.plist declarations match (read from ../Info.plist when run
# from host-tests/).
run_test BruUTTypeHostTest.swift \
    "$ROOT/Shared/BruUTTypeDeclarations.swift"

# JIT pairing-import test (v1.1.7): the shared 3-step picker-type
# resolver (real BruUTTypeDeclarations.swift, stand-in type) +
# pairing-picker declarations + source proof the Settings JIT
# section has two separate Import/Export Label button rows, flips
# the Present/Missing row from disk before the probe-bound
# refresh, and reports copy vs install failure separately; the
# signing sheet uses the same shared resolver. SwiftUI views
# cannot compile on the Linux host, so the view half is source
# proof only — see the test file's header.
run_test BruJITPairingImportHostTest.swift \
    "$ROOT/Shared/BruUTTypeDeclarations.swift"

# Toolbar test (v1.1.4): the Sources-tab toolbar "Add Source" button
# uses a Label forcing .labelStyle(.titleAndIcon) with a red-plus
# icon closure; the empty-state button is untouched; version bump
# 1.1.4 build 18 in all three places. Source proof only — SwiftUI
# views cannot compile on the Linux host.
run_test BruToolbarAddSourceHostTest.swift \
    "$COMMON_SOURCES"

# App-row tap test (v1.2.0): the Apps-tab row Button carries a
# Rectangle content shape so the whole row (icon, title, subtitle,
# pills, chevron, empty space) opens the Sign/Edit dialog; the
# Button + .plain style + actionApp dialog binding + long-press
# contextMenu are unchanged; one row builder serves signed and
# unsigned rows. Source proof only — SwiftUI views cannot compile
# on the Linux host.
run_test BruAppRowTapHostTest.swift \
    "$COMMON_SOURCES"

# Self-update test (v1.3.0): the REAL BrewSelfUpdate.swift
# (Foundation-only — release decode, version compare, check-result
# mapping, trigger detection, countdown state machine, button
# pre-flight) + source proof for the UIKit halves (countdown
# presenter + suspend, installer hook ordering, launch-check
# wiring, no auto-download from the popup, Settings flow). The
# UIKit presenter file is NOT compiled here — the host UIKit stub
# is UIImage-only.
run_test BruSelfUpdateHostTest.swift \
    "$COMMON_SOURCES $ROOT/Sources/BrewSelfUpdate.swift"

# Orientation test (v1.3.0): iPhone portrait-only, iPad portrait
# + landscape left + landscape right, no upside-down — parsed
# from the source Info.plist AND from the DELIVERED IPA's
# Info.plist (unzip -p + PropertyListSerialization). Foundation-
# only, no app sources. ORDERING: this test needs the delivered
# IPA (~/workspace/your_files/BrewStore-<version>.ipa, or $BRU_IPA),
# so run the suite AFTER the ipeddle build + repackage step —
# the test fails loudly if the IPA is missing (see its header).
run_test BruOrientationHostTest.swift \
    ""

# Signed Apps Share test (v1.1.5, Worker B): zero ShareLink inside
# any .swipeActions anywhere under Sources/BrewStore/ (tree-wide
# grep from the test), BrewSignedAppsView presents BruActivityView
# via .sheet(item:) with the existence gate (signedAppExists /
# shareURL) + the missing-file alert (Delete + Cancel), the Delete
# swipe action untouched, and the audited ShareLinks (AppsView
# context menu, SigningFlowView normal button) unchanged. Source
# proof only — SwiftUI views cannot compile on the Linux host.
run_test BruSignedAppsShareHostTest.swift \
    "$COMMON_SOURCES"

# Signed Apps Share store test (v1.1.5, Worker A): the store-side
# share gate — signedAppExists / shareURL(for:) — missing file →
# nil (alert path), present file → exact Signed/<signedFileName>
# URL with the .ipa/.tipa extension kept, directory-at-path
# rejected, live gate across an external delete, relaunch
# persistence, and signedAppURL unchanged for existing callers;
# plus source proof the real store carries the gate. Same
# sources as the stores tests (COMMON_SOURCES +
# BruStoresStubs.swift, which mirrors the real store — the real
# store imports Security and never compiles on Linux) with the
# Combine object linked. The disk section runs only when
# Documents/BrewStore does not already exist and deletes the
# tree it creates; see the test file's header.
echo "--- BruSignedAppsShareStoreHostTest.swift"
cp BruSignedAppsShareStoreHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    # shellcheck disable=SC2086
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            $COMMON_SOURCES \
            BruStoresStubs.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruSignedAppsShareStoreHostTest"; then
        echo "COMPILE FAILED: BruSignedAppsShareStoreHostTest.swift" >&2
        FAIL=1
    elif ! "$WORK/BruSignedAppsShareStoreHostTest"; then
        echo "TEST FAILED: BruSignedAppsShareStoreHostTest.swift" >&2
        FAIL=1
    fi
fi

# v1.3.1 build 31 updates test: numeric version comparison
# (1.10 > 1.9, 2.0 > 1.9.9, 1.0 == 1.0.0, unparseable versions),
# updates detection (newer only, same/older/installed-newer/no
# match/no download URL never listed, newest listing wins),
# the paid-app gate (already purchased updates free), the record
# swap (same record in place, version bumped, unsigned, expiry
# cleared, tweaks + signing options carried over, old file
# deleted from Apps/ or Signed/, failed update leaves the old
# version), the Update All outcome report, .tipa == .ipa, and
# source proof the Apps tab wires the Updates section. Same real
# sources as BruStoresV113HostTest.swift plus BruAppUpdates.swift.
# Two fixtures: race.ipa (v1.0) and update-v2.ipa (v2.0, same
# bundle ID) from make-small-ipa.py's new version argument. The
# disk section runs only when Documents/BrewStore does not already
# exist and deletes the tree it creates; see the test file's
# header. BRU_REPO is passed so the §6 source-proof reads can
# find the tree.
echo "--- BruAppUpdatesHostTest.swift"
FIXTURESUPD="$WORK/fixturesUpdates"
if [ "$FAIL" -eq 0 ]; then
    if ! mkdir -p "$FIXTURESUPD" \
            || ! python3 make-small-ipa.py "$FIXTURESUPD/race.ipa" >/dev/null \
            || ! python3 make-small-ipa.py "$FIXTURESUPD/update-v2.ipa" "2.0" >/dev/null; then
        echo "FAILED: make-small-ipa.py" >&2
        FAIL=1
    fi
fi
cp BruAppUpdatesHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruAppUpdatesHostTest"; then
        echo "COMPILE FAILED: BruAppUpdatesHostTest.swift" >&2
        FAIL=1
    elif ! BRU_FIXTURES="$FIXTURESUPD" BRU_REPO="$(pwd)/.." "$WORK/BruAppUpdatesHostTest"; then
        echo "TEST FAILED: BruAppUpdatesHostTest.swift" >&2
        FAIL=1
    fi
fi

# Boot-lag + refresh-wheel test (v1.3.2 build 36; build 37
# moved the wheel to the Sources tab icon — §5 geometry +
# §4 placement proof): the REAL BruSourceStore — BruRefreshActivity state machine, cached
# catalogue, fast-path load + damaged fallback, per-source
# save-encode cache, batched refresh save, bounded refresh
# concurrency, isRefreshing wheel against loopback sources.
# Same real sources as BruStoresHostTest.swift.
echo "--- BruBootLagHostTest.swift"
cp BruBootLagHostTest.swift "$WORK/main.swift"
if [ "$FAIL" -eq 0 ]; then
    if ! "$SWIFTC" -O -I "$WORK" -I "$CZLIB_WORK" \
            "$ROOT/BrewModels.swift" \
            "$ROOT/Signing/BrewSigningModels.swift" \
            "$ROOT/Signing/BrewSigningOptions.swift" \
            "$ROOT/Signing/ZipArchive.swift" "$ROOT/Signing/ZipInflate.swift" \
            "$ROOT/Sources/BrewDownloader.swift" \
            "$ROOT/Sources/BrewPayment.swift" \
            "$ROOT/Sources/BrewSourceParser.swift" \
            "$ROOT/Sources/BrewAPTParser.swift" \
            "$ROOT/Sources/BrewURLCodes.swift" \
            "$ROOT/Sources/BrewStores.swift" \
            "$ROOT/Sources/BruAppUpdates.swift" \
            "$ROOT/Sources/BrewSelfUpdate.swift" \
            "$ROOT/Shared/BrewScopedFile.swift" \
            "$ROOT/Shared/BruTabRefreshSpinner.swift" \
            BruStoresStubs.swift LoopbackTestServer.swift \
            "$WORK/main.swift" "$WORK/SwiftUI.o" "$WORK/UIKit.o" "$WORK/Combine.o" "$WORK/czlib.o" -lz \
            -o "$WORK/BruBootLagHostTest"; then
        echo "COMPILE FAILED: BruBootLagHostTest.swift" >&2
        FAIL=1
    elif ! BRU_REPO="$(pwd)/.." "$WORK/BruBootLagHostTest"; then
        echo "TEST FAILED: BruBootLagHostTest.swift" >&2
        FAIL=1
    fi
fi

if [ "$FAIL" -ne 0 ]; then
    echo "HOST TESTS: FAILURES" >&2
    exit 1
fi
echo "HOST TESTS: ALL PASSED"

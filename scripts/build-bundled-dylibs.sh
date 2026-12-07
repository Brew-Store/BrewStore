#!/bin/bash
# build-bundled-dylibs.sh — BrewStore v1.0.8
#
# Builds the two bundled helper dylibs that the signing pipeline injects
# into OTHER apps (see Sources/BrewStore/Signing/BrewTweakHandler.swift)
# and places them in Sources/BrewStore/Signing/BundledTweaks/, which
# Package.swift ships as a bundle resource.
#
#   FilePickerFix.dylib      — Feather/RyukSign's picker fix (GPL-3.0) +
#                              BrewStore's host-identity half. Built from
#                              Sources/BrewStore/FilePickerFix/FilePickerFix.m
#                              + HostIdentityFix.m + scripts/BundledDylibEntry.m
#                              (constructor entry — see that file).
#   SandboxEscapeBlock.dylib — Feather/RyukSign's sandbox-escape guard
#                              (GPL-3.0), built verbatim from the Feather
#                              clone at
#                              ~/workspace/feather-plus/ryuksign-upstream/
#                              Tweaks/SandboxEscapeBlock/SandboxEscapeBlock.m
#
# Toolchain: the ipeddle clang (compile) + the darwin-tools ld64.lld
# (link). The Swift toolchain's own lld cannot link for iOS
# ("This version of lld does not support linking for platform iOS"),
# and the host /usr/bin/ld is an ELF linker — both fail. The
# darwin-tools linker still prints that warning but produces a valid
# arm64 Mach-O dylib.
#
# The dylibs ship UNSIGNED: no codesign/ldid exists on this Linux host.
# That is fine by design — the signer re-signs everything it injects
# when the target app is signed (zsign / built-in Swift signer), and
# BrewStore's own sideload signing signs the bundle resources too.
#
# Usage (from the repo root):
#   ./scripts/build-bundled-dylibs.sh
# Prints sha256 checksums at the end — record them in
# Sources/BrewStore/Signing/BundledTweaks/VENDORED-FROM.txt and in
# BUILD-NOTES.md (v1.0.8) whenever the dylibs are rebuilt.
#
# Sources (Feather's own build commands, from
# RyukSign.xcodeproj/project.pbxproj "Build FilePickerFix" /
# "Build SandboxEscapeBlock" shell-script phases — target ios14.0,
# -install_name @executable_path/Frameworks/<name>.dylib):
#   xcrun --sdk iphoneos clang -dynamiclib -fobjc-arc -Os \
#       -target arm64-apple-ios14.0 -framework Foundation -framework UIKit \
#       -install_name @executable_path/Frameworks/FilePickerFix.dylib \
#       -o FilePickerFix.dylib Tweaks/FilePickerFix/FilePickerFix.m
#   xcrun --sdk iphoneos clang -dynamiclib -Os \
#       -target arm64-apple-ios14.0 \
#       -install_name @executable_path/Frameworks/SandboxEscapeBlock.dylib \
#       -o SandboxEscapeBlock.dylib Tweaks/SandboxEscapeBlock/SandboxEscapeBlock.m
# The only deliberate differences here: clang -c + darwin-tools ld64.lld
# (no Xcode on Linux), -undefined dynamic_lookup on SandboxEscapeBlock
# (see below), and the FilePickerFix dylib additionally links
# HostIdentityFix.m + BundledDylibEntry.m + Security.framework.
set -eu
cd "$(dirname "$0")/.."

IPEDDLE_HOME="${IPEDDLE_HOME:-$HOME/.local/share/ipeddle}"
FEATHER_UPSTREAM="${FEATHER_UPSTREAM:-$HOME/workspace/feather-plus/ryuksign-upstream}"
CLANG="$IPEDDLE_HOME/toolchains/swift-6.4.1/usr/bin/clang"
LD64="$IPEDDLE_HOME/toolchains/darwin-tools-1.1.0/ld64.lld"
SDK="$IPEDDLE_HOME/sdk/iPhoneOS18.6.sdk"
OBJDUMP="$IPEDDLE_HOME/toolchains/swift-6.4.1/usr/bin/llvm-objdump"
NM="$IPEDDLE_HOME/toolchains/swift-6.4.1/usr/bin/llvm-nm"

for tool in "$CLANG" "$LD64" "$OBJDUMP" "$NM"; do
    [ -x "$tool" ] || { echo "missing tool: $tool (run ipeddle setup?)" >&2; exit 1; }
done
[ -d "$SDK" ] || { echo "missing iOS SDK: $SDK" >&2; exit 1; }
[ -f "$FEATHER_UPSTREAM/Tweaks/SandboxEscapeBlock/SandboxEscapeBlock.m" ] \
    || { echo "missing Feather clone: $FEATHER_UPSTREAM" >&2; exit 1; }

OUT="Sources/BrewStore/Signing/BundledTweaks"
WORK="$(mktemp -d /tmp/brew-bundled-dylibs.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

# --- FilePickerFix.dylib ---
# Feather's command, plus HostIdentityFix.m (BrewStore's own host-identity
# half — the v1.0.7 F1 fix, which a signed app needs just as much as
# BrewStore itself does), BundledDylibEntry.m (constructor), and
# Security.framework (SecTask, used by HostIdentityFix.m).
"$CLANG" -c -fobjc-arc -Os -target arm64-apple-ios14.0 -isysroot "$SDK" \
    -Wno-deprecated-declarations \
    -ISources/BrewStore/FilePickerFix/include \
    -o "$WORK/FilePickerFix.o" Sources/BrewStore/FilePickerFix/FilePickerFix.m
"$CLANG" -c -fobjc-arc -Os -target arm64-apple-ios14.0 -isysroot "$SDK" \
    -Wno-deprecated-declarations \
    -ISources/BrewStore/FilePickerFix/include \
    -o "$WORK/HostIdentityFix.o" Sources/BrewStore/FilePickerFix/HostIdentityFix.m
"$CLANG" -c -fobjc-arc -Os -target arm64-apple-ios14.0 -isysroot "$SDK" \
    -Wno-deprecated-declarations \
    -ISources/BrewStore/FilePickerFix/include \
    -o "$WORK/BundledDylibEntry.o" scripts/BundledDylibEntry.m
"$LD64" -dylib -arch arm64 -platform_version ios 14.0 18.6 -syslibroot "$SDK" \
    -dylib_install_name @executable_path/Frameworks/FilePickerFix.dylib \
    -o "$OUT/FilePickerFix.dylib" \
    "$WORK/FilePickerFix.o" "$WORK/HostIdentityFix.o" "$WORK/BundledDylibEntry.o" \
    -framework Foundation -framework UIKit -framework Security -lSystem

# --- SandboxEscapeBlock.dylib ---
# Feather's command verbatim (no frameworks). One deliberate addition:
# -undefined dynamic_lookup. SandboxEscapeBlock.m interposes the private
# libsystem symbol container_query_operation_set_part_domain, which is
# absent from the trimmed ipeddle SDK (no .tbd declares it), so a strict
# link fails with "undefined symbol". On a real Mac with the full Xcode
# SDK the symbol links normally. dynamic_lookup leaves it to be resolved
# at runtime on device, where libsystem_containermanager is loaded by any
# process that uses container queries; the other interposes (symlink /
# rename / clonefile) are plain libSystem and unaffected. If the symbol
# is absent at runtime the lookup yields NULL and that one interpose is
# never called (container queries are not in use in that process anyway).
"$CLANG" -c -Os -target arm64-apple-ios14.0 -isysroot "$SDK" \
    -Wno-deprecated-declarations \
    -o "$WORK/SandboxEscapeBlock.o" \
    "$FEATHER_UPSTREAM/Tweaks/SandboxEscapeBlock/SandboxEscapeBlock.m"
"$LD64" -dylib -arch arm64 -platform_version ios 14.0 18.6 -syslibroot "$SDK" \
    -undefined dynamic_lookup \
    -dylib_install_name @executable_path/Frameworks/SandboxEscapeBlock.dylib \
    -o "$OUT/SandboxEscapeBlock.dylib" \
    "$WORK/SandboxEscapeBlock.o" -lSystem

# --- Verify ---
for dylib in FilePickerFix SandboxEscapeBlock; do
    echo "--- $dylib.dylib"
    "$OBJDUMP" --macho --dylibs-used "$OUT/$dylib.dylib"
    "$NM" -u "$OUT/$dylib.dylib" | head -8
done
echo "--- checksums (record in VENDORED-FROM.txt + BUILD-NOTES.md)"
sha256sum "$OUT/FilePickerFix.dylib" "$OUT/SandboxEscapeBlock.dylib"

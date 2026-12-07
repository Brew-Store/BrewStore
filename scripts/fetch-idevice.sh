#!/bin/sh
# Fetches the libimobiledevice FFI static library for IDeviceKit.
#
# The 188 MB libidevice_ffi.a cannot live in this git repo (GitHub blocks
# files over 100 MB), so it is fetched from upstream on first checkout and
# is git-ignored. Everything else in the xcframework (Headers, Info.plist
# template) is committed.
#
# Upstream: jkcoxson/idevice v0.1.68
#   https://github.com/jkcoxson/idevice/releases/download/v0.1.68/idevice-xcframework-v0.1.68.zip
#   sha256 c9eccdd1942de756d746a2569d93302774ab0eff1cff314ec8118f768b3d8dc7
#
# Usage: ./scripts/fetch-idevice.sh
# Requires: curl (or wget), python3, shasum/sha256sum.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Dependencies/IDeviceKit/IDevice.xcframework"
TEMPLATE="$ROOT/Dependencies/IDeviceKit/IDevice.xcframework-Info.plist"
URL="https://github.com/jkcoxson/idevice/releases/download/v0.1.68/idevice-xcframework-v0.1.68.zip"
ZIP_SHA="c9eccdd1942de756d746a2569d93302774ab0eff1cff314ec8118f768b3d8dc7"
A_SHA="3dbb27b7f772a6d1d65ec509f05573c9337aa9f7621e8aa1db14f693329ca0cc"

if [ -f "$DEST/ios-arm64/libidevice_ffi.a" ]; then
    echo "libidevice_ffi.a already present — nothing to do."
    exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
ZIP="$TMP/idevice.zip"

echo "Downloading $URL ..."
if command -v curl >/dev/null 2>&1; then
    curl -L --fail -o "$ZIP" "$URL"
else
    wget -O "$ZIP" "$URL"
fi

echo "Verifying zip checksum ..."
if command -v sha256sum >/dev/null 2>&1; then
    GOT="$(sha256sum "$ZIP" | cut -d' ' -f1)"
else
    GOT="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
fi
if [ "$GOT" != "$ZIP_SHA" ]; then
    echo "ERROR: zip sha256 mismatch: got $GOT, want $ZIP_SHA" >&2
    exit 1
fi

echo "Extracting ios-arm64 slice ..."
python3 - "$ZIP" "$DEST" <<'PYEOF'
import sys, zipfile
zip_path, dest = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(zip_path) as z:
    names = z.namelist()
    # Find the ios-arm64 static library inside the upstream xcframework.
    lib = [n for n in names if n.endswith("ios-arm64/libidevice_ffi.a")]
    if not lib:
        print("ERROR: no ios-arm64/libidevice_ffi.a in zip; entries:", file=sys.stderr)
        for n in names[:30]:
            print("  ", n, file=sys.stderr)
        sys.exit(1)
    prefix = lib[0][: -len("ios-arm64/libidevice_ffi.a")]
    import os
    os.makedirs(os.path.join(dest, "ios-arm64"), exist_ok=True)
    z.extract(lib[0], dest)
    # Move it into place (extract keeps the zip's directory prefix).
    import shutil
    src = os.path.join(dest, lib[0])
    shutil.move(src, os.path.join(dest, "ios-arm64", "libidevice_ffi.a"))
    # Headers, if the zip carries them.
    headers = [n for n in names if n.startswith(prefix + "ios-arm64/Headers/") and not n.endswith("/")]
    for h in headers:
        rel = h[len(prefix):]
        target = os.path.join(dest, rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "wb") as f:
            f.write(z.read(h))
    print("extracted", lib[0], "and", len(headers), "header files")
PYEOF

echo "Installing vendored Info.plist (ios-arm64 slice only) ..."
cp "$TEMPLATE" "$DEST/Info.plist"

echo "Verifying extracted library checksum ..."
if command -v sha256sum >/dev/null 2>&1; then
    GOT_A="$(sha256sum "$DEST/ios-arm64/libidevice_ffi.a" | cut -d' ' -f1)"
else
    GOT_A="$(shasum -a 256 "$DEST/ios-arm64/libidevice_ffi.a" | cut -d' ' -f1)"
fi
if [ "$GOT_A" != "$A_SHA" ]; then
    echo "ERROR: libidevice_ffi.a sha256 mismatch: got $GOT_A, want $A_SHA" >&2
    exit 1
fi

echo "Done: $DEST/ios-arm64/libidevice_ffi.a ready."

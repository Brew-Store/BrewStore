#!/usr/bin/env python3
"""Generate ONE small .ipa fixture for BruStoresV109HostTest.swift.

Usage: python3 make-small-ipa.py <output-path> [version]

Writes a minimal IPA: Payload/RaceApp.app/Info.plist
(CFBundleDisplayName / CFBundleIdentifier /
CFBundleShortVersionString + CFBundleIconFiles ["AppIcon60x60"])
plus AppIcon60x60@2x.png (a tiny valid PNG). Small enough that
importIPA copies it in milliseconds — the v1.0.9 race test slows
the reconcile scan down with many copies of it instead.

The optional version (default "1.0") lets the v1.3.1 build 31
updates test generate a second fixture of the SAME app at a
newer version (com.test.raceapp 2.0) for the record-swap test.
"""
import struct
import sys
import zlib

LE16 = lambda v: struct.pack("<H", v)
LE32 = lambda v: struct.pack("<I", v)

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"
ICON = PNG_MAGIC + b"ICON-2X-" + b"A" * 100

VERSION = sys.argv[2] if len(sys.argv) > 2 else "1.0"

PLIST = ("""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDisplayName</key><string>Race App</string>
<key>CFBundleName</key><string>Race App</string>
<key>CFBundleIdentifier</key><string>com.test.raceapp</string>
<key>CFBundleShortVersionString</key><string>%s</string>
<key>CFBundleIconFiles</key><array><string>AppIcon60x60</string></array>
</dict></plist>
""" % VERSION).encode("utf-8")


def deflate_raw(data):
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress(data) + c.flush()


def write_zip(path, entries):
    """entries: list of (name, bytes, deflated: bool). Minimal writer:
    local headers + central directory, no data descriptors, no ZIP64."""
    out = open(path, "wb")
    central = []
    for name, data, deflated in entries:
        payload = deflate_raw(data) if deflated else data
        method = 8 if deflated else 0
        crc = zlib.crc32(data) & 0xFFFFFFFF
        offset = out.tell()
        nb = name.encode("utf-8")
        out.write(b"PK\x03\x04" + LE16(20) + LE16(0) + LE16(method)
                  + LE16(0) + LE16(0) + LE32(crc) + LE32(len(payload))
                  + LE32(len(data)) + LE16(len(nb)) + LE16(0) + nb + payload)
        central.append((name, method, crc, len(payload), len(data), offset))
    cd_start = out.tell()
    for name, method, crc, csize, usize, offset in central:
        nb = name.encode("utf-8")
        out.write(b"PK\x01\x02" + LE16(20) + LE16(20) + LE16(0) + LE16(method)
                  + LE16(0) + LE16(0) + LE32(crc) + LE32(csize)
                  + LE32(usize) + LE16(len(nb)) + LE16(0) + LE16(0)
                  + LE16(0) + LE16(0) + LE32(0) + LE32(offset) + nb)
    cd_size = out.tell() - cd_start
    out.write(b"PK\x05\x06" + LE16(0) + LE16(0) + LE16(len(central))
              + LE16(len(central)) + LE32(cd_size) + LE32(cd_start) + LE16(0))
    out.close()


if __name__ == "__main__":
    write_zip(sys.argv[1], [
        ("Payload/RaceApp.app/Info.plist", PLIST, True),
        ("Payload/RaceApp.app/AppIcon60x60@2x.png", ICON, False),
    ])
    print("wrote", sys.argv[1])

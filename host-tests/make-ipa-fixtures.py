#!/usr/bin/env python3
"""Generate .ipa fixtures for BruIpaInfoHostTest.swift.

Usage: python3 make-ipa-fixtures.py <output-dir>

Writes seven small fixtures plus two big ones (~180 MB total, streamed
to disk in 1 MB chunks so RAM stays small):

  pref.ipa               Info.plist (DEFLATED) with CFBundleIconFiles
                         ["AppIcon60x60"], AppIcon60x60@2x.png +
                         @3x.png (distinct bytes) + AppIcon76x76@2x.png.
                         -> iconData must return exactly the @2x bytes.
  pref-noiconfiles.ipa   Same icons, plist with NO CFBundleIconFiles key.
                         -> rule (b) AppIcon60x60@2x wins over @3x.
  caronly.ipa            Assets.car only, no AppIcon PNG; plist names
                         AppIcon60x60 in CFBundleIconFiles anyway.
                         -> iconData must be nil.
  big.ipa                60 MB stored blob + plist + @2x/@3x icons.
                         -> fast reader must return correct info +
                         @2x icon well under 10 s.
  total120.ipa           3 x 40 MB stored blobs + plist + @2x icon.
                         -> 120 MB total; the old strict 50/100 MB
                         limits would have failed this (v1.0.1
                         regression: the .ipa limits path must hold).
  zip64.ipa              Small app with a ZIP64 EOCD record + locator
                         and ZIP64 extra fields on every central entry.
                         -> fast reader must handle ZIP64.
  descriptor.ipa         Plist + icons written with data descriptors
                         (flag bit 3: local sizes zero).
                         -> central-directory sizes are authoritative.

The zip writer here is deliberately minimal (stored / raw-deflate,
optional data descriptor, optional ZIP64 EOCD + extra fields) so the
fixtures exercise exactly the shapes the Swift reader must handle.
"""

import os
import struct
import sys
import zlib

LE16 = lambda v: struct.pack("<H", v)
LE32 = lambda v: struct.pack("<I", v)
LE64 = lambda v: struct.pack("<Q", v)

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"
ICON_2X = PNG_MAGIC + b"ICON-2X-" + b"A" * 100
ICON_3X = PNG_MAGIC + b"ICON-3X-" + b"B" * 100
ICON_76 = PNG_MAGIC + b"ICON-76-" + b"C" * 100
ASSETS_CAR = b"Assets.car fake content " + b"D" * 200


def plist_bytes(display, bundle, version, icon_files=None):
    icons = ""
    if icon_files is not None:
        items = "".join("<string>%s</string>" % n for n in icon_files)
        icons = "<key>CFBundleIconFiles</key><array>%s</array>" % items
    return ("""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDisplayName</key><string>%s</string>
<key>CFBundleName</key><string>%s</string>
<key>CFBundleIdentifier</key><string>%s</string>
<key>CFBundleShortVersionString</key><string>%s</string>
%s
</dict></plist>
""" % (display, display, bundle, version, icons)).encode("utf-8")


def deflate_raw(data):
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress(data) + c.flush()


class ZipBuilder:
    """Minimal streaming zip writer: stored / raw-deflate, optional
    data descriptor (flag bit 3) and optional ZIP64 EOCD + extra fields."""

    def __init__(self, path, zip64_eocd=False):
        self.f = open(path, "wb")
        self.entries = []  # (name, method, flags, crc, comp, uncomp, offset, zip64_extra)
        self.zip64_eocd = zip64_eocd

    def add_bytes(self, name, data, method=0, descriptor=False, zip64_extra=False):
        if method == 8:
            payload = deflate_raw(data)
        else:
            payload = data
        crc = zlib.crc32(data) & 0xFFFFFFFF
        flags = 0x08 if descriptor else 0
        version = 45 if zip64_extra else 20
        name_b = name.encode("utf-8")
        offset = self.f.tell()
        if descriptor:
            # Local sizes zero; the real values follow the data.
            header = (LE32(0x04034B50) + LE16(version) + LE16(flags) + LE16(method)
                      + LE16(0) + LE16(0) + LE32(0) + LE32(0) + LE32(0)
                      + LE16(len(name_b)) + LE16(0) + name_b)
        else:
            header = (LE32(0x04034B50) + LE16(version) + LE16(flags) + LE16(method)
                      + LE16(0) + LE16(0) + LE32(crc) + LE32(len(payload)) + LE32(len(data))
                      + LE16(len(name_b)) + LE16(0) + name_b)
        self.f.write(header)
        self.f.write(payload)
        if descriptor:
            self.f.write(LE32(0x08074B50) + LE32(crc) + LE32(len(payload)) + LE32(len(data)))
        self.entries.append((name, method, flags, crc, len(payload), len(data), offset, zip64_extra))

    def add_blob(self, name, size, byte):
        """A stored blob of `size` copies of `byte`, streamed in 1 MB
        chunks (no big allocation). CRC is computed in a first pass."""
        chunk = bytes([byte]) * (1024 * 1024)
        crc = 0
        remaining = size
        while remaining > 0:
            n = min(len(chunk), remaining)
            crc = zlib.crc32(chunk[:n], crc)
            remaining -= n
        crc &= 0xFFFFFFFF
        name_b = name.encode("utf-8")
        offset = self.f.tell()
        self.f.write(LE32(0x04034B50) + LE16(20) + LE16(0) + LE16(0)
                     + LE16(0) + LE16(0) + LE32(crc) + LE32(size) + LE32(size)
                     + LE16(len(name_b)) + LE16(0) + name_b)
        remaining = size
        while remaining > 0:
            n = min(len(chunk), remaining)
            self.f.write(chunk[:n])
            remaining -= n
        self.entries.append((name, 0, 0, crc, size, size, offset, False))

    def close(self):
        cd_offset = self.f.tell()
        for (name, method, flags, crc, comp, uncomp, offset, zip64_extra) in self.entries:
            name_b = name.encode("utf-8")
            extra = b""
            c_comp, c_uncomp, c_off = comp, uncomp, offset
            if zip64_extra:
                extra = LE16(0x0001) + LE16(24) + LE64(uncomp) + LE64(comp) + LE64(offset)
                c_comp = c_uncomp = c_off = 0xFFFFFFFF
            self.f.write(LE32(0x02014B50) + LE16(20) + LE16(45 if zip64_extra else 20)
                         + LE16(flags) + LE16(method) + LE16(0) + LE16(0)
                         + LE32(crc) + LE32(c_comp) + LE32(c_uncomp)
                         + LE16(len(name_b)) + LE16(len(extra)) + LE16(0)
                         + LE16(0) + LE16(0) + LE32(0) + LE32(c_off)
                         + name_b + extra)
        cd_size = self.f.tell() - cd_offset
        n = len(self.entries)
        if self.zip64_eocd:
            z64_offset = self.f.tell()
            self.f.write(LE32(0x06064B50) + LE64(44) + LE16(45) + LE16(45)
                         + LE32(0) + LE32(0) + LE64(n) + LE64(n)
                         + LE64(cd_size) + LE64(cd_offset))
            self.f.write(LE32(0x07064B50) + LE32(0) + LE64(z64_offset) + LE32(1))
            self.f.write(LE32(0x06054B50) + LE16(0) + LE16(0) + LE16(0xFFFF) + LE16(0xFFFF)
                         + LE32(0xFFFFFFFF) + LE32(0xFFFFFFFF) + LE16(0))
        else:
            self.f.write(LE32(0x06054B50) + LE16(0) + LE16(0) + LE16(n) + LE16(n)
                         + LE32(cd_size) + LE32(cd_offset) + LE16(0))
        self.f.close()


def build(outdir):
    os.makedirs(outdir, exist_ok=True)

    # (a) icon preference: CFBundleIconFiles names AppIcon60x60, both
    # @2x and @3x present, plus a 76pt icon. Plist is DEFLATED.
    z = ZipBuilder(os.path.join(outdir, "pref.ipa"))
    z.add_bytes("Payload/Pref.app/Info.plist",
                plist_bytes("Pref App", "com.example.pref", "1.2.3", ["AppIcon60x60"]),
                method=8)
    z.add_bytes("Payload/Pref.app/AppIcon60x60@2x.png", ICON_2X)
    z.add_bytes("Payload/Pref.app/AppIcon60x60@3x.png", ICON_3X)
    z.add_bytes("Payload/Pref.app/AppIcon76x76@2x.png", ICON_76)
    z.add_bytes("Payload/Pref.app/Pref", b"tiny executable")
    z.close()

    # Rule (b): no CFBundleIconFiles at all; @2x must still beat @3x.
    z = ZipBuilder(os.path.join(outdir, "pref-noiconfiles.ipa"))
    z.add_bytes("Payload/Pref.app/Info.plist",
                plist_bytes("Pref App", "com.example.pref", "1.2.3"))
    z.add_bytes("Payload/Pref.app/AppIcon60x60@2x.png", ICON_2X)
    z.add_bytes("Payload/Pref.app/AppIcon60x60@3x.png", ICON_3X)
    z.close()

    # (b) Assets.car only: plist names an icon that does not exist.
    z = ZipBuilder(os.path.join(outdir, "caronly.ipa"))
    z.add_bytes("Payload/Car.app/Info.plist",
                plist_bytes("Car Only", "com.example.caronly", "0.9", ["AppIcon60x60"]))
    z.add_bytes("Payload/Car.app/Assets.car", ASSETS_CAR)
    z.add_bytes("Payload/Car.app/Car", b"tiny executable")
    z.close()

    # (c) 60 MB stored blob + plist + icons.
    z = ZipBuilder(os.path.join(outdir, "big.ipa"))
    z.add_bytes("Payload/Big.app/Info.plist",
                plist_bytes("Big App", "com.example.big", "2.0", ["AppIcon60x60"]))
    z.add_bytes("Payload/Big.app/AppIcon60x60@2x.png", ICON_2X)
    z.add_bytes("Payload/Big.app/AppIcon60x60@3x.png", ICON_3X)
    z.add_blob("Payload/Big.app/Big", 60_000_000, 0xAB)
    z.close()

    # (d) 120 MB total: 3 x 40 MB stored blobs.
    z = ZipBuilder(os.path.join(outdir, "total120.ipa"))
    z.add_bytes("Payload/Big.app/Info.plist",
                plist_bytes("Big App", "com.example.big", "2.0", ["AppIcon60x60"]))
    z.add_bytes("Payload/Big.app/AppIcon60x60@2x.png", ICON_2X)
    z.add_blob("Payload/Big.app/Part1", 40_000_000, 0xCD)
    z.add_blob("Payload/Big.app/Part2", 40_000_000, 0xCD)
    z.add_blob("Payload/Big.app/Part3", 40_000_000, 0xCD)
    z.close()

    # ZIP64 EOCD + ZIP64 extra fields on every central entry.
    z = ZipBuilder(os.path.join(outdir, "zip64.ipa"), zip64_eocd=True)
    z.add_bytes("Payload/Zip64.app/Info.plist",
                plist_bytes("Zip64 App", "com.example.zip64", "3.1", ["AppIcon60x60"]),
                zip64_extra=True)
    z.add_bytes("Payload/Zip64.app/AppIcon60x60@2x.png", ICON_2X, zip64_extra=True)
    z.add_bytes("Payload/Zip64.app/AppIcon60x60@3x.png", ICON_3X, zip64_extra=True)
    z.add_bytes("Payload/Zip64.app/Zip64", b"tiny executable", zip64_extra=True)
    z.close()

    # Data descriptors (flag bit 3): local sizes zero, descriptor after data.
    z = ZipBuilder(os.path.join(outdir, "descriptor.ipa"))
    z.add_bytes("Payload/Desc.app/Info.plist",
                plist_bytes("Desc App", "com.example.desc", "4.0", ["AppIcon60x60"]),
                descriptor=True)
    z.add_bytes("Payload/Desc.app/AppIcon60x60@2x.png", ICON_2X, descriptor=True)
    z.add_bytes("Payload/Desc.app/AppIcon60x60@3x.png", ICON_3X, descriptor=True)
    z.add_bytes("Payload/Desc.app/Desc", b"tiny executable", descriptor=True)
    z.close()

    print("fixtures written to %s" % outdir)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print("usage: make-ipa-fixtures.py <output-dir>", file=sys.stderr)
        sys.exit(2)
    build(sys.argv[1])

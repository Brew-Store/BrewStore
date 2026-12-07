//
//  BundledDylibEntry.m
//  BrewStore v1.0.8 — constructor entry for the bundled FilePickerFix.dylib.
//
//  The vendored FilePickerFix.m (Feather/RyukSign, GPL-3.0) had its
//  __attribute__((constructor)) replaced in v1.0.7 by the plain exported
//  BRWInstallFilePickerFix(), because a constructor in a statically-linked
//  SwiftPM archive does not reliably run. A dylib is the opposite case:
//  dyld DOES run constructors when the dylib loads, and nothing in the
//  signed app calls into the injected dylib — so the dylib needs its own
//  constructor. This file (BrewStore's own code, GPL-3.0) is that
//  constructor: it installs both halves of the picker fix — Feather's
//  copy-mode/relocate half and BrewStore's host-identity half
//  (HostIdentityFix.m) — the first time the dylib is loaded into the
//  signed app. Both installs are idempotent.
//
//  This file is a build-script input only (scripts/build-bundled-dylibs.sh).
//  It is NOT part of the BrewStore app target.
//
#import "FilePickerFix.h"

__attribute__((constructor)) static void BrewBundledFilePickerFixInstall(void) {
    BRWInstallFilePickerFix();
    BRWInstallHostIdentityFix();
}

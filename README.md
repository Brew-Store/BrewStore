# BrewStore

**iOS Sideloading could never be better.**

BrewStore is an alternative app store for iOS with an App Store-inspired
native interface. It installs apps by signing them with **your own
certificate** (.p12 + .mobileprovision) — no Apple ID signing, no
jailbreak, no computer needed after setup.

- **5 tabs:** Today, Apps, Tweaks, Sources, Settings
- **Sources:** BrewStore's own JSON format, plus AltStore, Scarlet,
  ESign, MapleSign/KravaSign repos and Cydia/Sileo APT repos
- **Signing:** Feather's signing system (Zsign) with all of Feather's
  signing options, per app
- **Tweaks:** inject .dylib / .deb / .appex / .framework / .bundle
  into apps you sign — never system-wide
- **Paid apps & unlock codes:** developers can charge through their
  own payment page; purchases are verified, never DRM
- **JIT:** enable JIT for emulators via StikJIT and a pairing file
- **Self-update:** Settings → *Update BrewStore* fetches the latest
  GitHub release, signs it with your stored certificate and installs
  it; the app also checks for updates on every launch

Website: https://brew-store.github.io — Releases:
https://github.com/Brew-Store/BrewStore/releases

## Install

1. Download the latest `BrewStore-vX.X.X.ipa` from
   [Releases](https://github.com/Brew-Store/BrewStore/releases).
2. Sign it with your certificate (AltStore, Feather, ESign, or any
   signer you already use) and install it on your iPhone or iPad.
3. In BrewStore, go to Settings → Certificates and add your .p12 +
   .mobileprovision. BrewStore can then sign apps itself.

Requires iOS 17.0 or later. iPhone is portrait-only; iPad also
supports landscape.

## Build from source

Built with [ipeddle](https://github.com/nicklockwood/ipeddle)
(SwiftPM for iOS, on Linux or macOS):

```sh
export PATH="$HOME/.local/bin:$PATH"
ipeddle build ~/BrewStore
```

### Vendored binaries

One file is too large for GitHub (files over 100 MB are blocked) and
is fetched on first checkout instead of being committed:

```sh
./scripts/fetch-idevice.sh
```

This downloads the libimobiledevice FFI static library
(`libidevice_ffi.a`, 188 MB) from the upstream release
[jkcoxson/idevice v0.1.68](https://github.com/jkcoxson/idevice/releases/download/v0.1.68/idevice-xcframework-v0.1.68.zip),
verifies its checksum, and extracts the `ios-arm64` slice into
`Dependencies/IDeviceKit/IDevice.xcframework/`. Everything else in
that xcframework (headers, Info.plist) is committed. The script is
idempotent — it exits immediately if the library is already present.

### Host tests

```sh
cd host-tests && ./run-host-tests.sh
```

The suite compiles the app's logic against Linux stubs and checks
parsing, signing, downloads, payments, JIT, self-update and more.

## Source format

Repos use BrewStore's own JSON format, documented in
[SOURCE-FORMAT.md](SOURCE-FORMAT.md). AltStore, Scarlet, ESign,
MapleSign/KravaSign and APT (Cydia/Sileo) repos are also supported.

## Credits & license

BrewStore is **GPL-3.0** (see [LICENSE](LICENSE)).

- Signing, file-picker fix and provisioning parsing reuse code from
  [Feather](https://github.com/khcrysalis/Feather) (GPL-3.0), with
  credit headers kept in place.
- JIT uses [StikJIT](https://github.com/StikDebug/StikJIT) (MPL-2.0,
  see `Dependencies/StikJIT/LICENSE`). No StikDebug code is copied.
- ElleKit injection support (BSD-3-Clause, credited in the app's
  About screen).
- libimobiledevice FFI via [jkcoxson/idevice](https://github.com/jkcoxson/idevice)
  and OpenSSL.

BrewStore is not affiliated with Apple Inc.

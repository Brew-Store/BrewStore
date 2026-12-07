// BruOTAManifest.swift
//
// BrewStore — OTA (itms-services) manifest + URL builders for
// v1.0.2. Pure Foundation, so this file compiles on the Linux host
// and is exercised directly by host-tests/InstallHostTest.swift.
//
// Pattern studied from IPASign v1.0.0's OTAServer (read-only
// reference): the manifest is the standard Apple OTA plist — one
// software-package asset pointing at the .ipa served by the embedded
// server, plus metadata (bundle-identifier, bundle-version,
// kind=software, title). The iOS system installer fetches the
// manifest from http://<LAN-IP>:<port>/manifest.plist and then the
// .ipa from http://<LAN-IP>:<port>/app.ipa (v1.0.3: the LAN IP, not
// 127.0.0.1 — installd cannot fetch from loopback).
//
// OTA is the ONLY install path (v1.0.5): the pairing-channel install
// and its progress screen are deleted. It only works for a fully
// signed .ipa whose provisioning profile lists this device.
//
// v1.0.4: the manifest URL handed to itms-services comes from
// BruManifestService (Feather's public genPlist endpoints) —
// itms-services only accepts a manifest from a publicly trusted
// host, and the v1.0.3 local-HTTP manifest is why installd said
// "can't connect". The .ipa is still served from this phone at the
// LAN IP; only the manifest is generated remotely. The local
// /manifest.plist endpoint stays served (the /install redirect page
// and diagnostics still use it), but the Install tap never hands
// it to itms-services any more — v1.0.5 fails with a plain alert
// when no public candidate can be built, instead of falling back
// to a local manifest iOS will refuse.

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The OTA manifest plist iOS downloads from the embedded server.
///
/// v1.0.3: `host` is the address installd must reach. v1.0.2 always
/// used 127.0.0.1 — Safari could reach that (the redirect page
/// worked) but installd, which runs in its own sandbox, said
/// "can't connect" after the system prompt. The server now binds
/// 0.0.0.0 and the manifest/IPA URLs carry the device's Wi-Fi/LAN
/// IP, with 127.0.0.1 kept only as the fallback when no LAN IP is
/// available. `host` defaults to 127.0.0.1 so old call sites keep
/// working; the server always passes its advertised host.
public func bruOTAManifestXML(bundleID: String, version: String, title: String, port: Int, host: String = "127.0.0.1") -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>items</key>
      <array>
        <dict>
          <key>assets</key>
          <array>
            <dict>
              <key>kind</key><string>software-package</string>
              <key>url</key><string>http://\(host):\(port)/app.ipa</string>
            </dict>
          </array>
          <key>metadata</key>
          <dict>
            <key>bundle-identifier</key><string>\(bruEscapeXML(bundleID))</string>
            <key>bundle-version</key><string>\(bruEscapeXML(version))</string>
            <key>kind</key><string>software</string>
            <key>title</key><string>\(bruEscapeXML(title))</string>
          </dict>
        </dict>
      </array>
    </dict>
    </plist>
    """
}

/// http://<host>:<port>/app.ipa — the payload URL. v1.0.4: this is
/// what the PUBLIC manifest service gets as its `fetchurl` — the
/// .ipa itself is still served from this phone, only the manifest
/// is generated remotely (see BruManifestService.swift).
public func bruOTAPayloadURLString(port: Int, host: String = "127.0.0.1") -> String {
    "http://\(host):\(port)/app.ipa"
}

/// http://<host>:<port>/manifest.plist — what itms-services fetches.
public func bruOTAManifestURLString(port: Int, host: String = "127.0.0.1") -> String {
    "http://\(host):\(port)/manifest.plist"
}

/// The itms-services URL that makes iOS itself show the system
/// "Install app?" prompt. The manifest URL is percent-encoded so the
/// `://` and `:` survive as one query value.
///
/// v1.0.4: the manifest URL is usually the PUBLIC one resolved by
/// BruManifestService (itms-services only accepts a manifest from
/// a publicly trusted host); v1.0.5 never falls back to the local
/// manifest URL — a missing public manifest is a plain-alert
/// failure instead (see BruDirectOTAInstall).
public func bruOTAInstallURLString(manifestURLString: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
    let encoded = manifestURLString.addingPercentEncoding(withAllowedCharacters: allowed) ?? manifestURLString
    return "itms-services://?action=download-manifest&url=\(encoded)"
}

public func bruOTAInstallURLString(port: Int, host: String = "127.0.0.1") -> String {
    bruOTAInstallURLString(manifestURLString: bruOTAManifestURLString(port: port, host: host))
}

/// http://<host>:<port>/install — the redirect page. On iOS 18+ a
/// direct UIApplication.open(itms-services://) can be refused, but
/// opening the same URL from a Safari navigation works, so this page
/// is the second way in.
public func bruOTAInstallPageURLString(port: Int, host: String = "127.0.0.1") -> String {
    "http://\(host):\(port)/install"
}

/// The device's Wi-Fi/LAN IPv4 address (en0 first, else the first
/// non-loopback IPv4 interface), or nil when there is none (no
/// Wi-Fi / no network). Used as the OTA advertised host so installd
/// can reach the server; nil means fall back to 127.0.0.1.
/// getifaddrs exists on both Darwin and Linux, so this is
/// host-testable (on the Linux host it returns the container's IP
/// or nil — either is a valid outcome for the test).
public func bruDeviceLANIPAddress() -> String? {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return nil }
    defer { freeifaddrs(head) }
    var fallback: String?
    var current: UnsafeMutablePointer<ifaddrs>? = first
    while let node = current {
        defer { current = node.pointee.ifa_next }
        guard let addr = node.pointee.ifa_addr,
              addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(addr, socklen_t(MemoryLayout<sockaddr_in>.size),
                          &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
        let ip = String(cString: host)
        guard ip != "127.0.0.1" else { continue }
        let name = String(cString: node.pointee.ifa_name)
        if name == "en0" { return ip }
        if fallback == nil { fallback = ip }
    }
    return fallback
}

/// Plain-words OTA diagnosis for a failed install. nil means there
/// is nothing to explain (the manifest was fetched — installd
/// reached the server). A non-nil string names exactly what
/// installd could not reach, so "can't connect" stops being a
/// mystery: either the manifest was never requested, or the IPA
/// was never downloaded after the manifest was served.
///
/// v1.0.4 `manifestIsPublic`: with a public manifest, installd
/// fetches the manifest from the public service, NOT from this
/// phone — so the local server's `manifestServed` flag is
/// meaningless and must not be reported. The only signal that
/// matters then is whether installd downloaded the .ipa from us.
public func bruOTADiagnosis(manifestServed: Bool, ipaServed: Bool, host: String, port: Int, manifestIsPublic: Bool = false) -> String? {
    if manifestIsPublic {
        if !ipaServed {
            return "iOS fetched the install manifest from the public manifest service but never downloaded the app — installd could not reach http://\(host):\(port)/app.ipa. Keep BrewStore open until the app appears on the Home Screen, and check Settings › BrewStore › Local Network is on."
        }
        return nil
    }
    if !manifestServed {
        return "iOS said it can't connect and this server never saw the manifest request — installd could not reach http://\(host):\(port)/manifest.plist. Keep BrewStore open, stay on Wi-Fi, and check Settings › BrewStore › Local Network is on, then tap “Install via system prompt” again."
    }
    if !ipaServed {
        return "iOS fetched the manifest but never downloaded the app — installd could not reach http://\(host):\(port)/app.ipa. Keep BrewStore open until the app appears on the Home Screen."
    }
    return nil
}

public func bruEscapeXML(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

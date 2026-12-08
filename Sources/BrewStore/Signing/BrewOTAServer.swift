// BruOTAServer.swift
//
// BrewStore — embedded localhost OTA install server for v1.0.2.
// Written for BrewStore (server/manifest pattern studied from
// IPASign v1.0.0's OTAServer, read-only reference — no IPASign
// signing code is used or copied).
//
// Serves a signed .ipa + OTA manifest on the device's LAN IP on an
// ephemeral port, so iOS itself can install it via:
//   itms-services://?action=download-manifest&url=<manifest URL>
// iOS shows the system "Install app?" prompt and downloads the .ipa
// from this server.
//
// This is the FALLBACK, not the primary path: InstallationProxy
// stays primary when the pairing channel works. OTA only works for
// a fully signed .ipa whose provisioning profile lists this device.
//
// Lifecycle: start() binds + listens and takes a background task so
// iOS does not suspend the app mid-download; stop() shuts the
// listener down and ends the background task. The direct installer
// (BruDirectOTAInstall) keeps the server alive until the manifest +
// .ipa have been served (120s grace after the Install tap), because
// installd may only fetch seconds after the system prompt appears.
// The server binds all interfaces (0.0.0.0) so installd can
// reach it; it serves only this one signed .ipa, only while the
// install is in progress, and only on the local network.

import Foundation
import UIKit
#if canImport(Darwin)
import Darwin
#endif

enum BruOTAError: Error, LocalizedError {
    case socketFailed
    case bindFailed
    case listenFailed

    var errorDescription: String? {
        switch self {
        case .socketFailed: return "Could not open a local socket for the install server"
        case .bindFailed: return "Could not bind the local install server"
        case .listenFailed: return "Could not start listening for install requests"
        }
    }
}

/// Tiny HTTP server serving /manifest.plist, /app.ipa
/// and /install (redirect page). One .ipa at a time.
///
/// v1.0.3: binds 0.0.0.0 (all interfaces) and advertises the
/// device's Wi-Fi/LAN IP in the manifest and itms-services URLs.
/// v1.0.2 bound 127.0.0.1 only: Safari could reach that (the
/// redirect page worked) but installd — its own sandbox, its own
/// network rules — said "can't connect" after the system prompt.
/// 127.0.0.1 stays only as the fallback when no LAN IP exists.
final class BruOTAServer: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var port: Int = 0
    @Published private(set) var manifestServed = false
    @Published private(set) var ipaServed = false
    @Published private(set) var requests = 0
    /// The address installd must reach (LAN IP, or 127.0.0.1
    /// fallback). The manifest, the itms-services URL and the
    /// install page all use this — never a hardcoded loopback.
    @Published private(set) var advertisedHost: String = "127.0.0.1"
    /// v1.0.4: the PUBLIC manifest URL resolved by
    /// BruManifestService (Feather's genPlist endpoints), or nil
    /// while it is still resolving / when no candidate could be
    /// built. When set, itms-services gets THIS url — the local
    /// manifest URL is only the fallback. The .ipa is still served
    /// from this phone; only the manifest is generated remotely.
    @Published private(set) var publicManifestURL: URL?
    /// True while the public manifest URL is being resolved.
    @Published private(set) var manifestResolving = false

    /// v1.3.1 build 29: called (on the main queue) when installd
    /// fetches /app.ipa — the definitive Install signal for the
    /// self-install countdown (see BruSelfInstallPromptWatch).
    /// installd fetches the manifest BEFORE the system prompt
    /// and the .ipa ONLY after the user taps Install, so this
    /// hook never fires on a Cancel and never fires for the
    /// manifest fetch. Set by BruDirectOTAInstaller when it
    /// starts the server; the countdown watcher ignores the call
    /// unless it is armed for a self-install, so the hook is
    /// harmless for other apps' installs. Fires at most once
    /// per fetch — each /app.ipa request is one install start.
    var onIPAFetch: (() -> Void)?

    private var listenFD: Int32 = -1
    private var running = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private var ipaURL: URL = URL(fileURLWithPath: "/dev/null")
    private var bundleID = ""
    private var version = ""
    private var title = ""

    var manifestURLString: String { bruOTAManifestURLString(port: port, host: advertisedHost) }

    /// The manifest URL itms-services actually gets: the public one
    /// when resolved, else the local one. Never a hardcoded loopback.
    var effectiveManifestURLString: String {
        publicManifestURL?.absoluteString ?? manifestURLString
    }

    /// itms-services URL that triggers the iOS system install prompt.
    var installURL: URL? {
        guard isRunning, port > 0 else { return nil }
        return URL(string: bruOTAInstallURLString(manifestURLString: effectiveManifestURLString))
    }

    /// v1.0.4: set by the direct installer once BruManifestService
    /// resolves (or left nil when no public candidate could be
    /// built — then the tap fails with a plain alert instead of
    /// falling back to the local manifest).
    func setPublicManifestURL(_ url: URL?) {
        publicManifestURL = url
    }

    /// v1.0.4: set by the direct installer while the public manifest
    /// URL is being resolved.
    func setManifestResolving(_ value: Bool) {
        manifestResolving = value
    }

    /// Redirect page (iOS 18 fallback): a direct
    /// UIApplication.open(itms-services://) can be refused, but
    /// opening the same URL from a Safari navigation works.
    var installPageURL: URL? {
        guard isRunning, port > 0 else { return nil }
        return URL(string: bruOTAInstallPageURLString(port: port, host: advertisedHost))
    }

    func start(ipaURL: URL, bundleID: String, version: String, title: String) throws {
        stop()
        self.ipaURL = ipaURL
        self.bundleID = bundleID
        self.version = version
        self.title = title
        manifestServed = false
        ipaServed = false
        requests = 0
        publicManifestURL = nil
        manifestResolving = false

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BruOTAError.socketFailed }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // ephemeral — the OS picks a free port
        // v1.0.3: 0.0.0.0, not 127.0.0.1 — installd must be able to
        // reach the server, and it cannot fetch from loopback.
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { close(fd); throw BruOTAError.bindFailed }
        guard listen(fd, 8) == 0 else { close(fd); throw BruOTAError.listenFailed }
        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &boundAddr) { ptr in
            _ = ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &addrLen)
            }
        }
        let assignedPort = Int(UInt16(bigEndian: boundAddr.sin_port))
        guard assignedPort > 0 else { close(fd); throw BruOTAError.bindFailed }

        listenFD = fd
        running = true
        port = assignedPort
        // The address installd fetches: the Wi-Fi/LAN IP when the
        // device has one, 127.0.0.1 only when it does not. Set
        // synchronously (start is called on the main actor) so the
        // caller can build the payload URL for the public manifest
        // service right after start() returns, instead of racing
        // the async @Published update.
        let host = bruDeviceLANIPAddress() ?? "127.0.0.1"
        if Thread.isMainThread {
            advertisedHost = host
        } else {
            DispatchQueue.main.async { self.advertisedHost = host }
        }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "BrewStore OTA Install") {
            // iOS is ending our background time; the server stops with us.
            self.stop()
        }
        DispatchQueue.main.async { self.isRunning = true }
        Thread {
            self.acceptLoop(fd: fd)
        }.start()
    }

    func stop() {
        running = false
        if listenFD >= 0 {
            shutdown(listenFD, SHUT_RDWR)
            close(listenFD)
            listenFD = -1
        }
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        port = 0
        DispatchQueue.main.async { self.isRunning = false }
    }

    // MARK: - HTTP

    private func acceptLoop(fd: Int32) {
        while running {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    accept(fd, $0, &clientLen)
                }
            }
            if client < 0 {
                if !running { break }
                continue
            }
            handleClient(client)
        }
    }

    private func handleClient(_ fd: Int32) {
        defer { close(fd) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var request = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while request.count < 8192 {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { return }
            request.append(contentsOf: buf.prefix(n))
            if request.range(of: Data("\r\n\r\n".utf8)) != nil { break }
        }
        guard let requestString = String(data: request, encoding: .utf8) else { return }
        let path = requestString.components(separatedBy: " ").dropFirst().first ?? "/"
        let cleanPath = path.components(separatedBy: "?").first ?? "/"
        DispatchQueue.main.async { self.requests += 1 }
        switch cleanPath {
        case "/manifest.plist":
            DispatchQueue.main.async { self.manifestServed = true }
            let body = Data(bruOTAManifestXML(bundleID: bundleID, version: version, title: title, port: port, host: advertisedHost).utf8)
            sendResponse(fd: fd, status: "200 OK", contentType: "text/xml", body: body)
        case "/install":
            // v1.0.4: the redirect page points at the EFFECTIVE
            // install URL — the public manifest when resolved, else
            // the local one — so a tap here never hands iOS a
            // local-HTTP manifest after the public one was resolved.
            let installURLString = bruOTAInstallURLString(manifestURLString: effectiveManifestURLString)
            let html = """
            <html><head><meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="refresh" content="0; url=\(installURLString)">
            <script>window.location.href = "\(installURLString)";</script>
            </head><body style="font-family:-apple-system;background:#0a0a0f;color:#eee">
            <h1>Installing \(bruEscapeXML(title))…</h1>
            <p>If nothing happens, <a href="\(installURLString)">tap here to install</a>.</p>
            <p>Keep BrewStore open until the app appears on your Home Screen.</p>
            </body></html>
            """
            sendResponse(fd: fd, status: "200 OK", contentType: "text/html", body: Data(html.utf8))
        case "/app.ipa":
            DispatchQueue.main.async {
                self.ipaServed = true
                // v1.3.1 build 29: installd is downloading the
                // .ipa, so the user tapped Install — tell the
                // countdown watcher (it acts only when armed).
                self.onIPAFetch?()
            }
            sendFile(fd: fd, url: ipaURL)
        case "/":
            let html = """
            <html><body style="font-family:-apple-system;background:#0a0a0f;color:#eee">
            <h1>BrewStore install server</h1>
            <p>Serving <b>\(bruEscapeXML(title))</b> (\(bruEscapeXML(bundleID)) \(bruEscapeXML(version))).</p>
            <p>Manifest: <a href="/manifest.plist">/manifest.plist</a></p>
            <p>Keep BrewStore open until iOS finishes installing.</p>
            </body></html>
            """
            sendResponse(fd: fd, status: "200 OK", contentType: "text/html", body: Data(html.utf8))
        default:
            sendResponse(fd: fd, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
        }
    }

    private func sendResponse(fd: Int32, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var headerData = Data(header.utf8)
        headerData.append(body)
        writeAll(fd: fd, data: headerData)
    }

    private func sendFile(fd: Int32, url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            sendResponse(fd: fd, status: "404 Not Found", contentType: "text/plain", body: Data("ipa not found".utf8))
            return
        }
        defer { try? handle.close() }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let header = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(size)\r\nConnection: close\r\n\r\n"
        writeAll(fd: fd, data: Data(header.utf8))
        while true {
            guard let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty else { break }
            if !writeAll(fd: fd, data: chunk) { break }
        }
    }

    @discardableResult
    private func writeAll(fd: Int32, data: Data) -> Bool {
        var sent = 0
        let bytes = [UInt8](data)
        while sent < bytes.count {
            let n = bytes.withUnsafeBufferPointer { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return send(fd, base.advanced(by: sent), bytes.count - sent, 0)
            }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

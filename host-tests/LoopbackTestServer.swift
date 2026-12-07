// LoopbackTestServer.swift
//
// TEST-ONLY helper for the BrewStore v1.0.3 host tests. A minimal
// in-process HTTP/1.1 server on 127.0.0.1 (ephemeral port) with
// per-path handlers, request recording, mid-body drops and trickle
// delivery — everything the downloader retry/resume tests and the
// refreshAll parallelism test need, with no internet and no external
// process. Glibc sockets; Linux only, like the rest of host-tests/.
//
// NOT part of the app and must never be added to Package.swift or
// any app target. Compiled into the test binaries that need it (see
// run-host-tests.sh); it holds no top-level code.

import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Minimal HTTP/1.1 server for host tests.
final class LoopbackTestServer {
    struct Request {
        var method: String
        var path: String
        /// Header names lowercased.
        var headers: [String: String]
        var rangeHeader: String? { headers["range"] }
    }

    struct Response {
        var status: Int
        var reason: String
        var headers: [String: String] = [:]
        var body: Data = Data()
        /// Send only this many body bytes, then close the socket
        /// abruptly (mid-body drop). Content-Length still advertises
        /// the full body, so the client sees a truncated transfer.
        var dropAfterBytes: Int? = nil
        /// Wait this long before sending the response at all.
        var delay: TimeInterval = 0
        /// Send the body in chunks of this size, pausing this long
        /// between chunks.
        var trickleChunk: Int? = nil
        var trickleDelay: TimeInterval = 0
    }

    typealias Handler = (_ request: Request) -> Response

    private let lock = NSLock()
    private var _requests: [Request] = []
    private var _handlers: [String: Handler] = [:]
    private var _defaultHandler: Handler?
    private var listenFD: Int32 = -1
    private var running = false

    private(set) var port: Int = 0

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    /// Deterministic payload: byte i is (i * 31 + 7) % 251, so any
    /// slice is reproducible and byte-exactness is checkable with
    /// plain Data equality.
    static func payload(size: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: size)
        for i in bytes.indices { bytes[i] = UInt8((i * 31 + 7) % 251) }
        return Data(bytes)
    }

    /// 200 for a plain GET, 206 with Content-Range when the request
    /// carries `Range: bytes=N-`. The standard Range-honouring
    /// response for a whole-file body.
    static func rangeResponse(fullBody: Data, request: Request) -> Response {
        if let range = request.rangeHeader,
           range.hasPrefix("bytes=") {
            let startText = range.dropFirst("bytes=".count).split(separator: "-").first ?? ""
            if let start = Int(startText), start >= 0, start < fullBody.count {
                let rest = fullBody.subdata(in: start..<fullBody.count)
                return Response(
                    status: 206, reason: "Partial Content",
                    headers: [
                        "Content-Type": "application/octet-stream",
                        "Accept-Ranges": "bytes",
                        "Content-Range": "bytes \(start)-\(fullBody.count - 1)/\(fullBody.count)",
                        "Content-Length": "\(rest.count)",
                    ],
                    body: rest)
            }
        }
        return Response(
            status: 200, reason: "OK",
            headers: [
                "Content-Type": "application/octet-stream",
                "Accept-Ranges": "bytes",
                "Content-Length": "\(fullBody.count)",
            ],
            body: fullBody)
    }

    func setHandler(path: String, _ handler: @escaping Handler) {
        lock.lock(); defer { lock.unlock() }
        _handlers[path] = handler
    }

    func setDefaultHandler(_ handler: @escaping Handler) {
        lock.lock(); defer { lock.unlock() }
        _defaultHandler = handler
    }

    var requests: [Request] {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    func requestCount(path: String) -> Int {
        requests.filter { $0.path == path }.count
    }

    func rangesSeen(path: String) -> [String] {
        requests.filter { $0.path == path }.compactMap { $0.rangeHeader }
    }

    func start() throws {
        // A dropped connection must not kill the test process.
        signal(SIGPIPE, SIG_IGN)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        guard fd >= 0 else { throw NSError(domain: "LoopbackTestServer", code: 1) }
        var opt: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &opt, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(0).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 32) == 0 else {
            close(fd)
            throw NSError(domain: "LoopbackTestServer", code: 2)
        }
        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(fd, $0, &len)
            }
        }
        port = Int(boundAddr.sin_port.bigEndian)
        listenFD = fd
        running = true
        Thread.detachNewThread { [weak self] in self?.acceptLoop() }
    }

    func stop() {
        lock.lock()
        running = false
        let fd = listenFD
        lock.unlock()
        guard fd >= 0 else { return }
        // Wake the accept loop: close alone does not reliably
        // interrupt a blocked accept() on Linux, so connect once.
        _ = shutdown(fd, Int32(SHUT_RDWR))
        close(fd)
        if port > 0 {
            let wake = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
            if wake >= 0 {
                var addr = sockaddr_in()
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = in_port_t(port).bigEndian
                addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        _ = connect(wake, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                close(wake)
            }
        }
    }

    // MARK: - Internals

    private func acceptLoop() {
        while true {
            lock.lock()
            let alive = running
            let fd = listenFD
            lock.unlock()
            guard alive, fd >= 0 else { return }
            let conn = accept(fd, nil, nil)
            if conn < 0 {
                // Listener gone (stop() closed it) or a transient
                // failure: exit when stopping, else back off briefly
                // instead of spinning on a dead fd.
                lock.lock()
                let stillRunning = running
                lock.unlock()
                if !stillRunning { return }
                Thread.sleep(forTimeInterval: 0.01)
                continue
            }
            Thread.detachNewThread { [weak self] in self?.handleConnection(conn) }
        }
    }

    private func handleConnection(_ fd: Int32) {
        defer { close(fd) }
        guard let request = readRequest(fd: fd) else { return }
        lock.lock()
        _requests.append(request)
        let handler = _handlers[request.path] ?? _defaultHandler
        lock.unlock()
        let response = handler?(request) ?? Response(
            status: 404, reason: "Not Found",
            headers: ["Content-Length": "9"], body: Data("not found".utf8))
        if response.delay > 0 {
            Thread.sleep(forTimeInterval: response.delay)
        }
        var headers = response.headers
        // Content-Length advertises the FULL body even when the
        // connection drops early — that is what makes the drop a
        // truncated transfer instead of a short-but-valid one.
        if headers["Content-Length"] == nil {
            headers["Content-Length"] = "\(response.body.count)"
        }
        headers["Connection"] = "close"
        var head = "HTTP/1.1 \(response.status) \(response.reason)\r\n"
        for (key, value) in headers { head += "\(key): \(value)\r\n" }
        head += "\r\n"
        guard sendAll(fd: fd, data: Data(head.utf8)) else { return }
        let body = response.body
        if let drop = response.dropAfterBytes {
            let n = min(drop, body.count)
            if n > 0 { _ = sendAll(fd: fd, data: body.prefix(n)) }
            // Abrupt close: shutdown both directions, then close.
            _ = shutdown(fd, Int32(SHUT_RDWR))
            return
        }
        if let chunk = response.trickleChunk, chunk > 0 {
            var offset = 0
            while offset < body.count {
                let end = min(offset + chunk, body.count)
                guard sendAll(fd: fd, data: body.subdata(in: offset..<end)) else { return }
                offset = end
                if offset < body.count, response.trickleDelay > 0 {
                    Thread.sleep(forTimeInterval: response.trickleDelay)
                }
            }
            return
        }
        if !body.isEmpty { _ = sendAll(fd: fd, data: body) }
    }

    private func readRequest(fd: Int32) -> Request? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 65536 {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { return nil }
            data.append(buffer, count: n)
            if let text = String(data: data, encoding: .utf8),
               text.contains("\r\n\r\n") {
                return parseRequest(text)
            }
        }
        return nil
    }

    private func parseRequest(_ text: String) -> Request? {
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        var path = String(parts[1])
        if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return Request(method: method, path: path, headers: headers)
    }

    @discardableResult
    private func sendAll(fd: Int32, data: Data) -> Bool {
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBytes { ptr in
                send(fd, ptr.baseAddress!.advanced(by: sent), data.count - sent, Int32(MSG_NOSIGNAL))
            }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

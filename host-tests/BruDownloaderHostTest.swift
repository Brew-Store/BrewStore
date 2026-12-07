// BruDownloaderHostTest.swift
//
// BrewStore v1.0.3 host test — BruDownloader (retry/resume downloads).
//
// Compiles the REAL Sources/BrewStore/Sources/BruDownloader.swift
// (Foundation-only) plus the test-only LoopbackTestServer helper.
// No internet: every live test runs against an in-process loopback
// HTTP server on 127.0.0.1 (ephemeral port).
//
// Run (from host-tests/):
//   ./run-host-tests.sh
// (run-host-tests.sh copies this file to main.swift for the compile;
// top-level await is used, as in the v1.0.3 smoke test.)
//
// Checks:
//   (a) transient-error classification (retry set vs non-retry set)
//   (b) backoff schedule 1s / 3s / 8s
//   (c) resume offset math + Range header, incl. the 200-instead-of-
//       206 fallback (server sees the Range ask; file is byte-exact)
//   (d) progress fraction math (bytes/total, unknown total, clamp)
//   (e) sidecar state round-trip (write + read + corrupt -> nil)
//   (f) plain download, 404 (no retry), cancel (keeps partial),
//       fetchData plain + one transient retry
//   (g) flaky-server retry/resume: mid-body drop, then Range resume
//       to a byte-exact file, with a .retrying event observed
//   (h) BruDownloadError.userMessage / localizedDescription /
//       underlyingError, progressText + megabytes formatting

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

var passed = 0
var failed = 0

func check(_ name: String, _ condition: Bool) {
    if condition {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(name)")
    }
}

func checkEqual<T: Equatable>(_ name: String, _ lhs: T, _ rhs: T) {
    check(name, lhs == rhs)
}

func checkNear(_ name: String, _ lhs: Double, _ rhs: Double, tolerance: Double = 1e-9) {
    check(name, abs(lhs - rhs) <= tolerance)
}

let fm = FileManager.default
let workDir = fm.temporaryDirectory
    .appendingPathComponent("bru-downloader-test-\(UUID().uuidString)", isDirectory: true)
try! fm.createDirectory(at: workDir, withIntermediateDirectories: true)

// MARK: - (a) Transient-error classification

check("transient -1001 timedOut", BruDownloader.isTransient(URLError(.timedOut)))
check("transient -1003 cannotFindHost", BruDownloader.isTransient(URLError(.cannotFindHost)))
check("transient -1004 cannotConnectToHost", BruDownloader.isTransient(URLError(.cannotConnectToHost)))
check("transient -1005 networkConnectionLost", BruDownloader.isTransient(URLError(.networkConnectionLost)))
check("transient -1006 dnsLookupFailed", BruDownloader.isTransient(URLError(.dnsLookupFailed)))
check("transient -1009 notConnectedToInternet", BruDownloader.isTransient(URLError(.notConnectedToInternet)))
check("transient -1 unknown (libcurl partial file)", BruDownloader.isTransient(URLError(.unknown)))
checkEqual("URLError timedOut is -1001", URLError(.timedOut).code.rawValue, -1001)
checkEqual("URLError unknown is -1", URLError(.unknown).code.rawValue, -1)

check("not transient -1202 bad cert", !BruDownloader.isTransient(URLError(.serverCertificateUntrusted)))
check("not transient -999 cancelled", !BruDownloader.isTransient(URLError(.cancelled)))
check("not transient CancellationError", !BruDownloader.isTransient(CancellationError()))
check("not transient badURL", !BruDownloader.isTransient(URLError(.badURL)))
check("not transient badServerResponse", !BruDownloader.isTransient(URLError(.badServerResponse)))
check("not transient generic NSError", !BruDownloader.isTransient(NSError(domain: "other", code: 1)))
check("not transient httpStatus 404", !BruDownloader.isTransient(BruDownloadError.httpStatus(404)))
check("not transient httpStatus 500", !BruDownloader.isTransient(BruDownloadError.httpStatus(500)))
check("transient through BruDownloadError.failed",
      BruDownloader.isTransient(BruDownloadError.failed(underlying: URLError(.networkConnectionLost))))
check("not transient BruDownloadError.failed(nil)",
      !BruDownloader.isTransient(BruDownloadError.failed(underlying: nil)))
check("not transient BruDownloadError.failed(cancelled)",
      !BruDownloader.isTransient(BruDownloadError.failed(underlying: URLError(.cancelled))))
check("transient NSError NSURLErrorDomain -1001",
      BruDownloader.isTransient(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
check("not transient NSError NSURLErrorDomain -1202",
      !BruDownloader.isTransient(NSError(domain: NSURLErrorDomain, code: -1202)))
check("not transient NSError other domain -1001",
      !BruDownloader.isTransient(NSError(domain: "com.example.other", code: NSURLErrorTimedOut)))

// MARK: - (b) Backoff schedule

checkEqual("backoff attempt 1 is 1s", BruDownloader.backoffDelay(forAttempt: 1), 1)
checkEqual("backoff attempt 2 is 3s", BruDownloader.backoffDelay(forAttempt: 2), 3)
checkEqual("backoff attempt 3 is 8s", BruDownloader.backoffDelay(forAttempt: 3), 8)
checkEqual("backoff attempt 4 stays 8s", BruDownloader.backoffDelay(forAttempt: 4), 8)
checkEqual("backoff attempt 9 stays 8s", BruDownloader.backoffDelay(forAttempt: 9), 8)
checkEqual("backoff attempt 0 is 8s", BruDownloader.backoffDelay(forAttempt: 0), 8)

// MARK: - (d) Progress fraction math

checkEqual("fraction 0/100", BruDownloader.progressFraction(downloaded: 0, total: 100), 0.0)
checkEqual("fraction 50/100", BruDownloader.progressFraction(downloaded: 50, total: 100), 0.5)
checkEqual("fraction 100/100", BruDownloader.progressFraction(downloaded: 100, total: 100), 1.0)
checkEqual("fraction clamps above total", BruDownloader.progressFraction(downloaded: 150, total: 100), 1.0)
checkNear("fraction 1/3", BruDownloader.progressFraction(downloaded: 1, total: 3) ?? -1, 1.0 / 3.0)
check("fraction unknown total is nil", BruDownloader.progressFraction(downloaded: 5, total: nil) == nil)
check("fraction zero total is nil", BruDownloader.progressFraction(downloaded: 5, total: 0) == nil)
check("fraction negative total is nil", BruDownloader.progressFraction(downloaded: 5, total: -1) == nil)
check("fraction negative downloaded is nil", BruDownloader.progressFraction(downloaded: -5, total: 100) == nil)

// MARK: - (e) Sidecar state round-trip

do {
    let stateURL = workDir.appendingPathComponent("state.json")
    let state = BruDownloadState(urlString: "https://example.com/app.ipa",
                                 bytesDownloaded: 2097152, fileName: "app.ipa",
                                 totalBytes: 5242880)
    state.save(to: stateURL)
    check("sidecar file exists after save", fm.fileExists(atPath: stateURL.path))
    checkEqual("sidecar round-trip", BruDownloadState.load(from: stateURL), state)

    let nilTotal = BruDownloadState(urlString: "https://example.com/b.ipa",
                                   bytesDownloaded: 0, fileName: "b.ipa", totalBytes: nil)
    let nilTotalURL = workDir.appendingPathComponent("state-nil.json")
    nilTotal.save(to: nilTotalURL)
    checkEqual("sidecar round-trip (nil total)", BruDownloadState.load(from: nilTotalURL), nilTotal)

    check("sidecar load missing -> nil",
          BruDownloadState.load(from: workDir.appendingPathComponent("nope.json")) == nil)
    let corruptURL = workDir.appendingPathComponent("corrupt.json")
    try! "not json".write(to: corruptURL, atomically: true, encoding: .utf8)
    check("sidecar load corrupt -> nil", BruDownloadState.load(from: corruptURL) == nil)
    let truncatedURL = workDir.appendingPathComponent("truncated.json")
    try! "{\"urlString\": \"https://example.com".write(to: truncatedURL, atomically: true, encoding: .utf8)
    check("sidecar load truncated -> nil", BruDownloadState.load(from: truncatedURL) == nil)
    let wrongTypeURL = workDir.appendingPathComponent("wrongtype.json")
    try! "{\"urlString\": 5, \"bytesDownloaded\": 0, \"fileName\": \"x\"}".write(
        to: wrongTypeURL, atomically: true, encoding: .utf8)
    check("sidecar load wrong-type field -> nil", BruDownloadState.load(from: wrongTypeURL) == nil)
}

// MARK: - (h/i) Error messages + formatting (pure)

checkEqual("userMessage failed(nil)",
           BruDownloadError.failed(underlying: nil).userMessage,
           "Download failed. Check your connection and tap Retry.")
checkEqual("userMessage failed(transient)",
           BruDownloadError.failed(underlying: URLError(.networkConnectionLost)).userMessage,
           "Download failed. Check your connection and tap Retry.")
checkEqual("userMessage httpStatus 404",
           BruDownloadError.httpStatus(404).userMessage,
           "This file is no longer available from the source.")
checkEqual("userMessage httpStatus 500 is generic",
           BruDownloadError.httpStatus(500).userMessage,
           "Download failed. Check your connection and tap Retry.")
checkEqual("userMessage httpStatus 403 is generic",
           BruDownloadError.httpStatus(403).userMessage,
           "Download failed. Check your connection and tap Retry.")
checkEqual("localizedDescription matches userMessage (404)",
           BruDownloadError.httpStatus(404).localizedDescription,
           "This file is no longer available from the source.")
checkEqual("localizedDescription matches userMessage (failed)",
           BruDownloadError.failed(underlying: nil).localizedDescription,
           "Download failed. Check your connection and tap Retry.")
check("underlyingError passthrough",
      (BruDownloadError.failed(underlying: URLError(.timedOut)).underlyingError as? URLError)?.code == .timedOut)
check("underlyingError nil for httpStatus",
      BruDownloadError.httpStatus(404).underlyingError == nil)
check("underlyingError nil for failed(nil)",
      BruDownloadError.failed(underlying: nil).underlyingError == nil)

checkEqual("megabytes 0 B", BruDownloader.megabytes(0), "0 B")
checkEqual("megabytes negative clamps to 0 B", BruDownloader.megabytes(-5), "0 B")
checkEqual("megabytes 900 B", BruDownloader.megabytes(900), "900 B")
checkEqual("megabytes 1023 B", BruDownloader.megabytes(1023), "1023 B")
checkEqual("megabytes 1024 is 1 KB", BruDownloader.megabytes(1024), "1 KB")
checkEqual("megabytes 1536 is 1 KB (no decimals)", BruDownloader.megabytes(1536), "1 KB")
checkEqual("megabytes 512 KB", BruDownloader.megabytes(524288), "512 KB")
checkEqual("megabytes 1 MB", BruDownloader.megabytes(1048576), "1 MB")
checkEqual("megabytes 128 MB", BruDownloader.megabytes(134217728), "128 MB")
checkEqual("megabytes 1 GB", BruDownloader.megabytes(1073741824), "1 GB")
checkEqual("megabytes 3 GB", BruDownloader.megabytes(3221225472), "3 GB")

checkEqual("progressText known total",
           BruDownloader.progressText(downloaded: 134217728, total: 325058560),
           "128 MB / 310 MB · 41%")
checkEqual("progressText unknown total",
           BruDownloader.progressText(downloaded: 134217728, total: nil),
           "128 MB downloaded")
checkEqual("progressText zero downloaded",
           BruDownloader.progressText(downloaded: 0, total: nil),
           "0 B downloaded")
checkEqual("progressText half",
           BruDownloader.progressText(downloaded: 524288, total: 1048576),
           "512 KB / 1 MB · 50%")
checkEqual("progressText rounds 1/3 to 33%",
           BruDownloader.progressText(downloaded: 1, total: 3),
           "1 B / 3 B · 33%")
checkEqual("progressText 100%",
           BruDownloader.progressText(downloaded: 100, total: 100),
           "100 B / 100 B · 100%")

// MARK: - Configuration

let config = BruDownloader.makeConfiguration()
checkEqual("makeConfiguration request timeout 30s", config.timeoutIntervalForRequest, 30)
checkEqual("makeConfiguration resource timeout 1800s", config.timeoutIntervalForResource, 1800)
checkEqual("default maxAttempts is 3", BruDownloader().maxAttempts, 3)

// MARK: - Live tests against the loopback server

let okPayload = LoopbackTestServer.payload(size: 3 * 1024 * 1024)
let flakyPayload = LoopbackTestServer.payload(size: 3 * 1024 * 1024)
let slowPayload = LoopbackTestServer.payload(size: 3 * 1024 * 1024)
let smallPayload = LoopbackTestServer.payload(size: 1024)

let server = LoopbackTestServer()
server.setHandler(path: "/ok.bin") { request in
    LoopbackTestServer.rangeResponse(fullBody: okPayload, request: request)
}
server.setHandler(path: "/flaky.bin") { request in
    if server.requestCount(path: "/flaky.bin") == 1 {
        // First attempt only: 200 + 1 MiB, then kill the socket.
        return LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: [
                "Content-Type": "application/octet-stream",
                "Accept-Ranges": "bytes",
                "Content-Length": "\(flakyPayload.count)",
            ],
            body: flakyPayload, dropAfterBytes: 1024 * 1024)
    }
    return LoopbackTestServer.rangeResponse(fullBody: flakyPayload, request: request)
}
server.setHandler(path: "/norange.bin") { _ in
    // Ignores Range entirely: always 200 + the full body.
    LoopbackTestServer.Response(
        status: 200, reason: "OK",
        headers: [
            "Content-Type": "application/octet-stream",
            "Content-Length": "\(flakyPayload.count)",
        ],
        body: flakyPayload)
}
server.setHandler(path: "/slow.bin") { _ in
    LoopbackTestServer.Response(
        status: 200, reason: "OK",
        headers: [
            "Content-Type": "application/octet-stream",
            "Content-Length": "\(slowPayload.count)",
        ],
        body: slowPayload, trickleChunk: 65536, trickleDelay: 0.05)
}
server.setHandler(path: "/flaky-data.bin") { _ in
    if server.requestCount(path: "/flaky-data.bin") == 1 {
        return LoopbackTestServer.Response(
            status: 200, reason: "OK",
            headers: [
                "Content-Type": "application/octet-stream",
                "Content-Length": "\(smallPayload.count)",
            ],
            body: smallPayload, dropAfterBytes: 100)
    }
    return LoopbackTestServer.Response(
        status: 200, reason: "OK",
        headers: [
            "Content-Type": "application/octet-stream",
            "Content-Length": "\(smallPayload.count)",
        ],
        body: smallPayload)
}
server.setDefaultHandler { _ in
    LoopbackTestServer.Response(
        status: 404, reason: "Not Found",
        headers: ["Content-Length": "9"], body: Data("not found".utf8))
}
try! server.start()
let base = server.baseURL
let dl = BruDownloader()

@MainActor
func run(_ name: String, _ body: () async throws -> Void) async {
    do {
        try await body()
        print("PASS \(name)")
    } catch {
        print("FAIL \(name): \(error)")
        failed += 1
    }
}

func requestsSince(_ mark: Int, path: String) -> [LoopbackTestServer.Request] {
    Array(server.requests.dropFirst(mark)).filter { $0.path == path }
}

// 1. Plain download: byte-exact, progress events, sidecar gone.
await run("plain download") {
    let dir = workDir.appendingPathComponent("plain", isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    var sawProgress = false
    var sawTotal = false
    let dest = try await dl.download(from: base.appendingPathComponent("ok.bin"),
                                     fileName: "ok.bin", directory: dir) { event in
        if case .progress(let d, let t) = event {
            if d > 0 { sawProgress = true }
            if t == 3145728 { sawTotal = true }
        }
    }
    check("plain dest name", dest.lastPathComponent == "ok.bin")
    check("plain byte-exact", try! Data(contentsOf: dest) == okPayload)
    check("plain progress events", sawProgress && sawTotal)
    check("plain sidecar removed",
          !fm.fileExists(atPath: dir.appendingPathComponent("ok.bin.bru-download.json").path))
    check("plain partial removed",
          !fm.fileExists(atPath: dir.appendingPathComponent("ok.bin.part").path))
}

// 2. (h) Flaky server: first attempt drops after 1 MiB; must retry
// with Range and finish byte-exact; a .retrying event must surface.
await run("flaky resume") {
    let dir = workDir.appendingPathComponent("flaky", isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    var sawRetrying = false
    var maxDownloaded: Int64 = 0
    let mark = server.requests.count
    let dest = try await dl.download(from: base.appendingPathComponent("flaky.bin"),
                                     fileName: "flaky.bin", directory: dir) { event in
        switch event {
        case .retrying(let attempt, let message):
            sawRetrying = true
            check("retrying attempt is 1", attempt == 1)
            check("retrying message", message == "Connection dropped — retrying…")
        case .progress(let d, _):
            maxDownloaded = max(maxDownloaded, d)
        }
    }
    check("flaky byte-exact", try! Data(contentsOf: dest) == flakyPayload)
    check("flaky saw retrying", sawRetrying)
    check("flaky progress crossed 1 MiB", maxDownloaded > 1048576)
    let seen = requestsSince(mark, path: "/flaky.bin")
    check("flaky took exactly 2 requests", seen.count == 2)
    check("flaky second request resumes at 1 MiB",
          seen.count == 2 && seen[1].rangeHeader == "bytes=1048576-")
    check("flaky first request had no Range", seen.first?.rangeHeader == nil)
}

// 3. (c) Resume across "restarts": pre-seeded partial + sidecar for
// a fresh downloader instance resumes (server sees Range).
await run("restart resume") {
    let dir = workDir.appendingPathComponent("restart", isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try! okPayload.prefix(2097152).write(to: dir.appendingPathComponent("ok.bin.part"))
    BruDownloadState(urlString: base.appendingPathComponent("ok.bin").absoluteString,
                     bytesDownloaded: 2097152, fileName: "ok.bin", totalBytes: 3145728)
        .save(to: dir.appendingPathComponent("ok.bin.bru-download.json"))
    let mark = server.requests.count
    let dest = try await BruDownloader().download(from: base.appendingPathComponent("ok.bin"),
                                                  fileName: "ok.bin", directory: dir) { _ in }
    check("restart byte-exact", try! Data(contentsOf: dest) == okPayload)
    let seen = requestsSince(mark, path: "/ok.bin")
    check("restart took 1 request", seen.count == 1)
    check("restart resumed at 2 MiB",
          seen.first?.rangeHeader == "bytes=2097152-")
}

// 4. (c/e) Stale sidecar (URL mismatch) -> partial discarded, fresh
// download with no Range header.
await run("url mismatch discards partial") {
    let dir = workDir.appendingPathComponent("mismatch", isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try! Data(repeating: 0, count: 1000).write(to: dir.appendingPathComponent("ok.bin.part"))
    BruDownloadState(urlString: "https://example.com/other.ipa",
                     bytesDownloaded: 1000, fileName: "ok.bin", totalBytes: 3145728)
        .save(to: dir.appendingPathComponent("ok.bin.bru-download.json"))
    let mark = server.requests.count
    let dest = try await dl.download(from: base.appendingPathComponent("ok.bin"),
                                     fileName: "ok.bin", directory: dir) { _ in }
    check("mismatch byte-exact", try! Data(contentsOf: dest) == okPayload)
    let seen = requestsSince(mark, path: "/ok.bin")
    check("mismatch took 1 request", seen.count == 1)
    check("mismatch first request had no Range", seen.first?.rangeHeader == nil)
}

// 5. (c/e) Sidecar-less partial -> discarded, fresh download.
await run("sidecar-less partial discarded") {
    let dir = workDir.appendingPathComponent("nosidecar", isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try! Data(repeating: 0, count: 1000).write(to: dir.appendingPathComponent("ok.bin.part"))
    let mark = server.requests.count
    let dest = try await dl.download(from: base.appendingPathComponent("ok.bin"),
                                     fileName: "ok.bin", directory: dir) { _ in }
    check("nosidecar byte-exact", try! Data(contentsOf: dest) == okPayload)
    let seen = requestsSince(mark, path: "/ok.bin")
    check("nosidecar first request had no Range", seen.first?.rangeHeader == nil)
}

// 6. (c/e) Sidecar naming a different fileName -> discarded.
await run("fileName mismatch discards partial") {
    let dir = workDir.appendingPathComponent("wrongname", isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try! okPayload.prefix(1048576).write(to: dir.appendingPathComponent("ok.bin.part"))
    BruDownloadState(urlString: base.appendingPathComponent("ok.bin").absoluteString,
                     bytesDownloaded: 1048576, fileName: "other.bin", totalBytes: 3145728)
        .save(to: dir.appendingPathComponent("ok.bin.bru-download.json"))
    let mark = server.requests.count
    let dest = try await dl.download(from: base.appendingPathComponent("ok.bin"),
                                     fileName: "ok.bin", directory: dir) { _ in }
    check("wrongname byte-exact", try! Data(contentsOf: dest) == okPayload)
    let seen = requestsSince(mark, path: "/ok.bin")
    check("wrongname first request had no Range", seen.first?.rangeHeader == nil)
}

// 7. (c) Server ignores Range (200 instead of 206): the client asked
// to resume, the partial is discarded, the file restarts from zero
// and is still byte-exact.
await run("range ignored -> restart from zero") {
    let dir = workDir.appendingPathComponent("norange", isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try! flakyPayload.prefix(1048576).write(to: dir.appendingPathComponent("norange.bin.part"))
    BruDownloadState(urlString: base.appendingPathComponent("norange.bin").absoluteString,
                     bytesDownloaded: 1048576, fileName: "norange.bin", totalBytes: 3145728)
        .save(to: dir.appendingPathComponent("norange.bin.bru-download.json"))
    let mark = server.requests.count
    let dest = try await dl.download(from: base.appendingPathComponent("norange.bin"),
                                     fileName: "norange.bin", directory: dir) { _ in }
    check("norange byte-exact", try! Data(contentsOf: dest) == flakyPayload)
    let seen = requestsSince(mark, path: "/norange.bin")
    check("norange took 1 request", seen.count == 1)
    check("norange client did ask to resume",
          seen.first?.rangeHeader == "bytes=1048576-")
}

// 8. 404: no retry, BruDownloadError.httpStatus, friendly message,
// partial + sidecar dropped.
await run("404 no retry") {
    let dir = workDir.appendingPathComponent("missing", isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let mark = server.requests.count
    do {
        _ = try await dl.download(from: base.appendingPathComponent("missing.bin"),
                                  fileName: "missing.bin", directory: dir) { _ in }
        check("404 throws", false)
    } catch let e as BruDownloadError {
        if case .httpStatus(let code) = e {
            check("404 code", code == 404)
        } else { check("404 is httpStatus", false) }
        check("404 friendly",
              e.userMessage == "This file is no longer available from the source.")
    } catch {
        check("404 is BruDownloadError", false)
    }
    check("404 took exactly 1 request", requestsSince(mark, path: "/missing.bin").count == 1)
    check("404 partial dropped",
          !fm.fileExists(atPath: dir.appendingPathComponent("missing.bin.part").path))
    check("404 sidecar dropped",
          !fm.fileExists(atPath: dir.appendingPathComponent("missing.bin.bru-download.json").path))
}

// 9. Cancel mid-download: CancellationError, partial + sidecar kept.
await run("cancel keeps partial") {
    let dir = workDir.appendingPathComponent("cancel", isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let task = Task {
        try await dl.download(from: base.appendingPathComponent("slow.bin"),
                              fileName: "slow.bin", directory: dir) { _ in }
    }
    try? await Task.sleep(nanoseconds: 300_000_000)
    task.cancel()
    do {
        _ = try await task.value
        check("cancel throws", false)
    } catch is CancellationError {
        check("cancel throws CancellationError", true)
    } catch {
        check("cancel throws CancellationError (got \(error))", false)
    }
    let partial = dir.appendingPathComponent("slow.bin.part")
    let sidecar = dir.appendingPathComponent("slow.bin.bru-download.json")
    let partialSize = (try? fm.attributesOfItem(atPath: partial.path)[.size] as? NSNumber)?.int64Value ?? 0
    check("cancel partial kept non-empty", partialSize > 0)
    check("cancel partial is a prefix of the payload",
          partialSize < Int64(slowPayload.count)
            && (try? Data(contentsOf: partial)) == slowPayload.prefix(Int(partialSize)))
    check("cancel sidecar kept", BruDownloadState.load(from: sidecar) != nil)
}

// 10. fetchData: plain + 404 passthrough + one transient retry.
await run("fetchData plain") {
    let (data, resp) = try await dl.fetchData(from: base.appendingPathComponent("ok.bin"))
    check("fetchData bytes", data.count == 3145728)
    check("fetchData byte-exact", data == okPayload)
    check("fetchData status", (resp as? HTTPURLResponse)?.statusCode == 200)
}
await run("fetchData 404 passthrough") {
    let (data, resp) = try await dl.fetchData(from: base.appendingPathComponent("missing.bin"))
    check("fetchData 404 status", (resp as? HTTPURLResponse)?.statusCode == 404)
    check("fetchData 404 body", data == Data("not found".utf8))
}
await run("fetchData one transient retry") {
    let mark = server.requests.count
    let (data, resp) = try await dl.fetchData(from: base.appendingPathComponent("flaky-data.bin"))
    check("fetchData retry byte-exact", data == smallPayload)
    check("fetchData retry status", (resp as? HTTPURLResponse)?.statusCode == 200)
    check("fetchData retry took 2 requests",
          requestsSince(mark, path: "/flaky-data.bin").count == 2)
}

// MARK: - Summary

server.stop()
try? fm.removeItem(at: workDir)
print("BruDownloaderHostTest: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }

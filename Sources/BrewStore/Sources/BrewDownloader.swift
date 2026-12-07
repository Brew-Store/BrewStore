// BruDownloader.swift
//
// BrewStore — reliable downloads (v1.0.3).
//
// Replaces the single-shot `URLSession.shared.download(from:)` calls
// in TodayView / TweaksView. Every download is streamed to a partial
// file in chunks, so a dropped connection (-1005), timeout (-1001)
// or offline moment (-1009) does not lose the bytes already fetched:
// the downloader retries (up to 3 attempts, 1s / 3s / 8s backoff)
// with a `Range:` resume, and a sidecar state file lets a later
// download — even after an app restart — pick up where the last one
// stopped.
//
// The pure pieces (transient classifier, backoff schedule, progress
// math, sidecar Codable) are static and need no network, so host
// tests can exercise them directly. The engine itself is one code
// path on iOS and Linux: a data task + delegate (URLSession.bytes
// does not exist in swift-corelibs-foundation, so it is not used).
// `waitsForConnectivity` is Apple-only and guarded accordingly.
//
// Certificate-only signing. No Apple ID, no AltSign, no Tor/onion
// code anywhere in this app.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Progress

/// One progress event for a download in flight.
enum BruDownloadProgress: Equatable {
    /// Bytes on disk so far; `total` is nil when the server did not
    /// report a length.
    case progress(downloaded: Int64, total: Int64?)
    /// A transient failure just happened; the downloader is backing
    /// off and will resume. `attempt` is the attempt that failed.
    case retrying(attempt: Int, message: String)
}

// MARK: - Resume state (sidecar)

/// Small JSON sidecar written next to each partial download
/// (`<fileName>.bru-download.json`): lets a new download request
/// for the same URL resume from the partial file instead of
/// starting over, across app restarts. Tolerant load: any bad or
/// missing file decodes to nil and the download starts from zero.
struct BruDownloadState: Codable, Equatable {
    var urlString: String
    var bytesDownloaded: Int64
    var fileName: String
    var totalBytes: Int64?

    static func load(from url: URL) -> BruDownloadState? {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(BruDownloadState.self, from: data) else {
            return nil
        }
        return state
    }

    /// Best-effort atomic write. A failed save is logged, never
    /// thrown: the partial file is still usable, the next attempt
    /// re-derives the offset from its size on disk.
    func save(to url: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            BruDownloader.log("Could not save download state to \(url.lastPathComponent): \(error)")
        }
    }
}

// MARK: - Error

/// Final download failure. The user-facing message is always
/// friendly — the raw `localizedDescription` of the underlying
/// error is never shown. `underlyingError` is kept for the log.
enum BruDownloadError: Error {
    /// Retries exhausted, or a non-transient failure.
    case failed(underlying: Error?)
    /// The server answered with a non-2xx status (no retry).
    case httpStatus(Int)
    /// v1.0.11: a download for this exact destination file is
    /// already running (see the in-flight claim in download()).
    case alreadyDownloading

    var userMessage: String {
        switch self {
        case .failed:
            return "Download failed. Check your connection and tap Retry."
        case .httpStatus(let code) where code == 404:
            return "This file is no longer available from the source."
        case .httpStatus:
            return "Download failed. Check your connection and tap Retry."
        case .alreadyDownloading:
            return "This file is already downloading."
        }
    }

    var underlyingError: Error? {
        switch self {
        case .failed(let error): return error
        case .httpStatus: return nil
        case .alreadyDownloading: return nil
        }
    }
}

extension BruDownloadError: LocalizedError {
    var errorDescription: String? { userMessage }
}

// MARK: - Downloader

/// Resumable, retrying file downloader. Dependency-injectable: pass
/// a custom `URLSession` (e.g. one with a stub URLProtocol) for
/// tests; the default session is configured for flaky mobile
/// networks (waits for connectivity, 30s request / 1800s resource
/// timeouts).
struct BruDownloader {
    static let shared = BruDownloader()

    /// Attempts per download, including the first try.
    var maxAttempts: Int = 3

    private let session: URLSession

    init(session: URLSession? = nil) {
        self.session = session ?? URLSession(configuration: Self.makeConfiguration())
    }

    static func makeConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 1800
        #if !os(Linux)
        // Setter does not exist in swift-corelibs-foundation.
        config.waitsForConnectivity = true
        #endif
        return config
    }

    static func log(_ message: String) {
        print("[BruDownloader] \(message)")
    }

    // MARK: Pure helpers (host-testable, no network)

    /// True for the transient failures worth retrying. Never true
    /// for HTTP errors, bad certificates, or user cancellation.
    static func isTransient(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let downloadError = error as? BruDownloadError {
            return downloadError.underlyingError.map(isTransient) ?? false
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut,              // -1001
                 .cannotFindHost,        // -1003
                 .cannotConnectToHost,   // -1004
                 .networkConnectionLost, // -1005
                 .dnsLookupFailed,       // -1006
                 .notConnectedToInternet, // -1009
                 // -1 / .unknown: swift-corelibs-foundation maps
                 // libcurl transport breaks (CURLE_PARTIAL_FILE,
                 // CURLE_RECV_ERROR, …) to -1 instead of -1005 —
                 // "transfer closed with N bytes remaining to read".
                 // On Apple platforms the same break is -1005.
                 .unknown:
                return true
            default:
                return false
            }
        }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        switch nsError.code {
        case NSURLErrorTimedOut, NSURLErrorCannotFindHost,
             NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
             NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet,
             NSURLErrorUnknown:
            return true
        default:
            return false
        }
    }

    /// Backoff before the next attempt: 1s after attempt 1, 3s
    /// after attempt 2, 8s after attempt 3 and later.
    static func backoffDelay(forAttempt attempt: Int) -> TimeInterval {
        switch attempt {
        case 1: return 1
        case 2: return 3
        default: return 8
        }
    }

    /// 0...1, or nil when the total is unknown (or invalid).
    static func progressFraction(downloaded: Int64, total: Int64?) -> Double? {
        guard let total, total > 0, downloaded >= 0 else { return nil }
        return min(1.0, Double(downloaded) / Double(total))
    }

    /// "128 MB / 310 MB · 41%", or "128 MB downloaded" when the
    /// total is unknown. One place so all four call sites agree.
    static func progressText(downloaded: Int64, total: Int64?) -> String {
        let done = megabytes(downloaded)
        guard let total else { return "\(done) downloaded" }
        let percent = progressFraction(downloaded: downloaded, total: total)
            .map { Int(($0 * 100).rounded()) } ?? 0
        return "\(done) / \(megabytes(total)) · \(percent)%"
    }

    /// "128 MB" / "512 KB" / "900 B", base-1024, no decimals.
    static func megabytes(_ bytes: Int64) -> String {
        let value = max(0, bytes)
        if value >= 1_073_741_824 { return "\(value / 1_073_741_824) GB" }
        if value >= 1_048_576 { return "\(value / 1_048_576) MB" }
        if value >= 1_024 { return "\(value / 1_024) KB" }
        return "\(value) B"
    }

    // MARK: Small fetch (source refresh)

    /// `URLSession.data(from:)` with ONE retry on transient
    /// errors. The original error is rethrown on final failure —
    /// callers keep their own error text (e.g. BrewStores'
    /// `errorMessage`).
    func fetchData(from url: URL) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(from: url)
        } catch {
            guard Self.isTransient(error) else { throw error }
            Self.log("fetchData transient failure for \(url.absoluteString) (\(error)); one retry")
            try await Task.sleep(nanoseconds: 1_000_000_000)
            return try await session.data(from: url)
        }
    }

    // MARK: File download

    /// Download `url` into `directory/fileName`, resuming from a
    /// partial file + sidecar when one exists for the same URL.
    /// Progress is reported on the main actor. Cancellation throws
    /// `CancellationError` and keeps the partial file + sidecar so
    /// a later tap resumes. Final failure throws `BruDownloadError`
    /// (friendly message, underlying error kept for the log).
    /// Returns the finished file URL on success.
    ///
    /// v1.0.11: one download per destination file at a time. The
    /// row Get button and the detail sheet's Get button keep
    /// separate `downloadingIDs` state, and the same app can be
    /// listed by two sources — so two callers could download the
    /// same destination concurrently, both appending to the one
    /// `.part` file (interleaved/corrupt bytes, and each
    /// attempt's size check then fails against the shared file).
    /// The second caller gets `.alreadyDownloading` at once
    /// instead of corrupting the first download's partial file.
    /// The claim is keyed by destination path (same path = same
    /// file), released in a defer so every exit path frees it.
    private static var activeDownloads: Set<String> = []
    private static let activeDownloadsLock = NSLock()

    func download(from url: URL, fileName: String, directory: URL,
                  onProgress: @escaping @MainActor (BruDownloadProgress) -> Void) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let partialURL = directory.appendingPathComponent(fileName + ".part")
        let stateURL = directory.appendingPathComponent(fileName + ".bru-download.json")
        let finalURL = directory.appendingPathComponent(fileName)

        Self.activeDownloadsLock.lock()
        let alreadyRunning = Self.activeDownloads.contains(finalURL.path)
        if !alreadyRunning { Self.activeDownloads.insert(finalURL.path) }
        Self.activeDownloadsLock.unlock()
        guard !alreadyRunning else { throw BruDownloadError.alreadyDownloading }
        defer {
            Self.activeDownloadsLock.lock()
            Self.activeDownloads.remove(finalURL.path)
            Self.activeDownloadsLock.unlock()
        }

        // Resume: the sidecar must name this exact URL; the bytes
        // on disk are the truth about how far the last attempt got.
        var offset: Int64 = 0
        var totalBytes: Int64?
        if fm.fileExists(atPath: partialURL.path) {
            if let state = BruDownloadState.load(from: stateURL),
               state.urlString == url.absoluteString,
               state.fileName == fileName {
                offset = Self.fileSize(of: partialURL)
                totalBytes = state.totalBytes
                if offset > 0 {
                    Self.log("Resuming \(fileName) from \(offset) bytes")
                }
            } else {
                // Unverifiable partial (URL changed, or the sidecar
                // is gone): start over rather than serve wrong bytes.
                Self.log("Discarding unverifiable partial for \(fileName)")
                try? fm.removeItem(at: partialURL)
                try? fm.removeItem(at: stateURL)
            }
        }
        if !fm.fileExists(atPath: partialURL.path) {
            _ = fm.createFile(atPath: partialURL.path, contents: nil)
        }
        // Sidecar up front, so a kill mid-download still resumes.
        BruDownloadState(urlString: url.absoluteString, bytesDownloaded: offset,
                         fileName: fileName, totalBytes: totalBytes).save(to: stateURL)

        var lastError: Error?
        var attempt = 1
        while attempt <= maxAttempts {
            try Task.checkCancellation()
            await onProgress(.progress(downloaded: offset, total: totalBytes))
            let attemptStartOffset = offset
            do {
                let result = try await runAttempt(
                    url: url, fileName: fileName, partialURL: partialURL, stateURL: stateURL,
                    offset: offset, totalBytes: totalBytes, onProgress: onProgress)
                if result.statusCode != 0 && !(200...299).contains(result.statusCode) {
                    throw BruDownloadError.httpStatus(result.statusCode)
                }
                // The bytes on disk are the truth: if a write was
                // lost (e.g. disk full) the size will not match.
                let actual = Self.fileSize(of: partialURL)
                guard actual == result.downloadedTotal else {
                    throw URLError(.networkConnectionLost)
                }
                if let total = result.totalBytes, result.downloadedTotal < total {
                    // Stream ended early without an error.
                    throw URLError(.networkConnectionLost)
                }
                offset = result.downloadedTotal
                totalBytes = result.totalBytes ?? totalBytes
                if fm.fileExists(atPath: finalURL.path) {
                    try? fm.removeItem(at: finalURL)
                }
                try fm.moveItem(at: partialURL, to: finalURL)
                try? fm.removeItem(at: stateURL)
                return finalURL
            } catch {
                if error is CancellationError
                    || (error as? URLError)?.code == .cancelled
                    || Task.isCancelled {
                    // User cancelled: keep the partial + sidecar.
                    BruDownloadState(urlString: url.absoluteString, bytesDownloaded: offset,
                                     fileName: fileName, totalBytes: totalBytes).save(to: stateURL)
                    throw CancellationError()
                }
                if error is BruDownloadError {
                    // HTTP status: retrying would fail the same way.
                    // Drop the partial + sidecar.
                    try? fm.removeItem(at: partialURL)
                    try? fm.removeItem(at: stateURL)
                    throw error
                }
                // Second layer beyond the classifier: if this attempt
                // received bytes and then died, the transport broke
                // mid-stream — resume the missing tail whatever the
                // exact error code was. (A cert failure or a bad URL
                // makes no progress, so this cannot mask those.)
                let currentSize = Self.fileSize(of: partialURL)
                let madeProgress = currentSize > attemptStartOffset
                guard Self.isTransient(error) || madeProgress, attempt < maxAttempts else {
                    // Non-transient, or retries exhausted. Keep the
                    // partial + sidecar so a later manual Retry tap
                    // resumes instead of starting over.
                    BruDownloadState(urlString: url.absoluteString, bytesDownloaded: currentSize,
                                     fileName: fileName, totalBytes: totalBytes).save(to: stateURL)
                    Self.log("Download failed for \(fileName): \(error)")
                    throw BruDownloadError.failed(underlying: error)
                }
                lastError = error
                // The delegate appended everything it received before
                // the drop; the next attempt resumes from the file.
                offset = currentSize
                BruDownloadState(urlString: url.absoluteString, bytesDownloaded: offset,
                                 fileName: fileName, totalBytes: totalBytes).save(to: stateURL)
                await onProgress(.retrying(attempt: attempt, message: "Connection dropped — retrying…"))
                Self.log("Attempt \(attempt) for \(fileName) failed (\(error)); retrying in \(Self.backoffDelay(forAttempt: attempt))s from \(offset) bytes")
                try await Task.sleep(nanoseconds: UInt64(Self.backoffDelay(forAttempt: attempt) * 1_000_000_000))
                attempt += 1
            }
        }
        throw BruDownloadError.failed(underlying: lastError)
    }

    // MARK: One attempt

    private func runAttempt(url: URL, fileName: String, partialURL: URL, stateURL: URL,
                            offset: Int64, totalBytes: Int64?,
                            onProgress: @escaping @MainActor (BruDownloadProgress) -> Void) async throws -> BruAttemptResult {
        var request = URLRequest(url: url)
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        // The delegate runs off-main: hop progress to the main actor.
        let syncProgress: (BruDownloadProgress) -> Void = { event in
            Task { @MainActor in onProgress(event) }
        }
        let stateSaver: (Int64, Int64?) -> Void = { downloaded, total in
            BruDownloadState(urlString: url.absoluteString, bytesDownloaded: downloaded,
                             fileName: fileName, totalBytes: total).save(to: stateURL)
        }
        let delegate = BruDownloadAttemptDelegate(
            partialURL: partialURL, baseOffset: offset, totalBytes: totalBytes,
            progress: syncProgress, stateSaver: stateSaver)
        // A fresh session per attempt: the delegate is fixed at
        // session creation, and the injected session's configuration
        // (timeouts, stub protocol classes) is preserved.
        let attemptSession = URLSession(configuration: session.configuration,
                                        delegate: delegate, delegateQueue: nil)
        defer { attemptSession.finishTasksAndInvalidate() }
        let task = attemptSession.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }

    private static func fileSize(of url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}

/// One streaming attempt, handed back as a tuple.
private typealias BruAttemptResult = (statusCode: Int, totalBytes: Int64?, downloadedTotal: Int64)

/// Data-task delegate for one attempt. Appends every received chunk
/// to the partial file as it arrives, so a mid-download failure
/// keeps every byte received so far. Also handles the server
/// answering 200 to a Range request (Range ignored): the partial
/// file is discarded and the attempt restarts from zero in place.
/// Callbacks run on the session's serial delegate queue; shared
/// state is still locked because `start` runs on another thread.
private final class BruDownloadAttemptDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let partialURL: URL
    private let progress: (BruDownloadProgress) -> Void
    private let stateSaver: (Int64, Int64?) -> Void
    private let lock = NSLock()

    private var fileHandle: FileHandle?
    private var baseOffset: Int64
    private var downloadedTotal: Int64
    private var totalBytes: Int64?
    private var statusCode: Int = 0
    private var lastEmittedDownloaded: Int64 = 0
    private var lastSavedDownloaded: Int64 = 0
    private var continuation: CheckedContinuation<BruAttemptResult, Error>?
    private var resumed = false

    init(partialURL: URL, baseOffset: Int64, totalBytes: Int64?,
         progress: @escaping (BruDownloadProgress) -> Void,
         stateSaver: @escaping (Int64, Int64?) -> Void) {
        self.partialURL = partialURL
        self.baseOffset = baseOffset
        self.downloadedTotal = baseOffset
        self.totalBytes = totalBytes
        self.progress = progress
        self.stateSaver = stateSaver
        self.lastEmittedDownloaded = baseOffset
        self.lastSavedDownloaded = baseOffset
    }

    /// Wire the continuation, open the partial file for appending,
    /// and start the task. If the file cannot be opened the
    /// continuation fails at once and the task never starts.
    func start(task: URLSessionDataTask, continuation: CheckedContinuation<BruAttemptResult, Error>) {
        lock.lock()
        self.continuation = continuation
        if let handle = FileHandle(forWritingAtPath: partialURL.path) {
            handle.seekToEndOfFile()
            self.fileHandle = handle
            lock.unlock()
            task.resume()
        } else {
            lock.unlock()
            resume(throwing: BruDownloadError.failed(underlying: nil))
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if let http = response as? HTTPURLResponse {
            statusCode = http.statusCode
            if http.statusCode == 206,
               let range = http.value(forHTTPHeaderField: "Content-Range"),
               let total = Self.contentRangeTotal(range) {
                totalBytes = total
            } else if http.statusCode == 200 {
                if http.expectedContentLength >= 0 {
                    totalBytes = http.expectedContentLength
                }
                if baseOffset > 0 {
                    // Server ignored our Range request: the bytes
                    // arriving are the whole file from zero.
                    BruDownloader.log("Server ignored Range (HTTP 200); restarting \(partialURL.lastPathComponent) from zero")
                    fileHandle?.closeFile()
                    try? FileManager.default.removeItem(at: partialURL)
                    _ = FileManager.default.createFile(atPath: partialURL.path, contents: nil)
                    fileHandle = FileHandle(forWritingAtPath: partialURL.path)
                    baseOffset = 0
                    downloadedTotal = 0
                    lastEmittedDownloaded = 0
                    lastSavedDownloaded = 0
                }
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        defer { lock.unlock() }
        // Non-2xx bodies are error pages: never append them.
        guard statusCode == 0 || (200...299).contains(statusCode),
              let handle = fileHandle else { return }
        handle.write(data)
        downloadedTotal += Int64(data.count)
        if downloadedTotal - lastEmittedDownloaded >= 256 * 1024 {
            lastEmittedDownloaded = downloadedTotal
            progress(.progress(downloaded: downloadedTotal, total: totalBytes))
        }
        if downloadedTotal - lastSavedDownloaded >= 1_048_576 {
            lastSavedDownloaded = downloadedTotal
            stateSaver(downloadedTotal, totalBytes)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        fileHandle?.closeFile()
        fileHandle = nil
        let downloaded = downloadedTotal
        let total = totalBytes
        let code = statusCode
        lock.unlock()
        // Final totals, then a save so the sidecar is exact even if
        // this attempt ended in an error.
        progress(.progress(downloaded: downloaded, total: total))
        stateSaver(downloaded, total)
        if let error {
            resume(throwing: error)
        } else {
            resume(returning: (code, total, downloaded))
        }
    }

    // MARK: Helpers

    private func resume(returning result: BruAttemptResult) {
        lock.lock()
        guard !resumed, let continuation else { lock.unlock(); return }
        resumed = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: result)
    }

    private func resume(throwing error: Error) {
        lock.lock()
        guard !resumed, let continuation else { lock.unlock(); return }
        resumed = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(throwing: error)
    }

    /// "bytes 123-456/789" -> 789. Nil when the total is "*" or
    /// the header does not parse.
    private static func contentRangeTotal(_ header: String) -> Int64? {
        guard let slash = header.lastIndex(of: "/") else { return nil }
        return Int64(header[header.index(after: slash)...])
    }
}

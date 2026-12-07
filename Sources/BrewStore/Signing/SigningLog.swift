// SigningLog.swift
//
// BrewStore — signing log. Written for BrewStore v1.0.0 (not a copy).
//
// Feather's Zsign calls `SigningLog.shared.info(...)`.
// Feather's own SigningLog is an ObservableObject tied to its Core Data
// app; BrewStore does not have that, so this file provides a small
// stand-in with the same call shape: a thread-safe line buffer that the
// signing UI observes through BruSigningLog (below). No secrets are
// ever logged: callers must not pass passwords, .p12 bytes or keys.

import Foundation
import OSLog

/// Minimal drop-in for the `SigningLog.shared.info(_:)` calls in the
/// signing engine (BruSigningEngine.swift) and Zsign.
final class SigningLog {
    static let shared = SigningLog()
    private let queue = DispatchQueue(label: "com.speakthepeak.brewstore.signinglog")
    private let logger = Logger(subsystem: "com.speakthepeak.brewstore", category: "Signing")
    private var lines: [String] = []

    private init() {}

    /// Nonisolated: called from the signer's async work. Never pass a secret.
    func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        queue.sync {
            lines.append(message)
            if lines.count > 500 { lines.removeFirst(lines.count - 500) }
        }
        NotificationCenter.default.post(name: BruSigningLog.didChange, object: nil)
    }

    func snapshot() -> [String] {
        queue.sync { lines }
    }

    func clear() {
        queue.sync { lines.removeAll() }
        NotificationCenter.default.post(name: BruSigningLog.didChange, object: nil)
    }
}

/// Static convenience used by the adapted CertificateReader
/// (BruSigningLog.log(...) — same buffer as SigningLog).
enum BruSigningLog {
    static let didChange = Notification.Name("BrewStoreSigningLogDidChange")

    static func log(_ message: String) {
        SigningLog.shared.info(message)
    }
}

/// Observable log for the signing UI. Observes SigningLog's change
/// notification and republishes the lines on the main actor.
@MainActor
final class SigningLogStore: ObservableObject {
    @Published private(set) var lines: [String] = []

    init() {
        lines = SigningLog.shared.snapshot()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refresh),
            name: BruSigningLog.didChange,
            object: nil
        )
    }

    @objc private func refresh() {
        lines = SigningLog.shared.snapshot()
    }

    func clear() {
        SigningLog.shared.clear()
    }
}

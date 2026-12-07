// OnDevicePairing.swift
//
// BrewStore — on-device pairing for v1.0.2. PORT of Feather's
// OnDevicePairing.swift (Ryuk's, @available(iOS 27.0, *)), adapted
// for BrewStore — not a reinvention.
//
// What it does: advertises `_remotepairing-pairable-host._tcp` via
// DNSServiceRegister, listens on a loopback socket, shows the pairing
// PIN (notification + in-app state), accepts only loopback
// connections (any iPhone on the network can see the service; only
// this device may pair), and writes the pairing file with
// rp_pairing_file_write to HeartbeatManager.pairingFile(), then
// starts the heartbeat. No computer is involved.
//
// Adaptations from the Feather original (everything else is a
// faithful port, including the 10-minute timeout, Cancel, the
// loopback-only guard, and the session-guard machinery):
//   - host name "FeatherPlus" -> "BrewStore"
//   - notification ID "RyukSign.pairing" -> "BrewStore.pairing"
//     (see BruPairingConstants in BruPairingSupport.swift)
//   - FPPairingSource -> a SigningLog line (BrewStore has no
//     pairing-source store; the pairing file's existence is the state)
//   - FileLogger -> SigningLog.shared.info
//   - BackgroundTaskManager -> a plain UIBackgroundTaskIdentifier
//     begin/end pair (same job: keep the app alive while pairing)
//   - `.localized(...)` -> plain strings (BrewStore has no .localized)
//   - the TXT-record builder -> shared bruPairingTXTRecord(fromPlist:)
//     in BruPairingSupport.swift (host-testable)
//   - the SwiftUI section -> BruOnDevicePairingView below, rebuilt
//     as a VStack block (BruSigningFlowView is VStack-based, not a
//     Form/List, so Feather's Section does not fit)
//
// Certificate-only pairing support. It only creates the pairing
// file the certificate install path (InstallationProxy) needs.
// No account-based sign-in is involved anywhere in this feature.
// Below iOS 27 this code is never reached: the UI gates
// with #available(iOS 27.0, *), and BrewStore's min iOS is 17.0,
// so the iOS 27 code must stay availability-gated.

// v1.0.3: the advertisement result is no longer swallowed —
// _advertise returns the DNSServiceRegister error code, the
// pairing fails fast on error, and the view shows a diagnostics
// line (iOS version, advertising result, Local Network prompt
// state, PIN notification state, Developer Mode checklist) so the
// next report can say exactly which step failed. Pairing start
// also triggers the Local Network permission prompt (Bonjour
// browse) — v1.0.2 never asked, because Info.plist lacked
// NSLocalNetworkUsageDescription entirely. Developer Mode cannot
// be read by apps, so the UI says so instead of guessing.
import SwiftUI
import UIKit
import UserNotifications
import dnssd
import IDevice
import IDeviceSwift

@available(iOS 27.0, *)
@MainActor
final class OnDevicePairing: ObservableObject {
    static let shared = OnDevicePairing()

    enum State: Equatable {
        case idle
        case waiting
        case pin(String)
        case paired
        case failed(String)

        var isActive: Bool {
            switch self {
            case .waiting, .pin: true
            default: false
            }
        }
    }

    @Published private(set) var state: State = .idle

    /// v1.0.3: the DNSServiceRegister result, recorded instead of
    /// swallowed. v1.0.2's _advertise ignored the error code, so a
    /// failed registration left the UI on "Waiting for Settings…"
    /// until the 10-minute timeout with nothing to report.
    @Published private(set) var advertiseStatus: BruPairingAdvertiseStatus = .notStarted
    /// v1.0.3: notification authorization as read from the system.
    /// "denied" means the PIN only ever shows in the app.
    @Published private(set) var notificationStatus: String = "unknown"
    /// v1.0.3: true once the app has triggered the Local Network
    /// prompt (Bonjour browse). iOS has no API to read whether the
    /// user allowed it — the diagnostics line says where to check.
    @Published private(set) var localNetworkPromptTriggered = false

    /// One diagnostics line for the pairing section, built from the
    /// facts the app can actually know. Distinguishes advertising
    /// failed vs. permission vs. Developer Mode vs. everything fine
    /// but iOS still not listing the entry.
    var diagnosticsLine: String {
        bruPairingDiagnosticsLine(BruPairingDiagnostics(
            iosVersion: UIDevice.current.systemVersion,
            advertising: advertiseStatus,
            localNetworkPromptTriggered: localNetworkPromptTriggered,
            notificationStatus: notificationStatus,
            pairingState: stateLabel
        ))
    }

    var stateLabel: String {
        switch state {
        case .idle: return "idle"
        case .waiting: return "waiting for Settings"
        case .pin: return "PIN shown"
        case .paired: return "paired"
        case .failed(let message): return "failed: \(message)"
        }
    }

    private var _localNetworkTrigger: LocalNetworkPromptTrigger?

    private var _session = UUID()
    private var _connection: Int32 = -1
    private var _service: DNSServiceRef?
    private var _backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var _timeout: Task<Void, Never>?

    nonisolated private static let _serviceType = BruPairingConstants.serviceType
    nonisolated private static let _hostName = BruPairingConstants.hostName
    nonisolated private static let _notificationID = BruPairingConstants.notificationID

    // MARK: Control

    func start() {
        guard !state.isActive else { return }

        let session = UUID()
        _session = session
        state = .waiting
        advertiseStatus = .notStarted

        // v1.0.3: Local Network permission is the gate for BOTH the
        // Bonjour advertisement and the OTA server, and v1.0.2 never
        // asked for it — Info.plist had no
        // NSLocalNetworkUsageDescription, so the prompt could never
        // appear and the broadcast could silently never leave the
        // app. A Bonjour browse triggers the system prompt (now
        // that the key exists); without a grant, Settings cannot
        // see the service. The prompt appears at most once — if
        // the user tapped Don't Allow, the diagnostics line says
        // where to turn it on.
        _triggerLocalNetworkPrompt()

        // v1.0.3: record whether the PIN notification can actually
        // fire. requestAuthorization's result was ignored in v1.0.2,
        // so a denied notification permission silently meant the
        // PIN only ever appeared in the app.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            Task { @MainActor [weak self] in
                self?.notificationStatus = granted ? "allowed" : "denied — the PIN shows in the app only"
            }
        }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // requestAuthorization above may still be in flight;
                // only overwrite while the status is still unknown.
                if self.notificationStatus == "unknown" {
                    switch settings.authorizationStatus {
                    case .authorized: self.notificationStatus = "allowed"
                    case .denied: self.notificationStatus = "denied — the PIN shows in the app only"
                    case .notDetermined: self.notificationStatus = "not asked yet"
                    default: self.notificationStatus = "unknown"
                    }
                }
            }
        }
        _backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "BrewStore Pairing") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self._post(title: "Pairing paused", body: "Open BrewStore to finish pairing.", timeSensitive: false)
                self._endBackgroundTask()
            }
        }
        _timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(BruPairingConstants.timeoutSeconds))
            guard !Task.isCancelled else { return }
            self?._finish(.failure(PairingError("Pairing timed out")), session: session)
        }

        // Pairing blocks on sockets until Settings finishes, keep it off the cooperative pool.
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self._pair(session: session)
            Task { @MainActor in self._finish(result, session: session) }
        }
    }

    func cancel() {
        guard state.isActive else { return }
        _session = UUID()
        _teardown()
        advertiseStatus = .notStarted
        state = .idle
    }

    /// Start a short Bonjour browse for the pairing service type.
    /// Browsing is what makes iOS show the Local Network permission
    /// prompt (once the NSLocalNetworkUsageDescription key exists —
    /// v1.0.2 lacked it). The browse is discovery-only and stops
    /// after 10s; the trigger object is retained until pairing ends.
    private func _triggerLocalNetworkPrompt() {
        let trigger = LocalNetworkPromptTrigger()
        _localNetworkTrigger = trigger
        trigger.start()
        localNetworkPromptTriggered = true
        SigningLog.shared.info("Pairing: Local Network prompt requested (Bonjour browse for \(BruPairingConstants.serviceType)). If you tapped Don't Allow, turn it on in Settings › BrewStore › Local Network.")
    }

    func reset() {
        try? FileManager.default.removeItem(atPath: HeartbeatManager.pairingFile())
        state = .idle
    }

    // MARK: Flow

    private func _finish(_ result: Result<Void, PairingError>?, session: UUID) {
        guard _session == session, let result else { return }
        _session = UUID()
        _teardown()

        switch result {
        case .success:
            state = .paired
            SigningLog.shared.info("Paired on this iPhone (iOS 27) — pairing file saved, no computer needed.")
            _notify("Paired. The pairing file is saved.")
            HeartbeatManager.shared.start(true)
        case .failure(let error):
            state = .failed(error.message)
            _notify(error.message)
        }
    }

    fileprivate func _showPin(_ pin: String) {
        guard state.isActive else { return }
        state = .pin(pin)
        _post(title: "Pairing PIN", body: pin, timeSensitive: true)
    }

    private func _endAttempt() {
        _closeConnection()
        guard case .pin = state else { return }
        state = .waiting
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self._notificationID])
    }

    private func _notify(_ body: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        _post(title: "On-Device Pairing", body: body, timeSensitive: false)
    }

    private func _post(title: String, body: String, timeSensitive: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if timeSensitive { content.interruptionLevel = .timeSensitive }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Self._notificationID, content: content, trigger: nil)
        )
    }

    private func _closeConnection() {
        guard _connection >= 0 else { return }
        shutdown(_connection, SHUT_RDWR)
        close(_connection)
        _connection = -1
    }

    private func _endBackgroundTask() {
        guard _backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(_backgroundTask)
        _backgroundTask = .invalid
    }

    private func _teardown() {
        if let service = _service {
            DNSServiceRefDeallocate(service)
            _service = nil
        }
        _closeConnection()
        _endBackgroundTask()
        _timeout?.cancel()
        _timeout = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self._notificationID])
    }

    /// Registers the pairing service with Bonjour and returns the
    /// DNSServiceRegister error code (0 = registered).
    ///
    /// v1.0.3: v1.0.2 ignored this result entirely — a failed
    /// registration left `_service` nil, the state stuck on
    /// "Waiting for Settings…", and the user waiting the full
    /// 10-minute timeout with nothing to report. The result is now
    /// recorded in `advertiseStatus`, logged, and the caller fails
    /// fast on error instead of waiting for a connection that can
    /// never arrive.
    private func _advertise(serviceID: String, port: UInt16, txt: Data) -> Int32 {
        var ref: DNSServiceRef?
        let error = txt.withUnsafeBytes { bytes in
            DNSServiceRegister(
                &ref, 0, 0, serviceID, Self._serviceType, nil, nil,
                port.bigEndian, UInt16(txt.count), bytes.baseAddress, nil, nil
            )
        }
        if error == kDNSServiceErr_NoError {
            _service = ref
            advertiseStatus = .advertising
            SigningLog.shared.info("Pairing: advertising \(Self._serviceType) as \(serviceID) on port \(port) — look in Settings › Privacy & Security › Developer Mode for “Pair with BrewStore”.")
        } else {
            advertiseStatus = .failed(code: error, message: bruDNSServiceErrorDescription(error))
            SigningLog.shared.info("Pairing: advertising FAILED (\(bruDNSServiceErrorDescription(error)), code \(error)) — Settings cannot list an entry that was never advertised. Check Settings › BrewStore › Local Network is on, then try again.")
        }
        return error
    }
}

/// Short-lived Bonjour browse whose only job is to make iOS show
/// the Local Network permission prompt. Discovery-only: results
/// are ignored, the browse stops after 10s.
private final class LocalNetworkPromptTrigger: NSObject, NetServiceBrowserDelegate {
    private let browser = NetServiceBrowser()
    private var stopTask: Task<Void, Never>?

    func start() {
        browser.delegate = self
        browser.searchForServices(ofType: BruPairingConstants.serviceType, inDomain: "")
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.browser.stop()
        }
    }

    deinit {
        stopTask?.cancel()
        browser.stop()
    }
}

// MARK: - Pairing
@available(iOS 27.0, *)
extension OnDevicePairing {
    struct PairingError: Error {
        let message: String

        init(_ message: String) { self.message = message }

        init(_ error: UnsafeMutablePointer<IdeviceFfiError>, fallback: String) {
            OnDevicePairing._log(error, fallback)
            self.message = fallback
        }
    }

    nonisolated private static func _log(_ error: UnsafeMutablePointer<IdeviceFfiError>, _ context: String) {
        let detail = error.pointee.message.map { String(cString: $0) } ?? ""
        SigningLog.shared.info("Pairing: \(context): \(detail)")
        idevice_error_free(error)
    }

    @discardableResult
    nonisolated private static func _ifCurrent(_ session: UUID, _ body: @MainActor () -> Void = {}) -> Bool {
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                guard shared._session == session else { return false }
                body()
                return true
            }
        }
    }

    // nil means the session was cancelled.
    nonisolated private static func _pair(session: UUID) -> Result<Void, PairingError>? {
        let setupFailed = PairingError("Couldn't start pairing")
        var host: OpaquePointer?
        var serviceID: UnsafeMutablePointer<CChar>?
        var txt: UnsafeMutablePointer<UInt8>?
        var txtLength: UInt = 0

        if let error = pairable_host_prepare(_hostName, nil, false, &host, &serviceID, &txt, &txtLength, nil) {
            return .failure(PairingError(error, fallback: setupFailed.message))
        }
        defer {
            pairable_host_free(host)
            idevice_string_free(serviceID)
            idevice_data_free(txt, txtLength)
        }
        guard
            let host, let serviceID, let txt,
            let record = bruPairingTXTRecord(fromPlist: Data(bytes: txt, count: Int(txtLength)))
        else {
            return .failure(setupFailed)
        }

        let listener = _makeListener()
        guard listener >= 0 else { return .failure(setupFailed) }
        defer { close(listener) }

        let name = String(cString: serviceID)
        // v1.0.3: fail fast when the advertisement itself fails —
        // no service registered means no Settings entry can ever
        // appear, and waiting for a connection is pointless.
        var advertiseError: Int32 = -1
        guard _ifCurrent(session, { advertiseError = shared._advertise(serviceID: name, port: _port(of: listener), txt: record) }) else {
            return nil
        }
        guard advertiseError == kDNSServiceErr_NoError else {
            return .failure(PairingError("Could not advertise the pairing service (\(bruDNSServiceErrorDescription(advertiseError)), code \(advertiseError)). Settings cannot list an entry that was never advertised — check Settings › BrewStore › Local Network is on, then try again."))
        }

        let pinCallback: PairableHostPinCb = { pin, _ in
            guard let pin else { return }
            let value = String(cString: pin)
            Task { @MainActor in OnDevicePairing.shared._showPin(value) }
        }

        // Settings can drop a connection or retry, so keep listening until one attempt succeeds.
        while let connection = _nextConnection(listener, session: session) {
            defer { close(connection) }

            // Any iPhone on the network can see the service, only accept this device.
            guard _isLoopback(connection), _ifCurrent(session, { shared._connection = dup(connection) }) else {
                continue
            }

            var file: OpaquePointer?
            let error = pairable_host_accept_fd(host, connection, pinCallback, nil, nil, &file)
            _ifCurrent(session) { shared._endAttempt() }
            if let error {
                _log(error, "pairing attempt failed")
                continue
            }
            guard let file else { continue }
            defer { rp_pairing_file_free(file) }

            if let error = rp_pairing_file_write(file, HeartbeatManager.pairingFile()) {
                return .failure(PairingError(error, fallback: "Couldn't save the pairing file"))
            }
            // v1.0.4: the pairing file is a device trust credential
            // — lock it down like StikDebug does (chmod 0600).
            // Never log the file contents.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: HeartbeatManager.pairingFile())
            return .success(())
        }
        return nil
    }

    nonisolated private static func _nextConnection(_ listener: Int32, session: UUID) -> Int32? {
        var pending = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        while _ifCurrent(session) {
            guard poll(&pending, 1, 250) > 0 else { continue }
            let connection = accept(listener, nil, nil)
            if connection >= 0 { return connection }
        }
        return nil
    }

    nonisolated private static func _makeListener() -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_ANY

        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 4) == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    nonisolated private static func _port(of fd: Int32) -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return UInt16(bigEndian: address.sin_port)
    }

    nonisolated private static func _isLoopback(_ fd: Int32) -> Bool {
        var peer = sockaddr_in()
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let peerResult = withUnsafeMutablePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &length) }
        }
        length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let localResult = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return peerResult == 0 && localResult == 0 && peer.sin_addr.s_addr == local.sin_addr.s_addr
    }
}

// MARK: - UI

/// The on-device pairing block for the signing sheet (and the install
/// popup). iOS 27+ only — callers gate with `if #available(iOS 27.0, *)`.
/// Port of Feather's OnDevicePairingSection, rebuilt as a VStack block
/// (BrewStore's signing sheet is VStack-based, not a Form/List) with
/// the same states and the same footer instructions.
@available(iOS 27.0, *)
struct BruOnDevicePairingView: View {
    @ObservedObject private var pairing = OnDevicePairing.shared
    @Binding var hasPairingFile: Bool
    @State private var showingResetConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On-Device Pairing").font(.headline)
            // v1.0.3 diagnostics: always visible, in every state —
            // it is the line Devon reports next. It distinguishes
            // advertising failed vs. Local Network permission vs.
            // Developer Mode vs. everything fine but iOS still not
            // listing the entry. Developer Mode cannot be read by
            // apps, so the line says so instead of guessing.
            Text(pairing.diagnosticsLine)
                .font(.caption)
                .foregroundColor(.secondary)
                .textSelection(.enabled)
            Text(bruPairingDiagnosisSummary(advertising: pairing.advertiseStatus, localNetworkPromptTriggered: pairing.localNetworkPromptTriggered))
                .font(.caption)
                .foregroundColor(.secondary)
            switch pairing.state {
            case .waiting:
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Waiting for Settings…")
                }
                Text("Advertising: \(pairing.advertiseStatus.label)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("Open Settings › Privacy & Security › Developer Mode and tap Pair with BrewStore. If the entry is not there, the diagnostics line above says which step failed — Developer Mode must be on, and Settings › BrewStore › Local Network must be on.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                cancelButton
            case .pin(let pin):
                HStack {
                    Text("PIN").font(.subheadline)
                    Spacer()
                    Text(pin)
                        .font(.title2.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                }
                Text("Enter this PIN in Settings.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                cancelButton
            case .failed(let message):
                Text(message).font(.subheadline).foregroundColor(.red)
                Button {
                    pairing.start()
                } label: {
                    Label("Pair on This iPhone", systemImage: "link.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
            case .paired:
                Label {
                    Text("Paired")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                resetButton
            case .idle:
                if hasPairingFile {
                    Label {
                        Text("Paired")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    resetButton
                } else {
                    Button {
                        pairing.start()
                    } label: {
                        Label("Pair on This iPhone", systemImage: "link.badge.plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    Text("Needs Developer Mode. Pairs this device without a computer.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .confirmationDialog("Reset Pairing", isPresented: $showingResetConfirm, titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                pairing.reset()
                hasPairingFile = false
            }
        } message: {
            Text("You'll need to pair again to install with the pairing channel.")
        }
        .onChange(of: pairing.state) { _, state in
            if state == .paired { hasPairingFile = true }
        }
    }

    private var cancelButton: some View {
        Button("Cancel", role: .destructive) {
            pairing.cancel()
        }
        .buttonStyle(.bordered)
    }

    private var resetButton: some View {
        Button("Reset Pairing", systemImage: "arrow.counterclockwise", role: .destructive) {
            showingResetConfirm = true
        }
        .buttonStyle(.bordered)
    }
}

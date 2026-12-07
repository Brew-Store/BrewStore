// BruJITManager.swift
//
// BrewStore — JIT enabling via the StikJIT library (MPL-2.0).
// v1.0.4. See Dependencies/StikJIT/VENDORED-FROM.txt for provenance
// and BUILD-NOTES.md for the mechanism.
//
// ARCHITECTURE (read before changing this file):
// INTEGRATION.md's Built-in StikJIT section assumes the target IS
// the host app, which needs a helper app extension because a
// process attaching a debugger to itself deadlocks. BrewStore's
// target is a DIFFERENT app (an emulator installed by BrewStore),
// like StikDebug itself — so BrewStore calls StikJIT directly from
// its own process. ipeddle cannot build app extensions, and none
// is needed for this use.
//
// StikJIT's APIs are synchronous and blocking (INTEGRATION.md:
// "Call the APIs at the right time"). ALL of them — and all FFI
// tunnel work — run on ONE dedicated serial queue below. Never
// Task/concurrent, never on MainActor. Progress reaches the UI via
// DispatchQueue.main.async.
//
// Flow (enableJIT): preflight (pure checks) → prepareDevice (DDI
// download/mount via StikJIT) → installation_proxy check (is the
// target installed + does it have get-task-allow?) → launch the
// target suspended via process_control → StikJIT.enableJIT (its
// own tunnel + attach + script + detach, which resumes the app).
// The install-proxy + launch steps use our OWN RSD tunnel
// (openTunnel below): HeartbeatManager.connectRSD does the same
// thing, but it is internal to IDeviceSwift and unreachable from
// BrewStore. The tunnel shape (pairing file, 10.7.0.1, Bonjour
// port discovery + 49152 fallback, 3 attempts) mirrors it.
//
// The get-task-allow check reads the INSTALLED app's entitlements
// via installation_proxy — ground truth, not the signed file.
// The plist conversion (plist_to_xml + PropertyListSerialization)
// mirrors IDeviceSwift's InstallationAppProxy.listApps, which
// uses the same public FFI.

import Foundation
import StikJIT
#if canImport(IDevice)
import IDevice
#endif
#if canImport(IDeviceSwift)
import IDeviceSwift
#endif

// MARK: - Progress stages (user-facing)

/// One stage of Enable JIT / Prepare JIT, as the UI shows it.
/// The StikJIT preparation stages map 1:1 onto the first five.
enum BruJITStage: Equatable {
    case checkingReachability
    case checkingDDI
    case downloadingDDI(fraction: Double, status: String)
    case mountingDDI(fraction: Double)
    case verifyingDDI
    case launchingApp
    case attachingDebugger
    case enablingJIT
    case done

    var label: String {
        switch self {
        case .checkingReachability: return "Checking connection…"
        case .checkingDDI: return "Checking Developer Disk Image…"
        case .downloadingDDI(let fraction, let status):
            return "\(status) — \(Int(fraction * 100))%"
        case .mountingDDI(let fraction):
            return "Mounting Developer Disk Image… \(Int(fraction * 100))%"
        case .verifyingDDI: return "Verifying Developer Disk Image…"
        case .launchingApp: return "Launching app…"
        case .attachingDebugger: return "Attaching debugger…"
        case .enablingJIT: return "Enabling JIT…"
        case .done: return "Done"
        }
    }
}

// MARK: - Status snapshot (Settings JIT section)

/// Live JIT readiness, as the Settings section shows it.
struct BruJITStatus {
    var pairingFilePresent: Bool
    /// DDI mounted? nil = unknown (no pairing file, or the check failed).
    var ddiMounted: Bool?
    /// TXM/SPTM present? nil = unknown (incl. iOS below 17.4).
    var txmPresent: Bool?
    var osSupported: Bool
    /// LocalDevVPN tunnel usable? nil = not checked (iOS below 17.4).
    var vpnReachable: Bool?
}

// MARK: - Manager

/// JIT coordinator (singleton, like BruCertificateStore.shared).
/// All live work runs on `queue`; the public API is async so the
/// UI never blocks. StikJIT symbols are weak-linked (Package.swift)
/// and the framework's own minimum is iOS 17.4 while BrewStore's
/// floor is 17.0 — EVERY StikJIT call is gated behind
/// `isOSSupported`, so the framework is never touched where it
/// cannot load.
final class BruJITManager: ObservableObject {
    static let shared = BruJITManager()

    /// Per-app JIT state: bundleID -> when JIT was enabled.
    /// JIT is per-process: the mark means "enabled this run" and
    /// is cleared when the app is removed. It is NOT a promise the
    /// app still has JIT — and it is NOT kept across a reboot:
    /// loadEnabled drops marks that predate the current boot
    /// (see bruJITMarksSurvivingReboot), because after a reboot
    /// the target has definitively lost JIT.
    @Published private(set) var enabledApps: [String: Date] = [:]

    /// Last line of StikJIT progress text, for the progress sheet.
    @Published private(set) var lastProgressLine: String = ""

    /// PID of the target launched during the last Enable JIT
    /// attempt (for the "Try in StikDebug" fallback URL).
    private(set) var lastLaunchedPID: Int32?

    private static let enabledDefaultsKey = "BruJITEnabledApps"

    /// One dedicated serial queue for ALL blocking JIT work.
    private let queue = DispatchQueue(
        label: "com.speakthepeak.BrewStore.jit", qos: .userInitiated)

    private init() {
        enabledApps = Self.loadEnabled()
    }

    // MARK: - Cheap state (safe anywhere)

    /// JIT needs iOS 17.4+. Below that every entry point refuses
    /// before any StikJIT symbol is touched.
    var isOSSupported: Bool {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.majorVersion > 17 || (v.majorVersion == 17 && v.minorVersion >= 4)
    }

    var pairingFilePresent: Bool {
        #if canImport(IDeviceSwift)
        return BruInstaller.pairingFileExists
        #else
        return false
        #endif
    }

    /// TXM/SPTM presence, nil when unknown (incl. iOS below 17.4,
    /// where the framework cannot be called at all).
    var txmPresent: Bool? {
        guard isOSSupported else { return nil }
        return StikJIT.isTXMPresent
    }

    // MARK: - Per-app enabled marks (UserDefaults-backed)

    func isMarkedEnabled(bundleID: String) -> Bool {
        enabledApps[bundleID] != nil
    }

    func clearEnabled(bundleID: String) {
        var marks = Self.loadEnabled()
        marks.removeValue(forKey: bundleID)
        Self.saveEnabled(marks)
        updatePublishedMarks(marks)
    }

    private func markEnabled(bundleID: String) {
        var marks = Self.loadEnabled()
        marks[bundleID] = Date()
        Self.saveEnabled(marks)
        updatePublishedMarks(marks)
    }

    private func updatePublishedMarks(_ marks: [String: Date]) {
        if Thread.isMainThread {
            enabledApps = marks
        } else {
            DispatchQueue.main.async { [weak self] in self?.enabledApps = marks }
        }
    }

    private static func loadEnabled() -> [String: Date] {
        guard let raw = UserDefaults.standard.dictionary(forKey: enabledDefaultsKey) else { return [:] }
        var out: [String: Date] = [:]
        for (key, value) in raw {
            if let date = value as? Date { out[key] = date }
            else if let interval = value as? TimeInterval { out[key] = Date(timeIntervalSince1970: interval) }
        }
        // v1.0.11: a mark set before the current boot started
        // cannot still be true — JIT dies on reboot. Without
        // this filter the mark survived in UserDefaults and the
        // Apps tab claimed "JIT on" after a reboot.
        let bootDate = Date(timeIntervalSinceNow: -ProcessInfo.processInfo.systemUptime)
        return bruJITMarksSurvivingReboot(marks: out, bootDate: bootDate)
    }

    private static func saveEnabled(_ marks: [String: Date]) {
        UserDefaults.standard.set(marks, forKey: enabledDefaultsKey)
    }

    // MARK: - DDI paths

    /// DDI cache location: Library/StikJIT (persistent, not
    /// purged like Caches — a re-download is hundreds of MB).
    /// nil below iOS 17.4 (StikJIT must not be called there).
    private func ddiPaths() -> DDIPaths? {
        guard isOSSupported else { return nil }
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return DDIPaths.default(in: library.appendingPathComponent("StikJIT"))
    }

    private func pairingFileURL() -> URL? {
        #if canImport(IDeviceSwift)
        guard pairingFilePresent else { return nil }
        return URL(fileURLWithPath: HeartbeatManager.pairingFile())
        #else
        return nil
        #endif
    }

    // MARK: - Progress plumbing

    private func report(_ stage: BruJITStage, progress: @escaping (BruJITStage) -> Void) {
        DispatchQueue.main.async { progress(stage) }
    }

    private func reportLine(_ line: String) {
        DispatchQueue.main.async { [weak self] in self?.lastProgressLine = line }
    }

    private func mapPreparationStage(_ stage: StikJIT.PreparationStage) -> BruJITStage {
        switch stage {
        case .checkingReachability: return .checkingReachability
        case .checkingDDI: return .checkingDDI
        case .downloadingDDI(let fraction, let status): return .downloadingDDI(fraction: fraction, status: status)
        case .mountingDDI(let fraction): return .mountingDDI(fraction: fraction)
        case .verifyingDDI: return .verifyingDDI
        case .ready: return .done
        @unknown default: return .verifyingDDI
        }
    }

    // MARK: - Prepare JIT (Settings action; also step 1 of Enable)

    /// Runs StikJIT.prepareDevice on the serial queue: reachability
    /// + DDI download/mount + TXM detection. Returns the mapped
    /// failure, or success when the device is ready.
    func prepareDevice(progress: @escaping (BruJITStage) -> Void) async -> Result<Void, BruJITFailure> {
        await runOnQueue { [weak self] in
            guard let self else { return Result<Void, BruJITFailure>.failure(.osTooOld) }
            return self.prepareDeviceSync(progress: progress)
        }
    }

    private func prepareDeviceSync(progress: @escaping (BruJITStage) -> Void) -> Result<Void, BruJITFailure> {
        guard isOSSupported else { return .failure(.osTooOld) }
        guard let pairingFile = pairingFileURL(), let paths = ddiPaths() else {
            return .failure(.noPairingFile)
        }
        let readiness = StikJIT.prepareDevice(pairingFile: pairingFile, paths: paths) { stage in
            self.report(self.mapPreparationStage(stage), progress: progress)
        }
        switch readiness {
        case .ready:
            report(.done, progress: progress)
            return .success(())
        case .unreachable(let reason):
            SigningLog.shared.info("JIT prepare: device unreachable: \(reason)")
            return .failure(.vpnNotConnected(detail: reason))
        case .preparationFailed(let reason):
            SigningLog.shared.info("JIT prepare failed: \(reason)")
            return .failure(.ddiFailed(detail: reason))
        @unknown default:
            // A future StikJIT version's new readiness case: fail
            // plainly instead of trapping on the unknown value.
            SigningLog.shared.info("JIT prepare: unknown readiness state")
            return .failure(.ddiFailed(detail: "unknown readiness state"))
        }
    }

    // MARK: - Enable JIT (primary flow)

    /// Enable JIT for one signed library app. Runs entirely on the
    /// serial queue; progress reaches the UI on the main thread.
    /// On success the app is RUNNING with JIT (detach resumes the
    /// suspended launch) and the bundle ID is marked enabled.
    func enableJIT(for app: BruLibraryApp,
                   progress: @escaping (BruJITStage) -> Void) async -> Result<Void, BruJITFailure> {
        await runOnQueue { [weak self] in
            guard let self else { return Result<Void, BruJITFailure>.failure(.osTooOld) }
            return self.enableJITSync(app: app, progress: progress)
        }
    }

    private func enableJITSync(app: BruLibraryApp,
                               progress: @escaping (BruJITStage) -> Void) -> Result<Void, BruJITFailure> {
        // Pure preflight first — no tunnel, no download.
        guard isOSSupported else { return .failure(.osTooOld) }
        guard app.isSigned, !app.bundleID.isEmpty else { return .failure(.appNotInstalled) }
        guard pairingFileURL() != nil else { return .failure(.noPairingFile) }

        // 1. Device ready (reachability + DDI). This also proves
        // LocalDevVPN is connected before anything is launched.
        switch prepareDeviceSync(progress: progress) {
        case .failure(let failure): return .failure(failure)
        case .success: break
        }

        // 2. Installed + get-task-allow, from the device itself.
        switch installedAppCheck(bundleID: app.bundleID) {
        case .failure(let failure): return .failure(failure)
        case .success: break
        }

        // 3. TXM must be determinable: StikJIT throws when it is
        // unknown, so refuse here with the device-refused message
        // instead of launching an app that can never get JIT.
        guard let txm = txmPresent else {
            return .failure(.deviceRefused(appName: app.name, detail: "could not determine whether TXM is present"))
        }
        let script: StikJIT.Script =
            bruJITScript(forBundleID: app.bundleID, txmPresent: txm) == .legacy ? .legacy : .universal

        // 4. Launch the target suspended, get its PID.
        let pid: Int32
        report(.launchingApp, progress: progress)
        switch launchSuspended(bundleID: app.bundleID) {
        case .failure(let failure): return .failure(failure)
        case .success(let launchedPID):
            pid = launchedPID
            lastLaunchedPID = pid
        }

        // 5. Attach + script + detach (detach resumes the app).
        // enableJIT re-verifies preparation internally; that pass
        // is a fast no-op when step 1 already mounted the DDI.
        guard let pairingFile = pairingFileURL(), let paths = ddiPaths() else {
            return .failure(.noPairingFile)
        }
        report(.attachingDebugger, progress: progress)
        do {
            try StikJIT.enableJIT(
                targetPID: pid,
                pairingFile: pairingFile,
                ddiPaths: paths,
                script: script,
                preparationProgress: { [weak self] stage in
                    guard let self else { return }
                    self.report(self.mapPreparationStage(stage), progress: progress)
                },
                progress: { [weak self] line in
                    self?.reportLine(line)
                    self?.report(.enablingJIT, progress: progress)
                }
            )
        } catch {
            let failure = mapStikJITError(error, appName: app.name)
            SigningLog.shared.info("JIT enable failed for \(app.bundleID): \(error.localizedDescription)")
            return .failure(failure)
        }
        markEnabled(bundleID: app.bundleID)
        report(.done, progress: progress)
        SigningLog.shared.info("JIT enabled for \(app.bundleID) (pid \(pid))")
        return .success(())
    }

    // MARK: - Reset DDI cache

    func resetDDI() async -> Result<Void, BruJITFailure> {
        await runOnQueue { [weak self] in
            guard let self else { return Result<Void, BruJITFailure>.failure(.osTooOld) }
            guard self.isOSSupported, let paths = self.ddiPaths() else {
                return Result<Void, BruJITFailure>.failure(.osTooOld)
            }
            do {
                try StikJIT.resetCachedDDI(at: paths)
                SigningLog.shared.info("JIT: DDI cache reset")
                return .success(())
            } catch {
                return .failure(.ddiFailed(detail: error.localizedDescription))
            }
        }
    }

    // MARK: - Status snapshot (Settings JIT section)

    func refreshStatus() async -> BruJITStatus {
        let pairing = pairingFilePresent
        let osOK = isOSSupported
        let txm = txmPresent
        let (vpn, ddi): (Bool?, Bool?) = await runOnQueue { [weak self] in
            guard let self else { return (nil, nil) }
            return (self.probeTunnel(), self.checkDDIMounted())
        }
        return BruJITStatus(
            pairingFilePresent: pairing,
            ddiMounted: ddi,
            txmPresent: txm,
            osSupported: osOK,
            vpnReachable: vpn
        )
    }

    // MARK: - RSD tunnel (own implementation)

    /// One RSD tunnel (adapter + handshake) over LocalDevVPN.
    /// HeartbeatManager.connectRSD does this too, but it is
    /// internal to IDeviceSwift and unreachable from BrewStore —
    /// so this mirrors its shape from the public FFI: read the
    /// pairing file, try Bonjour-discovered remotepairing ports
    /// then 49152, 3 attempts with backoff. Throws BruJITFailure
    /// (.vpnNotConnected) — never a raw FFI error. The caller
    /// frees the pair with adapter_free / rsd_handshake_free.
    /// Runs on the serial JIT queue only.
    /// NOTE: the handle names (AdapterHandle, RpPairingFileHandle,
    /// …) are Swift typealiases for OpaquePointer that live
    /// INSIDE IDeviceSwift — the C header's opaque structs do not
    /// import as Swift types — so BrewStore uses OpaquePointer
    /// directly, exactly as the FFI signatures expect.
    private func openTunnel() throws -> (adapter: OpaquePointer, handshake: OpaquePointer) {
        #if canImport(IDeviceSwift)
        guard let pairingURL = pairingFileURL() else {
            throw BruJITFailure.noPairingFile
        }
        var pairingFile: OpaquePointer?
        if let error = rp_pairing_file_read(pairingURL.path, &pairingFile) {
            let message = ffiMessage(error)
            idevice_error_free(error)
            SigningLog.shared.info("JIT tunnel: pairing file read failed: \(message)")
            throw BruJITFailure.vpnNotConnected(detail: message)
        }
        guard let pairingFile else {
            throw BruJITFailure.vpnNotConnected(detail: "pairing file unreadable")
        }
        defer { rp_pairing_file_free(pairingFile) }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, "10.7.0.1", &address.sin_addr) == 1 else {
            throw BruJITFailure.vpnNotConnected(detail: "invalid VPN address")
        }

        var lastDetail = "could not reach the device over LocalDevVPN"
        for attempt in 1...3 {
            for port in discoveredRSDPorts() {
                var adapter: OpaquePointer?
                var handshake: OpaquePointer?
                var addr = address
                addr.sin_port = CFSwapInt16HostToBig(port)
                let error = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: idevice_sockaddr.self, capacity: 1) { ptr in
                        tunnel_create_rppairing(
                            ptr,
                            socklen_t(MemoryLayout<sockaddr_in>.size),
                            "BrewStore",
                            pairingFile,
                            nil,
                            nil,
                            &adapter,
                            &handshake
                        )
                    }
                }
                if error == nil, let adapter, let handshake {
                    return (adapter, handshake)
                }
                if let error {
                    lastDetail = ffiMessage(error)
                    idevice_error_free(error)
                }
            }
            if attempt < 3 { Thread.sleep(forTimeInterval: Double(attempt)) }
        }
        SigningLog.shared.info("JIT tunnel failed: \(lastDetail)")
        throw BruJITFailure.vpnNotConnected(detail: lastDetail)
        #else
        throw BruJITFailure.vpnNotConnected(detail: "IDeviceSwift unavailable in this build")
        #endif
    }

    /// Remote-pairing ports, Bonjour-discovered first (newer iOS
    /// does not always serve it on 49152 — same reason as
    /// IDeviceSwift's RSDPortDiscovery), then the 49152 fallback.
    /// Discovered ports are cached for the app's lifetime, like
    /// HeartbeatManager's cached RSD port.
    private static var cachedRSDPorts: [UInt16]?

    private func discoveredRSDPorts() -> [UInt16] {
        if let cached = Self.cachedRSDPorts { return cached }
        let ports = BruRSDPortBrowser().discover(timeout: 2.0)
        var out = ports
        if !out.contains(49152) { out.append(49152) }
        Self.cachedRSDPorts = out
        return out
    }

    /// Is the RSD tunnel usable right now? Proves LocalDevVPN is
    /// connected by opening a real installation_proxy session over
    /// our own tunnel (same path the preflight uses).
    /// nil below iOS 17.4 (JIT N/A there).
    private func probeTunnel() -> Bool? {
        guard isOSSupported, pairingFilePresent else { return nil }
        #if canImport(IDeviceSwift)
        do {
            let tunnel = try openTunnel()
            defer {
                adapter_free(tunnel.adapter)
                rsd_handshake_free(tunnel.handshake)
            }
            var client: OpaquePointer?
            if let error = installation_proxy_connect_rsd(tunnel.adapter, tunnel.handshake, &client) {
                idevice_error_free(error)
                return false
            }
            if let client { installation_proxy_client_free(client) }
            return true
        } catch {
            return false
        }
        #else
        return nil
        #endif
    }

    /// Is a DDI mounted? nil when there is no pairing file, below
    /// iOS 17.4, or the check itself fails.
    private func checkDDIMounted() -> Bool? {
        guard isOSSupported, let pairingFile = pairingFileURL() else { return nil }
        do {
            return try StikJIT.isDDIMounted(pairingFile: pairingFile)
        } catch {
            return nil
        }
    }

    // MARK: - Serial-queue runner

    /// Runs blocking work on the one serial JIT queue and returns
    /// its result. The UI awaits this; the queue thread blocks,
    /// the main thread never does.
    private func runOnQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                let result = work()
                continuation.resume(returning: result)
            }
        }
    }

    // MARK: - Installation-proxy check (ground truth)

    /// Is the target installed, and does it carry get-task-allow?
    /// Reads the INSTALLED app's entitlements via
    /// installation_proxy — not the signed file on disk.
    private func installedAppCheck(bundleID: String) -> Result<Void, BruJITFailure> {
        #if canImport(IDeviceSwift)
        let tunnel: (adapter: OpaquePointer, handshake: OpaquePointer)
        do {
            tunnel = try openTunnel()
        } catch {
            let detail = (error as? BruJITFailure)?.message ?? error.localizedDescription
            SigningLog.shared.info("JIT preflight: tunnel failed: \(detail)")
            return .failure(.vpnNotConnected(detail: detail))
        }
        defer {
            adapter_free(tunnel.adapter)
            rsd_handshake_free(tunnel.handshake)
        }
        var client: OpaquePointer?
        if let error = installation_proxy_connect_rsd(tunnel.adapter, tunnel.handshake, &client) {
            let message = ffiMessage(error)
            idevice_error_free(error)
            SigningLog.shared.info("JIT preflight: install proxy failed: \(message)")
            return .failure(.vpnNotConnected(detail: message))
        }
        guard let client else {
            return .failure(.vpnNotConnected(detail: "installation proxy unavailable"))
        }
        defer { installation_proxy_client_free(client) }

        // Filter by the one bundle ID; outResult is an array of
        // PlistRef dicts (see InstallationAppProxy.listApps).
        var outResult: UnsafeMutableRawPointer?
        var outResultLen = 0
        let filterError = bundleID.withCString { bundleCString in
            var filter: [UnsafePointer<CChar>?] = [bundleCString]
            return filter.withUnsafeMutableBufferPointer { buffer in
                installation_proxy_get_apps(client, nil, buffer.baseAddress, buffer.count, &outResult, &outResultLen)
            }
        }
        if let filterError {
            let message = ffiMessage(filterError)
            idevice_error_free(filterError)
            SigningLog.shared.info("JIT preflight: get_apps failed: \(message)")
            return .failure(.vpnNotConnected(detail: message))
        }
        guard let outResult, outResultLen > 0 else {
            return .failure(.appNotInstalled)
        }
        // outResult is a C array of plist_t (raw pointers). Read
        // elements with load — no bindMemory, the memory belongs
        // to the FFI — and free with idevice_plist_array_free.
        defer {
            idevice_plist_array_free(
                outResult.assumingMemoryBound(to: UnsafeMutableRawPointer?.self),
                UInt(outResultLen))
        }
        for index in 0..<outResultLen {
            let plist = outResult.load(
                fromByteOffset: index * MemoryLayout<OpaquePointer?>.stride,
                as: OpaquePointer?.self)
            guard let plist else { continue }
            guard let dict = plistToDictionary(plist) else { continue }
            // The filter already narrowed to this bundle ID; the
            // first dict is the target. Its Entitlements decide.
            if bruHasGetTaskAllow(dict) {
                return .success(())
            }
            return .failure(.noGetTaskAllow)
        }
        return .failure(.appNotInstalled)
        #else
        return .failure(.vpnNotConnected(detail: "IDeviceSwift unavailable in this build"))
        #endif
    }

    /// One plist_t dict -> [String: Any], via plist_to_xml (same
    /// conversion InstallationAppProxy.listApps uses — its return
    /// value is ignored there too; a NULL xml means failure).
    private func plistToDictionary(_ plist: OpaquePointer) -> [String: Any]? {
        var xml: UnsafeMutablePointer<CChar>?
        var length: UInt32 = 0
        plist_to_xml(UnsafeMutableRawPointer(plist), &xml, &length)
        guard let xml else { return nil }
        defer { free(xml) }
        let data = Data(bytes: xml, count: Int(length))
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    // MARK: - Launch suspended

    /// Launch the target suspended via process_control and return
    /// its PID. The app does not run until the debugger detaches
    /// (StikJIT's detach resumes it).
    private func launchSuspended(bundleID: String) -> Result<Int32, BruJITFailure> {
        #if canImport(IDeviceSwift)
        let tunnel: (adapter: OpaquePointer, handshake: OpaquePointer)
        do {
            tunnel = try openTunnel()
        } catch {
            let detail = (error as? BruJITFailure)?.message ?? error.localizedDescription
            SigningLog.shared.info("JIT launch: tunnel failed: \(detail)")
            return .failure(.vpnNotConnected(detail: detail))
        }
        defer {
            adapter_free(tunnel.adapter)
            rsd_handshake_free(tunnel.handshake)
        }
        var remoteServer: OpaquePointer?
        if let error = remote_server_connect_rsd(tunnel.adapter, tunnel.handshake, &remoteServer) {
            let message = ffiMessage(error)
            idevice_error_free(error)
            SigningLog.shared.info("JIT launch: remote server failed: \(message)")
            return .failure(.vpnNotConnected(detail: message))
        }
        guard let remoteServer else {
            return .failure(.vpnNotConnected(detail: "remote server unavailable"))
        }
        defer { remote_server_free(remoteServer) }

        var processControl: OpaquePointer?
        if let error = process_control_new(remoteServer, &processControl) {
            let message = ffiMessage(error)
            idevice_error_free(error)
            SigningLog.shared.info("JIT launch: process control failed: \(message)")
            return .failure(.launchFailed(appName: bundleID))
        }
        guard let processControl else {
            return .failure(.launchFailed(appName: bundleID))
        }
        defer { process_control_free(processControl) }

        var pid: UInt64 = 0
        let launchError = bundleID.withCString { bundleCString in
            process_control_launch_app(processControl, bundleCString, nil, 0, nil, 0, true, false, &pid)
        }
        if let launchError {
            let message = ffiMessage(launchError)
            idevice_error_free(launchError)
            SigningLog.shared.info("JIT launch failed for \(bundleID): \(message)")
            return .failure(.launchFailed(appName: bundleID))
        }
        guard pid > 0, pid <= UInt64(Int32.max) else {
            return .failure(.launchFailed(appName: bundleID))
        }
        return .success(Int32(pid))
        #else
        return .failure(.vpnNotConnected(detail: "IDeviceSwift unavailable in this build"))
        #endif
    }

    // MARK: - Error mapping

    /// StikJIT errors -> the plan's exact failure messages.
    /// deviceNotReady is split by content because enableJIT folds
    /// both .unreachable and .preparationFailed into it; the
    /// explicit prepareDevice step already separated the two, so
    /// this only fires when the re-check inside enableJIT fails.
    private func mapStikJITError(_ error: Error, appName: String) -> BruJITFailure {
        if let stikError = error as? StikJITError {
            switch stikError {
            case .deviceNotReady(let reason):
                let lower = reason.lowercased()
                if lower.contains("unreachable") || lower.contains("connect") || lower.contains("timeout") || lower.contains("refused") {
                    return .vpnNotConnected(detail: reason)
                }
                return .ddiFailed(detail: reason)
            case .pairingFile:
                return .noPairingFile
            case .txmDetectionUnavailable:
                return .deviceRefused(appName: appName, detail: "could not determine whether TXM is present")
            default:
                return .deviceRefused(appName: appName, detail: stikError.localizedDescription)
            }
        }
        return .deviceRefused(appName: appName, detail: error.localizedDescription)
    }

    /// Plain-words message from an FFI error (code + message).
    private func ffiMessage(_ error: UnsafeMutablePointer<IdeviceFfiError>) -> String {
        let code = error.pointee.code
        if let message = error.pointee.message {
            return "FFI error \(code): \(String(cString: message))"
        }
        return "FFI error \(code)"
    }
}

// MARK: - Bonjour RSD port discovery

/// Minimal Bonjour browse for `_remotepairing._tcp` (the RSD
/// service), resolving each service to its port. Mirrors
/// IDeviceSwift's RSDPortDiscovery, which is internal to that
/// module. Runs synchronously on the caller's thread by pumping
/// its runloop until the timeout — the JIT serial queue only.
/// Never touches the main thread or the main runloop.
private final class BruRSDPortBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var found: [NetService] = []
    private var resolvedPorts: [UInt16] = []
    private var resolving = 0

    /// Browse for `timeout`, then resolve what was found (up to
    /// 2s more). Returns deduped ports in discovery order.
    func discover(timeout: TimeInterval) -> [UInt16] {
        browser.delegate = self
        browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        browser.stop()
        for service in found {
            service.delegate = self
            resolving += 1
            service.resolve(withTimeout: 2.0)
        }
        let resolveDeadline = Date().addingTimeInterval(2.0)
        while resolving > 0 && Date() < resolveDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        for service in found { service.stop() }
        return resolvedPorts
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        found.append(service)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        found.removeAll { $0 === service }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        if sender.port > 0, !resolvedPorts.contains(UInt16(sender.port)) {
            resolvedPorts.append(UInt16(sender.port))
        }
        resolving -= 1
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolving -= 1
    }
}

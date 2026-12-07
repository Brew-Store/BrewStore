// BruInstaller.swift
//
// BrewStore — pairing-file management. Written for BrewStore
// v1.0.0 (not a copy).
//
// v1.0.5: this file NO LONGER installs anything. Install is
// OTA-only now (BruDirectOTAInstall — straight to the system
// prompt, no pairing file, no progress screen), so the
// InstallationProxy install path and its pre-flight that used to
// live here are deleted with it. What remains is the pairing file
// itself: importing it into Documents/pairingFile.plist and
// reporting whether it exists, for the pairing section in the
// signing sheet (used by computer-based installs, e.g. Feather).
//
// The pairing file still cannot be created by BrewStore on its
// own: the device must have been paired with a computer (or with
// Feather, which writes that file) first. The signed IPA is always
// saved and shareable: install it from a computer with Sideloadly
// / AltStore / Feather, or AirDrop it to a Mac with Apple
// Configurator. No account-based signing is involved either.

import Foundation
#if canImport(IDeviceSwift)
import IDeviceSwift
#endif
#if canImport(UIKit)
import UIKit
#endif

enum BruInstaller {
    /// Import a pairing file (made on a computer, e.g. with Feather)
    /// into Documents/pairingFile.plist and start the heartbeat.
    /// Mirrors Feather's FR.movePairing. Returns true on success.
    /// v1.0.5: no longer a step before Install — Install is
    /// OTA-only and never looks at the pairing file.
    @discardableResult
    static func importPairingFile(from url: URL) -> Bool {
        #if canImport(IDeviceSwift)
        let dest = URL(fileURLWithPath: HeartbeatManager.pairingFile())
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
            // v1.0.4: the pairing file is a device trust credential
            // — lock it down like StikDebug does (chmod 0600).
            // Never log the file contents.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: dest.path)
            HeartbeatManager.shared.start(true)
            return true
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    /// True when the pairing file exists. v1.0.5: Install no longer
    /// reads this — it is only the pairing section's status line.
    static var pairingFileExists: Bool {
        #if canImport(IDeviceSwift)
        return FileManager.default.fileExists(atPath: HeartbeatManager.pairingFile())
        #else
        return false
        #endif
    }

    /// v1.0.4: URL of a COPY of the live Documents/pairingFile.plist,
    /// named `<DeviceName>.mobiledevicepairing` (see
    /// bruPairingExportFileName), placed in the temporary directory
    /// for the share sheet. The live file is never moved. Returns
    /// nil when no pairing file exists. The copy is chmod 0600 too.
    /// Never log the file contents.
    #if canImport(IDeviceSwift) && canImport(UIKit)
    static func exportPairingFileURL() -> URL? {
        let live = URL(fileURLWithPath: HeartbeatManager.pairingFile())
        guard FileManager.default.fileExists(atPath: live.path) else { return nil }
        let name = bruPairingExportFileName(deviceName: UIDevice.current.name)
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: live, to: dest)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: dest.path)
            return dest
        } catch {
            return nil
        }
    }
    #endif
}

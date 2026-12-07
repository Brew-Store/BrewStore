// BrewStore — adapted from Feather (GPL-3.0).
// Feather origin: RyukSign/Backend/SwiftSigning/FPProvisioning.swift
// Adapted for BrewStore v1.0.0: BrewStore branding, no Core Data /
// Storage dependency, no account-based signing. See SIGNING-NOTES.md.
//
// v1.1.8: MOVED out of Signing/SwiftSigning/ (deleted with the Swift
// signer) to Signing/ — this file is NOT Swift-signer-only: the
// .mobileprovision parser is shared by the zsign path
// (BruSigningEngine.sign, BruCertificateStore), so it stays. No
// code changed in the move.

//
//  FPProvisioning.swift
//  RyukSign
//
//  Ported from IPASign's Provisioning.swift. A .mobileprovision file
//  is a CMS wrapper around an XML plist. The CMS signature is not
//  verified here — the embedded plist is scanned out (from the first
//  "<?xml" / "<plist" to "</plist>") and parsed.
//

import Foundation

// MARK: - .mobileprovision parsing

struct FPProvisioningProfile {
	let teamName: String
	let teamIdentifier: String
	let appIDName: String
	let applicationIdentifier: String // e.g. TEAMID.com.example.app
	let bundlePattern: String // bundle id part after the team prefix
	let expirationDate: Date?
	let creationDate: Date?
	let provisionedDevices: [String]
	let entitlements: [String: Any]
	let isDevelopment: Bool

	var isExpired: Bool {
		guard let exp = expirationDate else { return true }
		return exp < Date()
	}
	var deviceCount: Int { provisionedDevices.count }
}

enum FPProvisioningError: Error, LocalizedError {
	case noPlistFound
	case badPlist

	var errorDescription: String? {
		switch self {
		case .noPlistFound: return "No plist found inside the .mobileprovision file"
		case .badPlist: return "The provisioning profile plist could not be read"
		}
	}
}

enum FPProvisioningParser {
	static func parse(data: Data) throws -> FPProvisioningProfile {
		// The plist may be XML (most common) or binary. Find its bounds.
		var plistData: Data?
		if let range = data.range(of: Data("<?xml".utf8)) {
			// Scan to the end of </plist>
			if let end = data.range(of: Data("</plist>".utf8), options: [], in: range.lowerBound..<data.endIndex) {
				plistData = data.subdata(in: range.lowerBound..<end.upperBound)
			}
		}
		if plistData == nil, let range = data.range(of: Data("<plist".utf8)) {
			if let end = data.range(of: Data("</plist>".utf8), options: [], in: range.lowerBound..<data.endIndex) {
				plistData = data.subdata(in: range.lowerBound..<end.upperBound)
			}
		}
		// Whole file may already be a bare plist.
		if plistData == nil { plistData = data }
		guard let plistBytes = plistData else { throw FPProvisioningError.noPlistFound }
		let plist: Any
		do {
			plist = try PropertyListSerialization.propertyList(from: plistBytes, format: nil)
		} catch {
			throw FPProvisioningError.badPlist
		}
		guard let dict = plist as? [String: Any] else { throw FPProvisioningError.badPlist }
		let teamIDs = dict["TeamIdentifier"] as? [String] ?? []
		let teamID = teamIDs.first ?? ""
		let appID = (dict["Entitlements"] as? [String: Any])?["application-identifier"] as? String
			?? dict["application-identifier"] as? String ?? ""
		var bundlePattern = appID
		if !teamID.isEmpty, appID.hasPrefix(teamID + ".") {
			bundlePattern = String(appID.dropFirst(teamID.count + 1))
		}
		return FPProvisioningProfile(
			teamName: dict["TeamName"] as? String ?? "",
			teamIdentifier: teamID,
			appIDName: dict["AppIDName"] as? String ?? "",
			applicationIdentifier: appID,
			bundlePattern: bundlePattern,
			expirationDate: dict["ExpirationDate"] as? Date,
			creationDate: dict["CreationDate"] as? Date,
			provisionedDevices: dict["ProvisionedDevices"] as? [String] ?? [],
			entitlements: (dict["Entitlements"] as? [String: Any]) ?? [:],
			isDevelopment: (dict["ProvisionedDevices"] as? [String]) != nil
		)
	}

	static func parse(url: URL) throws -> FPProvisioningProfile {
		try parse(data: try Data(contentsOf: url))
	}

	/// Extract the raw Entitlements plist data from a profile (for the
	/// CodeDirectory entitlements blob). Falls back to a minimal dict.
	/// v1.0.4: the fallback used to hard-code get-task-allow: false;
	/// jitReady forces it true through the same merge. (No callers
	/// today — kept consistent so the fallback can never silently
	/// re-appear under a future caller.)
	static func entitlementsPlistData(from profile: FPProvisioningProfile, jitReady: Bool = false) -> Data {
		let dict: [String: Any] = bruJITEntitlements(
			jitReady: jitReady,
			base: profile.entitlements.isEmpty ? nil : profile.entitlements,
			applicationIdentifier: profile.applicationIdentifier)
			?? ["application-identifier": profile.applicationIdentifier,
				"get-task-allow": false]
		return (try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)) ?? Data()
	}
}

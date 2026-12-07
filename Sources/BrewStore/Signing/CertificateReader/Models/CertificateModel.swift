// BrewStore — adapted from Feather (GPL-3.0).
// Feather origin: RyukSign/Utilities/CertificateReader/Models/CertificateModel.swift
// Adapted for BrewStore v1.0.0: BrewStore branding, no Core Data /
// Storage dependency, no account-based signing. See SIGNING-NOTES.md.

//
//  Certificate.swift
//  feather
//
//  Created by samara on 5/18/24.
//  Copyright (c) 2024 Samara M (khcrysalis)
//

import Foundation

// MARK: - Certificate (Mobileprovision file)
struct Certificate: Codable {
	var AppIDName: String
	var ApplicationIdentifierPrefix: [String]?
	var CreationDate: Date
	var Platform: [String]
	var IsXcodeManaged: Bool?
	var DeveloperCertificates: [Data]?
	var derEncodedProfile: Data
	var PPQCheck: Bool?
	var Entitlements: [String: AnyCodable]?
	var ExpirationDate: Date
	var Name: String
	var ProvisionsAllDevices: Bool?
	var ProvisionedDevices: [String]?
	var TeamIdentifier: [String]
	var TeamName: String
	var TimeToLive: Int
	var UUID: String
	var Version: Int

	enum CodingKeys: String, CodingKey {
		case AppIDName,
			 CreationDate,
			 Platform,
			 IsXcodeManaged,
			 DeveloperCertificates,
			 PPQCheck,
			 Entitlements,
			 ExpirationDate,
			 Name,
			 ProvisionedDevices,
			 TeamIdentifier,
			 TeamName,
			 TimeToLive,
			 UUID,
			 Version
		case derEncodedProfile = "DER-Encoded-Profile"

		// Explicit rawValue init (BrewStore): the synthesised one
		// builds a static lookup the optimiser promotes to immortal
		// refcount storage — see BUILD-NOTES.md.
		init?(rawValue: String) {
			switch rawValue {
			case "AppIDName": self = .AppIDName
			case "CreationDate": self = .CreationDate
			case "Platform": self = .Platform
			case "IsXcodeManaged": self = .IsXcodeManaged
			case "DeveloperCertificates": self = .DeveloperCertificates
			case "PPQCheck": self = .PPQCheck
			case "Entitlements": self = .Entitlements
			case "ExpirationDate": self = .ExpirationDate
			case "Name": self = .Name
			case "ProvisionedDevices": self = .ProvisionedDevices
			case "TeamIdentifier": self = .TeamIdentifier
			case "TeamName": self = .TeamName
			case "TimeToLive": self = .TimeToLive
			case "UUID": self = .UUID
			case "Version": self = .Version
			case "DER-Encoded-Profile": self = .derEncodedProfile
			default: return nil
			}
		}
	}
}

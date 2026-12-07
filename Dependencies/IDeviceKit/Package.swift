// swift-tools-version: 5.9
import PackageDescription

let package = Package(
	name: "IDeviceKit",
	platforms: [
		.iOS(.v15),
		.macOS(.v12),
	],
	products: [
		.library(
			name: "IDevice",
			targets: ["IDevice"]
		),
		.library(
			name: "IDeviceSwift",
			targets: ["IDeviceSwift"]
		),
	],
	targets: [
		// Vendored locally (PeakBrowser v1.0.1): the upstream release
		// zip (idevice v0.1.68, 213 MB) downloads fine, but SwiftPM's
		// extractor on this Linux VM rejects it ("End-of-central-directory
		// signature not found") even though the zip is valid — so the
		// build could never resolve the remote binary target here.
		// Only the ios-arm64 slice is vendored (PeakBrowser is iOS
		// device-only); Info.plist lists just that slice. Original
		// URL + checksum kept in VENDORED-FROM.txt for provenance.
		.binaryTarget(
			name: "IDevice",
			path: "IDevice.xcframework"
		),
		.target(
			name: "IDeviceSwift",
			dependencies: ["IDevice"]
		),
	]
)

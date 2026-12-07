// swift-tools-version: 5.8
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "Zsign",
	platforms: [
		.iOS(.v12),
		.macOS(.v10_15),
		.tvOS(.v12),
		.watchOS(.v8),
		.custom("xros", versionString: "1.3")
	],
	products: [
		.library(
			name: "zsignc",
			targets: ["ZsignC"]
		),
		.library(
			name: "Zsign",
			targets: ["Zsign"]
		),
	],
	dependencies: [
		// Vendored locally (Dependencies/OpenSSL, tag 3.3.3001) instead
		// of the remote URL: SwiftPM's --mirror clone of the upstream
		// repo fetches 1.3 GB of history at ~200 KB/s on this VM, while
		// a shallow tag checkout is 393 MB and takes under a minute.
		// Same package, same version — only the fetch route differs.
		.package(path: "../OpenSSL")
	],
	targets: [
		.target(
			name: "ZsignC",
			dependencies: [
				.product(name: "OpenSSL", package: "OpenSSL")
			],
			path: ".",
			exclude: [
				"src/common/archive.cpp",
				"src/zsign.cpp"
			],
			sources: [
				"src/archo.cpp",
				"src/bundle.cpp",
				"src/macho.cpp",
				"src/openssl.cpp",
				"swift/utils.mm",
				"src/signing.cpp",
				"swift/zsign.mm",
				"src/common/base64.cpp",
				"src/common/fs.cpp",
				"src/common/json.cpp",
				"src/common/log.cpp",
				"src/common/sha.cpp",
				"src/common/timer.cpp",
				"src/common/util.cpp"
			],
			publicHeadersPath: "src/include",
			cxxSettings: [
				.headerSearchPath("src"),
				.headerSearchPath("src/common"),
				// <openssl/...> includes: the XCFramework's headers are
				// flat, so a shim dir inside this package maps
				// openssl/*.h and OpenSSL/*.h onto them (openssl-include/,
				// symlinks to the vendored XCFramework's Headers).
				.headerSearchPath("openssl-include"),
				.unsafeFlags(["-std=c++17"])
			],
			linkerSettings: [
				.linkedFramework("OpenSSL"),
			]
		),
		.target(
			name: "Zsign",
			dependencies: [
				"ZsignC"
			],
			path: "swift",
			// The ObjC++ bridge files belong to ZsignC, not to this
			// Swift target — without the exclude SwiftPM warns about
			// unhandled files in this directory.
			exclude: [
				"zsign.mm",
				"utils.mm"
			],
			sources: [
				"zsign.swift"
			]
		)
	]
)

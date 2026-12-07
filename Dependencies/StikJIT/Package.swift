// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "StikJIT",
    // Floor is iOS 17.0 (BruStore's floor) so SwiftPM accepts the
    // dependency; the XCFramework itself requires iOS 17.4+ (its
    // MinimumOSVersion) and every JIT entry point in BruStore is
    // gated to iOS 17.4+ at runtime. Do NOT raise this to 17.4 —
    // that would force the whole app's minimum up.
    platforms: [.iOS("17.0")],
    products: [
        .library(
            name: "StikJIT",
            targets: ["StikJIT"]
        ),
    ],
    targets: [
        // Vendored locally (BruStore v1.0.4): the upstream release
        // zip downloads fine, but SwiftPM's extractor on this Linux
        // VM rejects remote binary zips (same failure as IDeviceKit's
        // 213 MB zip in PeakBrowser v1.0.1) — so the framework is
        // vendored as a local path. Only the ios-arm64 slice is kept
        // (BruStore is an iOS-device app); Info.plist lists just that
        // slice. Original URL + checksum kept in VENDORED-FROM.txt.
        // StikJIT is MPL-2.0 (see LICENSE in this folder): linking
        // it does NOT relicense BruStore (GPL-3.0 via Feather).
        .binaryTarget(
            name: "StikJIT",
            path: "StikJIT.xcframework"
        ),
    ]
)

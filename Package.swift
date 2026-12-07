// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BrewStore",
    // BrewStore needs no WKWebExtension, so the minimum stays iOS 17.0.
    // Keep in sync with IPHONEOS_DEPLOYMENT_TARGET / Info.plist.
    platforms: [.iOS("17.0")],
    products: [
        .executable(name: "BrewStore", targets: ["BrewStore"]),
    ],
    dependencies: [
        // Signing (Feather's Zsign, vendored the IPASign way).
        // Dependencies/Zsign is the literal upstream zsign package
        // (Feather's Zsign submodule, with IPASign's v1.3.1 nil-block
        // guards + v1.3.3 CMS fix); its own Package.swift pulls in
        // OpenSSL from the vendored shallow checkout at
        // Dependencies/OpenSSL (local path). The root package must NOT
        // also declare the OpenSSL package: two declarations made
        // SwiftPM copy OpenSSL.framework twice (IPASign).
        .package(path: "Dependencies/Zsign"),
        // IDeviceKitten (Feather): InstallationProxy install path +
        // HeartbeatManager. Vendored locally at
        // Dependencies/IDeviceKit/IDevice.xcframework (ios-arm64 slice
        // only). No account-based signing code.
        .package(path: "Dependencies/IDeviceKit"),
        // StikJIT (MPL-2.0, BrewStore v1.0.4): JIT for another
        // process over the RSD tunnel. Vendored locally at
        // Dependencies/StikJIT/StikJIT.xcframework (ios-arm64 slice
        // only, dynamic framework). See VENDORED-FROM.txt there.
        .package(path: "Dependencies/StikJIT"),
    ],
    targets: [
        // CZlib: tiny C wrapper around system zlib, copied from
        // CookieScript. BrewStore inflates Packages.gz (APT repos) and
        // reads zip entries (IPA Info.plist) with it.
        .target(
            name: "CZlib",
            path: "Sources/BrewStore/CZlib",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("z"),
            ]
        ),
        // FilePickerFix (v1.0.7): BrewStore's own file-picker fix,
        // linked into the app itself so a fresh sideloaded install
        // needs no "fix file picker" signing option. Two halves:
        // FilePickerFix.m (Feather/RyukSign, GPL-3.0, vendored) forces
        // the picker into copy mode + relocates picked files into tmp;
        // HostIdentityFix.m (BrewStore's own code) rewrites the
        // picker's host identifier to the signed app ID when a
        // re-sign made them disagree. ARC is forced on: the vendored
        // file is ARC code (Feather's Xcode project builds it with
        // ARC) and must mean the same thing here. The header declares
        // BrewFilePickerFixInstall(), called from BrewStoreApp.init —
        // an explicit call, not a constructor, so the linker cannot
        // drop the object as unreferenced.
        .target(
            name: "FilePickerFix",
            path: "Sources/BrewStore/FilePickerFix",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-fobjc-arc"]),
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("UIKit"),
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "BrewStore",
            dependencies: [
                "CZlib",
                "FilePickerFix",
                .product(name: "Zsign", package: "Zsign"),
                .product(name: "IDeviceSwift", package: "IDeviceKit"),
                // OnDevicePairing calls the IDevice FFI directly
                // (pairable_host_prepare / accept_fd,
                // rp_pairing_file_write) — an explicit product dep so
                // `import IDevice` is not a transitive import.
                .product(name: "IDevice", package: "IDeviceKit"),
                // StikJIT (v1.0.4): JIT enabling for another process.
                // Dynamic XCFramework — SwiftPM/ipeddle must embed it
                // in the .app's Frameworks/ (verified at build).
                .product(name: "StikJIT", package: "StikJIT"),
            ],
            exclude: [
                // Non-source files inside the target directory that
                // SwiftPM would otherwise flag as unhandled.
                // The CZlib C target lives inside the app target's
                // directory; SwiftPM forbids mixed-language targets, so
                // it is excluded here and built as its own target above.
                "CZlib",
                // Same for the FilePickerFix C target (v1.0.7).
                "FilePickerFix",
                "Signing/SIGNING-PLAN.md",
                "Signing/SIGNING-NOTES.md",
                "Signing/LICENSE-Feather.txt",
            ],
            // BundledTweaks (v1.0.8): the helper dylibs + ellekit.deb
            // the signing pipeline injects into OTHER apps. Shipped
            // as a bundle resource so BruTweakHandler finds them via
            // Bundle.main.url(forResource:withExtension:). Provenance
            // + checksums: Signing/BundledTweaks/VENDORED-FROM.txt;
            // rebuild the dylibs with scripts/build-bundled-dylibs.sh.
            resources: [
                .copy("Signing/BundledTweaks"),
            ],
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("Security"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("SystemConfiguration"),
                // WebKit (v1.0.6): the in-app processor-hosted
                // checkout (BruPaymentSheet.swift) is a WKWebView.
                .linkedFramework("WebKit"),
                // StikJIT (v1.0.4): its Swift interface imports
                // JavaScriptCore (script runner) and the framework
                // links IOKit internally — both must be linkable.
                .linkedFramework("JavaScriptCore"),
                .linkedFramework("IOKit"),
                // StikJIT.framework's own minimum is iOS 17.4 but
                // BrewStore's floor stays 17.0: weak-link it so dyld
                // does not refuse the whole app on iOS 17.0–17.3.
                // Every JIT entry point is runtime-gated to 17.4+
                // before any StikJIT symbol is touched, so the
                // framework is never used where it cannot load.
                .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "StikJIT"]),
                // _swiftImmortalRefCount (PeakBrowser BUILD-NOTES.md):
                // the -O compiler emits static-array/static-String
                // storage with an immortal refcount; this SDK's
                // libswiftCore.tbd does not list it, so the static link
                // fails. `-undefined dynamic_lookup` lets dyld resolve
                // it from libswiftCore at launch. Same class as the
                // Xcode case; not an app bug.
                .unsafeFlags(["-Xlinker", "-undefined", "-Xlinker", "dynamic_lookup"]),
            ]
        ),
    ]
)

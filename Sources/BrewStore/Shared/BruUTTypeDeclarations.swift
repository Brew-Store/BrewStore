// BruUTTypeDeclarations.swift
//
// BrewStore — the custom file types the app declares in Info.plist
// (`UTImportedTypeDeclarations`) and the system types its pickers
// rely on.
//
// v1.0.8: `UTType(filenameExtension:)` returns nil for an extension
// the system UTI database does not declare, and the Tweaks picker
// used to silently drop those types (`if let`), greying out .deb
// (and .dylib) files. Which extensions the stock iOS UTI database
// declares was verified against the iOS 18.6 SDK's
// UniformTypeIdentifiers.framework/Headers/UTCoreTypes.h — the
// authoritative list of system-declared UTIs, not a guess:
//   - DECLARED: appex (com.apple.application-and-system-extension,
//     "An application extension (.appex)"), framework
//     (com.apple.framework), bundle (com.apple.bundle), zip
//     (public.zip-archive), json (public.json), png (public.png),
//     plist (public.property-list), p12 (com.rsa.pkcs-12).
//   - NOT DECLARED: deb, dylib (no "dylib" string anywhere in the
//     iOS UTCoreTypes.h — macOS declares com.apple.mach-o-dylib,
//     iOS does not), entitlements, mobiledevicepairing,
//     mobileprovision, ipa, tipa.
//     v1.1.2 re-verified against the iOS 18.6 SDK on this host
//     (ipeddle SDK, UniformTypeIdentifiers.framework/Headers/
//     UTCoreTypes.h): zero occurrences of "ipa" or "tipa", and
//     zero of "com.apple.itunes.ipa". Neither extension is
//     system-declared, so UTType(filenameExtension:) can only
//     resolve them via an installed app's own declaration, or it
//     returns nil — which is why both pickers carry the
//     imported-identifier and .data fallbacks below.
// Feather/RyukSign declares its own imported deb + dylib types
// (thewonderofyou.Feather.deb / .dylib) — independent confirmation
// that the system does not declare those two.
//
// This file is Foundation-only (no UniformTypeIdentifiers, no
// SwiftUI) so the Linux host tests can compile it alongside the
// app. It is the single source of truth for: which extensions each
// picker requests, which of those need an imported declaration, and
// what that declaration says. host-tests/BruUTTypeHostTest.swift
// asserts this mapping matches the built Info.plist exactly, so
// the two cannot drift apart unnoticed.
//
// NOTE (v1.1.2): "tipa" IS declared now (see importedTypes) —
// nothing else owns that extension, so the app must declare it
// for the Apps picker to resolve it. "ipa" is deliberately still
// NOT imported: the system document type com.apple.itunes.ipa
// already owns it for "Open With", and the Apps picker falls back
// to `.data` for it, so nothing is silently dropped — it just
// picks over-broadly. mobileprovision (BrewCertificatesView) is
// likewise undeclared, same fallback, same reason; declaring it
// is a follow-up, not a fix.

import Foundation

enum BruUTTypeDeclarations {

    /// One UTImportedTypeDeclarations entry in Info.plist.
    struct ImportedType {
        let identifier: String
        let description: String
        let filenameExtensions: [String]
        let mimeTypes: [String]
        let conformsTo: [String]
    }

    /// The imported types BrewStore declares. Identifiers are
    /// BrewStore-owned (com.speakthepeak.brewstore.*) — none of
    /// them collides with a system type. deb/dylib follow
    /// Feather's precedent (imported, not exported: another app
    /// owns the format, BrewStore just needs to recognise it),
    /// including Feather's MIME types for those two.
    static let importedTypes: [ImportedType] = [
        ImportedType(
            identifier: "com.speakthepeak.brewstore.deb",
            description: "Debian Package",
            filenameExtensions: ["deb"],
            mimeTypes: ["application/x-debian-package", "application/x-deb"],
            conformsTo: ["public.data", "public.archive"]
        ),
        ImportedType(
            identifier: "com.speakthepeak.brewstore.dylib",
            description: "Dynamic Library",
            filenameExtensions: ["dylib"],
            mimeTypes: ["application/octet-stream"],
            conformsTo: ["public.data", "public.executable"]
        ),
        ImportedType(
            identifier: "com.speakthepeak.brewstore.entitlements",
            description: "Entitlements",
            filenameExtensions: ["entitlements"],
            mimeTypes: [],
            conformsTo: ["public.property-list"]
        ),
        ImportedType(
            identifier: "com.speakthepeak.brewstore.mobiledevicepairing",
            description: "Mobile Device Pairing File",
            filenameExtensions: ["mobiledevicepairing"],
            mimeTypes: [],
            conformsTo: ["public.property-list"]
        ),
        // v1.1.2: a .tipa is a TrollStore package — a zip with
        // exactly the same structure as an .ipa (Payload/*.app),
        // distinguished only by the extension. Nothing else owns
        // "tipa", so BrewStore declares it: same conformance as
        // an .ipa (public.data / public.zip-archive), extension
        // kept as-is everywhere, never renamed to .ipa.
        ImportedType(
            identifier: "com.speakthepeak.brewstore.tipa",
            description: "TrollStore Package",
            filenameExtensions: ["tipa"],
            mimeTypes: ["application/octet-stream"],
            conformsTo: ["public.data", "public.zip-archive"]
        ),
    ]

    /// Extensions the stock iOS UTI database already declares, so
    /// no imported declaration is needed for them. Verified against
    /// the iOS 18.6 SDK's UTCoreTypes.h (see the header comment).
    /// In particular `appex` is system-owned
    /// (com.apple.application-and-system-extension) — the v1.0.8
    /// queue listed it as a custom type to declare, but declaring
    /// our own identifier for an extension the system already owns
    /// would be redundant, so it is deliberately NOT in
    /// `importedTypes`.
    static let systemDeclaredExtensions: Set<String> = [
        "appex", "framework", "bundle", "zip", "json", "png", "plist", "p12",
    ]

    /// The Tweaks picker (TweaksView.tweakTypes) requests exactly
    /// these extensions. Keep in sync with the view.
    static let tweakPickerExtensions: [String] = [
        "dylib", "deb", "appex", "framework", "bundle", "zip",
    ]

    /// The Apps picker (AppsView.packageTypes) requests exactly
    /// these extensions. Keep in sync with the view. v1.1.2: a
    /// .tipa is imported, signed and installed exactly like an
    /// .ipa, and its extension is kept as-is (never renamed to
    /// .ipa). "ipa" is NOT in importedTypes above: the system
    /// document type com.apple.itunes.ipa already owns that
    /// extension for "Open With" (CFBundleDocumentTypes), so the
    /// picker resolves it via the system if it can and falls back
    /// to .data — over-broad, but nothing is dropped. "tipa" IS
    /// imported (see importedTypes): nothing else owns it, so the
    /// app must declare it for UTType(filenameExtension: "tipa")
    /// to resolve on device.
    static let appPickerExtensions: [String] = [
        "ipa", "tipa",
    ]

    /// The extensions the JIT pairing-file pickers request
    /// (SettingsView + the signing sheet): a plain .plist and a
    /// computer-made .mobiledevicepairing file. Keep in sync with
    /// the views. v1.1.7: the pairing pickers used to resolve these
    /// with a bare `UTType(filenameExtension:) ?? .data`, which
    /// never consulted the app's declared imported type for
    /// mobiledevicepairing (the system does not declare that
    /// extension — see the header comment). The v1.0.8 3-step
    /// fallback the Tweaks/Apps pickers got was never applied
    /// here, so this list now goes through `resolvePickerTypes`
    /// like theirs.
    static let pairingPickerExtensions: [String] = [
        "plist", "mobiledevicepairing",
    ]

    /// The imported-type identifier for an extension, if the app
    /// declares one for it in Info.plist. Nil for system-declared
    /// extensions (they need no declaration) and for extensions
    /// the app does not declare.
    static func importedTypeIdentifier(forExtension ext: String) -> String? {
        importedTypes.first { $0.filenameExtensions.contains(ext) }?.identifier
    }

    /// True when an extension is covered on a stock system: either
    /// the system declares it or the app imports it.
    static func isCovered(_ ext: String) -> Bool {
        systemDeclaredExtensions.contains(ext)
            || importedTypeIdentifier(forExtension: ext) != nil
    }

    /// The 3-step picker-type resolution (v1.0.8 pattern): for each
    /// requested extension, prefer the system type, then the app's
    /// declared imported type, then `.data` (appended once) — a
    /// requested file type must never be silently dropped from a
    /// picker. Generic over the type so the Linux host tests can
    /// exercise the exact logic the views run, with a stand-in
    /// type (UTType itself cannot run on the host). The views pass
    /// `UTType(filenameExtension:)` and the declared-identifier
    /// lookup as the two resolvers.
    static func resolvePickerTypes<PickerType: Equatable>(
        forExtensions extensions: [String],
        data: PickerType,
        resolveExtension: (String) -> PickerType?,
        resolveIdentifier: (String) -> PickerType?
    ) -> [PickerType] {
        var out: [PickerType] = []
        for ext in extensions {
            if let type = resolveExtension(ext) {
                out.append(type)
            } else if let type = resolveIdentifier(ext) {
                out.append(type)
            } else if !out.contains(data) {
                out.append(data)
            }
        }
        return out
    }
}

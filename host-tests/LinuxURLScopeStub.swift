// LinuxURLScopeStub.swift
//
// TEST-ONLY shim: `URL.startAccessingSecurityScopedResource()` /
// `stopAccessingSecurityScopedResource()` do not exist in
// swift-corelibs-foundation (Apple-platform APIs). BrewScopedFile.swift
// calls them, so host tests that compile the real file need these
// stubs. Bodies are no-ops (return false / do nothing) — host tests
// exercise the copy contract, not the iOS scope itself.
// The same shim lives inside BruStoresStubs.swift for the BrewStores
// tests; it is duplicated here rather than shared because that file
// also drags in the signing-engine stubs + Combine, which this test
// does not need. The two must stay identical.
//
// NOT part of the app and must never be added to Package.swift or
// any app target.

import Foundation

extension URL {
    func startAccessingSecurityScopedResource() -> Bool { false }
    func stopAccessingSecurityScopedResource() {}
}

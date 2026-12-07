// UIKitStub.swift
//
// TEST-ONLY stub. BruSigningModels.swift imports UIKit for UIImage,
// and UIKit does not exist on Linux. This minimal stub provides
// exactly the UIKit API surface BruSigningModels.swift and
// BrewStores.swift use (`UIImage` + `init?(data:)` + `pngData()`),
// so the host tests can compile and run on this VM. The stub image
// initializer always returns nil — the host tests never exercise
// icon extraction. It is NOT part of the app and must never be
// added to Package.swift or any app target.
//
// Built by run-host-tests.sh as a separate module named UIKit.

import Foundation

public class UIImage {
    public init?(data: Data) { return nil }
    public init?(contentsOfFile path: String) { return nil }
    public func pngData() -> Data? { return nil }
}

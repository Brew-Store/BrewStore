// SwiftUIStub.swift
//
// TEST-ONLY stub. BruModels.swift imports SwiftUI for Color /
// LinearGradient / ColorScheme, and SwiftUI does not exist on
// Linux. This minimal stub provides exactly the SwiftUI API surface
// BruModels.swift uses, so the host tests can compile and run on
// this VM. It is NOT part of the app and must never be added to
// Package.swift or any app target.
//
// Built by run-host-tests.sh as a separate module named SwiftUI:
//   swiftc -emit-module -module-name SwiftUI -o SwiftUI.swiftmodule \
//       -c -o SwiftUI.o SwiftUIStub.swift

public struct Color: Equatable {
    public init(red: Double, green: Double, blue: Double) {}
}

public struct UnitPoint: Equatable {
    public static let leading = UnitPoint()
    public static let trailing = UnitPoint()
}

public struct LinearGradient {
    public init(colors: [Color], startPoint: UnitPoint, endPoint: UnitPoint) {}
}

public enum ColorScheme {
    case light
    case dark
}

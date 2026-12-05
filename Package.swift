// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WattMeter",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "WattMeter", targets: ["WattMeter"])
    ],
    targets: [
        .executableTarget(
            name: "WattMeter",
            path: "Sources/WattMeter",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement")
            ]
        )
    ]
)

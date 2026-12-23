// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KKMK2Controller",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "KKMK2Controller",
            targets: ["KKMK2Controller"]
        )
    ],
    targets: [
        .executableTarget(
            name: "KKMK2Controller",
            path: "Sources/KKMK2Controller",
            linkerSettings: [
                .linkedFramework("CoreMIDI"),
                .linkedFramework("IOKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        )
    ]
)

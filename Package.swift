// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwitchTextToAudio",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SwitchTextToAudioCore", targets: ["SwitchTextToAudioCore"]),
        .executable(name: "SwitchTextToAudio", targets: ["SwitchTextToAudio"]),
    ],
    targets: [
        .target(
            name: "SwitchTextToAudioCore",
            dependencies: [],
            linkerSettings: [
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "SwitchTextToAudio",
            dependencies: ["SwitchTextToAudioCore"],
            exclude: ["Info.plist"],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Vision"),
            ]
        ),
        .testTarget(
            name: "SwitchTextToAudioCoreTests",
            dependencies: ["SwitchTextToAudioCore"]
        ),
    ]
)

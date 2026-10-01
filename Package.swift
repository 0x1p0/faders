// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Faders",
    platforms: [.macOS("14.2")],
    targets: [
        .executableTarget(
            name: "Faders",
            path: "Sources/Faders",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "FadersTests",
            dependencies: ["Faders"],
            path: "Tests/FadersTests"
        ),
    ]
)

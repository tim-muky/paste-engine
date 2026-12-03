// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PasteEngine",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "PasteEngine",
            path: "Sources/PasteEngine",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CryptoKit"),
                .linkedFramework("LocalAuthentication"),
                .linkedFramework("Security"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Vision"),
            ]
        )
    ]
)

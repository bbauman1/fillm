// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Fillm",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Only its Cohere speech recognition. Without the traits, its text-to-speech and speaker parts stay out.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7", traits: []),
    ],
    targets: [
        .executableTarget(
            name: "Fillm",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/Fillm",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                // What later versions of Swift do by themselves.
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("MemberImportVisibility"),
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("Speech"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ]
)

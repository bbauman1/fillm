// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Fillm",
    platforms: [.macOS(.v26)],
    dependencies: [
        // Only its Cohere speech recognition. Without the traits, its text-to-speech and speaker parts stay out.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7", traits: []),
        // Updates. A prebuilt framework that build-app.sh puts into the app.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
    ],
    targets: [
        .executableTarget(
            name: "Fillm",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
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
                // Where Sparkle is in the app.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        )
    ]
)

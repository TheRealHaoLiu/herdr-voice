// swift-tools-version: 6.0
// The Mac helper: the system-wide talk key, the microphone and the voice. Every rule about text and speech order
// comes from HerdrVoiceCore (../../ios/Core) and from the host commands (../../host); see README.md.
import PackageDescription

let package = Package(
    name: "HerdrVoiceHelper",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HerdrVoiceHelper", targets: ["HerdrVoiceHelper"]),
        .library(name: "HerdrVoiceHelperKit", targets: ["HerdrVoiceHelperKit"]),
    ],
    dependencies: [
        .package(path: "../../ios/Core"),
        // Speech-to-text (Parakeet), the same pin as the phone app.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.3"),
    ],
    targets: [
        // Everything that can be tested without a microphone, a key or a voice: the client's flow, the host and
        // herdr-core calls, the focus lookup. No FluidAudio here, so the tests build quickly.
        .target(
            name: "HerdrVoiceHelperKit",
            dependencies: [.product(name: "HerdrVoiceCore", package: "Core")]
        ),
        // The app shell: the floating panel, its menu and the settings window, the talk key, the microphone, Parakeet and
        // the system voice.
        .executableTarget(
            name: "HerdrVoiceHelper",
            dependencies: [
                "HerdrVoiceHelperKit",
                .product(name: "HerdrVoiceCore", package: "Core"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),
        .testTarget(
            name: "HerdrVoiceHelperKitTests",
            dependencies: ["HerdrVoiceHelperKit", .product(name: "HerdrVoiceCore", package: "Core")]
        ),
    ],
    swiftLanguageModes: [.v5]
)

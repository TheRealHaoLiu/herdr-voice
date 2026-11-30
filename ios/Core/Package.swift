// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HerdrVoiceCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HerdrVoiceCore", targets: ["HerdrVoiceCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.2"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
    ],
    targets: [
        // One small Objective-C function: Swift cannot catch the exceptions the audio engine raises.
        .target(name: "HerdrVoiceGuard"),
        .target(
            name: "HerdrVoiceCore",
            dependencies: [
                "HerdrVoiceGuard",
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            // The files in Resources/ are symlinks into host/, programs/ and ios/tour.md: one copy of each.
            resources: [.copy("Resources/say"), .copy("Resources/hear"), .copy("Resources/instruction"),
                        .copy("Resources/programs"), .copy("Resources/tour.md")]
        ),
        .testTarget(
            name: "HerdrVoiceCoreTests",
            dependencies: ["HerdrVoiceCore"]
        ),
    ],
    swiftLanguageModes: [.v5]
)

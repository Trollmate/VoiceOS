// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VoiceOS",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "VoiceOS",
            path: "Sources/VoiceOS"
        )
    ]
)

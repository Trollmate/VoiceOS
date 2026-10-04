// swift-tools-version:5.9
import PackageDescription

// The second VoiceOS: same app, but its logic comes from the shared Rust core
// instead of its own Swift. It installs beside the original under a different
// name and bundle identifier, so both can run and be compared.
//
// The core is linked by build_next.sh, which passes the static library to the
// linker directly. Keeping it out of here means the package still resolves on a
// machine where the core has not been built yet.
let package = Package(
    name: "VoiceOSNext",
    platforms: [.macOS(.v13)],
    targets: [
        .systemLibrary(name: "CVoiceOSCore", path: "Sources/CVoiceOSCore"),
        .executableTarget(
            name: "VoiceOSNext",
            dependencies: ["CVoiceOSCore"],
            path: "Sources/VoiceOSNext"
        ),
    ]
)

// swift-tools-version: 5.9
import PackageDescription

// Native macOS client for Ecosys.
//
// The SwiftUI app (`Ecosys`) uses `EcosysKit` for the shared Rust Noise core
// (linked statically from `core/` via the existing C ABI) and for the LAN
// discovery/transfer protocol. The Rust static library is built by
// `scripts/build-app.sh` (or the Build macOS workflow) into
// `macos/NativeCore/lib/libecosys_core.a`; the linker search path is passed on
// the command line with `-Xlinker -L<path>`.
let package = Package(
    name: "EcosysMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Ecosys", targets: ["Ecosys"]),
        .library(name: "EcosysKit", targets: ["EcosysKit"])
    ],
    targets: [
        .target(
            name: "CEcosysCore",
            path: "Sources/CEcosysCore",
            publicHeadersPath: "include"
        ),
        .target(
            name: "EcosysKit",
            dependencies: ["CEcosysCore"],
            path: "Sources/EcosysKit",
            linkerSettings: [
                .linkedLibrary("ecosys_core")
            ]
        ),
        .executableTarget(
            name: "Ecosys",
            dependencies: ["EcosysKit"],
            path: "Sources/Ecosys"
        ),
        .testTarget(
            name: "EcosysKitTests",
            dependencies: ["EcosysKit"],
            path: "Tests/EcosysKitTests"
        )
    ]
)

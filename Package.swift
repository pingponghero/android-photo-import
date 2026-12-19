// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TransferKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TransferKit", targets: ["TransferKit"]),
        .executable(name: "transfer", targets: ["transfer"]),
        .executable(name: "AndroidPhotoImport", targets: ["AndroidPhotoImport"]),
    ],
    targets: [
        // The engine: no UI imports. The app and the CLI are thin layers on top.
        .target(name: "TransferKit"),
        .executableTarget(name: "transfer", dependencies: ["TransferKit"]),
        // The Mac app (SwiftUI). `scripts/build-app.sh` wraps this into a real .app bundle.
        .executableTarget(name: "AndroidPhotoImport", dependencies: ["TransferKit"]),
        .testTarget(name: "TransferKitTests", dependencies: ["TransferKit"]),
    ]
)

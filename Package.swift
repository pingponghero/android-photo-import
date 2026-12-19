// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TransferKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TransferKit", targets: ["TransferKit"]),
        .executable(name: "transfer", targets: ["transfer"]),
    ],
    targets: [
        // The engine: no UI imports. The app and the CLI are thin layers on top.
        .target(name: "TransferKit"),
        .executableTarget(name: "transfer", dependencies: ["TransferKit"]),
        .testTarget(name: "TransferKitTests", dependencies: ["TransferKit"]),
    ]
)

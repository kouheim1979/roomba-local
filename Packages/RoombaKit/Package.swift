// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RoombaKit",
    defaultLocalization: "ja",
    platforms: [.iOS("26.0"), .macOS("15.0")],
    products: [
        .library(name: "RoombaKit", targets: ["RoombaKit"])
    ],
    targets: [
        .target(name: "RoombaKit"),
        .testTarget(name: "RoombaKitTests", dependencies: ["RoombaKit"])
    ]
)

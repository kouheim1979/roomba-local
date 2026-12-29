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
        // iOS標準の旧TLS機能を呼ぶための薄い層。外部のライブラリは含まない。
        .target(name: "LegacyTLS", linkerSettings: [.linkedFramework("Security")]),
        .target(name: "RoombaKit", dependencies: ["LegacyTLS"]),
        .testTarget(name: "RoombaKitTests", dependencies: ["RoombaKit"])
    ]
)

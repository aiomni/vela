// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vela",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "LockLab", targets: ["LockLab"]),
        .executable(name: "VelaTouchLab", targets: ["VelaTouchLab"]),
        .executable(name: "Vela", targets: ["Vela"]),
        .executable(name: "VelaConnect", targets: ["VelaConnect"])
    ],
    dependencies: [
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "154.0.0"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.104.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", exact: "2.37.5"),
        .package(url: "https://github.com/apple/swift-nio-http2.git", exact: "1.46.1")
    ],
    targets: [
        .target(name: "TouchLabCore"),
        .executableTarget(name: "VelaTouchLab", dependencies: ["TouchLabCore", "VelaLocalization"]),
        .testTarget(name: "TouchLabCoreTests", dependencies: ["TouchLabCore"]),
        .executableTarget(name: "LockLab", dependencies: ["VelaLocalization"]),
        .target(name: "VelaResources"),
        .target(name: "VelaLocalization", dependencies: ["VelaResources"], resources: [.copy("Resources/zh-Hans.json")]),
        .target(name: "LidServiceShared"),
        .target(name: "AppUpdateCore"),
        .target(name: "RemoteNetworkBridge"),
        .target(name: "RemoteCore", dependencies: ["RemoteNetworkBridge"]),
        .target(name: "RemoteDisplayBridge", linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation")]),
        .target(name: "ColorSyncCleanupShared"),
        .executableTarget(name: "VelaColorSyncCleanup", dependencies: ["ColorSyncCleanupShared"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "RemoteRTC", dependencies: ["RemoteCore", "RemoteDisplayBridge", "ColorSyncCleanupShared", .product(name: "WebRTC", package: "WebRTC")],
                swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "RemoteServer", dependencies: ["VelaResources", "RemoteCore", "RemoteRTC",
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOHTTP1", package: "swift-nio"),
            .product(name: "NIOHTTP2", package: "swift-nio-http2"),
            .product(name: "NIOSSL", package: "swift-nio-ssl")],
            resources: [.copy("Web")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "VelaConnect", dependencies: ["VelaLocalization", "RemoteCore", "RemoteRTC"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Vela", dependencies: ["VelaResources", "ColorSyncCleanupShared", "RemoteRTC", "VelaLocalization", "LidServiceShared", "RemoteCore", "RemoteServer", "AppUpdateCore"], resources: [.copy("Assets")]),
        .testTarget(name: "VelaLocalizationTests", dependencies: ["VelaLocalization", "VelaResources", "RemoteCore"]),
        .testTarget(name: "VelaConnectTests", dependencies: ["VelaConnect", "RemoteCore", "RemoteRTC", "RemoteServer"]),
        .testTarget(name: "AppUpdateCoreTests", dependencies: ["AppUpdateCore"]),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"]),
        .testTarget(name: "RemoteServerTests", dependencies: ["RemoteServer", "ColorSyncCleanupShared"])
    ]
)

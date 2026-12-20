// swift-tools-version: 6.0
// 同步核心：只依赖 Foundation，可在 macOS / Windows / Linux 上 swift build + swift test。
// 相册访问（PhotoKit）、网络（URLSession）、UDP 发现等平台相关代码留在 App target 里。
import PackageDescription

let package = Package(
    name: "PhonoSyncCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(name: "PhonoSyncCore", targets: ["PhonoSyncCore"])
    ],
    targets: [
        .target(
            name: "PhonoSyncCore",
            path: "Sources/PhonoSyncCore"
        ),
        .testTarget(
            name: "PhonoSyncCoreTests",
            dependencies: ["PhonoSyncCore"],
            path: "Tests/PhonoSyncCoreTests"
        ),
    ]
)

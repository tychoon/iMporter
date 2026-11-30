// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PhotoFlow",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PhotoFlow", targets: ["PhotoFlow"])
    ],
    targets: [
        .executableTarget(
            name: "PhotoFlow",
            path: "Sources/PhotoFlow",
            linkerSettings: [
                // VideoPlayer 由 _AVKit_SwiftUI 提供，其 AppKit 视图类继承自 AVKit 中的
                // AVPlayerView / AVPlayerViewController。仅链接 _AVKit_SwiftUI 时运行时拿不到
                // 父类元数据，SwiftUI 首次创建 VideoPlayer 会 getSuperclassMetadata 失败并 abort。
                .linkedFramework("AVKit"),
                .linkedFramework("AVFoundation")
            ]
        )
    ]
)

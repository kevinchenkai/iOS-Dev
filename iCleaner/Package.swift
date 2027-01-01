// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "iCleaner",
    platforms: [.macOS(.v26)],
    targets: [
        // 扫描、规则、安全校验等核心逻辑，不依赖界面
        .target(name: "CleanCore"),
        // SwiftUI 界面
        .executableTarget(name: "iCleaner", dependencies: ["CleanCore"]),
        .testTarget(name: "CleanCoreTests", dependencies: ["CleanCore"]),
    ],
    swiftLanguageModes: [.v6]
)

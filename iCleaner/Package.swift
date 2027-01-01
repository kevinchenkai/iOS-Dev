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
        // 只读命令行。不能叫 icleaner：磁盘不区分大小写，会和 App 的可执行文件互相覆盖
        .executableTarget(name: "icleaner-cli", dependencies: ["CleanCore"]),
        .testTarget(name: "CleanCoreTests", dependencies: ["CleanCore"]),
    ],
    swiftLanguageModes: [.v6]
)

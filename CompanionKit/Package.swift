// swift-tools-version: 6.4
import PackageDescription

// CompanionKit：iOS 协议内核（纯 Foundation，R4：禁止 SwiftUI/UIKit/AppKit）。
// 另有 ContractChecks 可执行目标：当本机 CommandLineTools 的 SwiftPM 不可用时，
// 可直接用 swiftc 编译并运行同一批契约断言（见 Scripts/verify.sh）。
let package = Package(
    name: "CompanionKit",
    platforms: [.iOS(.v27), .macOS(.v14)],
    products: [
        .library(name: "CompanionKit", targets: ["CompanionKit"]),
    ],
    targets: [
        .target(name: "CompanionKit"),
        .executableTarget(name: "ContractChecks", dependencies: ["CompanionKit"]),
        .testTarget(name: "CompanionKitTests", dependencies: ["CompanionKit"]),
    ]
)

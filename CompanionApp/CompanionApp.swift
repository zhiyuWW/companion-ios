import CompanionKit
import Foundation
import SwiftUI

/// CompanionApp 入口：SwiftUI App 生命周期，首屏只有骨架版 RootView。
@main
struct CompanionApp: App {
    /// M14c：冷启动阶段 1 —— 进程内第一段可执行代码（SwiftUI `App.init`）。
    init() {
        PerformanceTrace.shared.begin()
        // M47：崩溃记录捕获（NSSetUncaughtExceptionHandler）+ 落盘 Application Support/CompanionDiagnostics。
        DiagnosticsCrashCapture.install()
        BackgroundRefreshCoordinator.shared.register()
        print("[LaunchTrace] processStart")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// App 层 Outbox 装配点（M14a）：目录由 App 决定，CompanionKit 只做纯逻辑 + 文件抽象。
///
/// 落盘位置：`Application Support/CompanionOutbox/outbox.json`（系统容器内，随 App 卸载清理；
/// 不进 iCloud 备份的是令牌，队列里只有非敏感写请求路径/正文与幂等键，R7 不受影响）。
/// **M16b 已接通**：`Home/HomeModel.swift` 在装配时用生产 `GatewayClient`（它已实现 `OutboxSending`，
/// 见 CompanionKit/.../Network/GatewayClient.swift:526）构造磁盘队列，并在每次 `/status` 成功后
/// 调 `replayPending()` 重放——等价 Android `CompanionSpaceApp.kt:73-81` 的启动重放触发。
enum AppOutbox {
    /// `Application Support/CompanionOutbox`；目录不存在时由 `OutboxFileStore` 首次写入创建。
    static var storageDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("CompanionOutbox", isDirectory: true)
    }

    /// 用磁盘队列装配 Outbox；`sender` 由调用方传入（`GatewayClient` 已实现 `OutboxSending`）。
    static func makeOutbox(sender: any OutboxSending) -> Outbox {
        Outbox(storage: OutboxFileStore(directoryURL: storageDirectory), sender: sender)
    }
}

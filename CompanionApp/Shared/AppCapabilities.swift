import Foundation
import CompanionKit

/// App 层唯一共享的能力位入口（M36）。
///
/// 整个 App 只有一个 `ServerCapabilityCache`：首页 / 设置页 / 配对探测把
/// `/health`、`/status` 的结果喂进同一份缓存，端点 404/405 的降级位也只落这一份。
/// 缓存本身按**归一化 serverURL** 分桶（`ServerCapabilities.kt:43-55` 同口径），
/// 所以切服务器天然隔离，不会继承上一个服务器的降级标记。
///
/// 为什么只做单例、不做多实例：Android 侧 `ServerCapabilities` 也是进程级单例
/// （`ServerCapabilities.kt:68-82` 的 `activeServerKey` 语义），多实例会让
/// `/moment` / `/travel/*` 在不同页面各自重新探测一遍不存在的端点。
enum AppCapabilities {
    /// 进程内唯一缓存（actor，Sendable，可安全跨 @MainActor 传递）。
    static let cache = ServerCapabilityCache()
    /// 纯逻辑装配层（CompanionKit 内，可被 `swift test` 覆盖）。
    static let coordinator = ServerCapabilityCoordinator(cache: cache)
}

import Foundation
import Testing
@testable import CompanionKit

// M44 用户可见增量：应用内网页对局 / 伙伴头像 / 首页壁纸的纯逻辑。
// App 层接线（WKWebView 宿主、首页 Hero、背景层）只做 xcodebuild 编译验证（无 App 测试目标）。

private let m44Base = "https://gateway.example.test"

@Suite("M44 应用内网页对局入口")
struct M44GameRoomWebPolicyTests {
    @Test("http/https 房间链接可载入，非 http(s) 一律不进 WKWebView")
    func loadable() {
        #expect(GameRoomWebPolicy.loadableURL(from: "https://gateway.example.test/game/room/abc")?.absoluteString == "https://gateway.example.test/game/room/abc")
        #expect(GameRoomWebPolicy.loadableURL(from: "  http://192.0.2.10:6322/room/1  ") != nil)
        #expect(GameRoomWebPolicy.loadableURL(from: "") == nil)
        #expect(GameRoomWebPolicy.loadableURL(from: "javascript:alert(1)") == nil)
        #expect(GameRoomWebPolicy.loadableURL(from: "data:text/html,hi") == nil)
        #expect(GameRoomWebPolicy.loadableURL(from: "file:///tmp/room.html") == nil)
        #expect(GameRoomWebPolicy.loadableURL(from: "ftp://gateway.example.test/room") == nil)
    }

    @Test("同源判定含默认端口；无 baseURL 不预置 Cookie")
    func sameOrigin() {
        let base = URL(string: m44Base + "/")!
        #expect(GameRoomWebPolicy.isSameOrigin(URL(string: m44Base + "/game/room")!, baseURL: base))
        #expect(!GameRoomWebPolicy.isSameOrigin(URL(string: "http://gateway.example.test/game")!, baseURL: base))
        #expect(!GameRoomWebPolicy.isSameOrigin(URL(string: "https://other.example.test/game")!, baseURL: base))
        #expect(!GameRoomWebPolicy.isSameOrigin(URL(string: m44Base + "/g")!, baseURL: nil))
        #expect(GameRoomWebPolicy.origin(of: URL(string: "https://Gateway.Example.Test/g")!) == "https://gateway.example.test:443")
        #expect(GameRoomWebPolicy.origin(of: URL(string: "http://192.0.2.10:6322/g")!) == "http://192.0.2.10:6322")
    }

    @Test("渲染进程退出退避 1/2/5 秒，用尽后交给手动重试")
    func rendererBackoff() {
        #expect(GameRoomWebPolicy.retryDelay(afterRendererLoss: 0) == nil)
        #expect(GameRoomWebPolicy.retryDelay(afterRendererLoss: 1) == 1)
        #expect(GameRoomWebPolicy.retryDelay(afterRendererLoss: 2) == 2)
        #expect(GameRoomWebPolicy.retryDelay(afterRendererLoss: 3) == 5)
        #expect(GameRoomWebPolicy.retryDelay(afterRendererLoss: 4) == nil)
    }
}

@Suite("M44 伙伴头像解析")
struct M44CompanionAvatarTests {
    @Test("绝对地址原样；相对 /avatar 拼到网关基地址（容忍尾部斜杠）")
    func resolution() {
        #expect(CompanionAvatarSync.resolveAvatarURL(baseURLString: m44Base, raw: "https://cdn.example.test/a.png")?.absoluteString == "https://cdn.example.test/a.png")
        #expect(CompanionAvatarSync.resolveAvatarURL(baseURLString: m44Base, raw: "/avatar")?.absoluteString == m44Base + "/avatar")
        #expect(CompanionAvatarSync.resolveAvatarURL(baseURLString: m44Base + "/", raw: "/avatar")?.absoluteString == m44Base + "/avatar")
        #expect(CompanionAvatarSync.cacheKey(baseURLString: m44Base, raw: "/avatar") == m44Base + "/avatar")
        #expect(CompanionAvatarSync.cacheKey(baseURLString: m44Base + "/", raw: "/avatar") == m44Base + "/avatar")
        #expect(CompanionAvatarSync.cacheKey(baseURLString: m44Base, raw: "") == "")
    }

    @Test("空串 / data: / 非 http(s) / 无 base 不产生远端头像地址")
    func rejects() {
        #expect(CompanionAvatarSync.resolveAvatarURL(baseURLString: m44Base, raw: "") == nil)
        #expect(CompanionAvatarSync.resolveAvatarURL(baseURLString: m44Base, raw: "data:image/png;base64,AAAA") == nil)
        #expect(CompanionAvatarSync.resolveAvatarURL(baseURLString: m44Base, raw: "file:///tmp/a.png") == nil)
        #expect(CompanionAvatarSync.resolveAvatarURL(baseURLString: nil, raw: "/avatar") == nil)
        #expect(!CompanionAvatarSync.isRemoteAvatarURL("data:image/png;base64,AAAA"))
        #expect(CompanionAvatarSync.isRemoteAvatarURL(m44Base + "/avatar"))
    }

    @Test("无头像回退首字母：中文首字 / 英文双首字母 / 空名占位")
    func initials() {
        #expect(CompanionAvatarSync.fallbackInitials(displayName: "小满") == "小")
        #expect(CompanionAvatarSync.fallbackInitials(displayName: "Companion Bot") == "CB")
        #expect(CompanionAvatarSync.fallbackInitials(displayName: "  ") == "伴")
        #expect(CompanionAvatarSync.fallbackInitials(displayName: nil) == "伴")
    }

    @Test("404 负缓存按服务器隔离、可单服务器或全量重置")
    func probeCache() {
        let cache = CompanionAvatarProbeCache()
        #expect(cache.shouldProbe(baseURLString: m44Base))
        cache.markMissing(baseURLString: m44Base)
        #expect(!cache.shouldProbe(baseURLString: m44Base))
        #expect(cache.shouldProbe(baseURLString: "https://other.example.test"))
        #expect(cache.missingServerCount() == 1)
        cache.reset(baseURLString: m44Base + "/")
        #expect(cache.shouldProbe(baseURLString: m44Base))
        cache.markMissing(baseURLString: m44Base)
        cache.reset()
        #expect(cache.missingServerCount() == 0)
        #expect(!cache.shouldProbe(baseURLString: nil))
    }
}

@Suite("M44 首页壁纸选择")
struct M44HomeWallpaperPolicyTests {
    @Test("按明暗取对应壁纸文件名；未设置返回空串")
    func keySelection() {
        let settings = AppSettings(dayWallpaperPath: "wallpaper_day.jpg", nightWallpaperPath: "wallpaper_night.jpg")
        #expect(HomeWallpaperPolicy.wallpaperKey(settings: settings, isDark: false) == "wallpaper_day.jpg")
        #expect(HomeWallpaperPolicy.wallpaperKey(settings: settings, isDark: true) == "wallpaper_night.jpg")
        #expect(HomeWallpaperPolicy.wallpaperKey(settings: AppSettings(), isDark: false) == "")
    }

    @Test("空 key / 目录穿越 / 缺失文件 → 回退渐变（nil）")
    func rejectsMissing() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("m44-wallpaper-" + UUID().uuidString)
        #expect(HomeWallpaperPolicy.resolvedURL(directory: dir, key: "") == nil)
        #expect(HomeWallpaperPolicy.resolvedURL(directory: dir, key: "../escape.jpg") == nil)
        #expect(HomeWallpaperPolicy.resolvedURL(directory: dir, key: "wallpaper_day.jpg") == nil)
    }

    @Test("已落盘非空文件才渲染")
    func resolvesExisting() {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("m44-wallpaper-" + UUID().uuidString)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("wallpaper_day.jpg")
        _ = fm.createFile(atPath: file.path, contents: Data("fake-jpeg".utf8))
        #expect(HomeWallpaperPolicy.resolvedURL(directory: dir, key: "wallpaper_day.jpg")?.lastPathComponent == "wallpaper_day.jpg")
        #expect(HomeWallpaperPolicy.resolvedURL(directory: dir, key: "wallpaper_day.jpg..") == nil)
        try? fm.removeItem(at: dir)
    }

    @Test("遮罩明暗均存在且夜间更重")
    func scrim() {
        #expect(HomeWallpaperPolicy.scrimOpacity(isDark: false) > 0)
        #expect(HomeWallpaperPolicy.scrimOpacity(isDark: true) > HomeWallpaperPolicy.scrimOpacity(isDark: false))
    }
}

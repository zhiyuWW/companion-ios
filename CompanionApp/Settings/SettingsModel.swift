import SwiftUI
import UIKit
import ImageIO
import CompanionKit

/// 设置页状态机（M9）：本地偏好（UserDefaults）+ 连接诊断（/status + /health）+ 退出配对（/session/close）。
///
/// 纯逻辑在 CompanionKit/Settings（可单测），本文件只做 App 层适配：颜色、Keychain 清理、目录选择。
@MainActor
@Observable
final class SettingsModel {
    private(set) var settings: AppSettings
    private(set) var diagnostics: SettingsDiagnostics?
    /// V2-only 能力位降级提示（M36）：与首页共用同一份 `ServerCapabilityCache`，
    /// 设置页诊断里按 serverURL 显示「仅存本机 · 未同步」等诚实文案。
    private(set) var capabilityNotes: [ServerCapabilityDegradationRow] = []
    /// 当前生效网关的实时能力快照，用于动态刷新设置项可用性（避免连接 7.5.10+ 后仍显示旧版 7.5.7 缺失）。
    private(set) var liveCapabilities: ServerCapabilities = ServerCapabilities()
    private(set) var isRefreshing = false
    private(set) var isRunningPreflight = false
    private(set) var preflightItems: [ConnectionPreflight.Item] = []
    private(set) var isSigningOut = false
    private(set) var lastErrorText: String?
    private(set) var lastRefreshedAt: Date?
    /// 短暂提示（清理缓存结果等），触发 App 层触觉反馈。
    private(set) var toast: String?
    private(set) var toastCount = 0

    let config: GatewayConfig
    let tokenStore: KeychainTokenStore
    private let settingsStore: SettingsStore
    private let transport: any HTTPTransport
    /// M36：全 App 共享同一个能力位装配层（不新建实例，避免重复探测不存在的端点）。
    private let capabilities: ServerCapabilityCoordinator
    private let cachesDirectory: URL
    private let tempDirectory: URL

    convenience init(
        config: GatewayConfig,
        tokenStore: KeychainTokenStore,
        settingsStore: SettingsStore = SettingsStore()
    ) {
        let fm = FileManager.default
        self.init(
            config: config,
            tokenStore: tokenStore,
            settingsStore: settingsStore,
            preloadedSettings: settingsStore.load(),
            cachesDirectory: fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory,
            tempDirectory: fm.temporaryDirectory,
            transport: URLSessionTransport()
        )
    }

    /// M14c：启动引导已把 UserDefaults 读取 / JSON 解码 / 目录查询 / URLSession 构造放到后台，
    /// 主线程只做装配；行为与上面的便捷初始化完全一致。
    init(
        config: GatewayConfig,
        tokenStore: KeychainTokenStore,
        settingsStore: SettingsStore = SettingsStore(),
        preloadedSettings: AppSettings,
        cachesDirectory: URL,
        tempDirectory: URL,
        transport: any HTTPTransport,
        capabilityCoordinator: ServerCapabilityCoordinator = AppCapabilities.coordinator
    ) {
        self.config = config
        self.tokenStore = tokenStore
        self.settingsStore = settingsStore
        self.settings = preloadedSettings
        self.capabilities = capabilityCoordinator
        self.transport = transport
        self.cachesDirectory = cachesDirectory
        self.tempDirectory = tempDirectory
    }

    private var client: GatewayClient {
        let store = tokenStore
        return GatewayClient(
            baseURL: config.baseURL,
            transport: transport,
            capabilityCache: capabilities.cache,
            tokenProvider: { await store.read().accessToken }
        )
    }

    // MARK: - 展示派生

    var gatewayAddress: String { config.baseURL.absoluteString }
    var remoteBaseURLString: String { config.remoteBaseURL?.absoluteString ?? "" }
    var preferRemoteRoute: Bool { config.preferRemoteRoute }
    var mapStandaloneURLString: String { config.mapStandaloneBaseURL?.absoluteString ?? "" }
    var routeModeLabel: String {
        if config.preferRemoteRoute, config.remoteBaseURL != nil {
            return "远程安全隧道（HTTPS）"
        }
        return "局域网直连"
    }

    func saveRemoteRoute(urlString: String, preferRemote: Bool) throws {
        _ = try config.updateRemoteBaseURL(urlString)
        config.setPreferRemoteRoute(preferRemote)
        toast = config.remoteBaseURL == nil ? "已清除远程 HTTPS 地址" : "已保存远程安全地址"
        toastCount += 1
    }

    func readMapStandaloneToken() async -> String? {
        await tokenStore.readMapStandaloneToken()
    }

    func saveMapLinkage(urlString: String, token: String) async throws {
        _ = try config.updateMapStandaloneBaseURL(urlString)
        await tokenStore.saveMapStandaloneToken(token)
        toast = config.mapStandaloneBaseURL == nil ? "地图已切换为跟随主网关 /map" : "已保存陪伴地图独立联动配置"
        toastCount += 1
    }

    /// 一键连接体检：并发探测主网关、陪伴地图与远程 HTTPS 隧道，返回人话诊断与修复建议。
    func runConnectionPreflight() async {
        guard !isRunningPreflight else { return }
        isRunningPreflight = true
        defer { isRunningPreflight = false }
        preflightItems = await RouteAutoSelector.runPreflight(config: config, tokenStore: tokenStore)
    }
    var isPaired: Bool { !(diagnostics.map { !$0.paired } ?? false) }
    /// 当前网关是否已确认为 V2 协议（api_version 2.x 或 execution_path 含 v2）。
    var isV2Gateway: Bool {
        if let api = diagnostics?.apiVersion, api.hasPrefix("2.") { return true }
        if let exec = diagnostics?.executionPath, exec.lowercased().contains("v2") { return true }
        return liveCapabilities.statusProbed && (liveCapabilities.lifeSignalsSupported || liveCapabilities.travelPlanSupported || liveCapabilities.healthSnapshotSupported)
    }

    func resolvedItems(in category: SettingsCategory) -> [SettingsItem] {
        SettingsCatalog.resolvedItems(in: category, capabilities: liveCapabilities, isV2Gateway: isV2Gateway)
    }
    var colorScheme: ColorScheme? {
        switch settings.themeMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "v\(version)（build \(build)）"
    }

    // MARK: - 诊断

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // M36：与首页同一个 serverURL 桶（切服务器自动隔离，不继承旧降级位）。
        let serverKey = config.baseURL.absoluteString
        await capabilities.activate(serverKey)
        // /health 补网关版本位；/status 是主数据源（与 HomeModel 同口径）。
        let health = try? await client.health()
        if let health {
            await capabilities.ingest(health: health, for: serverKey)
        }
        var status: StatusData?
        do {
            let fetched = try await client.status()
            status = fetched
            // 只在成功后喂五键；失败不写能力位，避免把网络故障记成「不支持」。
            await capabilities.ingest(status: fetched, for: serverKey)
            CEPEcosystemStore.shared.ingest(status: fetched, config: config)
            await CEPEcosystemStore.shared.refresh(config: config, tokenStore: tokenStore, force: true)
            lastErrorText = nil
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            let presentation = GatewayErrorText.presentation(for: error, context: .status)
            lastErrorText = presentation.detail.map { "\(presentation.title)：\($0)" } ?? presentation.title
        }
        diagnostics = SettingsDiagnosticsBuilder.build(
            status: status,
            health: health,
            gatewayAddress: gatewayAddress,
            reachable: health != nil,
            lastError: lastErrorText
        )
        let capSnap = await capabilities.snapshot(for: serverKey)
        liveCapabilities = capSnap
        capabilityNotes = ServerCapabilityText.degradationRows(for: capSnap)
        lastRefreshedAt = Date()
    }

    // MARK: - 本地偏好（立即持久化）

    func setTheme(_ mode: ThemeMode) {
        settings.themeMode = mode
        persist()
    }

    func setHaptics(_ enabled: Bool) {
        settings.hapticsEnabled = enabled
        HapticEngine.shared.syncSettings(hapticsEnabled: enabled)
        persist()
        if enabled { haptic() }
    }

    /// 健康数据投递开关（默认开；口径向安卓看齐 = 保留上报）。
    /// 关闭后 `HealthUploadService` 不读/不探测/不入队，并清空已留存与已入队的健康快照。
    func setHealthUploadEnabled(_ enabled: Bool) {
        settings.healthUploadEnabled = enabled
        persist()
        haptic()
        Task { await HealthUploadService.shared.setEnabled(enabled) }
    }

    func setMapDisplay(_ preference: MapDisplayPreference) {
        settings.mapDisplay = preference
        persist()
    }

    // MARK: - A13 本地头像 / 日夜壁纸（M28）
    // 上游：ImageCropSheet.kt:74-106（目标尺寸/文件名）、SettingsScreen.kt:989-1016（三行入口）、
    // SettingsViewModel.kt:914-987（保存/清空与状态文案）、filesDir/custom_media（:110）。

    /// 本地媒体根目录：`Application Support/custom_media`（iOS 对应上游 `filesDir/custom_media`）。
    static var customMediaDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent(LocalMediaStorage.directoryName, isDirectory: true)
    }

    func mediaFileURL(for target: LocalMediaCropTarget) -> URL {
        Self.customMediaDirectory.appendingPathComponent(target.fileName)
    }

    /// 当前持久化的文件名（空字符串 = 未自定义，走默认/同步头像）。
    func storedMediaKey(for target: LocalMediaCropTarget) -> String {
        switch target {
        case .avatar: return settings.customAvatarPath
        case .dayWallpaper: return settings.dayWallpaperPath
        case .nightWallpaper: return settings.nightWallpaperPath
        }
    }

    func isCustomized(_ target: LocalMediaCropTarget) -> Bool { !storedMediaKey(for: target).isEmpty }

    /// 已落盘且可读的本地媒体 URL。
    func mediaURL(for target: LocalMediaCropTarget) -> URL? {
        let key = storedMediaKey(for: target)
        guard !key.isEmpty else { return nil }
        let url = Self.customMediaDirectory.appendingPathComponent(key)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 按上游目标尺寸（头像 512×512、壁纸 1080×1920）居中裁剪并覆盖写入，成功后持久化文件名。
    @discardableResult
    func saveCustomMedia(_ image: UIImage, target: LocalMediaCropTarget) -> Bool {
        guard let data = Self.renderedMediaData(image: image, target: target) else { return false }
        do {
            try FileManager.default.createDirectory(at: Self.customMediaDirectory, withIntermediateDirectories: true)
            try data.write(to: mediaFileURL(for: target), options: .atomic)
        } catch {
            toast = "本地素材保存失败：\(error.localizedDescription)"
            toastCount += 1
            return false
        }
        setMediaKey(LocalMediaStorage.storageKey(for: target), for: target)
        toast = target == .avatar ? LocalMediaCopy.avatarSavedStatus
            : (target == .dayWallpaper ? LocalMediaCopy.daySavedStatus : LocalMediaCopy.nightSavedStatus)
        toastCount += 1
        haptic()
        return true
    }

    /// 清空自定义并删除本机文件（头像 = 恢复同步电脑端头像）。
    func clearCustomMedia(_ target: LocalMediaCropTarget) {
        if let url = mediaURL(for: target) { try? FileManager.default.removeItem(at: url) }
        setMediaKey("", for: target)
        toast = target == .avatar ? LocalMediaCopy.restoreAvatarStatus
            : (target == .dayWallpaper ? LocalMediaCopy.dayClearedStatus : LocalMediaCopy.nightClearedStatus)
        toastCount += 1
        haptic()
    }

    private func setMediaKey(_ key: String, for target: LocalMediaCropTarget) {
        switch target {
        case .avatar: settings.customAvatarPath = key
        case .dayWallpaper: settings.dayWallpaperPath = key
        case .nightWallpaper: settings.nightWallpaperPath = key
        }
        persist()
    }

    /// 居中 aspect-fill 渲染到目标像素尺寸并编码（头像 PNG、壁纸 JPEG，对齐上游文件名后缀）。
    private static func renderedMediaData(image: UIImage, target: LocalMediaCropTarget) -> Data? {
        let width = CGFloat(target.outputWidth)
        let height = CGFloat(target.outputHeight)
        guard width > 0, height > 0, image.size.width > 0, image.size.height > 0 else { return nil }
        let isJPEG = target.fileName.hasSuffix(".jpg")
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = isJPEG
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let rendered = renderer.image { _ in
            let scale = max(width / image.size.width, height / image.size.height)
            let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let origin = CGPoint(x: (width - drawSize.width) / 2, y: (height - drawSize.height) / 2)
            image.draw(in: CGRect(origin: origin, size: drawSize))
        }
        return isJPEG ? rendered.jpegData(compressionQuality: 0.9) : rendered.pngData()
    }

    /// A14：本地自选头像 → 主题种子色（无本地头像或无像素返回 nil）。
    func localAvatarSeedHex() -> UInt32? {
        guard let url = mediaURL(for: .avatar) else { return nil }
        return AvatarSeedImageLoader.seedHex(from: url)
    }

    private func persist() {
        settingsStore.save(settings)
    }

    // MARK: - 分类缓存管理与清理

    enum CacheCategory: String, CaseIterable, Identifiable {
        case networkAndImages
        case tempAndMedia
        case webKitData
        case withYouHistory
        case appearanceDefaults

        var id: String { rawValue }

        var title: String {
            switch self {
            case .networkAndImages: return "网络与图片缓存"
            case .tempAndMedia: return "临时文件与音频缓存"
            case .webKitData: return "网页与地图浏览缓存"
            case .withYouHistory: return "「与你」本地聊天记录"
            case .appearanceDefaults: return "恢复默认外观偏好"
            }
        }

        var subtitle: String {
            switch self {
            case .networkAndImages: return "URLCache、伴侣头像与形象图缓存"
            case .tempAndMedia: return "语音、相册压缩与临时下载文件"
            case .webKitData: return "地图与网页游戏的本地缓存（保留登录）"
            case .withYouHistory: return "仅清除手机本地历史气泡，不影响服务端记忆"
            case .appearanceDefaults: return "还原默认主题、壁纸与动效偏好"
            }
        }

        var systemImage: String {
            switch self {
            case .networkAndImages: return "photo.stack"
            case .tempAndMedia: return "waveform.badge.minus"
            case .webKitData: return "globe"
            case .withYouHistory: return "bubble.left.and.bubble.right"
            case .appearanceDefaults: return "paintbrush"
            }
        }
    }

    private(set) var cacheSizes: [CacheCategory: Int64] = [:]
    private(set) var isScanningCache = false

    var totalCacheBytes: Int64 {
        cacheSizes.values.reduce(0, +)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func refreshCacheSizes() async {
        isScanningCache = true
        defer { isScanningCache = false }
        let cachesURL = cachesDirectory
        let tempURL = tempDirectory
        let urlCacheBytes = Int64(URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage)
        let (dirCacheBytes, dirTempBytes, webBytes, historyBytes) = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let cBytes = Self.directorySize(at: cachesURL, fm: fm)
            let tBytes = Self.directorySize(at: tempURL, fm: fm)
            let libCaches = fm.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("WebKit")
            let wBytes = libCaches.map { Self.directorySize(at: $0, fm: fm) } ?? 0
            var hBytes: Int64 = 0
            for (k, v) in UserDefaults.standard.dictionaryRepresentation() where k.hasPrefix("companion.withyou.history.") {
                if let data = v as? Data { hBytes += Int64(data.count) }
            }
            return (cBytes, tBytes, wBytes, hBytes)
        }.value
        cacheSizes = [
            .networkAndImages: max(dirCacheBytes, urlCacheBytes),
            .tempAndMedia: dirTempBytes,
            .webKitData: webBytes,
            .withYouHistory: historyBytes,
            .appearanceDefaults: 0,
        ]
    }

    private nonisolated static func directorySize(at url: URL, fm: FileManager) -> Int64 {
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    func clearCacheCategory(_ category: CacheCategory) async {
        switch category {
        case .networkAndImages:
            URLCache.shared.removeAllCachedResponses()
            _ = SettingsCacheCleaner.clearContents(of: cachesDirectory)
            toast = "已清理网络与图片缓存"
        case .tempAndMedia:
            _ = SettingsCacheCleaner.clearContents(of: tempDirectory)
            toast = "已清理临时文件与音频缓存"
        case .webKitData:
            let libWeb = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("WebKit")
            if let libWeb {
                _ = SettingsCacheCleaner.clearContents(of: libWeb)
            }
            toast = "已清理网页与地图浏览缓存"
        case .withYouHistory:
            for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("companion.withyou.history.") {
                UserDefaults.standard.removeObject(forKey: k)
            }
            toast = "已清理「与你」本地聊天记录"
        case .appearanceDefaults:
            settings = settingsStore.resetAppearance()
            toast = "已恢复默认外观偏好"
        }
        toastCount += 1
        haptic()
        await refreshCacheSizes()
    }

    func clearAllCaches(includeHistory: Bool = false) async {
        URLCache.shared.removeAllCachedResponses()
        _ = SettingsCacheCleaner.clearContents(of: cachesDirectory)
        _ = SettingsCacheCleaner.clearContents(of: tempDirectory)
        if let libWeb = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("WebKit") {
            _ = SettingsCacheCleaner.clearContents(of: libWeb)
        }
        if includeHistory {
            for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("companion.withyou.history.") {
                UserDefaults.standard.removeObject(forKey: k)
            }
        }
        toast = "已一键清理全部缓存（配对与加密令牌完好保留）"
        toastCount += 1
        haptic()
        await refreshCacheSizes()
    }

    /// 兼容旧入口：清理临时缓存并恢复默认外观，不动配对。
    @discardableResult
    func clearCacheAndResetAppearance() -> Int {
        URLCache.shared.removeAllCachedResponses()
        let removed = SettingsCacheCleaner.clearContents(of: cachesDirectory)
            + SettingsCacheCleaner.clearContents(of: tempDirectory)
        settings = settingsStore.resetAppearance()
        toast = "已清理 \(removed) 项缓存并恢复默认外观"
        toastCount += 1
        haptic()
        return removed
    }

    // MARK: - 退出配对

    /// 先调用 /session/close（失败也继续），再清 Keychain；最后回调 RootView 回配对页。
    func signOut(onSignedOut: @escaping @MainActor () -> Void) async {
        guard !isSigningOut else { return }
        isSigningOut = true
        do {
            _ = try await client.sessionClose()
        } catch {
            // 对齐 Android Error 分支：退出完成，本地凭证已清理。
            toast = "退出完成，本地凭证已清理"
            toastCount += 1
        }
        await tokenStore.clear()
        // ADR-0005：退出配对后清空小组件共享快照，避免桌面残留旧状态。
        WidgetSharedStore.clear()
        isSigningOut = false
        onSignedOut()
    }

    // MARK: - M15b 设置内搜索与深链（纯逻辑在 CompanionKit/Settings/SettingsModels.swift）

    /// 搜索框内容；改动即筛（Android SettingsSearchOverlay.kt:235-244 同口径，无 debounce）。
    private(set) var searchQuery = ""
    /// 当前结果：打分与排序逐条对齐 CompanionSearchEngine.kt:160-368 / :143-148。
    private(set) var searchResults: [SettingsSearchHit] = []
    /// M22：结果桶筛选（默认全部）；切桶只重跑上一次查询，不清空输入框（对齐 Android SearchResultBucket 四桶）。
    private(set) var searchBucket: SettingsSearchResultBucket = .all
    /// M22：各桶条目数（全部 122 / 设置 89 = 75 设置页 + 14 跨页 / 功能与游戏 33 / 我的记录 0），供筛选条显示。
    private(set) var searchBucketCounts = SettingsSearchBuckets.counts()
    /// M22：结果按区段分组（设置 / 跨页页面入口 / 全局动作 / 小游戏入口），组内保持 Kit 的打分顺序。
    private(set) var searchResultGroups: [SettingsSearchResultGroup] = []

    /// M22：一组搜索结果，只做分组展示，不改 Kit 排序。
    struct SettingsSearchResultGroup: Identifiable, Equatable {
        let id: String
        let title: String
        let hits: [SettingsSearchHit]
    }
    /// 可展示的搜索/深链提示（解析失败也落这里，绝不抛异常、不闪退）。
    private(set) var searchErrorText: String?
    /// 待定位的行：SettingsView 展开分区卡 → 滚动 → 1.2s 高亮后清除。
    private(set) var pendingFocus: SettingsFocusTarget?

    /// 一条设置行的定位目标（对齐 Android SettingsFocusCoordinator 的 anchor + parentMasterAnchor）。
    struct SettingsFocusTarget: Equatable {
        let category: SettingsCategory
        let itemID: String?
        let title: String
        /// 每次点击生成新 token：同一行连点两次也能重新触发定位。
        let token: UUID
    }

    /// M22：检索走 SettingsSearchBuckets.search，条目 = 设置 75 条 + 跨页/全局/小游戏 47 条，
    /// 与 M15b 共用同一套五层打分与阈值（CompanionSearchEngine.kt:160-368/:208/:294/:317）。
    func updateSearchQuery(_ query: String) {
        searchQuery = query
        searchErrorText = nil
        let eco = CEPEcosystemStore.shared.availability
        searchResults = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? []
            : SettingsSearchBuckets.search(query, bucket: searchBucket).filter { eco.allowsSettingsSearchHit($0) }
        rebuildSearchGroups()
    }

    /// M22：切桶只重跑上一次查询（空查询不重跑）；不重置输入框、不丢结果上下文。
    func selectSearchBucket(_ bucket: SettingsSearchResultBucket) {
        guard bucket != searchBucket else { return }
        searchBucket = bucket
        updateSearchQuery(searchQuery)
    }

    func clearSearch() {
        searchQuery = ""
        searchBucket = .all
        searchResults = []
        searchResultGroups = []
        searchErrorText = nil
    }

    /// 分组顺序与 SettingsSearchBuckets 的区段顺序一致；组内保持 Kit 的 score 降序。
    private func rebuildSearchGroups() {
        let specs: [(id: String, title: String, section: SettingsSearchEntrySection?)] = [
            ("settings", "设置", nil),
            (SettingsSearchEntrySection.crossPage.rawValue, SettingsSearchEntrySection.crossPage.label, .crossPage),
            (SettingsSearchEntrySection.globalAction.rawValue, SettingsSearchEntrySection.globalAction.label, .globalAction),
            (SettingsSearchEntrySection.miniGame.rawValue, SettingsSearchEntrySection.miniGame.label, .miniGame),
        ]
        searchResultGroups = specs.compactMap { spec in
            let hits = searchResults.filter { $0.entry.section == spec.section }
            guard !hits.isEmpty else { return nil }
            return SettingsSearchResultGroup(id: spec.id, title: spec.title, hits: hits)
        }
    }

    /// 点击结果：可点项转成定位目标或直接返回目标动作（由 View 执行）；未移植项只给原因，不伪造入口。
    @discardableResult
    func activate(_ hit: SettingsSearchHit) -> SettingsSearchDestination {
        guard hit.entry.isTappable else {
            searchErrorText = hit.entry.subtitle
            return hit.entry.destination
        }
        if case .item(let category, let itemID) = hit.entry.destination {
            pendingFocus = SettingsFocusTarget(
                category: category,
                itemID: itemID,
                title: hit.entry.title,
                token: UUID()
            )
        }
        clearSearch()
        return hit.entry.destination
    }

    func consumePendingFocus() {
        pendingFocus = nil
    }

    /// 深链：Android 只注册了整页级 companion://settings（AppDestination.kt:60-72；
    /// AndroidManifest.xml:85-90 只有 companion://pair），条目级跳转不走 URL。
    @discardableResult
    func handleDeepLink(_ url: URL) -> SettingsDeepLinkOutcome {
        let outcome = SettingsDeepLink.parse(url)
        switch outcome {
        case .openSettings:
            searchErrorText = nil
            toast = "深链 companion://settings：已在设置页"
            toastCount += 1
        case .passThrough:
            break   // pair / moment / map / call 等由所属模块处理，不算错误。
        case .failure(let message):
            searchErrorText = message
            toast = message
            toastCount += 1
        }
        return outcome
    }

    /// 触觉统一入口（M26 A17）：设置页选择反馈走 HapticEngine 的 TAB_TICK；
    /// 档位由 AppSettings.hapticsEnabled 同步（开 → STANDARD / 关 → OFF）。
    func haptic() {
        let engine = HapticEngine.shared
        engine.syncSettings(hapticsEnabled: settings.hapticsEnabled)
        guard settings.hapticsEnabled else { return }
        engine.perform(.tabTick)
    }
}

/// A14 头像像素解码胶水：CoreGraphics/ImageIO 只在 App 层（R4），
/// 采样/分桶/兜底全在 CompanionKit `AvatarSeedSampler`（AvatarDynamicThemeEngine.kt:181-288 的复刻）。
enum AvatarSeedImageLoader {
    static func seedHex(from url: URL) -> UInt32? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: AvatarSeedSampler.maxDecodeDimensionPX,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let pixels = argbPixels(from: thumbnail)
        guard !pixels.isEmpty else { return nil }
        return AvatarSeedSampler.extractSeed(argbPixels: pixels).seedHex
    }

    /// CGImage → 0xAARRGGBB 像素数组（premultipliedFirst + 32 位小端 = 内存 BGRA）。
    static func argbPixels(from image: CGImage) -> [UInt32] {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return [] }
        var buffer = [UInt32](repeating: 0, count: width * height)
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let drawn: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: bitmapInfo
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? buffer : []
    }
}



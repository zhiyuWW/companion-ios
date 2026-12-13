import SwiftUI
import CoreLocation
import CompanionKit

/// M17 位置共享控制器（App 层，CoreLocation 只出现在这一层，R4）。
///
/// 设计对应 Android `LocationShareService`（前台服务）：
/// - Android 用前台服务 + 常驻通知维持采样；iOS 用 App 级单例 + CoreLocation 持续更新，
///   后台是否继续由 Info.plist `UIBackgroundModes: location` 与系统蓝色定位指示条决定
///   （无等价「常驻通知」，不伪造）。
/// - 采样/上传决策全部走 CompanionKit 的纯逻辑（LocationSharePolicy.swift），本类只做适配。
///
/// 上游证据（file:line 见包内 LocationSharePolicy.swift 头注释）：
/// - 关闭开关/隐身 → stopTracking（LocationShareService.kt:220-225）
/// - 无权限 → stopSelf（:113-116）
/// - 重复帧过滤（:442-483）、上传闸门（MotionGeofenceEngine.kt:487-493）、三档采样（AdaptiveLocationEngine.kt:353-370）
/// - 上传端点 POST /location（vendor mobile_gateway.py:2160-2221）
@MainActor
@Observable
final class LocationShareController: NSObject, CLLocationManagerDelegate {

    /// App 级单例：等价 Android 前台服务的生命周期（不随设置页进出销毁）。
    static let shared = LocationShareController()

    private let manager = CLLocationManager()
    private let tokenStore: KeychainTokenStore
    private let config: GatewayConfig
    private let client: GatewayClient

    private let uploadGate = LocationUploadGate()
    private let powerModePolicy = LocationPowerModePolicy()
    private let lifecyclePolicy: LocationShareLifecyclePolicy
    private let energyStrategyPolicy = LocationEnergyStrategyPolicy()

    // MARK: - 对外状态

    private(set) var authorization: CompanionLocationAuthorization = .notDetermined
    private(set) var mode: LocationShareMode = .off
    private(set) var powerMode: LocationSharePowerMode = .balancedMotion
    private(set) var lastFix: CompanionLocationFix?
    private(set) var lastUploadAt: Date?
    private(set) var uploadCount = 0
    private(set) var lastStatusText: String?
    private(set) var lastErrorText: String?
    private(set) var stopReason: LocationShareStopReason?
    /// 当前底层硬件采集策略（供设置页展示低能耗运行状态）。
    private(set) var hardwareStrategy: LocationHardwareStrategy = .off

    /// 「清空云端位置（隐藏行踪）」的一次性结果（只影响展示与配色；云端结论文案由 Kit 给出）。
    struct LocationRevokeResult: Equatable {
        enum Kind: Equatable {
            /// 服务端回执 revoked=true：只有这一支允许说「已清空」。
            case cleared
            /// 已发出请求但云端未确认清空（revoked=false / 缺字段）。
            case notCleared
            /// 请求失败（网络 / 鉴权 / 业务拒绝）：云端状态未知。
            case failed
        }

        let kind: Kind
        let message: String
    }

    private(set) var isRevokingCloudLocation = false
    private(set) var lastRevokeResult: LocationRevokeResult?

    /// 用户是否想共享（持久化，对齐 Android PrivacySettingsStore.locationSharingEnabled）。
    private(set) var wantsSharing: Bool

    /// 是否声明了后台定位能力：Info.plist 的 `UIBackgroundModes` 含 `location`。
    /// 未声明时绝不给 `allowsBackgroundLocationUpdates` 设 true（系统会抛异常），按 D7 降级为前台共享。
    let backgroundAvailable: Bool

    private static let backgroundModeKey = "UIBackgroundModes"
    private static let sharingEnabledDefaultsKey = "companion.locationSharingEnabled"

    // MARK: - 内部判定状态

    private var lastEvaluatedFix: CompanionLocationFix?
    private var lastPowerModeAtUpload = LocationSharePowerMode.balancedMotion
    private var pendingUpload = false
    /// 只升级一次「始终」授权，避免在被拒后反复弹窗。
    private var didRequestAlwaysUpgrade = false
    private var lastMovementAt = Date()
    private var lastSingleFixRequestAt: Date?
    private var isMonitoringSignificant = false
    private var isMonitoringVisits = false
    private var activeFenceRegionID = "companion.dynamic.anchor.v1"
    private var isForcingImmediateUpload = false
    /// 后台静默位置心跳（不启 GPS，仅沿用最后一次坐标发 POST /location/heartbeat 保持服务端在线不失联）。
    private var lastHeartbeatAt: Date?

    override private init() {
        let defaults = UserDefaults.standard
        let store = KeychainTokenStore()
        let cfg = GatewayConfig()
        self.tokenStore = store
        self.config = cfg
        self.client = GatewayClient(
            baseURL: cfg.baseURL,
            tokenProvider: { await store.read().accessToken }
        )
        let modes = Bundle.main.object(forInfoDictionaryKey: Self.backgroundModeKey) as? [String] ?? []
        let hasBackgroundLocation = modes.contains("location")
        self.backgroundAvailable = hasBackgroundLocation
        self.lifecyclePolicy = LocationShareLifecyclePolicy(backgroundAvailable: hasBackgroundLocation)
        self.wantsSharing = defaults.bool(forKey: Self.sharingEnabledDefaultsKey)
        super.init()
        manager.delegate = self
        // 允许系统在静止时自动暂停 GPS 硬件，配合 Significant Location + Visits 实现低能耗高有效定位。
        manager.pausesLocationUpdatesAutomatically = true
        manager.activityType = .other
        authorization = CompanionLocationAuthorization(
            clAuthorizationStatusRawValue: manager.authorizationStatus.rawValue
        )
        apply(profile: .balancedMotion)
    }

    // MARK: - 对外入口

    /// 用户拨动开关。返回后 `mode` 为最终状态（off = 已停止）。
    func setSharing(_ enabled: Bool) {
        lastRevokeResult = nil
        UserDefaults.standard.set(enabled, forKey: Self.sharingEnabledDefaultsKey)
        wantsSharing = enabled
        guard enabled else {
            applyTransition(lifecyclePolicy.next(mode: mode, event: .userToggled(false)))
            return
        }
        stopReason = nil
        lastErrorText = nil
        switch authorization {
        case .notDetermined:
            // 上游先要权限再启动（LocationShareService.kt:113 无权限不启动）。
            manager.requestWhenInUseAuthorization()
            lastStatusText = "正在请求定位权限…（先「使用 App 期间」，开启共享后再升级「始终」才能在后台继续共享）"
        case .authorizedWhenInUse, .authorizedAlways:
            startForeground()
        case .denied, .restricted:
            applyTransition(.stop(.authorizationRevoked))
            lastStatusText = LocationShareStopReason.authorizationRevoked.message
        case .unknown:
            applyTransition(.stop(.authorizationRevoked))
        }
    }

    /// 场景阶段变化：退后台按策略停止或转「有限后台」；回前台自动恢复。
    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            let transition = lifecyclePolicy.next(mode: mode, event: .enterBackground)
            applyTransition(transition)
        case .active:
            if wantsSharing, mode == .backgroundLimited {
                applyTransition(lifecyclePolicy.next(mode: mode, event: .enterForeground))
            } else if wantsSharing, mode == .off, stopReason == .enteredBackground {
                startForeground()
            }
        default:
            break
        }
    }

    /// 会话结束（退出配对 / 登出）。上游 :304-326 停止并清理全部监听。
    /// 接线点：RootView.unpair()（退出配对即会话结束）。
    func stop(reason: LocationShareStopReason) {
        if reason != .enteredBackground {
            UserDefaults.standard.set(false, forKey: Self.sharingEnabledDefaultsKey)
            wantsSharing = false
        }
        applyTransition(.stop(reason))
    }

    /// 进入设置页时刷新权限与持久化开关。
    func refresh() {
        authorization = CompanionLocationAuthorization(
            clAuthorizationStatusRawValue: manager.authorizationStatus.rawValue
        )
        if wantsSharing, authorization.isAuthorized, mode == .off, stopReason == nil {
            startForeground()
        }
    }

    /// 「清空云端位置（隐藏行踪）」：二次确认后由 LocationSettingsView 调起。
    ///
    /// 顺序：先 POST /location/revoke，无论成功失败都走既有停止路径
    /// （stop(reason: .userTurnedOff)，与关闭共享开关同一条：清持久化开关位 + 停 CoreLocation 更新），
    /// 不留第二个互不知情的开关。文案边界：本机停止 != 云端已清空；只有回执 revoked == true
    /// 才说「已清空」（判定在 Kit 的 LocationRevokePolicy；ADR-0004 §4 第 6 条不得谎报）。
    /// 失败一律 fail-soft：不崩、不谎报成功，结果卡给中文原因并注明「云端状态未知」。
    func revokeCloudLocation() async {
        guard !isRevokingCloudLocation else { return }
        isRevokingCloudLocation = true
        lastRevokeResult = nil
        defer { isRevokingCloudLocation = false }

        guard (try? await tokenStore.read().accessToken)?.isEmpty == false else {
            stop(reason: .userTurnedOff)
            lastRevokeResult = LocationRevokeResult(
                kind: .failed,
                message: "尚未配对，未能请求清空云端位置；本机已停止上报。"
            )
            return
        }

        let kind: LocationRevokeResult.Kind
        let cloudPart: String
        do {
            let outcome = LocationRevokePolicy.outcome(for: try await client.locationRevoke())
            kind = outcome.cloudCleared ? .cleared : .notCleared
            cloudPart = outcome.cloudMessage
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            // 404/405 等仍给中文原因（文案复用 M14b 统一映射），不当成功、不弹红。
            let presentation = GatewayErrorText.presentation(for: error, context: .status)
            kind = .failed
            cloudPart = presentation.detail.map { presentation.title + "：" + $0 } ?? presentation.title
        }

        // 与既有 stop 路径合一：位置共享开关关闭 + CoreLocation 停止 + 停止原因落「用户关闭」。
        stop(reason: .userTurnedOff)

        switch kind {
        case .cleared:
            lastRevokeResult = LocationRevokeResult(kind: .cleared, message: cloudPart + "；本机已停止上报。")
        case .notCleared:
            lastRevokeResult = LocationRevokeResult(kind: .notCleared, message: cloudPart + "；本机已停止上报。")
        case .failed:
            lastRevokeResult = LocationRevokeResult(
                kind: .failed,
                message: "清空云端位置请求失败：" + cloudPart + "。本机已停止上报，云端状态未知。"
            )
        }
    }

    // MARK: - 启停

    /// 供地图页右上角按钮等主动触发：立即采一次定位并强制上报到服务端（返回可读反馈），
    /// 若定位权限未开则给出友好提示，且绝不常驻高频 GPS。
    @discardableResult
    func requestImmediateLocationSync() async -> String {
        guard authorization.isAuthorized else {
            if authorization == .notDetermined {
                manager.requestWhenInUseAuthorization()
                return "请先允许定位权限"
            }
            return "请在系统设置中开启定位权限"
        }
        isForcingImmediateUpload = true
        lastSingleFixRequestAt = Date()
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.requestLocation()
        // 若已有较新缓存位置且 1.5s 内未收到回调，先立刻上报缓存位置保证及时性。
        if let fix = lastFix, Date().timeIntervalSince(fix.timestamp) < 120,
           let report = CompanionLocationReportBuilder.report(for: fix, now: Date()), !pendingUpload {
            pendingUpload = true
            await upload(report)
            return lastErrorText ?? "已同步当前位置"
        }
        return "正在获取最新位置并同步…"
    }

    /// 后台刷新任务被系统唤醒时调用：
    /// 1) 若位置超 15 分钟未更新，用百米级单次定位低功耗补采；
    /// 2) 否则若已静止在原地，直接发零 GPS 消耗的轻量位置心跳，确保服务端始终知道你在且不失联。
    func requestBoundedBackgroundFixIfStale() {
        guard wantsSharing, authorization.isAuthorized else { return }
        let now = Date()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if energyStrategyPolicy.shouldRequestBoundedSingleFix(
            lastUploadAt: lastUploadAt,
            lastSingleFixAt: lastSingleFixRequestAt,
            now: now,
            triggeredByDeparture: false,
            isLowPowerMode: lowPower
        ) {
            lastSingleFixRequestAt = now
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.requestLocation()
            return
        }
        // 仍在原地无需开 GPS：发一次轻量心跳保持服务端位置新鲜度（0 GPS 耗电）。
        if let lastFix,
           lastHeartbeatAt.map({ now.timeIntervalSince($0) >= 600 }) ?? true {
            lastHeartbeatAt = now
            let heartbeat = LocationHeartbeatReport(
                latitude: lastFix.latitude,
                longitude: lastFix.longitude,
                capturedAt: now.timeIntervalSince1970,
                accuracyM: lastFix.horizontalAccuracy
            )
            Task { [weak self] in
                _ = try? await self?.client.locationHeartbeat(heartbeat)
            }
        }
    }

    /// 围绕当前落脚点设置一个 200 米系统级硬件地理围栏（CLCircularRegion）：
    /// 静止时 0 耗电；一旦走出 200 米范围，iOS 硬件基带立刻唤醒 App 补采并上报，彻底消除「太懒惰」的延迟感。
    private func updateDynamicAnchorGeofence(around fix: CompanionLocationFix) {
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self),
              authorization == .authorizedAlways else { return }
        for region in manager.monitoredRegions where region.identifier == activeFenceRegionID {
            manager.stopMonitoring(for: region)
        }
        let center = CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude)
        let region = CLCircularRegion(center: center, radius: 200, identifier: activeFenceRegionID)
        region.notifyOnExit = true
        region.notifyOnEntry = false
        manager.startMonitoring(for: region)
    }

    private func startForeground() {
        guard authorization.isAuthorized else {
            applyTransition(.stop(.authorizationRevoked))
            return
        }
        stopReason = nil
        mode = .foreground
        lastMovementAt = Date()
        reconfigureHardwareForCurrentState()
        lastStatusText = powerMode.statusText
    }

    private func enterBackgroundLowPower() {
        guard authorization.isAuthorized, backgroundAvailable else {
            stopTracking(reason: .enteredBackground)
            return
        }
        mode = .backgroundLimited
        reconfigureHardwareForCurrentState()
        lastStatusText = "后台低能耗守护中（仅在显著位移或离开地点时更新，不常开高精度 GPS）"
    }

    private func stopTracking(reason: LocationShareStopReason?) {
        manager.stopUpdatingLocation()
        if isMonitoringSignificant {
            manager.stopMonitoringSignificantLocationChanges()
            isMonitoringSignificant = false
        }
        if isMonitoringVisits {
            manager.stopMonitoringVisits()
            isMonitoringVisits = false
        }
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        hardwareStrategy = .off
        lastEvaluatedFix = nil
        if let reason {
            stopReason = reason
            lastStatusText = reason.message
        }
        mode = .off
    }

    private func applyTransition(_ transition: LocationShareTransition) {
        switch transition {
        case .keep(let next):
            guard next != mode else { return }
            switch next {
            case .foreground:
                startForeground()
            case .backgroundLimited:
                enterBackgroundLowPower()
            case .off:
                stopTracking(reason: nil)
            }
        case .stop(let reason):
            stopTracking(reason: reason)
        }
    }

    /// 核心能耗控制：严格按 `LocationEnergyStrategyPolicy` 配置 CoreLocation，
    /// 后台绝不常开 `startUpdatingLocation()`，仅依赖基站/Wi-Fi 显著位置变化 + Visit 事件。
    private func reconfigureHardwareForCurrentState() {
        let now = Date()
        let hour = Calendar.current.component(.hour, from: now)
        let stationaryDuration = max(0, now.timeIntervalSince(lastMovementAt))
        let strategy = energyStrategyPolicy.hardwareStrategy(
            mode: mode,
            powerMode: powerMode,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            isNighttime: LocationEnergyStrategyPolicy.isNightHour(hour),
            stationaryDurationSeconds: stationaryDuration
        )
        hardwareStrategy = strategy

        switch strategy {
        case .off:
            manager.stopUpdatingLocation()
            if isMonitoringSignificant { manager.stopMonitoringSignificantLocationChanges(); isMonitoringSignificant = false }
            if isMonitoringVisits { manager.stopMonitoringVisits(); isMonitoringVisits = false }
            manager.allowsBackgroundLocationUpdates = false
            manager.showsBackgroundLocationIndicator = false

        case .backgroundSignificantAndVisits:
            // 关键省电 + 及时唤醒三合一：停持续 GPS，组合「200m 动态离境围栏 + 显著位置变化 + Visit」。
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = backgroundAvailable
            manager.showsBackgroundLocationIndicator = false
            manager.pausesLocationUpdatesAutomatically = true
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = 150
            if CLLocationManager.significantLocationChangeMonitoringAvailable(), !isMonitoringSignificant {
                manager.startMonitoringSignificantLocationChanges()
                isMonitoringSignificant = true
            }
            if !isMonitoringVisits {
                manager.startMonitoringVisits()
                isMonitoringVisits = true
            }
            if let fix = lastFix {
                updateDynamicAnchorGeofence(around: fix)
            }

        case .foregroundHighAccuracy:
            stopBackgroundPassiveMonitors()
            manager.allowsBackgroundLocationUpdates = false
            manager.showsBackgroundLocationIndicator = false
            manager.pausesLocationUpdatesAutomatically = true
            manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            manager.distanceFilter = 15
            manager.startUpdatingLocation()

        case .foregroundBalanced:
            stopBackgroundPassiveMonitors()
            manager.allowsBackgroundLocationUpdates = false
            manager.showsBackgroundLocationIndicator = false
            manager.pausesLocationUpdatesAutomatically = true
            manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            manager.distanceFilter = 35
            manager.startUpdatingLocation()

        case .foregroundStationaryLowPower:
            stopBackgroundPassiveMonitors()
            manager.allowsBackgroundLocationUpdates = false
            manager.showsBackgroundLocationIndicator = false
            manager.pausesLocationUpdatesAutomatically = true
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = 150
            manager.startUpdatingLocation()
        }
    }

    private func stopBackgroundPassiveMonitors() {
        if isMonitoringSignificant {
            manager.stopMonitoringSignificantLocationChanges()
            isMonitoringSignificant = false
        }
        if isMonitoringVisits {
            manager.stopMonitoringVisits()
            isMonitoringVisits = false
        }
        for region in manager.monitoredRegions where region.identifier == activeFenceRegionID {
            manager.stopMonitoring(for: region)
        }
    }

    // MARK: - CoreLocation 回调（协议方法是非隔离的，先抽成 Sendable 值再回主线程）

    /// 一次 CoreLocation 更新的纯值快照（CLLocation 本身不是 Sendable）。
    /// CLLocation.coordinate 由系统 GNSS 直出，恒为 WGS84（CoreLocation 不套 GCJ02/BD09 偏移），
    /// 所以本类采集/上传的样本本来就是 canonical WGS84，禁止在这里再套国内偏移换算。
    private struct LocationSample: Sendable {
        let latitude: Double
        let longitude: Double
        let horizontalAccuracy: Double
        let timestamp: Date
        let speed: Double
        let speedAccuracy: Double

        init(_ location: CLLocation) {
            self.latitude = location.coordinate.latitude
            self.longitude = location.coordinate.longitude
            self.horizontalAccuracy = location.horizontalAccuracy
            self.timestamp = location.timestamp
            self.speed = location.speed
            self.speedAccuracy = location.speedAccuracy
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let raw = manager.authorizationStatus.rawValue
        Task { @MainActor [weak self] in
            self?.applyAuthorizationChange(rawValue: raw)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let samples = locations.map(LocationSample.init)
        Task { @MainActor [weak self] in
            self?.handle(samples)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        let denied = (error as? CLError)?.code == .denied
        Task { @MainActor [weak self] in
            guard let self else { return }
            if denied {
                self.stopTracking(reason: .authorizationRevoked)
            } else {
                self.lastErrorText = "定位失败：\(message)"
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        let id = region.identifier
        Task { @MainActor [weak self] in
            guard let self, id == self.activeFenceRegionID, self.wantsSharing, self.mode.isSharing else { return }
            self.lastSingleFixRequestAt = Date()
            self.manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            self.manager.requestLocation()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        let lat = visit.coordinate.latitude
        let lon = visit.coordinate.longitude
        let acc = visit.horizontalAccuracy
        let departed = visit.departureDate != Date.distantFuture
        let timestamp = departed ? visit.departureDate : visit.arrivalDate
        Task { @MainActor [weak self] in
            self?.handleVisit(latitude: lat, longitude: lon, accuracy: acc, timestamp: timestamp, isDeparture: departed)
        }
    }

    private func handleVisit(latitude: Double, longitude: Double, accuracy: Double, timestamp: Date, isDeparture: Bool) {
        guard wantsSharing, mode.isSharing else { return }
        let now = Date()
        let fix = CompanionLocationFix(
            latitude: latitude,
            longitude: longitude,
            horizontalAccuracy: max(10, accuracy),
            timestamp: timestamp <= now ? timestamp : now
        )
        if let report = CompanionLocationReportBuilder.report(for: fix, now: now), !pendingUpload {
            lastFix = fix
            pendingUpload = true
            Task { [weak self] in await self?.upload(report) }
        }
        if isDeparture,
           energyStrategyPolicy.shouldRequestBoundedSingleFix(
               lastUploadAt: lastUploadAt,
               lastSingleFixAt: lastSingleFixRequestAt,
               now: now,
               triggeredByDeparture: true,
               isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
           ) {
            lastSingleFixRequestAt = now
            manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            manager.requestLocation()
        }
    }

    private func applyAuthorizationChange(rawValue: Int32) {
        authorization = CompanionLocationAuthorization(clAuthorizationStatusRawValue: rawValue)
        // 「使用 App 期间」已授权、确实要共享、且 Info.plist 声明了 location 后台模式时，
        // 才升级到「始终」——不在没有后台能力时越过能力边界请求。
        if authorization == .authorizedWhenInUse, backgroundAvailable, wantsSharing, !didRequestAlwaysUpgrade {
            didRequestAlwaysUpgrade = true
            manager.requestAlwaysAuthorization()
        }
        let transition = lifecyclePolicy.next(mode: mode, event: .authorizationChanged(authorization))
        if case .stop(let reason) = transition, !authorization.isAuthorized, authorization != .notDetermined {
            stopTracking(reason: reason)
        } else if authorization.isAuthorized, wantsSharing {
            startForeground()
        }
    }

    private func handle(_ samples: [LocationSample]) {
        for sample in samples {
            handle(sample)
        }
    }

    // MARK: - 单帧处理（纯决策 + 只在需要时发起网络）

    private func handle(_ sample: LocationSample) {
        let fix = CompanionLocationFix(
            latitude: sample.latitude,
            longitude: sample.longitude,
            horizontalAccuracy: sample.horizontalAccuracy,
            timestamp: sample.timestamp
        )
        let now = Date()

        // 1) 本地采集质量门（AdaptiveLocationEngine.kt:862-863 / :999 / :1004）。
        guard CompanionLocationFixValidator.isAcceptable(fix, gate: .acquisition, now: now) else { return }

        // 2) 重复帧过滤（LocationShareService.kt:442-483）。
        guard !CompanionLocationRedundancy.isRedundant(previous: lastEvaluatedFix, incoming: fix, now: now) else {
            return
        }
        let previous = lastEvaluatedFix
        if let prev = previous {
            let moved = CompanionLocationGeometry.distanceMeters(
                latitude1: prev.latitude, longitude1: prev.longitude,
                latitude2: fix.latitude, longitude2: fix.longitude
            )
            if moved >= 20 { lastMovementAt = now }
        }
        lastEvaluatedFix = fix
        lastFix = fix
        PersistenceTrioSupport.appendLocationTrail(fix: fix)

        // 3) 功率模式决策（MotionGeofenceEngine.kt:459-493）；iOS 只有 speed 可用，
        //    活动识别/室内弱信号/显著位移暂无数据源，按默认值（unknown/非静止）传入。
        let inputs = LocationShareMotionInputs(motionState: motionState(for: sample))
        let outcome = powerModePolicy.decide(current: powerMode, inputs: inputs)
        let modeChanged = outcome.mode != powerMode
        if modeChanged {
            powerMode = outcome.mode
            reconfigureHardwareForCurrentState()
            lastStatusText = mode == .backgroundLimited
                ? "后台低能耗守护中（仅在显著位移或离开地点时更新）"
                : outcome.mode.statusText
        } else if mode == .foreground {
            reconfigureHardwareForCurrentState()
        }

        // 4) 上传闸门（手动触发强制上报，否则按位移/间隔智能过滤）。
        let forceNow = isForcingImmediateUpload
        isForcingImmediateUpload = false
        let decision = uploadGate.decide(
            lastUploadAt: lastUploadAt,
            previous: previous,
            incoming: fix,
            now: now,
            powerModeChanged: modeChanged || powerMode != lastPowerModeAtUpload,
            hasGeofenceEvent: forceNow,
            inertialStationary: false
        )
        guard forceNow || { if case .upload = decision { return true }; return false }() else { return }

        guard let report = CompanionLocationReportBuilder.report(for: fix, now: now) else { return }
        guard !pendingUpload else { return }
        pendingUpload = true
        Task { [weak self] in
            await self?.upload(report)
        }
    }

    private func motionState(for sample: LocationSample) -> LocationMotionState {
        // iOS 无 Activity Recognition 等价物（CMMotionActivityManager 需要额外权限与后台队列），
        // 只用 CLLocation.speed 做保守推断：> 2.5 m/s 视为移动，其余交给均衡档。
        // 上游 resolveGatedSpeedMps 只在 speedAccuracy <= 1.5 m/s 时才采信速度（:1006-1020）。
        guard sample.speed > 2.5, sample.speedAccuracy >= 0, sample.speedAccuracy <= 1.5 else {
            return .unknown
        }
        return .walking
    }

    private func apply(profile mode: LocationSharePowerMode) {
        let profile = LocationSamplingProfile.profile(for: mode)
        // CLLocationAccuracy 常量只在 App 层出现（R4）。
        let accuracy: CLLocationAccuracy
        switch mode {
        case .highAccuracyGPS: accuracy = kCLLocationAccuracyBest
        case .balancedMotion: accuracy = kCLLocationAccuracyNearestTenMeters
        case .lowPowerGeofence: accuracy = kCLLocationAccuracyHundredMeters
        }
        manager.desiredAccuracy = accuracy
        manager.distanceFilter = profile.distanceFilterMeters
    }

    private func upload(_ report: LocationReport) async {
        defer { pendingUpload = false }
        guard (try? await tokenStore.read().accessToken)?.isEmpty == false else {
            lastErrorText = "尚未配对，位置未上报。"
            return
        }
        do {
            _ = try await client.location(report)
            lastUploadAt = Date()
            lastPowerModeAtUpload = powerMode
            uploadCount += 1
            lastErrorText = nil
            lastStatusText = "已同步位置"
            if mode == .backgroundLimited, let fix = lastFix {
                updateDynamicAnchorGeofence(around: fix)
            }
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            // 404/405 属能力降级，不弹红；其余给出中文原因（文案复用 M14b 统一映射）。
            let presentation = GatewayErrorText.presentation(for: error, context: .status)
            lastErrorText = presentation.detail.map { "\(presentation.title)：\($0)" } ?? presentation.title
        }
    }
}

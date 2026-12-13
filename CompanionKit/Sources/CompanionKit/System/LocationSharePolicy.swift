import Foundation

/// M17 位置共享的纯决策层（不含 CoreLocation / 不含 UI，R4）。
///
/// D7：先 1:1 复刻 Android 的采样/上传决策，再谈 iOS 差异；D8：每个阈值与分支都标上游 file:line，
/// 无上游依据的机制不实现。
///
/// 上游证据（只读取证）：
/// - 三档采样：core/location/AdaptiveLocationEngine.kt:353-370 —— HIGH_ACCURACY_GPS 用
///   GPS 15s/10m + NETWORK 45s/30m；BALANCED_MOTION 用 GPS 60s/35m + NETWORK 90s/50m；
///   LOW_POWER_GEOFENCE 注销 GPS/GNSS，只留 NETWORK 600s/150m + 运动唤醒。
/// - 单次定位入口：AdaptiveLocationEngine.kt:551 `requestSingleFix`。
/// - 功率模式选择：MotionGeofenceEngine.kt:459-493（exit→高精度；显著位移→高精度；
///   夜间休眠→低功耗；静止且在 home/work 或已确认地点→低功耗；走动/跑步/骑行/驾车→高精度；
///   其余→均衡）。
/// - 上传闸门：MotionGeofenceEngine.kt:487-493 —— 首帧 / 围栏事件 / 有效位移 >= 35m 且距上次
///   上传 >= 15s / 距上次上传 >= 120s / 功率模式变化，任一成立即上传；
///   常量 :753-756（dwell 180s、minUpload 120s、displacement 35m）、:755（cooldown 15s）。
/// - 重复帧过滤：LocationShareService.kt:442-483 `isRedundantBackgroundFix`；常量
///   :421-423（2s 窗口、2m 半径、5m 精度改善）。
/// - 停止条件：LocationShareService.kt:220-225（开关关 / 隐身激活 → stopTracking+stopSelf）、
///   :113-116（无权限 → stopSelf）、:304-326（停止时注销监听）。
/// - 常驻通知：LocationShareService.kt:328-406（ongoing/silent/仅一次提醒 + 标题随功率模式变化）。
///   iOS 无前台服务，等价物是系统蓝色定位指示条（由 CoreLocation 提供），不伪造通知。
/// - 上传契约：vendor astrbot_host/native_extensions/reality/mobile_gateway.py:2160-2221
///   `mobile_location`；只读取 latitude/longitude/captured_at/accuracy_m/altitude_m/speed_mps/
///   bearing/label/place（:2172-2185），不读取 provider / coord_system / motion_state 等。
///
/// 明确不做（无等价 API / 无上游依据）：
/// - Doze 心跳、开机自启、零点步数翻转（D7 已删，见 docs/02 §1.7）。
/// - GnssStatus 卫星数/C N0 判据：iOS 无公开等价 API，故 `isIndoorWeakFix` 只作为调用方可选输入，
///   不自行从 CoreLocation 推导。
/// - 后台持续上报只在 Info.plist 声明 `UIBackgroundModes: location` 时允许；未声明即按
///   「退后台即停」降级，绝不发明后台机制。

// MARK: - 共享模式（用户开关）

/// 位置共享的用户可见模式。`.off` = 用户关掉开关。
public enum LocationShareMode: String, Codable, Sendable, CaseIterable {
    /// 关闭：不上报、不监听（上游 LocationShareService.kt:220-225 的关闭分支）。
    case off
    /// 前台共享：只在 App 处于前台时持续采样上报。
    case foreground
    /// 有限后台：App 声明了后台定位能力且系统放行后，退后台仍继续（iOS 用系统蓝色指示条提示）。
    case backgroundLimited

    public var isSharing: Bool { self != .off }

    /// 面向用户的中文说明（App 层直接显示，不另写文案）。
    public var detail: String {
        switch self {
        case .off:
            return "位置共享已关闭，不会采样，也不会向伙伴发送位置。"
        case .foreground:
            return "仅在使用 App 期间共享位置；切到后台即停止。"
        case .backgroundLimited:
            return "使用 App 期间共享；切到后台后继续共享（系统顶部会显示蓝色定位指示条），可在本页随时关闭。"
        }
    }
}

// MARK: - 采样档位

/// 与 Android `LocationPowerMode` 一一对应（MotionGeofenceEngine.kt:28-32）。
public enum LocationSharePowerMode: String, Codable, Sendable, CaseIterable {
    case highAccuracyGPS = "high_accuracy_gps"
    case balancedMotion = "balanced_motion"
    case lowPowerGeofence = "low_power_geofence"

    /// 后台常驻通知副标题口径，照 Android LocationShareService.kt:256-269 的分支文案。
    public var statusText: String {
        switch self {
        case .highAccuracyGPS:
            return "移动中 · 实时高精度共享"
        case .balancedMotion:
            return "均衡节能定位守护中"
        case .lowPowerGeofence:
            return "低功耗围栏待机中"
        }
    }
}

/// iOS 侧的采样参数（CoreLocation 的 distanceFilter / desiredAccuracy 语义）。
/// 数值取 Android 主 provider 的 minTime/minDistance（AdaptiveLocationEngine.kt:353-370）；
/// `maximumIntervalSeconds` 是兜底心跳间隔，对应 Android 的 minTime 上限。
public struct LocationSamplingProfile: Equatable, Sendable {
    /// `CLLocationManager.distanceFilter`（米）。
    public let distanceFilterMeters: Double
    /// `CLLocationManager.desiredAccuracy` 的米数（App 层映射成 `kCLLocationAccuracy...` 常量）。
    public let desiredAccuracyMeters: Double
    /// 两次回调之间允许的最长静默（秒），用于前台兜底补一帧。
    public let maximumIntervalSeconds: TimeInterval
    public let powerMode: LocationSharePowerMode

    public init(
        powerMode: LocationSharePowerMode,
        distanceFilterMeters: Double,
        desiredAccuracyMeters: Double,
        maximumIntervalSeconds: TimeInterval
    ) {
        self.powerMode = powerMode
        self.distanceFilterMeters = distanceFilterMeters
        self.desiredAccuracyMeters = desiredAccuracyMeters
        self.maximumIntervalSeconds = maximumIntervalSeconds
    }

    /// 三档固定映射（数值逐条对应 AdaptiveLocationEngine.kt:353-370）。
    public static func profile(for mode: LocationSharePowerMode) -> LocationSamplingProfile {
        switch mode {
        case .highAccuracyGPS:
            // :353 GPS 15s/10m。
            return LocationSamplingProfile(
                powerMode: .highAccuracyGPS,
                distanceFilterMeters: 10,
                desiredAccuracyMeters: 10,
                maximumIntervalSeconds: 15
            )
        case .balancedMotion:
            // :359 GPS 60s/35m。
            return LocationSamplingProfile(
                powerMode: .balancedMotion,
                distanceFilterMeters: 35,
                desiredAccuracyMeters: 35,
                maximumIntervalSeconds: 60
            )
        case .lowPowerGeofence:
            // :368 GPS 已注销，仅 NETWORK 600s/150m；iOS 无 provider 之分，取该组参数。
            return LocationSamplingProfile(
                powerMode: .lowPowerGeofence,
                distanceFilterMeters: 150,
                desiredAccuracyMeters: 150,
                maximumIntervalSeconds: 600
            )
        }
    }
}

// MARK: - 运动状态输入（供功率模式决策）

/// 与 Android `MotionState` 对齐的简化集合（MotionGeofenceEngine.kt 决策只用到这几类）。
public enum LocationMotionState: String, Codable, Sendable, CaseIterable {
    case stationary
    case walking
    case running
    case cycling
    case driving
    case unknown
}

/// 功率模式决策的输入。iOS 没有 Android 的加速度计/气压计/活动识别融合，
/// 这些输入由 App 层按可得信号填（CoreMotion / CLLocation.speed），不可得时保持默认值。
public struct LocationShareMotionInputs: Equatable, Sendable {
    public var motionState: LocationMotionState
    /// 上游 `indoorWeak`（AdaptiveLocationEngine.kt:969-991 的室内弱信号判据）。
    public var indoorWeak: Bool
    /// 上游 `inertialStationary`（InertialMotionMonitor 判定的惯性静止）。
    public var inertialStationary: Bool
    /// 已命中 home/work 常用地点。
    public var insideHomeOrWork: Bool
    /// 已确认在某个已保存地点内（非 home/work 也算）。
    public var insideKnownPlace: Bool
    /// 硬件显著运动触发。
    public var significantMotionDetected: Bool
    /// 夜间休眠作息（Android 由作息推导，iOS 暂不接入，默认 false）。
    public var sleepingRoutine: Bool
    /// 围栏离开事件。
    public var geofenceExit: Bool

    public init(
        motionState: LocationMotionState = .unknown,
        indoorWeak: Bool = false,
        inertialStationary: Bool = false,
        insideHomeOrWork: Bool = false,
        insideKnownPlace: Bool = false,
        significantMotionDetected: Bool = false,
        sleepingRoutine: Bool = false,
        geofenceExit: Bool = false
    ) {
        self.motionState = motionState
        self.indoorWeak = indoorWeak
        self.inertialStationary = inertialStationary
        self.insideHomeOrWork = insideHomeOrWork
        self.insideKnownPlace = insideKnownPlace
        self.significantMotionDetected = significantMotionDetected
        self.sleepingRoutine = sleepingRoutine
        self.geofenceExit = geofenceExit
    }
}

/// 功率模式选择：逐条照 MotionGeofenceEngine.kt:459-493 的分支顺序（顺序本身是语义，不可重排）。
public struct LocationPowerModePolicy: Sendable {
    public init() {}

    public struct Outcome: Equatable, Sendable {
        public let mode: LocationSharePowerMode
        public let reason: String
        /// 上游 `shouldReleaseGps`：低功耗档释放 GPS。
        public let shouldReleaseGPS: Bool
    }

    public func decide(
        current: LocationSharePowerMode,
        inputs: LocationShareMotionInputs
    ) -> Outcome {
        let confirmedInside = inputs.insideHomeOrWork || inputs.insideKnownPlace
        // :459-462 已离开常用地点范围 → 恢复高精度。
        if inputs.geofenceExit {
            return Outcome(mode: .highAccuracyGPS, reason: "已离开常用地点范围，恢复高精度定位", shouldReleaseGPS: false)
        }
        // :463-466 显著位移。
        if inputs.significantMotionDetected && !inputs.inertialStationary && !inputs.indoorWeak {
            return Outcome(mode: .highAccuracyGPS, reason: "检测到显著位移，唤醒高精度定位", shouldReleaseGPS: false)
        }
        // :467-470 夜间休眠作息。
        if inputs.sleepingRoutine {
            return Outcome(mode: .lowPowerGeofence, reason: "夜间休眠作息中，已切换低功耗节能待机", shouldReleaseGPS: true)
        }
        // :471-475 静止且在常用地点 / 已确认地点内。
        if inputs.motionState == .stationary && confirmedInside {
            return Outcome(mode: .lowPowerGeofence, reason: "已在常用地点内静止停留，切换低功耗节能模式", shouldReleaseGPS: true)
        }
        // :476-481 明确移动状态且非室内弱信号。
        let moving: Set<LocationMotionState> = [.walking, .running, .cycling, .driving]
        if moving.contains(inputs.motionState) && !inputs.indoorWeak {
            return Outcome(
                mode: .highAccuracyGPS,
                reason: "检测到移动状态（\(inputs.motionState.rawValue)），保持高精度定位",
                shouldReleaseGPS: false
            )
        }
        // :482-486 兜底。
        return Outcome(mode: .balancedMotion, reason: "均衡节能模式监听位置变化", shouldReleaseGPS: false)
    }
}

// MARK: - 距离与重复帧

/// 球面距离（米），与上游 CoordinateSystemDetector.distanceMeters 同口径的 haversine。
public enum CompanionLocationGeometry {
    public static let earthRadiusMeters = 6_371_000.0

    public static func distanceMeters(
        latitude1: Double,
        longitude1: Double,
        latitude2: Double,
        longitude2: Double
    ) -> Double {
        let lat1 = latitude1 * .pi / 180
        let lat2 = latitude2 * .pi / 180
        let dLat = (latitude2 - latitude1) * .pi / 180
        let dLon = (longitude2 - longitude1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadiusMeters * atan2(sqrt(a), sqrt(1 - a))
    }
}

/// 重复帧过滤：逐条复刻 LocationShareService.kt:442-483。
///
/// iOS 差异（如实标注）：Android 用 `elapsedRealtimeNanos` 判「同或更旧」，iOS 的
/// CLLocation 只给 wall-clock 时间戳，故 `sameOrOlderElapsed` 分支恒为 false；
/// `upgradedToHardwareGps` 依赖 GnssStatus，iOS 无等价 API，恒为 false。
/// 两条都不影响「同坐标 + 更旧 / 2s 内 2m 内重复」这两类主要去重。
public enum CompanionLocationRedundancy {
    /// LocationShareService.kt:421 `RAPID_DUPLICATE_WINDOW_MS`。
    public static let rapidDuplicateWindow: TimeInterval = 2
    /// LocationShareService.kt:422 `RAPID_DUPLICATE_DISTANCE_M`。
    public static let rapidDuplicateDistanceMeters: Double = 2
    /// LocationShareService.kt:423 `MEANINGFUL_ACCURACY_IMPROVEMENT_M`。
    public static let meaningfulAccuracyImprovementMeters: Double = 5
    /// 同坐标判定：LocationShareService.kt:451-452 的 1e-7 度（约 1cm）。
    public static let sameCoordinateTolerance: Double = 1e-7

    public static func isRedundant(
        previous: CompanionLocationFix?,
        incoming: CompanionLocationFix,
        now: Date
    ) -> Bool {
        guard let previous else { return false }
        let sameOrOlderWall = incoming.timestamp <= previous.timestamp
        let sameCoords = abs(incoming.latitude - previous.latitude) < sameCoordinateTolerance
            && abs(incoming.longitude - previous.longitude) < sameCoordinateTolerance
        let accuracyImproved = incoming.horizontalAccuracy > 0
            && previous.horizontalAccuracy > 0
            && (previous.horizontalAccuracy - incoming.horizontalAccuracy) >= meaningfulAccuracyImprovementMeters

        // :466 同坐标 + 同或更旧 + 无精度改善 → 丢弃。
        if sameCoords && sameOrOlderWall && !accuracyImproved {
            return true
        }
        // :470-481 2s 内且位移 < 2m 且无精度改善 → 丢弃。
        let delta = incoming.timestamp.timeIntervalSince(previous.timestamp)
        if delta >= 0, delta < rapidDuplicateWindow, !accuracyImproved {
            let distance = CompanionLocationGeometry.distanceMeters(
                latitude1: previous.latitude,
                longitude1: previous.longitude,
                latitude2: incoming.latitude,
                longitude2: incoming.longitude
            )
            if distance < rapidDuplicateDistanceMeters { return true }
        }
        return false
    }
}

// MARK: - 上传闸门

/// 一次「是否上传」判定的结果。
public enum LocationUploadDecision: Equatable, Sendable {
    case upload(LocationUploadReason)
    case skip
}

/// 触发上传的原因（顺序与 MotionGeofenceEngine.kt:487-493 的 or 链一致，仅用于诊断展示）。
public enum LocationUploadReason: String, Equatable, Sendable {
    case firstFix = "first_fix"
    case geofenceEvent = "geofence_event"
    case significantDisplacement = "significant_displacement"
    case minimumIntervalElapsed = "minimum_interval_elapsed"
    case powerModeChanged = "power_mode_changed"
}

/// 上传闸门：逐条复刻 MotionGeofenceEngine.kt:487-493。
public struct LocationUploadGate: Sendable {
    /// :754 `DEFAULT_MIN_UPLOAD_INTERVAL_MS` = 120s。
    public let minimumUploadInterval: TimeInterval
    /// :756 `DEFAULT_SIGNIFICANT_DISPLACEMENT_M` = 35m。
    public let significantDisplacementMeters: Double
    /// :755 `MIN_DISPLACEMENT_UPLOAD_COOLDOWN_MS` = 15s。
    public let displacementUploadCooldown: TimeInterval
    /// 上游 LocationKalmanFilter.MIN_STATIONARY_DRIFT_RADIUS_M 的去抖半径；
    /// 上游先做「小于漂移半径则有效位移记 0」，这里用同一常数口径的保守值。
    public let stationaryDriftRadiusMeters: Double

    public init(
        minimumUploadInterval: TimeInterval = 120,
        significantDisplacementMeters: Double = 35,
        displacementUploadCooldown: TimeInterval = 15,
        stationaryDriftRadiusMeters: Double = 5
    ) {
        self.minimumUploadInterval = minimumUploadInterval
        self.significantDisplacementMeters = significantDisplacementMeters
        self.displacementUploadCooldown = displacementUploadCooldown
        self.stationaryDriftRadiusMeters = stationaryDriftRadiusMeters
    }

    /// - Parameters:
    ///   - lastUploadAt: 上次成功上传时间；nil = 从未上传（上游 lastUploadAtMs == 0L）。
    ///   - previous: 上一次参与判定的位置（用于算有效位移）。
    ///   - incoming: 本次位置。
    ///   - powerModeChanged: 本次功率模式与上次不同（上游 nextPowerMode != currentPowerMode）。
    ///   - hasGeofenceEvent: 本次有围栏 enter/dwell/exit 事件。
    ///   - inertialStationary: 惯性判定静止（上游 !inertialStationary 才认位移）。
    public func decide(
        lastUploadAt: Date?,
        previous: CompanionLocationFix?,
        incoming: CompanionLocationFix,
        now: Date,
        powerModeChanged: Bool,
        hasGeofenceEvent: Bool,
        inertialStationary: Bool
    ) -> LocationUploadDecision {
        // :488 首帧必传。
        guard let lastUploadAt else { return .upload(.firstFix) }
        // :489 围栏事件必传。
        if hasGeofenceEvent { return .upload(.geofenceEvent) }

        let sinceLastUpload = now.timeIntervalSince(lastUploadAt)
        let displacement: Double
        if let previous {
            let raw = CompanionLocationGeometry.distanceMeters(
                latitude1: previous.latitude,
                longitude1: previous.longitude,
                latitude2: incoming.latitude,
                longitude2: incoming.longitude
            )
            // :224-229 有效位移：小于静止漂移半径记 0。
            displacement = raw < stationaryDriftRadiusMeters ? 0 : raw
        } else {
            displacement = 0
        }
        // :490 有效位移 >= 35m 且非惯性静止且距上次上传 >= 15s。
        if displacement >= significantDisplacementMeters,
           !inertialStationary,
           sinceLastUpload >= displacementUploadCooldown {
            return .upload(.significantDisplacement)
        }
        // :491 距上次上传 >= 120s。
        if sinceLastUpload >= minimumUploadInterval { return .upload(.minimumIntervalElapsed) }
        // :492 功率模式变化。
        if powerModeChanged { return .upload(.powerModeChanged) }
        // :493 其余跳过。
        return .skip
    }
}

// MARK: - 生命周期（停止条件）

/// 停止共享的原因（停止条件全部有上游出处）。
public enum LocationShareStopReason: String, Codable, Sendable, Equatable {
    /// 用户关掉开关（LocationShareService.kt:220-225）。
    case userTurnedOff = "user_turned_off"
    /// 退后台且未声明后台定位能力（iOS 降级：Info.plist 无 UIBackgroundModes: location）。
    case enteredBackground = "entered_background"
    /// 会话结束（登出 / 退出配对 / 会话关闭；对齐 LocationShareService.kt:304-326 stopTracking）。
    case sessionEnded = "session_ended"
    /// 定位权限丢失（LocationShareService.kt:113-116 无权限 stopSelf）。
    case authorizationRevoked = "authorization_revoked"

    /// 面向用户的中文文案。
    public var message: String {
        switch self {
        case .userTurnedOff:
            return "位置共享已关闭。"
        case .enteredBackground:
            return "已切到后台，位置共享暂停。iOS 未声明后台定位能力时，后台不会继续上传。"
        case .sessionEnded:
            return "会话已结束，位置共享已停止。"
        case .authorizationRevoked:
            return "定位权限已被关闭，位置共享已停止。请到系统设置中重新允许定位。"
        }
    }
}

/// App 生命周期 / 用户操作事件（由 App 层翻译成这些纯事件）。
public enum LocationShareLifecycleEvent: Equatable, Sendable {
    case userToggled(Bool)
    case enterBackground
    case enterForeground
    case sessionEnded
    case authorizationChanged(CompanionLocationAuthorization)
}

/// 状态转移结果。
public enum LocationShareTransition: Equatable, Sendable {
    case keep(LocationShareMode)
    case stop(LocationShareStopReason)

    /// 转移后的稳定模式：stop 之后开关仍视为「用户想开」，故回到 off 但由 App 展示可恢复。
    public var resultMode: LocationShareMode {
        switch self {
        case .keep(let mode): return mode
        case .stop: return .off
        }
    }
}

/// 生命周期策略：把「关开关 / 退后台 / 会话结束 / 权限丢失」四条停止条件写成可单测的纯函数。
public struct LocationShareLifecyclePolicy: Sendable {
    /// App 是否声明了后台定位能力（Info.plist `UIBackgroundModes` 含 `location`，
    /// 且系统允许 `allowsBackgroundLocationUpdates`）。
    public let backgroundAvailable: Bool

    public init(backgroundAvailable: Bool) {
        self.backgroundAvailable = backgroundAvailable
    }

    public func next(mode: LocationShareMode, event: LocationShareLifecycleEvent) -> LocationShareTransition {
        switch event {
        case .userToggled(false):
            // 上游 :220-225 关闭开关即 stopTracking + stopSelf。
            return .stop(.userTurnedOff)
        case .userToggled(true):
            // 打开即前台共享；后台能力只在退后台时决定是否继续。
            return .keep(.foreground)
        case .sessionEnded:
            return .stop(.sessionEnded)
        case .authorizationChanged(let authorization):
            guard authorization.isAuthorized else {
                return .stop(.authorizationRevoked)
            }
            return .keep(mode.isSharing ? mode : .foreground)
        case .enterBackground:
            guard mode.isSharing else { return .keep(.off) }
            // 未声明后台定位能力 → 如实停止（不发明后台机制）。
            guard backgroundAvailable else { return .stop(.enteredBackground) }
            return .keep(.backgroundLimited)
        case .enterForeground:
            guard mode.isSharing else { return .keep(.off) }
            return .keep(.foreground)
        }
    }
}

// MARK: - 上报体构造

/// 把一次前台定位结果落成 `POST /location` 的请求体。
///
/// 契约证据：vendor mobile_gateway.py:2172-2185 只读取 latitude/longitude/captured_at/
/// accuracy_m/altitude_m/speed_mps/bearing/label/place。因此这里只填服务端真读的字段，
/// 不加 provider / coord_system / motion_state（服务端不读，且 iOS DTO 本来就没有这些键，
/// 遵守「不新增协议字段」）。
public enum CompanionLocationReportBuilder {
    /// 返回 nil 表示该点被本地采集质量门拒绝（不适合作上报）。
    /// 质量门来自 AdaptiveLocationEngine.kt:862-863 / :999 / :1004，复用 M13b 的校验器。
    public static func report(
        for fix: CompanionLocationFix,
        now: Date,
        label: String = ""
    ) -> LocationReport? {
        if CompanionLocationFixValidator.rejection(for: fix, gate: .acquisition, now: now) != nil {
            return nil
        }
        return LocationReport(
            latitude: fix.latitude,
            longitude: fix.longitude,
            // 上游 captured_at 为秒（mobile_gateway.py:2174），且服务端接受毫秒自动折算；
            // 这里直接发秒，与 Android `capturedAt` 口径一致。
            capturedAt: fix.timestamp.timeIntervalSince1970,
            accuracyM: fix.horizontalAccuracy,
            altitudeM: nil,
            speedMps: nil,
            bearing: nil,
            label: label,
            place: nil
        )
    }
}


// MARK: - iOS 低能耗后台定位策略（避免持续精确 GPS 耗电）

/// CoreLocation 运行采集模式（纯策略枚举，由 App 层映射为对应 CoreLocation API，R4）。
public enum LocationHardwareStrategy: String, Equatable, Sendable {
    /// 完全停止定位（开关关闭 / 权限不足 / 会话结束）。
    case off
    /// 前台高精度持续采样（仅在明确移动且前台时短时启用）。
    case foregroundHighAccuracy
    /// 前台均衡采样（`kCLLocationAccuracyNearestTenMeters` + 35m 距离过滤 + 允许自动暂停）。
    case foregroundBalanced
    /// 前台静止低功耗（`kCLLocationAccuracyHundredMeters` + 150m 过滤 + 自动暂停）。
    case foregroundStationaryLowPower
    /// 后台超低功耗监听（停止连续 GPS，改用基站/Wi-Fi 显著位置变化 + Visit 停留/离开事件，
    /// 仅在真实移动或离开时触发一次单次定位修正；系统电量占用接近 0）。
    case backgroundSignificantAndVisits
}

/// 根据前后台状态、移动状态、低电量模式、夜间时段和停留时长决定最低能耗且保证有效性的采集策略。
public struct LocationEnergyStrategyPolicy: Sendable {
    /// 前台连续静止超过该时长后降档为低功耗（默认 180 秒）。
    public let stationaryDwellThresholdSeconds: TimeInterval
    /// 后台收到显著位移或 Visit 离开事件后，允许补充一次单次精确修正的最小冷却间隔（默认 180 秒）。
    public let singleFixCooldownSeconds: TimeInterval
    /// 后台刷新任务被唤醒时，若上次成功上报早于此时长则请求一次单次低功耗定位（默认 30 分钟）。
    public let backgroundStaleThresholdSeconds: TimeInterval

    public init(
        stationaryDwellThresholdSeconds: TimeInterval = 180,
        singleFixCooldownSeconds: TimeInterval = 90,
        backgroundStaleThresholdSeconds: TimeInterval = 15 * 60
    ) {
        self.stationaryDwellThresholdSeconds = max(30, stationaryDwellThresholdSeconds)
        self.singleFixCooldownSeconds = max(30, singleFixCooldownSeconds)
        self.backgroundStaleThresholdSeconds = max(300, backgroundStaleThresholdSeconds)
    }

    public func hardwareStrategy(
        mode: LocationShareMode,
        powerMode: LocationSharePowerMode,
        isLowPowerMode: Bool,
        isNighttime: Bool,
        stationaryDurationSeconds: TimeInterval
    ) -> LocationHardwareStrategy {
        switch mode {
        case .off:
            return .off
        case .backgroundLimited:
            // 后台严禁常驻高精度 GPS：统一使用显著位置变化 + Visit 停留/离开事件。
            return .backgroundSignificantAndVisits
        case .foreground:
            if isLowPowerMode || isNighttime || powerMode == .lowPowerGeofence || stationaryDurationSeconds >= stationaryDwellThresholdSeconds {
                return .foregroundStationaryLowPower
            }
            if powerMode == .highAccuracyGPS {
                return .foregroundHighAccuracy
            }
            return .foregroundBalanced
        }
    }

    /// 判断是否应在后台事件/后台刷新时补发一次有界单次定位（保证位置有效性而不常开 GPS）。
    public func shouldRequestBoundedSingleFix(
        lastUploadAt: Date?,
        lastSingleFixAt: Date?,
        now: Date,
        triggeredByDeparture: Bool,
        isLowPowerMode: Bool
    ) -> Bool {
        if let lastSingleFixAt, now.timeIntervalSince(lastSingleFixAt) < singleFixCooldownSeconds {
            return false
        }
        if triggeredByDeparture {
            return true
        }
        let threshold = isLowPowerMode ? backgroundStaleThresholdSeconds * 2 : backgroundStaleThresholdSeconds
        guard let lastUploadAt else { return true }
        return now.timeIntervalSince(lastUploadAt) >= threshold
    }

    /// 夜间静默窗口判定（23:00–07:00 本地小时）。
    public static func isNightHour(_ hour: Int) -> Bool {
        hour >= 23 || hour < 7
    }
}

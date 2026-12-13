import Foundation

/// M13b-④ 定位权限与定位点校验（纯逻辑；不含 CoreLocation / 不含 UI，R4）。
///
/// D7 降级范围（docs/02-code-map.md §1.7 已定）：只做「前台单次定位」。
/// 后台常驻、Doze 心跳、开机自启、零点步数翻转全部删除——iOS 无前台服务、无开机广播、
/// 无精确闹钟等价 API，按 D7 不仿造。
/// **本批不上报**：POST /location 未接入，App 层必须显式标「上报未接入（待真机验）」，
/// 不伪造成「已上报」。
///
/// 上游证据（Android 客户端 + vendor 插件，均为只读取证）：
/// - 采集侧 core/location/AdaptiveLocationEngine.kt:551 requestSingleFix（单次定位入口）；
///   单点质量门常量 MAX_BURST_ACCURACY_METERS = 50f（:862）、
///   MAX_BURST_AGE_MS = 10_000L（:863）；校验点 :999（accuracy <= 0 或 > 50m 丢弃）、
///   :1004 / :1009（elapsedRealtime 老化 / 负老化丢弃）。
/// - 上传契约 vendor astrbot_host/native_extensions/reality/mobile_gateway.py:2160
///   mobile_location：经纬度有限且范围校验 :2170-2171（400「经纬度不在有效范围内」）；
///   captured_at 与 now 差 > 10 分钟 :2176-2177（400「定位时间过旧，请重新获取位置」）。
///   注意：上游不因 accuracy 拒绝（:2185 只把 accuracy 夹在 0...100000），
///   所以 accuracy 门槛只属于「本地采集质量门」，不冒充上传契约。
/// - 心跳语义 /location/heartbeat handler :2546，无可用位置时 409
///   code=mobile_location_reacquire_required（:2554-2560）；/location/revoke :2568。
///   本批不发心跳（后台能力已删），不实现重取补传。
public enum CompanionLocationAuthorization: String, Codable, Sendable, CaseIterable {
    case notDetermined = "not_determined"
    case restricted = "restricted"
    case denied = "denied"
    case authorizedWhenInUse = "authorized_when_in_use"
    case authorizedAlways = "authorized_always"
    case unknown = "unknown"

    /// CLAuthorizationStatus.rawValue 映射。CoreLocation 的定义：
    /// 0 notDetermined / 1 restricted / 2 denied / 3 authorizedAlways / 4 authorizedWhenInUse。
    /// App 层传 rawValue 进包内，CompanionKit 不 import CoreLocation（R4）。
    public init(clAuthorizationStatusRawValue: Int32) {
        switch clAuthorizationStatusRawValue {
        case 0: self = .notDetermined
        case 1: self = .restricted
        case 2: self = .denied
        case 3: self = .authorizedAlways
        case 4: self = .authorizedWhenInUse
        default: self = .unknown
        }
    }

    /// 是否已授权（App 层据此决定能否直接单次定位）。
    public var isAuthorized: Bool {
        self == .authorizedWhenInUse || self == .authorizedAlways
    }

    /// 只有 notDetermined 能弹系统授权框；已拒绝/受限后再次 request 系统不会弹窗。
    public var canRequestAuthorization: Bool { self == .notDetermined }

    /// 只能引导用户去系统设置页（denied / restricted 无系统弹窗路径）。
    public var needsSettingsRedirect: Bool { self == .denied || self == .restricted }

    /// 面向用户的中文状态说明（App 层直接显示，不另写文案）。
    public var statusMessage: String {
        switch self {
        case .notDetermined:
            return "尚未授权定位。点击后仅申请「使用 App 期间」权限，用于显示你与伙伴的距离。"
        case .restricted:
            return "定位权限被系统限制（家长控制或设备策略），无法在应用内开启。"
        case .denied:
            return "定位权限已关闭。请到 设置 > 隐私与安全性 > 定位服务 中允许「使用 App 期间」。"
        case .authorizedWhenInUse:
            return "已获得「使用 App 期间」定位权限，只在前台获取单次位置。"
        case .authorizedAlways:
            return "已获得「始终」定位权限；本版本仍只做前台单次获取，不使用后台定位。"
        case .unknown:
            return "定位权限状态未知，请重新打开应用后再试。"
        }
    }

    /// 本版本承诺的权限范围（不含 Always 关键需求、不含后台上传）。
    public static let usageScopeNote = "仅申请「使用 App 期间」授权；开启位置共享后，位置会发送到你已配对的陪伴网关，退到后台可能继续（系统顶部会显示定位指示条）。"
}

/// 点击「获取当前位置」时应执行的动作（纯逻辑，便于单测）。
public enum CompanionLocationRequestAction: Equatable, Sendable {
    /// 首次：先弹系统授权框，授权回调后再取位置。
    case requestAuthorization
    /// 已授权：直接发起单次定位。
    case requestSingleFix
    /// 已拒绝 / 受限：只能跳系统设置页。
    case openSettings
    /// 不可用，附中文原因。
    case blocked(String)
}

/// 由「当前授权状态 + 是否已有进行中的请求」推导下一步动作。
public struct CompanionLocationRequestPlanner: Sendable {
    public init() {}

    public func action(
        for authorization: CompanionLocationAuthorization,
        hasActiveRequest: Bool = false
    ) -> CompanionLocationRequestAction {
        switch authorization {
        case .notDetermined:
            return .requestAuthorization
        case .authorizedWhenInUse, .authorizedAlways:
            return hasActiveRequest ? .blocked("正在获取位置，请稍候。") : .requestSingleFix
        case .denied, .restricted:
            return .openSettings
        case .unknown:
            return .blocked("定位权限状态未知，请重新打开应用后再试。")
        }
    }
}

/// 一次定位结果（对应 CLLocation 的三个关键字段，不引入 CoreLocation 类型）。
public struct CompanionLocationFix: Equatable, Sendable {
    /// 纬度（度）。
    public var latitude: Double
    /// 经度（度）。
    public var longitude: Double
    /// 水平精度（米），对应 CLLocation.horizontalAccuracy；负值或 0 表示无效。
    public var horizontalAccuracy: Double
    /// 定位时刻，对应 CLLocation.timestamp。
    public var timestamp: Date

    public init(latitude: Double, longitude: Double, horizontalAccuracy: Double, timestamp: Date) {
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.timestamp = timestamp
    }
}

/// 两道门的口径分开写，避免把「本地采集质量门」当成「上传契约」。
public enum CompanionLocationFixGate: String, Sendable, CaseIterable {
    /// 本地采集质量门：accuracy 必须在 (0, 50] 米内，老化 <= 10s，未来偏差 <= 5s。
    /// 依据 AdaptiveLocationEngine.kt:862-863 / :999 / :1004。
    case acquisition
    /// 上游上传契约门：经纬度有限且在范围内，时间偏差 <= 600s。
    /// 依据 mobile_gateway.py:2170-2171 / :2176-2177；accuracy 不参与。
    case upload

    /// 该门的精度上限（米）；nil = 该门不因精度拒绝。
    public var accuracyLimit: Double? {
        self == .acquisition ? 50 : nil
    }

    /// 该门允许的时间偏差上限（秒）。
    public var maxAge: TimeInterval {
        self == .acquisition ? 10 : 600
    }

    /// 该门允许的「未来时间戳」容差（秒）。上游两边都用绝对值比较。
    public var maxFutureSkew: TimeInterval {
        self == .acquisition ? 5 : 600
    }
}

/// 定位点被拒的原因（中文文案与上游错误语义对齐，不杜撰新错误码）。
public enum CompanionLocationFixRejection: Equatable, Sendable {
    /// 经纬度含 NaN / 无穷（上游 :2170 的 math.isfinite 检查）。
    case coordinateNotFinite
    /// 纬度超出 ±90°（上游 :2170「经纬度不在有效范围内」）。
    case latitudeOutOfRange
    /// 经度超出 ±180°（上游 :2170）。
    case longitudeOutOfRange
    /// 精度非有限值或 <= 0（无有效定位信号；上游 :2185 会夹成 0 视为无效）。
    case accuracyInvalid
    /// 精度超过本地采集门上限（米），依据 :862 / :999。
    case accuracyExceedsLimit(Double)
    /// 时间过旧（秒），上游 :2176-2177 的 400 文案。
    case tooOld(TimeInterval)
    /// 时间戳在未来（秒），上游用绝对值比较，同样判过期。
    case timestampInFuture(TimeInterval)

    /// 面向用户的中文说明。
    public var message: String {
        switch self {
        case .coordinateNotFinite, .latitudeOutOfRange, .longitudeOutOfRange:
            return "经纬度不在有效范围内，请重新获取位置。"
        case .accuracyInvalid:
            return "未取得有效定位信号（精度无效），请到空旷处重试。"
        case .accuracyExceedsLimit(let limit):
            return "定位精度不足（超过 \(Int(limit)) 米），请到空旷处重试。"
        case .tooOld:
            return "定位时间过旧，请重新获取位置。"
        case .timestampInFuture:
            return "定位时间异常（晚于当前时间），请重新获取位置。"
        }
    }
}

/// 定位点校验：把「能不能用 / 能不能发」写成可单测的纯函数。
public enum CompanionLocationFixValidator {
    /// 返回 nil 表示该点在当前门下可接受。
    public static func rejection(
        for fix: CompanionLocationFix,
        gate: CompanionLocationFixGate,
        now: Date
    ) -> CompanionLocationFixRejection? {
        // 1) 坐标有限性 + 范围（上游 :2170）：两道门一致。
        guard fix.latitude.isFinite, fix.longitude.isFinite else { return .coordinateNotFinite }
        guard (-90.0...90.0).contains(fix.latitude) else { return .latitudeOutOfRange }
        guard (-180.0...180.0).contains(fix.longitude) else { return .longitudeOutOfRange }

        // 2) 精度（仅本地采集门；上游上传契约不因精度拒绝，见文件头注释）。
        if let limit = gate.accuracyLimit {
            guard fix.horizontalAccuracy.isFinite, fix.horizontalAccuracy > 0 else { return .accuracyInvalid }
            guard fix.horizontalAccuracy <= limit else { return .accuracyExceedsLimit(limit) }
        }

        // 3) 时间（上游用 abs(now - captured_at) 比较，故未来时间也算过期）。
        let age = now.timeIntervalSince(fix.timestamp)
        guard age.isFinite else { return .timestampInFuture(age) }
        if age > gate.maxAge { return .tooOld(age) }
        if -age > gate.maxFutureSkew { return .timestampInFuture(-age) }
        return nil
    }

    /// 便捷判定。
    public static func isAcceptable(
        _ fix: CompanionLocationFix,
        gate: CompanionLocationFixGate,
        now: Date
    ) -> Bool {
        rejection(for: fix, gate: gate, now: now) == nil
    }
}
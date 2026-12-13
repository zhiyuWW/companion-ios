import Foundation

// 上游取证（D8，R8 只读 /tmp/companion_android）：
// - 卡片入口：feature/home/HomeScreen.kt:330-343（纯陪伴模式用 TodayRhythmCard 替换 LocationStatusCard）。
// - 类型与规划器：feature/home/TodayRhythmCard.kt:48-65（RhythmItemKind 7 值、TodayRhythmItem）、
//   :68-250（TodayRhythmPlanner.buildItems：生活卡 → 出行 → 6 类系统上下文信号，末尾 take(4)）。
// - 6 类系统信号文案：TodayRhythmCard.kt:126-235（wifi home/work、车机静音、耳机、DND、早起闹钟、低电量）。
// - 非展开态单行文案：TodayRhythmCard.kt:400-420（隐身/已配置/未配置三态）。
// - iOS 等价能力：只有电量（UIDevice）与音频路由（AVAudioSession）可读；
//   Wi-Fi 锚点需 Access WiFi Information entitlement + 定位授权、DND 与系统闹钟无公开读取 API、
//   车机静音盾无等价物 —— 这些项在 iOS 恒为空，由 App 层如实置 nil，不伪造信号。

/// 节奏卡条目种类（上游 RhythmItemKind 七值）。
public enum RhythmItemKind: String, Sendable, CaseIterable, Equatable {
    case lifeCard = "life_card"
    case wifiAnchor = "wifi_anchor"
    case audioRoute = "audio_route"
    case dnd
    case nextAlarm = "next_alarm"
    case battery
    case activeTravel = "active_travel"
}

/// 一条节奏卡条目（上游 TodayRhythmItem）。
public struct TodayRhythmItem: Sendable, Equatable, Identifiable {
    public let key: String
    public let kind: RhythmItemKind
    public let emoji: String
    public let title: String
    public let subtitle: String
    /// 暖色强调（上游 isWarmAccent）。
    public let isWarmAccent: Bool
    /// 是否可点到关闭（上游 isDismissible）。
    public let isDismissible: Bool

    public var id: String { key }

    public init(
        key: String,
        kind: RhythmItemKind,
        emoji: String,
        title: String,
        subtitle: String,
        isWarmAccent: Bool = false,
        isDismissible: Bool = true
    ) {
        self.key = key
        self.kind = kind
        self.emoji = emoji
        self.title = title
        self.subtitle = subtitle
        self.isWarmAccent = isWarmAccent
        self.isDismissible = isDismissible
    }
}

/// 系统上下文信号快照（上游 core.signals.SystemContextSnapshot 的 iOS 子集）。
/// 不可读项恒为空：Wi-Fi 锚点缺 entitlement、DND/闹钟无公开 API、车机静音盾无等价物。
public struct SystemContextSnapshot: Sendable, Equatable {
    /// Wi-Fi 锚点名（"home"/"work"）。iOS 不可读 → 恒 nil。
    public var wifiAnchor: String?
    /// 音频路由："car_audio" / "headphones" / nil。
    public var audioRoute: String?
    /// 音频设备名（耳机/车机 portName）。
    public var audioDeviceName: String?
    /// 车机静音盾。iOS 无等价信号 → 恒 false。
    public var drivingQuietShield: Bool
    /// 勿扰/专注状态。iOS 无公开读取 API → 恒 false。
    public var dndActive: Bool
    /// 下一个早起闹钟时段（如 "7:00"）。iOS 读不到系统闹钟 → 恒 nil。
    public var nextAlarmHourBucket: String?
    /// 下一个闹钟是否早起。iOS 恒 false。
    public var nextAlarmIsEarlyRise: Bool
    /// 电量百分比 0...100。
    public var batteryPercent: Int?
    /// 低电量提醒（≤20% 且未充电）。
    public var lowBatteryAlert: Bool

    public init(
        wifiAnchor: String? = nil,
        audioRoute: String? = nil,
        audioDeviceName: String? = nil,
        drivingQuietShield: Bool = false,
        dndActive: Bool = false,
        nextAlarmHourBucket: String? = nil,
        nextAlarmIsEarlyRise: Bool = false,
        batteryPercent: Int? = nil,
        lowBatteryAlert: Bool = false
    ) {
        self.wifiAnchor = wifiAnchor
        self.audioRoute = audioRoute
        self.audioDeviceName = audioDeviceName
        self.drivingQuietShield = drivingQuietShield
        self.dndActive = dndActive
        self.nextAlarmHourBucket = nextAlarmHourBucket
        self.nextAlarmIsEarlyRise = nextAlarmIsEarlyRise
        self.batteryPercent = batteryPercent
        self.lowBatteryAlert = lowBatteryAlert
    }

    /// 空快照（全部不可读项）。
    public static let none = SystemContextSnapshot()

    /// iOS 不可读信号清单（首页降级说明用）。
    public static let unavailableSignalsNote =
        "iOS 读不到 Wi-Fi 锚点、勿扰/专注状态与系统闹钟；本卡只展示电量与音频路由两项真实信号。"
}

/// 今日节奏卡规划器（上游 TodayRhythmPlanner）。
public enum TodayRhythmPlanner {

    /// 上游 buildItems 末尾 take(4) 的条数上限。
    public static let maxItems = 4

    /// 系统上下文信号是否开启（上游 settings.systemContextSignalsEnabled）。
    /// 生产接线：App 层默认开启（与上游默认值一致），关闭时不产出任何系统条目。
    public static let signalsEnabledByDefault = true

    /// 规划条目。上游顺序：生活卡 → 出行 → 系统信号；iOS 无生活卡/出行数据源，
    /// 只产出 6 类系统信号中可读的子集，再按上限截断。
    public static func buildItems(
        roleName: String,
        systemContext: SystemContextSnapshot,
        signalsEnabled: Bool = signalsEnabledByDefault,
        dismissedKeys: Set<String> = []
    ) -> [TodayRhythmItem] {
        let cleanRole = roleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let role = cleanRole.isEmpty ? "伙伴" : cleanRole
        var result: [TodayRhythmItem] = []

        guard signalsEnabled else { return result }

        switch systemContext.wifiAnchor {
        case "home":
            append(&result, dismissedKeys, key: "sys:wifi_home") {
                TodayRhythmItem(
                    key: "sys:wifi_home",
                    kind: .wifiAnchor,
                    emoji: "🏠",
                    title: "已连上家里的 Wi-Fi",
                    subtitle: "晚安与居家守护已就绪，\(role) 知道你平安在家"
                )
            }
        case "work":
            append(&result, dismissedKeys, key: "sys:wifi_work") {
                TodayRhythmItem(
                    key: "sys:wifi_work",
                    kind: .wifiAnchor,
                    emoji: "💼",
                    title: "已在公司 / 学习空间",
                    subtitle: "专注时光不打扰，忙完随时来聊聊"
                )
            }
        default:
            break
        }

        if systemContext.drivingQuietShield || systemContext.audioRoute == "car_audio" {
            append(&result, dismissedKeys, key: "sys:car_quiet") {
                TodayRhythmItem(
                    key: "sys:car_quiet",
                    kind: .audioRoute,
                    emoji: "🚗",
                    title: "行车静音护航中",
                    subtitle: "驾驶期间自动放轻打扰，一路平安",
                    isWarmAccent: true
                )
            }
        } else if systemContext.audioRoute == "headphones" {
            append(&result, dismissedKeys, key: "sys:headphones") {
                let trimmed = systemContext.audioDeviceName?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let deviceHint = trimmed.isEmpty ? "蓝牙耳机" : trimmed
                return TodayRhythmItem(
                    key: "sys:headphones",
                    kind: .audioRoute,
                    emoji: "🎧",
                    title: "已连接 \(deviceHint)",
                    subtitle: "戴上耳机的时候，\(role) 陪你慢慢听"
                )
            }
        }

        if systemContext.dndActive {
            append(&result, dismissedKeys, key: "sys:dnd") {
                TodayRhythmItem(
                    key: "sys:dnd",
                    kind: .dnd,
                    emoji: "🌙",
                    title: "手机勿扰安静中",
                    subtitle: "\(role) 会轻声守候，等你忙完"
                )
            }
        }

        if systemContext.nextAlarmIsEarlyRise,
           let bucket = systemContext.nextAlarmHourBucket,
           !bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            append(&result, dismissedKeys, key: "sys:early_alarm") {
                TodayRhythmItem(
                    key: "sys:early_alarm",
                    kind: .nextAlarm,
                    emoji: "⏰",
                    title: "明天设了早起闹钟（\(bucket)）",
                    subtitle: "今晚记得早点休息，养足精神",
                    isWarmAccent: true
                )
            }
        }

        if systemContext.lowBatteryAlert {
            append(&result, dismissedKeys, key: "sys:low_battery") {
                let pctText = systemContext.batteryPercent.map { "\($0)%" } ?? "偏低"
                return TodayRhythmItem(
                    key: "sys:low_battery",
                    kind: .battery,
                    emoji: "🔋",
                    title: "手机电量 \(pctText)",
                    subtitle: "记得给手机充会儿电，别突然失联啦",
                    isWarmAccent: true
                )
            }
        }

        return Array(result.prefix(maxItems))
    }

    /// 非展开态单行文案（上游 TodayRhythmCard.kt:400-420 三态）。
    public static func collapsedCopy(stealthActive: Bool, signalsConfigured: Bool) -> String {
        if stealthActive { return "隐身守护中 · 已暂停位置同步" }
        if signalsConfigured { return "今日默契 · 轻声守护中" }
        return "今日默契 · 可按需开启外卖/取餐码与家 Wi-Fi 感知"
    }

    private static func append(
        _ result: inout [TodayRhythmItem],
        _ dismissedKeys: Set<String>,
        key: String,
        make: () -> TodayRhythmItem
    ) {
        guard !dismissedKeys.contains(key) else { return }
        result.append(make())
    }
}

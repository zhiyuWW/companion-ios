import Foundation

/// A12 本地通知实验室（M28）。
///
/// 上游证据：`feature/settings/LocalNotificationLabSheet.kt:73`（454 行）与 `SettingsScreen.kt:2134`；
/// 数据层 `core/signals/LocalNotificationLabBuffer.kt:24`：20 条内存环形缓冲、关闭即清空、零落盘、
/// 报告只含结构与长度（:110-131）。平台差异（D7/D8）：上游捕获「其他 App 的通知」，iOS 不允许读取第三方
/// 通知，所以样本改为「由本 App 自己投递的普通 UNUserNotificationCenter 本地通知」；
/// Android 16 Live Update 提升形态在 iOS 只能是普通本地通知，不造 Live Activity。
public struct NotificationLabSample: Equatable, Sendable, Identifiable {
    public let id: String
    public let chipLabel: String
    public let title: String
    public let body: String
    public let delaySeconds: TimeInterval

    public init(id: String, chipLabel: String, title: String, body: String, delaySeconds: TimeInterval = 1) {
        self.id = id
        self.chipLabel = chipLabel
        self.title = title
        self.body = body
        self.delaySeconds = delaySeconds
    }
}

/// 样本卡片逐条取自上游 OFFLINE_SIMULATOR_SAMPLES（LocalNotificationLabBuffer.kt:142-266），
/// 标题/正文保留上游原文，用来验证 iOS 本地通知的标题/正文/延迟链路。
public enum NotificationLabCatalog {
    public static let samples: [NotificationLabSample] = [
        .init(id: "rail_12306", chipLabel: "12306 高铁", title: "高铁G102 正在检票", body: "上海虹桥→北京南，05车12A，8B检票口，约15分钟后发车"),
        .init(id: "amap_hyperos", chipLabel: "高德 HyperOS", title: "前往静安嘉里中心", body: "前方500米右转 · 剩余12分钟"),
        .init(id: "luckin_pickup", chipLabel: "瑞幸取餐码", title: "您的生椰拿铁已制作完成", body: "取餐码 A218，请前往吧台取餐"),
        .init(id: "meituan_a16", chipLabel: "美团 A16 进度", title: "【老乡鸡】骑手配送中", body: "预计还有8分钟送达，请留意电话"),
        .init(id: "cainiao_parcel", chipLabel: "菜鸟取件码", title: "包裹已到达菜鸟驿站", body: "凭取件码 12-3-4058 到南门菜鸟驿站领取"),
        .init(id: "weather_alert", chipLabel: "天气预警", title: "大风蓝色预警信号", body: "气象台发布大风蓝色预警，预计未来6小时阵风可达7-8级"),
        .init(id: "didi_ride", chipLabel: "滴滴打车", title: "快车司机正在赶来接驾", body: "车牌沪A·D8821，距您约4分钟，前往虹桥火车站"),
    ]
}

/// 一条实验室样本记录（上游 NotificationLabEntry 的 iOS 子集：无 tier/extras/throttle，
/// 因为 iOS 不读取第三方通知，这几项没有数据源，不伪造）。
public struct NotificationLabEntry: Equatable, Sendable, Identifiable {
    public let id: Int
    public let capturedAt: Date
    public let sampleID: String
    public let chipLabel: String
    public let title: String
    public let bodyLength: Int
    public let isSimulated: Bool
}

/// 内存环形缓冲：零落盘、20 条上限、清空即丢（LocalNotificationLabBuffer.kt:24-131）。
public struct NotificationLabBuffer: Equatable, Sendable {
    public static let maxCapacity = 20
    public private(set) var entries: [NotificationLabEntry] = []
    private var nextID = 1

    public init() {}

    public mutating func record(sample: NotificationLabSample, at date: Date = Date(), isSimulated: Bool = true) {
        while entries.count >= Self.maxCapacity {
            entries.removeFirst()
        }
        entries.append(NotificationLabEntry(
            id: nextID,
            capturedAt: date,
            sampleID: sample.id,
            chipLabel: sample.chipLabel,
            title: sample.title,
            bodyLength: sample.body.count,
            isSimulated: isSimulated
        ))
        nextID += 1
    }

    public mutating func clear() {
        entries.removeAll()
    }

    /// 只含结构、长度与时间，零通知原文（对齐上游 :110-131「仅结构脱敏报告 · 零原文」）。
    public func schemaOnlyReport() -> String {
        guard !entries.isEmpty else { return "Companion Space · 本地通知实验室结构诊断（暂无样本）" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        var lines = ["=== Companion Space · 本地通知实验室（仅结构脱敏报告 · 零原文） ===", "样本数: \(entries.count) / \(Self.maxCapacity)"]
        for (index, item) in entries.enumerated() {
            lines.append("")
            lines.append("[#\(index + 1)] \(formatter.string(from: item.capturedAt)) | sample=\(item.sampleID) | sim=\(item.isSimulated)")
            lines.append("  lengths: titleLen=\(item.title.count), bodyLen=\(item.bodyLength)")
        }
        return lines.joined(separator: "\n")
    }
}

/// 实验室文案（逐字对齐上游 :124-309 的可移植部分）。
public enum NotificationLabCopy {
    public static let headerTitle = "本地通知实验室"
    public static let simulatorTitle = "一键离线模拟卡片（纯本机测试，不联网发送）"
    public static let emptyTitle = "等待真实通知或点击上方模拟卡片"
    public static let copyReportButton = "复制脱敏结构报告"
    public static let clearButton = "清空"
    public static let closeTitle = "关闭"
    public static let copiedNotice = "已复制结构诊断报告（仅含样本标识与长度，零原文内容）"

    public static func subtitle(count: Int) -> String {
        "仅本机内存缓存 \(count)/\(NotificationLabBuffer.maxCapacity) 条 · 关闭即清空零落盘"
    }
}

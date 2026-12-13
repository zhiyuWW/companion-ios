import Foundation

// MARK: - 首页「位置隐私透明预览面板」的本机数据投影（M49）
//
// 上游对照（只读 /tmp/companion_android）：feature/map/PrivacyPreviewPanel.kt（873 行）
// 把「共享开关 / 共享模式 / 定位权限 / 最近定位 / 谁能看到什么」集中成一屏透明预览。
// iOS 复刻时只取**本机真实可读**的部分，数据源是既有 M17 运行态（LocationShareController）
// + 系统权限状态 + Info.plist 后台定位声明；不新建状态源、不联网、不读服务端隐私字段。
//
// 拿不到的数据如实写「未接入」并说明缺哪一端，禁止编造（ADR-0004 §4 第 6 条）。
// 纯逻辑放这里（R4：不 import SwiftUI/UIKit/CoreLocation），UI 在
// CompanionApp/Home/PrivacyPreviewPanelView.swift。

/// 面板输入：一次渲染所需的全部本机状态（由 App 层从 LocationShareController 投影）。
public struct PrivacyPreviewInput: Equatable, Sendable {
    /// /status.paired（只有已配对才可能有伙伴看到位置）。
    public var isPaired: Bool
    /// 用户是否打开共享开关（持久化偏好，等价 Android locationSharingEnabled）。
    public var sharingEnabled: Bool
    /// 当前运行模式（off / foreground / backgroundLimited）。
    public var mode: LocationShareMode
    /// 系统定位权限三态（含 notDetermined / restricted）。
    public var authorization: CompanionLocationAuthorization
    /// Info.plist UIBackgroundModes 是否声明 location。
    public var backgroundAvailable: Bool
    /// 最近一次通过质量门的定位；nil = 从未取到。
    public var lastFix: CompanionLocationFix?
    /// 最近一次成功上报时间；nil = 从未上报。
    public var lastUploadAt: Date?
    /// 本会话累计上报次数。
    public var uploadCount: Int
    /// 最近一次停止原因（nil = 没有停止过 / 已恢复）。
    public var stopReason: LocationShareStopReason?
    /// 计算「多久以前」的基准时刻（注入以便单测）。
    public var now: Date

    public init(
        isPaired: Bool,
        sharingEnabled: Bool,
        mode: LocationShareMode,
        authorization: CompanionLocationAuthorization,
        backgroundAvailable: Bool,
        lastFix: CompanionLocationFix? = nil,
        lastUploadAt: Date? = nil,
        uploadCount: Int = 0,
        stopReason: LocationShareStopReason? = nil,
        now: Date = Date()
    ) {
        self.isPaired = isPaired
        self.sharingEnabled = sharingEnabled
        self.mode = mode
        self.authorization = authorization
        self.backgroundAvailable = backgroundAvailable
        self.lastFix = lastFix
        self.lastUploadAt = lastUploadAt
        self.uploadCount = uploadCount
        self.stopReason = stopReason
        self.now = now
    }
}

/// 一行数据的来源状态：本机真实值 / 本机没有这条数据（未接入）。
public enum PrivacyPreviewRowState: String, Sendable, Equatable {
    /// 本机真实数据。
    case live
    /// 没有数据源：值里写明缺什么，不冒充。
    case notAvailable
}

/// 面板一行（label + value + 来源状态）。
public struct PrivacyPreviewRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let value: String
    public let state: PrivacyPreviewRowState

    public init(id: String, label: String, value: String, state: PrivacyPreviewRowState) {
        self.id = id
        self.label = label
        self.value = value
        self.state = state
    }
}

/// 位置隐私透明预览的纯逻辑投影（字段顺序 = 上游 PrivacyPreviewPanel 的信息顺序）。
public enum PrivacyPreviewPanel {

    /// 顶部结论：一眼看清「谁能看到」。
    public static func headline(_ input: PrivacyPreviewInput) -> String {
        guard input.isPaired else {
            return "未配对：位置不会上传，也没有任何人能看到。"
        }
        if input.sharingEnabled && input.mode.isSharing {
            return "已配对 · 共享中：只有这位伙伴能看到你的位置。"
        }
        return "已配对 · 未共享：伙伴看不到你的位置。"
    }

    /// 六条本机可读字段 + 一条如实标注「未接入」的查看者字段。
    ///
    /// 顺序与上游面板一致：配对 → 开关 → 模式 → 权限 → 最近定位 → 最近上报 → 后台声明 →（停止原因）。
    public static func rows(_ input: PrivacyPreviewInput) -> [PrivacyPreviewRow] {
        var rows: [PrivacyPreviewRow] = [
            PrivacyPreviewRow(
                id: "pairing",
                label: "配对状态",
                value: input.isPaired
                    ? "已配对：只有这位伙伴能看到你的位置"
                    : "未配对：没有任何人能看到你的位置",
                state: .live
            ),
            PrivacyPreviewRow(
                id: "sharing",
                label: "共享开关",
                value: input.sharingEnabled ? "已开启" : "已关闭",
                state: .live
            ),
            PrivacyPreviewRow(
                id: "mode",
                label: "共享模式",
                value: input.mode.detail,
                state: .live
            ),
            PrivacyPreviewRow(
                id: "permission",
                label: "定位权限",
                value: permissionText(input.authorization),
                state: .live
            ),
            PrivacyPreviewRow(
                id: "lastFix",
                label: "最近一次定位",
                value: lastFixText(input),
                state: input.lastFix == nil ? .notAvailable : .live
            ),
            PrivacyPreviewRow(
                id: "lastUpload",
                label: "最近一次上报",
                value: lastUploadText(input),
                state: input.lastUploadAt == nil ? .notAvailable : .live
            ),
            PrivacyPreviewRow(
                id: "background",
                label: "后台定位声明",
                value: input.backgroundAvailable
                    ? "UIBackgroundModes 已声明 location：退到后台仍继续共享，系统顶部显示定位指示条"
                    : "未声明 UIBackgroundModes: location：退到后台即暂停共享",
                state: .live
            ),
            // 拿不到的数据源：网关没有「查看者」字段。写清缺哪一端，不用「暂未接入」糊过去。
            PrivacyPreviewRow(
                id: "viewers",
                label: "谁正在查看",
                value: "未接入：网关未下发查看者字段（需服务端 /map/api/state 增加查看者状态），当前不展示",
                state: .notAvailable
            ),
        ]
        if let stopReason = input.stopReason {
            rows.append(PrivacyPreviewRow(
                id: "stopReason",
                label: "最近一次停止原因",
                value: stopReason.message,
                state: .live
            ))
        }
        return rows
    }

    /// 「谁能看到什么」的如实说明（配对边界 + 可随时关 + 清空位置 + 后台声明 + 未接入字段）。
    public static func visibilityNotes(_ input: PrivacyPreviewInput) -> [String] {
        var notes: [String] = []
        if input.isPaired {
            notes.append("只有已配对的这位伙伴能在他的地图上看到你的位置；其他设备与第三方都看不到。")
        } else {
            notes.append("当前未配对：位置不会上传，也没有任何人能看到。")
        }
        notes.append("共享开关可随时关闭；关闭后立刻停止采样与上报，不需要注销或重新配对。")
        notes.append("已上传的云端位置可在「位置共享」页用「清空云端位置（隐藏行踪）」清除；本机停止 ≠ 云端已清空，以服务端回执为准。")
        if input.backgroundAvailable {
            notes.append("本机声明了后台定位：退到后台仍会上报，系统顶部会显示蓝色定位指示条。")
        } else {
            notes.append("本机未声明后台定位：切到后台即停止上报。")
        }
        notes.append("「谁正在查看你的位置」「查看历史」等字段网关当前不下发，本面板不展示、也不编造。")
        return notes
    }

    /// 权限三态的中文短句（长说明仍用 CompanionLocationAuthorization.statusMessage）。
    public static func permissionText(_ authorization: CompanionLocationAuthorization) -> String {
        switch authorization {
        case .notDetermined:
            return "未请求（第一次开启共享时会弹系统授权框）"
        case .restricted:
            return "受限（系统策略限制，应用内无法开启）"
        case .denied:
            return "已拒绝（需到 设置 > 隐私与安全性 > 定位服务 中允许）"
        case .authorizedWhenInUse:
            return "已允许「使用 App 期间」"
        case .authorizedAlways:
            return "已允许「始终」"
        case .unknown:
            return "未知（重新打开应用后再试）"
        }
    }

    /// 相对时间（中文）：刚刚 / N 分钟前 / N 小时前 / N 天前。
    public static func relativeTime(from date: Date, to now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if !seconds.isFinite || seconds < 0 { return "时间异常" }
        if seconds < 60 { return "刚刚" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600)) 小时前" }
        return "\(Int(seconds / 86_400)) 天前"
    }

    private static func lastFixText(_ input: PrivacyPreviewInput) -> String {
        guard let fix = input.lastFix else {
            return "尚未取到定位（开启共享并授权后才会采集）"
        }
        let accuracy = Int(fix.horizontalAccuracy.rounded())
        return relativeTime(from: fix.timestamp, to: input.now) + "（水平精度约 \(accuracy) 米）"
    }

    private static func lastUploadText(_ input: PrivacyPreviewInput) -> String {
        guard let uploadedAt = input.lastUploadAt else {
            return "尚未上报（服务端尚未收到本机位置）"
        }
        return relativeTime(from: uploadedAt, to: input.now) + "（本会话累计 \(input.uploadCount) 次）"
    }
}

import Foundation
import WidgetKit
import CompanionKit

/// App 侧小组件共享快照的唯一写入点（ADR-0005）。
///
/// 写入 `group.com.companion.space` 的 `UserDefaults`，然后请求刷新 Timeline。
/// App Group 不可用（免费 Apple ID / capability 未开）时**静默跳过**：不抛错、不伪造状态，
/// 扩展会读到 nil 并显示中性空态。
@MainActor
enum WidgetSharedStore {
    /// 共享容器；App Group 不可用时为 nil。
    static var defaults: UserDefaults? { UserDefaults(suiteName: WidgetSnapshot.appGroupID) }

    /// App Group 是否可用（诊断/测试用，UI 不展示伪造的成功态）。
    static var isAvailable: Bool { defaults != nil }

    /// 当前共享快照；损坏或版本不符返回 nil。
    static func snapshot() -> WidgetSnapshot? {
        guard let data = defaults?.data(forKey: WidgetSnapshot.defaultsKey) else { return nil }
        return WidgetSnapshot.decode(from: data)
    }

    /// /status 成功后发布配对态；保留已有地点/纪念日字段。
    ///
    /// 地点由紧随其后的 `publishPlaceName(_:)` 用本机 `saved_places` 真实值刷新；
    /// 纪念日 App 侧**无数据源**（docs/05 #9、docs/12），恒保留 nil，不编造。
    static func publishPairedState(paired: Bool, deviceName: String?, now: Date = Date()) {
        guard let defaults else { return }
        let previous = snapshot()
        let value = WidgetSnapshot(
            paired: paired,
            deviceName: deviceName,
            placeName: previous?.placeName,
            anniversaryTitle: previous?.anniversaryTitle,
            anniversaryDate: previous?.anniversaryDate,
            updatedAt: now
        )
        guard let data = value.encoded() else { return }
        defaults.set(data, forKey: WidgetSnapshot.defaultsKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 常用地点变更后刷新快照里的 `place_name`（ADR-0005：App 侧写入，扩展只读）。
    ///
    /// `placeName == nil` 表示本机**确实没有**常用地点 ⇒ 写 null，不编造；
    /// 已有的配对态 / 设备名 / 纪念日字段原样保留，`updated_at` 用本次写入时间。
    /// 没有既有快照时静默跳过（不在缺配对态时凭空造一份）。
    static func publishPlaceName(_ placeName: String?, now: Date = Date()) {
        guard let defaults, let previous = snapshot() else { return }
        let trimmed = placeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalized = trimmed.isEmpty ? nil : trimmed
        guard previous.placeName != normalized else { return }
        let value = WidgetSnapshot(
            paired: previous.paired,
            deviceName: previous.deviceName,
            placeName: normalized,
            anniversaryTitle: previous.anniversaryTitle,
            anniversaryDate: previous.anniversaryDate,
            updatedAt: now
        )
        guard let data = value.encoded() else { return }
        defaults.set(data, forKey: WidgetSnapshot.defaultsKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 纪念日变更后刷新快照里的 `anniversary_title` / `anniversary_date_iso`。
    ///
    /// 只写**显示用**字段：标题 + "YYYY-MM-DD" 日期；不写 emoji/备注/时间戳/位置/健康数据。
    /// 两个参数同时为 nil 表示本机确实没有纪念日 ⇒ 写 null（Widget 显示中性「本机无记录」空态），
    /// 不编造日期；没有既有快照时静默跳过（不在缺配对态时凭空造一份）。
    static func publishAnniversary(title: String?, dateISO: String?, now: Date = Date()) {
        guard let defaults, let previous = snapshot() else { return }
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedTitle = trimmedTitle.isEmpty ? nil : trimmedTitle
        let trimmedDate = dateISO?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedDate = trimmedDate.isEmpty ? nil : trimmedDate
        guard previous.anniversaryTitle != normalizedTitle || previous.anniversaryDateISO != normalizedDate else { return }
        let value = WidgetSnapshot(
            paired: previous.paired,
            deviceName: previous.deviceName,
            placeName: previous.placeName,
            anniversaryTitle: normalizedTitle,
            anniversaryDate: previous.anniversaryDate,
            anniversaryDateISO: normalizedDate,
            updatedAt: now
        )
        guard let data = value.encoded() else { return }
        defaults.set(data, forKey: WidgetSnapshot.defaultsKey)
        WidgetCenter.shared.reloadAllTimelines()
    }


    /// 发布双城/伙伴在场脱敏快照（仅城市/天气/状态/距离公里，不含坐标与令牌）。
    static func publishCompanionPresence(
        companionName: String?,
        companionCity: String?,
        companionWeather: String?,
        companionStatus: String?,
        userCity: String?,
        distanceKM: Double?,
        now: Date = Date()
    ) {
        guard let defaults, let previous = snapshot() else { return }
        let value = WidgetSnapshot(
            paired: previous.paired,
            deviceName: previous.deviceName,
            placeName: previous.placeName,
            anniversaryTitle: previous.anniversaryTitle,
            anniversaryDate: previous.anniversaryDate,
            anniversaryDateISO: previous.anniversaryDateISO,
            companionName: companionName ?? previous.companionName,
            companionCity: companionCity ?? previous.companionCity,
            companionWeather: companionWeather ?? previous.companionWeather,
            companionStatus: companionStatus ?? previous.companionStatus,
            userCity: userCity ?? previous.userCity,
            distanceKM: distanceKM ?? previous.distanceKM,
            updatedAt: now
        )
        guard let data = value.encoded() else { return }
        defaults.set(data, forKey: WidgetSnapshot.defaultsKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 退出配对后清空，避免桌面残留旧状态。
    static func clear() {
        guard let defaults else { return }
        defaults.removeObject(forKey: WidgetSnapshot.defaultsKey)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

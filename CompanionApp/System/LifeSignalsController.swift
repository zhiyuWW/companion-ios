import AVFoundation
import Foundation
import Observation
import UIKit
import CompanionKit

/// iOS 生活信号低能耗上报控制器（对接 7.5.10 `POST /device/life-signals`）。
///
/// 仅采集 iOS 系统公开允许的信号子集：电量、充电态、低电量模式、音频输出路由与蓝牙名称；
/// 通过 `LifeSignalsComposer.shouldUpload` 做 10 分钟（日间）/ 30 分钟（夜间或低电量）节流与签名去重，
/// 不常驻轮询、不耗电。
@MainActor
@Observable
final class LifeSignalsController {
    static let shared = LifeSignalsController()
    private static let enabledKey = "companion.lifeSignals.enabled.v1"
    private static let lastUploadedAtKey = "companion.lifeSignals.lastUploadedAt.v1"
    private static let lastSummaryKey = "companion.lifeSignals.lastSummary.v1"
    private static let activePresenceKey = "companion.lifeSignals.activePresence.v1"

    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
    }
    private(set) var lastUploadedAt: Date?
    private(set) var lastSummary: String = "尚未上报生活信号"
    /// 当前点亮的「此刻状态」（经 CEP v2 POST /device/life-signals 注入伴侣 Zone C 现场感）。
    private(set) var activePresence: ActiveUserPresence?
    private(set) var isUpdatingPresence: Bool = false
    private(set) var presenceFeedback: String?
    private var lastSignature: String?
    private var isUploading = false

    private init() {
        let defaults = UserDefaults.standard
        self.isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        let ts = defaults.double(forKey: Self.lastUploadedAtKey)
        if ts > 0 { self.lastUploadedAt = Date(timeIntervalSince1970: ts) }
        if let s = defaults.string(forKey: Self.lastSummaryKey), !s.isEmpty {
            self.lastSummary = s
        }
        if let raw = defaults.data(forKey: Self.activePresenceKey),
           let decoded = try? JSONDecoder().decode(ActiveUserPresence.self, from: raw),
           !decoded.isExpired() {
            self.activePresence = decoded
        } else {
            defaults.removeObject(forKey: Self.activePresenceKey)
        }
    }

    /// 清理已过期的本地此刻状态与对应灵动岛。
    func pruneExpiredPresenceIfNeeded() {
        guard let current = activePresence, current.isExpired() else { return }
        activePresence = nil
        UserDefaults.standard.removeObject(forKey: Self.activePresenceKey)
        LiveActivityCoordinator.shared.updateUserPresence(nil)
    }

    /// 一键点亮或切换「此刻状态」：通过 CEP v2 `POST /device/life-signals`（含 `removed_card_keys` 原子替换）
    /// 实时同步给伴侣，并在锁屏与灵动岛显示柔和倒计时。
    func activatePresence(
        _ preset: UserPresencePreset,
        customNote: String? = nil,
        companionName: String = "伙伴",
        config: GatewayConfig,
        tokenStore: any TokenStore
    ) async {
        pruneExpiredPresenceIfNeeded()
        // 再次点击当前已激活状态 => 立即撤销
        if activePresence?.preset == preset, (customNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await clearPresence(config: config, tokenStore: tokenStore)
            return
        }
        let previous = activePresence
        let now = Date()
        let next = ActiveUserPresence(preset: preset, customNote: customNote, startedAt: now)
        activePresence = next
        persistActivePresence(next)
        HapticEngine.shared.playSignature(.warmHeartbeat)
        LiveActivityCoordinator.shared.updateUserPresence(
            CompanionLiveActivitySnapshot.forPresence(companionName: companionName, active: next)
        )

        isUpdatingPresence = true
        defer { isUpdatingPresence = false }
        let input = captureSystemSnapshot(now: now)
        let sys = LifeSignalsComposer.buildBatch(from: input, now: now).systemContext
        let batch = PresenceLifeSignalBuilder.activateBatch(next, replacing: previous, systemContext: sys, now: now)
        let client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await tokenStore.read().accessToken }
        )
        do {
            let res = try await client.postDeviceLifeSignals(batch)
            if res.serverUnsupported == true {
                presenceFeedback = "仅本机记录（网关暂未启用生活信号）"
            } else {
                presenceFeedback = "已告诉她：\(preset.title)"
                record(at: now, summary: "此刻状态 · \(preset.title)")
            }
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            presenceFeedback = "暂未送达，本机已保留状态"
        }
    }

    /// 立即撤销「此刻状态」：发送 `removed_card_keys` 从 CEP v2 `LifeSignalBuffer` 即时移除，并关闭灵动岛。
    func clearPresence(config: GatewayConfig, tokenStore: any TokenStore) async {
        guard let current = activePresence else { return }
        activePresence = nil
        UserDefaults.standard.removeObject(forKey: Self.activePresenceKey)
        HapticEngine.shared.performMapStyle("light")
        LiveActivityCoordinator.shared.updateUserPresence(nil)

        isUpdatingPresence = true
        defer { isUpdatingPresence = false }
        let now = Date()
        let input = captureSystemSnapshot(now: now)
        let sys = LifeSignalsComposer.buildBatch(from: input, now: now).systemContext
        let batch = PresenceLifeSignalBuilder.clearBatch(removing: current.preset, systemContext: sys, now: now)
        let client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await tokenStore.read().accessToken }
        )
        do {
            _ = try await client.postDeviceLifeSignals(batch)
            presenceFeedback = "已结束「\(current.preset.title)」"
            record(at: now, summary: "已结束状态 · \(current.preset.title)")
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
        }
    }

    private func persistActivePresence(_ value: ActiveUserPresence) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: Self.activePresenceKey)
        }
    }

    /// 采集当前 iOS 系统状态并在通过节流/去重闸门后上报 `POST /device/life-signals`。
    func syncIfNeeded(config: GatewayConfig, tokenStore: any TokenStore, force: Bool = false) async {
        guard isEnabled, !isUploading else { return }
        guard let token = (await tokenStore.read()).accessToken, !token.isEmpty else { return }

        let now = Date()
        let input = captureSystemSnapshot(now: now)
        let signature = input.dedupSignature
        if !force {
            guard LifeSignalsComposer.shouldUpload(
                signature: signature,
                lastSignature: lastSignature,
                lastUploadedAt: lastUploadedAt,
                now: now,
                isLowPowerMode: input.isLowPowerMode,
                localHour: input.localHour
            ) else { return }
        }

        isUploading = true
        defer { isUploading = false }

        let batch = LifeSignalsComposer.buildBatch(from: input, now: now)
        let client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await tokenStore.read().accessToken }
        )
        do {
            let res = try await client.postDeviceLifeSignals(batch)
            lastSignature = signature
            if res.serverUnsupported == true {
                record(at: now, summary: "服务端未启用 /device/life-signals（已静默降级）")
            } else {
                let bat = input.batteryPercent.map { "\($0)%" } ?? "未知电量"
                let chg = input.isCharging ? "充电中" : "未充电"
                record(at: now, summary: "已上报（\(bat) · \(chg) · 音频 \(input.audioRoute)）")
            }
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
        }
    }

    private func captureSystemSnapshot(now: Date) -> LifeSignalsSnapshotInput {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let rawLevel = UIDevice.current.batteryLevel
        let batteryPercent: Int? = rawLevel >= 0 ? Int((rawLevel * 100).rounded()) : nil
        let bState = UIDevice.current.batteryState
        let isCharging = (bState == .charging || bState == .full)
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        var audioRoute = "speaker"
        var btName: String?
        var isCar = false
        if let first = outputs.first {
            switch first.portType {
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
                audioRoute = "bluetooth"
                btName = first.portName
            case .carAudio:
                audioRoute = "car"
                btName = first.portName
                isCar = true
            case .headphones, .usbAudio:
                audioRoute = "headphones"
            default:
                audioRoute = "speaker"
            }
        }
        let hour = Calendar.current.component(.hour, from: now)
        return LifeSignalsSnapshotInput(
            batteryPercent: batteryPercent,
            isCharging: isCharging,
            isLowPowerMode: lowPower,
            audioRoute: audioRoute,
            bluetoothDeviceName: btName,
            isCarBluetooth: isCar,
            localHour: hour
        )
    }

    private func record(at date: Date, summary: String) {
        lastUploadedAt = date
        lastSummary = summary
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: Self.lastUploadedAtKey)
        UserDefaults.standard.set(summary, forKey: Self.lastSummaryKey)
    }
}

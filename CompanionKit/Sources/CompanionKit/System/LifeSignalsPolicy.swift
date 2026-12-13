import Foundation

/// iOS 可合法读取的系统上下文快照（由 App 层 UIDevice/AVAudioSession/ProcessInfo 采集，R4 纯值）。
public struct LifeSignalsSnapshotInput: Equatable, Sendable {
    public let batteryPercent: Int?
    public let isCharging: Bool
    public let isLowPowerMode: Bool
    /// 音频输出路由："speaker" | "headphones" | "bluetooth" | "car"
    public let audioRoute: String
    public let bluetoothDeviceName: String?
    public let isCarBluetooth: Bool
    public let localHour: Int

    public init(
        batteryPercent: Int?,
        isCharging: Bool,
        isLowPowerMode: Bool,
        audioRoute: String,
        bluetoothDeviceName: String? = nil,
        isCarBluetooth: Bool = false,
        localHour: Int
    ) {
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.isLowPowerMode = isLowPowerMode
        self.audioRoute = audioRoute
        self.bluetoothDeviceName = bluetoothDeviceName
        self.isCarBluetooth = isCarBluetooth
        self.localHour = localHour
    }

    /// 粗粒度去重签名：电量按 10% 桶归并，避免每掉 1% 电就触发一次网络请求。
    public var dedupSignature: String {
        let bucket = batteryPercent.map { ($0 / 10) * 10 } ?? -1
        let lowAlert = (batteryPercent ?? 100) <= 20 && !isCharging
        return "\(bucket)|\(isCharging)|\(lowAlert)|\(isLowPowerMode)|\(audioRoute)|\(isCarBluetooth)"
    }
}

/// 生活信号构造与低能耗节流策略（对接 7.5.10 `POST /device/life-signals`）。
public enum LifeSignalsComposer {
    /// 常规日间最小上报间隔（10 分钟）。
    public static let dayIntervalSeconds: TimeInterval = 10 * 60
    /// 夜间或低电量模式最小上报间隔（30 分钟）。
    public static let quietIntervalSeconds: TimeInterval = 30 * 60

    public static func buildBatch(
        from input: LifeSignalsSnapshotInput,
        now: Date = Date()
    ) -> LifeSignalBatchRequest {
        let ts = now.timeIntervalSince1970
        let lowBattery = (input.batteryPercent ?? 100) <= 20 && !input.isCharging
        let sys = SystemContextSignalPayload(
            audioRoute: input.audioRoute,
            bluetoothDeviceName: input.bluetoothDeviceName,
            carBluetoothConnected: input.isCarBluetooth,
            drivingQuietShield: input.isCarBluetooth,
            batteryPercent: input.batteryPercent.map(Double.init),
            charging: input.isCharging,
            lowBatteryAlert: lowBattery,
            capturedAt: ts
        )
        var cards: [LifeSignalCardPayload] = []
        if lowBattery, let pct = input.batteryPercent {
            cards.append(
                LifeSignalCardPayload(
                    cardKey: "ios.battery.low",
                    kind: "battery",
                    category: "device",
                    stage: "low_battery",
                    summary: "手机电量偏低（\(pct)%），尚未充电",
                    isOngoing: true,
                    ttlSeconds: 1800,
                    capturedAt: ts
                )
            )
        }
        if input.isCarBluetooth {
            cards.append(
                LifeSignalCardPayload(
                    cardKey: "ios.audio.car",
                    kind: "commute",
                    category: "travel",
                    stage: "driving",
                    summary: "已连接车载蓝牙，可能在驾车途中",
                    isOngoing: true,
                    ttlSeconds: 1800,
                    capturedAt: ts
                )
            )
        }
        return LifeSignalBatchRequest(
            capturedAt: ts,
            detailLevel: "balanced",
            proactiveTravelMode: "minimal_quiet",
            cards: cards,
            removedCardKeys: [],
            systemContext: sys
        )
    }

    /// 仅当首次、签名发生有意义变化（如插拔充电/切换车载蓝牙/电量跨 10% 档），或距离上次上报超过节流间隔时才允许上传。
    public static func shouldUpload(
        signature: String,
        lastSignature: String?,
        lastUploadedAt: Date?,
        now: Date,
        isLowPowerMode: Bool,
        localHour: Int
    ) -> Bool {
        guard let lastUploadedAt else { return true }
        let isQuiet = isLowPowerMode || localHour >= 23 || localHour < 7
        let minInterval = isQuiet ? quietIntervalSeconds : dayIntervalSeconds
        let elapsed = now.timeIntervalSince(lastUploadedAt)
        if elapsed >= minInterval { return true }
        if let lastSignature, lastSignature != signature, elapsed >= 60 {
            return true
        }
        return false
    }
}

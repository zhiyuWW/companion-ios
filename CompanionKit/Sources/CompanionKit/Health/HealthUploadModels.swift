import Foundation

// MARK: - 健康快照上报（docs/13 §3；端点为 V2-only，7.5.7 上 404/405 静默降级）

/// 健康快照请求体。契约真源是 `docs/13-healthkit-bridge.md` §3（服务端尚未实现该端点）。
///
/// 字段一律显式 snake_case（R6）：不依赖 `.convertFromSnakeCase`，不猜服务端习惯。
public struct HealthSnapshotRequest: Encodable, Sendable, Equatable {
    /// 固定来源标识：插件契约白名单**只有** `healthkit`（其他值 422；docs/14 §3.1/§6.5）。
    /// M33 曾按 13 号文旧草案写 `apple_health`，M37 按契约订正（不是「客户端迁就服务端」，是契约真源）。
    public static let appleHealthSource = "healthkit"
    /// 契约版本常量（服务端只接受 1；docs/14 §3.1）。
    public static let contractSchemaVersion = 1
    /// 只上传最近 30 天（docs/13 §3「更早的由客户端不再上传」）。
    public static let maxDays = 30

    /// 幂等键：重放必须复用同一个值（Outbox 也用它作 idempotencyKey）。
    public let requestID: String
    /// 来源，固定 `healthkit`。
    public let source: String
    /// 契约版本，固定 `1`（编码为 `schema_version`）。
    public let schemaVersion: Int
    /// 抓取时刻（Unix 秒）；同一批重放保持不变（服务端单调守卫比较字段）。
    public let capturedAt: Int
    /// IANA 时区标识（如 `Asia/Shanghai`），服务端据此解释 `days[].date`。
    public let timezone: String
    /// 按日聚合后的数据，最新在前。
    public let days: [HealthSnapshotDay]

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case schemaVersion = "schema_version"
        case source
        case capturedAt = "captured_at"
        case timezone
        case days
    }

    public init(
        requestID: String,
        schemaVersion: Int = HealthSnapshotRequest.contractSchemaVersion,
        source: String = HealthSnapshotRequest.appleHealthSource,
        capturedAt: Int,
        timezone: String,
        days: [HealthSnapshotDay]
    ) {
        self.requestID = requestID
        self.schemaVersion = schemaVersion
        self.source = source
        self.capturedAt = capturedAt
        self.timezone = timezone
        self.days = days
    }
}

/// 一天的快照。缺失指标为 nil（编码时省略），不写 0 冒充「测量到 0」。
public struct HealthSnapshotDay: Encodable, Sendable, Equatable {
    /// 本地时区日期 `YYYY-MM-DD`。
    public let date: String
    public let sleep: HealthSnapshotSleep?
    public let restingHeartRate: Int?
    public let hrvSdnnMillis: Double?
    public let steps: Int?
    public let activeEnergyKcal: Double?
    public let workouts: [HealthSnapshotWorkout]

    enum CodingKeys: String, CodingKey {
        case date
        case sleep
        case restingHeartRate = "resting_hr"
        case hrvSdnnMillis = "hrv_sdnn_ms"
        case steps
        case activeEnergyKcal = "active_energy_kcal"
        case workouts
    }

    public init(
        date: String,
        sleep: HealthSnapshotSleep? = nil,
        restingHeartRate: Int? = nil,
        hrvSdnnMillis: Double? = nil,
        steps: Int? = nil,
        activeEnergyKcal: Double? = nil,
        workouts: [HealthSnapshotWorkout] = []
    ) {
        self.date = date
        self.sleep = sleep
        self.restingHeartRate = restingHeartRate
        self.hrvSdnnMillis = hrvSdnnMillis
        self.steps = steps
        self.activeEnergyKcal = activeEnergyKcal
        self.workouts = workouts
    }
}

/// 一夜睡眠（字段名见 docs/13 §3 示例）。
public struct HealthSnapshotSleep: Encodable, Sendable, Equatable {
    public let inBedMinute: Int
    public let asleepMinute: Int
    public let deepMinute: Int
    public let remMinute: Int
    public let awakeCount: Int
    /// 入睡时刻（Unix 秒）；无样本时省略。
    public let bedtime: Int?
    /// 醒来时刻（Unix 秒）；无样本时省略。
    public let waketime: Int?

    enum CodingKeys: String, CodingKey {
        case inBedMinute = "in_bed_min"
        case asleepMinute = "asleep_min"
        case deepMinute = "deep_min"
        case remMinute = "rem_min"
        case awakeCount = "awake_count"
        case bedtime
        case waketime
    }

    public init(
        inBedMinute: Int,
        asleepMinute: Int,
        deepMinute: Int,
        remMinute: Int,
        awakeCount: Int,
        bedtime: Int? = nil,
        waketime: Int? = nil
    ) {
        self.inBedMinute = inBedMinute
        self.asleepMinute = asleepMinute
        self.deepMinute = deepMinute
        self.remMinute = remMinute
        self.awakeCount = awakeCount
        self.bedtime = bedtime
        self.waketime = waketime
    }
}

/// 一条运动记录：契约要求 `duration_sec`（整数秒，1–86400），**不是**分钟（docs/14 §3.1/§6.5）。
public struct HealthSnapshotWorkout: Encodable, Sendable, Equatable {
    /// 时长合法区间（服务端越界即 422）。
    public static let minDurationSec = 1
    public static let maxDurationSec = 86_400
    /// 运动类型（`HealthWorkoutKind.rawValue`：running/walking/cycling/strength/other）。
    public let type: String
    /// 开始时刻（Unix 秒）。
    public let start: Int
    /// 时长（整数秒；由本地分钟聚合换算并夹取到 1–86400）。
    public let durationSec: Int
    public let energyKcal: Double?
    public let distanceMeter: Double?

    enum CodingKeys: String, CodingKey {
        case type
        case start
        case durationSec = "duration_sec"
        case energyKcal = "energy_kcal"
        case distanceMeter = "distance_m"
    }

    public init(type: String, start: Int, durationSec: Int, energyKcal: Double? = nil, distanceMeter: Double? = nil) {
        self.type = type
        self.start = start
        self.durationSec = Self.clampDurationSec(durationSec)
        self.energyKcal = energyKcal
        self.distanceMeter = distanceMeter
    }

    /// 夹取到契约合法区间：0 分钟的运动不能编码成 0 秒（越界 422），下限取 1 秒。
    public static func clampDurationSec(_ seconds: Int) -> Int {
        min(max(seconds, minDurationSec), maxDurationSec)
    }
}

/// 快照响应（信封 `{ok, data}`；形状以插件 `fixtures/apple_health/responses/*.json` 为准，M37 订正）。
///
/// `days_rejected` 是**对象数组**（`date` + `reason`，枚举见 docs/14 §2.6），
/// `deduplicated` 是**布尔**（不是计数）。M33 的 `days_rejected: Int?` / `deduplicated: Int?`
/// 与契约不符，会导致真实回包整体解码失败（fixture 基线 `success-7days.json` 即可复现）。
/// 全部字段 `decodeIfPresent`：服务端演进新增/缺省字段不得当失败。
public struct HealthSnapshotResponse: Decodable, Sendable, Equatable {
    public let accepted: Bool?
    public let daysWritten: Int?
    public let daysRejected: [HealthSnapshotRejectedDay]?
    public let deduplicated: Bool?
    public let receivedAt: Int?

    enum CodingKeys: String, CodingKey {
        case accepted
        case daysWritten = "days_written"
        case daysRejected = "days_rejected"
        case deduplicated
        case receivedAt = "received_at"
    }

    public init(
        accepted: Bool? = nil,
        daysWritten: Int? = nil,
        daysRejected: [HealthSnapshotRejectedDay]? = nil,
        deduplicated: Bool? = nil,
        receivedAt: Int? = nil
    ) {
        self.accepted = accepted
        self.daysWritten = daysWritten
        self.daysRejected = daysRejected
        self.deduplicated = deduplicated
        self.receivedAt = receivedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accepted = try container.decodeIfPresent(Bool.self, forKey: .accepted)
        daysWritten = try container.decodeIfPresent(Int.self, forKey: .daysWritten)
        daysRejected = try container.decodeIfPresent([HealthSnapshotRejectedDay].self, forKey: .daysRejected)
        deduplicated = try container.decodeIfPresent(Bool.self, forKey: .deduplicated)
        receivedAt = try container.decodeIfPresent(Int.self, forKey: .receivedAt)
    }
}

/// 被拒的一天（部分天被拒仍是 HTTP 200 + `accepted:true`；全被拒也是 200 + `accepted:false`，
/// 都属「已收讫、不重试」——docs/14 §2.6）。
public struct HealthSnapshotRejectedDay: Decodable, Sendable, Equatable {
    /// 本地日 `YYYY-MM-DD`。
    public let date: String
    /// 原因：invalid_date / date_out_of_range / no_metrics / stale_captured_at / invalid_workout。
    public let reason: String

    enum CodingKeys: String, CodingKey { case date, reason }
}

// MARK: - 本地聚合结果 → 请求体

/// 由 M23a 的 `HealthDay`（同一份跨夜睡眠规则）构造请求体：裁剪、排序、日期格式、时区都在此一处。
public enum HealthSnapshotBuilder {
    /// 构造请求体：只保留 `hasAnyMetric` 的天、按日期倒序、最多 30 天、同一天只留一条。
    public static func build(
        days: [HealthDay],
        requestID: String = UUID().uuidString,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> HealthSnapshotRequest {
        var seen = Set<String>()
        var rows: [HealthSnapshotDay] = []
        for day in days.sorted(by: { $0.date > $1.date }) where day.hasAnyMetric {
            let date = dayString(day.date, timeZone: timeZone)
            guard seen.insert(date).inserted else { continue }
            rows.append(row(for: day, date: date))
            if rows.count >= HealthSnapshotRequest.maxDays { break }
        }
        return HealthSnapshotRequest(
            requestID: requestID,
            capturedAt: Int(now.timeIntervalSince1970),
            timezone: timeZone.identifier,
            days: rows
        )
    }

    /// 单个 `HealthDay` → 快照行（公开给测试与页面预览用）。
    public static func row(for day: HealthDay, date: String) -> HealthSnapshotDay {
        HealthSnapshotDay(
            date: date,
            sleep: day.sleep.map { sleep in
                HealthSnapshotSleep(
                    inBedMinute: sleep.inBedMinute,
                    asleepMinute: sleep.asleepMinute,
                    deepMinute: sleep.deepMinute,
                    remMinute: sleep.remMinute,
                    awakeCount: sleep.awakeCount,
                    bedtime: sleep.bedtime.map { Int($0.timeIntervalSince1970) },
                    waketime: sleep.waketime.map { Int($0.timeIntervalSince1970) }
                )
            },
            restingHeartRate: day.restingHeartRate,
            hrvSdnnMillis: day.hrvSdnnMillis,
            steps: day.steps,
            activeEnergyKcal: day.activeEnergyKcal,
            workouts: day.workouts.map { workout in
                HealthSnapshotWorkout(
                    type: workout.kind.rawValue,
                    start: Int(workout.start.timeIntervalSince1970),
                    durationSec: HealthSnapshotWorkout.clampDurationSec(workout.durationMinute * 60),
                    energyKcal: workout.energyKcal,
                    distanceMeter: workout.distanceMeter
                )
            }
        )
    }

    /// 本地时区 `YYYY-MM-DD`（服务端按该字符串 + timezone 归日）。
    public static func dayString(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

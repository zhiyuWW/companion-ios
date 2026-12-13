import Foundation

// 迁移自上游（只读参考）core/location/LocationTrailDeduplicator.kt：
//  - MERGE_DISTANCE_METERS = 30.0（:24）、MERGE_WINDOW_MS = 10min（:25）
//  - normalizeLabel（:27-28）、shouldMergeIntoLatest（:30-65，同本地自然日 + <30m + 同一非空标签 + <=10min）
//  - 最大点数：上游去重器本身无上限；iOS 侧沿用 user_trail 契约 <=120 点
//    （CompanionKit/Map/MapPanelLiveData.swift:427-432 引上游 user_device_sync.py:665）。

/// 轨迹点（经纬度 + 精度 + 显示标签 + 秒级时间戳）。
public struct TrailPoint: Sendable, Equatable {
    public var latitude: Double
    public var longitude: Double
    public var accuracyMeters: Double
    public var label: String
    public var recordedAtSeconds: Double
    /// 同一停留段首次记录时间；未合并过的点为 nil。
    public var firstRecordedAtSeconds: Double?

    public init(latitude: Double, longitude: Double, accuracyMeters: Double = 10,
                label: String, recordedAtSeconds: Double,
                firstRecordedAtSeconds: Double? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyMeters = accuracyMeters
        self.label = label
        self.recordedAtSeconds = recordedAtSeconds
        self.firstRecordedAtSeconds = firstRecordedAtSeconds
    }

    /// 有效停留起点（上游 :85：firstRecordedAtMs 落在 (0, recordedAtMs] 才采用）。
    public var effectiveSpanStartSeconds: Double {
        if let first = firstRecordedAtSeconds,
           first > 0, first <= recordedAtSeconds {
            return first
        }
        return recordedAtSeconds
    }
}

/// 轨迹去重器（纯函数 / 纯值类型，时间由调用方传入秒级时间戳）。
public enum LocationTrailDeduplicator {
    /// 上游 :24。
    public static let mergeDistanceMeters = 30.0
    /// 上游 :25（10 分钟，毫秒换算为秒）。
    public static let mergeWindowSeconds = 10.0 * 60.0
    /// 上游去重器无点数上限；iOS user_trail 契约 <=120 点。
    public static let maxPoints = 120

    /// 上游 :27-28：trim 后把连续空白折叠成单个空格。
    public static func normalizeLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// 本地自然日索引（纯函数，避免依赖时区数据库/Date()）：epoch 秒 + 时区偏移 -> 天序号。
    public static func localDayIndex(timestampSeconds: Double,
                                     utcOffsetSeconds: Double) -> Int {
        Int(floor((timestampSeconds + utcOffsetSeconds) / 86_400.0))
    }

    /// 上游 :38-65：新点是否应并入最新点（延长停留段）而非入库成新行。
    public static func shouldMergeIntoLatest(
        latest: TrailPoint?,
        newLatitude: Double,
        newLongitude: Double,
        newLabel: String,
        newTimestampSeconds: Double,
        utcOffsetSeconds: Double = 0
    ) -> Bool {
        guard let latest else { return false }
        let prevDay = localDayIndex(timestampSeconds: latest.recordedAtSeconds,
                                    utcOffsetSeconds: utcOffsetSeconds)
        let newDay = localDayIndex(timestampSeconds: newTimestampSeconds,
                                   utcOffsetSeconds: utcOffsetSeconds)
        if prevDay != newDay { return false }

        let timeDelta = abs(newTimestampSeconds - latest.recordedAtSeconds)
        if timeDelta > mergeWindowSeconds { return false }

        let prevNorm = normalizeLabel(latest.label)
        let newNorm = normalizeLabel(newLabel)
        if prevNorm.isEmpty || prevNorm != newNorm { return false }

        let distM = GeoDistance.meters(latest.latitude, latest.longitude,
                                       newLatitude, newLongitude)
        return distM < mergeDistanceMeters
    }

    /// 把一点追加进轨迹：可合并则延长最新点，否则新增；超出上限时丢最旧点。
    public static func append(_ point: TrailPoint, to trail: [TrailPoint],
                              utcOffsetSeconds: Double = 0) -> [TrailPoint] {
        var updated = trail
        if let last = updated.last,
           shouldMergeIntoLatest(latest: last,
                                 newLatitude: point.latitude,
                                 newLongitude: point.longitude,
                                 newLabel: point.label,
                                 newTimestampSeconds: point.recordedAtSeconds,
                                 utcOffsetSeconds: utcOffsetSeconds) {
            var merged = point
            merged.firstRecordedAtSeconds = last.effectiveSpanStartSeconds
            updated[updated.count - 1] = merged
        } else {
            updated.append(point)
        }
        if updated.count > maxPoints {
            updated.removeFirst(updated.count - maxPoints)
        }
        return updated
    }

    /// 批量去重（按时间先后顺序），并裁剪到上限（保留最近 maxPoints 点）。
    public static func deduplicate(_ points: [TrailPoint],
                                   utcOffsetSeconds: Double = 0) -> [TrailPoint] {
        var result: [TrailPoint] = []
        for point in points {
            result = append(point, to: result, utcOffsetSeconds: utcOffsetSeconds)
        }
        return result
    }
}

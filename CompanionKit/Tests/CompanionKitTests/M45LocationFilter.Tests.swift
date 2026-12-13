import Testing
import Foundation
@testable import CompanionKit

private func eastMeters(fromLat: Double, fromLon: Double, toLat: Double, toLon: Double) -> Double {
    (toLon - fromLon) * 111_320.0 * cos(fromLat * Double.pi / 180.0)
}

private func pointAt(baseLat: Double, baseLon: Double,
                     east: Double, north: Double) -> (lat: Double, lon: Double) {
    let lat = baseLat + north / 111_320.0
    let lon = baseLon + east / (111_320.0 * cos(baseLat * Double.pi / 180.0))
    return (lat, lon)
}

@Suite("M45 位置滤波（LocationKalmanFilter）")
struct LocationKalmanFilterTests {
    private let baseLat = 0.0
    private let baseLon = 0.0

    @Test("首个定位直接锚定并六位小数取整（上游 :124-138）")
    func firstFixResets() {
        var filter = LocationKalmanFilter()
        let fix = LocationFix(latitude: 0.12345678, longitude: 0.87654321,
                              accuracyMeters: 8, timestampSeconds: 1_000)
        let out = filter.process(fix)
        #expect(out.wasReset)
        #expect(!out.rejectedAsOutlier)
        #expect(out.latitude == 0.123457)
        #expect(out.longitude == 0.876543)
        #expect(out.accuracyMeters == 8)
        #expect(out.timestampSeconds == 1_000)
    }

    @Test("默认参数与上游常量逐值一致（:411-431）")
    func constantsMatchUpstream() {
        let config = LocationKalmanFilter.Configuration.defaultConfiguration
        #expect(config.processAccelSigmaMps2 == 0.6)
        #expect(config.mahalanobisGateSigma == 4.5)
        #expect(config.minOutlierJumpMeters == 40.0)
        #expect(config.maxGapSeconds == 120.0)
        #expect(config.relocationConfirmRadiusMeters == 150.0)
        #expect(LocationFilterTuning.metersPerDegreeLatitude == 111_320.0)
        #expect(LocationFilterTuning.minAccuracyMeters == 2.0)
        #expect(LocationFilterTuning.maxAccuracyMeters == 150.0)
        #expect(LocationFilterTuning.indoorNoiseMultiplier == 3.5)
        #expect(LocationFilterTuning.overlapKOutdoor == 0.65)
        #expect(LocationFilterTuning.overlapKIndoor == 0.85)
        #expect(LocationFilterTuning.recenterDistanceMeters == 5_000.0)
    }

    @Test("静止抖动收敛到中心，不发散（±8m 东向抖动被平滑）")
    func stationaryJitterConverges() {
        var filter = LocationKalmanFilter()
        var maxEastAfterWarmup = 0.0
        var lastAccuracy = 0.0
        for index in 0..<60 {
            let east = index % 2 == 0 ? 8.0 : -8.0
            let north = index % 3 == 0 ? 5.0 : -5.0
            let p = pointAt(baseLat: baseLat, baseLon: baseLon, east: east, north: north)
            let out = filter.process(LocationFix(
                latitude: p.lat, longitude: p.lon, accuracyMeters: 10,
                timestampSeconds: Double(index)))
            lastAccuracy = out.accuracyMeters
            if index >= 20 {
                let outEast = eastMeters(fromLat: baseLat, fromLon: baseLon,
                                         toLat: out.latitude, toLon: out.longitude)
                maxEastAfterWarmup = max(maxEastAfterWarmup, abs(outEast))
            }
        }
        // 直通实现会输出 ±8m；平滑后应明显更小且不发散。
        #expect(maxEastAfterWarmup < 7.0)
        #expect(lastAccuracy >= 1.5 && lastAccuracy <= 10.0)
    }

    @Test("匀速直线运动滞后有界且速度取上报值")
    func constantVelocityLagBounded() {
        var filter = LocationKalmanFilter()
        var finalOut: FilteredLocationFix?
        var previousEast = -1.0
        var monotonic = true
        for index in 0..<20 {
            let p = pointAt(baseLat: baseLat, baseLon: baseLon,
                            east: 3.0 * Double(index), north: 0)
            let out = filter.process(LocationFix(
                latitude: p.lat, longitude: p.lon, accuracyMeters: 5,
                timestampSeconds: Double(index), reportedSpeedMps: 3))
            let outEast = eastMeters(fromLat: baseLat, fromLon: baseLon,
                                     toLat: out.latitude, toLon: out.longitude)
            if outEast < previousEast { monotonic = false }
            previousEast = outEast
            finalOut = out
        }
        let truthEast = 3.0 * 19.0
        let outEast = eastMeters(fromLat: baseLat, fromLon: baseLon,
                                 toLat: finalOut!.latitude, toLon: finalOut!.longitude)
        #expect(outEast <= truthEast)
        #expect(truthEast - outEast < 20.0)
        #expect(monotonic)
        #expect(finalOut!.speedMps == 3)
        // 直通实现精度恒为 5；滤波后协方差应显著收缩。
        #expect(finalOut!.accuracyMeters < 4.5)
    }

    @Test("异常跳点被抑制，连续两点一致才重锚（:238-288）")
    func outlierSpikeSuppressed() {
        var filter = LocationKalmanFilter()
        for index in 0..<10 {
            _ = filter.process(LocationFix(
                latitude: baseLat, longitude: baseLon, accuracyMeters: 5,
                timestampSeconds: Double(index)))
        }
        let jump = pointAt(baseLat: baseLat, baseLon: baseLon, east: 500, north: 0)
        let rejected = filter.process(LocationFix(
            latitude: jump.lat, longitude: jump.lon, accuracyMeters: 5,
            timestampSeconds: 10))
        #expect(rejected.rejectedAsOutlier)
        #expect(rejected.mahalanobisDistance > 4.5)
        let keptEast = eastMeters(fromLat: baseLat, fromLon: baseLon,
                                  toLat: rejected.latitude, toLon: rejected.longitude)
        #expect(abs(keptEast) < 30.0)

        let confirmed = filter.process(LocationFix(
            latitude: jump.lat, longitude: jump.lon, accuracyMeters: 5,
            timestampSeconds: 11))
        #expect(confirmed.wasReset)
        #expect(!confirmed.rejectedAsOutlier)
        let newEast = eastMeters(fromLat: baseLat, fromLon: baseLon,
                                 toLat: confirmed.latitude, toLon: confirmed.longitude)
        #expect(abs(newEast - 500.0) < 1.0)
    }

    @Test("两次不一致的异常点不触发重锚")
    func inconsistentOutliersStayRejected() {
        var filter = LocationKalmanFilter()
        for index in 0..<10 {
            _ = filter.process(LocationFix(
                latitude: baseLat, longitude: baseLon, accuracyMeters: 5,
                timestampSeconds: Double(index)))
        }
        let first = pointAt(baseLat: baseLat, baseLon: baseLon, east: 500, north: 0)
        let second = pointAt(baseLat: baseLat, baseLon: baseLon, east: 0, north: 400)
        let a = filter.process(LocationFix(latitude: first.lat, longitude: first.lon,
                                           accuracyMeters: 5, timestampSeconds: 10))
        let b = filter.process(LocationFix(latitude: second.lat, longitude: second.lon,
                                           accuracyMeters: 5, timestampSeconds: 11))
        #expect(a.rejectedAsOutlier)
        #expect(b.rejectedAsOutlier)
        #expect(!b.wasReset)
    }

    @Test("精度极差（500m）夹到 150，极小精度（0.01m）夹到 2（:413-415）")
    func poorAccuracyClamped() {
        var worst = LocationKalmanFilter()
        let worstOut = worst.process(LocationFix(
            latitude: baseLat, longitude: baseLon, accuracyMeters: 500,
            timestampSeconds: 0))
        #expect(worstOut.accuracyMeters == 150)

        var best = LocationKalmanFilter()
        let bestOut = best.process(LocationFix(
            latitude: baseLat, longitude: baseLon, accuracyMeters: 0.01,
            timestampSeconds: 0))
        #expect(bestOut.accuracyMeters == 2)
    }

    @Test("时间间隔超过 maxGap 强制重锚（:140-155）")
    func gapForcesReset() {
        var filter = LocationKalmanFilter()
        _ = filter.process(LocationFix(latitude: baseLat, longitude: baseLon,
                                       accuracyMeters: 5, timestampSeconds: 0))
        let next = pointAt(baseLat: baseLat, baseLon: baseLon, east: 300, north: 0)
        let out = filter.process(LocationFix(latitude: next.lat, longitude: next.lon,
                                             accuracyMeters: 5, timestampSeconds: 200))
        #expect(out.wasReset)
        let outEast = eastMeters(fromLat: baseLat, fromLon: baseLon,
                                 toLat: out.latitude, toLon: out.longitude)
        #expect(abs(outEast - 300.0) < 1.0)
    }

    @Test("forceReset 旁路滤波并清空状态")
    func forceResetBypasses() {
        var filter = LocationKalmanFilter()
        _ = filter.process(LocationFix(latitude: baseLat, longitude: baseLon,
                                       accuracyMeters: 5, timestampSeconds: 0))
        let p = pointAt(baseLat: baseLat, baseLon: baseLon, east: 100, north: 0)
        let out = filter.process(LocationFix(
            latitude: p.lat, longitude: p.lon, accuracyMeters: 5,
            timestampSeconds: 1, forceReset: true))
        #expect(out.wasReset)
        let outEast = eastMeters(fromLat: baseLat, fromLon: baseLon,
                                 toLat: out.latitude, toLon: out.longitude)
        #expect(abs(outEast - 100.0) < 1.0)
    }

    @Test("室内弱信号/惯性静止时速度恒为 0（:122, :340-346）")
    func weakAndStationaryZeroSpeed() {
        var weak = LocationKalmanFilter()
        let weakOut = weak.process(LocationFix(
            latitude: baseLat, longitude: baseLon, accuracyMeters: 30,
            timestampSeconds: 0, reportedSpeedMps: 3, indoorWeak: true))
        #expect(weakOut.speedMps == 0)

        var stationary = LocationKalmanFilter()
        for index in 0..<10 {
            _ = stationary.process(LocationFix(
                latitude: baseLat, longitude: baseLon, accuracyMeters: 5,
                timestampSeconds: Double(index)))
        }
        let jitter = pointAt(baseLat: baseLat, baseLon: baseLon, east: 3, north: 0)
        let locked = stationary.process(LocationFix(
            latitude: jitter.lat, longitude: jitter.lon, accuracyMeters: 5,
            timestampSeconds: 10, reportedSpeedMps: 1, inertialStationary: true))
        #expect(locked.speedMps == 0)
        #expect(locked.stationaryAnchorLocked)
        #expect(!locked.rejectedAsOutlier)
    }

    @Test("reset 后下一次定位重新走重锚分支")
    func resetClearsState() {
        var filter = LocationKalmanFilter()
        _ = filter.process(LocationFix(latitude: baseLat, longitude: baseLon,
                                       accuracyMeters: 5, timestampSeconds: 0))
        filter.reset()
        let again = filter.process(LocationFix(latitude: baseLat, longitude: baseLon,
                                               accuracyMeters: 5, timestampSeconds: 1))
        #expect(again.wasReset)
    }
}

@Suite("M45 轨迹去重（LocationTrailDeduplicator）")
struct LocationTrailDeduplicatorTests {
    private func point(east: Double, north: Double = 0, label: String = "家门口",
                       at seconds: Double) -> TrailPoint {
        TrailPoint(latitude: north / 111_320.0, longitude: east / 111_320.0,
                   label: label, recordedAtSeconds: seconds)
    }

    @Test("30m 内、10 分钟内、同标签同自然日 -> 合并（上游 :24-25,38-65）")
    func mergesNearbySameStay() {
        let latest = point(east: 0, at: 1_000)
        let close = point(east: 20, at: 1_300)
        #expect(LocationTrailDeduplicator.shouldMergeIntoLatest(
            latest: latest, newLatitude: close.latitude, newLongitude: close.longitude,
            newLabel: close.label, newTimestampSeconds: close.recordedAtSeconds))
    }

    @Test("超过 30m 不合并（最小间距）")
    func rejectsTooFar() {
        let latest = point(east: 0, at: 1_000)
        let far = point(east: 35, at: 1_300)
        #expect(!LocationTrailDeduplicator.shouldMergeIntoLatest(
            latest: latest, newLatitude: far.latitude, newLongitude: far.longitude,
            newLabel: far.label, newTimestampSeconds: far.recordedAtSeconds))
    }

    @Test("超过 10 分钟不合并（最小时间间隔）")
    func rejectsTooLate() {
        let latest = point(east: 0, at: 1_000)
        let late = point(east: 5, at: 1_000 + 661)
        #expect(!LocationTrailDeduplicator.shouldMergeIntoLatest(
            latest: latest, newLatitude: late.latitude, newLongitude: late.longitude,
            newLabel: late.label, newTimestampSeconds: late.recordedAtSeconds))
    }

    @Test("跨本地自然日不合并；标签空白归一后相同则合并")
    func dayAndLabelRules() {
        let latest = point(east: 0, label: " 家  门口 ", at: 86_300)
        let sameDay = point(east: 5, label: "家 门口", at: 86_500)
        #expect(!LocationTrailDeduplicator.shouldMergeIntoLatest(
            latest: latest, newLatitude: sameDay.latitude, newLongitude: sameDay.longitude,
            newLabel: sameDay.label, newTimestampSeconds: sameDay.recordedAtSeconds))
        let sameDayEarlier = point(east: 5, label: "家 门口", at: 86_100)
        #expect(LocationTrailDeduplicator.shouldMergeIntoLatest(
            latest: latest, newLatitude: sameDayEarlier.latitude,
            newLongitude: sameDayEarlier.longitude, newLabel: sameDayEarlier.label,
            newTimestampSeconds: sameDayEarlier.recordedAtSeconds))
    }

    @Test("不同标签、空白标签都不合并")
    func labelMismatch() {
        let latest = point(east: 0, label: "咖啡馆", at: 1_000)
        #expect(!LocationTrailDeduplicator.shouldMergeIntoLatest(
            latest: latest, newLatitude: 0, newLongitude: 0.00001,
            newLabel: "图书馆", newTimestampSeconds: 1_100))
        let blank = point(east: 0, label: "   ", at: 1_000)
        #expect(!LocationTrailDeduplicator.shouldMergeIntoLatest(
            latest: blank, newLatitude: 0, newLongitude: 0.00001,
            newLabel: "  ", newTimestampSeconds: 1_100))
        #expect(LocationTrailDeduplicator.normalizeLabel("  a   b  ") == "a b")
    }

    @Test("append 合并后延长停留段并保留起点")
    func appendMergesSpan() {
        let first = point(east: 0, at: 1_000)
        let second = point(east: 10, at: 1_200)
        var trail = LocationTrailDeduplicator.append(first, to: [])
        trail = LocationTrailDeduplicator.append(second, to: trail)
        #expect(trail.count == 1)
        #expect(trail[0].recordedAtSeconds == 1_200)
        #expect(trail[0].effectiveSpanStartSeconds == 1_000)
    }

    @Test("过密点降频：5s 一个的 20 个近距离点收敛成 1 个")
    func densePointsCollapse() {
        var points: [TrailPoint] = []
        for index in 0..<20 {
            points.append(point(east: Double(index) * 3, at: 1_000 + Double(index) * 5))
        }
        let deduped = LocationTrailDeduplicator.deduplicate(points)
        #expect(deduped.count == 1)
        #expect(deduped[0].recordedAtSeconds == 1_095)
    }

    @Test("超出上限裁剪最旧点，保留最近 120 点")
    func capsToMaxPoints() {
        var points: [TrailPoint] = []
        for index in 0..<130 {
            points.append(point(east: Double(index) * 100, at: Double(index)))
        }
        let deduped = LocationTrailDeduplicator.deduplicate(points)
        #expect(LocationTrailDeduplicator.maxPoints == 120)
        #expect(deduped.count == 120)
        #expect(deduped.first?.recordedAtSeconds == 10)
        #expect(deduped.last?.recordedAtSeconds == 129)
    }

    @Test("距离够近但超过 10 分钟 -> 保留为新点（时间窗优先）")
    func closeButTooLateKept() {
        let first = point(east: 0, at: 1_000)
        let later = point(east: 5, at: 1_700)
        let trail = LocationTrailDeduplicator.deduplicate([first, later])
        #expect(trail.count == 2)
    }

    @Test("本地自然日索引随时区偏移平移")
    func localDayIndex() {
        #expect(LocationTrailDeduplicator.localDayIndex(timestampSeconds: 86_399,
                                                       utcOffsetSeconds: 0) == 0)
        #expect(LocationTrailDeduplicator.localDayIndex(timestampSeconds: 86_400,
                                                       utcOffsetSeconds: 0) == 1)
        #expect(LocationTrailDeduplicator.localDayIndex(timestampSeconds: 86_399,
                                                       utcOffsetSeconds: 3_600) == 1)
    }
}

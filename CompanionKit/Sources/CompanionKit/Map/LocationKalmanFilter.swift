import Foundation

// 迁移自上游（只读参考）core/location/LocationKalmanFilter.kt：
//  输出模型 :12-23；构造参数/默认值 :36-49, :427-431；重置 :81-104；
//  主流程 :106-360；异常门限 :228-288；锚点质心 :362-373；重锚 :375-403；
//  常量 :411-432；Haversine 距离见 CoordinateSystemDetector.kt:464-479。
// 纯计算：不 import CoreLocation、不读 Date()；时间单位一律「秒」（上游为毫秒，已换算）。

/// 单次原始定位（纯值类型，时间单位秒）。
public struct LocationFix: Sendable, Equatable {
    public var latitude: Double
    public var longitude: Double
    /// 水平精度（1σ，米）。
    public var accuracyMeters: Double
    /// 单调递增的定位时间戳（秒）。
    public var timestampSeconds: Double
    public var reportedSpeedMps: Double
    public var forceReset: Bool
    public var indoorWeak: Bool
    public var inertialStationary: Bool

    public init(
        latitude: Double,
        longitude: Double,
        accuracyMeters: Double,
        timestampSeconds: Double,
        reportedSpeedMps: Double = 0,
        forceReset: Bool = false,
        indoorWeak: Bool = false,
        inertialStationary: Bool = false
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyMeters = accuracyMeters
        self.timestampSeconds = timestampSeconds
        self.reportedSpeedMps = reportedSpeedMps
        self.forceReset = forceReset
        self.indoorWeak = indoorWeak
        self.inertialStationary = inertialStationary
    }
}

/// 滤波输出，字段与上游 KalmanFilteredFix 一一对应（时间单位秒）。
public struct FilteredLocationFix: Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double
    public let accuracyMeters: Double
    public let speedMps: Double
    public let timestampSeconds: Double
    public let rejectedAsOutlier: Bool
    public let mahalanobisDistance: Double
    public let wasReset: Bool
    public let effectiveDisplacementMeters: Double
    public let stationaryAnchorLocked: Bool

    public init(
        latitude: Double, longitude: Double, accuracyMeters: Double, speedMps: Double,
        timestampSeconds: Double, rejectedAsOutlier: Bool, mahalanobisDistance: Double,
        wasReset: Bool, effectiveDisplacementMeters: Double, stationaryAnchorLocked: Bool
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyMeters = accuracyMeters
        self.speedMps = speedMps
        self.timestampSeconds = timestampSeconds
        self.rejectedAsOutlier = rejectedAsOutlier
        self.mahalanobisDistance = mahalanobisDistance
        self.wasReset = wasReset
        self.effectiveDisplacementMeters = effectiveDisplacementMeters
        self.stationaryAnchorLocked = stationaryAnchorLocked
    }
}

/// 上游 companion object 常量（LocationKalmanFilter.kt:411-432），逐值抄录。
public enum LocationFilterTuning {
    public static let metersPerDegreeLatitude = 111_320.0          // :412
    public static let minAccuracyMeters = 2.0                       // :413
    public static let minIndoorAccuracyMeters = 5.0                 // :414
    public static let maxAccuracyMeters = 150.0                     // :415
    public static let maxEffectiveSigmaMeters = 525.0               // :416
    public static let minVarianceM2 = 1.0                           // :417
    public static let minVelocityVariance = 0.05                    // :418
    public static let initialVelocityVariance = 4.0                 // :419
    public static let recenterDistanceMeters = 5_000.0              // :420
    public static let overlapKOutdoor = 0.65                        // :422
    public static let overlapKIndoor = 0.85                         // :423
    public static let minStationaryDriftRadiusMeters = 20.0         // :424
    public static let indoorNoiseMultiplier = 3.5                   // :425
}

/// 二维等速卡尔曼滤波（本地东-北米制切平面）。
public struct LocationKalmanFilter: Sendable {
    /// 上游构造参数（LocationKalmanFilter.kt:36-40）与默认值（:427-431）。
    public struct Configuration: Sendable, Equatable {
        public var processAccelSigmaMps2: Double
        public var mahalanobisGateSigma: Double
        public var minOutlierJumpMeters: Double
        public var maxGapSeconds: Double
        public var relocationConfirmRadiusMeters: Double

        public init(
            processAccelSigmaMps2: Double = 0.6,
            mahalanobisGateSigma: Double = 4.5,
            minOutlierJumpMeters: Double = 40.0,
            maxGapSeconds: Double = 120.0,
            relocationConfirmRadiusMeters: Double = 150.0
        ) {
            self.processAccelSigmaMps2 = processAccelSigmaMps2
            self.mahalanobisGateSigma = mahalanobisGateSigma
            self.minOutlierJumpMeters = minOutlierJumpMeters
            self.maxGapSeconds = maxGapSeconds
            self.relocationConfirmRadiusMeters = relocationConfirmRadiusMeters
        }

        public static let defaultConfiguration = Configuration()
    }

    public let configuration: Configuration

    private var initialized = false
    private var originLat = 0.0
    private var originLon = 0.0
    private var cosOriginLat = 1.0
    private var lastTimestampSeconds = 0.0
    private var px = 0.0
    private var vx = 0.0
    private var py = 0.0
    private var vy = 0.0
    private var px00 = 0.0
    private var px01 = 0.0
    private var px11 = 0.0
    private var py00 = 0.0
    private var py01 = 0.0
    private var py11 = 0.0
    private var anchorLat = 0.0
    private var anchorLon = 0.0
    private var anchorAccuracyM = LocationFilterTuning.minIndoorAccuracyMeters
    private var anchorWeightSum = 0.0
    private var pendingOutlierLat: Double?
    private var pendingOutlierLon: Double?

    public init(configuration: Configuration = .defaultConfiguration) {
        self.configuration = configuration
    }

    /// 清空全部状态（上游 :81-104）。
    public mutating func reset() {
        self = LocationKalmanFilter(configuration: configuration)
    }

    /// 处理一次定位，返回滤波结果。
    public mutating func process(_ fix: LocationFix) -> FilteredLocationFix {
        let rawSigmaM = min(max(fix.accuracyMeters, LocationFilterTuning.minAccuracyMeters),
                            LocationFilterTuning.maxAccuracyMeters)
        let noiseMult = fix.indoorWeak ? LocationFilterTuning.indoorNoiseMultiplier : 1.0
        let floorSigma = fix.indoorWeak
            ? LocationFilterTuning.minIndoorAccuracyMeters
            : LocationFilterTuning.minAccuracyMeters
        let effectiveSigmaM = min(max(rawSigmaM, floorSigma) * noiseMult,
                                  LocationFilterTuning.maxEffectiveSigmaMeters)
        let measVar = effectiveSigmaM * effectiveSigmaM
        let safeReportedSpeed: Double = (fix.inertialStationary || fix.indoorWeak)
            ? 0 : max(fix.reportedSpeedMps, 0)

        if !initialized || fix.forceReset {
            anchorAt(latitude: fix.latitude, longitude: fix.longitude, measVar: measVar,
                     rawSigmaM: rawSigmaM, timestampSeconds: fix.timestampSeconds)
            return resetOutput(fix: fix, rawSigmaM: rawSigmaM, safeSpeed: safeReportedSpeed)
        }

        let dtSec = fix.timestampSeconds - lastTimestampSeconds
        if dtSec > configuration.maxGapSeconds || dtSec < -5.0 {
            anchorAt(latitude: fix.latitude, longitude: fix.longitude, measVar: measVar,
                     rawSigmaM: rawSigmaM, timestampSeconds: fix.timestampSeconds)
            return resetOutput(fix: fix, rawSigmaM: rawSigmaM, safeSpeed: safeReportedSpeed)
        }

        let distFromAnchor = GeoDistance.meters(anchorLat, anchorLon,
                                                fix.latitude, fix.longitude)
        let overlapK = fix.indoorWeak
            ? LocationFilterTuning.overlapKIndoor : LocationFilterTuning.overlapKOutdoor
        let effectiveDisp = max(0.0, distFromAnchor - overlapK * (rawSigmaM + anchorAccuracyM))
        let withinOverlap = effectiveDisp == 0.0
            || distFromAnchor < LocationFilterTuning.minStationaryDriftRadiusMeters

        // 惯性零速锁定（ZVU）+ 逆方差质心（上游 :163-185）。
        if fix.inertialStationary,
           withinOverlap || fix.indoorWeak
            || distFromAnchor < max(configuration.minOutlierJumpMeters, rawSigmaM * 2.5) {
            vx = 0
            vy = 0
            updateAnchorCentroid(latitude: fix.latitude, longitude: fix.longitude,
                                 effectiveSigmaM: effectiveSigmaM, rawSigmaM: rawSigmaM)
            px = (anchorLon - originLon) * LocationFilterTuning.metersPerDegreeLatitude * cosOriginLat
            py = (anchorLat - originLat) * LocationFilterTuning.metersPerDegreeLatitude
            lastTimestampSeconds = fix.timestampSeconds
            pendingOutlierLat = nil
            pendingOutlierLon = nil
            let locked = min(max(min(rawSigmaM, anchorAccuracyM),
                                 LocationFilterTuning.minAccuracyMeters),
                             LocationFilterTuning.maxAccuracyMeters)
            return FilteredLocationFix(
                latitude: LocationKalmanFilter.roundSix(anchorLat),
                longitude: LocationKalmanFilter.roundSix(anchorLon),
                accuracyMeters: locked, speedMps: 0,
                timestampSeconds: fix.timestampSeconds, rejectedAsOutlier: false,
                mahalanobisDistance: 0, wasReset: false,
                effectiveDisplacementMeters: 0, stationaryAnchorLocked: true)
        }

        let zx = (fix.longitude - originLon)
            * LocationFilterTuning.metersPerDegreeLatitude * cosOriginLat
        let zy = (fix.latitude - originLat) * LocationFilterTuning.metersPerDegreeLatitude

        let dt = max(dtSec, 0.05)

        let damping: Double
        if fix.inertialStationary {
            damping = 0
        } else if withinOverlap && safeReportedSpeed <= 0.4 {
            damping = 0.35
        } else if safeReportedSpeed >= 0 && safeReportedSpeed <= 0.4 {
            damping = 0.65
        } else {
            damping = 0.96
        }
        let predPx = px + (fix.inertialStationary ? 0 : vx * dt)
        let predVx = vx * damping
        let predPy = py + (fix.inertialStationary ? 0 : vy * dt)
        let predVy = vy * damping

        let effectiveAccelSigma: Double
        if !fix.inertialStationary && !fix.indoorWeak && safeReportedSpeed >= 1.5 {
            effectiveAccelSigma = max(configuration.processAccelSigmaMps2, 2.2)
        } else {
            effectiveAccelSigma = configuration.processAccelSigmaMps2
        }
        let q = effectiveAccelSigma * effectiveAccelSigma
        let dt2 = dt * dt
        let dt3 = dt2 * dt
        let dt4 = dt2 * dt2
        let q00 = 0.25 * dt4 * q
        let q01 = 0.5 * dt3 * q
        let q11 = dt2 * q

        let predPx00 = px00 + dt * (2.0 * px01 + dt * px11) + q00
        let predPx01 = px01 + dt * px11 + q01
        let predPx11 = px11 + q11
        let predPy00 = py00 + dt * (2.0 * py01 + dt * py11) + q00
        let predPy01 = py01 + dt * py11 + q01
        let predPy11 = py11 + q11

        let yx = zx - predPx
        let yy = zy - predPy
        let sx = max(predPx00 + measVar, 1.0)
        let sy = max(predPy00 + measVar, 1.0)
        let mahalanobisSq = (yx * yx) / sx + (yy * yy) / sy
        let mahalanobisDist = sqrt(mahalanobisSq)
        let jumpMeters = sqrt(yx * yx + yy * yy)

        let exceedsGate = mahalanobisDist > configuration.mahalanobisGateSigma
            && jumpMeters > max(configuration.minOutlierJumpMeters, rawSigmaM * 2.0)

        if exceedsGate {
            // 连续两点一致 → 真实迁移，重锚（上游 :242-267）。
            if let prevOutLat = pendingOutlierLat,
               let prevOutLon = pendingOutlierLon,
               !fix.inertialStationary {
                let distToPrev = GeoDistance.meters(prevOutLat, prevOutLon,
                                                    fix.latitude, fix.longitude)
                if distToPrev <= max(configuration.relocationConfirmRadiusMeters,
                                     rawSigmaM * 3.0) {
                    anchorAt(latitude: fix.latitude, longitude: fix.longitude,
                             measVar: measVar, rawSigmaM: rawSigmaM,
                             timestampSeconds: fix.timestampSeconds)
                    return FilteredLocationFix(
                        latitude: LocationKalmanFilter.roundSix(fix.latitude),
                        longitude: LocationKalmanFilter.roundSix(fix.longitude),
                        accuracyMeters: rawSigmaM, speedMps: safeReportedSpeed,
                        timestampSeconds: fix.timestampSeconds, rejectedAsOutlier: false,
                        mahalanobisDistance: mahalanobisDist, wasReset: true,
                        effectiveDisplacementMeters: effectiveDisp,
                        stationaryAnchorLocked: false)
                }
            }
            // 首个异常候选：保持当前估计（上游 :270-288）。
            pendingOutlierLat = fix.latitude
            pendingOutlierLon = fix.longitude
            let (curLat, curLon) = localMetersToLatLon(eastM: px, northM: py)
            let estAcc = sqrt(max((px00 + py00) * 0.5, 1.0))
            let estSpeed = (fix.inertialStationary || fix.indoorWeak)
                ? 0 : sqrt(vx * vx + vy * vy)
            return FilteredLocationFix(
                latitude: LocationKalmanFilter.roundSix(curLat),
                longitude: LocationKalmanFilter.roundSix(curLon),
                accuracyMeters: min(max(estAcc, LocationFilterTuning.minAccuracyMeters),
                                    LocationFilterTuning.maxAccuracyMeters),
                speedMps: estSpeed,
                timestampSeconds: lastTimestampSeconds, rejectedAsOutlier: true,
                mahalanobisDistance: mahalanobisDist, wasReset: false,
                effectiveDisplacementMeters: 0,
                stationaryAnchorLocked: fix.inertialStationary)
        }

        pendingOutlierLat = nil
        pendingOutlierLon = nil

        let kx0 = predPx00 / sx
        let kx1 = predPx01 / sx
        let ky0 = predPy00 / sy
        let ky1 = predPy01 / sy

        px = predPx + kx0 * yx
        vx = fix.inertialStationary ? 0 : predVx + kx1 * yx
        py = predPy + ky0 * yy
        vy = fix.inertialStationary ? 0 : predVy + ky1 * yy

        px00 = max((1.0 - kx0) * predPx00, LocationFilterTuning.minVarianceM2)
        px01 = (1.0 - kx0) * predPx01
        px11 = max(predPx11 - kx1 * predPx01, LocationFilterTuning.minVelocityVariance)
        py00 = max((1.0 - ky0) * predPy00, LocationFilterTuning.minVarianceM2)
        py01 = (1.0 - ky0) * predPy01
        py11 = max(predPy11 - ky1 * predPy01, LocationFilterTuning.minVelocityVariance)

        lastTimestampSeconds = fix.timestampSeconds
        let (outLat, outLon) = localMetersToLatLon(eastM: px, northM: py)

        if withinOverlap {
            updateAnchorCentroid(latitude: outLat, longitude: outLon,
                                 effectiveSigmaM: effectiveSigmaM, rawSigmaM: rawSigmaM)
        } else {
            anchorLat = outLat
            anchorLon = outLon
            anchorAccuracyM = rawSigmaM
            anchorWeightSum = 1.0 / (effectiveSigmaM * effectiveSigmaM)
        }

        let recenterSq = LocationFilterTuning.recenterDistanceMeters
            * LocationFilterTuning.recenterDistanceMeters
        if px * px + py * py > recenterSq {
            originLat = outLat
            originLon = outLon
            cosOriginLat = max(cos(originLat * .pi / 180.0), 0.05)
            px = 0
            py = 0
        }

        let filteredAcc = min(max(sqrt(max((px00 + py00) * 0.5, 1.0)), 1.5), rawSigmaM)
        let filteredSpeed: Double
        if fix.inertialStationary {
            filteredSpeed = 0
        } else if fix.indoorWeak {
            filteredSpeed = 0
        } else if withinOverlap && safeReportedSpeed <= 0.5 {
            filteredSpeed = 0
        } else if safeReportedSpeed > 0.2 {
            filteredSpeed = safeReportedSpeed
        } else {
            filteredSpeed = sqrt(vx * vx + vy * vy)
        }

        return FilteredLocationFix(
            latitude: LocationKalmanFilter.roundSix(outLat),
            longitude: LocationKalmanFilter.roundSix(outLon),
            accuracyMeters: filteredAcc, speedMps: filteredSpeed,
            timestampSeconds: fix.timestampSeconds, rejectedAsOutlier: false,
            mahalanobisDistance: mahalanobisDist, wasReset: false,
            effectiveDisplacementMeters: effectiveDisp,
            stationaryAnchorLocked: withinOverlap && filteredSpeed == 0)
    }

    private func resetOutput(fix: LocationFix, rawSigmaM: Double,
                             safeSpeed: Double) -> FilteredLocationFix {
        FilteredLocationFix(
            latitude: LocationKalmanFilter.roundSix(fix.latitude),
            longitude: LocationKalmanFilter.roundSix(fix.longitude),
            accuracyMeters: rawSigmaM, speedMps: safeSpeed,
            timestampSeconds: fix.timestampSeconds, rejectedAsOutlier: false,
            mahalanobisDistance: 0, wasReset: true, effectiveDisplacementMeters: 0,
            stationaryAnchorLocked: fix.inertialStationary)
    }

    /// 逆方差质心平滑（上游 :362-373）。
    private mutating func updateAnchorCentroid(latitude: Double, longitude: Double,
                                               effectiveSigmaM: Double, rawSigmaM: Double) {
        let wNew = 1.0 / max(effectiveSigmaM * effectiveSigmaM, 4.0)
        let cappedExisting = min(anchorWeightSum, wNew * 20.0)
        let total = cappedExisting + wNew
        if total > 0 {
            anchorLat = (anchorLat * cappedExisting + latitude * wNew) / total
            anchorLon = (anchorLon * cappedExisting + longitude * wNew) / total
            anchorWeightSum = total
            anchorAccuracyM = min(max(anchorAccuracyM * 0.8 + rawSigmaM * 0.2,
                                      LocationFilterTuning.minAccuracyMeters),
                                  LocationFilterTuning.maxAccuracyMeters)
        }
    }

    /// 重锚（上游 :375-403）。
    private mutating func anchorAt(latitude: Double, longitude: Double, measVar: Double,
                                   rawSigmaM: Double, timestampSeconds: Double) {
        initialized = true
        originLat = latitude
        originLon = longitude
        cosOriginLat = max(cos(latitude * .pi / 180.0), 0.05)
        lastTimestampSeconds = timestampSeconds
        px = 0
        py = 0
        vx = 0
        vy = 0
        px00 = measVar
        px01 = 0
        px11 = LocationFilterTuning.initialVelocityVariance
        py00 = measVar
        py01 = 0
        py11 = LocationFilterTuning.initialVelocityVariance
        anchorLat = latitude
        anchorLon = longitude
        anchorAccuracyM = rawSigmaM
        anchorWeightSum = 1.0 / max(measVar, 4.0)
        pendingOutlierLat = nil
        pendingOutlierLon = nil
    }

    private func localMetersToLatLon(eastM: Double, northM: Double) -> (Double, Double) {
        let lat = originLat + northM / LocationFilterTuning.metersPerDegreeLatitude
        let lon = originLon
            + eastM / (LocationFilterTuning.metersPerDegreeLatitude * cosOriginLat)
        return (lat, lon)
    }

    private static func roundSix(_ value: Double) -> Double {
        (value * 1_000_000).rounded() / 1_000_000
    }
}

/// Haversine 距离（上游 CoordinateSystemDetector.kt:464-479）。
enum GeoDistance {
    static let earthRadiusMeters = 6_371_000.0

    static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let dLat = (lat2 - lat1) * Double.pi / 180.0
        let dLon = (lon2 - lon1) * Double.pi / 180.0
        let rLat1 = lat1 * Double.pi / 180.0
        let rLat2 = lat2 * Double.pi / 180.0
        let a = pow(sin(dLat / 2.0), 2)
            + cos(rLat1) * cos(rLat2) * pow(sin(dLon / 2.0), 2)
        let c = 2.0 * atan2(sqrt(a), sqrt(max(1.0 - a, 0.0)))
        return earthRadiusMeters * c
    }
}

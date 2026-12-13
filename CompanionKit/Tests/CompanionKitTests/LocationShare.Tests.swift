import Foundation
import Testing
@testable import CompanionKit

/// M17 位置共享纯逻辑测试：采样档位 / 功率模式 / 重复帧 / 上传闸门 / 停止条件 / 上报体。
/// 上游口径见 LocationSharePolicy.swift 头注释（行号即 Android 证据）。
@Suite("Location 共享策略")
struct LocationSharePolicyTests {

    // MARK: - 采样档位（AdaptiveLocationEngine.kt:353-370）

    @Test("三档采样参数与 Android 注册参数一致")
    func samplingProfiles() {
        let high = LocationSamplingProfile.profile(for: .highAccuracyGPS)
        #expect(high.distanceFilterMeters == 10)
        #expect(high.desiredAccuracyMeters == 10)
        #expect(high.maximumIntervalSeconds == 15)

        let balanced = LocationSamplingProfile.profile(for: .balancedMotion)
        #expect(balanced.distanceFilterMeters == 35)
        #expect(balanced.desiredAccuracyMeters == 35)
        #expect(balanced.maximumIntervalSeconds == 60)

        let low = LocationSamplingProfile.profile(for: .lowPowerGeofence)
        #expect(low.distanceFilterMeters == 150)
        #expect(low.desiredAccuracyMeters == 150)
        #expect(low.maximumIntervalSeconds == 600)
    }

    // MARK: - 功率模式（MotionGeofenceEngine.kt:459-493）

    @Test("离开常用地点恢复高精度")
    func geofenceExitUpgrades() {
        let outcome = LocationPowerModePolicy().decide(
            current: .lowPowerGeofence,
            inputs: LocationShareMotionInputs(motionState: .stationary, insideHomeOrWork: true, geofenceExit: true)
        )
        #expect(outcome.mode == .highAccuracyGPS)
        #expect(outcome.shouldReleaseGPS == false)
    }

    @Test("显著位移唤醒高精度，但惯性静止或室内弱信号不唤醒")
    func significantMotionUpgrades() {
        let policy = LocationPowerModePolicy()
        let wake = policy.decide(
            current: .lowPowerGeofence,
            inputs: LocationShareMotionInputs(significantMotionDetected: true)
        )
        #expect(wake.mode == .highAccuracyGPS)

        let stationary = policy.decide(
            current: .lowPowerGeofence,
            inputs: LocationShareMotionInputs(inertialStationary: true, significantMotionDetected: true)
        )
        #expect(stationary.mode != .highAccuracyGPS)

        let indoor = policy.decide(
            current: .lowPowerGeofence,
            inputs: LocationShareMotionInputs(indoorWeak: true, significantMotionDetected: true)
        )
        #expect(indoor.mode != .highAccuracyGPS)
    }

    @Test("夜间作息与地点内静止切低功耗并释放 GPS")
    func lowPowerBranches() {
        let policy = LocationPowerModePolicy()
        let sleep = policy.decide(
            current: .balancedMotion,
            inputs: LocationShareMotionInputs(motionState: .stationary, sleepingRoutine: true)
        )
        #expect(sleep.mode == .lowPowerGeofence)
        #expect(sleep.shouldReleaseGPS)

        let atHome = policy.decide(
            current: .balancedMotion,
            inputs: LocationShareMotionInputs(motionState: .stationary, insideHomeOrWork: true)
        )
        #expect(atHome.mode == .lowPowerGeofence)
        #expect(atHome.shouldReleaseGPS)

        let atKnown = policy.decide(
            current: .balancedMotion,
            inputs: LocationShareMotionInputs(motionState: .stationary, insideKnownPlace: true)
        )
        #expect(atKnown.mode == .lowPowerGeofence)
    }

    @Test("移动状态保持高精度，室内弱信号回落到均衡")
    func movingBranches() {
        let policy = LocationPowerModePolicy()
        for state in [LocationMotionState.walking, .running, .cycling, .driving] {
            let outcome = policy.decide(current: .balancedMotion, inputs: LocationShareMotionInputs(motionState: state))
            #expect(outcome.mode == .highAccuracyGPS)
        }
        let indoor = policy.decide(
            current: .balancedMotion,
            inputs: LocationShareMotionInputs(motionState: .walking, indoorWeak: true)
        )
        #expect(indoor.mode == .balancedMotion)
        let fallback = policy.decide(current: .highAccuracyGPS, inputs: LocationShareMotionInputs())
        #expect(fallback.mode == .balancedMotion)
    }

    // MARK: - 重复帧（LocationShareService.kt:442-483）

    private func fix(
        _ lat: Double,
        _ lon: Double,
        accuracy: Double = 10,
        at offset: TimeInterval
    ) -> CompanionLocationFix {
        CompanionLocationFix(
            latitude: lat,
            longitude: lon,
            horizontalAccuracy: accuracy,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000 + offset)
        )
    }

    @Test("没有上一帧时不判重复")
    func noPreviousIsNotRedundant() {
        #expect(!CompanionLocationRedundancy.isRedundant(previous: nil, incoming: fix(31, 121, at: 0), now: Date()))
    }

    @Test("同坐标且时间不更新判重复")
    func sameCoordinatesOlderIsRedundant() {
        let previous = fix(31, 121, accuracy: 10, at: 10)
        let incoming = fix(31, 121, accuracy: 10, at: 5)
        #expect(CompanionLocationRedundancy.isRedundant(previous: previous, incoming: incoming, now: Date()))
    }

    @Test("同坐标但精度改善 6 米不判重复")
    func accuracyImprovementKeepsFix() {
        let previous = fix(31, 121, accuracy: 12, at: 10)
        let incoming = fix(31, 121, accuracy: 6, at: 11)
        #expect(!CompanionLocationRedundancy.isRedundant(previous: previous, incoming: incoming, now: Date()))
    }

    @Test("2 秒内 2 米内重复帧丢弃，位移超过 2 米保留")
    func rapidDuplicateWindow() {
        let previous = fix(31, 121, at: 10)
        let near = CompanionLocationFix(
            latitude: 31 + 0.000005, // 约 0.55m
            longitude: 121,
            horizontalAccuracy: 10,
            timestamp: previous.timestamp.addingTimeInterval(1)
        )
        #expect(CompanionLocationRedundancy.isRedundant(previous: previous, incoming: near, now: Date()))

        let far = CompanionLocationFix(
            latitude: 31 + 0.0001, // 约 11m
            longitude: 121,
            horizontalAccuracy: 10,
            timestamp: previous.timestamp.addingTimeInterval(1)
        )
        #expect(!CompanionLocationRedundancy.isRedundant(previous: previous, incoming: far, now: Date()))

        let later = CompanionLocationFix(
            latitude: 31 + 0.000005,
            longitude: 121,
            horizontalAccuracy: 10,
            timestamp: previous.timestamp.addingTimeInterval(2)
        )
        #expect(!CompanionLocationRedundancy.isRedundant(previous: previous, incoming: later, now: Date()))
    }

    // MARK: - 上传闸门（MotionGeofenceEngine.kt:487-493）

    @Test("首帧必传")
    func firstFixUploads() {
        let gate = LocationUploadGate()
        let decision = gate.decide(
            lastUploadAt: nil,
            previous: nil,
            incoming: fix(31, 121, at: 0),
            now: Date(timeIntervalSince1970: 1_800_000_000),
            powerModeChanged: false,
            hasGeofenceEvent: false,
            inertialStationary: true
        )
        #expect(decision == .upload(.firstFix))
    }

    @Test("距上次上传满 120 秒必传")
    func intervalElapsedUploads() {
        let gate = LocationUploadGate()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let incoming = fix(31, 121, at: 0)
        let decision = gate.decide(
            lastUploadAt: base.addingTimeInterval(-120),
            previous: incoming,
            incoming: incoming,
            now: base,
            powerModeChanged: false,
            hasGeofenceEvent: false,
            inertialStationary: false
        )
        #expect(decision == .upload(.minimumIntervalElapsed))
    }

    @Test("有效位移 40 米且距上次上传 >= 15 秒按位移上传")
    func displacementUploads() {
        let gate = LocationUploadGate()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let previous = fix(31, 121, at: 0)
        let incoming = CompanionLocationFix(
            latitude: 31.00036, // 约 40m
            longitude: 121,
            horizontalAccuracy: 10,
            timestamp: base
        )
        let decision = gate.decide(
            lastUploadAt: base.addingTimeInterval(-20),
            previous: previous,
            incoming: incoming,
            now: base,
            powerModeChanged: false,
            hasGeofenceEvent: false,
            inertialStationary: false
        )
        #expect(decision == .upload(.significantDisplacement))
    }

    @Test("位移 40 米但未满 15 秒冷却则跳过")
    func displacementCooldownSkips() {
        let gate = LocationUploadGate()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let previous = fix(31, 121, at: 0)
        let incoming = CompanionLocationFix(
            latitude: 31.00036,
            longitude: 121,
            horizontalAccuracy: 10,
            timestamp: base
        )
        let decision = gate.decide(
            lastUploadAt: base.addingTimeInterval(-10),
            previous: previous,
            incoming: incoming,
            now: base,
            powerModeChanged: false,
            hasGeofenceEvent: false,
            inertialStationary: false
        )
        #expect(decision == .skip)
    }

    @Test("功率模式变化触发上传，平迁则不触发")
    func powerModeChangeUploads() {
        let gate = LocationUploadGate()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let incoming = fix(31, 121, at: 0)
        let changed = gate.decide(
            lastUploadAt: base.addingTimeInterval(-30),
            previous: incoming,
            incoming: incoming,
            now: base,
            powerModeChanged: true,
            hasGeofenceEvent: false,
            inertialStationary: true
        )
        #expect(changed == .upload(.powerModeChanged))

        let unchanged = gate.decide(
            lastUploadAt: base.addingTimeInterval(-30),
            previous: incoming,
            incoming: incoming,
            now: base,
            powerModeChanged: false,
            hasGeofenceEvent: false,
            inertialStationary: true
        )
        #expect(unchanged == .skip)
    }

    @Test("小于静止漂移半径的抖动不算有效位移")
    func driftIsIgnored() {
        let gate = LocationUploadGate()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let previous = fix(31, 121, at: 0)
        let incoming = CompanionLocationFix(
            latitude: 31.00003, // 约 3.3m，低于 5m 漂移半径
            longitude: 121,
            horizontalAccuracy: 10,
            timestamp: base
        )
        let decision = gate.decide(
            lastUploadAt: base.addingTimeInterval(-20),
            previous: previous,
            incoming: incoming,
            now: base,
            powerModeChanged: false,
            hasGeofenceEvent: false,
            inertialStationary: false
        )
        #expect(decision == .skip)
    }

    // MARK: - 停止条件（LocationShareService.kt:113-116 / :220-225 / :304-326）

    @Test("关开关立即停止")
    func toggleOffStops() {
        let policy = LocationShareLifecyclePolicy(backgroundAvailable: true)
        let transition = policy.next(mode: .backgroundLimited, event: .userToggled(false))
        #expect(transition == .stop(.userTurnedOff))
        #expect(transition.resultMode == .off)
    }

    @Test("打开开关进入前台共享")
    func toggleOnStartsForeground() {
        let policy = LocationShareLifecyclePolicy(backgroundAvailable: false)
        let transition = policy.next(mode: .off, event: .userToggled(true))
        #expect(transition == .keep(.foreground))
    }

    @Test("未声明后台定位能力时退后台即停，声明后转有限后台")
    func backgroundBehaviour() {
        let unsupported = LocationShareLifecyclePolicy(backgroundAvailable: false)
        #expect(unsupported.next(mode: .foreground, event: .enterBackground) == .stop(.enteredBackground))

        let supported = LocationShareLifecyclePolicy(backgroundAvailable: true)
        #expect(supported.next(mode: .foreground, event: .enterBackground) == .keep(.backgroundLimited))
        #expect(supported.next(mode: .backgroundLimited, event: .enterForeground) == .keep(.foreground))
    }

    @Test("会话结束与权限丢失都会停止")
    func sessionAndAuthorizationStop() {
        let policy = LocationShareLifecyclePolicy(backgroundAvailable: true)
        #expect(policy.next(mode: .foreground, event: .sessionEnded) == .stop(.sessionEnded))
        #expect(
            policy.next(mode: .foreground, event: .authorizationChanged(.denied)) == .stop(.authorizationRevoked)
        )
        #expect(
            policy.next(mode: .foreground, event: .authorizationChanged(.authorizedWhenInUse))
                == .keep(.foreground)
        )
    }

    // MARK: - 上报体（mobile_gateway.py:2172-2185）

    @Test("合格定位点生成 snake_case 请求体且 captured_at 为秒")
    func reportBuilder() {
        let timestamp = Date(timeIntervalSince1970: 1_800_000_123)
        let candidate = CompanionLocationFix(
            latitude: 31.230416,
            longitude: 121.473701,
            horizontalAccuracy: 8,
            timestamp: timestamp
        )
        let report = CompanionLocationReportBuilder.report(for: candidate, now: timestamp.addingTimeInterval(1))
        #expect(report != nil)
        #expect(report?.latitude == 31.230416)
        #expect(report?.longitude == 121.473701)
        #expect(report?.accuracyM == 8)
        #expect(report?.capturedAt == 1_800_000_123)
    }

    @Test("精度或时间不合格不生成请求体")
    func reportBuilderRejectsBadFix() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let coarse = CompanionLocationFix(latitude: 31, longitude: 121, horizontalAccuracy: 60, timestamp: now)
        #expect(CompanionLocationReportBuilder.report(for: coarse, now: now) == nil)

        let stale = CompanionLocationFix(
            latitude: 31,
            longitude: 121,
            horizontalAccuracy: 8,
            timestamp: now.addingTimeInterval(-60)
        )
        #expect(CompanionLocationReportBuilder.report(for: stale, now: now) == nil)

        let badCoordinate = CompanionLocationFix(
            latitude: 91,
            longitude: 121,
            horizontalAccuracy: 8,
            timestamp: now
        )
        #expect(CompanionLocationReportBuilder.report(for: badCoordinate, now: now) == nil)
    }

    @Test("球面距离与地面尺度一致")
    func haversineDistance() {
        let oneDegree = CompanionLocationGeometry.distanceMeters(
            latitude1: 0, longitude1: 0, latitude2: 1, longitude2: 0
        )
        #expect(abs(oneDegree - 111_194.9) < 100)
    }

    // MARK: - 清空云端位置回执（POST /location/revoke，M:2568-2582）

    @Test("撤销回执三分支：只有 revoked==true 才允许说已清空，缺字段不得当成功")
    func revokeReceiptOutcomes() throws {
        let decoder = JSONDecoder()

        let cleared = LocationRevokePolicy.outcome(
            for: try decoder.decode(LocationRevokeResponse.self, from: Data(#"{"revoked":true}"#.utf8))
        )
        #expect(cleared == .revoked)
        #expect(cleared.cloudCleared)
        #expect(cleared.cloudMessage.contains("已确认清空"))

        let refused = LocationRevokePolicy.outcome(
            for: try decoder.decode(LocationRevokeResponse.self, from: Data(#"{"revoked":false}"#.utf8))
        )
        #expect(refused == .notRevoked)
        #expect(!refused.cloudCleared)
        #expect(refused.cloudMessage.contains("未清空"))

        // 缺 revoked 字段 / 空对象：只能写「以服务端回执为准」，不得当成已清空。
        for json in [#"{}"#, #"{"revoked":null}"#] {
            let unconfirmed = LocationRevokePolicy.outcome(
                for: try decoder.decode(LocationRevokeResponse.self, from: Data(json.utf8))
            )
            #expect(unconfirmed == .unconfirmed)
            #expect(!unconfirmed.cloudCleared)
            #expect(unconfirmed.cloudMessage.contains("以服务端回执为准"))
        }
    }

    // MARK: - M49 位置隐私透明预览面板（纯逻辑投影）

    @Test("隐私预览：已配对共享中按本机真值给出行，相对时间与精度不编造")
    func privacyPreviewShowsLocalTruth() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fix = CompanionLocationFix(
            latitude: 31.2, longitude: 121.5, horizontalAccuracy: 12,
            timestamp: now.addingTimeInterval(-120))
        let input = PrivacyPreviewInput(
            isPaired: true, sharingEnabled: true, mode: .foreground,
            authorization: .authorizedWhenInUse, backgroundAvailable: true,
            lastFix: fix, lastUploadAt: now.addingTimeInterval(-60), uploadCount: 3, now: now)
        #expect(PrivacyPreviewPanel.headline(input).contains("只有这位伙伴能看到"))
        let rows = PrivacyPreviewPanel.rows(input)
        #expect(rows.first { $0.id == "sharing" }?.value == "已开启")
        #expect(rows.first { $0.id == "lastFix" }?.value.contains("2 分钟前") == true)
        #expect(rows.first { $0.id == "lastFix" }?.value.contains("12 米") == true)
        #expect(rows.first { $0.id == "lastUpload" }?.value.contains("1 分钟前") == true)
        #expect(rows.first { $0.id == "lastUpload" }?.value.contains("3 次") == true)
        #expect(rows.first { $0.id == "background" }?.value.contains("已声明") == true)
        #expect(rows.first { $0.id == "permission" }?.value.contains("使用 App 期间") == true)
        #expect(rows.first { $0.id == "viewers" }?.state == .notAvailable)
    }

    @Test("隐私预览：未配对/未共享/无定位时如实空态，缺的字段写清缺哪一端")
    func privacyPreviewHonestEmptyStates() {
        let input = PrivacyPreviewInput(
            isPaired: false, sharingEnabled: false, mode: .off,
            authorization: .notDetermined, backgroundAvailable: false,
            stopReason: .enteredBackground)
        let rows = PrivacyPreviewPanel.rows(input)
        #expect(PrivacyPreviewPanel.headline(input).contains("未配对"))
        #expect(rows.first { $0.id == "lastFix" }?.state == .notAvailable)
        #expect(rows.first { $0.id == "lastFix" }?.value.contains("尚未取到定位") == true)
        #expect(rows.first { $0.id == "lastUpload" }?.state == .notAvailable)
        #expect(rows.first { $0.id == "viewers" }?.value.contains("/map/api/state") == true)
        #expect(rows.first { $0.id == "stopReason" }?.value == LocationShareStopReason.enteredBackground.message)
        let notes = PrivacyPreviewPanel.visibilityNotes(input)
        #expect(notes.contains { $0.contains("没有任何人能看到") })
        #expect(notes.contains { $0.contains("未声明后台定位") })
        #expect(PrivacyPreviewPanel.permissionText(.denied).contains("已拒绝"))
    }

    @Test("隐私预览：相对时间分档与未来时间兜底")
    func privacyPreviewRelativeTimeBuckets() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(PrivacyPreviewPanel.relativeTime(from: now.addingTimeInterval(-10), to: now) == "刚刚")
        #expect(PrivacyPreviewPanel.relativeTime(from: now.addingTimeInterval(-90), to: now) == "1 分钟前")
        #expect(PrivacyPreviewPanel.relativeTime(from: now.addingTimeInterval(-7_200), to: now) == "2 小时前")
        #expect(PrivacyPreviewPanel.relativeTime(from: now.addingTimeInterval(-180_000), to: now) == "2 天前")
        #expect(PrivacyPreviewPanel.relativeTime(from: now.addingTimeInterval(30), to: now) == "时间异常")
    }
}

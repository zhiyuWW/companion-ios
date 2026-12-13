import Foundation
import HealthKit
import CompanionKit

/// 一次健康读取的结果（M23a：只读、原始样本不落盘；上报由 HealthUploadService 负责）。
struct HealthReadResult: Sendable {
    var availability: HealthAvailability
    var days: [HealthDay]
    var capturedAt: Date
    var message: String
    /// 最近一次血压读数（A9 补齐项）；无样本/未授权时为 nil。
    var bloodPressure: BloodPressureReading? = nil
}

/// 授权请求结果。
struct HealthAuthorizationOutcome: Sendable {
    var requestCompleted: Bool
    var availability: HealthAvailability
    var message: String
}

/// M23a HealthKit 平台层：只读授权 + 最近 30 天查询 + 归一化成 CompanionKit 最小结构。
///
/// 口径（docs/13-healthkit-bridge.md §1/§5）：
/// - 只申请**读**权限，写权限集恒为空（不修改用户健康数据）；
/// - 查询睡眠 / 静息心率 / HRV / 运动（P0）+ 步数 / 活动能量（可选）；
/// - 原始样本只在内存里转成 Raw* 结构，聚合后即丢，不落盘、不做后台常驻（上报由 HealthUploadService 经 Outbox 发出）；
/// - 无 HealthKit 能力（isHealthDataAvailable == false / 缺 entitlement / 缺用途说明）时
///   返回 unsupportedCapability + 中文原因，不崩溃；
/// - 本文件不发起任何网络请求；上报在 HealthUploadService（M34 接线）。
final class HealthKitReader: @unchecked Sendable {

    static let shared = HealthKitReader()

    /// 读取窗口：最近 30 天（docs/13 §3「只收最近 30 天」）。
    static let lookbackDays = 30

    /// 写入权限集：**必须为空集**（M23a 只读）。
    static let shareTypes: Set<HKSampleType> = []

    private let store = HKHealthStore()

    /// 需要读取的对象类型（P0 四类 + 可选两类）。
    static var readObjectTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = [HKObjectType.workoutType()]
        let quantityIdentifiers: [HKQuantityTypeIdentifier] = [
            .restingHeartRate, .heartRateVariabilitySDNN, .stepCount, .activeEnergyBurned,
            .bloodPressureSystolic, .bloodPressureDiastolic,
        ]
        for identifier in quantityIdentifiers {
            if let type = HKObjectType.quantityType(forIdentifier: identifier) {
                types.insert(type)
            }
        }
        if let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) {
            types.insert(sleep)
        }
        return types
    }

    /// 用途说明是否已配置。缺 key 时请求授权会被系统直接拒绝，这里提前给出可读原因。
    static var hasUsageDescription: Bool {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "NSHealthShareUsageDescription") as? String else {
            return false
        }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - 授权（只读）

    /// 请求健康数据读取授权。写权限恒为空集。
    func requestAuthorization() async -> HealthAuthorizationOutcome {
        guard HKHealthStore.isHealthDataAvailable() else {
            return HealthAuthorizationOutcome(
                requestCompleted: false,
                availability: .unsupportedCapability,
                message: "本机不支持 HealthKit（模拟器以外的设备也可能不可用），无法读取健康数据。"
            )
        }
        guard Self.hasUsageDescription else {
            return HealthAuthorizationOutcome(
                requestCompleted: false,
                availability: .unsupportedCapability,
                message: "Info.plist 缺少 NSHealthShareUsageDescription（健康读取用途说明），无法弹出授权。"
            )
        }
        do {
            try await store.requestAuthorization(toShare: Self.shareTypes, read: Self.readObjectTypes)
        } catch {
            let nsError = error as NSError
            return HealthAuthorizationOutcome(
                requestCompleted: false,
                availability: .unsupportedCapability,
                message: "请求健康读取授权失败：\(nsError.localizedDescription)。"
            )
        }
        // 请求完成并不代表任何一种读取权限获准；以实际查询结果为准。
        return HealthAuthorizationOutcome(requestCompleted: true, availability: .notDetermined,
                                          message: "已完成授权流程，正在读取可用数据。")
    }

    // MARK: - 读取（最近 30 天）

    /// 读取最近 30 天快照。不落盘、不注册后台查询（HKObserverQuery 未接入；上报见 HealthUploadService）。
    func readSnapshot(now: Date = Date()) async -> HealthReadResult {
        guard HKHealthStore.isHealthDataAvailable() else {
            return HealthReadResult(availability: .unsupportedCapability, days: [], capturedAt: now,
                                    message: "本机不支持 HealthKit，无法读取健康数据。")
        }
        guard Self.hasUsageDescription else {
            return HealthReadResult(availability: .unsupportedCapability, days: [], capturedAt: now,
                                    message: "Info.plist 缺少 NSHealthShareUsageDescription（健康读取用途说明）。")
        }
        let start = now.addingTimeInterval(-Double(Self.lookbackDays) * 24 * 60 * 60)
        do {
            async let sleepSamples = querySleep(from: start, to: now)
            async let heartSamples = queryHeart(from: start, to: now)
            async let workoutSamples = queryWorkouts(from: start, to: now)
            // 可选字段：单独失败（例如用户只授权了部分类型）不影响主链路。
            async let stepSamples = optionalQuantity(.stepCount, metric: .stepCount, from: start, to: now)
            async let energySamples = optionalQuantity(.activeEnergyBurned, metric: .activeEnergyBurned, from: start, to: now)
            async let pressure = queryBloodPressure(from: start, to: now)
            let (sleep, heart, workouts, steps, energy, bloodPressure) = try await (sleepSamples, heartSamples, workoutSamples, stepSamples, energySamples, pressure)
            let days = HealthAggregator.aggregate(
                sleep: sleep,
                heart: heart,
                workouts: workouts,
                quantities: steps + energy
            )
            if days.isEmpty && bloodPressure == nil {
                // authorizationStatus(for:) 只描述写入权限。先查已允许的类型，不能因其他类型待询问而隐藏已有数据。
                if try await store.statusForAuthorizationRequest(toShare: Self.shareTypes, read: Self.readObjectTypes) == .shouldRequest {
                    return HealthReadResult(availability: .notDetermined, days: [], capturedAt: now,
                                            message: HealthAvailability.notDetermined.message)
                }
                return HealthReadResult(availability: .noData, days: [], capturedAt: now,
                                        message: HealthAvailability.noData.message,
                                        bloodPressure: bloodPressure)
            }
            return HealthReadResult(availability: .available, days: days, capturedAt: now,
                                    message: "已读取最近 30 天，共 \(days.count) 天有健康数据。",
                                    bloodPressure: bloodPressure)
        } catch {
            if (try? await store.statusForAuthorizationRequest(toShare: Self.shareTypes, read: Self.readObjectTypes)) == .shouldRequest {
                return HealthReadResult(availability: .notDetermined, days: [], capturedAt: now,
                                        message: HealthAvailability.notDetermined.message)
            }
            if Self.isAuthorizationDenied(error) {
                return HealthReadResult(availability: .denied, days: [], capturedAt: now,
                                        message: HealthAvailability.denied.message)
            }
            let nsError = error as NSError
            return HealthReadResult(
                availability: .unsupportedCapability,
                days: [],
                capturedAt: now,
                message: "读取健康数据失败：\(nsError.localizedDescription)。"
            )
        }
    }

    // MARK: - 查询

    private func querySamples<T: HKSample>(_ type: HKSampleType, predicate: NSPredicate) async throws -> [T] {
        let store = self.store
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: (samples as? [T]) ?? [])
            }
            store.execute(query)
        }
    }

    private func predicate(from start: Date, to end: Date) -> NSPredicate {
        HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
    }

    private func querySleep(from start: Date, to end: Date) async throws -> [RawSleepSample] {
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return [] }
        let samples: [HKCategorySample] = try await querySamples(type, predicate: predicate(from: start, to: end))
        return samples.compactMap { sample in
            guard let stage = Self.sleepStage(for: sample.value) else { return nil }
            return RawSleepSample(start: sample.startDate, end: sample.endDate, stage: stage)
        }
    }

    private func queryHeart(from start: Date, to end: Date) async throws -> [RawHeartSample] {
        var result: [RawHeartSample] = []
        if let restingType = HKObjectType.quantityType(forIdentifier: .restingHeartRate) {
            let unit = HKUnit.count().unitDivided(by: HKUnit.minute())
            let samples: [HKQuantitySample] = try await querySamples(
                restingType, predicate: predicate(from: start, to: end))
            result += samples.map {
                RawHeartSample(date: $0.startDate, value: $0.quantity.doubleValue(for: unit), metric: .restingHeartRate)
            }
        }
        if let hrvType = HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN) {
            let unit = HKUnit.secondUnit(with: .milli)
            let samples: [HKQuantitySample] = try await querySamples(
                hrvType, predicate: predicate(from: start, to: end))
            result += samples.map {
                RawHeartSample(date: $0.startDate, value: $0.quantity.doubleValue(for: unit), metric: .hrvSdnn)
            }
        }
        return result
    }

    private func queryWorkouts(from start: Date, to end: Date) async throws -> [RawWorkoutSample] {
        let workouts: [HKWorkout] = try await querySamples(
            HKObjectType.workoutType(), predicate: predicate(from: start, to: end))
        return workouts.map { workout in
            RawWorkoutSample(
                kind: Self.workoutKind(for: workout.workoutActivityType),
                start: workout.startDate,
                durationMinute: max(0, Int((workout.duration / 60).rounded())),
                energyKcal: workout.totalEnergyBurned?.doubleValue(for: .kilocalorie()),
                distanceMeter: workout.totalDistance?.doubleValue(for: .meter())
            )
        }
    }

    private func optionalQuantity(
        _ identifier: HKQuantityTypeIdentifier,
        metric: RawQuantityMetric,
        from start: Date,
        to end: Date
    ) async -> [RawQuantitySample] {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return [] }
        do {
            let samples: [HKQuantitySample] = try await querySamples(type, predicate: predicate(from: start, to: end))
            let unit: HKUnit = metric == .stepCount ? HKUnit.count() : HKUnit.kilocalorie()
            return samples.map {
                RawQuantitySample(date: $0.startDate, value: $0.quantity.doubleValue(for: unit), metric: metric)
            }
        } catch {
            return []
        }
    }

    /// 最近一次血压读数（A9 补齐）：收缩压/舒张压各取最近样本，成对展示；无样本返回 nil。
    private func queryBloodPressure(from start: Date, to end: Date) async -> BloodPressureReading? {
        let mmHg = HKUnit.millimeterOfMercury()
        async let systolic = latestQuantity(.bloodPressureSystolic, unit: mmHg, from: start, to: end)
        async let diastolic = latestQuantity(.bloodPressureDiastolic, unit: mmHg, from: start, to: end)
        let (systolicSample, diastolicSample) = await (systolic, diastolic)
        guard systolicSample != nil || diastolicSample != nil else { return nil }
        return BloodPressureReading(
            systolic: systolicSample.map { Int($0.value.rounded()) },
            diastolic: diastolicSample.map { Int($0.value.rounded()) },
            capturedAt: [systolicSample?.date, diastolicSample?.date].compactMap { $0 }.max()
        )
    }

    /// 某一累计量类型最近一条样本（按开始时刻最大）。
    private func latestQuantity(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        from start: Date,
        to end: Date
    ) async -> (date: Date, value: Double)? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        do {
            let samples: [HKQuantitySample] = try await querySamples(type, predicate: predicate(from: start, to: end))
            guard let latest = samples.max(by: { $0.startDate < $1.startDate }) else { return nil }
            return (latest.startDate, latest.quantity.doubleValue(for: unit))
        } catch {
            return nil
        }
    }

    // MARK: - 映射与错误分类

    /// HKCategoryValueSleepAnalysis → RawSleepStage。未知/未来取值忽略（容错）。
    static func sleepStage(for rawValue: Int) -> RawSleepStage? {
        switch HKCategoryValueSleepAnalysis(rawValue: rawValue) {
        case .inBed: return .inBed
        case .asleepCore: return .asleepCore
        case .asleepDeep: return .asleepDeep
        case .asleepREM: return .asleepREM
        case .asleepUnspecified: return .asleepUnspecified
        case .awake: return .awake
        default: return nil
        }
    }

    /// HKWorkoutActivityType → HealthWorkoutKind；未知类型归 other。
    static func workoutKind(for activityType: HKWorkoutActivityType) -> HealthWorkoutKind {
        switch activityType {
        case .running: return .running
        case .walking: return .walking
        case .cycling: return .cycling
        case .traditionalStrengthTraining, .functionalStrengthTraining: return .strength
        default: return .other
        }
    }

    static func isAuthorizationDenied(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == HKErrorDomain else { return false }
        return nsError.code == HKError.Code.errorAuthorizationDenied.rawValue
    }
}

import Foundation
import Observation
import CompanionKit

/// M23a 健康页状态机（@Observable）。本文件不发起任何网络请求。
///
/// 生产接线：load(requestAuthorizationIfNeeded:) 是唯一入口；首次进入只读状态，
/// 用户点「授权读取」时走 HealthKitReader.requestAuthorization()（写权限为空集）。
@MainActor
@Observable
final class HealthModel {

    private let reader: HealthKitReader

    private(set) var availability: HealthAvailability = .notDetermined
    private(set) var days: [HealthDay] = []
    private(set) var summary: HealthSummary = .empty
    /// 最近一次血压读数（A9：首页健康速览三列指标之一；无样本为 nil）。
    private(set) var bloodPressure: BloodPressureReading?
    private(set) var lastReadAt: Date?
    private(set) var statusText: String = "尚未读取健康数据"
    private(set) var isLoading = false

    init(reader: HealthKitReader = .shared) {
        self.reader = reader
        // M34：App 前台触发健康上报（30 分钟节流；退后台不联网）。只注册监听，不阻塞首帧。
        HealthUploadService.shared.activate()
    }

    /// 首页健康速览快照（A9）：与设置内二级页共用同一次只读结果，
    /// 文案/指标由 CompanionKit 的 HealthQuickComposer 合成。
    var quickSummary: HealthQuickSummary {
        HealthQuickComposer.compose(
            availability: availability,
            days: days,
            bloodPressure: bloodPressure,
            capturedAt: lastReadAt
        )
    }

    /// 健康上报状态（M34）：只表达「本机已采集 / 端点未开通」，不声称已同步到服务端。
    var uploadStatusText: String? {
        let text = HealthUploadService.shared.status.text
        return text.isEmpty ? nil : text
    }

    /// 读取入口。requestAuthorizationIfNeeded 为 true 时先请求只读授权（由页面按钮触发）。
    func load(requestAuthorizationIfNeeded: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        if requestAuthorizationIfNeeded {
            let outcome = await reader.requestAuthorization()
            statusText = outcome.message
            guard outcome.requestCompleted else {
                availability = outcome.availability
                days = []
                summary = .empty
                bloodPressure = nil
                lastReadAt = nil
                return
            }
        }

        let result = await reader.readSnapshot()
        availability = result.availability
        days = result.days
        bloodPressure = result.bloodPressure
        lastReadAt = result.availability == .available ? result.capturedAt : nil
        summary = result.availability == .available
            ? HealthSummaryComposer.compose(days: result.days)
            : .empty
        statusText = result.message
    }
}

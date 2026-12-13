import ActivityKit
import Foundation
import CompanionKit

/// 「陪伴空间」锁屏实时活动 & 灵动岛共享属性（由 CompanionApp 与 CompanionWidget 两个 target 共同编译）。
@available(iOS 16.2, *)
struct CompanionLiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var modeRaw: String
        var headline: String
        var detail: String
        var symbolName: String
        var startedAt: Date
        var endsAt: Date?

        var mode: CompanionLiveActivitySnapshot.Mode {
            CompanionLiveActivitySnapshot.Mode(rawValue: modeRaw) ?? .withYou
        }

        init(from snapshot: CompanionLiveActivitySnapshot) {
            self.modeRaw = snapshot.mode.rawValue
            self.headline = snapshot.headline
            self.detail = snapshot.detail
            self.symbolName = snapshot.symbolName
            self.startedAt = snapshot.startedAt
            self.endsAt = snapshot.endsAt
        }
    }

    var companionName: String
}

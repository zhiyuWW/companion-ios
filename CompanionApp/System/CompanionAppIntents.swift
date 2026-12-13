import AppIntents
import Foundation
import CompanionKit

/// iOS 专属增强：快捷指令 / Siri / 操作按钮直达陪伴语音通话。
@available(iOS 16.0, *)
struct StartCompanionCallIntent: AppIntent {
    static let title: LocalizedStringResource = "进入与你（语音）"
    static let description = IntentDescription("打开陪伴空间「与你」并开启语音对话。")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.current?.selectedTab = 0
        AppRouter.current?.pendingNotificationRoom = .call
        return .result()
    }
}

/// iOS 专属增强：快捷指令 / Siri 直达「一起看」。
@available(iOS 16.0, *)
struct OpenWatchTogetherIntent: AppIntent {
    static let title: LocalizedStringResource = "在与你中一起看"
    static let description = IntentDescription("打开陪伴空间「与你」并准备粘贴片源一起看。")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.current?.selectedTab = 0
        if CEPEcosystemStore.shared.availability.canShowWatchTogether {
            AppRouter.current?.pendingNotificationRoom = .watch
        }
        return .result()
    }
}

/// iOS 专属增强：快捷指令 / Siri 直达「游戏大厅」。
@available(iOS 16.0, *)
struct OpenGameLobbyIntent: AppIntent {
    static let title: LocalizedStringResource = "打开陪伴游戏大厅"
    static let description = IntentDescription("打开陪伴空间的游戏大厅与伙伴对弈。")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.current?.selectedTab = CEPEcosystemStore.shared.availability.gamesAvailable
            ? AppTab.games.rawValue
            : AppTab.home.rawValue
        return .result()
    }
}

/// iOS 专属增强：快捷指令 / 专注模式自动化一键同步「此刻状态」（直连 CEP v2 /device/life-signals + 灵动岛）。
@available(iOS 16.0, *)
enum PresenceIntentPreset: String, AppEnum {
    case focus, commute, meal, rest, music, workout

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "此刻状态")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .focus: "专注中",
        .commute: "在路上",
        .meal: "吃饭中",
        .rest: "小憩一下",
        .music: "听歌放松",
        .workout: "运动中",
    ]

    var kitPreset: UserPresencePreset {
        UserPresencePreset(rawValue: rawValue) ?? .focus
    }
}

@available(iOS 16.0, *)
struct SetUserPresenceIntent: AppIntent {
    static let title: LocalizedStringResource = "告诉伙伴我的此刻状态"
    static let description = IntentDescription("同步此刻状态到陪伴网关（CEP v2）并在灵动岛显示倒计时，支持接入 iOS 专注模式自动化。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "状态", default: .focus)
    var preset: PresenceIntentPreset

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let config = GatewayConfig()
        guard config.hasConfiguredBaseURL else {
            return .result(dialog: "请先在陪伴空间中完成配对。")
        }
        let store = KeychainTokenStore()
        await LifeSignalsController.shared.activatePresence(
            preset.kitPreset,
            config: config,
            tokenStore: store
        )
        return .result(dialog: "已告诉伙伴你现在「\(preset.kitPreset.title)」。")
    }
}

/// 系统快捷指令词典（零额外权限，安装即在「快捷指令」与 Siri 中可用）。
@available(iOS 16.0, *)
struct CompanionAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartCompanionCallIntent(),
            phrases: [
                "用\(.applicationName)给伙伴打电话",
                "打开\(.applicationName)语音通话"
            ],
            shortTitle: "语音通话",
            systemImageName: "phone.fill"
        )
        AppShortcut(
            intent: OpenWatchTogetherIntent(),
            phrases: [
                "用\(.applicationName)一起看视频",
                "打开\(.applicationName)一起看"
            ],
            shortTitle: "一起看",
            systemImageName: "play.tv.fill"
        )
        AppShortcut(
            intent: OpenGameLobbyIntent(),
            phrases: [
                "用\(.applicationName)玩游戏",
                "打开\(.applicationName)游戏大厅"
            ],
            shortTitle: "游戏大厅",
            systemImageName: "gamecontroller.fill"
        )
        AppShortcut(
            intent: SetUserPresenceIntent(),
            phrases: [
                "用\(.applicationName)告诉伙伴我的状态",
                "在\(.applicationName)同步此刻状态"
            ],
            shortTitle: "同步此刻状态",
            systemImageName: "sparkle"
        )
    }
}

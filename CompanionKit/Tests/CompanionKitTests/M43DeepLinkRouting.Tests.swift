import Foundation
import Testing
@testable import CompanionKit

// M43 深链与通知路由：只测 CompanionKit 纯逻辑。
// App 层接线（.onOpenURL 顶层、UNUserNotificationCenter delegate、大厅 prefill）走 xcodebuild 编译验证，
// 不进本测试目标（见回报「未验」清单）。

private func roomURL(token: String = "abcdefghijklmnopqrstuvwx") -> String {
    "https://gateway.example.test/native/" + token
}

// MARK: - 1. 深链解析

@Suite("M43 深链解析")
struct M43DeepLinkRouterTests {
    @Test("companion://settings → settings（M15b 设置深链仍可达）")
    func settingsRoute() {
        #expect(DeepLinkRouter.route(forURLString: "companion://settings") == .settings)
        #expect(DeepLinkRouter.route(forURLString: "  companion://SETTINGS  ") == .settings)
        #expect(DeepLinkRouter.route(for: URL(string: "companion://settings")!) == .settings)
    }

    @Test("companion://games 与 companion://game/lobby → gameLobby")
    func lobbyRoutes() {
        #expect(DeepLinkRouter.route(forURLString: "companion://games") == .gameLobby)
        #expect(DeepLinkRouter.route(forURLString: "companion://game/lobby") == .gameLobby)
        #expect(DeepLinkRouter.route(forURLString: "companion://lobby") == .gameLobby)
        #expect(DeepLinkRouter.route(forURLString: "companion://GAME/Lobby") == .gameLobby)
    }

    @Test("完整 native 房间链接 → gameRoom（复用 GameRoomLink 解析）")
    func nativeRoomLink() throws {
        let token = "abcdefghijklmnopqrstuvwx"
        guard case .gameRoom(let link) = DeepLinkRouter.route(forURLString: roomURL(token: token)) else {
            Issue.record("应解析为 gameRoom")
            return
        }
        #expect(link.token == token)
        #expect(link.route == .native)
    }

    @Test("完整 room 路由族房间链接 → gameRoom")
    func legacyRoomLink() throws {
        guard case .gameRoom(let link) = DeepLinkRouter.route(
            forURLString: "https://gateway.example.test/room/abcdefghijklmnopqrstuvwx") else {
            Issue.record("应解析为 gameRoom")
            return
        }
        #expect(link.route == .room)
    }

    @Test("companion://game/room?link= 未编码/已编码房间链接都能解析")
    func roomDeepLink() throws {
        let token = "abcdefghijklmnopqrstuvwx"
        let raw = "companion://game/room?link=" + roomURL(token: token)
        let encoded = "companion://game/room?link="
            + "https%3A%2F%2Fgateway.example.test%2Fnative%2F" + token
        for input in [raw, encoded] {
            guard case .gameRoom(let link) = DeepLinkRouter.route(forURLString: input) else {
                Issue.record("应解析为 gameRoom：\(input)")
                continue
            }
            #expect(link.token == token)
        }
    }

    @Test("companion://room?link= 同样可路由（房间 deep link 的短形态）")
    func shortRoomDeepLink() {
        let token = "abcdefghijklmnopqrstuvwx"
        guard case .gameRoom(let link) = DeepLinkRouter.route(
            forURLString: "companion://room?link=" + roomURL(token: token)) else {
            Issue.record("应解析为 gameRoom")
            return
        }
        #expect(link.token == token)
    }

    @Test("房间深链缺 link 参数 → unknown 且中文原因指名参数")
    func missingLinkParameter() {
        guard case .unknown(let reason) = DeepLinkRouter.route(forURLString: "companion://game/room") else {
            Issue.record("应为 unknown")
            return
        }
        #expect(reason.contains("link"))
        #expect(reason.contains("房间"))
    }

    @Test("房间深链 link 非法 → unknown 且中文原因保留原值")
    func invalidLinkParameter() {
        guard case .unknown(let reason) = DeepLinkRouter.route(
            forURLString: "companion://game/room?link=not-a-room") else {
            Issue.record("应为 unknown")
            return
        }
        #expect(reason.contains("not-a-room"))
    }

    @Test("房间码过短/含非法字符的 http 链接 → unknown（不崩溃）")
    func malformedRoomURL() {
        for input in [
            "https://gateway.example.test/native/short",
            "https://gateway.example.test/native/abcdefghijklmnopqrstuvwx!",
            "https://gateway.example.test/other/abcdefghijklmnopqrstuvwx"
        ] {
            guard case .unknown(let reason) = DeepLinkRouter.route(forURLString: input) else {
                Issue.record("应为 unknown：\(input)")
                continue
            }
            #expect(reason.contains("房间链接无法识别"))
        }
    }

    @Test("其它 scheme → unknown 且说明只接受 companion://")
    func unsupportedScheme() {
        guard case .unknown(let reason) = DeepLinkRouter.route(forURLString: "myapp://settings") else {
            Issue.record("应为 unknown")
            return
        }
        #expect(reason.contains("myapp"))
        #expect(reason.contains("companion"))
    }

    @Test("空串 / 纯空白 / 无法成 URL 的输入 → unknown 中文原因")
    func emptyInputs() {
        guard case .unknown(let empty) = DeepLinkRouter.route(forURLString: "") else {
            Issue.record("空串应为 unknown")
            return
        }
        #expect(empty.contains("深链为空"))
        #expect(DeepLinkRouter.route(forURLString: "   " ) != .settings)
        guard case .unknown(let malformed) = DeepLinkRouter.route(forURLString: "companion://") else {
            Issue.record("缺少主机名应为 unknown")
            return
        }
        #expect(malformed.contains("主机名"))
    }

    @Test("未识别路径 → unknown 且列出支持的三条路由")
    func unknownPath() {
        guard case .unknown(let reason) = DeepLinkRouter.route(forURLString: "companion://moment/42") else {
            Issue.record("应为 unknown")
            return
        }
        #expect(reason.contains("moment/42"))
        #expect(reason.contains("settings"))
        #expect(reason.contains("games"))
        #expect(reason.contains("game/room"))
    }

    @Test("GameRoomLink 服务端 token 规则未被重写（24–80 位 URL-safe）")
    func tokenRuleReused() {
        #expect(GameRoomLink.tokenLengthRange == 24...80)
        #expect(GameRoomLink.isValidToken(String(repeating: "a", count: 24)))
        #expect(GameRoomLink.isValidToken(String(repeating: "a", count: 23)) == false)
        #expect(GameRoomLink.isValidToken(String(repeating: "a", count: 81)) == false)
    }

    @Test("companion://home → home（小组件整块点按目标）；大小写与尾斜杠容错")
    func homeRoute() {
        #expect(DeepLinkRouter.route(forURLString: "companion://home") == .home)
        #expect(DeepLinkRouter.route(forURLString: "companion://HOME") == .home)
        #expect(DeepLinkRouter.route(forURLString: "  companion://home/  ") == .home)
        #expect(DeepLinkRouter.route(for: URL(string: "companion://home")!) == .home)
        // 与通知目标同一字面量：不出现第二份 "home" 字符串。
        #expect(DeepLinkRouter.homeHost == CompanionNotificationTarget.home.rawValue)
    }

    @Test("新增 home 不改变未知目标的既有降级：中文原因、不崩溃、不误判")
    func unknownStillDegradesAfterHome() {
        guard case .unknown(let nearMiss) = DeepLinkRouter.route(forURLString: "companion://homes") else {
            Issue.record("companion://homes 不应被当成 home")
            return
        }
        #expect(nearMiss.contains("homes"))
        #expect(nearMiss.contains("home"))
        #expect(nearMiss.contains("settings"))
        guard case .unknown(let moment) = DeepLinkRouter.route(forURLString: "companion://moment/42") else {
            Issue.record("companion://moment/42 应为 unknown")
            return
        }
        #expect(moment.contains("moment/42"))
        #expect(moment.contains("game/room"))
        // 空串与缺主机名的降级路径不变。
        guard case .unknown(let empty) = DeepLinkRouter.route(forURLString: "") else {
            Issue.record("空串应为 unknown")
            return
        }
        #expect(empty.contains("深链为空"))
        #expect(empty.contains("home"))
    }

    @Test("深链解析不把 companion://settings 误判成房间链接")
    func settingsNotRoom() {
        #expect(GameRoomLink(urlString: "companion://settings") == nil)
        #expect(DeepLinkRouter.route(forURLString: "companion://settings") == .settings)
    }
}

// MARK: - 2. 通知点击路由

@Suite("M43 通知点击路由")
struct M43NotificationTapTests {
    @Test("userInfo 里的已知 target 全部可识别")
    func knownTargets() {
        for target in CompanionNotificationTarget.allCases {
            let outcome = CompanionNotificationTap.parse(userInfo: [
                CompanionNotificationTarget.userInfoKey: target.rawValue
            ])
            #expect(outcome.target == target)
            #expect(outcome.notice == nil)
            #expect(outcome.isRecognized)
        }
    }

    @Test("target 大小写与首尾空白容错")
    func normalizedTarget() {
        let outcome = CompanionNotificationTap.parse(userInfo: [
            CompanionNotificationTarget.userInfoKey: "  CaLL "
        ])
        #expect(outcome.target == .call)
    }

    @Test("未知 target → 留在首页的中文提示，不崩溃")
    func unknownTarget() {
        let outcome = CompanionNotificationTap.parse(rawTarget: "flight")
        #expect(outcome.target == nil)
        #expect(outcome.notice?.contains("flight") == true)
        #expect(outcome.notice?.contains("首页") == true)
    }

    @Test("缺 key / 空串 / 非字符串值 → 中文提示且 target 为 nil")
    func missingTarget() {
        let missing = CompanionNotificationTap.parse(userInfo: [:])
        #expect(missing.target == nil)
        #expect(missing.notice?.contains("首页") == true)
        #expect(CompanionNotificationTap.parse(rawTarget: "   ").target == nil)
        let nonString = CompanionNotificationTap.parse(userInfo: [
            CompanionNotificationTarget.userInfoKey: 42
        ])
        #expect(nonString.target == nil)
        #expect(nonString.notice != nil)
    }

    @Test("home/games 动作可重入：回首页 / 打开游戏大厅（既有行为不变）")
    func reusableActions() {
        let home = CompanionNotificationTap.action(
            for: .init(target: .home, rawTarget: "home", notice: nil), isPaired: true)
        #expect(home == .openHome)
        let games = CompanionNotificationTap.action(
            for: .init(target: .games, rawTarget: "games", notice: nil), isPaired: true)
        #expect(games == .openGameLobby)
    }

    @Test("call/watch 已配对 → 发起对应类型房间（复用首页既有入口，不依赖房间号）")
    func startRoomWhenPaired() {
        for target in [CompanionNotificationTarget.call, .watch] {
            let outcome = CompanionNotificationTap.parse(userInfo: [
                CompanionNotificationTarget.userInfoKey: target.rawValue
            ])
            let action = CompanionNotificationTap.action(for: outcome, isPaired: true)
            #expect(action == .startRoom(target))
            #expect(action.roomTarget == target)
            #expect(action.notice == nil)
        }
    }

    @Test("call/watch 未配对 → 不建房，给可执行中文指引（指名首页真实入口）")
    func unpairedGuidance() {
        let call = CompanionNotificationTap.action(
            for: .init(target: .call, rawTarget: "call", notice: nil), isPaired: false)
        #expect(call.roomTarget == nil)
        #expect(call.notice?.contains("首页") == true)
        #expect(call.notice?.contains("语音通话") == true)
        #expect(call.notice?.contains("重新进入") == false)
        let watch = CompanionNotificationTap.action(
            for: .init(target: .watch, rawTarget: "watch", notice: nil), isPaired: false)
        #expect(watch.roomTarget == nil)
        #expect(watch.notice?.contains("一起看") == true)
        #expect(watch.notice?.contains("首页") == true)
    }

    @Test("travel 如实说明未落地；未知/缺目标沿用 parse 的中文提示且不崩溃")
    func fallbackNotices() {
        let travel = CompanionNotificationTap.action(
            for: .init(target: .travel, rawTarget: "travel", notice: nil), isPaired: true)
        #expect(travel.roomTarget == nil)
        #expect(travel.notice?.contains("尚未落地") == true)
        #expect(travel.notice?.contains("首页") == true)
        // 未知目标：动作里的说明与 parse 的既有降级文案逐字相同（既有行为保留）。
        let unknown = CompanionNotificationTap.parse(rawTarget: "flight")
        #expect(CompanionNotificationTap.action(for: unknown, isPaired: true).notice == unknown.notice)
        let missing = CompanionNotificationTap.parse(userInfo: [:])
        let missingAction = CompanionNotificationTap.action(for: missing, isPaired: true)
        #expect(missingAction.notice == missing.notice)
        #expect(missingAction.roomTarget == nil)
    }

    @Test("payload 真实形状：键只有 target，缺 room_id 等房间字段也照常判定")
    func payloadShape() {
        // 发出侧唯一写入点只写 target（NotificationCenterAdapter.swift:55）；这里验证解析不依赖房间字段。
        let outcome = CompanionNotificationTap.parse(userInfo: [
            CompanionNotificationTarget.userInfoKey: "watch"
        ])
        #expect(outcome.target == .watch)
        #expect(outcome.notice == nil)
        // 多带的房间字段被忽略，不会把目标判坏。
        let withExtra = CompanionNotificationTap.parse(userInfo: [
            CompanionNotificationTarget.userInfoKey: "call",
            "room_id": "r-1"
        ])
        #expect(withExtra.target == .call)
        #expect(CompanionNotificationTap.action(for: withExtra, isPaired: true) == .startRoom(.call))
    }

    @Test("发出侧键名不变（仍为 companion.notification.target）")
    func userInfoKeyStable() {
        #expect(CompanionNotificationTarget.userInfoKey == "companion.notification.target")
        let outcome = CompanionNotificationTap.parse(userInfo: [
            "companion.notification.target": "games"
        ])
        #expect(outcome.target == .games)
    }
}

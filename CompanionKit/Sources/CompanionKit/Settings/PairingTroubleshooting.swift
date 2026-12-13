import Foundation

/// A16 配对排障清单（M28）。
///
/// 上游证据：`feature/pairing/PairingTroubleshootingSheet.kt:42`（6 条清单，标题/正文逐字）与
/// `feature/pairing/PairingScreen.kt:785`（入口）。上游清单是**静态 6 条**，没有按错误类型过滤，
/// 也没有复制/跳转动作；本批照实不发明（D8）。
public struct PairingTroubleshootingStep: Equatable, Sendable, Identifiable {
    public let index: Int
    public let title: String
    public let detail: String

    public var id: Int { index }
}

public enum PairingTroubleshooting {
    public static let headerTitle = "连不上？按这 6 步快速排查"
    public static let entryTitle = "连不上？查看排查清单"
    public static let closeTitle = "关闭"

    /// 逐字取自 PairingTroubleshootingSheet.kt:48-61。
    public static let steps: [PairingTroubleshootingStep] = [
        .init(index: 1, title: "检查电脑端服务是否正在运行", detail: "确认电脑没有进入休眠，AstrBot 与陪伴插件已启动，且移动连接端口（默认 6322）处于开启状态。"),
        .init(index: 2, title: "确认手机与电脑网络互通", detail: "同一局域网下请连接同一个 Wi-Fi（关闭路由器的「AP 隔离」）；外出使用 5G 时，请确认手机和电脑两端都已开启 Tailscale 并登录同一账号。"),
        .init(index: 3, title: "检查电脑防火墙与连接地址", detail: "请确认电脑系统防火墙已放行 6322 端口。连接地址不要填写 127.0.0.1 或 localhost，应使用电脑的局域网地址（192.168.x.x）或 Tailscale 地址（100.x.x.x）。"),
        .init(index: 4, title: "扫码提示过期或无效时重新生成", detail: "配对二维码为一次性临时凭证，有效期通常为 2 分钟。如已超时，在电脑端「手机端连接」页面重新生成一张新二维码再扫即可。"),
        .init(index: 5, title: "公网访问推荐加密地址（可按需信任自建 HTTP）", detail: "家庭局域网与 Tailscale 私网可以直接使用 http:// 连接；公网地址默认推荐使用 https://，若为个人自建的 HTTP 服务可在提示卡片中手动确认信任后连接。"),
        .init(index: 6, title: "锁屏后收不到提醒？给手机电池放个行", detail: "小米 / 华为 / OPPO / vivo 等手机默认会对后台应用省电限制：在系统电池设置中设为「无限制」并允许自启动，即可稳稳保持提醒。"),
    ]
}

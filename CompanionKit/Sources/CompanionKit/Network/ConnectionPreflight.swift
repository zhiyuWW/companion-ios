import Foundation

/// 一键连接体检（纯逻辑，Foundation-only / R4）：
/// 把主网关、陪伴地图、远程 HTTPS（frp）的原始 HTTP/网络探测结果转成普通用户一眼看懂的中文诊断与修复建议。
public enum ConnectionPreflight {
    public enum ProbeOutcome: Equatable, Sendable {
        case ok(httpStatus: Int)
        case httpStatus(Int)
        case tlsError
        case timedOut
        case cannotConnect
        case otherError(String)
        case notConfigured
    }

    public enum Severity: String, Equatable, Sendable {
        case pass
        case warn
        case fail
    }

    public struct Item: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let severity: Severity
        public let summary: String
        public let suggestion: String?

        public init(id: String, title: String, severity: Severity, summary: String, suggestion: String? = nil) {
            self.id = id
            self.title = title
            self.severity = severity
            self.summary = summary
            self.suggestion = suggestion
        }
    }

    /// 综合评估主网关、陪伴地图挂载与远程 HTTPS 隧道状态。
    public static func evaluate(
        gatewayOutcome: ProbeOutcome,
        mapOutcome: ProbeOutcome,
        remoteOutcome: ProbeOutcome,
        usingRemoteAsPrimary: Bool,
        hasStandaloneMap: Bool
    ) -> [Item] {
        var items: [Item] = []

        switch gatewayOutcome {
        case .ok:
            items.append(Item(
                id: "gateway",
                title: "陪伴主网关",
                severity: .pass,
                summary: usingRemoteAsPrimary ? "远程 HTTPS 网关连接正常" : "局域网主网关连接正常"
            ))
        case .httpStatus(502), .httpStatus(503), .httpStatus(504):
            items.append(Item(
                id: "gateway",
                title: "陪伴主网关",
                severity: .fail,
                summary: "网关上游无响应（HTTP 502/503）",
                suggestion: usingRemoteAsPrimary
                    ? "请检查电脑端反代与 AstrBot 是否运行；若使用 SakuraFrp，请关闭「反代至 HTTPS」（本地监听为明文 HTTP）并保留「自动 HTTPS」。"
                    : "请确认电脑端 AstrBot 与陪伴插件已启动。"
            ))
        case .tlsError:
            items.append(Item(
                id: "gateway",
                title: "陪伴主网关",
                severity: .fail,
                summary: "HTTPS 安全握手失败",
                suggestion: "请确认 frp 隧道开启了「自动 HTTPS」且关闭了「反代至 HTTPS」，并确认域名证书有效。"
            ))
        case .timedOut:
            items.append(Item(
                id: "gateway",
                title: "陪伴主网关",
                severity: .fail,
                summary: "连接超时",
                suggestion: usingRemoteAsPrimary
                    ? "请确认电脑未休眠且 SakuraFrp 隧道在线。"
                    : "请确认手机与电脑在同一 Wi-Fi，或已配置远程 HTTPS 隧道。"
            ))
        case .cannotConnect:
            items.append(Item(
                id: "gateway",
                title: "陪伴主网关",
                severity: .fail,
                summary: "无法连接到目标地址",
                suggestion: "请确认地址与端口正确，且本机反代或陪伴插件正在监听。"
            ))
        case .httpStatus(let code):
            items.append(Item(
                id: "gateway",
                title: "陪伴主网关",
                severity: .warn,
                summary: "网关返回 HTTP \(code)",
                suggestion: "请核对网关地址是否指向正确端口（6322 或统一反代 16322）。"
            ))
        case .otherError(let msg):
            items.append(Item(
                id: "gateway",
                title: "陪伴主网关",
                severity: .fail,
                summary: "连接失败：\(msg)"
            ))
        case .notConfigured:
            items.append(Item(
                id: "gateway",
                title: "陪伴主网关",
                severity: .warn,
                summary: "尚未配置网关地址",
                suggestion: "请返回配对页扫码或使用同一 Wi-Fi 自动发现。"
            ))
        }

        switch mapOutcome {
        case .ok:
            items.append(Item(
                id: "map",
                title: "陪伴地图联动",
                severity: .pass,
                summary: hasStandaloneMap ? "独立陪伴地图服务连接正常" : "主网关 /map 挂载正常，开箱即用"
            ))
        case .httpStatus(404):
            items.append(Item(
                id: "map",
                title: "陪伴地图联动",
                severity: .warn,
                summary: "主网关未挂载 /map（HTTP 404）",
                suggestion: "当前 7.5.9 主网关 6322 未内置 /map 挂载：推荐在电脑端运行统一反代 Scripts/companion-frp-proxy.py（端口 16322），或在下方配置陪伴地图独立地址与令牌。"
            ))
        case .httpStatus(502), .httpStatus(503), .tlsError:
            items.append(Item(
                id: "map",
                title: "陪伴地图联动",
                severity: .fail,
                summary: "陪伴地图通道握手或回源失败",
                suggestion: "请确认 astrbot_plugin_map_companion（18768）运行中；若经 SakuraFrp 转发，请务必关闭「反代至 HTTPS」并开启「自动 HTTPS」。"
            ))
        case .timedOut, .cannotConnect:
            items.append(Item(
                id: "map",
                title: "陪伴地图联动",
                severity: .fail,
                summary: "陪伴地图服务不可达",
                suggestion: "请确认电脑端「陪伴地图」插件已启用且端口可达。"
            ))
        case .httpStatus(let code):
            items.append(Item(
                id: "map",
                title: "陪伴地图联动",
                severity: .warn,
                summary: "陪伴地图返回 HTTP \(code)",
                suggestion: code == 401 ? "请检查陪伴地图令牌是否填写正确。" : "请确认地图服务地址正确。"
            ))
        case .otherError(let msg):
            items.append(Item(
                id: "map",
                title: "陪伴地图联动",
                severity: .fail,
                summary: "地图检测失败：\(msg)"
            ))
        case .notConfigured:
            items.append(Item(
                id: "map",
                title: "陪伴地图联动",
                severity: .warn,
                summary: "未配置可检测的地图地址"
            ))
        }

        switch remoteOutcome {
        case .notConfigured:
            items.append(Item(
                id: "remote",
                title: "远程加密线路（HTTPS）",
                severity: .warn,
                summary: "未配置（当前仅限同 Wi-Fi 局域网使用）",
                suggestion: "在陪伴小屋填写公网 HTTPS 入口（支持 frp / Cloudflare Tunnel / 反向代理 / 域名 HTTPS / Tailscale），一次扫码即可同时获取局域网与远程线路并自动无感切换。"
            ))
        case .ok:
            items.append(Item(
                id: "remote",
                title: "远程加密线路（HTTPS / frp）",
                severity: .pass,
                summary: "远程 HTTPS 隧道在线，支持自动双线路切换"
            ))
        case .tlsError:
            items.append(Item(
                id: "remote",
                title: "远程加密线路（HTTPS）",
                severity: .fail,
                summary: "HTTPS 证书不受 iOS 信任（自签证书或证书不匹配）",
                suggestion: "iOS ATS 会拒绝未受信任的自签证书或证书域名不匹配（例如 SakuraFrp 自动 HTTPS 证书 SAN 常为 lt.<节点域名>）。推荐改用 Cloudflare Tunnel / Tailscale HTTPS / 自有域名 CA 证书；个人自测若已在系统信任自签证书，请核对远程地址主机名与证书 SAN 一致。"
            ))
        case .httpStatus(502), .httpStatus(503):
            items.append(Item(
                id: "remote",
                title: "远程加密线路（HTTPS）",
                severity: .fail,
                summary: "远程隧道上游回源失败（HTTP 502 / 503）",
                suggestion: "隧道本身已连通，但本地目标端口未监听或协议不匹配：请确认本地网关/反代进程正在监听隧道指向的端口（如 6322），若用 SakuraFrp 请确保未误开「反代至 HTTPS」。"
            ))
        case .timedOut, .cannotConnect:
            items.append(Item(
                id: "remote",
                title: "远程加密线路（HTTPS / frp）",
                severity: .fail,
                summary: "远程隧道超时或不可达",
                suggestion: "请确认电脑未休眠、frpc 隧道与反代进程在线。"
            ))
        case .httpStatus(let code):
            items.append(Item(
                id: "remote",
                title: "远程加密线路（HTTPS / frp）",
                severity: .warn,
                summary: "远程入口返回 HTTP \(code)"
            ))
        case .otherError(let msg):
            items.append(Item(
                id: "remote",
                title: "远程加密线路（HTTPS / frp）",
                severity: .fail,
                summary: "远程检测失败：\(msg)"
            ))
        }

        return items
    }
}

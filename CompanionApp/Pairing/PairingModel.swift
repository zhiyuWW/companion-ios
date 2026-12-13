import Foundation
import Observation
import CompanionKit

/// 配对页状态机：支持陪伴小屋原生一次性二维码（`companion://pair` → `POST /auth/qr-redeem`）、
/// 统一反代配置链接（`companion://setup` → `POST /pair`）与手动输入配对（`POST /pair`）。
///
/// 错误一律经 GatewayErrorText 分类成中文文案；404/405 明确展示为「端点未启用」而不是网络错误。
@MainActor
@Observable
public final class PairingModel {
    /// 页面阶段。
    public enum Phase: Equatable {
        case idle
        case working(String)
        case failure(GatewayErrorPresentation)
    }

    public var addressText: String
    public var codeText: String = ""
    public private(set) var phase: Phase = .idle
    /// 发现结果填入后的提示（上游 PairingViewModel.kt:242 的 infoMessage）。
    public private(set) var infoMessage: String?
    /// 来自 `companion://pair?...&v=2` 的一次性二维码配对码（与 `codeText` 一致时走 `/auth/qr-redeem`）。
    private var pendingOneTimeQRCode: String?
    /// 扫码附带的多候选地址（局域网优先、远程 HTTPS 兜底）。
    private var pendingCandidateURLs: [URL] = []

    private let config: GatewayConfig
    private let tokenStore: any TokenStore
    private let onPaired: @MainActor () -> Void

    public init(config: GatewayConfig, tokenStore: any TokenStore, onPaired: @escaping @MainActor () -> Void) {
        self.config = config
        self.tokenStore = tokenStore
        self.onPaired = onPaired
        self.addressText = config.baseURL.absoluteString
    }

    public var isWorking: Bool {
        if case .working = phase { return true }
        return false
    }

    public var canSubmit: Bool {
        !isWorking
            && !addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !codeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 当前待提交的码是否为陪伴小屋原生一次性扫码配对码。
    public var isUsingOneTimeQRPair: Bool {
        let trimmed = codeText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed == pendingOneTimeQRCode
    }

    /// 从「同一 Wi-Fi 自动发现」填入地址（上游 fillFromDiscoveredGateway，PairingViewModel.kt:235-247）。
    public func fillFromDiscoveredGateway(_ gateway: DiscoveredLanGateway) {
        addressText = gateway.baseURLString
        pendingCandidateURLs = []
        infoMessage = LanDiscoveryCopy.filled(serviceName: gateway.serviceName)
    }

    /// 解析并应用扫码文本或剪贴板中的 `companion://pair?...` / `companion://setup?...` 链接。
    public func applySetupLink(_ raw: String) {
        switch SetupLinkPayload.parse(raw) {
        case .invalid(let reason):
            infoMessage = "配置链接无效：\(reason)"
        case .valid(let payload):
            applyPayload(payload)
        }
    }

    /// 应用已解析的 `SetupLinkPayload`（来自页内扫码器、粘贴按钮或系统深链）。
    public func applyPayload(_ payload: SetupLinkPayload) {
        if let remote = payload.remoteBaseURL {
            _ = try? config.updateRemoteBaseURL(remote.absoluteString)
            if payload.lanBaseURL == nil {
                config.setPreferRemoteRoute(true)
            }
        }
        if let mapURL = payload.mapStandaloneURL {
            _ = try? config.updateMapStandaloneBaseURL(mapURL.absoluteString)
        }
        if let primary = payload.primaryAddress {
            addressText = primary.absoluteString
        }
        if let code = payload.pairingCode {
            codeText = code
        }
        pendingOneTimeQRCode = payload.isOneTimeQRPair ? payload.pairingCode : nil
        pendingCandidateURLs = payload.candidateURLs

        var parts: [String] = []
        if let role = payload.companionName, !role.isEmpty { parts.append("伙伴「\(role)」") }
        if payload.lanBaseURL != nil { parts.append("局域网地址") }
        if payload.remoteBaseURL != nil { parts.append("远程 HTTPS 线路") }
        if payload.mapStandaloneURL != nil { parts.append("陪伴地图") }
        if payload.pairingCode != nil {
            parts.append(payload.isOneTimeQRPair ? "一次性扫码配对码" : "配对码")
        }
        infoMessage = "已自动填入：\(parts.joined(separator: "、"))。点击下方「配对」即可完成。"
    }

    public func submit() async {
        guard !isWorking else { return }
        let rawCode = codeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let manualBaseURL = GatewayConfig.normalizeBaseURL(addressText) else {
            phase = .failure(GatewayErrorText.invalidBaseURL())
            return
        }
        guard !rawCode.isEmpty else {
            phase = .failure(GatewayErrorText.missingPairingCode())
            return
        }

        phase = .working("正在预检网关…")
        let candidateURLs = resolvedCandidates(primary: manualBaseURL)
        guard let (reachableURL, health) = await probeFirstReachable(candidateURLs) else {
            let fallbackClient = GatewayClient(baseURL: manualBaseURL)
            do {
                _ = try await fallbackClient.health()
            } catch {
                phase = .failure(GatewayErrorText.presentation(for: error, context: .pairing))
                return
            }
            return
        }

        await AppCapabilities.coordinator.activate(reachableURL.absoluteString)
        await AppCapabilities.coordinator.ingest(health: health, for: reachableURL.absoluteString)

        let client = GatewayClient(baseURL: reachableURL, capabilityCache: AppCapabilities.cache)
        let useQRRedeem = isUsingOneTimeQRPair
        phase = .working(useQRRedeem ? "正在校验一次性二维码…" : "正在配对…")

        do {
            let tokens: AuthTokens
            if useQRRedeem {
                let qrBody = QrRedeemRequest(
                    code: rawCode,
                    deviceName: config.deviceName,
                    deviceID: config.deviceID,
                    userID: "",
                    platform: "ios"
                )
                let session = try await client.qrRedeem(qrBody)
                guard let sessionToken = session.sessionToken, !sessionToken.isEmpty else {
                    phase = .failure(GatewayErrorText.pairingSucceededWithoutToken())
                    return
                }
                var built = AuthTokens()
                built.accessToken = sessionToken
                built.refreshToken = session.refreshToken
                built.accessExpiresAt = session.sessionExpiresAt
                built.refreshExpiresAt = session.refreshExpiresAt
                tokens = built
            } else {
                // user_id 必须留空：/health.owner 是服务标识，服务端会自动回填 mobile.allowed_user_id。
                let body = PairRequest(
                    deviceName: config.deviceName,
                    deviceID: config.deviceID,
                    userID: "",
                    platform: "ios"
                )
                let response = try await client.pair(body, pairingToken: rawCode)
                guard let sessionToken = response.sessionToken, !sessionToken.isEmpty else {
                    phase = .failure(GatewayErrorText.pairingSucceededWithoutToken())
                    return
                }
                var built = AuthTokens()
                built.accessToken = sessionToken
                built.refreshToken = response.refreshToken
                built.accessExpiresAt = response.sessionExpiresAt
                tokens = built
            }

            await tokenStore.save(tokens)
            let persisted = await tokenStore.read()
            guard persisted.accessToken == tokens.accessToken else {
                phase = .failure(GatewayErrorText.keychainWriteFailed())
                return
            }
            persistWinningRoute(reachableURL)
            codeText = ""
            pendingOneTimeQRCode = nil
            pendingCandidateURLs = []
            phase = .idle
            onPaired()
        } catch {
            phase = .failure(GatewayErrorText.presentation(for: error, context: .pairing))
        }
    }

    private func resolvedCandidates(primary: URL) -> [URL] {
        var list: [URL] = [primary]
        for url in pendingCandidateURLs where !list.contains(url) {
            list.append(url)
        }
        return list
    }

    private func probeFirstReachable(_ candidates: [URL]) async -> (URL, HealthResponse)? {
        for candidate in candidates {
            let client = GatewayClient(baseURL: candidate)
            if let health = try? await client.health() {
                return (candidate, health)
            }
        }
        return nil
    }

    private func persistWinningRoute(_ url: URL) {
        // 单次配对同时保留局域网与任意公网 HTTPS 候选地址，实现回家自动切局域网、出门自动切公网。
        for candidate in pendingCandidateURLs {
            let host = candidate.host ?? ""
            if candidate.scheme?.lowercased() == "https" && !RemoteEndpointPolicy.isPrivateOrLocalHost(host) {
                _ = try? config.updateRemoteBaseURL(candidate.absoluteString)
            } else if RemoteEndpointPolicy.isPrivateOrLocalHost(host) {
                _ = try? config.updateBaseURL(candidate.absoluteString)
            }
        }
        let winHost = url.host ?? ""
        if url.scheme?.lowercased() == "https" && !RemoteEndpointPolicy.isPrivateOrLocalHost(winHost) {
            _ = try? config.updateRemoteBaseURL(url.absoluteString)
            config.setPreferRemoteRoute(true)
        } else {
            _ = try? config.updateBaseURL(url.absoluteString)
            config.setPreferRemoteRoute(false)
        }
    }
}
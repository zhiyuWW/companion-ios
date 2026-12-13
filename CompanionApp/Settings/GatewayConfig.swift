import Foundation
import Observation
import UIKit
import CompanionKit

/// 网关地址与设备标识：只放非敏感配置（R7 边界），令牌一律走 Keychain。
///
/// - baseURL 存 UserDefaults，键名沿用骨架阶段的 GatewayBaseURL（迁移零成本）。
/// - remoteBaseURL 存可选的公网 HTTPS（frp / 反向代理）地址（强校验 https://，符合 App Store ATS）。
/// - mapStandaloneBaseURL 存可选的独立「陪伴地图」插件地址（主网关 7.5.9 未挂载 /map 时无缝联动）。
/// - deviceID 首次生成后永久不变（/pair 按 device 管理会话），格式 ios- 加 UUID 前 12 位（docs/04 §2.1）。
/// - deviceName 取设备名，用于 /pair 的 device_name（服务端限制 100 字符）。
@MainActor
@Observable
public final class GatewayConfig {
    public nonisolated static let baseURLDefaultsKey = "GatewayBaseURL"
    public nonisolated static let remoteBaseURLDefaultsKey = "GatewayRemoteBaseURL"
    public nonisolated static let preferRemoteDefaultsKey = "GatewayPreferRemoteRoute"
    public nonisolated static let mapStandaloneBaseURLDefaultsKey = "MapStandaloneBaseURL"
    public nonisolated static let deviceIDDefaultsKey = "GatewayDeviceID"
    public nonisolated static let deviceNameDefaultsKey = "GatewayDeviceName"
    /// 本机网关占位地址；仓库不写真实内网 IP（docs/04 §1）。
    public nonisolated static let placeholderBaseURL = URL(string: "http://127.0.0.1:6322")!

    /// 地址校验失败。
    public struct InvalidBaseURLError: Error, Equatable {
        public let raw: String
        public let reason: String

        public init(raw: String, reason: String = "网关地址格式无效") {
            self.raw = raw
            self.reason = reason
        }
    }

    /// 局域网 / 主配对网关地址（持久化值）。
    public private(set) var lanBaseURL: URL
    /// 可选公网 HTTPS 远程入口（frp / 反向代理，强制 https://）。
    public private(set) var remoteBaseURL: URL?
    /// 是否优先使用远程 HTTPS 入口（外出蜂窝网络一键切换）。
    public private(set) var preferRemoteRoute: Bool
    /// 可选独立「陪伴地图」插件服务地址（主网关未挂载 /map 时使用）。
    public private(set) var mapStandaloneBaseURL: URL?
    public private(set) var deviceID: String
    public private(set) var deviceName: String

    /// 当前生效的网关基址（按 preferRemoteRoute 选择远程 HTTPS 或局域网主地址）。
    public var baseURL: URL {
        if preferRemoteRoute, let remoteBaseURL {
            return remoteBaseURL
        }
        return lanBaseURL
    }

    /// 供双线路竞速使用的有序候选地址（局域网优先，远程 HTTPS 兜底）。
    public var orderedRouteCandidates: [URL] {
        let lan = hasConfiguredLanBaseURL ? lanBaseURL : nil
        return RemoteEndpointPolicy.orderedCandidates(lanBaseURL: lan, remoteBaseURL: remoteBaseURL)
    }

    private let defaults: UserDefaults

    /// M14c：后台预读的非敏感配置（Value 类型，可跨线程传递）。
    ///
    /// 只承载 UserDefaults 读取结果，不写盘、不碰 UIKit；首启补写仍在主线程 init（仅一次）。
    public struct Prefetched: Sendable, Equatable {
        public let baseURLString: String
        public let remoteBaseURLString: String
        public let preferRemoteRoute: Bool
        public let mapStandaloneBaseURLString: String
        public let deviceID: String
        public let deviceName: String

        public init(
            baseURLString: String,
            remoteBaseURLString: String = "",
            preferRemoteRoute: Bool = false,
            mapStandaloneBaseURLString: String = "",
            deviceID: String,
            deviceName: String
        ) {
            self.baseURLString = baseURLString
            self.remoteBaseURLString = remoteBaseURLString
            self.preferRemoteRoute = preferRemoteRoute
            self.mapStandaloneBaseURLString = mapStandaloneBaseURLString
            self.deviceID = deviceID
            self.deviceName = deviceName
        }
    }

    /// 在任意线程读取 UserDefaults（不写盘、不碰 UIKit），供启动引导的后台任务调用。
    public nonisolated static func prefetch(defaults: UserDefaults = .standard) -> Prefetched {
        Prefetched(
            baseURLString: defaults.string(forKey: Self.baseURLDefaultsKey) ?? "",
            remoteBaseURLString: defaults.string(forKey: Self.remoteBaseURLDefaultsKey) ?? "",
            preferRemoteRoute: defaults.bool(forKey: Self.preferRemoteDefaultsKey),
            mapStandaloneBaseURLString: defaults.string(forKey: Self.mapStandaloneBaseURLDefaultsKey) ?? "",
            deviceID: defaults.string(forKey: Self.deviceIDDefaultsKey) ?? "",
            deviceName: defaults.string(forKey: Self.deviceNameDefaultsKey) ?? ""
        )
    }

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(prefetched: Self.prefetch(defaults: defaults), defaults: defaults)
    }

    /// M14c：主线程装配只用后台读好的值 —— 不再同步读 UserDefaults（读盘在启动引导的后台任务里）。
    public init(prefetched: Prefetched, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        lanBaseURL = Self.normalizeBaseURL(prefetched.baseURLString) ?? Self.placeholderBaseURL
        let resolvedRemote: URL?
        if case .valid(let remote) = RemoteEndpointPolicy.validateRemoteBaseURL(prefetched.remoteBaseURLString) {
            resolvedRemote = remote
        } else {
            resolvedRemote = nil
        }
        remoteBaseURL = resolvedRemote
        preferRemoteRoute = prefetched.preferRemoteRoute && resolvedRemote != nil
        if case .valid(let mapURL) = RemoteEndpointPolicy.validateMapStandaloneURL(prefetched.mapStandaloneBaseURLString) {
            mapStandaloneBaseURL = mapURL
        } else {
            mapStandaloneBaseURL = nil
        }
        if !prefetched.deviceID.isEmpty {
            deviceID = prefetched.deviceID
        } else {
            let generated = Self.makeDeviceID()
            defaults.set(generated, forKey: Self.deviceIDDefaultsKey)
            deviceID = generated
        }
        if !prefetched.deviceName.isEmpty {
            deviceName = String(prefetched.deviceName.prefix(100))
        } else {
            let systemName = UIDevice.current.name
            let name = String((systemName.isEmpty ? "iPhone" : systemName).prefix(100))
            defaults.set(name, forKey: Self.deviceNameDefaultsKey)
            deviceName = name
        }
    }

    /// 本机是否已有用户显式配置过的局域网主地址。
    public var hasConfiguredLanBaseURL: Bool {
        Self.normalizeBaseURL(defaults.string(forKey: Self.baseURLDefaultsKey) ?? "") != nil
    }

    /// 本机是否已有**用户显式配置过**的有效网关地址（局域网或远程 HTTPS 任一有效即成立）。
    public var hasConfiguredBaseURL: Bool {
        hasConfiguredLanBaseURL || remoteBaseURL != nil
    }

    /// 校验并归一化用户输入：trim → 无 scheme 补 http:// → 去尾斜杠 → 校验 scheme/host/畸形 IPv4（docs/04 §1）。
    public static func normalizeBaseURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            text = "http://" + text
        }
        while text.hasSuffix("/") {
            text.removeLast()
        }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty,
              !isMalformedIPv4(host)
        else { return nil }
        return url
    }

    /// 配对成功后落盘主网关地址（配对成功前不写，避免半配置状态）。
    @discardableResult
    public func updateBaseURL(_ raw: String) throws -> URL {
        guard let url = Self.normalizeBaseURL(raw) else {
            throw InvalidBaseURLError(raw: raw)
        }
        lanBaseURL = url
        defaults.set(url.absoluteString, forKey: Self.baseURLDefaultsKey)
        return url
    }

    /// 更新可选的远程 HTTPS（frp / 反向代理）地址；传空字符串清除远程配置。
    @discardableResult
    public func updateRemoteBaseURL(_ raw: String) throws -> URL? {
        switch RemoteEndpointPolicy.validateRemoteBaseURL(raw) {
        case .empty:
            remoteBaseURL = nil
            preferRemoteRoute = false
            defaults.removeObject(forKey: Self.remoteBaseURLDefaultsKey)
            defaults.set(false, forKey: Self.preferRemoteDefaultsKey)
            return nil
        case .valid(let url):
            remoteBaseURL = url
            defaults.set(url.absoluteString, forKey: Self.remoteBaseURLDefaultsKey)
            return url
        case .invalid(let reason):
            throw InvalidBaseURLError(raw: raw, reason: reason)
        }
    }

    /// 切换是否优先使用远程 HTTPS 入口。
    public func setPreferRemoteRoute(_ prefer: Bool) {
        let effective = prefer && remoteBaseURL != nil
        preferRemoteRoute = effective
        defaults.set(effective, forKey: Self.preferRemoteDefaultsKey)
    }

    /// 更新可选的独立「陪伴地图」服务地址；传空字符串回退主网关 /map 挂载模式。
    @discardableResult
    public func updateMapStandaloneBaseURL(_ raw: String) throws -> URL? {
        switch RemoteEndpointPolicy.validateMapStandaloneURL(raw) {
        case .empty:
            mapStandaloneBaseURL = nil
            defaults.removeObject(forKey: Self.mapStandaloneBaseURLDefaultsKey)
            return nil
        case .valid(let url):
            mapStandaloneBaseURL = url
            defaults.set(url.absoluteString, forKey: Self.mapStandaloneBaseURLDefaultsKey)
            return url
        case .invalid(let reason):
            throw InvalidBaseURLError(raw: raw, reason: reason)
        }
    }

    private static func makeDeviceID() -> String {
        let compact = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "ios-" + String(compact.prefix(12))
    }

    /// URL(string:) 接受 "192.168.1.999" 作为域名，需挡住四段纯数字但任一段 >255 的误输。
    private static func isMalformedIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else {
            return false
        }
        return parts.contains { (Int($0) ?? 256) > 255 }
    }
}

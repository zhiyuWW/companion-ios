import Foundation

/// 通话页的本机偏好（说话模式 / 播报语种）。
///
/// **只在本机生效**：不写房间协议、不发任何新请求、不改变对方听到的声音与对方看到的界面。
/// 上游 Android 的同名设置也是本机偏好（PrivacySettings.kt 的 call_talk_mode /
/// call_tts_language，默认 follow_plugin_tts，见 docs/spec/01 §5.2 与 docs/04 §4 的
/// call_tts_language 默认值）；本轮 iOS 只做本机消费：
/// - 说话模式 → 本地上行闸门（对讲模式下未按住时不上行麦克风音频）；
/// - 播报语种 → 本地 TTS 兜底（tts_fallback）的朗读语言。
///
/// 协议里虽存在 set_mode / set_call_tts_language 上行帧，但本切片明确**不发新请求**，
/// 因此不改服务端设置；UI 上常驻 boundaryNote 避免被读成服务端能力。
public enum CallTalkMode: String, CaseIterable, Codable, Sendable {
    /// 对讲：按住说话按钮期间才上行麦克风音频。
    case pushToTalk = "push_to_talk"
    /// 连续：常开（默认，与当前既有行为一致）。
    case continuous = "continuous"

    /// 默认值（与既有连续开麦行为一致）。
    public static let defaultValue: CallTalkMode = .continuous

    /// 中文标签。
    public var title: String {
        switch self {
        case .pushToTalk: return "对讲"
        case .continuous: return "连续"
        }
    }

    /// 一句话说明（UI 辅助文案）。
    public var detail: String {
        switch self {
        case .pushToTalk: return "按住「按住说话」时才上行麦克风音频，松开即停（仅影响本机上行）"
        case .continuous: return "麦克风常开，与本机静音开关配合（默认）"
        }
    }
}

/// 通话播报语种（本地 TTS 兜底的语言；不改变服务端 TTS）。
public enum CallSpeechLanguage: String, CaseIterable, Codable, Sendable {
    /// 跟随服务端：沿用 ready.call.effective_tts_language，缺失回落 zh-CN（默认）。
    case followServer = "follow_plugin_tts"
    case zhCN = "zh-CN"
    case enUS = "en-US"
    case jaJP = "ja-JP"
    case koKR = "ko-KR"

    /// 默认值（上游 call_tts_language 默认 follow_plugin_tts）。
    public static let defaultValue: CallSpeechLanguage = .followServer

    /// 中文标签。
    public var title: String {
        switch self {
        case .followServer: return "跟随伙伴"
        case .zhCN: return "中文"
        case .enUS: return "English"
        case .jaJP: return "日本語"
        case .koKR: return "한국어"
        }
    }

    /// 实际喂给系统 TTS 的 BCP-47 语言串。
    ///
    /// 跟随服务端时复用既有 CallLocalTTSPolicy.resolveLanguage（zh/ja/en/ko 四族，
    /// 其余回落简体中文），与 Android applyLanguage 同口径；显式选择时不看服务端值。
    public func resolvedLanguage(serverLanguage: String?) -> String {
        switch self {
        case .followServer:
            return CallLocalTTSPolicy.resolveLanguage(serverLanguage)
        case .zhCN:
            return "zh-CN"
        case .enUS:
            return "en-US"
        case .jaJP:
            return "ja-JP"
        case .koKR:
            return "ko-KR"
        }
    }
}

/// 通话页本机偏好快照（非敏感偏好，UserDefaults 持久化；不含令牌，R7）。
public struct CallPreferences: Codable, Equatable, Sendable {
    public var talkMode: CallTalkMode
    public var speechLanguage: CallSpeechLanguage

    public init(
        talkMode: CallTalkMode = CallTalkMode.defaultValue,
        speechLanguage: CallSpeechLanguage = CallSpeechLanguage.defaultValue
    ) {
        self.talkMode = talkMode
        self.speechLanguage = speechLanguage
    }

    /// 本机偏好 JSON 键（非协议字段；与 ReaderSettings 同口径用 camelCase）。
    private enum CodingKeys: String, CodingKey {
        case talkMode
        case speechLanguage
    }

    /// 缺字段/旧数据逐字段回落默认值（单个键坏掉不丢整份偏好）。
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let raw = (try? c.decodeIfPresent(String.self, forKey: .talkMode)),
           let mode = CallTalkMode(rawValue: raw) {
            talkMode = mode
        } else {
            talkMode = CallTalkMode.defaultValue
        }
        if let raw = (try? c.decodeIfPresent(String.self, forKey: .speechLanguage)),
           let language = CallSpeechLanguage(rawValue: raw) {
            speechLanguage = language
        } else {
            speechLanguage = CallSpeechLanguage.defaultValue
        }
    }

    /// 规范化副本（枚举已是强类型，无非法值可进；保留给调用方统一入口）。
    public func sanitized() -> CallPreferences { self }

    /// 本地上行闸门：连续模式恒允许；对讲模式只有按住期间允许。
    public func allowsUplink(isPushToTalkPressed: Bool) -> Bool {
        switch talkMode {
        case .continuous: return true
        case .pushToTalk: return isPushToTalkPressed
        }
    }

    /// UI 常驻边界声明（避免被误读为服务端能力）。
    public static let boundaryNote = "仅本机偏好：不改变对方听到的声音，不上报服务端。"
}

/// CallPreferences 的 UserDefaults 仓储（非敏感偏好；键 companion.call.prefs.v1）。
public final class CallPreferencesStore {
    public static let dataKey = "companion.call.prefs.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> CallPreferences {
        guard let data = defaults.data(forKey: Self.dataKey) else { return CallPreferences() }
        return Self.decode(data)
    }

    public func save(_ preferences: CallPreferences) {
        let sanitized = preferences.sanitized()
        guard let data = try? JSONEncoder().encode(sanitized) else { return }
        defaults.set(data, forKey: Self.dataKey)
    }

    /// 损坏数据回落默认值（不抛错、不清库）。
    public static func decode(_ data: Data) -> CallPreferences {
        (try? JSONDecoder().decode(CallPreferences.self, from: data)) ?? CallPreferences()
    }
}

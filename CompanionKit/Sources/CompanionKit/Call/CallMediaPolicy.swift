import Foundation

/// 通话视频帧参数（纯逻辑，可单测）。
///
/// 逐条复刻 Android `CallScreen.kt` 的相机帧口径：
/// - 长边上限 720px、JPEG 质量 72（`CallScreen.kt:1390-1393`：`MAX_CALL_FRAME_EDGE_PX = 720`、
///   `CALL_FRAME_JPEG_QUALITY = 72`；`:1343-1344` 注释同）；
/// - 周期上行 **5s**、缓存帧刷新 **2s**（`:1390-1391`：`CALL_FRAME_INTERVAL_MS = 5_000`、
///   `FRAME_CACHE_INTERVAL_MS = 2_000`）；2s 缓存帧由 `CallCameraFrameSource.latestCachedFrame`
///   保存并随下一次 `audio_utterance.frame` 上行（对齐 Android `FullDuplexAudioEngine.kt:318/339/537`）；
/// - 相机默认**关闭**、默认**前置**（`CallViewModel.kt:41-42` / `:52-53`：
///   `isCameraEnabled = false`、`useFrontCamera = true`）。
public enum CallVideoPolicy {
    /// 长边上限（Android `MAX_CALL_FRAME_EDGE_PX`）。
    public static let maxEdgePixels = 720
    /// JPEG 压缩质量 0~1（Android 常量 72/100）。
    public static let jpegQuality: Double = 0.72
    /// 周期上行间隔（Android `CALL_FRAME_INTERVAL_MS`）。
    public static let sendInterval: TimeInterval = 5
    /// 缓存帧刷新间隔（Android `FRAME_CACHE_INTERVAL_MS`），用于 `audio_utterance.frame` 附带快照。
    /// iOS 消费方是 `CallCameraFrameSource.latestCachedFrame`（M15a 复审 S2 后不再是死常量）。
    public static let cachedFrameInterval: TimeInterval = 2
    /// Android 默认不开相机。
    public static let defaultCameraEnabled = false
    /// Android 默认前置相机。
    public static let defaultUseFrontCamera = true

    /// 等比缩放后的像素尺寸（只缩不放，长边不超过 `maxEdge`）。
    public static func scaledSize(width: Int, height: Int, maxEdge: Int = maxEdgePixels) -> (width: Int, height: Int) {
        guard width > 0, height > 0, maxEdge > 0 else { return (max(0, width), max(0, height)) }
        let longest = max(width, height)
        guard longest > maxEdge else { return (width, height) }
        let scale = Double(maxEdge) / Double(longest)
        let scaledWidth = max(1, Int((Double(width) * scale).rounded()))
        let scaledHeight = max(1, Int((Double(height) * scale).rounded()))
        return (scaledWidth, scaledHeight)
    }
}

/// 相机帧节流器（对应 Android `ImageAnalysis` 分析器内的 `lastPeriodicSentMs` / `lastCachedAtMs`）。
///
/// 语义与 `CallScreen.kt:1166-1177` 一致：先判发送/缓存到期 → 编码 → 编码成功才记时间戳。
public struct CallFrameThrottle: Equatable, Sendable {
    public private(set) var lastSentAt: TimeInterval?
    public private(set) var lastEncodedAt: TimeInterval?

    public init(lastSentAt: TimeInterval? = nil, lastEncodedAt: TimeInterval? = nil) {
        self.lastSentAt = lastSentAt
        self.lastEncodedAt = lastEncodedAt
    }

    /// 是否到了周期上行时刻（首帧即到期）。
    public func shouldSend(at now: TimeInterval) -> Bool {
        guard let lastSentAt else { return true }
        return now - lastSentAt >= CallVideoPolicy.sendInterval
    }

    /// 是否需要编码一帧（发送到期或缓存刷新到期）。
    public func shouldEncode(at now: TimeInterval) -> Bool {
        if shouldSend(at: now) { return true }
        guard let lastEncodedAt else { return true }
        return now - lastEncodedAt >= CallVideoPolicy.cachedFrameInterval
    }

    /// 编码成功后记录（对应 Android 只在 `jpeg != null` 时更新 `lastCachedAtMs`）。
    public mutating func markEncoded(at now: TimeInterval) {
        lastEncodedAt = now
    }

    /// 上行前记录（对应 Android 只在周期发送时更新 `lastPeriodicSentMs`；Android 同样是先记后发）。
    public mutating func markSent(at now: TimeInterval) {
        lastSentAt = now
    }

    public mutating func reset() {
        lastSentAt = nil
        lastEncodedAt = nil
    }
}

/// 相机开关状态（纯逻辑）：权限被拒/能力缺失时降级为仅音频，不影响通话。
public enum CallCameraState: Equatable, Sendable {
    case off
    case requestingPermission
    case on(useFrontCamera: Bool)
    case unavailable(reason: String)
}

/// 状态机对平台层的指令。
public enum CallCameraTransition: Equatable, Sendable {
    case none
    case requestPermission
    case startCapture(useFrontCamera: Bool)
    case restartCapture(useFrontCamera: Bool)
    case stopCapture
}

/// 通话相机开关状态机（对应 Android `CallViewModel.setCameraEnabled/flipCamera` 的可见行为）。
public struct CallCameraStateMachine: Equatable, Sendable {
    public private(set) var state: CallCameraState = .off
    public private(set) var useFrontCamera: Bool

    public init(useFrontCamera: Bool = CallVideoPolicy.defaultUseFrontCamera) {
        self.useFrontCamera = useFrontCamera
    }

    public var isEnabled: Bool {
        if case .on = state { return true }
        return false
    }

    /// 用户打开相机。
    ///
    /// - Parameters:
    ///   - hasUsageDescription: Info.plist 是否配置了 `NSCameraUsageDescription`；
    ///     未配置时**不得**调用系统授权（会 TCC 崩溃），直接降级。
    ///   - permissionGranted: 当前是否已获相机权限。
    public mutating func requestEnable(hasUsageDescription: Bool, permissionGranted: Bool) -> CallCameraTransition {
        guard hasUsageDescription else {
            state = .unavailable(reason: "未配置相机权限说明，视频暂不可用（仅音频）")
            return .none
        }
        if permissionGranted {
            state = .on(useFrontCamera: useFrontCamera)
            return .startCapture(useFrontCamera: useFrontCamera)
        }
        state = .requestingPermission
        return .requestPermission
    }

    /// 系统授权弹窗结果。
    public mutating func permissionResolved(granted: Bool) -> CallCameraTransition {
        guard state == .requestingPermission else { return .none }
        if granted {
            state = .on(useFrontCamera: useFrontCamera)
            return .startCapture(useFrontCamera: useFrontCamera)
        }
        state = .unavailable(reason: "未获得相机权限，视频已降级为仅音频")
        return .none
    }

    public mutating func disable() -> CallCameraTransition {
        let wasOn = isEnabled
        state = .off
        return wasOn ? .stopCapture : .none
    }

    /// 前后置切换（仅开启时有效）。
    public mutating func flip() -> CallCameraTransition {
        guard isEnabled else { return .none }
        useFrontCamera.toggle()
        state = .on(useFrontCamera: useFrontCamera)
        return .restartCapture(useFrontCamera: useFrontCamera)
    }

    /// 通话结束/挂断：停止采集并复位。
    public mutating func callEnded() -> CallCameraTransition {
        let wasOn = isEnabled
        state = .off
        return wasOn ? .stopCapture : .none
    }

    /// 采集失败（相机被占用、会话中断）：降级为仅音频。
    public mutating func captureFailed(reason: String) -> CallCameraTransition {
        let wasOn = isEnabled
        state = .unavailable(reason: reason)
        return wasOn ? .stopCapture : .none
    }
}

/// 本地 TTS 兜底判定（对应 Android `FullDuplexAudioEngine.kt:868-891` 的 `TtsFallback` 分支）。
///
/// Android 只在服务端下发 `tts_fallback`（服务端 TTS 缺失/失败）且本地开关开启时用系统 TTS 朗读；
/// 语言串归一规则逐条对齐 `LocalTtsFallbackPlayer.kt:105-122`；语言来源按帧 `language` 优先、
/// 回落 ready 的 `effective_tts_language`（对齐 `FullDuplexAudioEngine.kt:746/749/868-871`）。
///
/// ⚠️ 本枚举里**去重窗口 / 单句长度上限 / 空白折叠**是 **iOS 额外保护（非 Android 对齐项）**：
/// Android 的 `TtsFallback` 不这样做（用 `QUEUE_FLUSH`，同一句 3s 内会重读；文本清洗走
/// `TogetherTextSanitizer.cleanForDisplay`，口径不同）。保留是为了防回声/刷屏，不得再写成"逐条对齐"。
public enum CallLocalTTSPolicy {
    /// 同一句在此时长内不重复朗读 —— **iOS 额外保护（非 Android 对齐项）**，防回声/重复帧循环。
    public static let dedupeWindow: TimeInterval = 3
    /// 单句朗读上限 —— **iOS 额外保护（非 Android 对齐项）**，防异常长文本轰炸。
    public static let maxSpokenCharacters = 500

    /// 待朗读文本：优先 `text`，缺失时用 `displayText`；去空白、合并换行、截断。
    /// 空白折叠/截断是 **iOS 额外保护（非 Android 对齐项）**，与 `TogetherTextSanitizer.cleanForDisplay` 不同。
    public static func spokenText(text: String, displayText: String?) -> String? {
        let primary = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = displayText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = primary.isEmpty ? fallback : primary
        guard !raw.isEmpty else { return nil }
        let collapsed = raw
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(maxSpokenCharacters))
    }

    /// 是否应当本地朗读。
    public static func shouldSpeak(
        text: String,
        displayText: String?,
        userEnabled: Bool,
        serverTTSEnabled: Bool,
        lastSpokenText: String?,
        lastSpokenAt: TimeInterval?,
        now: TimeInterval
    ) -> Bool {
        guard userEnabled, serverTTSEnabled else { return false }
        guard let spoken = spokenText(text: text, displayText: displayText) else { return false }
        if let lastSpokenText, lastSpokenText == spoken, let lastSpokenAt, now - lastSpokenAt < dedupeWindow {
            return false
        }
        return true
    }

    /// 语言串归一（Android `applyLanguage`）：zh/ja/en/ko 四族，其余回落简体中文。
    public static func resolveLanguage(_ raw: String?) -> String {
        let code = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch code {
        case "ja", "ja-jp", "ja_jp", "jp":
            return "ja-JP"
        case "en", "en-us", "en_us":
            return "en-US"
        case "ko", "ko-kr", "ko_kr", "kr":
            return "ko-KR"
        default:
            return "zh-CN"
        }
    }
}

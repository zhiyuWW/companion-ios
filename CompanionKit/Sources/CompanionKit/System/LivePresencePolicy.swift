import Foundation

/// iOS 独有「此刻状态」预设（对接 CEP v2 `POST /device/life-signals` 含 `removed_card_keys` 即时撤销）。
///
/// 纯值类型（Foundation-only，遵守 R4）：用户一键点亮后立刻经 `POST /device/life-signals`
/// 注入伴侣的 Zone C `<companion_scene>`，再点一次或到期时自动发送 `removed_card_keys` 清除。
public enum UserPresencePreset: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case focus
    case commute
    case meal
    case rest
    case music
    case workout

    public var id: String { rawValue }

    /// 唯一稳定卡片键，供 CEP v2 `LifeSignalBuffer` 覆盖更新与 `removed_card_keys` 精确移除。
    public var cardKey: String { "ios.presence.\(rawValue)" }

    public var title: String {
        switch self {
        case .focus: return "专注中"
        case .commute: return "在路上"
        case .meal: return "吃饭中"
        case .rest: return "小憩一下"
        case .music: return "听歌放松"
        case .workout: return "运动中"
        }
    }

    public var symbolName: String {
        switch self {
        case .focus: return "laptopcomputer"
        case .commute: return "tram.fill"
        case .meal: return "fork.knife"
        case .rest: return "moon.zzz.fill"
        case .music: return "headphones"
        case .workout: return "figure.run"
        }
    }

    public var kind: String {
        switch self {
        case .focus: return "focus"
        case .commute: return "commute"
        case .meal: return "meal"
        case .rest: return "rest"
        case .music: return "media"
        case .workout: return "workout"
        }
    }

    public var category: String {
        switch self {
        case .focus: return "work"
        case .commute: return "travel"
        case .meal, .rest, .music, .workout: return "lifestyle"
        }
    }

    public var stage: String {
        switch self {
        case .focus: return "deep_focus"
        case .commute: return "on_the_way"
        case .meal: return "dining"
        case .rest: return "resting"
        case .music: return "listening"
        case .workout: return "exercising"
        }
    }

    /// 默认持续时长（分钟）；到期后服务端 TTL 自动过期，客户端亦自动收起。
    public var defaultDurationMinutes: Int {
        switch self {
        case .focus: return 60
        case .commute: return 45
        case .meal: return 40
        case .rest: return 30
        case .music: return 45
        case .workout: return 50
        }
    }

    /// 生成上报给 CEP v2 `LifeSignalBuffer` 的中文摘要（不超过 160 字上限）。
    public func summary(customNote: String? = nil, durationMinutes: Int? = nil) -> String {
        let base: String
        switch self {
        case .focus: base = "用户正在专注工作或学习"
        case .commute: base = "用户正在出门或通勤路上"
        case .meal: base = "用户正在吃饭"
        case .rest: base = "用户正在小憩放松"
        case .music: base = "用户正在戴耳机听歌放松"
        case .workout: base = "用户正在运动健身"
        }
        let note = (customNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let mins = max(5, min(durationMinutes ?? defaultDurationMinutes, 360))
        let combined = note.isEmpty ? "\(base)（预计约 \(mins) 分钟）" : "\(base)：\(note)（预计约 \(mins) 分钟）"
        return String(combined.prefix(150))
    }
}

/// 当前已点亮的「此刻状态」持久化快照。
public struct ActiveUserPresence: Codable, Equatable, Sendable {
    public let preset: UserPresencePreset
    public let customNote: String?
    public let startedAt: Date
    public let expiresAt: Date

    public init(
        preset: UserPresencePreset,
        customNote: String? = nil,
        startedAt: Date = Date(),
        durationMinutes: Int? = nil
    ) {
        self.preset = preset
        let trimmed = customNote?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customNote = (trimmed?.isEmpty == false) ? trimmed : nil
        self.startedAt = startedAt
        let mins = max(5, min(durationMinutes ?? preset.defaultDurationMinutes, 360))
        self.expiresAt = startedAt.addingTimeInterval(TimeInterval(mins * 60))
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        now >= expiresAt
    }

    public func remainingMinutes(at now: Date = Date()) -> Int {
        max(0, Int(ceil(expiresAt.timeIntervalSince(now) / 60.0)))
    }
}

/// CEP v2 生活信号卡片原子切换/撤销构造器（纯函数）。
public enum PresenceLifeSignalBuilder {
    /// 点亮新状态：自动将旧状态的 `card_key` 放入 `removed_card_keys`，实现服务端单请求原子替换。
    public static func activateBatch(
        _ active: ActiveUserPresence,
        replacing previous: ActiveUserPresence? = nil,
        systemContext: SystemContextSignalPayload? = nil,
        now: Date = Date()
    ) -> LifeSignalBatchRequest {
        let ts = now.timeIntervalSince1970
        let remainingSec = max(300, Int(active.expiresAt.timeIntervalSince(now).rounded()))
        let remainingMin = max(1, Int(ceil(Double(remainingSec) / 60.0)))
        let card = LifeSignalCardPayload(
            cardKey: active.preset.cardKey,
            kind: active.preset.kind,
            category: active.preset.category,
            stage: active.preset.stage,
            summary: active.preset.summary(customNote: active.customNote, durationMinutes: remainingMin),
            isOngoing: true,
            ttlSeconds: remainingSec,
            capturedAt: ts
        )
        var removed: [String] = []
        if let prev = previous, prev.preset != active.preset {
            removed.append(prev.preset.cardKey)
        }
        return LifeSignalBatchRequest(
            capturedAt: ts,
            detailLevel: "balanced",
            proactiveTravelMode: active.preset == .commute ? "en_route" : "minimal_quiet",
            cards: [card],
            removedCardKeys: removed,
            systemContext: systemContext
        )
    }

    /// 撤销当前状态：发空 `cards` + `removed_card_keys` 立即从 CEP v2 `LifeSignalBuffer` 移除。
    public static func clearBatch(
        removing preset: UserPresencePreset,
        systemContext: SystemContextSignalPayload? = nil,
        now: Date = Date()
    ) -> LifeSignalBatchRequest {
        LifeSignalBatchRequest(
            capturedAt: now.timeIntervalSince1970,
            detailLevel: "balanced",
            proactiveTravelMode: "minimal_quiet",
            cards: [],
            removedCardKeys: [preset.cardKey],
            systemContext: systemContext
        )
    }
}

/// 锁屏实时活动 & 灵动岛的纯值展示模型（Foundation-only，供 App/Widget 渲染与单测共享）。
public struct CompanionLiveActivitySnapshot: Codable, Hashable, Sendable {
    public enum Mode: String, Codable, Hashable, Sendable {
        case withYou
        case voiceActive
        case watchTogether
        case cuaDesktop
        case userPresence
        case touchCompanion
    }

    public let companionName: String
    public let mode: Mode
    public let headline: String
    public let detail: String
    public let symbolName: String
    public let startedAt: Date
    public let endsAt: Date?

    public init(
        companionName: String,
        mode: Mode,
        headline: String,
        detail: String,
        symbolName: String,
        startedAt: Date = Date(),
        endsAt: Date? = nil
    ) {
        let trimmedName = companionName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.companionName = trimmedName.isEmpty ? "陪伴伙伴" : String(trimmedName.prefix(24))
        self.mode = mode
        self.headline = String(headline.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        self.detail = String(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.symbolName = symbolName.isEmpty ? "sparkles" : symbolName
        self.startedAt = startedAt
        self.endsAt = endsAt
    }

    /// 根据当前「与你」房间实时态归一化生成灵动岛快照。
    public static func forWithYou(
        companionName: String,
        isVoiceActive: Bool,
        watchTitle: String?,
        isCUAActive: Bool,
        cuaAppName: String?,
        cuaAction: String?,
        isTouchInteractive: Bool = false,
        touchMoodHint: String? = nil,
        startedAt: Date
    ) -> CompanionLiveActivitySnapshot {
        if isTouchInteractive {
            let hint = touchMoodHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return CompanionLiveActivitySnapshot(
                companionName: companionName,
                mode: .touchCompanion,
                headline: "牵手互动中",
                detail: hint.isEmpty ? "轻触画面与 \(companionName) 互动" : hint,
                symbolName: "hand.raised.fingers.spread.fill",
                startedAt: startedAt
            )
        }
        if let title = watchTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return CompanionLiveActivitySnapshot(
                companionName: companionName,
                mode: .watchTogether,
                headline: "一起看中",
                detail: title,
                symbolName: "play.tv.fill",
                startedAt: startedAt
            )
        }
        if isCUAActive {
            let app = cuaAppName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let act = cuaAction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = !app.isEmpty ? "\(app) · \(act.isEmpty ? "正在操作" : act)" : (act.isEmpty ? "正在操作电脑" : act)
            return CompanionLiveActivitySnapshot(
                companionName: companionName,
                mode: .cuaDesktop,
                headline: "正在操作电脑",
                detail: detail,
                symbolName: "macbook",
                startedAt: startedAt
            )
        }
        if isVoiceActive {
            return CompanionLiveActivitySnapshot(
                companionName: companionName,
                mode: .voiceActive,
                headline: "语音连线中",
                detail: "与 \(companionName) 实时对话",
                symbolName: "waveform",
                startedAt: startedAt
            )
        }
        return CompanionLiveActivitySnapshot(
            companionName: companionName,
            mode: .withYou,
            headline: "与你相伴中",
            detail: "随时开口或发消息",
            symbolName: "sparkles",
            startedAt: startedAt
        )
    }

    public static func forPresence(
        companionName: String,
        active: ActiveUserPresence
    ) -> CompanionLiveActivitySnapshot {
        CompanionLiveActivitySnapshot(
            companionName: companionName,
            mode: .userPresence,
            headline: active.preset.title,
            detail: active.customNote ?? "已告诉 \(companionName)",
            symbolName: active.preset.symbolName,
            startedAt: active.startedAt,
            endsAt: active.expiresAt
        )
    }
}

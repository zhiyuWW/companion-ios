import Foundation

/// 一起工作（工作间）WebView 视觉增强的**纯逻辑**（D8 逐字移植 Android `WorkRoomWebEnhancer.kt:13`）。
///
/// 上游链路：
/// 1. `CompanionNavHost.kt:583-592` 的 `WorkRoomScreen` 以 `roleName = companionDisplayName`、
///    `isDark = colors.isDark` 构造脚本（`remember(roleName, colors.isDark)`），交给
///    `SafeWebView(url = roomUrl, onPageFinishedScript = polishScript)`（`CompanionNavHost.kt:635-643`）。
/// 2. `SafeWebView.kt:375-385` 在 **onPageFinished** 注入：`finishedUrl != "about:blank"` 且
///    `SafeWebViewOriginGuard.isSameOrigin(trustedOrigin, finishedUrl)` 才 `evaluateJavascript`
///    （`runCatching` 包裹，注入失败不影响页面）。
/// 3. 脚本做两件事：插入/刷新 `#companion-android-work-polish` 样式表（Botanical Warm Paper
///    深浅两套 CSS 覆盖，修 4 段模式切换横排换行/pill 溢出/`.work-context-list` 对齐），
///    并把 `#brandName` / `#workBotName` / `#callName` / `#cameraBotName` 里残留的 ASCII
///    persona slug 换成本地显示名；`MutationObserver` 防止 WebSocket `ready` 帧把标题刷回内部 ID。
///
/// 本文件只产字符串与判定（Foundation-only，R4）；`WKUserScript` / 导航生命周期注入在 App 层
/// （`CompanionApp/Together/WorkRoomModel.swift`）。
public enum WorkRoomWebEnhancer {

    /// 注入的 `<style>` 元素 id（上游 `STYLE_ELEMENT_ID`，逐字）。
    public static let styleElementID = "companion-android-work-polish"

    /// 角色名为空时的兜底显示名（上游 `buildPolishScript` 的 `roleName.trim().ifBlank { "伙伴" }`）。
    public static let fallbackRoleName = "伙伴"

    /// ASCII persona slug 判定（上游 `ASCII_SLUG_REGEX = ^[a-z0-9_\-]{2,32}$ + IGNORE_CASE`）。
    public static func looksLikeRawPersonaSlug(_ raw: String) -> Bool {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        return clean.range(of: "^[a-z0-9_\\-]{2,32}$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// JS 字符串字面量转义（上游 `escapeJsString`：只处理反斜杠、双引号、换行/回车/Tab、U+2028/U+2029）。
    public static func escapeJSString(_ raw: String) -> String {
        var out = "\""
        out.reserveCapacity(raw.count + 16)
        for ch in raw {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{2028}": out += "\\u2028"
            case "\u{2029}": out += "\\u2029"
            default: out.append(ch)
            }
        }
        out += "\""
        return out
    }

    /// 生成 Botanical Warm Paper 肤色的 WebView CSS 覆盖（上游 `buildBotanicalWorkCss`，逐字）。
    ///
    /// - Parameter isDark: 上游 `colors.isDark`（iOS 由 `@Environment(\.colorScheme)` 映射）。
    public static func buildBotanicalWorkCSS(isDark: Bool) -> String {
        let bg = isDark ? "#111A16" : "#F4F7F3"
        let surface = isDark ? "#1A2621" : "#FFFFFF"
        let surface2 = isDark ? "#22312B" : "#EBF1EB"
        let text = isDark ? "#EFF5F0" : "#1D2621"
        let muted = isDark ? "#A4B3AA" : "#627067"
        let line = isDark ? "#2E4038" : "#D9E2DA"
        let green = isDark ? "#6EC99B" : "#1E6B4B"
        let greenStrong = isDark ? "#83D7AC" : "#16553B"
        let greenSoft = isDark ? "#1D362B" : "#E3F1E9"
        return """
        :root {
          --bg: \(bg);
          --surface: \(surface);
          --surface-2: \(surface2);
          --text: \(text);
          --muted: \(muted);
          --line: \(line);
          --green: \(green);
          --green-strong: \(greenStrong);
          --green-soft: \(greenSoft);
        }
        html, body {
          background: var(--bg) !important;
          color: var(--text) !important;
          overflow-x: hidden !important;
        }
        .topbar {
          position: sticky !important;
          top: 8px !important;
          width: calc(100% - 20px) !important;
          margin: 8px auto 0 !important;
          padding: 10px 12px !important;
          border-radius: 20px !important;
          grid-template-columns: minmax(0, 1fr) auto !important;
          gap: 10px !important;
          box-shadow: 0 8px 24px rgba(24, 38, 30, 0.08) !important;
        }
        .topbar .brand {
          gap: 10px !important;
        }
        .topbar .brand img {
          width: 38px !important;
          height: 38px !important;
        }
        .topbar .brand strong {
          font-size: 14px !important;
          font-weight: 700 !important;
        }
        .topbar .top-actions {
          grid-column: 2 !important;
          grid-row: 1 !important;
          gap: 6px !important;
        }
        .topbar .top-actions .icon-button {
          width: 36px !important;
          height: 36px !important;
          border-radius: 12px !important;
        }
        .topbar .mode-tabs,
        .topbar .mode-tabs.has-work,
        .topbar .mode-tabs.has-novel,
        .topbar .mode-tabs.has-work.has-novel {
          grid-row: 2 !important;
          grid-column: 1 / -1 !important;
          width: 100% !important;
          height: 42px !important;
          display: flex !important;
          align-items: center !important;
          gap: 3px !important;
          padding: 3px !important;
          border-radius: 999px !important;
          overflow: hidden !important;
          background: var(--surface-2) !important;
        }
        .topbar .mode-tabs button {
          flex: 1 1 0 !important;
          min-width: 0 !important;
          height: 36px !important;
          padding: 0 6px !important;
          gap: 4px !important;
          border-radius: 999px !important;
          font-size: 12.5px !important;
          line-height: 1 !important;
          white-space: nowrap !important;
          overflow: hidden !important;
          text-overflow: ellipsis !important;
        }
        .topbar .mode-tabs button svg {
          width: 14px !important;
          height: 14px !important;
          flex: 0 0 auto !important;
        }
        .topbar .mode-tabs button span {
          display: inline !important;
          white-space: nowrap !important;
          overflow: hidden !important;
          text-overflow: ellipsis !important;
        }
        .topbar .mode-tabs button.active {
          height: 36px !important;
          background: var(--surface) !important;
          color: var(--green) !important;
          font-weight: 700 !important;
          box-shadow: 0 2px 8px rgba(20, 36, 28, 0.10) !important;
        }
        body[data-mode="work"] {
          height: auto !important;
          min-height: 100dvh !important;
          overflow-y: auto !important;
          padding-bottom: 86px !important;
        }
        body[data-mode="work"] .work-view {
          position: static !important;
          inset: auto !important;
          height: auto !important;
          min-height: 0 !important;
          display: flex !important;
          flex-direction: column !important;
          gap: 12px !important;
          padding: 12px 10px 16px !important;
          overflow: visible !important;
        }
        .work-overview,
        .work-conversation {
          border-radius: 20px !important;
          border: 1px solid var(--line) !important;
          background: var(--surface) !important;
          box-shadow: 0 6px 20px rgba(24, 38, 30, 0.06) !important;
          overflow: hidden !important;
        }
        .work-heading {
          padding: 16px 16px 12px !important;
        }
        .work-subtitle {
          margin: 12px 0 0 !important;
          font-size: 12px !important;
          letter-spacing: 0.02em !important;
        }
        .work-context-list {
          padding: 8px 12px 12px !important;
          display: flex !important;
          flex-direction: column !important;
          gap: 6px !important;
          overflow: visible !important;
        }
        .work-context-list > div {
          display: grid !important;
          grid-template-columns: 74px minmax(0, 1fr) !important;
          align-items: baseline !important;
          gap: 10px !important;
          padding: 9px 12px !important;
          border-bottom: 0 !important;
          border-radius: 12px !important;
          background: color-mix(in srgb, var(--surface-2) 55%, transparent) !important;
        }
        .work-context-list > div.work-goal-row {
          background: color-mix(in srgb, var(--green-soft) 72%, transparent) !important;
          border: 1px solid color-mix(in srgb, var(--green) 16%, transparent) !important;
        }
        .work-context-list dt {
          font-size: 12px !important;
          color: var(--muted) !important;
          white-space: nowrap !important;
        }
        .work-context-list dd {
          font-size: 13px !important;
          line-height: 1.45 !important;
          color: var(--text) !important;
        }
        .work-presence {
          grid-template-columns: 40px minmax(0, 1fr) 44px 38px !important;
          gap: 10px !important;
          padding: 12px 16px !important;
          background: color-mix(in srgb, var(--surface-2) 65%, var(--surface)) !important;
        }
        .work-presence img {
          width: 40px !important;
          height: 40px !important;
        }
        .work-presence .round-control,
        .work-presence .round-control.primary {
          width: 44px !important;
          height: 44px !important;
        }
        .work-presence .icon-button {
          width: 38px !important;
          height: 38px !important;
          border-radius: 12px !important;
        }
        .work-conversation {
          min-height: 180px !important;
        }
        .work-conversation-heading {
          padding: 14px 16px 11px !important;
        }
        .work-conversation .transcript {
          min-height: 120px !important;
          max-height: 36vh !important;
          padding: 12px 14px !important;
        }
        body[data-mode="work"] .message-composer {
          position: fixed !important;
          left: 12px !important;
          right: 12px !important;
          bottom: 10px !important;
          width: auto !important;
          min-height: 54px !important;
          padding: 6px 6px 6px 18px !important;
          border-radius: 999px !important;
          box-shadow: 0 10px 28px rgba(20, 36, 28, 0.14) !important;
        }
        body[data-mode="work"] .send-button {
          width: 42px !important;
          height: 42px !important;
        }
        """
    }

    /// 生成页面加载完成后注入的 IIFE 脚本（上游 `buildPolishScript`，逐字）。
    ///
    /// - Parameters:
    ///   - roleName: 本地显示名；空/空白回落 `fallbackRoleName`（上游 `ifBlank { "伙伴" }`）。
    ///   - isDark: 深浅肤色开关（决定 CSS 变量）。
    public static func buildPolishScript(roleName: String, isDark: Bool) -> String {
        let safeName = roleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferredName = safeName.isEmpty ? fallbackRoleName : safeName
        let escapedNameJSON = escapeJSString(preferredName)
        let escapedCSSJSON = escapeJSString(buildBotanicalWorkCSS(isDark: isDark))
        return """
        (function() {
          try {
            var STYLE_ID = '\(styleElementID)';
            var styleEl = document.getElementById(STYLE_ID);
            if (!styleEl) {
              styleEl = document.createElement('style');
              styleEl.id = STYLE_ID;
              (document.head || document.documentElement).appendChild(styleEl);
            }
            styleEl.textContent = \(escapedCSSJSON);

            var preferredName = \(escapedNameJSON);
            var slugPattern = /^[a-z0-9_-]{2,32}$/i;
            function shouldReplaceName(text) {
              var clean = String(text || '').trim();
              if (!clean || clean === preferredName) return false;
              if (clean === '我会和你在一起') return false;
              return slugPattern.test(clean);
            }
            function syncDisplayNames() {
              if (!preferredName || preferredName === '伙伴') return;
              var ids = ['brandName', 'workBotName', 'callName', 'cameraBotName'];
              for (var i = 0; i < ids.length; i++) {
                var el = document.getElementById(ids[i]);
                if (el && shouldReplaceName(el.textContent)) {
                  el.textContent = preferredName;
                }
              }
            }
            syncDisplayNames();
            if (!window.__companionWorkNameObserver) {
              var target = document.body || document.documentElement;
              if (target && typeof MutationObserver !== 'undefined') {
                var obs = new MutationObserver(function() { syncDisplayNames(); });
                obs.observe(target, { childList: true, subtree: true, characterData: true });
                window.__companionWorkNameObserver = obs;
              }
            }
          } catch (e) {}
        })();
        """
    }

    /// 注入判定（上游 `SafeWebView.kt:375-385`）：脚本非空、页面不是 `about:blank`、
    /// 且完成加载的 URL 与受信任房间 URL **严格同源**（scheme + host + 有效端口）。
    public static func shouldInject(script: String, trustedRoomURL: String?, finishedURL: String?) -> Bool {
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard let finished = finishedURL, finished != "about:blank" else { return false }
        return isSameOrigin(trusted: trustedRoomURL, candidate: finished)
    }

    /// 严格同源判定（上游 `SafeWebViewOriginGuard.isSameOrigin`：受信任 origin 为 nil 一律 false）。
    public static func isSameOrigin(trusted: String?, candidate: String?) -> Bool {
        guard let trustedOrigin = origin(of: trusted), let candidateOrigin = origin(of: candidate) else {
            return false
        }
        return trustedOrigin == candidateOrigin
    }

    /// 提取 origin（上游 `SafeWebViewOriginGuard.extractOrigin`：scheme 只认 http/https，host 非空，
    /// 未显式端口按 scheme 补 443/80）。
    public static func origin(of rawURL: String?) -> WorkRoomOrigin? {
        guard let raw = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        let explicitPort = components.port ?? -1
        let port = explicitPort > 0 ? explicitPort : (scheme == "https" ? 443 : 80)
        return WorkRoomOrigin(scheme: scheme, host: host, port: port)
    }
}

/// WebView 同源三元组（上游 `WebOrigin`）。
public struct WorkRoomOrigin: Equatable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int

    public init(scheme: String, host: String, port: Int) {
        self.scheme = scheme
        self.host = host
        self.port = port
    }
}

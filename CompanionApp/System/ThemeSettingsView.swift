import SwiftUI
import CompanionKit

/// 颜色桥：把 CompanionKit 的纯值颜色转成 SwiftUI Color（UI 类型只允许出现在 App/Features 层，R4）。
enum CompanionColorBridge {
    static func color(_ hex: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }

    static func color(_ color: SRGBColor) -> Color {
        Color(.sRGB, red: color.red, green: color.green, blue: color.blue)
    }
}

/// M13b-⑦ 主题页模型：只做持久化 + 调色板取用；算法全在
/// CompanionKit/System/CompanionThemeEngine.swift（纯计算，可单测）。
/// 持久化只用 UserDefaults 非敏感偏好（R7：不含令牌）。
@Observable
final class ThemeSettingsModel {
    private(set) var preference: ThemePreference
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: ThemePreference.storageKey),
           let decoded = try? JSONDecoder().decode(ThemePreference.self, from: data) {
            self.preference = decoded
        } else {
            self.preference = ThemePreference()
        }
    }

    var theme: CompanionTheme { preference.theme }

    /// 动态主题的种子色；静态主题为 nil。
    var seedHex: UInt32? { preference.seedHex }

    /// 主题偏好变更通知（跨实例同步用；RootView 与设置页各持一个实例）。
    static let preferenceDidChange = Notification.Name("companion.theme.preferenceDidChange")

    func palette(isDark: Bool) -> ThemePalette { preference.palette(isDark: isDark) }

    /// M24：全局 tint 与设置页共用 DesignTokens.tintColor 这一条取色链，
    /// 参数只是 ThemePreference（theme + seedHex），不再各自拼调色板。
    func accentColor(isDark: Bool) -> Color {
        DesignTokens.tintColor(theme: preference.theme, isDark: isDark, seed: preference.seedHex)
    }

    /// 从 UserDefaults 重新读取（收到其它实例的变更通知后调用）。
    func reload() {
        if let data = defaults.data(forKey: ThemePreference.storageKey),
           let decoded = try? JSONDecoder().decode(ThemePreference.self, from: data) {
            preference = decoded
        }
    }

    func select(_ theme: CompanionTheme) {
        apply(ThemePreference(theme: theme, seedHex: preference.seedHex))
    }

    func setSeed(_ hex: UInt32) {
        apply(ThemePreference(theme: .avatarDynamic, seedHex: hex))
    }

    private func apply(_ next: ThemePreference) {
        preference = next
        if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: ThemePreference.storageKey)
        }
        NotificationCenter.default.post(name: Self.preferenceDidChange, object: nil)
    }
}

/// 主题预设页（入口在设置页 APPEARANCE 分区）。
///
/// 上游证据：ui/theme/AvatarDynamicThemeEngine.kt:56（object 入口）、:357 generateAccentSwatch、
/// :426 generateBotanicalColors；7 套静态色板 PrivacySettings.kt:16-22 + docs/03-design-system.md §2.2。
/// M28 起头像像素采样已接入：CoreGraphics 解码在 App 层（AvatarSeedImageLoader），
/// 96px 降采样 / 36 色相桶 / 灰度兜底在 CompanionKit AvatarSeedSampler（逐条复刻 :181-288）。
struct ThemeSettingsView: View {
    let model: ThemeSettingsModel
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("主题色只影响强调色与卡片描边；背景与正文仍由系统深浅色决定。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                preview

                tokensSection

                Text("主题预设").font(.subheadline.weight(.semibold))
                VStack(spacing: 8) {
                    ForEach(CompanionTheme.allCases) { theme in
                        Button { model.select(theme) } label: { row(theme) }
                            .buttonStyle(.plain)
                    }
                }

                Text("随伙伴头像取色").font(.subheadline.weight(.semibold))
                Toggle(isOn: Binding(
                    get: { model.theme == .avatarDynamic },
                    set: { setDynamicAvatarTheme($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("随伙伴头像自动取色").font(.subheadline.weight(.medium))
                        Text(model.theme == .avatarDynamic
                            ? "已按当前伙伴头像柔和染色（仅作用于 App 内；桌面小组件使用固定色板，不随主题取色）"
                            : "一键提取伙伴头像主色，自动校准护眼对比度")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("theme-dynamic-avatar-toggle")
                Text("采样：96×96 降采样 + 36 色相桶加权（AvatarDynamicThemeEngine.kt:181-288 复刻）；头像来自设置页「本地伙伴头像裁剪」。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(18)
        }
        .navigationTitle("主题预设")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var preview: some View {
        let palette = model.palette(isDark: isDark)
        return VStack(alignment: .leading, spacing: 10) {
            Text("预览").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Text("强调按钮")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CompanionColorBridge.color(palette.accentOnPrimary))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(CompanionColorBridge.color(palette.accentPrimary), in: Capsule())
                Text("卡片")
                    .font(.subheadline)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(CompanionColorBridge.color(palette.accentSoft), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(CompanionColorBridge.color(palette.accentBorder)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CompanionColorBridge.color(palette.accentSoft).opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
    }

    private func row(_ theme: CompanionTheme) -> some View {
        let palette = model.palette(isDark: isDark)
        let selected = model.theme == theme && (theme != .avatarDynamic || model.seedHex == nil)
        let swatch: Color = CompanionColorBridge.color(
            theme.isDynamic ? palette.accentPrimary.hex
                : (isDark ? (theme.darkAccentHex ?? 0) : (theme.lightAccentHex ?? 0))
        )
        return HStack(spacing: 12) {
            Circle().fill(swatch).frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(theme.title).font(.subheadline.weight(.medium))
                Text(theme.isDynamic ? "由种子色生成（WCAG 校准）" : "静态色板")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if model.theme == theme {
                Image(systemName: "checkmark").foregroundStyle(
                DesignTokens.color(.accentPrimary, theme: model.theme, isDark: isDark, seed: model.seedHex)
            )
            }
        }
        .padding(.vertical, 8).padding(.horizontal, 12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DesignTokens.cornerRadius(.small)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? CompanionColorBridge.color(palette.accentBorder) : .clear))
        .contentShape(Rectangle())
    }

    /// M21：把 29 语义色 / 5 档圆角 / 12 档字号在真实生产页（设置 → 主题预设）渲染出来，
    /// 既是设计走查入口，也保证 token 不是 claimed-but-unwired 的死代码。
    private var tokensSection: some View {
        let theme = model.theme
        let seed = model.seedHex
        let colors = DesignTokens.allColors(theme: theme, isDark: isDark, seed: seed)
        return VStack(alignment: .leading, spacing: 10) {
            Text("设计 token（M21）")
                .font(DesignTokens.font(.titleSmall))
                .foregroundStyle(DesignTokens.color(.textPrimary, theme: theme, isDark: isDark, seed: seed))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                ForEach(colors, id: \.0) { token, color in
                    RoundedRectangle(cornerRadius: DesignTokens.cornerRadius(.extraSmall))
                        .fill(color)
                        .frame(height: 22)
                        .overlay(
                            RoundedRectangle(cornerRadius: DesignTokens.cornerRadius(.extraSmall))
                                .strokeBorder(DesignTokens.color(.hairlineRim, theme: theme, isDark: isDark, seed: seed))
                        )
                        .accessibilityLabel(token.rawValue)
                }
            }
            HStack(spacing: 8) {
                ForEach(CornerRadiusToken.allCases) { token in
                    RoundedRectangle(cornerRadius: DesignTokens.cornerRadius(token))
                        .fill(DesignTokens.color(.accentSoft, theme: theme, isDark: isDark, seed: seed))
                        .frame(width: 34, height: 30)
                        .overlay(
                            RoundedRectangle(cornerRadius: DesignTokens.cornerRadius(token))
                                .strokeBorder(DesignTokens.color(.accentBorder, theme: theme, isDark: isDark, seed: seed))
                        )
                }
                Spacer()
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(TypographyToken.allCases) { token in
                    Text(token.rawValue)
                        .font(DesignTokens.font(token))
                        .tracking(DesignTokens.tracking(token))
                        .foregroundStyle(
                            DesignTokens.color(.textSecondary, theme: theme, isDark: isDark, seed: seed)
                        )
                }
            }
        }
        .padding(14)
        .background(
            DesignTokens.color(.frostedCard, theme: theme, isDark: isDark, seed: seed),
            in: RoundedRectangle(cornerRadius: DesignTokens.cornerRadius(.medium))
        )
    }

    /// A14：开关打开时从本地自选头像采样种子色；没有本地头像时回落静态玉色板主色
    /// （如实降级：iOS 没有「已同步电脑端头像」的本地缓存文件，上游第三优先级不可用）。
    private func setDynamicAvatarTheme(_ enabled: Bool) {
        guard enabled else {
            model.select(.botanicalJade)
            return
        }
        if let hex = Self.localAvatarSeedHex() {
            model.setSeed(hex)
        } else {
            model.setSeed(AvatarSeedSampler.fallbackSeed.hex)
        }
    }

    private static func localAvatarSeedHex() -> UInt32? {
        let key = SettingsStore().load().customAvatarPath
        guard !key.isEmpty else { return nil }
        return AvatarSeedImageLoader.seedHex(
            from: SettingsModel.customMediaDirectory.appendingPathComponent(key)
        )
    }
}

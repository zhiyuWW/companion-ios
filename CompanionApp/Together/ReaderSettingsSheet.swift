import SwiftUI
import CompanionKit

/// 一起读「阅读排版与护眼」sheet（M48）。
///
/// 上游：feature/together/ReadTogetherScreen.kt:1201-1335 的 ReaderTypographySettingsSheet
/// （字号 A−/A+ 步进 1.5sp、行距三档分段、字体样式三档分段、4 套纸纹色块、护眼暖光滤镜 /
/// 自动滚屏开关）+ 工具栏入口 :339-346。取值域/默认值/持久化在
/// CompanionKit/Sources/CompanionKit/Together/ReaderSettings.swift（纯逻辑，R4）。
///
/// 设计语言：分段用系统 Picker(.segmented)、开关用原生 Toggle（不做自造卡片），
/// 纸纹色块圆角取 DesignTokens.cornerRadius(.small)（12pt，对齐上游 12dp），
/// 选中描边用全局 accent（Color.accentColor 即根视图施加的 DesignTokens tint）。
/// 纸纹 5 色不在 29 语义槽内（上游读者本地色），经 DesignTokens.color(SRGBAColor) 转换，
/// 视图层不写 hex。
struct ReaderSettingsSheet: View {
    @Bindable var model: ReadTogetherModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ReaderSettingsForm(settings: Binding(get: { model.readerSettings }, set: model.saveReaderSettings))
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 独立偏好入口不持有房间模型，也不建连。
struct StandaloneReaderPreferences: View {
    @State private var settings = ReaderSettingsStore().load()

    var body: some View {
        ReaderSettingsForm(settings: $settings)
            .onChange(of: settings) { _, value in ReaderSettingsStore().save(value) }
    }
}

private struct ReaderSettingsForm: View {
    @Binding var settings: ReaderSettings
    @ScaledMetric(relativeTo: .callout) private var swatchWidth: CGFloat = 66

    var body: some View {
        Form {
            Section("排版") {
                fontSizeRow
                Picker("行距", selection: $settings.lineSpacing) {
                    ForEach(ReaderLineSpacing.allCases, id: \.self) { spacing in
                        Text(spacing.title).tag(spacing)
                    }
                }
                .pickerStyle(.segmented)
                Picker("字体样式", selection: $settings.fontChoice) {
                    ForEach(ReaderFontChoice.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                paperThemeRow
            }

            Section {
                Toggle("护眼暖光滤镜", isOn: $settings.eyeCareFilter)
                    .accessibilityIdentifier("reader-settings-eyecare")
                Toggle("自动滚屏", isOn: $settings.autoScroll)
                    .accessibilityIdentifier("reader-settings-autoscroll")
            } header: {
                Text("护眼与滚屏")
            } footer: {
                Text("护眼模式会为阅读页添加暖色滤镜。打开自动滚屏后，正文会缓慢向上滚动。")
                    .font(.caption)
            }
        }
        .navigationTitle("阅读排版与护眼")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - 字号

    private var fontSizeRow: some View {
        Stepper(
            onIncrement: settings.fontSize < ReaderFontSize.maximum ? {
                settings = settings.adjustingFontSize(by: ReaderFontSize.step)
            } : nil,
            onDecrement: settings.fontSize > ReaderFontSize.minimum ? {
                settings = settings.adjustingFontSize(by: -ReaderFontSize.step)
            } : nil
        ) {
            LabeledContent("字号", value: settings.fontSize.formatted(.number.precision(.fractionLength(0...1))))
        }
        .accessibilityValue(settings.fontSize.formatted(.number.precision(.fractionLength(0...1))))
    }

    // MARK: - 纸纹主题

    private var paperThemeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("护眼纸纹主题")
                .font(.footnote)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: swatchWidth), spacing: 8)], spacing: 8) {
                ForEach(ReaderPaperTheme.allCases, id: \.self) { theme in
                    paperSwatch(theme)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func paperSwatch(_ theme: ReaderPaperTheme) -> some View {
        let palette = theme.palette
        let selected = settings.paperTheme == theme
        let shape = RoundedRectangle(cornerRadius: DesignTokens.cornerRadius(.small), style: .continuous)
        return Button {
            settings.paperTheme = theme
        } label: {
            Text(theme.title)
                .font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(DesignTokens.color(palette.textPrimary))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(shape.fill(DesignTokens.color(palette.background)))
                .overlay(shape.strokeBorder(
                    selected ? Color.accentColor : DesignTokens.color(palette.border),
                    lineWidth: selected ? 2 : 1
                ))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("纸纹主题 \(theme.title)")
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
    }

}

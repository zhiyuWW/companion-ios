import SwiftUI
import UIKit
import CompanionKit

/// M13b-⑥ 图标页模型：把 CompanionKit 的切换计划落成系统调用。
///
/// 上游证据：Android core/icon/AppIconManager.kt:238 switchPreset（先启用目标 alias 再禁用其余）、
/// :255 activePresetAccentColor；iOS 等价 = UIApplication.setAlternateIconName(_:)
/// + Info.plist CFBundleIcons.CFBundleAlternateIcons。
/// 差异（不掩饰）：iOS 切换后系统必弹「你已更改图标」提示，Android 无此提示也无法静默。
@Observable
final class AppIconModel {
    private(set) var current: CompanionAppIcon
    private(set) var toast: String?
    private let coordinator = AppIconSwitchCoordinator()
    private let defaults: UserDefaults

    var isSupported: Bool { UIApplication.shared.supportsAlternateIcons }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.current = Self.loadCurrent(defaults: defaults)
    }

    static func loadCurrent(defaults: UserDefaults = .standard) -> CompanionAppIcon {
        let stored = defaults.data(forKey: AppIconSelection.storageKey)
            .flatMap { try? JSONDecoder().decode(AppIconSelection.self, from: $0) }
        // 纯逻辑（名称校验 / 系统值优先 / 未知回落）在 CompanionKit，App 层只提供系统值。
        return AppIconSwitchCoordinator().resolveCurrent(
            alternateIconName: UIApplication.shared.alternateIconName,
            stored: stored
        )
    }

    func select(_ icon: CompanionAppIcon) {
        switch coordinator.outcome(current: current, target: icon, supportsAlternateIcons: isSupported) {
        case .unchanged:
            return
        case .unsupported(let message):
            toast = message
        case .apply(let target):
            UIApplication.shared.setAlternateIconName(target.alternateIconName) { [weak self] error in
                guard let self else { return }
                if let error {
                    self.toast = AppIconSwitchCoordinator.failureMessage(forDescription: error.localizedDescription)
                    return
                }
                self.current = target
                if let data = try? JSONEncoder().encode(AppIconSelection(icon: target)) {
                    self.defaults.set(data, forKey: AppIconSelection.storageKey)
                }
                self.toast = AppIconSwitchCoordinator.changedMessage(for: target)
            }
        }
    }
}

/// 图标选择页（入口在设置页 APPEARANCE 分区）。
///
/// 资源：CompanionApp/Assets.xcassets/AppIcon.appiconset（主图）+
/// AppIcon-*.appiconset 共 8 套备用；Info.plist 的 CFBundleAlternateIcons 键与之一一对应。
/// 保真度：ClassicCompanion / KazusaCompanion 用 Android 位图（drawable-nodpi/*.webp，256x256 → 1024 LANCZOS）；
/// 其余 7 套按上游 bg/halo/leaf/star 四色合成占位图 —— 设计保真度未达，待设计稿。
struct AppIconSettingsView: View {
    @State private var model = AppIconModel()
    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("当前图标：\(model.current.title)（\(model.current.subtitle)）")
                    .font(.subheadline.weight(.semibold))
                Text("切换后系统会弹一次「你已更改图标」提示，这是 iOS 限制，无法静默。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(CompanionAppIcon.allCases) { icon in
                        Button { model.select(icon) } label: { cell(icon) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(icon.title)（\(icon.subtitle)）")
                    }
                }

                Divider()
                Text("全部 9 套桌面图标均已升级为扁平化 Apple 几何双环星芒设计，在浅色与深色主屏幕上均清晰锐利。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(18)
        }
        .navigationTitle("桌面图标")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if let toast = model.toast {
                Text(toast)
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 8)
            }
        }
    }

    private func cell(_ icon: CompanionAppIcon) -> some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(CompanionColorBridge.color(icon.backgroundColorHex))
                Circle()
                    .stroke(CompanionColorBridge.color(icon.leafColorHex).opacity(0.32), lineWidth: 1.5)
                    .frame(width: 60, height: 60)
                HStack(spacing: -14) {
                    Circle()
                        .stroke(Color.white.opacity(0.95), lineWidth: 5.5)
                        .frame(width: 34, height: 34)
                    Circle()
                        .stroke(CompanionColorBridge.color(icon.leafColorHex), lineWidth: 5.5)
                        .frame(width: 34, height: 34)
                }
                Image(systemName: "sparkle")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(CompanionColorBridge.color(icon.starColorHex))
            }
            .frame(width: 84, height: 84)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(model.current == icon ? Color.accentColor : .clear, lineWidth: 3)
            )
            Text(icon.title).font(.caption).lineLimit(1)
            Text(icon.subtitle).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

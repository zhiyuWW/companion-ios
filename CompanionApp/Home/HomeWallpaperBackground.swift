import SwiftUI
import UIKit
import CompanionKit

/// 首页背景壁纸（M44 A5）：读取设置页已保存的日夜壁纸（Application Support/custom_media，仅本机），
/// 按当前配色渲染；无壁纸 / 文件缺失 / 解码失败 → 不渲染任何背景，首页保持现有渐变配色不变。
struct HomeWallpaperBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            AppleAmbientCanvasView()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
                    .overlay {
                        Color.black.opacity(HomeWallpaperPolicy.scrimOpacity(isDark: colorScheme == .dark))
                            .ignoresSafeArea()
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onAppear(perform: reload)
        .onChange(of: colorScheme) { _, _ in reload() }
    }

    private func reload() {
        let settings = SettingsStore().load()
        let key = HomeWallpaperPolicy.wallpaperKey(settings: settings, isDark: colorScheme == .dark)
        guard let url = HomeWallpaperPolicy.resolvedURL(directory: SettingsModel.customMediaDirectory, key: key),
              let data = try? Data(contentsOf: url),
              let decoded = UIImage(data: data) else {
            image = nil
            return
        }
        image = decoded
    }
}

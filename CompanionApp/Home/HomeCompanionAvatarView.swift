import SwiftUI
import UIKit
import CompanionKit

/// 首页 Hero 伙伴头像（M44 A3）：优先本机自选头像（M28），其次配对网关的真实 /avatar
/// （同源 Bearer，复用 AuthedImageLoader）；都没有/加载失败 → 首字母占位并如实标注，不伪造远端头像。
struct HomeCompanionAvatarView: View {
    let baseURLString: String?
    var displayName: String? = nil
    var size: CGFloat = 56

    @State private var avatarURL: URL?
    @State private var localImage: UIImage?

    var body: some View {
        ZStack {
            Circle().fill(
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.22), Color.accentColor.opacity(0.08)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            if let localImage {
                Image(uiImage: localImage)
                    .resizable()
                    .scaledToFill()
                    .clipShape(Circle())
            } else if let avatarURL {
                AuthedAvatarView(url: avatarURL) { initials }
                    .clipShape(Circle())
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(Color.accentColor.opacity(0.25)))
        .accessibilityLabel(localImage != nil || avatarURL != nil ? "伙伴头像" : CompanionAvatarSync.placeholderNote)
        .task(id: baseURLString) { resolve() }
    }

    private var initials: some View {
        Text(CompanionAvatarSync.fallbackInitials(displayName: displayName))
            .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.accentColor)
    }

    private func resolve() {
        // 1) 本机自选头像优先（设置页 M28 已落盘 custom_media/custom_avatar.png）。
        let key = SettingsStore().load().customAvatarPath
        if let url = HomeWallpaperPolicy.resolvedURL(directory: SettingsModel.customMediaDirectory, key: key),
           let image = UIImage(contentsOfFile: url.path) {
            localImage = image
            avatarURL = nil
            return
        }
        localImage = nil
        // 2) 网关真实 GET /avatar（上游 CompanionAvatarSyncer.kt:109-112 候选来源之一）；
        //    无头像/404 时 AuthedAvatarView 直接落首字母占位，不伪造头像。
        avatarURL = CompanionAvatarSync.resolveAvatarURL(baseURLString: baseURLString, raw: "/avatar")
    }
}

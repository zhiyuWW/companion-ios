import SwiftUI
import UIKit
import CompanionKit

/// iOS 独有「床头 / 书桌 StandBy 陪伴时钟」模式（Apple StandBy OLED 极简美学）：
///
/// 适用场景：工作、学习或夜里把 iPhone 放在磁吸支架/书桌旁：
/// - 巨幅 SF Rounded 实时时钟 + 星期日期；
/// - 伴侣呼吸头像 + 实时 /companion/presence 状态、心情与天气；
/// - 纪念日倒数 + 当前「此刻状态」胶囊；
/// - 一键直入「与你」；轻点屏幕空白处切换超低亮度 OLED 夜间微光模式；
/// - 进页自动保持屏幕常亮，退出自动恢复系统熄屏策略。
struct StandByCompanionView: View {
    let config: GatewayConfig
    let tokenStore: any TokenStore
    let nearestAnniversary: AnniversaryCountdown?
    let onOpenWithYou: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var presence: CompanionPresence?
    @State private var touchPortraitImage: UIImage?
    @State private var dynamicStatusBadge: String?
    @State private var dynamicSubtitle: String?
    @State private var dimmed = false
    @State private var breathe = false
    @State private var lifeSignals = LifeSignalsController.shared

    private var avatarBaseURLString: String? {
        config.hasConfiguredBaseURL ? config.baseURL.absoluteString : nil
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ZStack {
                Color.black.ignoresSafeArea()

                if let portrait = touchPortraitImage {
                    GeometryReader { geo in
                        Image(uiImage: portrait)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                            .opacity(dimmed ? 0.24 : 0.72)
                            .overlay(
                                LinearGradient(
                                    colors: [
                                        Color.black.opacity(dimmed ? 0.78 : 0.42),
                                        Color.black.opacity(dimmed ? 0.72 : 0.24),
                                        Color.black.opacity(dimmed ? 0.88 : 0.68),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    }
                    .ignoresSafeArea()
                    .transition(.opacity.animation(.easeInOut(duration: 0.45)))
                } else {
                    Circle()
                        .fill(Color.accentColor.opacity(dimmed ? 0.06 : 0.16))
                        .frame(width: 340, height: 340)
                        .blur(radius: 90)
                        .scaleEffect(breathe ? 1.12 : 0.92)
                        .offset(y: -110)
                        .animation(.easeInOut(duration: 4.6).repeatForever(autoreverses: true), value: breathe)
                }

                VStack(spacing: 0) {
                    topOverlay
                        .opacity(dimmed ? 0.25 : 0.92)

                    Spacer(minLength: 20)

                    VStack(spacing: 6) {
                        Text(Self.clockText(context.date))
                            .font(.system(size: 86, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(dimmed ? 0.42 : 0.96))
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)

                        Text(Self.dateLine(context.date))
                            .font(.title3.weight(.medium))
                            .foregroundStyle(Color.white.opacity(dimmed ? 0.28 : 0.65))
                    }

                    Spacer(minLength: 28)

                    companionPresenceCard
                        .opacity(dimmed ? 0.48 : 1.0)

                    Spacer(minLength: 24)

                    bottomActionRow
                        .opacity(dimmed ? 0.22 : 0.95)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.35)) {
                    dimmed.toggle()
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(dimmed)
        .onAppear {
            breathe = true
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .task {
            async let p: Void = pollPresenceLoop()
            async let img: Void = loadTouchPortraitIfAvailable()
            async let cap: Void = loadDynamicStandByCaption()
            _ = await (p, img, cap)
        }
    }

    private var topOverlay: some View {
        HStack {
            Button {
                HapticEngine.shared.performMapStyle("light")
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("退出床头陪伴时钟")

            Spacer()

            Button {
                HapticEngine.shared.performMapStyle("light")
                withAnimation(.easeInOut(duration: 0.3)) {
                    dimmed.toggle()
                }
            } label: {
                Label(dimmed ? "恢复亮度" : "夜间微光", systemImage: dimmed ? "sun.max.fill" : "moon.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private var companionPresenceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(Color.accentColor.opacity(0.45), lineWidth: 1.5)
                        .frame(width: 60, height: 60)
                        .scaleEffect(breathe ? 1.07 : 0.98)
                    HomeCompanionAvatarView(baseURLString: avatarBaseURLString)
                        .frame(width: 52, height: 52)
                        .clipShape(Circle())
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(presence?.roleName?.isEmpty == false ? (presence?.roleName ?? "陪伴伙伴") : "陪伴伙伴")
                            .font(.headline)
                            .foregroundStyle(.white)
                        let badgeText = dynamicStatusBadge ?? presence?.moodLabel
                        if let badgeText, !badgeText.isEmpty {
                            Text(badgeText)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.mint)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color.mint.opacity(0.16), in: Capsule())
                        }
                    }

                    Text(companionStatusLine)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(2)
                }

                Spacer(minLength: 0)
            }

            if let weather = presence?.weather, let temp = weather.temperatureC {
                HStack(spacing: 8) {
                    Image(systemName: "cloud.sun.fill")
                        .font(.caption)
                        .foregroundStyle(.teal)
                    Text("\(presence?.localCity ?? "") \(weather.label ?? weather.condition ?? "") \(Int(temp.rounded()))°C")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.78))
                    Spacer()
                }
            }

            if let active = lifeSignals.activePresence, !active.isExpired() {
                HStack(spacing: 8) {
                    Image(systemName: active.preset.symbolName)
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("我的此刻状态：\(active.preset.title)（还剩 \(active.remainingMinutes()) 分钟）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                    Spacer()
                }
            } else if let nearest = nearestAnniversary {
                HStack(spacing: 8) {
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(.pink)
                    Text(nearest.formattedPillText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                    Spacer()
                }
            }
        }
        .padding(18)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
        )
    }

    private var companionStatusLine: String {
        if let sub = dynamicSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty {
            return sub
        }
        if let quote = presence?.shortQuote?.trimmingCharacters(in: .whitespacesAndNewlines), !quote.isEmpty {
            return quote
        }
        if let act = presence?.activity?.trimmingCharacters(in: .whitespacesAndNewlines), !act.isEmpty {
            return act
        }
        return "此刻正与你同频"
    }

    private var bottomActionRow: some View {
        HStack(spacing: 12) {
            Button {
                HapticEngine.shared.playSignature(.roomConnected)
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    onOpenWithYou()
                }
            } label: {
                Label("进入「与你」", systemImage: "waveform.and.person.filled")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.accentColor.opacity(0.88), in: Capsule())
            }
            .buttonStyle(CompanionSpringPressStyle())
        }
    }

    /// 当 CEP 生态已挂载「我会牵起你的手」时，自动拉取她的当前形象作为床头时钟全屏背景。
    private func loadTouchPortraitIfAvailable() async {
        guard CEPEcosystemStore.shared.availability.touchCompanionAvailable,
              config.hasConfiguredBaseURL else { return }
        let store = tokenStore
        let client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await store.read().accessToken }
        )
        let payload = TouchCompanionDiscovery.makePortraitFetchPayload(
            imageID: nil,
            isPowerSaving: PowerMotionController.shared.state.isPowerSavingActive
        )
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: TouchCompanionDiscovery.namespace,
                action: "portrait",
                payload: payload
            )
            if case .object(let data)? = resp.result,
               data["ok"]?.boolValue == true,
               let b64 = data["image_base64"]?.stringValue {
                let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                    guard let raw = Data(base64Encoded: b64) else { return nil }
                    return UIImage(data: raw)
                }.value
                if let img = decoded {
                    withAnimation(.easeInOut(duration: 0.45)) {
                        touchPortraitImage = img
                    }
                }
            }
        } catch {}
    }

    /// 结合陪伴地图位置、用户此刻状态与近期对话上下文，通过 CEP 生成自然非模板陪伴文案。
    private func loadDynamicStandByCaption() async {
        guard CEPEcosystemStore.shared.availability.touchCompanionAvailable,
              config.hasConfiguredBaseURL else { return }
        let store = tokenStore
        let client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await store.read().accessToken }
        )
        let userPlace = presence?.userCity ?? ""
        let compCity = presence?.localCity ?? ""
        let compAct = presence?.activity ?? presence?.shortQuote ?? ""
        let userPres = lifeSignals.activePresence?.preset.title ?? ""
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: TouchCompanionDiscovery.namespace,
                action: "standby_caption",
                payload: [
                    "user_place": .string(userPlace),
                    "companion_city": .string(compCity),
                    "companion_activity": .string(compAct),
                    "user_presence": .string(userPres),
                ]
            )
            if case .object(let data)? = resp.result, data["ok"]?.boolValue == true {
                if let badge = data["status_badge"]?.stringValue, !badge.isEmpty {
                    dynamicStatusBadge = badge
                }
                if let sub = data["subtitle"]?.stringValue, !sub.isEmpty {
                    dynamicSubtitle = sub
                }
            }
        } catch {}
    }

    private func pollPresenceLoop() async {
        let store = tokenStore
        let client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await store.read().accessToken }
        )
        while !Task.isCancelled {
            if let snap = try? await client.fetchCompanionPresence() {
                presence = snap
            }
            let secs = PowerMotionController.shared.state.atmospherePollSeconds
            try? await Task.sleep(for: .seconds(secs))
        }
    }

    private static func clockText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    private static func dateLine(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f.string(from: date)
    }
}

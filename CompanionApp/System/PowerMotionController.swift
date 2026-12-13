import SwiftUI
import UIKit
import Observation
import CompanionKit

/// iOS 动效与省电模式联动控制器：
/// - 实时监听系统 `ProcessInfo.processInfo.isLowPowerModeEnabled` 与辅助功能「减弱动态效果」；
/// - 输出统一的物理弹簧动画、环境光场开关与后台/实时舞台刷新节拍；
/// - 当系统开启低电量模式或用户主动开启省电时，自动收敛持续微光动效并降低轮询频次。
@MainActor
@Observable
final class PowerMotionController {
    static let shared = PowerMotionController()

    var profile: AppPowerProfile {
        didSet {
            defaults.set(profile.rawValue, forKey: AppPowerProfile.storageKey)
            recompute()
        }
    }

    private(set) var systemLowPowerMode: Bool
    private(set) var reduceMotionEnabled: Bool
    private(set) var state: AppMotionStyleState

    private let defaults: UserDefaults
    private var observers: [NSObjectProtocol] = []

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.string(forKey: AppPowerProfile.storageKey)
            .flatMap(AppPowerProfile.init(rawValue:)) ?? .automatic
        self.profile = saved
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        self.systemLowPowerMode = lowPower
        self.reduceMotionEnabled = reduceMotion
        self.state = AppMotionStyleState.resolve(
            profile: saved,
            systemLowPowerMode: lowPower,
            reduceMotionEnabled: reduceMotion
        )
        installObservers()
    }

    /// 标准 Apple 流体交互弹簧。
    var interactiveSpring: Animation {
        .spring(response: state.springResponse, dampingFraction: state.springDamping, blendDuration: 0.12)
    }

    /// 轻快微交互弹簧（按钮/胶囊切换）。
    var snappySpring: Animation {
        state.isPowerSavingActive || state.reduceMotionEnabled
            ? .easeOut(duration: 0.18)
            : .spring(response: 0.30, dampingFraction: 0.76)
    }

    /// 强调色（严格遵循纯浅色 / 纯深色 Apple iOS 美术风格）。
    func appleAccent(isDark: Bool) -> Color {
        CompanionColorBridge.color(IOSApplePalette.current(isDark: isDark).accentPrimary)
    }

    private func installObservers() {
        let nc = NotificationCenter.default
        let lowPowerObs = nc.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshSystemFlags()
            }
        }
        let motionObs = nc.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshSystemFlags()
            }
        }
        observers = [lowPowerObs, motionObs]
    }

    func refreshSystemFlags() {
        systemLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        reduceMotionEnabled = UIAccessibility.isReduceMotionEnabled
        recompute()
    }

    private func recompute() {
        state = AppMotionStyleState.resolve(
            profile: profile,
            systemLowPowerMode: systemLowPowerMode,
            reduceMotionEnabled: reduceMotionEnabled
        )
    }
}

/// 苹果物理按压回弹按钮样式（自动响应省电/减弱动态效果，触感灵动不浮夸）。
struct AppleSpringPressStyle: ButtonStyle {
    var scale: CGFloat = 0.968

    func makeBody(configuration: Configuration) -> some View {
        let motion = PowerMotionController.shared
        let effectiveScale: CGFloat = (motion.state.isPowerSavingActive || motion.state.reduceMotionEnabled)
            ? 0.985
            : scale
        configuration.label
            .scaleEffect(configuration.isPressed ? effectiveScale : 1.0)
            .brightness(configuration.isPressed ? -0.015 : 0)
            .animation(motion.snappySpring, value: configuration.isPressed)
    }
}

/// Apple 现代科技感液态玻璃背景光场（纯浅色 Glacier Porcelain / 纯深色 Deep Obsidian，低电量自动静止零耗电）。
struct AppleAmbientCanvasView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var phase: Bool = false
    private let motion = PowerMotionController.shared

    var body: some View {
        let isDark = colorScheme == .dark
        let pal = IOSApplePalette.current(isDark: isDark)

        ZStack {
            LinearGradient(
                colors: [
                    CompanionColorBridge.color(pal.canvasTop),
                    CompanionColorBridge.color(pal.canvasBottom),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            // 两束极克制的苹果科技感光学雾面光晕：省电或减弱动态时静止且降透明度，常规时缓慢呼吸
            GeometryReader { geo in
                let w = max(geo.size.width, 320)
                let driftX: CGFloat = motion.state.shouldAnimateAmbient ? (phase ? 18 : -18) : 0
                let driftY: CGFloat = motion.state.shouldAnimateAmbient ? (phase ? -14 : 14) : 0

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                CompanionColorBridge.color(pal.accentPrimary).opacity(isDark ? 0.20 : 0.11),
                                .clear,
                            ],
                            center: .center,
                            startRadius: 12,
                            endRadius: w * 0.62
                        )
                    )
                    .frame(width: w * 1.15, height: w * 1.15)
                    .offset(x: -w * 0.25 + driftX, y: -w * 0.34 + driftY)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                CompanionColorBridge.color(pal.accentSecondary).opacity(isDark ? 0.16 : 0.08),
                                .clear,
                            ],
                            center: .center,
                            startRadius: 10,
                            endRadius: w * 0.56
                        )
                    )
                    .frame(width: w * 1.05, height: w * 1.05)
                    .offset(x: w * 0.30 - driftX, y: geo.size.height * 0.42 - driftY)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
        .onAppear {
            guard motion.state.shouldAnimateAmbient else { return }
            withAnimation(.easeInOut(duration: 9.0).repeatForever(autoreverses: true)) {
                phase.toggle()
            }
        }
        .onChange(of: motion.state.shouldAnimateAmbient) { _, enabled in
            if enabled {
                withAnimation(.easeInOut(duration: 9.0).repeatForever(autoreverses: true)) {
                    phase.toggle()
                }
            } else {
                withAnimation(.easeOut(duration: 0.3)) {
                    phase = false
                }
            }
        }
    }
}

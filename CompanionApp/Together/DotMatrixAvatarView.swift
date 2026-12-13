import SwiftUI
import CompanionKit

/// 连续物理状态机：同一群 110 颗意识粒子在四种状态间丝滑演进，绝不突兀切换。
/// - 静静等待 (.idle)：在头像四周广阔空白空间内呈有机旋流与集体意识感漫游；
/// - 在好好听 (.listening)：仅用户开麦时激活，随用户真实麦克风声波产生清晰水波律动；
/// - 在想回复 (.thinking)：双层旋涡优雅环流，等待伴侣回复与语音抵达；
/// - 正在讲话 (.speaking)：仅真实音频播放时激活，聚拢附着头像外沿并随真实语音振幅剧烈水波起伏；
/// - 触控物理：触碰屏幕其他区域时泛起轻柔微扰涟漪（大体不变）；直接触摸/拖拽粒子云时，粒子像水一样被抹开与挤压，松手柔和回流。
@MainActor
private final class ConsciousnessSwarmController {
    struct Particle {
        var theta: Double
        var radius: Double
        var seedA: Double
        var seedB: Double
        var layer: Int      // 0 = 内核灵光, 1 = 中层流群, 2 = 远景星尘
        var baseSize: Double
        // 2D 流体触控偏移与速度（屏幕点坐标，实现像水一样被抹开和挤压）
        var offsetX: Double = 0
        var offsetY: Double = 0
        var velX: Double = 0
        var velY: Double = 0
    }

    var particles: [Particle]
    var curOrbit: Double = 1.98
    var curSpread: Double = 0.88
    var curSpeed: Double = 0.24
    var curRipple: Double = 0.07
    var curRGB: (Double, Double, Double) = (0.24, 0.68, 1.0)
    var curSecRGB: (Double, Double, Double) = (0.50, 0.46, 0.98)
    var flockPhase: Double = 0
    var lastTimestamp: TimeInterval = 0
    var smoothedAudioLevel: Double = 0.0

    // 直接触摸粒子云状态
    var pointerLocation: CGPoint? = nil
    var pointerVelocity: CGVector = .zero
    private var lastPointerLocation: CGPoint? = nil
    private var lastPointerTime: TimeInterval = 0

    // 触碰屏幕其他区域（未碰到粒子云）的微扰脉冲
    private var remoteDisturbEnergy: Double = 0.0
    private var remoteDisturbAngle: Double = 0.0

    init(count: Int = FluidDotSwarmEngine.defaultParticleCount) {
        let golden = 2.399963229728653
        var list: [Particle] = []
        list.reserveCapacity(count)
        for i in 0..<count {
            let fi = Double(i)
            let sA = sin(fi * 12.9898 + 78.233)
            let sB = cos(fi * 39.3467 + 11.135)
            let layer = i % 3
            let initR = 1.25 + Double(layer) * 0.48 + 0.25 * abs(sA)
            let baseSize = layer == 0 ? 3.8 : (layer == 1 ? 2.7 : 1.9)
            list.append(Particle(
                theta: fi * golden,
                radius: initR,
                seedA: sA,
                seedB: sB,
                layer: layer,
                baseSize: baseSize
            ))
        }
        self.particles = list
    }

    func updateDirectTouch(at point: CGPoint?) {
        let now = Date().timeIntervalSinceReferenceDate
        if let point {
            if let prev = lastPointerLocation {
                let dt = max(0.008, now - lastPointerTime)
                let vx = Double(point.x - prev.x) / dt
                let vy = Double(point.y - prev.y) / dt
                pointerVelocity = CGVector(
                    dx: max(-900, min(900, vx)),
                    dy: max(-900, min(900, vy))
                )
            } else {
                pointerVelocity = .zero
            }
            pointerLocation = point
            lastPointerLocation = point
            lastPointerTime = now
        } else {
            pointerLocation = nil
            lastPointerLocation = nil
            pointerVelocity = .zero
        }
    }

    /// 用户触碰屏幕其他区域（未直接碰到粒子云）时触发轻柔微扰：看得出来受干扰，但大体形态不变。
    func triggerRemoteDisturbance(seed: Int) {
        remoteDisturbEnergy = min(1.0, remoteDisturbEnergy + 0.72)
        remoteDisturbAngle = Double(seed % 12) * (.pi / 6.0)
    }

    func step(
        to now: TimeInterval,
        state: CompanionAvatarState,
        audioLevel: Double,
        canvasSize: CGSize,
        avatarSize: CGFloat,
        compact: Bool,
        isCalm: Bool
    ) {
        if lastTimestamp == 0 {
            lastTimestamp = now
            return
        }
        let rawDt = now - lastTimestamp
        lastTimestamp = now
        let dt = min(max(rawDt, 0.0), 0.05)
        if isCalm || dt <= 0 { return }

        let target = Self.parameters(for: state)
        let blend = 1.0 - exp(-dt * 3.0)
        let colorBlend = 1.0 - exp(-dt * 2.4)

        let clampedAudio = max(0.0, min(1.0, audioLevel.isFinite ? audioLevel : 0.0))
        // 丝滑起音、柔和回落的音频包络，避免高频生硬抖动
        let audioRate = clampedAudio > smoothedAudioLevel ? 11.0 : 4.2
        smoothedAudioLevel += (clampedAudio - smoothedAudioLevel) * (1.0 - exp(-dt * audioRate))

        // 自然克制的液态声波律动：既有清晰可见的随声起伏，又保持丝滑优雅不乱抖
        let dynamicRipple: Double
        let audioBurst: Double
        let audioSpeedBoost: Double
        switch state {
        case .speaking:
            dynamicRipple = 0.11 + 0.46 * smoothedAudioLevel
            audioBurst = 0.16 * smoothedAudioLevel
            audioSpeedBoost = 1.0 + 0.55 * smoothedAudioLevel
        case .listening:
            dynamicRipple = 0.09 + 0.34 * smoothedAudioLevel
            audioBurst = 0.11 * smoothedAudioLevel
            audioSpeedBoost = 1.0 + 0.38 * smoothedAudioLevel
        default:
            dynamicRipple = target.ripple
            audioBurst = 0.0
            audioSpeedBoost = 1.0
        }

        // 远端触屏微扰指数衰减（约 0.45s 恢复平静）
        remoteDisturbEnergy *= exp(-dt * 4.2)
        if remoteDisturbEnergy < 0.005 { remoteDisturbEnergy = 0.0 }

        curOrbit += (target.orbit - curOrbit) * blend
        curSpread += (target.spread - curSpread) * blend
        curSpeed += (target.speed - curSpeed) * blend
        curRipple += (dynamicRipple - curRipple) * blend

        curRGB = (
            curRGB.0 + (target.primary.0 - curRGB.0) * colorBlend,
            curRGB.1 + (target.primary.1 - curRGB.1) * colorBlend,
            curRGB.2 + (target.primary.2 - curRGB.2) * colorBlend
        )
        curSecRGB = (
            curSecRGB.0 + (target.secondary.0 - curSecRGB.0) * colorBlend,
            curSecRGB.1 + (target.secondary.1 - curSecRGB.1) * colorBlend,
            curSecRGB.2 + (target.secondary.2 - curSecRGB.2) * colorBlend
        )

        flockPhase += dt * curSpeed * audioSpeedBoost

        let cx = Double(canvasSize.width) * 0.5
        let cy = Double(canvasSize.height) * 0.5
        let baseR = Double(avatarSize) * 0.5
        let scaleX = min(Double(canvasSize.width) * 0.48, baseR * (compact ? 2.65 : 2.95)) / 2.2
        let scaleY = min(Double(canvasSize.height) * 0.47, baseR * (compact ? 1.95 : 2.15)) / 2.2

        let touchPt = pointerLocation
        let touchRadius: Double = 68.0

        for i in particles.indices {
            var p = particles[i]
            let layerFactor = p.layer == 0 ? 1.15 : (p.layer == 1 ? -0.68 : 0.42)
            let wander = 0.28 * sin(now * (0.55 + 0.25 * p.seedA) + Double(i) * 0.7)
            p.theta += dt * (curSpeed * audioSpeedBoost * layerFactor + wander * 0.35)

            // 分层声波权重：仅内核层(layer 0)紧贴头像承载主声波，中/外层仅受柔和余韵带动
            let rippleWeight = p.layer == 0 ? 1.0 : (p.layer == 1 ? 0.48 : 0.22)
            let wave1 = sin(p.theta * 3.0 - now * (3.8 + 1.6 * smoothedAudioLevel) + p.seedA * 2.0)
            let wave2 = cos(p.theta * 5.0 + now * (2.6 + 1.2 * smoothedAudioLevel) - p.seedB * 2.0)
            let wave3 = sin(p.theta * 2.0 + flockPhase * 1.6 + Double(i) * 0.23)
            let acoustic = (0.52 * wave1 + 0.32 * wave2 + 0.16 * wave3) * curRipple * rippleWeight

            // 远端触屏轻柔涟漪（能看出干扰，但大体形态不变）
            let remoteRipple = remoteDisturbEnergy > 0
                ? (0.12 * remoteDisturbEnergy * sin(p.theta * 2.0 - remoteDisturbAngle + now * 9.0 + p.seedA * 3.0))
                : 0.0

            // 分层轨道分布：讲话/倾听时只吸附内核层(layer 0)到头像边缘，中层与外层仅略微靠近保持空间层次
            let layerOrbitOffset: Double
            if p.layer == 0 {
                layerOrbitOffset = -0.44 * curSpread
            } else if p.layer == 1 {
                layerOrbitOffset = 0.26 * curSpread
            } else {
                layerOrbitOffset = 0.96 * curSpread
            }
            let tide = (p.layer == 0 ? 0.14 : 0.32) * curSpread * sin(now * (0.68 + 0.28 * p.seedB) + Double(i) * 0.55)
            let targetR = max(1.07, curOrbit + audioBurst * rippleWeight + layerOrbitOffset + tide + acoustic + remoteRipple)

            let particleBlend = 1.0 - exp(-dt * (p.layer == 0 ? 5.6 : (p.layer == 1 ? 3.8 : 2.5)))
            p.radius += (targetR - p.radius) * particleBlend

            // 直接触摸/拖拽粒子云：流体抹开与挤压物理
            if let touchPt, canvasSize.width > 1, canvasSize.height > 1 {
                let px = cx + p.radius * cos(p.theta) * scaleX + p.offsetX
                let py = cy + p.radius * sin(p.theta) * scaleY + p.offsetY
                let dx = px - Double(touchPt.x)
                let dy = py - Double(touchPt.y)
                let dist = hypot(dx, dy)
                if dist < touchRadius {
                    let falloff = 1.0 - (dist / touchRadius)
                    let smoothFalloff = falloff * falloff
                    let nx = dist > 0.5 ? (dx / dist) : cos(p.theta)
                    let ny = dist > 0.5 ? (dy / dist) : sin(p.theta)
                    // 1) 径向排斥（手指处抹开成水面凹陷，周围粒子被挤压堆叠）
                    let repelForce = 1150.0 * smoothFalloff
                    p.velX += nx * repelForce * dt
                    p.velY += ny * repelForce * dt
                    // 2) 切向黏滞拖曳（像水一样被手指划动带走）
                    let dragFactor = 3.2 * smoothFalloff
                    p.velX += Double(pointerVelocity.dx) * dragFactor * dt
                    p.velY += Double(pointerVelocity.dy) * dragFactor * dt
                }
            }

            // 远端触屏轻柔横向微震
            if remoteDisturbEnergy > 0.05 {
                let nudge = 28.0 * remoteDisturbEnergy * sin(now * 14.0 + Double(i) * 1.1)
                p.velX += cos(remoteDisturbAngle + p.seedA) * nudge * dt
                p.velY += sin(remoteDisturbAngle + p.seedB) * nudge * dt
            }

            // 流体弹簧回位 + 黏性阻尼
            let springK = 14.0
            p.velX += (-p.offsetX * springK) * dt
            p.velY += (-p.offsetY * springK) * dt
            let damp = exp(-dt * 5.2)
            p.velX *= damp
            p.velY *= damp
            p.offsetX = max(-96.0, min(96.0, p.offsetX + p.velX * dt))
            p.offsetY = max(-72.0, min(72.0, p.offsetY + p.velY * dt))

            particles[i] = p
        }
    }

    private struct TargetParams {
        let orbit: Double
        let spread: Double
        let speed: Double
        let ripple: Double
        let primary: (Double, Double, Double)
        let secondary: (Double, Double, Double)
    }

    private static func parameters(for state: CompanionAvatarState) -> TargetParams {
        switch state {
        case .speaking:
            // 只吸附约 1/3 内核粒子紧贴头像边缘(orbit≈1.20)，中/外层略微靠近(1.66/2.14)保留空间呼吸感
            return TargetParams(
                orbit: 1.48, spread: 0.66, speed: 0.48, ripple: 0.20,
                primary: (0.24, 0.90, 0.72), secondary: (0.28, 0.66, 1.0)
            )
        case .listening:
            return TargetParams(
                orbit: 1.58, spread: 0.72, speed: 0.38, ripple: 0.14,
                primary: (0.22, 0.88, 0.56), secondary: (0.34, 0.86, 1.0)
            )
        case .thinking:
            return TargetParams(
                orbit: 1.66, spread: 0.50, speed: 0.78, ripple: 0.12,
                primary: (0.36, 0.82, 1.0), secondary: (0.54, 0.46, 0.98)
            )
        default:
            return TargetParams(
                orbit: 1.98, spread: 0.88, speed: 0.24, ripple: 0.07,
                primary: (0.24, 0.68, 1.0), secondary: (0.50, 0.46, 0.98)
            )
        }
    }
}

/// 「与你」苹果科技感头像 + 110 粒子连续物理意识流体光场（支持真实音频律动与流体触控抹开挤压）。
struct WithYouTechAvatarView: View {
    let avatarBaseURLString: String?
    let state: CompanionAvatarState
    let compact: Bool
    var audioLevelProvider: () -> Double = { 0.0 }
    var screenTouchPulse: Int = 0

    @State private var swarm = ConsciousnessSwarmController()
    @State private var canvasSize: CGSize = CGSize(width: 360, height: 198)

    private var motion: PowerMotionController { PowerMotionController.shared }

    var body: some View {
        let isCalm = !motion.state.shouldAnimateAmbient
        let avatarSize: CGFloat = compact ? 64 : 88
        let fieldHeight: CGFloat = compact ? 136 : 198

        ZStack {
            TimelineView(.animation(minimumInterval: isCalm ? 1.0 : (1.0 / 30.0), paused: isCalm)) { timeline in
                let now = timeline.date.timeIntervalSinceReferenceDate
                let liveLevel = (state == .speaking || state == .listening) ? audioLevelProvider() : 0.0
                let _ = swarm.step(
                    to: now,
                    state: state,
                    audioLevel: liveLevel,
                    canvasSize: canvasSize,
                    avatarSize: avatarSize,
                    compact: compact,
                    isCalm: isCalm
                )
                let primary = Color(red: swarm.curRGB.0, green: swarm.curRGB.1, blue: swarm.curRGB.2)
                let secondary = Color(red: swarm.curSecRGB.0, green: swarm.curSecRGB.1, blue: swarm.curSecRGB.2)
                let audioScale = 1.0 + ((state == .speaking || state == .listening) ? 0.24 * swarm.smoothedAudioLevel : 0.0)

                Canvas { context, size in
                    let cx = size.width * 0.5
                    let cy = size.height * 0.5
                    let baseR = avatarSize * 0.5
                    let scaleX = min(size.width * 0.48, baseR * (compact ? 2.65 : 2.95)) / 2.2
                    let scaleY = min(size.height * 0.47, baseR * (compact ? 1.95 : 2.15)) / 2.2

                    // 中心极柔光学氛围底座（随真实音量呼吸扩展）
                    let haloBoost = (state == .speaking || state == .listening) ? (0.45 * swarm.smoothedAudioLevel) : 0.0
                    let haloR = baseR * ((state == .speaking ? 1.75 : 1.55) + haloBoost)
                    let haloRect = CGRect(x: cx - haloR, y: cy - haloR, width: haloR * 2, height: haloR * 2)
                    context.fill(
                        Path(ellipseIn: haloRect),
                        with: .radialGradient(
                            Gradient(colors: [primary.opacity((state == .speaking ? 0.30 : 0.16) + 0.16 * swarm.smoothedAudioLevel), .clear]),
                            center: CGPoint(x: cx, y: cy),
                            startRadius: baseR * 0.55,
                            endRadius: haloR
                        )
                    )

                    // 110 颗意识粒子：真实声波律动 + 触控流体抹开挤压
                    for (idx, p) in swarm.particles.enumerated() {
                        let px = cx + CGFloat(p.radius * cos(p.theta)) * scaleX + CGFloat(p.offsetX)
                        let py = cy + CGFloat(p.radius * sin(p.theta)) * scaleY + CGFloat(p.offsetY)
                        let shimmer = 0.5 + 0.5 * sin(now * 2.4 + Double(idx) * 0.65)
                        let layerScale = p.layer == 0 ? audioScale : (1.0 + (audioScale - 1.0) * 0.35)
                        let dia = CGFloat(p.baseSize) * (0.78 + 0.32 * shimmer) * CGFloat(layerScale) * (compact ? 0.88 : 1.0)
                        let baseAlpha = p.layer == 0 ? 0.90 : (p.layer == 1 ? 0.64 : 0.40)
                        let alpha = min(1.0, max(0.18, baseAlpha * (0.72 + 0.34 * shimmer)))
                        let dotColor = (idx % 2 == 0) ? primary : secondary
                        let rect = CGRect(x: px - dia * 0.5, y: py - dia * 0.5, width: dia, height: dia)
                        context.fill(Path(ellipseIn: rect), with: .color(dotColor.opacity(alpha)))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: fieldHeight)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { canvasSize = geo.size }
                        .onChange(of: geo.size) { _, newSize in canvasSize = newSize }
                }
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        swarm.updateDirectTouch(at: value.location)
                    }
                    .onEnded { _ in
                        swarm.updateDirectTouch(at: nil)
                    }
            )

            // 伴侣头像主体
            let ringTint = Color(red: swarm.curRGB.0, green: swarm.curRGB.1, blue: swarm.curRGB.2)
            HomeCompanionAvatarView(baseURLString: avatarBaseURLString)
                .scaleEffect(compact ? 1.08 : 1.46)
                .frame(width: avatarSize, height: avatarSize)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.48), ringTint.opacity(0.55)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: (state == .speaking || state == .listening) ? 2.0 : 1.1
                        )
                )
                .shadow(color: ringTint.opacity(state == .speaking ? 0.45 : 0.22), radius: 14, y: 5)
                .allowsHitTesting(false)
                .animation(motion.interactiveSpring, value: state)
        }
        .frame(maxWidth: .infinity)
        .frame(height: fieldHeight)
        .onChange(of: screenTouchPulse) { _, pulse in
            if swarm.pointerLocation == nil {
                swarm.triggerRemoteDisturbance(seed: pulse)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("伴侣头像")
    }
}

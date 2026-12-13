import Foundation

/// 「与你」伴侣头像与有机流体点阵的统一状态机（纯 Foundation，遵守 R4）。
public enum CompanionAvatarState: String, CaseIterable, Codable, Equatable, Sendable {
    case connecting
    case idle
    case listening
    case thinking
    case speaking
    case watching
    case cuaWorking
    case touchInteractive
    case happy
    case shy
    case affectionate
}

/// 单个有机流体点阵粒子（归一化坐标，圆心为 (0, 0)，单位半径 1.0 = 头像半径）。
public struct FluidDotParticle: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let radius: Double
    public let opacity: Double
    /// 0.0...1.0 色彩混合权重（用于主色/辅色柔和渐变）。
    public let colorMix: Double

    public init(x: Double, y: Double, radius: Double, opacity: Double, colorMix: Double) {
        self.x = x
        self.y = y
        self.radius = radius
        self.opacity = opacity
        self.colorMix = colorMix
    }
}

/// Apple Watch 风格有机流体点阵物理引擎（纯数学，无 UI 依赖，可单测）：
/// - 平常（待机/情绪态）：点阵群体在头像四周空白空间内呈无规律但具集体协同感的有机流动；
/// - 说话发语音时：点阵平滑收敛并附着在头像边缘四周，随多谐波声波呈液态水波状起伏。
public enum FluidDotSwarmEngine {
    public static let defaultParticleCount = 110

    /// 计算时刻 `time`（秒）下全部流体粒子的实时位置、大小与亮度。
    public static func particles(
        for state: CompanionAvatarState,
        time: Double,
        voiceLevel: Double = 0.0,
        count: Int = defaultParticleCount
    ) -> [FluidDotParticle] {
        let n = max(12, min(count, 160))
        let t = time.isFinite ? time : 0.0
        let level = max(0.0, min(1.0, voiceLevel.isFinite ? voiceLevel : 0.0))

        // 根据状态决定群体动力学参数：基准半径、径向自由度、集体旋流速度、波纹强度
        let baseOrbit: Double
        let radialSpread: Double
        let angularSpeed: Double
        let collectiveCohesion: Double
        let acousticRipple: Double

        switch state {
        case .speaking:
            // 说话时紧贴头像外沿，随音波呈水波状流动起伏
            baseOrbit = 1.18
            radialSpread = 0.08
            angularSpeed = 0.65
            collectiveCohesion = 0.85
            acousticRipple = 0.24 + 0.22 * (level > 0.05 ? level : 0.72)
        case .listening:
            // 倾听时向头像微微聚拢、轻柔波动
            baseOrbit = 1.28
            radialSpread = 0.14
            angularSpeed = 0.48
            collectiveCohesion = 0.75
            acousticRipple = 0.12
        case .thinking:
            // 思考时呈柔和双旋涡缓慢环流
            baseOrbit = 1.42
            radialSpread = 0.22
            angularSpeed = 0.82
            collectiveCohesion = 0.90
            acousticRipple = 0.08
        case .connecting:
            baseOrbit = 1.38
            radialSpread = 0.18
            angularSpeed = 1.10
            collectiveCohesion = 0.65
            acousticRipple = 0.06
        case .happy:
            // 开心时在四周轻盈雀跃扩散
            baseOrbit = 1.56
            radialSpread = 0.34
            angularSpeed = 0.58
            collectiveCohesion = 0.60
            acousticRipple = 0.10
        case .shy, .affectionate, .touchInteractive:
            // 害羞/牵手/心动时呈温润潮汐状在四周聚散
            baseOrbit = 1.44
            radialSpread = 0.28
            angularSpeed = 0.36
            collectiveCohesion = 0.78
            acousticRipple = 0.12
        case .watching, .cuaWorking:
            baseOrbit = 1.46
            radialSpread = 0.22
            angularSpeed = 0.42
            collectiveCohesion = 0.72
            acousticRipple = 0.07
        case .idle:
            // 默认待机：在头像四周空白空间舒展、无规律但具集体流向感地漫游
            baseOrbit = 1.52
            radialSpread = 0.36
            angularSpeed = 0.30
            collectiveCohesion = 0.68
            acousticRipple = 0.06
        }

        // 集体流场主相位（制造“鱼群/水波”般的共同趋势）
        let flockAngle = t * angularSpeed * 0.6
        let golden = 2.399963229728653 // 黄金角，避免规则网格感

        var out: [FluidDotParticle] = []
        out.reserveCapacity(n)

        for i in 0..<n {
            let fi = Double(i)
            let frac = fi / Double(n)
            // 伪随机确定性种子
            let seedA = sin(fi * 12.9898 + 78.233)
            let seedB = cos(fi * 39.3467 + 11.135)
            let layer = (i % 3) // 0=内层, 1=中层, 2=外层

            // 集体漂移 + 个体非线性扰动（非周期直上直下，而是有机曲线流动）
            let baseTheta = fi * golden + flockAngle * (layer == 0 ? 1.15 : (layer == 1 ? -0.75 : 0.48))
            let organicWander = (1.0 - collectiveCohesion) * 0.85 * sin(t * (0.65 + 0.35 * seedA) + fi * 1.7)
            let collectiveSway = collectiveCohesion * 0.32 * sin(t * 0.9 + cos(baseTheta) * 1.4)
            let theta = baseTheta + organicWander + collectiveSway

            // 水波状声波叠加（多谐波行波，随角度与时间流动）
            let wave1 = sin(theta * 3.0 - t * 4.8 + seedA)
            let wave2 = cos(theta * 5.0 + t * 3.4 - seedB)
            let wave3 = sin(theta * 2.0 + t * 2.1 + fi * 0.4)
            let fluidRipple = (0.50 * wave1 + 0.32 * wave2 + 0.18 * wave3) * acousticRipple

            // 径向位置：始终保持在头像外侧 (>= 1.06)，绝不遮挡人脸
            let layerOffset = (Double(layer) - 1.0) * radialSpread * 0.72
            let breathe = radialSpread * 0.42 * sin(t * (0.95 + 0.4 * seedB) + fi * 0.9)
            let r = max(1.06, baseOrbit + layerOffset + breathe + fluidRipple)

            let x = r * cos(theta)
            let y = r * sin(theta)

            // 粒子大小与透明度随波峰和层级动态呼吸
            let energyBoost = state == .speaking ? (0.35 + 0.65 * max(0.0, wave1)) : (0.5 + 0.5 * sin(t * 1.6 + fi))
            let radius = (layer == 0 ? 0.044 : (layer == 1 ? 0.034 : 0.024)) * (0.78 + 0.42 * energyBoost)
            let opacity = min(1.0, max(0.20, (layer == 0 ? 0.88 : (layer == 1 ? 0.66 : 0.44)) * (0.72 + 0.35 * energyBoost)))
            let colorMix = 0.5 + 0.5 * sin(theta * 1.5 + t * 0.8 + seedA)

            out.append(FluidDotParticle(x: x, y: y, radius: radius, opacity: opacity, colorMix: colorMix))
        }
        return out
    }
}

/// 兼容旧测试与 7×11 点阵接口的轻薄包装。
public struct DotMatrixFrame: Equatable, Sendable {
    public static let rows = 7
    public static let cols = 11
    public let intensities: [Double]

    public init(intensities: [Double]) {
        self.intensities = intensities
    }

    public func intensity(row: Int, col: Int) -> Double {
        guard row >= 0, row < Self.rows, col >= 0, col < Self.cols else { return 0 }
        return intensities[row * Self.cols + col]
    }
}

public enum DotMatrixPatternEngine {
    public static func frame(
        for state: CompanionAvatarState,
        phase: Double,
        voiceLevel: Double = 0.0
    ) -> DotMatrixFrame {
        let pts = FluidDotSwarmEngine.particles(for: state, time: phase, voiceLevel: voiceLevel)
        var grid = Array(repeating: 0.0, count: DotMatrixFrame.rows * DotMatrixFrame.cols)
        for p in pts {
            let nx = (p.x / 2.2) + 0.5
            let ny = (p.y / 2.2) + 0.5
            let c = max(0, min(DotMatrixFrame.cols - 1, Int((nx * Double(DotMatrixFrame.cols)).rounded(.down))))
            let r = max(0, min(DotMatrixFrame.rows - 1, Int((ny * Double(DotMatrixFrame.rows)).rounded(.down))))
            grid[r * DotMatrixFrame.cols + c] = max(grid[r * DotMatrixFrame.cols + c], p.opacity)
        }
        return DotMatrixFrame(intensities: grid)
    }
}

/// 由「与你」实时运行态归一化推导头像与流体点阵状态（纯函数，可单测）。
public enum CompanionAvatarStateResolver {
    public static func resolve(
        isConnected: Bool,
        isSpeaking: Bool,
        isVoiceActive: Bool,
        liveStateText: String?,
        isWatching: Bool,
        isCUAActive: Bool,
        isTouchInteractive: Bool,
        moodText: String?
    ) -> CompanionAvatarState {
        guard isConnected else { return .connecting }
        if isSpeaking { return .speaking }

        let live = (liveStateText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if live.contains("思考") || live.contains("回应") || live.contains("同步") {
            return .thinking
        }
        if live.contains("听你说") || isVoiceActive {
            return .listening
        }
        if isTouchInteractive {
            if let mood = moodText?.trimmingCharacters(in: .whitespacesAndNewlines), !mood.isEmpty {
                if mood.contains("害羞") || mood.contains("脸红") { return .shy }
                if mood.contains("开心") || mood.contains("笑") || mood.contains("喜") { return .happy }
            }
            return .touchInteractive
        }
        if isWatching { return .watching }
        if isCUAActive { return .cuaWorking }

        if let mood = moodText?.trimmingCharacters(in: .whitespacesAndNewlines), !mood.isEmpty {
            if mood.contains("害羞") || mood.contains("脸红") { return .shy }
            if mood.contains("开心") || mood.contains("快乐") || mood.contains("欢喜") { return .happy }
            if mood.contains("爱") || mood.contains("温柔") || mood.contains("心动") { return .affectionate }
        }
        return .idle
    }
}

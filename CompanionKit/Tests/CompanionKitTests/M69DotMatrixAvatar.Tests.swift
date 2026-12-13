import Foundation
import Testing
@testable import CompanionKit

@Suite("M69/M70 「与你」有机流体点阵引擎与头像状态机")
struct M69DotMatrixAvatarTests {

    @Test("有机流体点阵：全状态始终位于头像外沿不遮挡人脸；说话时自动附着头像四周呈水波律动，待机时在四周空白空间集体流动")
    func fluidDotSwarmPhysicsAndStates() {
        for state in CompanionAvatarState.allCases {
            let pts = FluidDotSwarmEngine.particles(for: state, time: 1.5, voiceLevel: 0.85)
            #expect(pts.count == FluidDotSwarmEngine.defaultParticleCount)
            for p in pts {
                let dist = hypot(p.x, p.y)
                #expect(dist >= 1.05)
                #expect(p.opacity >= 0.2 && p.opacity <= 1.0)
            }
        }

        let idlePts = FluidDotSwarmEngine.particles(for: .idle, time: 1.0, voiceLevel: 0.0)
        let speakPts = FluidDotSwarmEngine.particles(for: .speaking, time: 1.0, voiceLevel: 0.85)
        let idleAvgR = idlePts.map { hypot($0.x, $0.y) }.reduce(0, +) / Double(idlePts.count)
        let speakAvgR = speakPts.map { hypot($0.x, $0.y) }.reduce(0, +) / Double(speakPts.count)
        // 说话时点阵紧附在头像四周，平均半径明显小于待机漫游态
        #expect(speakAvgR < idleAvgR)

        let speakLater = FluidDotSwarmEngine.particles(for: .speaking, time: 1.8, voiceLevel: 0.85)
        #expect(speakPts != speakLater)
    }

    @Test("头像状态优先级：未连接 > 说话 > 思考 > 倾听 > 牵手互动/情绪 > 一起看 > 电脑操作 > 待机")
    func avatarStateResolverPriority() {
        #expect(CompanionAvatarStateResolver.resolve(
            isConnected: false, isSpeaking: true, isVoiceActive: true, liveStateText: nil,
            isWatching: false, isCUAActive: false, isTouchInteractive: false, moodText: nil
        ) == .connecting)

        #expect(CompanionAvatarStateResolver.resolve(
            isConnected: true, isSpeaking: true, isVoiceActive: true, liveStateText: "正在思考…",
            isWatching: true, isCUAActive: true, isTouchInteractive: true, moodText: "害羞"
        ) == .speaking)

        #expect(CompanionAvatarStateResolver.resolve(
            isConnected: true, isSpeaking: false, isVoiceActive: false, liveStateText: "正在思考…",
            isWatching: false, isCUAActive: false, isTouchInteractive: false, moodText: nil
        ) == .thinking)

        #expect(CompanionAvatarStateResolver.resolve(
            isConnected: true, isSpeaking: false, isVoiceActive: false, liveStateText: nil,
            isWatching: false, isCUAActive: false, isTouchInteractive: true, moodText: "害羞开心"
        ) == .shy)

        #expect(CompanionAvatarStateResolver.resolve(
            isConnected: true, isSpeaking: false, isVoiceActive: false, liveStateText: nil,
            isWatching: false, isCUAActive: false, isTouchInteractive: false, moodText: nil
        ) == .idle)
    }
}

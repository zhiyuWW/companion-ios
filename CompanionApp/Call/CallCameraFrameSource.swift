import AVFoundation
import CompanionKit
import CoreImage
import Foundation
import ImageIO
import os
import UIKit
import UniformTypeIdentifiers

/// 通话相机帧采集（App 层平台能力，不进 CompanionKit / R4）。
///
/// `AVCaptureSession` + `AVCaptureVideoDataOutput` → CGImage → JPEG（长边 720 / 质量 0.72，见
/// `CallVideoPolicy`），按 5s 周期回调 `onFrame` 走 `call_frame` 通道；2s 缓存帧写到
/// `latestCachedFrame`，由 `CallModel` 附在 `audio_utterance.frame`（对齐 Android
/// `FullDuplexAudioEngine.kt:318/339/537` 把最新帧附到 `audio_utterance.frame`）。不落盘、不录制、
/// 不建视频流。
///
/// 与 Android `CallScreen.kt:1149-1190` 对齐：前后置切换走 `start(useFrontCamera:)` 重建配置
/// （`CallModel.flipCamera()` 调用），帧率由分析回调驱动、按时间节流；退后台停止采集
/// （Android 由生命周期自动 unbind，iOS 需显式 stop）。
///
/// 并发（M15a 复审 M4）：`throttle` / `wantsRunning` / `isFrontCamera` / `cachedFrame` /
/// `configured` 只在 `sessionQueue` 上读写；帧回调（`frameQueue`）只做 JPEG 编码，状态读写统一
/// 同步/异步投递回 `sessionQueue`，避免三队列裸读共享可变状态（Swift 5 模式不报错但属未定义行为）。
final class CallCameraFrameSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// 启动失败原因（中文文案由上层展示，不崩）。
    struct StartFailure: Error, Equatable {
        let message: String
    }

    private let log = Logger(subsystem: "com.companion.space", category: "CallCamera")
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    /// 唯一的状态串行队列：会话配置、节流、缓存帧、运行意图都在这里读写。
    private let sessionQueue = DispatchQueue(label: "com.companion.space.call.camera.session")
    /// 仅 JPEG 编码用；不直接读写可变状态。
    private let frameQueue = DispatchQueue(label: "com.companion.space.call.camera.frames")
    private let ciContext = CIContext(options: nil)
    private var throttle = CallFrameThrottle()
    private var isFrontCamera = CallVideoPolicy.defaultUseFrontCamera
    private var wantsRunning = false
    private var configured = false
    private var cachedFrame: Data?
    private var observers: [NSObjectProtocol] = []

    /// 周期性 JPEG 帧（已按 `CallVideoPolicy` 编码缩放到长边 720）。
    var onFrame: ((Data) -> Void)?
    /// 采集失败/中断（相机被占用等）→ 上层降级为仅音频。
    var onFailure: ((String) -> Void)?

    override init() {
        super.init()
        observeAppLifecycle()
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        // M4 兜底：上层漏调 stop() 时也要停采集；deinit 里不能投递 weak self 的异步块。
        sessionQueue.sync {
            if session.isRunning { session.stopRunning() }
        }
    }

    /// Info.plist 是否配置了 `NSCameraUsageDescription`。
    ///
    /// 未配置时**绝不能**调用 `AVCaptureDevice.requestAccess`：系统会因缺少用途说明直接终止进程。
    static var hasUsageDescription: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
    }

    static var authorizationStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    /// 请求相机权限（仅当 `hasUsageDescription` 为真时调用）。
    static func requestAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .video) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    /// 供 `CallView` 挂载 `AVCaptureVideoPreviewLayer` 实时预览本机画面（前置/后置切换立即可见）。
    var previewSession: AVCaptureSession { session }

    /// 最新缓存 JPEG（约 2s 刷新；`nil` 表示未开相机或已停止）。用于 `audio_utterance.frame`。
    var latestCachedFrame: Data? {
        sessionQueue.sync { cachedFrame }
    }

    /// 启动采集；`useFrontCamera` 决定前后置。配置失败通过 `onFailure` 回调（不阻塞主线程）。
    func start(useFrontCamera: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.wantsRunning = true
            self.isFrontCamera = useFrontCamera
            self.configureSession(useFrontCamera: useFrontCamera)
            guard self.configured else {
                self.wantsRunning = false
                return
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    /// 停止采集（挂断、退后台）：同时清掉缓存帧，停了就不再附旧画面。
    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.wantsRunning = false
            self.cachedFrame = nil
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.throttle.reset()
        }
    }

    // MARK: - 会话配置

    private func configureSession(useFrontCamera: Bool) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        configured = false

        session.sessionPreset = .high
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }

        let position: AVCaptureDevice.Position = useFrontCamera ? .front : .back
        guard let device = Self.selectCameraDevice(position: position),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            notifyFailure("无法启动\(useFrontCamera ? "前置" : "后置")相机（设备不可用），视频已降级为仅音频")
            return
        }
        session.addInput(input)

        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frameQueue)
        guard session.canAddOutput(output) else {
            notifyFailure("相机输出通道不可用，视频已降级为仅音频")
            return
        }
        session.addOutput(output)

        if let connection = output.connection(with: .video) {
            // 固定按竖屏（home 键向下）旋转 90°：当前通话页依赖 App 的竖屏锁定，未做横屏自适应；
            // 若以后放开横屏，这里要改成按界面方向动态取 angle。
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = useFrontCamera
            }
        }
        configured = true
    }

    /// 多摄回退选型：兼容单摄、双摄、三摄（iPhone Pro）与 TrueDepth 前摄。
    private static func selectCameraDevice(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if let wide = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) {
            return wide
        }
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera,
            .builtInDualWideCamera,
            .builtInDualCamera,
            .builtInTrueDepthCamera,
            .builtInUltraWideCamera,
            .builtInWideAngleCamera,
        ]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: position)
        if let first = discovery.devices.first {
            return first
        }
        return AVCaptureDevice.default(for: .video)
    }

    private func notifyFailure(_ message: String) {
        log.error("camera failure: \(message, privacy: .public)")
        let callback = onFailure
        DispatchQueue.main.async { callback?(message) }
    }

    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.stop()
        })
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.shouldResumeOnForeground else { return }
            self.start(useFrontCamera: self.currentUseFrontCamera)
        })
    }

    private var shouldResumeOnForeground: Bool {
        sessionQueue.sync { wantsRunning }
    }

    private var currentUseFrontCamera: Bool {
        sessionQueue.sync { isFrontCamera }
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = Date().timeIntervalSince1970
        // 先按状态判是否要编码（状态只在 sessionQueue 上读）；不需要就整帧丢弃，不白烧 JPEG 编码。
        let shouldEncode = sessionQueue.sync { configured && throttle.shouldEncode(at: now) }
        guard shouldEncode,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let jpeg = Self.jpegData(
                  from: pixelBuffer,
                  context: ciContext,
                  maxEdge: CallVideoPolicy.maxEdgePixels,
                  quality: CallVideoPolicy.jpegQuality
              ) else { return }

        // 编码成功后再记账：缓存帧（2s）与周期上行（5s）共用同一份编码结果。
        let callback: ((Data) -> Void)? = sessionQueue.sync { () -> ((Data) -> Void)? in
            throttle.markEncoded(at: now)
            cachedFrame = jpeg
            guard throttle.shouldSend(at: now) else { return nil }
            throttle.markSent(at: now)
            return onFrame
        }
        guard let callback else { return }
        DispatchQueue.main.async { callback(jpeg) }
    }

    /// CVPixelBuffer → 等比缩放（长边 ≤ `maxEdge`）→ JPEG。
    private static func jpegData(
        from pixelBuffer: CVPixelBuffer,
        context: CIContext,
        maxEdge: Int,
        quality: Double
    ) -> Data? {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        guard extent.width >= 1, extent.height >= 1 else { return nil }
        let size = CallVideoPolicy.scaledSize(
            width: Int(extent.width.rounded()),
            height: Int(extent.height.rounded()),
            maxEdge: maxEdge
        )
        let scale = min(1, CGFloat(size.width) / extent.width)
        if scale < 1 {
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        guard let cgImage = context.createCGImage(image, from: image.extent) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            cgImage,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

import AVFoundation
import SwiftUI
import UIKit

/// 原生二维码扫描页（复用现有 NSCameraUsageDescription，不新增系统权限）。
/// 扫到内容后回调 `onScanned` 并自动关闭；权限被拒或无相机（如模拟器）时给出清晰降级指引。
struct PairingQRScannerView: View {
    let onScanned: @MainActor (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var permissionState: PermissionState = .checking

    private enum PermissionState {
        case checking
        case authorized
        case denied
        case unavailable
    }

    var body: some View {
        NavigationStack {
            ZStack {
                switch permissionState {
                case .checking:
                    ProgressView("正在检查相机权限…")
                case .authorized:
                    QRScannerCameraHost { code in
                        let generator = UINotificationFeedbackGenerator()
                        generator.notificationOccurred(.success)
                        onScanned(code)
                        dismiss()
                    }
                    .ignoresSafeArea()
                    .overlay(alignment: .bottom) {
                        Text("对准电脑端生成的 companion://setup 二维码即可自动填写")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(.black.opacity(0.65), in: Capsule())
                            .padding(.bottom, 32)
                    }
                case .denied:
                    unavailableView(
                        title: "未获得相机权限",
                        detail: "请前往「系统设置 → 陪伴 → 相机」开启权限，或返回使用「粘贴一键配置链接」完成配对。",
                        showSettings: true
                    )
                case .unavailable:
                    unavailableView(
                        title: "当前设备无可用相机",
                        detail: "请返回配对页，点击「粘贴一键配置链接」或使用同一 Wi-Fi 自动发现。",
                        showSettings: false
                    )
                }
            }
            .navigationTitle("扫码配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .task { await checkPermission() }
    }

    private func unavailableView(title: String, detail: String, showSettings: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if showSettings {
                Button("前往系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
    }

    private func checkPermission() async {
        guard AVCaptureDevice.default(for: .video) != nil else {
            permissionState = .unavailable
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            permissionState = .authorized
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            permissionState = granted ? .authorized : .denied
        case .denied, .restricted:
            permissionState = .denied
        @unknown default:
            permissionState = .denied
        }
    }
}

private struct QRScannerCameraHost: UIViewControllerRepresentable {
    let onCode: @MainActor (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let controller = QRScannerViewController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

private final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: (@MainActor (String) -> Void)?
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var delivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
        }

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        previewLayer = preview

        let captureSession = session
        DispatchQueue.global(qos: .userInitiated).async {
            captureSession.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let captureSession = session
        DispatchQueue.global(qos: .userInitiated).async {
            if captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let first = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = first.stringValue,
              !value.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.delivered else { return }
            self.delivered = true
            self.onCode?(value)
        }
    }
}

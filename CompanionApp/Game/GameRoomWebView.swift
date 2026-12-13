import SwiftUI
import WebKit
import CompanionKit

/// 应用内网页对局页（M44 A1）：WKWebView 宿主 + 加载/失败中文态 + 重试 + 关闭返回大厅。
/// 12 款非原生游戏的房间页在应用内打开；系统浏览器 Link 仍作为大厅兜底保留。
struct GameRoomWebView: View {
    @State private var model: GameRoomWebModel
    @Environment(\.dismiss) private var dismiss

    init(room: GameLobbyModel.RoomInfo, config: GatewayConfig, tokenStore: any TokenStore) {
        _model = State(initialValue: GameRoomWebModel(room: room, config: config, tokenStore: tokenStore))
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                if let webView = model.webView {
                    GameRoomWebViewHost(webView: webView)
                }
                switch model.phase {
                case .loading:
                    loadingOverlay
                case .failed(let message, let offline):
                    failureView(message, offline: offline)
                case .loaded:
                    EmptyView()
                }
                if let note = model.note {
                    noteBanner(note)
                }
            }
            .navigationTitle(model.room.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        model.close()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.retry()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("重新加载对局页面")
                }
            }
        }
        .task { await model.start() }
        .onDisappear { model.close() }
    }

    private var loadingOverlay: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(model.statusNote)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("正在为你和伙伴准备棋盘…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    private func failureView(_ message: String, offline: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: offline ? "wifi.slash" : "exclamationmark.triangle.fill")
                .font(.system(size: 36))
                .foregroundStyle(.orange)
            Text(offline ? "网络不可用" : "对局页面打不开")
                .font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                model.retry()
            } label: {
                Label("重试", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)

        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    private func noteBanner(_ note: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
            Text(note)
                .font(.caption)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

/// WKWebView 宿主（生命周期与加载状态由 GameRoomWebModel 维护）。
private struct GameRoomWebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

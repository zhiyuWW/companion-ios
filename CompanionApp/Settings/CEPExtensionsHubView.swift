import SwiftUI
import CompanionKit

/// CEP v2 生态扩展中心（Apple HIG Liquid Glass）：
///
/// 实时拉取 GET /extensions，动态展示所有通过 CEP 协议无侵入接入的生态插件，
/// 支持直接调用各扩展声明的移动动作（POST /ext/{namespace}/{action}）并观察 /events/ws 实时事件流。
struct CEPExtensionsHubView: View {
    let config: GatewayConfig
    let tokenStore: any TokenStore

    @State private var catalog: CEPExtensionCatalog?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var invokingAction: SelectedAction?
    @State private var actionParamDraft = ""
    @State private var actionResultText: String?
    @State private var isInvoking = false
    @State private var eventsController = EventsStreamController.shared

    private struct SelectedAction: Identifiable {
        let id = UUID()
        let namespace: String
        let cardTitle: String
        let item: CEPMobileActionItem
    }

    private var cards: [CEPExtensionCard] {
        guard let catalog else { return [] }
        return CEPExtensionHubPolicy.buildCards(from: catalog)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                busOverviewCard

                if isLoading && catalog == nil {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在探测 CEP 生态扩展…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 32)
                } else if let errorMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("暂无法读取扩展目录", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .companionGlassCard(cornerRadius: 20, padding: 16)
                } else if cards.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("暂无在线生态扩展", systemImage: "puzzlepiece.extension")
                            .font(.subheadline.weight(.semibold))
                        Text("在电脑端启用并挂载陪伴地图、游戏伴侣、一起刷视频或电脑助手后，这里会自动出现。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .companionGlassCard(cornerRadius: 20, padding: 16)
                } else {
                    ForEach(cards) { card in
                        extensionCard(card)
                    }
                }

                liveEventStreamCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("CEP 生态扩展")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isLoading)
                .accessibilityLabel("刷新扩展目录")
            }
        }
        .refreshable { await reload() }
        .task { await reload() }
        .sheet(item: $invokingAction) { target in
            actionRunnerSheet(target)
        }
    }

    private var busOverviewCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("CEP 扩展总线")
                        .font(.headline)
                    if let ver = catalog?.cepVersion, !ver.isEmpty {
                        Text(ver)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                }
                Text("已挂载 \(cards.count) 个插件 · 实时事件通道 \(eventsConnectionLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .companionGlassCard(cornerRadius: 22, padding: 16)
    }

    private var eventsConnectionLabel: String {
        switch eventsController.connectionState {
        case .connected: return "已连接"
        case .connecting: return "连接中"
        case .disconnected: return "待机"
        }
    }

    private func extensionCard(_ card: CEPExtensionCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: card.symbolName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.displayName)
                        .font(.headline)
                    Text(card.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            if !card.badges.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(card.badges) { badge in
                            Label(badge.label, systemImage: badge.symbolName)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                    }
                }
            }

            if !card.actions.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(card.actions, id: \.action) { item in
                        Button {
                            HapticEngine.shared.performMapStyle("light")
                            actionParamDraft = ""
                            actionResultText = nil
                            invokingAction = SelectedAction(namespace: card.namespace, cardTitle: card.displayName, item: item)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.action)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    if let desc = item.description, !desc.isEmpty {
                                        Text(desc)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 6)
                                Image(systemName: "play.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .companionGlassCard(cornerRadius: 22, padding: 16)
    }

    private var liveEventStreamCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("实时事件流", systemImage: "bolt.horizontal.circle.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("已收 \(eventsController.receivedCount) 条")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if eventsController.recentEvents.isEmpty {
                Text("等待服务端或外部插件经 /events/ws 推送事件…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(eventsController.recentEvents.prefix(8)) { ev in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(ev.namespace)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                        Text(ev.summary)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(Self.timeText(ev.receivedAt))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .companionGlassCard(cornerRadius: 22, padding: 16)
    }

    private func actionRunnerSheet(_ target: SelectedAction) -> some View {
        let needsURL = target.item.action.lowercased().contains("preview") || target.item.action.lowercased().contains("resolve")
        return NavigationStack {
            Form {
                Section("目标动作") {
                    LabeledContent("扩展", value: target.cardTitle)
                    LabeledContent("接口", value: "/ext/\(target.namespace)/\(target.item.action)")
                    if let desc = target.item.description, !desc.isEmpty {
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if needsURL {
                    Section("参数（视频链接或分享文案）") {
                        TextField("粘贴 B站/抖音链接或分享文案…", text: $actionParamDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                Section {
                    Button {
                        Task { await invoke(target, needsURL: needsURL) }
                    } label: {
                        HStack {
                            Spacer()
                            if isInvoking {
                                ProgressView()
                            } else {
                                Text("立即调用")
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(isInvoking || (needsURL && actionParamDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
                if let result = actionResultText {
                    Section("返回结果") {
                        Text(result)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("调用 CEP 动作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { invokingAction = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func reload() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        let store = tokenStore
        let client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await store.read().accessToken }
        )
        do {
            let cat = try await client.fetchExtensions()
            catalog = cat
        } catch {
            AppRouter.current?.reportIfAuthExpired(error)
            errorMessage = GatewayErrorText.presentation(for: error, context: .status).title
        }
    }

    private func invoke(_ target: SelectedAction, needsURL: Bool) async {
        isInvoking = true
        actionResultText = nil
        defer { isInvoking = false }
        let store = tokenStore
        let client = GatewayClient(
            baseURL: config.baseURL,
            capabilityCache: AppCapabilities.cache,
            tokenProvider: { await store.read().accessToken }
        )
        var payload: [String: JSONValue] = [:]
        if needsURL {
            payload["url"] = .string(actionParamDraft.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        do {
            let resp = try await client.invokeExtensionAction(
                namespace: target.namespace,
                action: target.item.action,
                payload: payload
            )
            HapticEngine.shared.playSignature(.gentlePresence)
            if let result = resp.result,
               let data = try? JSONEncoder().encode(result),
               let json = String(data: data, encoding: .utf8) {
                actionResultText = json
            } else {
                actionResultText = "调用成功（无附加负载）"
            }
        } catch {
            actionResultText = GatewayErrorText.presentation(for: error, context: .status).detail ?? error.localizedDescription
        }
    }

    private static func timeText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }
}

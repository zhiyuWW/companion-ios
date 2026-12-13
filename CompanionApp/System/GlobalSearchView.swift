import SwiftUI
import CompanionKit

/// 全局搜索页（M13-⑧）：纯本地过滤页面入口与设置项。
///
/// 不联网、不拉服务端、不新增协议端点（D8：Android `core/search/` 为纯本地，grep 无 Gateway/http 调用）。
/// 排序由 `CompanionKit/System/SearchIndex.swift` 的纯逻辑决定（分字段权重 + 前缀优先 + 中文子串）。
struct GlobalSearchView: View {
    let onSelect: (SearchDestination) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var showingNotWired = false

    private let catalog: [SearchCatalogItem]
    private let index: CompanionSearchIndex

    @MainActor
    init(onSelect: @escaping (SearchDestination) -> Void) {
        self.onSelect = onSelect
        let items = SearchCatalog.items(ecosystem: CEPEcosystemStore.shared.availability)
        self.catalog = items
        self.index = CompanionSearchIndex(entries: items.map(\.entry))
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matches: [SearchMatch] {
        index.search(query, limit: 30)
    }

    private var destinations: [String: SearchDestination] {
        Dictionary(uniqueKeysWithValues: catalog.map { ($0.entry.id, $0.destination) })
    }

    var body: some View {
        List {
            if trimmedQuery.isEmpty {
                Section {
                    Text("输入关键词搜索页面与设置项：中文按子串命中、英文不区分大小写；结果全部在本地计算，不联网。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("本地记录") {
                    Text("可搜索设置项、功能入口与已保存的陪伴内容。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if matches.isEmpty {
                Text("没有匹配项")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Section("结果") {
                    ForEach(matches, id: \.entry.id) { match in
                        Button {
                            select(match.entry)
                        } label: {
                            row(match)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索页面与设置项")
        .navigationTitle("搜索")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("取消") { dismiss() }
            }
        }
        .alert("未接入", isPresented: $showingNotWired) {
            Button("好", role: .cancel) {}
        } message: {
            Text("该条目暂无可用跳转（设置项定位深链未实现，仅交付本地搜索能力）。")
        }
    }

    private func row(_ match: SearchMatch) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(match.entry.title)
                    .font(.callout)
                if let subtitle = match.entry.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text(match.entry.group)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(fieldLabel(match.field))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func fieldLabel(_ field: SearchMatchField) -> String {
        switch field {
        case .title: return "标题命中"
        case .keyword: return "关键词命中"
        case .subtitle: return "说明命中"
        case .group: return "分组命中"
        }
    }

    private func select(_ entry: SearchEntry) {
        guard let destination = destinations[entry.id] else {
            showingNotWired = true
            return
        }
        if case .notWired = destination {
            showingNotWired = true
            return
        }
        onSelect(destination)
        dismiss()
    }
}

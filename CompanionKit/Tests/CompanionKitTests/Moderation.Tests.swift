import Foundation
import Testing
@testable import CompanionKit

// UGC 治理（Guideline 1.2）—— 只测新增的 CompanionKit 纯逻辑：
// 举报理由枚举归一、举报记录去重/幂等与容量、屏蔽名单增删与过滤、条款同意版本判定、空/非法输入。
// UI 不写测试（用户口径：不必要的测试不做）。

@Suite("Moderation · 举报理由归一")
struct ContentReportReasonTests {
    @Test func reasonCountAndStableIdentifiers() {
        #expect(ContentReportReason.allCases.count == 6)
        #expect(ContentReportReason.harassment.rawValue == "harassment")
        #expect(ContentReportTargetKind.mapPanel.rawValue == "map_panel")
    }

    @Test func normalizeAcceptsStableIdentifierCaseInsensitive() {
        #expect(ContentReportReason.normalize("harassment") == .harassment)
        #expect(ContentReportReason.normalize("  HARASSMENT  ") == .harassment)
        #expect(ContentReportReason.normalize("Spam") == .spam)
    }

    @Test func normalizeAcceptsChineseTitle() {
        #expect(ContentReportReason.normalize("骚扰或人身攻击") == .harassment)
        #expect(ContentReportReason.normalize("其他（含内容有误）") == .other)
    }

    @Test func normalizeRejectsEmptyAndUnknownInput() {
        #expect(ContentReportReason.normalize("") == nil)
        #expect(ContentReportReason.normalize("   \n\t ") == nil)
        #expect(ContentReportReason.normalize("看不懂的理由") == nil)
        #expect(ContentReportReason.normalize("harassment ") != .hate)
    }

    @Test func everyReasonHasDistinctNonEmptyTitle() {
        let titles = ContentReportReason.allCases.map(\.title)
        #expect(Set(titles).count == titles.count)
        #expect(titles.allSatisfy { !$0.isEmpty })
    }

    @Test func targetKindNormalizesIdentifierAndTitle() {
        #expect(ContentReportTargetKind.normalize("map_panel") == .mapPanel)
        #expect(ContentReportTargetKind.normalize("地图子面板") == .mapPanel)
        #expect(ContentReportTargetKind.normalize(" CALL ") == .call)
        #expect(ContentReportTargetKind.normalize("") == nil)
        #expect(ContentReportTargetKind.normalize("未知区域") == nil)
    }
}

@Suite("Moderation · 举报记录")
struct ContentReportTests {
    @Test func blankTargetLabelIsRejected() {
        #expect(ContentReport(targetKind: .call, targetLabel: "", reason: .spam) == nil)
        #expect(ContentReport(targetKind: .call, targetLabel: "  \n ", reason: .spam) == nil)
    }

    @Test func labelIsTrimmedCollapsedAndTruncated() throws {
        let report = try #require(ContentReport(
            targetKind: .call,
            targetLabel: "  陪伴   伙伴  ",
            reason: .spam
        ))
        #expect(report.targetLabel == "陪伴 伙伴")

        let long = String(repeating: "长", count: 120)
        let truncated = try #require(ContentReport(targetKind: .call, targetLabel: long, reason: .spam))
        #expect(truncated.targetLabel.count == ContentReport.labelLimit)
    }

    @Test func detailIsNormalizedAndTruncated() throws {
        let report = try #require(ContentReport(
            targetKind: .mapPanel,
            targetLabel: "地图子面板",
            reason: .other,
            detail: "  第一行\n\n第二行   结束  "
        ))
        #expect(report.detail == "第一行 第二行 结束")

        let longDetail = String(repeating: "d", count: 260)
        let normalized = ContentReport.normalizeDetail(longDetail)
        #expect(normalized.count == ContentReport.detailLimit)

        let noDetail = try #require(ContentReport(targetKind: .call, targetLabel: "伙伴", reason: .spam))
        #expect(noDetail.detail == "")
    }

    @Test func createdAtIsPreserved() throws {
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let report = try #require(ContentReport(
            targetKind: .call, targetLabel: "伙伴", reason: .spam, createdAt: stamp))
        #expect(report.createdAt == stamp)
    }

    @Test func receiptsStayLocalOnly() {
        #expect(ContentReport.receiptText.contains("本机"))
        #expect(ContentReport.receiptText.contains("未接入服务端审核"))
        #expect(ContentReport.boundaryNote.contains("服务端没有举报端点"))
        for forbidden in ["已上报", "已提交给平台", "人工审核已受理"] {
            #expect(!ContentReport.receiptText.contains(forbidden))
            #expect(!ContentReport.boundaryNote.contains(forbidden))
        }
    }
}

@Suite("Moderation · 举报记录去重与容量")
struct ContentReportLogTests {
    private func makeReport(reason: ContentReportReason = .spam, detail: String = "") -> ContentReport {
        ContentReport(targetKind: .call, targetLabel: "伙伴", reason: reason, detail: detail)!
    }

    @Test func appendThenCount() {
        var log = ContentReportLog()
        let outcome = log.append(makeReport())
        #expect(outcome == .appended)
        #expect(log.count == 1)
        #expect(log.latest?.reason == .spam)
    }

    @Test func duplicateFingerprintIsIdempotent() {
        var log = ContentReportLog()
        let first = makeReport(detail: "同一段内容")
        let second = makeReport(detail: "同一段内容")  // 新 UUID、同指纹
        #expect(first.id != second.id)
        let firstOutcome = log.append(first)
        #expect(firstOutcome == .appended)
        let secondOutcome = log.append(second)
        #expect(secondOutcome == .duplicate)
        #expect(log.count == 1)
        #expect(log.contains(second))
    }

    @Test func differentReasonOrDetailAppendsAgain() {
        var log = ContentReportLog()
        log.append(makeReport(reason: .spam, detail: "a"))
        let b = log.append(makeReport(reason: .spam, detail: "b"))
        #expect(b == .appended)
        let anotherReason = log.append(makeReport(reason: .hate, detail: "a"))
        #expect(anotherReason == .appended)
        #expect(log.count == 3)
        #expect(log.count(for: .spam) == 2)
        #expect(log.count(for: .hate) == 1)
        #expect(log.count(for: .sexual) == 0)
    }

    @Test func capacityDropsOldestKeepsNewest() {
        var log = ContentReportLog(capacity: 2)
        log.append(makeReport(detail: "1"))
        log.append(makeReport(detail: "2"))
        log.append(makeReport(detail: "3"))
        #expect(log.count == 2)
        #expect(log.reports.map(\.detail) == ["2", "3"])
        #expect(log.capacity == 2)
    }

    @Test func initClampsCapacityAndDropsOldest() {
        var source = ContentReportLog(capacity: 3)
        source.append(makeReport(detail: "1"))
        source.append(makeReport(detail: "2"))
        let restored = ContentReportLog(reports: source.reports, capacity: 0)
        #expect(restored.capacity == 1)
        #expect(restored.count == 1)
        #expect(restored.latest?.detail == "2")
    }
}

@Suite("Moderation · 本机屏蔽名单")
struct BlockListTests {
    @Test func blockAndUnblock() {
        var list = BlockList()
        #expect(list.isEmpty)
        let blocked = list.block("Companion-A")
        #expect(blocked)
        #expect(list.count == 1)
        #expect(list.isBlocked("companion-a"))
        let duplicate = list.block("companion-a")   // 幂等：重复屏蔽不再新增
        #expect(!duplicate)
        let removed = list.unblock("  COMPANION-A ")
        #expect(removed)
        #expect(list.isEmpty)
        let removedAgain = list.unblock("companion-a")
        #expect(!removedAgain)
    }

    @Test func invalidIdentifiersAreIgnored() {
        var list = BlockList()
        let blank = list.block("")
        #expect(!blank)
        let whitespace = list.block("  \n\t")
        #expect(!whitespace)
        #expect(list.isEmpty)
        #expect(!list.isBlocked(""))
        #expect(BlockList(identifiers: ["", "   ", "ok"]).count == 1)
    }

    @Test func identifiersAreCollapsedAndCaseFolded() {
        var list = BlockList()
        let inserted = list.block("  陪伴   伙伴  ")
        #expect(inserted)
        #expect(list.isBlocked("陪伴 伙伴"))
        #expect(list.sortedIdentifiers == ["陪伴 伙伴"])
    }

    @Test func filterPointHidesBlockedAuthor() {
        var list = BlockList()
        list.block("bob")
        #expect(list.allowsIncoming(from: "alice"))
        #expect(!list.allowsIncoming(from: "bob"))
        let messages = [(author: "alice", text: "hi"), (author: "bob", text: "spam")]
        let visible = list.filterMessages(messages) { $0.author }
        #expect(visible.map(\.text) == ["hi"])
    }

    @Test func boundaryNoteSaysLocalOnly() {
        #expect(BlockList.boundaryNote.contains("本机屏蔽"))
        #expect(BlockList.boundaryNote.contains("不是封禁"))
        #expect(BlockList.boundaryNote.contains("不会提交给服务端"))
        #expect(!BlockList.boundaryNote.contains("已封禁"))
    }
}

@Suite("Moderation · 条款同意前置")
struct CommunityGuidelinesTests {
    @Test func onlyCurrentVersionCountsAsAccepted() {
        #expect(!CommunityGuidelines.isAccepted(storedVersion: nil))
        #expect(!CommunityGuidelines.isAccepted(storedVersion: ""))
        #expect(!CommunityGuidelines.isAccepted(storedVersion: "   "))
        #expect(!CommunityGuidelines.isAccepted(storedVersion: "2025-01-01"))
        #expect(CommunityGuidelines.isAccepted(storedVersion: CommunityGuidelines.version))
        #expect(CommunityGuidelines.isAccepted(storedVersion: "  \(CommunityGuidelines.version)  "))
    }

    @Test func guidelinesContentStatesRealBoundary() {
        let text = CommunityGuidelines.items.joined(separator: "\n")
        #expect(CommunityGuidelines.items.count >= 4)
        #expect(text.contains("模型生成"))
        #expect(text.contains("本机"))
        #expect(text.contains("未接入服务端审核"))
        #expect(CommunityGuidelines.acknowledgement == "本机处理，未接入服务端审核")
        #expect(!text.contains("已上报"))
    }

    @Test func versionIsNotEmptyAndStable() {
        #expect(!CommunityGuidelines.version.isEmpty)
        #expect(CommunityGuidelines.isAccepted(storedVersion: CommunityGuidelines.version))
    }
}

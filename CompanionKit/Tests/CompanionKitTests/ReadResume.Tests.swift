import Foundation
import Testing
@testable import CompanionKit

// 一起读本机续读：位置序列化、去重/上限、越界静默回退（不崩溃）与持久化。
// 只落本机 UserDefaults，不进 SQLite、不动迁移（见 ReadResume.swift 文件头）。

private func makeReadResumeDefaults() -> UserDefaults {
    let name = "ReadResumeTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@Suite("一起读续读：位置校验")
struct ReadResumePolicyTests {
    @Test func entryClampsNegativePosition() {
        let entry = ReadResumeEntry(bookKey: "local:书", chapterIndex: -3, paragraphIndex: -9)
        #expect(entry.chapterIndex == 0)
        #expect(entry.paragraphIndex == 0)
        #expect(entry.sanitized == entry)
    }

    @Test func resolvedChapterReturnsNilOutOfBounds() {
        let entry = ReadResumeEntry(bookKey: "local:书", chapterIndex: 2, paragraphIndex: 0)
        #expect(ReadResumePolicy.resolvedChapter(entry, chapterCount: 3) == 2)
        #expect(ReadResumePolicy.resolvedChapter(entry, chapterCount: 2) == nil)
        #expect(ReadResumePolicy.resolvedChapter(entry, chapterCount: 0) == nil)
        #expect(ReadResumePolicy.resolvedChapter(entry, chapterCount: -1) == nil)
    }

    @Test func clampedParagraphFallsBackToZeroWhenUnknown() {
        #expect(ReadResumePolicy.clampedParagraph(5, paragraphCount: 0) == 0)
        #expect(ReadResumePolicy.clampedParagraph(5, paragraphCount: 10) == 5)
        #expect(ReadResumePolicy.clampedParagraph(99, paragraphCount: 10) == 9)
        #expect(ReadResumePolicy.clampedParagraph(-4, paragraphCount: 10) == 0)
    }

    @Test func locationSummaryIsChineseAndOneBased() {
        let entry = ReadResumeEntry(bookKey: "local:书", chapterIndex: 2, paragraphIndex: 11)
        #expect(entry.locationSummary == "第 3 章 · 第 12 段")
    }
}

@Suite("一起读续读：最近条目清洗与上限")
struct ReadResumeListTests {
    @Test func sanitizedDropsEmptyBookKeyAndKeepsLatestPerBook() {
        let raw = [
            ReadResumeEntry(bookKey: "local:书", chapterIndex: 1, paragraphIndex: 2, updatedAt: 10),
            ReadResumeEntry(bookKey: "", chapterIndex: 0, paragraphIndex: 0, updatedAt: 99),
            ReadResumeEntry(bookKey: "local:书", chapterIndex: 3, paragraphIndex: 4, updatedAt: 20),
            ReadResumeEntry(bookKey: "book-2", chapterIndex: 0, paragraphIndex: 0, updatedAt: 5),
        ]
        let cleaned = ReadResumePolicy.sanitized(raw)
        #expect(cleaned.count == 2)
        #expect(cleaned.first?.bookKey == "local:书")
        #expect(cleaned.first?.chapterIndex == 3)
        #expect(cleaned.first?.updatedAt == 20)
    }

    @Test func recordingUpsertsToFrontAndCapsAtFive() {
        var entries: [ReadResumeEntry] = []
        for index in 0..<7 {
            entries = ReadResumePolicy.recording(
                ReadResumeEntry(bookKey: "book-\(index)", chapterIndex: index, paragraphIndex: 0, updatedAt: Double(index)),
                into: entries
            )
        }
        #expect(entries.count == ReadResumePolicy.maxEntries)
        #expect(entries.count == 5)
        #expect(entries.first?.bookKey == "book-6")

        entries = ReadResumePolicy.recording(
            ReadResumeEntry(bookKey: "book-6", chapterIndex: 9, paragraphIndex: 9, updatedAt: 100),
            into: entries
        )
        #expect(entries.count == 5)
        #expect(entries.first?.chapterIndex == 9)
    }

    @Test func recordingEmptyBookKeyIsIgnored() {
        let existing = [ReadResumeEntry(bookKey: "local:书", chapterIndex: 1, paragraphIndex: 0, updatedAt: 1)]
        let next = ReadResumePolicy.recording(ReadResumeEntry(bookKey: "", chapterIndex: 9, paragraphIndex: 9, updatedAt: 9), into: existing)
        #expect(next == ReadResumePolicy.sanitized(existing))
    }
}

@Suite("一起读续读：持久化")
struct ReadResumeStoreTests {
    @Test func roundTripClearAndCorruptFallback() {
        let defaults = makeReadResumeDefaults()
        let store = ReadResumeStore(defaults: defaults)
        #expect(ReadResumeStore.dataKey == "companion.read.resume.v1")
        #expect(store.load().isEmpty)
        store.save([
            ReadResumeEntry(bookKey: "local:甲", bookTitle: "甲", chapterIndex: 1, paragraphIndex: 2, updatedAt: 1),
        ])
        #expect(store.load().count == 1)
        #expect(store.load().first?.bookTitle == "甲")
        store.clear()
        #expect(store.load().isEmpty)
        defaults.set(Data([0x00, 0x01]), forKey: ReadResumeStore.dataKey)
        #expect(store.load().isEmpty)
    }

    @Test func codecRoundTripPreservesSnakeJSONShape() throws {
        let entry = ReadResumeEntry(bookKey: "local:乙", bookTitle: "乙", chapterIndex: 4, paragraphIndex: 7, updatedAt: 12)
        let data = try JSONEncoder().encode([entry])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("bookKey"))
        #expect(text.contains("chapterIndex"))
        #expect(text.contains("paragraphIndex"))
        #expect(ReadResumeStore.decode(data) == [entry])
    }
}

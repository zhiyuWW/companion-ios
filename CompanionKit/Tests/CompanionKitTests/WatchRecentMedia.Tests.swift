import Foundation
import Testing
@testable import CompanionKit

// 一起看「最近用过的媒体直链」：合法性、去重键、最近优先、上限、一键清除与持久化。
// 只落本机 UserDefaults，不同步服务端（见 WatchRecentMedia.swift 文件头）。

private func makeWatchRecentDefaults() -> UserDefaults {
    let name = "WatchRecentMediaTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@Suite("一起看最近媒体：直链校验与去重键")
struct WatchMediaLinkTests {
    @Test func acceptsHTTPAndHTTPSWithHost() {
        #expect(WatchMediaLink.isValid("https://example.com/movie.m3u8"))
        #expect(WatchMediaLink.isValid("  http://192.0.2.10:8080/a.mp4  "))
    }

    @Test func rejectsNonHTTPEmptyAndHostless() {
        #expect(!WatchMediaLink.isValid(""))
        #expect(!WatchMediaLink.isValid("   "))
        #expect(!WatchMediaLink.isValid("ftp://example.com/a.mp4"))
        #expect(!WatchMediaLink.isValid("file:///tmp/a.mp4"))
        #expect(!WatchMediaLink.isValid("https:///no-host.m3u8"))
        #expect(!WatchMediaLink.isValid("not a url"))
    }

    @Test func dedupeKeyIsCaseInsensitiveOnlyForSchemeAndHost() {
        let a = WatchMediaLink.normalizedKey("HTTPS://Example.COM/Movie.m3u8")
        let b = WatchMediaLink.normalizedKey("https://example.com/Movie.m3u8")
        #expect(a == b)
        let c = WatchMediaLink.normalizedKey("https://example.com/movie.m3u8")
        #expect(a != c)
        let withQuery = WatchMediaLink.normalizedKey("https://example.com/a.m3u8?token=1")
        let withoutQuery = WatchMediaLink.normalizedKey("https://example.com/a.m3u8")
        #expect(withQuery != withoutQuery)
    }

    @Test func displayNameFallsBackToFileNameThenHost() {
        #expect(WatchMediaLink.displayName(title: "片名", url: "https://example.com/a.mp4") == "片名")
        #expect(WatchMediaLink.displayName(title: "", url: "https://example.com/a.mp4") == "a.mp4")
        #expect(WatchMediaLink.displayName(title: "", url: "https://example.com/") == "example.com")
    }
}

@Suite("一起看最近媒体：记录规则与持久化")
struct WatchRecentMediaPolicyTests {
    @Test func recordKeepsMostRecentFirstAndDeduplicates() {
        var entries: [WatchRecentMediaEntry] = []
        entries = WatchRecentMediaPolicy.record(url: "https://a.com/1.mp4", now: 10, in: entries)
        entries = WatchRecentMediaPolicy.record(url: "https://a.com/2.mp4", now: 20, in: entries)
        entries = WatchRecentMediaPolicy.record(url: "https://A.com/1.mp4", now: 30, in: entries)
        #expect(entries.count == 2)
        #expect(entries.first?.normalizedKey == WatchMediaLink.normalizedKey("https://a.com/1.mp4"))
        #expect(entries.first?.lastUsedAt == 30)
    }

    @Test func recordCapsAtFiveEntries() {
        var entries: [WatchRecentMediaEntry] = []
        for index in 0..<8 {
            entries = WatchRecentMediaPolicy.record(url: "https://a.com/\(index).mp4", now: Double(index), in: entries)
        }
        #expect(entries.count == WatchRecentMediaPolicy.maxEntries)
        #expect(entries.count == 5)
        #expect(entries.first?.url == "https://a.com/7.mp4")
    }

    @Test func invalidURLIsNotRecorded() {
        let existing = [WatchRecentMediaEntry(url: "https://a.com/1.mp4", lastUsedAt: 1)]
        let next = WatchRecentMediaPolicy.record(url: "file:///tmp/a.mp4", now: 5, in: existing)
        #expect(next == WatchRecentMediaPolicy.sanitized(existing))
    }

    @Test func sanitizedDropsInvalidSortsAndTruncates() {
        let raw = [
            WatchRecentMediaEntry(url: "https://a.com/1.mp4", lastUsedAt: 1),
            WatchRecentMediaEntry(url: "", lastUsedAt: 9),
            WatchRecentMediaEntry(url: "https://a.com/2.mp4", lastUsedAt: 5),
            WatchRecentMediaEntry(url: "ftp://a.com/3.mp4", lastUsedAt: 8),
        ]
        let cleaned = WatchRecentMediaPolicy.sanitized(raw)
        #expect(cleaned.count == 2)
        #expect(cleaned.first?.url == "https://a.com/2.mp4")
    }

    @Test func entryClampsNegativeTimestamp() {
        let entry = WatchRecentMediaEntry(url: "https://a.com/1.mp4", lastUsedAt: -5)
        #expect(entry.lastUsedAt == 0)
    }

    @Test func privateLinksCanPlayButDoNotEnterHistory() throws {
        let defaults = makeWatchRecentDefaults()
        let store = WatchRecentMediaStore(defaults: defaults)
        let plain = WatchRecentMediaEntry(url: "https://example.test/clip.mp4")
        let privateLinks = ["https://example.test/a?opaque=value", "https://example.test/b#secret",
                            "https://name:password@example.test/c"]
        for url in privateLinks {
            #expect(WatchMediaLink.isValid(url))
            #expect(WatchRecentMediaPolicy.record(url: url, now: 1, in: [plain]) == [plain])
        }
        let legacy = [plain] + privateLinks.map { WatchRecentMediaEntry(url: $0) }
        defaults.set(try JSONEncoder().encode(legacy), forKey: WatchRecentMediaStore.dataKey)
        #expect(store.load() == [plain])
        let data = try #require(defaults.data(forKey: WatchRecentMediaStore.dataKey))
        #expect(try JSONDecoder().decode([WatchRecentMediaEntry].self, from: data) == [plain])
        store.save(legacy)
        #expect(store.load() == [plain])
    }

    @Test func storeRoundTripClearAndCorruptFallback() {
        let defaults = makeWatchRecentDefaults()
        let store = WatchRecentMediaStore(defaults: defaults)
        #expect(WatchRecentMediaStore.dataKey == "companion.watch.recentMedia.v1")
        #expect(store.load().isEmpty)
        store.save([WatchRecentMediaEntry(url: "https://a.com/1.mp4", title: "片名", lastUsedAt: 1)])
        #expect(store.load().count == 1)
        #expect(store.load().first?.title == "片名")
        store.clear()
        #expect(store.load().isEmpty)
        defaults.set(Data([0x7B, 0x7D]), forKey: WatchRecentMediaStore.dataKey)
        #expect(store.load().isEmpty)
    }
}

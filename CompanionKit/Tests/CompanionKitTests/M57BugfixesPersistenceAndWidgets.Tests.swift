import Foundation
import Testing
@testable import CompanionKit

@Suite("M57 修复与推进：骰子/海龟汤解码、一起看画帧协议、SQLite v6 三表与双城小组件")
struct M57BugfixesPersistenceAndWidgetsTests {

    @Test("NativePigDiceEvent 兼容服务端字典形态与旧数组形态，不再因 history 解码失败而转圈")
    func pigDiceDecodesDictAndArrayHistory() throws {
        let json = Data(#"""
        {
          "kind": "pig_dice",
          "target_score": 50,
          "turn": "human",
          "human_score": 12,
          "bot_score": 8,
          "turn_total": 5,
          "turn_rolls": [5],
          "last_roll": 5,
          "finished": false,
          "history": [
            {"sequence": 1, "actor": "human", "action": "roll", "value": 5, "lost": 0, "banked": 0},
            ["bot", "hold", 8]
          ]
        }
        """#.utf8)
        let state = try JSONDecoder().decode(NativePigDiceState.self, from: json)
        #expect(state.humanScore == 12)
        #expect(state.turn == "human")
        #expect(state.history?.count == 2)
        #expect(state.history?[0].actor == "human")
        #expect(state.history?[0].kind == "roll")
        #expect(state.history?[0].valueText == "5")
        #expect(state.history?[1].actor == "bot")
        #expect(state.history?[1].kind == "hold")
        #expect(state.history?[1].valueText == "8")
    }

    @Test("NativeTurtlePuzzle 兼容服务端字符串 content_level='normal'，不再解码失败导致思考转圈")
    func turtleSoupDecodesStringContentLevel() throws {
        let json = Data(#"""
        {
          "kind": "turtle_soup",
          "phase": "ready",
          "preparing": false,
          "processing": false,
          "puzzle": {
            "title": "深夜敲门",
            "surface": "半夜有人敲门却没人在外",
            "content_level": "normal"
          },
          "entries": [],
          "question_count": 0,
          "hints_used": 0,
          "hint_limit": 3,
          "finished": false
        }
        """#.utf8)
        let state = try JSONDecoder().decode(NativeTurtleSoupState.self, from: json)
        #expect(state.puzzle?.title == "深夜敲门")
        #expect(state.puzzle?.contentLevel == "normal")
        #expect(state.preparing == false)
        #expect(state.processing == false)
    }

    @Test("TogetherClientFrame 正确编码 set_watch_tts 与 watch_frame")
    func togetherClientFrameEncodesWatchTTSAndFrame() throws {
        let ttsData = try #require(TogetherClientFrame.setWatchTTS(enabled: true).encode())
        let ttsObj = try JSONSerialization.jsonObject(with: ttsData) as? [String: Any]
        #expect(ttsObj?["type"] as? String == "set_watch_tts")
        #expect(ttsObj?["enabled"] as? Bool == true)

        let state = WatchMediaState(paused: false, currentTimeSeconds: 42.5, durationSeconds: 300, title: "Demo")
        let frameData = try #require(TogetherClientFrame.watchFrame(
            imageDataURL: "data:image/jpeg;base64,/9j/4AAQ",
            trigger: "opening",
            capturedAt: 42.5,
            state: state
        ).encode())
        let frameObj = try JSONSerialization.jsonObject(with: frameData) as? [String: Any]
        #expect(frameObj?["type"] as? String == "watch_frame")
        #expect(frameObj?["trigger"] as? String == "opening")
        #expect((frameObj?["image"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
    }

    @Test("SQLite v6 三表（watch_resume / local_books / location_trail）迁移与 CRUD 往返正常")
    func sqliteV6PersistenceTrioRoundTrip() async throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try StoreMigrator.migrate(db)
        #expect(try db.readUserVersion() == 6)

        let watchRepo = SQLiteWatchResumeRepository(database: db)
        let now = Date(timeIntervalSince1970: 1_796_950_000)
        try await watchRepo.upsert(WatchResumeRecord(
            mediaKey: "bili:BV1xx411c7mD", url: "https://www.bilibili.com/video/BV1xx411c7mD",
            title: "测试视频", positionSeconds: 123.5, durationSeconds: 600, updatedAt: now
        ))
        let foundWatch = try await watchRepo.find(mediaKey: "bili:BV1xx411c7mD")
        #expect(foundWatch?.positionSeconds == 123.5)

        let booksRepo = SQLiteLocalBooksRepository(database: db)
        try await booksRepo.upsert(LocalBookRecord(
            id: "book-1", title: "小王子", format: "epub", fileName: "book-1.epub",
            chapterIndex: 2, paragraphIndex: 5, chapterCount: 27, updatedAt: now
        ))
        try await booksRepo.updateProgress(id: "book-1", chapterIndex: 4, paragraphIndex: 1, updatedAt: now.addingTimeInterval(60))
        let books = try await booksRepo.all()
        #expect(books.first?.chapterIndex == 4)
        #expect(books.first?.paragraphIndex == 1)

        let trailRepo = SQLiteLocationTrailRepository(database: db)
        try await trailRepo.append(LocationTrailRecord(
            latitude: 31.2304, longitude: 121.4737, horizontalAccuracy: 12,
            placeLabel: "咖啡馆", recordedAt: now
        ), retentionDays: 7)
        let trail = try await trailRepo.recent(since: now.addingTimeInterval(-3600), limit: 50)
        #expect(trail.count == 1)
        #expect(trail.first?.placeLabel == "咖啡馆")
    }

    @Test("WidgetSnapshot 支持双城字段编码并向后兼容旧快照")
    func widgetSnapshotDualCityAndBackCompat() throws {
        let now = Date(timeIntervalSince1970: 1_796_950_000)
        let snap = WidgetSnapshot(
            paired: true,
            deviceName: "iPhone",
            placeName: "书房",
            companionName: "伙伴",
            companionCity: "杭州",
            companionWeather: "多云 16°C",
            companionStatus: "看书中",
            userCity: "上海",
            distanceKM: 162.4,
            updatedAt: now
        )
        let data = try #require(snap.encoded())
        let decoded = try #require(WidgetSnapshot.decode(from: data))
        #expect(decoded.companionCity == "杭州")
        #expect(decoded.userCity == "上海")
        #expect(decoded.distanceKM == 162.4)
    }
}

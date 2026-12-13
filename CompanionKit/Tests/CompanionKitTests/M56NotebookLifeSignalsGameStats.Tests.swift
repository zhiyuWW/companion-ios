import Foundation
import Testing
@testable import CompanionKit

@Suite("M56 推进：手记/瞬间、生活信号低能耗节流与 v5 游戏战绩")
struct M56NotebookLifeSignalsGameStatsTests {

    @Test("v5 game_stats 迁移幂等且同 game_id 防重复记账")
    func gameStatsMigrationAndIdempotentRecording() async throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try StoreMigrator.migrate(db)
        #expect(try db.readUserVersion() == StoreMigrator.currentVersion)
        try StoreMigrator.migrate(db)
        #expect(try db.readUserVersion() == StoreMigrator.currentVersion)

        let repo = SQLiteGameStatsRepository(database: db)
        let r1 = try await repo.recordMatch(gameType: "gomoku", outcome: .win, gameID: "g-1", playedAt: Date(timeIntervalSince1970: 1000))
        #expect(r1.totalPlayed == 1)
        #expect(r1.wins == 1)
        #expect(r1.winRatePercent == 100)

        // 同一 gameID 重入不重复计数
        let dup = try await repo.recordMatch(gameType: "gomoku", outcome: .win, gameID: "g-1", playedAt: Date(timeIntervalSince1970: 1005))
        #expect(dup.totalPlayed == 1)

        let r2 = try await repo.recordMatch(gameType: "gomoku", outcome: .loss, gameID: "g-2", playedAt: Date(timeIntervalSince1970: 2000))
        #expect(r2.totalPlayed == 2)
        #expect(r2.wins == 1)
        #expect(r2.losses == 1)
        #expect(r2.winRatePercent == 50)

        let all = try await repo.all()
        #expect(all.count == 1)
    }

    @Test("NotebookPolicy 过滤排序、Moment 构造与不造假同步态")
    func notebookPolicyFilterMomentAndHonestSync() {
        let now = Date(timeIntervalSince1970: 1_796_900_000)
        let e1 = DiaryEntry(
            id: 1, title: "傍晚散步", content: "风很舒服", moodEmoji: "🌿",
            createdAt: now.addingTimeInterval(-3600), updatedAt: now.addingTimeInterval(-3600),
            tagsCSV: "散步", isPinned: false, isDraft: true, syncedAt: nil, syncMomentID: nil
        )
        let e2 = DiaryEntry(
            id: 2, title: "置顶笔记", content: "今天很开心", moodEmoji: "☀️",
            createdAt: now.addingTimeInterval(-7200), updatedAt: now.addingTimeInterval(-7200),
            tagsCSV: "心情", isPinned: true, isDraft: false, syncedAt: now, syncMomentID: "m-2"
        )
        let sorted = NotebookPolicy.filterAndSort([e1, e2], filter: .all)
        #expect(sorted.map(\.id) == [2, 1])
        #expect(NotebookPolicy.filterAndSort([e1, e2], filter: .synced).map(\.id) == [2])
        #expect(NotebookPolicy.filterAndSort([e1, e2], filter: .localOnly).map(\.id) == [1])

        let req = NotebookPolicy.makeMomentRequest(entry: e1, photoJPEG: Data([0xFF, 0xD8]), pinToMap: true)
        #expect(req.kind == "photo")
        #expect(req.pinToMap == true)
        #expect(req.caption.contains("傍晚散步"))

        let localOnlyRes = MomentUploadResult.makeSavedLocalOnly(kind: "note")
        let afterLocal = NotebookPolicy.applyingSyncResult(localOnlyRes, to: e1, syncedAt: now)
        #expect(afterLocal.syncedAt == nil)

        let syncedRes = MomentUploadResult(
            momentID: "m-99", kind: "photo", deliveredToChat: true, pinnedToMap: true,
            mapPinID: "p-1", mapPinReason: nil, receivedAt: now.timeIntervalSince1970,
            unsupportedOnServer: false, savedLocalOnly: false
        )
        let afterSync = NotebookPolicy.applyingSyncResult(syncedRes, to: e1, syncedAt: now)
        #expect(afterSync.syncedAt == now)
        #expect(afterSync.syncMomentID == "m-99")
        #expect(afterSync.isDraft == false)
    }

    @Test("LifeSignalsComposer 构造低电量/车载卡片并遵守低能耗节流窗口")
    func lifeSignalsComposerAndThrottle() {
        let now = Date(timeIntervalSince1970: 1_796_900_000)
        let input = LifeSignalsSnapshotInput(
            batteryPercent: 15,
            isCharging: false,
            isLowPowerMode: true,
            audioRoute: "car",
            bluetoothDeviceName: "CarPlay",
            isCarBluetooth: true,
            localHour: 14
        )
        let batch = LifeSignalsComposer.buildBatch(from: input, now: now)
        #expect(batch.systemContext?.batteryPercent == 15)
        #expect(batch.systemContext?.lowBatteryAlert == true)
        #expect(batch.systemContext?.carBluetoothConnected == true)
        #expect(batch.cards.count == 2)

        // 首次必传
        #expect(LifeSignalsComposer.shouldUpload(
            signature: input.dedupSignature, lastSignature: nil, lastUploadedAt: nil,
            now: now, isLowPowerMode: true, localHour: 14
        ))
        // 同签名在低电量 30 分钟窗口内节流跳过
        #expect(!LifeSignalsComposer.shouldUpload(
            signature: input.dedupSignature, lastSignature: input.dedupSignature,
            lastUploadedAt: now.addingTimeInterval(-600),
            now: now, isLowPowerMode: true, localHour: 14
        ))
        // 签名变化（如插上充电）超过 60s 即允许上报
        #expect(LifeSignalsComposer.shouldUpload(
            signature: "changed", lastSignature: input.dedupSignature,
            lastUploadedAt: now.addingTimeInterval(-120),
            now: now, isLowPowerMode: true, localHour: 14
        ))
    }
}

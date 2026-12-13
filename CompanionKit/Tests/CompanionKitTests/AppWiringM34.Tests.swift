import Foundation
import Testing
import CompanionKit

/// M34 App 层接线依赖的生产纯逻辑回归（不测 App 层私有类型）：
/// - 图片加载器的中文降级文案与「缓存键 = 绝对 URL」；
/// - 健康待发快照在前台重放时的「端点缺失保留 / 端点可用才入队 / 同 request_id 去重」。
@Suite("M34 App 接线：图片降级文案与健康待发重放")
struct AppWiringM34Tests {

    @Test func imageFailureFallbackMessagesAreChinese() {
        #expect(ImageLoadFallbackText.message(for: .unauthorized) == "需要重新配对后才能加载图片")
        #expect(ImageLoadFallbackText.message(for: .notFound) == "图片不存在")
        #expect(ImageLoadFallbackText.message(for: .retryable) == "图片暂时加载失败")
        #expect(ImageLoadFallbackText.message(for: .unrecoverable) == "图片无法加载")
    }

    @Test func imageCacheKeyIsAbsoluteURLForRelativeResource() {
        let base = URL(string: "https://gateway.example.test:8443")!
        let request = ImageAuthPolicy.makeRequest(raw: "/media/avatar.png", baseURL: base, token: "token-redacted")
        #expect(request?.cacheKey == "https://gateway.example.test:8443/media/avatar.png")
        #expect(request?.headers["Authorization"] == "Bearer token-redacted")
    }

    @Test func healthPendingReplayKeepsLocalCopyWhenEndpointUnsupported() async {
        let store = InMemoryHealthSnapshotStore()
        await store.save(HealthPendingSnapshot(requestID: "req-held", body: Data("placeholder".utf8), createdAt: Date()))
        let probe = M34ProbeStub(.unsupportedEndpoint)
        let enqueuer = M34EnqueuerStub()
        let coordinator = HealthUploadCoordinator(probe: probe, enqueuer: enqueuer, store: store)

        #expect(await coordinator.flushPendingSnapshots() == 0)
        #expect(await store.load().count == 1)
        #expect(await enqueuer.requestIDs().isEmpty)
    }

    @Test func healthPendingReplayEnqueuesWhenEndpointAvailable() async {
        let store = InMemoryHealthSnapshotStore()
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        await store.save(HealthPendingSnapshot(requestID: "req-1", body: Data("first".utf8), createdAt: first))
        await store.save(HealthPendingSnapshot(requestID: "req-2", body: Data("second".utf8), createdAt: first.addingTimeInterval(60)))
        let probe = M34ProbeStub(.available)
        let enqueuer = M34EnqueuerStub()
        let coordinator = HealthUploadCoordinator(probe: probe, enqueuer: enqueuer, store: store)

        #expect(await coordinator.flushPendingSnapshots() == 2)
        #expect(await store.load().isEmpty)
        #expect(await enqueuer.requestIDs() == ["req-1", "req-2"])
    }

    @Test func pendingStoreDedupesSameRequestID() async {
        let store = InMemoryHealthSnapshotStore()
        let snapshot = HealthPendingSnapshot(requestID: "dup", body: Data("same".utf8), createdAt: Date())
        await store.save(snapshot)
        await store.save(snapshot)
        #expect(await store.load().count == 1)
    }
}

private actor M34ProbeStub: HealthEndpointProbing {
    private let result: HealthEndpointAvailability
    init(_ result: HealthEndpointAvailability) { self.result = result }
    func probeHealthSnapshotEndpoint() async -> HealthEndpointAvailability { result }
}

private actor M34EnqueuerStub: HealthSnapshotEnqueuing {
    private var calls: [(requestID: String, body: Data)] = []
    func enqueueHealthSnapshot(body: Data, requestID: String) async {
        calls.append((requestID, body))
    }
    func requestIDs() -> [String] { calls.map { $0.requestID } }
}

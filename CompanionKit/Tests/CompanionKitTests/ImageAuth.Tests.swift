import Foundation
import Testing
@testable import CompanionKit

@Suite("图片 Bearer 鉴权（M33 B3）")
struct ImageAuthTests {
    private let gateway = URL(string: "http://192.0.2.10:6322")!
    private let token = "fake-native-ticket-0123456789abcdef"

    @Test("绝对路径拼到网关 origin")
    func resolvesAbsolutePath() {
        #expect(ImageAuthPolicy.resolveURL(raw: "/avatar/a.png", baseURL: gateway)?.absoluteString == "http://192.0.2.10:6322/avatar/a.png")
        #expect(ImageAuthPolicy.resolveURL(raw: "/map/api/scene", baseURL: gateway)?.absoluteString == "http://192.0.2.10:6322/map/api/scene")
    }

    @Test("裸路径拼到 origin 根；空白被裁剪")
    func resolvesBarePath() {
        #expect(ImageAuthPolicy.resolveURL(raw: "  a/b.png  ", baseURL: gateway)?.absoluteString == "http://192.0.2.10:6322/a/b.png")
    }

    @Test("绝对 http(s) URL 原样返回")
    func keepsAbsoluteURL() {
        #expect(ImageAuthPolicy.resolveURL(raw: "https://cdn.example.test/x.png", baseURL: gateway)?.absoluteString == "https://cdn.example.test/x.png")
    }

    @Test("拒绝：nil/空串/协议相对/non-http scheme/控制字符")
    func rejectsUnsafe() {
        #expect(ImageAuthPolicy.resolveURL(raw: nil, baseURL: gateway) == nil)
        #expect(ImageAuthPolicy.resolveURL(raw: "   ", baseURL: gateway) == nil)
        #expect(ImageAuthPolicy.resolveURL(raw: "//evil.example.test/a.png", baseURL: gateway) == nil)
        #expect(ImageAuthPolicy.resolveURL(raw: "javascript:alert(1)", baseURL: gateway) == nil)
        #expect(ImageAuthPolicy.resolveURL(raw: "data:image/png;base64,AA", baseURL: gateway) == nil)
        #expect(ImageAuthPolicy.resolveURL(raw: "/a\u{0}b.png", baseURL: gateway) == nil)
    }

    @Test("无网关 origin 时相对路径解析失败")
    func failsWithoutOrigin() {
        #expect(ImageAuthPolicy.resolveURL(raw: "/avatar/a.png", baseURL: URL(string: "file:///tmp/x")!) == nil)
    }

    @Test("同源判定：scheme/host 大小写与默认端口归一")
    func sameOriginNormalizes() {
        #expect(ImageAuthPolicy.isSameOrigin(URL(string: "http://Host.test/a")!, URL(string: "http://host.test:80/b")!))
        #expect(ImageAuthPolicy.isSameOrigin(URL(string: "https://host.test/a")!, URL(string: "https://host.test:443/b")!))
        #expect(!ImageAuthPolicy.isSameOrigin(URL(string: "http://host.test/a")!, URL(string: "https://host.test/b")!))
        #expect(!ImageAuthPolicy.isSameOrigin(URL(string: "http://host.test:6322/a")!, URL(string: "http://host.test:6323/b")!))
    }

    @Test("同源 + 令牌 → 双鉴权头；缓存键为绝对 URL")
    func addsHeadersForSameOrigin() throws {
        let request = try #require(ImageAuthPolicy.makeRequest(raw: "/avatar/a.png", baseURL: gateway, token: token))
        #expect(request.headers["Authorization"] == "Bearer \(token)")
        #expect(request.headers["X-Companion-Mobile-Token"] == token)
        #expect(request.cacheKey == "http://192.0.2.10:6322/avatar/a.png")
    }

    @Test("令牌两侧空白被裁剪")
    func trimsToken() throws {
        let request = try #require(ImageAuthPolicy.makeRequest(raw: "/avatar/a.png", baseURL: gateway, token: "  \(token)  "))
        #expect(request.headers["Authorization"] == "Bearer \(token)")
    }

    @Test("跨源绝对 URL 不带任何鉴权头（绝不外泄令牌）")
    func omitsHeadersForForeignOrigin() throws {
        let request = try #require(ImageAuthPolicy.makeRequest(raw: "https://cdn.example.test/x.png", baseURL: gateway, token: token))
        #expect(request.headers.isEmpty)
        #expect(request.cacheKey == "https://cdn.example.test/x.png")
    }

    @Test("无令牌/空白令牌 → 无鉴权头")
    func omitsHeadersWithoutToken() throws {
        #expect(try #require(ImageAuthPolicy.makeRequest(raw: "/avatar/a.png", baseURL: gateway, token: nil)).headers.isEmpty)
        #expect(try #require(ImageAuthPolicy.makeRequest(raw: "/avatar/a.png", baseURL: gateway, token: "   ")).headers.isEmpty)
    }

    @Test("不可解析的地址 → nil")
    func returnsNilForUnparsable() {
        #expect(ImageAuthPolicy.makeRequest(raw: "//evil.test/x", baseURL: gateway, token: token) == nil)
    }

    @Test("失败分类：401/403 未授权、404 缺失、408/429/5xx 可重试、其余 4xx 确定性失败")
    func classifiesFailure() {
        #expect(ImageAuthPolicy.classify(httpStatus: 200) == nil)
        #expect(ImageAuthPolicy.classify(httpStatus: 304) == nil)
        #expect(ImageAuthPolicy.classify(httpStatus: 401) == .unauthorized)
        #expect(ImageAuthPolicy.classify(httpStatus: 403) == .unauthorized)
        #expect(ImageAuthPolicy.classify(httpStatus: 404) == .notFound)
        #expect(ImageAuthPolicy.classify(httpStatus: 408) == .retryable)
        #expect(ImageAuthPolicy.classify(httpStatus: 429) == .retryable)
        #expect(ImageAuthPolicy.classify(httpStatus: 503) == .retryable)
        #expect(ImageAuthPolicy.classify(httpStatus: 400) == .unrecoverable)
    }
}

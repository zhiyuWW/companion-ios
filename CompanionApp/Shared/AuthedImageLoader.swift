import Foundation
import SwiftUI
import UIKit
import CompanionKit

/// 一次 App 层图片加载的结果。
///
/// 失败不再向上抛错：UI 只需要知道「显示图片 / 显示本地兜底」，
/// 具体分类仅用于中文降级文案与诊断，不携带任何令牌。
enum AuthedImageResult {
    case image(UIImage)
    /// HTTP/传输失败（已按 `ImageLoadFailure` 分类，中文文案来自 `ImageLoadFallbackText`）。
    case failure(ImageLoadFailure, message: String)
    /// 非 http(s) 资源（data:/file: 等）或无法解析的地址：按上游 `CompanionAvatar.kt:56-85` 直接本地兜底。
    case localResource
}

/// App 层**唯一**图片加载器（B3 接线，M34）。
///
/// 职责：
/// - 用 `ImageAuthPolicy` 把「相对/绝对 URL + 同源判断 + 双鉴权头」组装成 `URLRequest`；
///   跨源绝不带令牌，缓存键 = 绝对 URL；
/// - `URLSession` 取图，进程内 `NSCache` 限量缓存（64 张 / 32MB），同一 URL 并发请求只发一次；
/// - 失败按 `ImageAuthPolicy.classify` 分类（401/403、404、408/429/5xx、其它）落到中文降级文案。
///
/// 令牌来源是既有 Keychain `TokenStore`（R7）：本类型只持有 `KeychainTokenStore` 引用，
/// 每次加载现读，不缓存令牌、不写日志、不落 UserDefaults。
///
/// 上游证据（`/tmp/companion_android`，只读）：
/// - `core/network/GatewayImageAuthInterceptor.kt:8-38`：仅已配对 origin 注入双鉴权头；
/// - `core/network/GatewayApiClient.kt:2197-2213`：相对资源路径按网关基地址解析；
/// - `ui/components/CompanionAvatar.kt:56-85`：非 http(s) 走本地兜底。
final class AuthedImageLoader: @unchecked Sendable {

    static let shared = AuthedImageLoader()

    /// 单张图片解码后的内存上限（NSCache 自动按 cost 回收）。
    static let memoryCountLimit = 64
    static let memoryCostLimit = 32 * 1024 * 1024

    private enum FetchOutcome: Sendable {
        case data(Data)
        case failure(ImageLoadFailure)
    }

    private let lock = NSLock()
    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let tokenStore = KeychainTokenStore()
    private var inFlightFetches: [String: Task<FetchOutcome, Never>] = [:]

    init() {
        cache.countLimit = Self.memoryCountLimit
        cache.totalCostLimit = Self.memoryCostLimit
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: configuration)
    }

    // MARK: - 加载

    /// 加载图片。同一绝对 URL 的并发调用共享一次网络请求；成功后进内存缓存。
    func load(url: URL) async -> AuthedImageResult {
        let baseURL = await MainActor.run { Self.configuredBaseURL() }
        let token = await tokenStore.read().accessToken
        guard let request = ImageAuthPolicy.makeRequest(raw: url.absoluteString, baseURL: baseURL, token: token) else {
            return .localResource
        }
        let cacheKey = request.cacheKey
        if let cached = cachedImage(forKey: cacheKey) {
            return .image(cached)
        }
        let task = fetchTask(forKey: cacheKey, request: request)
        let outcome = await task.value
        removeFetchTask(forKey: cacheKey)
        switch outcome {
        case .data(let data):
            guard let image = UIImage(data: data) else {
                return .failure(.unrecoverable, message: ImageLoadFallbackText.message(for: .unrecoverable))
            }
            storeCachedImage(image, forKey: cacheKey)
            return .image(image)
        case .failure(let failure):
            return .failure(failure, message: ImageLoadFallbackText.message(for: failure))
        }
    }

    /// 退出配对 / 重新配对时清空缓存（不同网关 origin 的图片不串用）。
    func clearCache() {
        cache.removeAllObjects()
        lock.lock()
        inFlightFetches.removeAll()
        lock.unlock()
    }

    // MARK: - 网络

    private func fetchTask(forKey key: String, request: GatewayImageRequest) -> Task<FetchOutcome, Never> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = inFlightFetches[key] { return existing }
        let task = Task { [session] in
            await Self.fetch(request, session: session)
        }
        inFlightFetches[key] = task
        return task
    }

    private func removeFetchTask(forKey key: String) {
        lock.lock()
        inFlightFetches.removeValue(forKey: key)
        lock.unlock()
    }

    private func cachedImage(forKey key: String) -> UIImage? {
        lock.lock()
        defer { lock.unlock() }
        return cache.object(forKey: key as NSString)
    }

    private func storeCachedImage(_ image: UIImage, forKey key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        lock.lock()
        cache.setObject(image, forKey: key as NSString, cost: max(cost, 1))
        lock.unlock()
    }

    private static func fetch(_ request: GatewayImageRequest, session: URLSession) async -> FetchOutcome {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.timeoutInterval = 15
        for (field, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        do {
            let (data, response) = try await session.data(for: urlRequest)
            if let http = response as? HTTPURLResponse, let failure = ImageAuthPolicy.classify(httpStatus: http.statusCode) {
                return .failure(failure)
            }
            return .data(data)
        } catch {
            return .failure(.retryable)
        }
    }

    // MARK: - 配置

    /// 网关基地址来自既有非敏感配置（UserDefaults，`GatewayConfig`）；读不到时用占位地址，
    /// 此时相对 URL 会被解析到占位 origin，图片显示本地兜底。
    @MainActor
    private static func configuredBaseURL() -> URL {
        let prefetched = GatewayConfig.prefetch()
        return GatewayConfig.normalizeBaseURL(prefetched.baseURLString) ?? GatewayConfig.placeholderBaseURL
    }
}

/// 头像位控件：加载中显示占位、成功显示图片、任何失败（含非 http(s)）显示调用方给的本地兜底。
///
/// 取代 App 层 `AsyncImage`：`AsyncImage` 无法注入同源 Bearer 头，跨源又必须不带令牌。
struct AuthedAvatarView<Fallback: View>: View {
    let url: URL
    @ViewBuilder let fallback: () -> Fallback

    @State private var result: AuthedImageResult?

    var body: some View {
        Group {
            switch result {
            case .some(.image(let image)):
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            case .some(.failure(_, let message)):
                fallback()
                    .accessibilityLabel(message)
            case .some(.localResource), .none:
                fallback()
            }
        }
        .task(id: url) {
            result = await AuthedImageLoader.shared.load(url: url)
        }
    }
}

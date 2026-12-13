import CompanionKit
import CoreLocation
import Foundation

/// A18 App 层适配（M29）：CLGeocoder = iOS 的系统反地理编码（对应上游 Tier 2 Android Geocoder），
/// 结果喂进 CompanionKit 的 `ReverseGeocodeChain`（分级降级/文案格式化在包内，R4）。
///
/// 上游：core/location/ThreeTierReverseGeocoder.kt:105-110 / :280-327（调用点 LocationRepositoryImpl.kt:780-810）。
/// 平台差异（如实声明）：
///   - Tier 1（网关注入查询）上游生产也禁用（ThreeTierReverseGeocoder.kt:72-74），iOS 同样不实现；
///   - Tier 3（Nominatim 直连）是上游自带的第三方 HTTP 服务，iOS 不新增外部依赖 → 不实现；
///   - 上游 3.5s 超时（:288）在这里用 Task 竞速实现；iOS CLGeocoder 本身无超时参数。
@MainActor
@Observable
final class SystemReverseGeocoder {
    /// 最近一次解析结果（含来源分级）。
    private(set) var result: ReverseGeocodeResult?
    /// 是否正在解析。
    private(set) var isResolving = false

    private var cache = ReverseGeocodeGridCache()

    /// 解析一个坐标：命中 ~100m 网格缓存则零系统调用（上游 :91-92/:145-149）。
    func resolve(latitude: Double, longitude: Double, savedPlaces: [SavedPlaceAnchor] = []) async {
        if let cached = cache.result(latitude: latitude, longitude: longitude) {
            result = cached
            return
        }
        isResolving = true
        defer { isResolving = false }
        let address = await Self.lookupAddress(latitude: latitude, longitude: longitude)
        let candidates: [(tier: ReverseGeocodeTier, address: ReverseGeoAddress)] =
            address.map { [(.systemGeocoder, $0)] } ?? []
        let resolved = ReverseGeocodeChain.resolve(
            candidates: candidates,
            latitude: latitude,
            longitude: longitude,
            savedPlaces: savedPlaces
        )
        cache.store(resolved, latitude: latitude, longitude: longitude)
        result = resolved
    }

    /// 系统反地理编码 + 3.5s 超时竞速（超时按“该级失败”继续降级，不报错）。
    @MainActor
    private static func lookupAddress(latitude: Double, longitude: Double) async -> ReverseGeoAddress? {
        await withTaskGroup(of: ReverseGeoAddress?.self) { group in
            group.addTask { await geocode(latitude: latitude, longitude: longitude) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(ReverseGeocodeChain.systemGeocoderTimeoutSeconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    @MainActor
    private static func geocode(latitude: Double, longitude: Double) async -> ReverseGeoAddress? {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        do {
            let placemarks = try await CLGeocoder().reverseGeocodeLocation(
                location,
                preferredLocale: Locale(identifier: "zh_CN")
            )
            return placemarks.first.map(address(from:))
        } catch {
            return nil
        }
    }

    /// CLPlacemark → 纯逻辑字段（上游 :305-317：locality/administrativeArea、subLocality、thoroughfare、featureName）。
    @MainActor
    static func address(from placemark: CLPlacemark) -> ReverseGeoAddress {
        let city = placemark.locality ?? placemark.subAdministrativeArea ?? placemark.administrativeArea ?? ""
        let district = placemark.subLocality ?? ""
        let street = placemark.thoroughfare ?? ""
        let poi = placemark.name ?? ""
        let description = [placemark.administrativeArea, city, district, street]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        return ReverseGeoAddress(
            city: city,
            district: district,
            street: street,
            poi: poi,
            fallbackDescription: description
        )
    }
}

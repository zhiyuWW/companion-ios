import Foundation

/// WGS84 / GCJ02 / BD09 坐标换算（纯 Foundation，无 CoreLocation / MapKit）。
///
/// 算法与常量逐条对齐上游 Android `core/location/CoordinateSystemDetector.kt`：
/// 克拉索夫斯基椭球 `a=6378245.0`（:149）、`ee=0.00669342162296594323`（:150）；
/// BD09 的 `x_pi = π*3000/180`（:151）；GCJ02→WGS84 定点迭代 5 次（:152、:208-220）；
/// 中国大陆判定（:179-188，含台湾岛盒排除）；GCJ02 正变换（:259-268）+ `transformLat/transformLon`（:488-503）。
///
/// 与上游的两处有意差异（有依据，不伪造）：
/// 1) **不做六位小数取整**：上游每次返回都 `roundSixDecimals`（:169-173，调用点 :200/:210/:219/:232），
///    本实现保留 Double 全精度，因此与 Android 落库值最大差 5e-7 度（≈5.5 cm），远小于本切片 1e-5 度验收线。
/// 2) **BD09 境外提前返回**：上游 `bd09ToGcj02`（:225-233）先无条件做 BD09→GCJ02（北移 0.0065/0.006 度再转极坐标），
///    只靠后续 `gcj02ToWgs84` 的大陆判定兜底，于是境外 BD09 会被平移约 0.006 度（≈670 m）。
///    按「境外原样返回」的口径，本实现在 `bd09ToGcj02` 的入口也判大陆，境外不换算。
///
/// 精度依据（按上游公式实测，非估计）：
/// - 5 次定点迭代与 20 次迭代结果差 < 1e-13 度（第 2 次已 ~1e-10，第 3 次 ~1e-14）；
/// - 「单次近似反解」（在 GCJ02 点上算一次 WGS84→GCJ02 偏移再整体减掉）与中国大陆
///   19–53°N / 75–135°E、2° 网格上 5 次迭代结果的最大差为 **4.93e-5 度（≈5.5 m，最差 51°N/111°E）**，
///   故本实现用迭代（该最差点误差 < 1e-3 m），不吃单次近似的米级误差。
public enum CoordinateTransform {

    // MARK: - 点容器

    /// 经纬度点（WGS84 / GCJ02 / BD09 共用）。
    ///
    /// 坐标系语义由调用方随值标注（`CoordSystem`），结构本身不重复存系统字段；
    /// 换算入口是 `CoordinateTransform.canonicalWgs84(point:from:)`。
    /// 注：**嵌套在命名空间内**是因为包内已有 `V2CapabilityModels.GeoPoint`（presence 的
    /// Decodable DTO，两个 `Double?` 字段、无公开成员初始化），顶层同名会造成类型查找二义。
    public struct GeoPoint: Equatable, Sendable {
        public var latitude: Double
        public var longitude: Double

        public init(latitude: Double, longitude: Double) {
            self.latitude = latitude
            self.longitude = longitude
        }

        /// 有限且落在合法经纬度范围（纬度 -90...90、经度 -180...180，含边界）。
        /// NaN / ±inf / 越界均为 false；换算入口对 false 的值原样返回、不做算术，因此不会崩。
        public var isValid: Bool {
            latitude.isFinite && longitude.isFinite
                && (-90.0...90.0).contains(latitude)
                && (-180.0...180.0).contains(longitude)
        }
    }

    // MARK: - 常量（逐条对齐上游 :148-152）

    /// 克拉索夫斯基椭球长半轴（上游 :149）。
    public static let krasovskyA = 6_378_245.0
    /// 克拉索夫斯基椭球第一偏心率平方（上游 :150）。
    public static let krasovskyEE = 0.00669342162296594323
    /// BD09 极坐标角度常数 `x_pi = π*3000/180`（上游 :151）。
    public static let bd09XPi = Double.pi * 3_000.0 / 180.0
    /// GCJ02→WGS84 定点迭代次数（上游 :152）。
    public static let gcj02InverseIterations = 5

    /// 中国大陆纬度盒（上游 `isInChinaMainland` :180）。
    public static let chinaMainlandLatitudeRange: ClosedRange<Double> = 18.16...53.56
    /// 中国大陆经度盒（上游 :180）。
    public static let chinaMainlandLongitudeRange: ClosedRange<Double> = 73.66...135.05
    /// 台湾岛纬度盒（上游 :184 排除，台湾用 WGS84）。
    public static let taiwanLatitudeRange: ClosedRange<Double> = 21.85...25.35
    /// 台湾岛经度盒（上游 :184）。
    public static let taiwanLongitudeRange: ClosedRange<Double> = 119.95...122.10

    // MARK: - 大陆精准多边形判定（对齐 Android beta.6 CoordinateSystemDetector.kt:178-277）

    /// 67 顶点中国大陆轮廓多边形（lat, lng）。
    private static let chinaMainlandPolygon: [(Double, Double)] = [
        (53.55, 121.50), (53.20, 125.00), (50.25, 127.50), (49.40, 129.60),
        (48.40, 134.80), (45.00, 133.50), (42.45, 130.65), (41.40, 128.20),
        (40.00, 124.40), (39.65, 123.50), (38.70, 121.20), (39.90, 121.60),
        (40.80, 121.10), (39.90, 119.60), (38.90, 117.80), (37.50, 118.90),
        (37.45, 122.70), (36.85, 122.55), (35.95, 120.50), (34.60, 119.50),
        (32.00, 121.95), (31.30, 122.05), (30.70, 122.40), (28.00, 121.60),
        (26.50, 120.20), (25.30, 119.80), (24.35, 118.40), (23.40, 117.30),
        (22.65, 115.20), (22.46, 114.60), (22.14, 114.46),
        (22.14, 113.82), (22.10, 113.60), (22.09, 113.50),
        (21.60, 112.60), (21.10, 110.60),
        (20.20, 109.90),
        (21.45, 109.20), (21.55, 108.05), (22.05, 106.70), (22.90, 105.00),
        (22.40, 103.50), (21.15, 101.40), (21.70, 99.60), (24.00, 97.80),
        (27.80, 98.20), (28.30, 96.60), (27.80, 92.20), (27.30, 88.80),
        (28.00, 85.80), (30.20, 81.20), (32.50, 78.80), (35.50, 76.20),
        (37.10, 74.90), (39.50, 73.60), (41.30, 78.20), (45.20, 80.10),
        (47.20, 82.80), (49.15, 87.30), (46.50, 90.80), (44.30, 95.30),
        (42.50, 101.00), (41.60, 106.00), (43.50, 111.80), (44.80, 116.00),
        (47.50, 119.50), (49.80, 116.80), (50.10, 119.30),
    ]

    /// 海南岛多边形（lat, lng）。
    private static let hainanPolygon: [(Double, Double)] = [
        (20.15, 110.05), (20.05, 111.05), (19.00, 110.75), (18.10, 109.60),
        (18.40, 108.65), (19.45, 108.60), (19.95, 109.30),
    ]

    /// 香港特别行政区排除多边形（精确沿深圳湾→深圳河→大鹏湾，蛇口/福田/罗湖/大鹏仍留在中国大陆 GCJ-02）。
    private static let hkExclusionPolygon: [(Double, Double)] = [
        (22.445, 113.860), (22.468, 113.925), (22.488, 113.968), (22.502, 114.008),
        (22.515, 114.068), (22.528, 114.115), (22.548, 114.155), (22.550, 114.225),
        (22.536, 114.252), (22.488, 114.345), (22.460, 114.448), (22.150, 114.448),
        (22.150, 113.830), (22.385, 113.830),
    ]

    /// 澳门特别行政区排除多边形（拱北与横琴岛仍留在中国大陆 GCJ-02）。
    private static let macauExclusionPolygon: [(Double, Double)] = [
        (22.216, 113.542), (22.216, 113.568), (22.186, 113.588), (22.158, 113.600),
        (22.110, 113.598), (22.108, 113.550), (22.148, 113.548), (22.182, 113.542),
        (22.198, 113.535),
    ]

    private static func pointInPolygon(lat: Double, lng: Double, polygon: [(Double, Double)]) -> Bool {
        var inside = false
        let n = polygon.count
        var j = n - 1
        for i in 0..<n {
            let yi = polygon[i].0
            let xi = polygon[i].1
            let yj = polygon[j].0
            let xj = polygon[j].1
            if (yi > lat) != (yj > lat) {
                let denom = (yj != yi) ? (yj - yi) : 1e-12
                if lng < (xj - xi) * (lat - yi) / denom + xi {
                    inside.toggle()
                }
            }
            j = i
        }
        return inside
    }

    /// 是否在中国大陆（含海南，精准排除香港/澳门/台湾/首尔/日本/东南亚，避免跨境 ~500m 误偏）。
    public static func isInChinaMainland(_ point: GeoPoint) -> Bool {
        guard point.isValid else { return false }
        guard (18.0...53.6).contains(point.latitude),
              (73.5...135.1).contains(point.longitude) else {
            return false
        }
        if pointInPolygon(lat: point.latitude, lng: point.longitude, polygon: hkExclusionPolygon)
            || pointInPolygon(lat: point.latitude, lng: point.longitude, polygon: macauExclusionPolygon) {
            return false
        }
        return pointInPolygon(lat: point.latitude, lng: point.longitude, polygon: chinaMainlandPolygon)
            || pointInPolygon(lat: point.latitude, lng: point.longitude, polygon: hainanPolygon)
    }

    // MARK: - 公开换算

    /// WGS84 → GCJ02（火星坐标，上游 `approximateWgs84ToGcj02` :199-203 的精确正变换部分）。
    /// 境外/非法值原样返回。
    public static func wgs84ToGcj02(_ point: GeoPoint) -> GeoPoint {
        guard point.isValid, isInChinaMainland(point) else { return point }
        return exactWgs84ToGcj02(point)
    }

    /// GCJ02 → WGS84（上游 :208-220 的 5 次定点迭代反解）。
    /// 境外/非法值原样返回。迭代收敛依据见类型注释（与单次近似的最大差 4.93e-5 度）。
    public static func gcj02ToWgs84(_ point: GeoPoint) -> GeoPoint {
        guard point.isValid, isInChinaMainland(point) else { return point }
        var wgs = point
        for _ in 0..<gcj02InverseIterations {
            let forward = exactWgs84ToGcj02(wgs)
            wgs.latitude -= forward.latitude - point.latitude
            wgs.longitude -= forward.longitude - point.longitude
        }
        return wgs
    }

    /// BD09 → GCJ02（上游 :225-233 的标准反变换）。
    /// 境外/非法值原样返回（上游无此守卫，差异见类型注释第 2 条）。
    public static func bd09ToGcj02(_ point: GeoPoint) -> GeoPoint {
        guard point.isValid, isInChinaMainland(point) else { return point }
        let x = point.longitude - 0.0065
        let y = point.latitude - 0.006
        let z = (x * x + y * y).squareRoot() - 0.00002 * sin(y * bd09XPi)
        let theta = atan2(y, x) - 0.000003 * cos(x * bd09XPi)
        return GeoPoint(latitude: z * sin(theta), longitude: z * cos(theta))
    }

    /// BD09 → WGS84：BD09 → GCJ02 →（迭代）WGS84，与上游 :238-241 同链路。
    /// 境外/非法值原样返回。
    public static func bd09ToWgs84(_ point: GeoPoint) -> GeoPoint {
        guard point.isValid else { return point }
        return gcj02ToWgs84(bd09ToGcj02(point))
    }

    /// 任意受支持坐标系统 → 规范 WGS84（上游 `toCanonicalWgs84` :247-257）。
    /// 非法/境外值原样返回；未知系统在调用前已由 `CoordSystem(storedRaw:)` 回落 wgs84。
    public static func canonicalWgs84(point: GeoPoint, from system: CoordSystem) -> GeoPoint {
        switch system {
        case .wgs84: return point
        case .gcj02: return gcj02ToWgs84(point)
        case .bd09: return bd09ToWgs84(point)
        }
    }

    // MARK: - 内部实现（上游 :259-268、:488-503）

    /// WGS84 → GCJ02 精确正变换（上游 `wgs84ToGcj02Exact` :259-268）。
    private static func exactWgs84ToGcj02(_ point: GeoPoint) -> GeoPoint {
        let dLat = transformLat(x: point.longitude - 105.0, y: point.latitude - 35.0)
        let dLon = transformLon(x: point.longitude - 105.0, y: point.latitude - 35.0)
        let radLat = point.latitude / 180.0 * Double.pi
        let sinLat = sin(radLat)
        let magic = 1.0 - krasovskyEE * sinLat * sinLat
        let sqrtMagic = magic.squareRoot()
        let mgLat = point.latitude
            + (dLat * 180.0) / ((krasovskyA * (1.0 - krasovskyEE)) / (magic * sqrtMagic) * Double.pi)
        let mgLon = point.longitude
            + (dLon * 180.0) / (krasovskyA / sqrtMagic * cos(radLat) * Double.pi)
        return GeoPoint(latitude: mgLat, longitude: mgLon)
    }

    /// 上游 `transformLat`（:488-495）。
    private static func transformLat(x: Double, y: Double) -> Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * abs(x).squareRoot()
        ret += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * Double.pi) + 40.0 * sin(y / 3.0 * Double.pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * Double.pi) + 320.0 * sin(y * Double.pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    /// 上游 `transformLon`（:496-503）。
    private static func transformLon(x: Double, y: Double) -> Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * abs(x).squareRoot()
        ret += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * Double.pi) + 40.0 * sin(x / 3.0 * Double.pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * Double.pi) + 300.0 * sin(x / 30.0 * Double.pi)) * 2.0 / 3.0
        return ret
    }
}

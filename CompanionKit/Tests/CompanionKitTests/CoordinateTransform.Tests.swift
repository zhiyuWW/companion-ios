import Testing
import Foundation
@testable import CompanionKit

/// M46 坐标换算：只测本切片（WGS84 / GCJ02 / BD09 换算与境外、非法值兜底）。
/// 期望值由上游 `CoordinateSystemDetector.kt` 同款公式独立算得（见各条注释），不是从实现反抄的。
@Suite("M46 坐标换算（CoordinateTransform）")
struct CoordinateTransformTests {

    /// 北京天安门：WGS84 → GCJ02 期望值取自上游公式（a=6378245.0, ee=0.00669342162296594323）。
    private let tiananmenWgs84 = CoordinateTransform.GeoPoint(latitude: 39.908692, longitude: 116.397477)

    @Test("天安门 WGS84 → GCJ02 与上游期望值误差 < 1e-5 度")
    func tiananmenWgs84ToGcj02() {
        let gcj = CoordinateTransform.wgs84ToGcj02(tiananmenWgs84)
        // 上游公式（独立计算）：(39.91009549393981, 116.40372056710368)
        #expect(abs(gcj.latitude - 39.91009549393981) < 1e-5)
        #expect(abs(gcj.longitude - 116.40372056710368) < 1e-5)
        // 偏移量级必须是数百米（> 1e-3 度），证明确实做了换算而不是直通。
        #expect(abs(gcj.latitude - tiananmenWgs84.latitude) > 1e-3)
        #expect(abs(gcj.longitude - tiananmenWgs84.longitude) > 1e-3)
    }

    @Test("东京（境外）四个入口全部原样返回")
    func tokyoOutsideChinaUnchanged() {
        let tokyo = CoordinateTransform.GeoPoint(latitude: 35.681236, longitude: 139.767125)
        #expect(CoordinateTransform.wgs84ToGcj02(tokyo) == tokyo)
        #expect(CoordinateTransform.gcj02ToWgs84(tokyo) == tokyo)
        #expect(CoordinateTransform.bd09ToGcj02(tokyo) == tokyo)
        #expect(CoordinateTransform.bd09ToWgs84(tokyo) == tokyo)
        #expect(CoordinateTransform.canonicalWgs84(point: tokyo, from: .wgs84) == tokyo)
        #expect(CoordinateTransform.canonicalWgs84(point: tokyo, from: .gcj02) == tokyo)
        #expect(CoordinateTransform.canonicalWgs84(point: tokyo, from: .bd09) == tokyo)
        #expect(!CoordinateTransform.isInChinaMainland(tokyo))
    }

    @Test("BD09 → WGS84 与 BD09→GCJ02→WGS84 链式对齐，且与上游期望值一致")
    func bd09ChainAlignment() {
        let bd = CoordinateTransform.GeoPoint(latitude: 39.915, longitude: 116.404)
        let chained = CoordinateTransform.gcj02ToWgs84(CoordinateTransform.bd09ToGcj02(bd))
        let direct = CoordinateTransform.bd09ToWgs84(bd)
        #expect(abs(direct.latitude - chained.latitude) < 1e-12)
        #expect(abs(direct.longitude - chained.longitude) < 1e-12)
        // canonicalWgs84(from: .bd09) 与 bd09ToWgs84 同链路。
        let canonical = CoordinateTransform.canonicalWgs84(point: bd, from: .bd09)
        #expect(abs(canonical.latitude - direct.latitude) < 1e-12)
        #expect(abs(canonical.longitude - direct.longitude) < 1e-12)
        // 上游公式独立计算：BD09(39.915,116.404) → WGS84(39.907255432980534,116.39138609591811)
        #expect(abs(direct.latitude - 39.907255432980534) < 1e-5)
        #expect(abs(direct.longitude - 116.39138609591811) < 1e-5)
    }

    @Test("WGS84 → GCJ02 → WGS84 往返残差 < 1e-6 度（北京/上海/深圳）")
    func wgs84Gcj02RoundTrip() {
        let points = [
            CoordinateTransform.GeoPoint(latitude: 39.908692, longitude: 116.397477),
            CoordinateTransform.GeoPoint(latitude: 31.230416, longitude: 121.473701),
            CoordinateTransform.GeoPoint(latitude: 22.543096, longitude: 114.057865),
        ]
        for point in points {
            let back = CoordinateTransform.gcj02ToWgs84(CoordinateTransform.wgs84ToGcj02(point))
            #expect(abs(back.latitude - point.latitude) < 1e-6)
            #expect(abs(back.longitude - point.longitude) < 1e-6)
        }
    }

    @Test("NaN / ±90 / ±180 / 越界值不崩，且按「原样返回」处置")
    func invalidAndBoundaryValuesDoNotCrash() {
        let nan = CoordinateTransform.GeoPoint(latitude: .nan, longitude: 116.397477)
        #expect(CoordinateTransform.gcj02ToWgs84(nan).latitude.isNaN)
        #expect(CoordinateTransform.bd09ToWgs84(nan).latitude.isNaN)
        #expect(!nan.isValid)
        #expect(!CoordinateTransform.isInChinaMainland(nan))

        let infinity = CoordinateTransform.GeoPoint(latitude: .infinity, longitude: .nan)
        #expect(CoordinateTransform.wgs84ToGcj02(infinity).latitude.isInfinite)

        let northPole = CoordinateTransform.GeoPoint(latitude: 90, longitude: 180)
        let southPole = CoordinateTransform.GeoPoint(latitude: -90, longitude: -180)
        for boundary in [northPole, southPole] {
            #expect(boundary.isValid)
            #expect(CoordinateTransform.gcj02ToWgs84(boundary) == boundary)
            #expect(CoordinateTransform.bd09ToWgs84(boundary) == boundary)
            #expect(CoordinateTransform.wgs84ToGcj02(boundary) == boundary)
        }

        // 越界（纬度 91 / 经度 181）：isValid=false，原样返回、不参与三角函数。
        let outOfRange = CoordinateTransform.GeoPoint(latitude: 91, longitude: 181)
        #expect(!outOfRange.isValid)
        #expect(CoordinateTransform.canonicalWgs84(point: outOfRange, from: .gcj02) == outOfRange)
    }
}

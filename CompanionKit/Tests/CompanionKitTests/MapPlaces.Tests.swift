import Foundation
import Testing
@testable import CompanionKit

// M29 地图与位置：A10 常用地点面板 + A18 三级反地理编码。
// 全部打生产函数；上游出处见 SavedPlacesPanel.swift / ReverseGeocodeChain.swift 头注释。

@Suite("Map 常用地点面板（A10）")
struct SavedPlacesPanelTests {
    @Test func distanceCompactBoundaries() {
        #expect(SavedPlacesPanel.formatDistanceCompact(meters: 0) == "0 m")
        #expect(SavedPlacesPanel.formatDistanceCompact(meters: 999.9) == "999 m")
        #expect(SavedPlacesPanel.formatDistanceCompact(meters: 1_000) == "1.00 km")
        #expect(SavedPlacesPanel.formatDistanceCompact(meters: 1_234) == "1.23 km")
        #expect(SavedPlacesPanel.formatDistanceCompact(meters: 10_000) == "10.0 km")
        #expect(SavedPlacesPanel.formatDistanceCompact(meters: 12_345) == "12.3 km")
    }

    @Test func kindLabelsMatchUpstreamSegments() {
        #expect(SavedPlaceKind.allCases.map(\.label) == ["家", "公司学校", "机场车站", "常去"])
        #expect(SavedPlaceKind.from("airport") == .airport)
        #expect(SavedPlaceKind.from("unknown-kind") == .custom)
        #expect(SavedPlaceKind.from("") == .custom)
    }

    @Test func listOrderIsIDAscendingAndNoFiltering() {
        let items = [
            SavedPlaceItem(id: 3, name: "C", latitude: 0, longitude: 0),
            SavedPlaceItem(id: 1, name: "A", latitude: 0, longitude: 0),
            SavedPlaceItem(id: 2, name: "B", latitude: 0, longitude: 100),
        ]
        #expect(SavedPlacesPanel.sortedForDisplay(items).map(\.id) == [1, 2, 3])
        #expect(SavedPlacesPanel.sortedForDisplay([]).isEmpty)
    }

    @Test func rowsWithoutCurrentLocationUseCoordinateLine() {
        let item = SavedPlaceItem(id: 1, name: "家", kind: .home, latitude: 31.23, longitude: 121.47, radiusMeters: 150, parentName: "   ")
        let row = SavedPlacesPanel.row(for: item, current: nil)
        #expect(row.distanceText == nil)
        #expect(row.isInside == false)
        #expect(row.coordinateText == "31.230000, 121.470000 · 范围 150m")
        #expect(row.radiusText == "半径 150m")
        #expect(row.parentSuffix == nil)
    }

    @Test func rowsWithCurrentLocationComputeInsideAndDistance() {
        let inside = SavedPlaceItem(id: 1, name: "家", latitude: 0, longitude: 0.001, radiusMeters: 150)
        let insideRow = SavedPlacesPanel.row(for: inside, current: .init(latitude: 0, longitude: 0))
        #expect(insideRow.isInside)
        #expect(insideRow.distanceText == "范围内 · 111 m")
        #expect(insideRow.coordinateText == nil)

        let outside = SavedPlaceItem(id: 2, name: "公司", latitude: 0, longitude: 0.01, radiusMeters: 150, parentName: "科技园")
        let outsideRow = SavedPlacesPanel.row(for: outside, current: .init(latitude: 0, longitude: 0))
        #expect(outsideRow.isInside == false)
        #expect(outsideRow.distanceText == "距离 1.11 km")
        #expect(outsideRow.parentSuffix == "· 科技园")
    }

    @Test func panelStatesCoverLoadingUnavailableEmptyLoaded() {
        #expect(SavedPlacesPanel.state(items: [], current: nil, isLoading: true) == .loading)
        #expect(SavedPlacesPanel.state(items: [], current: nil, dataSourceAvailable: false)
            == .unavailable(reason: SavedPlacesPanel.noDataSourceReason))
        #expect(SavedPlacesPanel.state(items: [], current: nil) == .empty)
        let loaded = SavedPlacesPanel.state(items: [SavedPlaceItem(id: 7, name: "家", latitude: 0, longitude: 0)], current: nil)
        guard case .loaded(let rows) = loaded else { Issue.record("期望 loaded"); return }
        #expect(rows.count == 1 && rows[0].item.id == 7)
    }

    @Test func headerCopyMatchesUpstreamVerbatim() {
        #expect(SavedPlacesPanel.title == "常用地点管理")
        #expect(SavedPlacesPanel.subtitle == "仅保存在本机，到达后自动省电并显示温馨地点称呼")
        #expect(SavedPlaceForm.nameLabel == "地点名称（如：家里 / 工作室 / 咖啡馆）")
        #expect(SavedPlaceForm.parentNameLabel == "所属片区 / 建筑（可选，如：大学城 / 科技园）")
        #expect(SavedPlaceForm.aliasesLabel == "别名（逗号分隔，最多 8 个，可选）")
        #expect(SavedPlaceForm.cancelEditTitle == "取消编辑")
        #expect(SavedPlaceForm.radiusCaption(150) == "识别范围：150 米")
    }

    @Test func formValidationCopyAndRules() {
        var form = SavedPlaceForm()
        #expect(form.submit() == nil)
        #expect(form.validationError == "请填写地点名称")
        form.name = "家"
        form.latitudeText = "91"
        form.longitudeText = "0"
        #expect(form.submit() == nil)
        #expect(form.validationError == "请输入有效的经纬度坐标（开启定位后会自动填入当前位置）")
        form.latitudeText = "31.230123"
        form.longitudeText = "121.470456"
        let item = form.submit()
        #expect(item?.id == 0)
        #expect(item?.name == "家")
        #expect(item?.kind == .home)
        #expect(item?.radiusMeters == 150)
    }

    @Test func formEditingRoundTripClampsRadiusAndKeepsID() {
        var form = SavedPlaceForm()
        form.beginEditing(SavedPlaceItem(
            id: 9, name: "公司", kind: .work, latitude: 1.5, longitude: 2.5,
            radiusMeters: 9_999, aliases: ["办", "Office"], parentName: "园区"
        ))
        #expect(form.editingID == 9)
        #expect(form.radiusMeters == 500)
        #expect(form.aliasesText == "办, Office")
        #expect(form.sectionTitle == "编辑常用地点")
        #expect(form.saveButtonTitle == "保存地点修改")
        form.radiusMeters = 10
        let item = form.submit()
        #expect(item?.id == 9)
        #expect(item?.radiusMeters == 10)
        form.reset(current: .init(latitude: 31.2, longitude: 121.4))
        #expect(form.editingID == nil)
        #expect(form.latitudeText == "31.200000")
        #expect(form.kind == .home)
        #expect(form.saveButtonTitle == "保存常用地点")
    }

    @Test func aliasesSplitTrimDedupByEmptinessAndCapAtEight() {
        #expect(SavedPlaceForm.parseAliases(" A , B，C ,, D ") == ["A", "B", "C", "D"])
        let many = (1...10).map { "别名\($0)" }.joined(separator: ",")
        let parsed = SavedPlaceForm.parseAliases(many)
        #expect(parsed.count == 8)
        #expect(parsed.first == "别名1" && parsed.last == "别名8")
        #expect(SavedPlaceForm.parseAliases("  ") == [])
    }

    @Test func radiusDiscreteStepsMatchSlider() {
        #expect(SavedPlaceForm.radiusSteps.count == 10)
        #expect(SavedPlaceForm.radiusSteps.first == 50)
        #expect(SavedPlaceForm.radiusSteps.last == 500)
        #expect(SavedPlaceForm.radiusSteps[1] - SavedPlaceForm.radiusSteps[0] == 50)
        #expect(SavedPlaceForm.clampedRadius(30) == 50)
        #expect(SavedPlaceForm.clampedRadius(5_000) == 500)
        #expect(SavedPlaceForm.clampedRadius(150) == 150)
    }
}

@Suite("Map 三级反地理编码（A18）")
struct ReverseGeocodeChainTests {
    @Test func composeJoinsWithMiddleDotAndDedupesLevels() {
        let full = ReverseGeoAddress(city: "上海市", district: "浦东新区", street: "张江路")
        #expect(ReverseGeocodeChain.composeLabel(full) == "上海市 · 浦东新区张江路")
        let same = ReverseGeoAddress(city: "北京", district: "北京", street: "北京")
        #expect(ReverseGeocodeChain.composeLabel(same) == "北京")
        let single = ReverseGeoAddress(poi: "咖啡馆")
        #expect(ReverseGeocodeChain.composeLabel(single) == "咖啡馆")
        // 上游最多 3 段（ThreeTierReverseGeocoder.kt:262 parts.size < 3），poi 因已达 3 段被丢弃。
        let capped = ReverseGeoAddress(city: "A", district: "B", street: "C", poi: "D")
        #expect(ReverseGeocodeChain.composeLabel(capped) == "A · BC")
    }

    @Test func composeFallsBackToDescriptionTrimmedToThreeSegments() {
        let long = ReverseGeoAddress(fallbackDescription: " 某某路1号, 某小区, 某栋, 某室 ")
        #expect(ReverseGeocodeChain.composeLabel(long) == "某某路1号 · 某小区 · 某栋")
        let short = ReverseGeoAddress(fallbackDescription: "某某路1号, 某小区")
        #expect(ReverseGeocodeChain.composeLabel(short) == "某某路1号, 某小区")
        #expect(ReverseGeocodeChain.composeLabel(ReverseGeoAddress()) == "")
        #expect(ReverseGeocodeChain.composeLabel(ReverseGeoAddress(fallbackDescription: "等待地理解析")) == "")
    }

    @Test func resolveSkipsPlaceholderTiersInOrder() {
        let candidates: [(tier: ReverseGeocodeTier, address: ReverseGeoAddress)] = [
            (.gateway, ReverseGeoAddress()),                                  // 空 → 占位
            (.systemGeocoder, ReverseGeoAddress(city: "杭州市", district: "西湖区", street: "文三路")),
            (.nominatim, ReverseGeoAddress(city: "不该用到")),
        ]
        let result = ReverseGeocodeChain.resolve(candidates: candidates, latitude: 30.28, longitude: 120.15)
        #expect(result.tier == .systemGeocoder)
        #expect(result.displayLabel == "杭州市 · 西湖区文三路")
        #expect(result.city == "杭州市")
    }

    @Test func resolveReturnsFirstValidTierEvenIfLater() {
        let candidates: [(tier: ReverseGeocodeTier, address: ReverseGeoAddress)] = [
            (.nominatim, ReverseGeoAddress(city: "第三级")),
            (.gateway, ReverseGeoAddress(city: "第一级")),
        ]
        let result = ReverseGeocodeChain.resolve(candidates: candidates, latitude: 0, longitude: 0)
        #expect(result.tier == .gateway)
        #expect(result.displayLabel == "第一级")
    }

    @Test func resolveFallsBackToNearbySavedPlaceThenCoordinateLabel() {
        let saved = [SavedPlaceAnchor(name: "家", latitude: 31.23, longitude: 121.47, radiusMeters: 150)]
        let near = ReverseGeocodeChain.resolve(candidates: [], latitude: 31.23, longitude: 121.4701, savedPlaces: saved)
        #expect(near.tier == .fallback)
        #expect(near.displayLabel == "在家附近")
        #expect(near.poi == "家")

        let far = ReverseGeocodeChain.resolve(candidates: [], latitude: 39.9, longitude: 116.4, savedPlaces: saved)
        #expect(far.displayLabel == "已共享当前位置 · 39.90°N, 116.40°E")
    }

    @Test func humanCoordinateLabelUsesCardinalDirections() {
        #expect(ReverseGeocodeChain.formatHumanCoordinateLabel(latitude: 31.2345, longitude: 121.4737)
            == "已共享当前位置 · 31.23°N, 121.47°E")
        #expect(ReverseGeocodeChain.formatHumanCoordinateLabel(latitude: -31.2345, longitude: -121.4737)
            == "已共享当前位置 · 31.23°S, 121.47°W")
    }

    @Test func placeholderDetectionMatchesUpstreamList() {
        #expect(ReverseGeocodeChain.isUnresolvedPlaceholder(nil))
        #expect(ReverseGeocodeChain.isUnresolvedPlaceholder("   "))
        #expect(ReverseGeocodeChain.isUnresolvedPlaceholder("等待地理解析中…"))
        #expect(ReverseGeocodeChain.isUnresolvedPlaceholder("尚未共享位置"))
        #expect(ReverseGeocodeChain.isUnresolvedPlaceholder("未开启位置共享"))
        #expect(ReverseGeocodeChain.isUnresolvedPlaceholder("已共享当前位置"))
        #expect(ReverseGeocodeChain.isUnresolvedPlaceholder("已共享当前位置 · 31.23°N, 121.47°E"))
        #expect(!ReverseGeocodeChain.isUnresolvedPlaceholder("上海市 · 浦东新区张江路"))
    }

    @Test func sanitizeNeverEmitsDeveloperJargon() {
        let saved = [SavedPlaceAnchor(name: "公司", latitude: 0, longitude: 0, radiusMeters: 150)]
        #expect(ReverseGeocodeChain.sanitizeDisplayLabel(rawLabel: "上海", latitude: 0, longitude: 0) == "上海")
        #expect(ReverseGeocodeChain.sanitizeDisplayLabel(
            rawLabel: "等待地理解析", latitude: 0, longitude: 0, savedPlaces: saved
        ) == "在公司附近")
        #expect(ReverseGeocodeChain.sanitizeDisplayLabel(
            rawLabel: nil, latitude: 31.23, longitude: 121.47
        ) == "已共享当前位置 · 31.23°N, 121.47°E")
        #expect(ReverseGeocodeChain.sanitizeDisplayLabel(rawLabel: nil, latitude: 0, longitude: 0)
            == "正在获取当前位置…")
    }

    @Test func nearestSavedPlaceUsesRadiusTimesOnePointEightThreshold() {
        let place = SavedPlaceAnchor(name: "家", latitude: 0, longitude: 0, radiusMeters: 150)
        // 0.002° 纬度 ≈ 222m < 270m 阈值
        #expect(ReverseGeocodeChain.nearestSavedPlace(latitude: 0.002, longitude: 0, savedPlaces: [place])?.name == "家")
        // 0.003° 纬度 ≈ 333m > 270m
        #expect(ReverseGeocodeChain.nearestSavedPlace(latitude: 0.003, longitude: 0, savedPlaces: [place]) == nil)
        let small = SavedPlaceAnchor(name: "小", latitude: 0, longitude: 0, radiusMeters: 20)
        // 半径 20 下限按 100 计算 → 阈值 180m；0.0015° ≈ 167m 内
        #expect(ReverseGeocodeChain.nearestSavedPlace(latitude: 0.0015, longitude: 0, savedPlaces: [small])?.name == "小")
    }

    @Test func gridCellKeyIsHundredMeterBucketAndCacheRoundTrips() {
        #expect(ReverseGeocodeChain.gridCellKey(latitude: 31.2304, longitude: 121.4737) == "31230:121474")
        #expect(ReverseGeocodeChain.gridCellKey(latitude: 31.23049, longitude: 121.47372)
            == ReverseGeocodeChain.gridCellKey(latitude: 31.23041, longitude: 121.47369))
        var cache = ReverseGeocodeGridCache()
        let result = ReverseGeocodeResult(displayLabel: "上海", tier: .systemGeocoder)
        cache.store(result, latitude: 31.2304, longitude: 121.4737)
        #expect(cache.result(latitude: 31.23041, longitude: 121.47369) == result)
        #expect(cache.result(latitude: 40, longitude: 116) == nil)
        cache.clear()
        #expect(cache.result(latitude: 31.2304, longitude: 121.4737) == nil)
    }

    @Test func addressPicksTopLevelThenNestedAndSkipsNull() {
        let top = ReverseGeocodeChain.address(
            from: ["city": "", "town": "苏州", "district": "null", "road": "人民路"],
            nestedAddress: ["city": "不该用", "suburb": "姑苏区", "amenity": "咖啡馆"]
        )
        // 上游 pick 按「同一 key 先顶层再嵌套 address」取值，故 city 顶层空、嵌套有值时取嵌套（:212-220）。
        #expect(top.city == "不该用")
        #expect(top.district == "姑苏区")
        #expect(top.street == "人民路")
        #expect(top.poi == "咖啡馆")
        #expect(top.fallbackDescription == "")
    }

    @Test func systemGeocoderTimeoutMatchesUpstream() {
        #expect(ReverseGeocodeChain.systemGeocoderTimeoutSeconds == 3.5)
        #expect(ReverseGeocodeChain.unresolvedFallbackSubtitle == "离线或暂未解析地名，联网后自动补全")
        #expect(ReverseGeocodeChain.nearbyLabel("家") == "在家附近")
        #expect(ReverseGeocodeChain.acquiringLabel == "正在获取当前位置…")
    }
}

// 批次③ P1：常用地点面板从只读改为可增删改后，表单校验抽成 Kit 纯函数并覆盖边界。
@Suite("Map 常用地点表单校验与写路径（A10 可写）")
struct SavedPlaceValidationTests {
    private func failure(_ name: String, _ latitudeText: String, _ longitudeText: String) -> SavedPlaceValidationError? {
        if case .failure(let error) = SavedPlaceValidation.draft(
            name: name,
            latitudeText: latitudeText,
            longitudeText: longitudeText
        ) {
            return error
        }
        return nil
    }

    private func draft(_ name: String, _ latitudeText: String, _ longitudeText: String) -> SavedPlaceDraft? {
        if case .success(let draft) = SavedPlaceValidation.draft(
            name: name,
            latitudeText: latitudeText,
            longitudeText: longitudeText
        ) {
            return draft
        }
        return nil
    }

    @Test func rejectsEmptyAndWhitespaceName() {
        #expect(failure("", "0", "0") == .nameRequired)
        #expect(failure("   ", "31.2", "121.4") == .nameRequired)
        #expect(failure(" \n\t ", "0", "0") == .nameRequired)
        #expect(SavedPlaceValidationError.nameRequired.message == SavedPlaceForm.nameRequiredError)
    }

    @Test func rejectsOutOfRangeLatitude() {
        #expect(failure("家", "90.000001", "0") == .coordinateInvalid)
        #expect(failure("家", "-90.000001", "0") == .coordinateInvalid)
        #expect(failure("家", "100", "0") == .coordinateInvalid)
        #expect(SavedPlaceValidationError.coordinateInvalid.message == SavedPlaceForm.coordinateInvalidError)
    }

    @Test func rejectsOutOfRangeLongitudeAndNonNumeric() {
        #expect(failure("家", "0", "180.000001") == .coordinateInvalid)
        #expect(failure("家", "0", "-180.000001") == .coordinateInvalid)
        #expect(failure("家", "0", "200") == .coordinateInvalid)
        #expect(failure("家", "abc", "0") == .coordinateInvalid)
        #expect(failure("家", "31.2", "") == .coordinateInvalid)
        #expect(failure("家", "nan", "0") == .coordinateInvalid)
    }

    @Test func acceptsBoundaryCoordinatesAndTrimsName() throws {
        let northeast = try #require(draft("  家  ", "90", "180"))
        #expect(northeast.name == "家")
        #expect(northeast.latitude == 90)
        #expect(northeast.longitude == 180)

        let southwest = try #require(draft("公司", "-90", "-180"))
        #expect(southwest.latitude == -90)
        #expect(southwest.longitude == -180)

        let zero = try #require(draft("中心", "0", "0"))
        #expect(zero.latitude == 0 && zero.longitude == 0)
    }

    @Test func itemAndStoreModelConversionPreservesIdentityAndTimestamps() {
        let item = SavedPlaceItem(
            id: 7, name: "公司", kind: .work, latitude: 31.2, longitude: 121.4,
            radiusMeters: 300, aliases: ["办公室"], parentName: "园区"
        )
        let created = Date(millisecondsSince1970: 1_735_000_000_000)
        let updated = Date(millisecondsSince1970: 1_735_000_600_000)
        let place = SavedPlace(item: item, createdAt: created, updatedAt: updated)
        #expect(place.id == 7)
        #expect(place.kind == "work")
        #expect(place.createdAt.millisecondsSince1970 == 1_735_000_000_000)
        #expect(place.updatedAt.millisecondsSince1970 == 1_735_000_600_000)
        #expect(place.aliases == ["办公室"])
        #expect(place.item == item)
    }

    @Test func editThroughFormUpsertsWithoutDuplicateRow() async throws {
        let database = try SQLiteDatabase(path: nil)
        try StoreMigrator.migrate(database)
        let repository = SQLiteSavedPlaceRepository(database: database)

        var createForm = SavedPlaceForm()
        createForm.name = "家"
        createForm.latitudeText = "31.230000"
        createForm.longitudeText = "121.470000"
        let createdDraft = createForm.submit()
        let createdItem = try #require(createdDraft)
        #expect(createdItem.id == 0)

        let createdAt = Date(millisecondsSince1970: 1_735_000_000_000)
        let created = try await repository.upsert(
            SavedPlace(item: createdItem, createdAt: createdAt, updatedAt: createdAt)
        )
        #expect(created.id > 0)

        var editForm = SavedPlaceForm()
        editForm.beginEditing(created.item)
        editForm.name = "新家"
        editForm.radiusMeters = 300
        let editedDraft = editForm.submit()
        let editedItem = try #require(editedDraft)
        #expect(editedItem.id == created.id)

        let updatedAt = Date(millisecondsSince1970: 1_735_000_600_000)
        _ = try await repository.upsert(
            SavedPlace(item: editedItem, createdAt: created.createdAt, updatedAt: updatedAt)
        )

        let rows = try await repository.all()
        #expect(rows.count == 1)
        #expect(rows[0].id == created.id)
        #expect(rows[0].name == "新家")
        #expect(rows[0].radiusMeters == 300)
        #expect(rows[0].createdAt.millisecondsSince1970 == 1_735_000_000_000)
        #expect(rows[0].updatedAt.millisecondsSince1970 == 1_735_000_600_000)
        #expect(rows[0].item.kind == .home)

        try await repository.delete(id: created.id)
        #expect(try await repository.all().isEmpty)
    }
}

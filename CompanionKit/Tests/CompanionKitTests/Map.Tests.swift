import Foundation
import Testing
@testable import CompanionKit

// M12a 地图协议/桥/ cookie 预置（纯逻辑，不连网）。契约取证见 docs/04-protocol.md §4.2。

private let fakeBase = URL(string: "https://gateway.example.test")!

@Suite("Map 页面 URL")
struct MapPageURLTests {
    @Test func buildsAndroidContractURL() throws {
        let url = try MapPageURL.build(baseURL: fakeBase, token: "fake-token", theme: .dark)
        #expect(url.absoluteString == "https://gateway.example.test/map/?token=fake-token&embed=android&theme=dark")
    }

    @Test func lightThemeAndPathPrefixAndTrailingSlash() throws {
        let base = URL(string: "http://gateway.example.test:6322/prefix/")!
        let url = try MapPageURL.build(baseURL: base, token: "fake-token", theme: .light)
        #expect(url.absoluteString.hasPrefix("http://gateway.example.test:6322/prefix/map/?token="))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.map(\.name) == ["token", "embed", "theme"])
        #expect(components.queryItems?.map(\.value) == ["fake-token", "android", "light"])
    }

    @Test func tokenIsPercentEncodedAndRoundTrips() throws {
        let token = "fake token+/=&"
        let url = try MapPageURL.build(baseURL: fakeBase, token: token, theme: .dark)
        #expect(!url.absoluteString.contains("fake token"))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first(where: { $0.name == "token" })?.value == token)
    }

    @Test func rejectsInvalidBase() {
        #expect(throws: MapPageURLError.invalidBaseURL) {
            try MapPageURL.build(baseURL: URL(string: "ftp://gateway.example.test")!, token: "fake-token", theme: .dark)
        }
        #expect(throws: MapPageURLError.invalidBaseURL) {
            try MapPageURL.build(baseURL: URL(string: "not-a-url")!, token: "fake-token", theme: .dark)
        }
    }

    @Test func rejectsBlankToken() {
        #expect(throws: MapPageURLError.missingToken) {
            try MapPageURL.build(baseURL: fakeBase, token: "   ", theme: .dark)
        }
    }

    @Test func originMatchesSchemeHostPort() {
        #expect(MapPageURL.origin(of: URL(string: "https://gateway.example.test:6322/map/")!) == "https://gateway.example.test:6322")
        #expect(MapPageURL.origin(of: URL(string: "https://GATEWAY.example.test/map/")!) == "https://gateway.example.test")
    }
}

@Suite("Map 桥方法名与入站解析")
struct MapBridgeTests {
    private static let argsByMethod: [MapBridgeMethod: String] = [
        .onMapReady: "[]",
        .onViewChanged: "[\"scene\"]",
        .onCoBuildEvent: "[\"{\\\"kind\\\":\\\"pin\\\"}\"]",
        .onRoomUpdated: "[\"{\\\"kind\\\":\\\"pin\\\"}\"]",
        .triggerHaptic: "[\"heavy\"]",
        .saveOrSharePostcard: "[\"data:image/png;base64,AA\",\"标题\"]",
        .savePostcardPng: "[\"data:image/png;base64,AA\",\"a.png\"]",
        .openNativePrivacy: "[]",
        .openNativeRadar: "[]",
        .openNativeSubView: "[\"radar\"]",
        .requestLocationSync: "[]",
        .openQuickChat: "[\"{\\\"kind\\\":\\\"place\\\"}\"]",
        .openExternalNavigation: "[31.2, 121.5, \"家\"]",
        .onAuthExpired: "[]",
        .navigateToCottage: "[]",
        .closeMapView: "[]",
    ]

    @Test func sixteenMethodNamesAreUniqueAndParse() throws {
        #expect(MapBridgeMethod.allCases.count == 16)
        #expect(Set(MapBridgeMethod.allCases.map(\.rawValue)).count == 16)
        for method in MapBridgeMethod.allCases {
            let args = try #require(Self.argsByMethod[method])
            let json = "{\"method\":\"" + method.rawValue + "\",\"args\":" + args + "}"
            guard case .bridge = MapInboundParser.parse(json: json) else {
                Issue.record("方法 \(method.rawValue) 未能解析为桥调用")
                continue
            }
        }
    }

    @Test func bridgeArgumentsDecodeVerbatim() {
        #expect(MapInboundParser.parse(json: "{\"method\":\"triggerHaptic\",\"args\":[\"heavy\"]}") == .bridge(.triggerHaptic(style: "heavy")))
        #expect(MapInboundParser.parse(json: "{\"method\":\"onViewChanged\",\"args\":[\"indoor\"]}") == .bridge(.onViewChanged(view: "indoor")))
        #expect(MapInboundParser.parse(json: "{\"method\":\"openNativePrivacy\",\"args\":[]}") == .bridge(.openNativePrivacy))
        #expect(MapInboundParser.parse(json: "{\"method\":\"openExternalNavigation\",\"args\":[31.2,121.5,\"家\"]}") == .bridge(.openExternalNavigation(lat: 31.2, lng: 121.5, label: "家")))
        #expect(MapInboundParser.parse(json: "{\"method\":\"onMapReady\"}") == .bridge(.onMapReady(detail: nil)))
    }

    @Test func unknownBridgeMethodIsIgnoredGracefully() {
        let event = MapInboundParser.parse(json: "{\"method\":\"onSomethingNewFromWeb\",\"args\":[\"x\"]}")
        #expect(event == .unknownBridgeMethod("onSomethingNewFromWeb"))
        #expect(MapInboundParser.parse(json: "{\"method\":\"onSomethingNewFromWeb\"}") == .unknownBridgeMethod("onSomethingNewFromWeb"))
    }

    @Test func malformedInboundDoesNotCrash() {
        #expect(MapInboundParser.parse(json: "not-json") == .malformed(reason: "JSON 解析失败"))
        #expect(MapInboundParser.parse(json: "[1,2,3]") == .malformed(reason: "根节点不是对象"))
        #expect(MapInboundParser.parse(json: "{\"args\":[]}") == .malformed(reason: "缺少 method/action"))
        #expect(MapInboundParser.parse(json: "{\"method\":\"triggerHaptic\",\"args\":\"heavy\"}") == .malformed(reason: "参数不是数组"))
        #expect(MapInboundParser.parse(json: "{\"method\":\"openExternalNavigation\",\"args\":[\"x\"]}") == .malformed(reason: "openExternalNavigation 缺少数值坐标"))
        #expect(MapInboundParser.parse(json: "{\"method\":\"openExternalNavigation\",\"args\":[999,121.5]}") == .malformed(reason: "openExternalNavigation 坐标越界"))
    }

    @Test func companionAndroidChannelActionsParse() {
        #expect(MapInboundParser.parse(json: "{\"action\":\"map_ready\"}") == .channel(.mapReady))
        #expect(MapInboundParser.parse(json: "{\"action\":\"view_changed\",\"view\":\"scene\"}") == .channel(.viewChanged(view: "scene")))
        #expect(MapInboundParser.parse(json: "{\"action\":\"open_sub_view\",\"target\":\"privacy\"}") == .channel(.openSubView(target: "privacy")))
        #expect(MapInboundParser.parse(json: "{\"action\":\"request_location_sync\"}") == .channel(.requestLocationSync))
        #expect(MapInboundParser.parse(json: "{\"action\":\"cobuild_event\",\"detail\":\"{\\\"a\\\":1}\"}") == .channel(.coBuildEvent(detail: "{\"a\":1}")))
        #expect(MapInboundParser.parse(json: "{\"action\":\"haptic\",\"style\":\"click\"}") == .channel(.haptic(style: "click")))
        #expect(MapInboundParser.parse(json: "{\"action\":\"from_the_future\"}") == .unknownChannelAction("from_the_future"))
        #expect(MapInboundParser.parse(json: "{\"action\":\"cobuild_event\"}") == .malformed(reason: "cobuild_event 缺少 detail"))
    }
}

@Suite("Map cookie 预置")
struct MapCookiePrimingTests {
    @Test func primingRequestIsHeadWithBothTokens() throws {
        let request = try MapCookiePriming.primingRequest(baseURL: fakeBase, token: "fake-token", sessionToken: "fake-session-token")
        #expect(request.httpMethod == "HEAD")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-session-token")
        #expect(request.value(forHTTPHeaderField: "X-Companion-Mobile-Token") == "fake-token")
        #expect(request.url?.absoluteString.hasPrefix("https://gateway.example.test/map/?token=") == true)
        let components = try #require(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        #expect(components.queryItems?.first(where: { $0.name == "token" })?.value == "fake-token")
    }

    @Test func healthFallbackIsGet() throws {
        let request = try MapCookiePriming.healthRequest(baseURL: fakeBase, token: "fake-token", sessionToken: "fake-session-token")
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/map/health")
    }

    @Test func setCookieHeadersParseToCookies() {
        let headers = [
            "companion_session=abc123; Path=/map; Domain=gateway.example.test; Secure",
            "theme=dark; Path=/; Max-Age=3600",
        ]
        let cookies = MapCookiePriming.parseSetCookieHeaders(headers, baseURL: fakeBase)
        #expect(cookies.count == 2)
        #expect(cookies[0].name == "companion_session")
        #expect(cookies[0].value == "abc123")
        #expect(cookies[0].domain == "gateway.example.test")
        #expect(cookies[0].path == "/map")
        #expect(cookies[0].isSecure)
        #expect(cookies[1].name == "theme")
        #expect(cookies[1].domain == "gateway.example.test")
        #expect(cookies[1].expiresAt != nil)
    }

    @Test func combinedSetCookieHeaderSplitsOnCommaName() {
        let header = "a=1; Path=/, b=2; Path=/map"
        let cookies = MapCookiePriming.parseSetCookieHeaders([header], baseURL: fakeBase)
        #expect(cookies.map(\.name) == ["a", "b"])
    }

    @Test func missingSetCookieSynthesizesMapToken() {
        let cookies = MapCookiePriming.resolveCookies(setCookieHeaders: [], baseURL: fakeBase, token: "fake-token")
        #expect(cookies.count == 1)
        #expect(cookies[0].name == "mc_map_sid")
        #expect(cookies[0].value == "fake-token")
        #expect(cookies[0].path == "/map")
        #expect(cookies[0].domain == "gateway.example.test")
        #expect(cookies[0].isSecure)
        let plainBase = URL(string: "http://gateway.example.test")!
        #expect(MapCookiePriming.resolveCookies(setCookieHeaders: [], baseURL: plainBase, token: "fake-token")[0].isSecure == false)
    }

    @Test func cookieConvertsToFoundationHTTPCookie() {
        let cookie = MapCookiePriming.resolveCookies(setCookieHeaders: [], baseURL: fakeBase, token: "fake-token")[0]
        let httpCookie = cookie.httpCookie
        #expect(httpCookie != nil)
        #expect(httpCookie?.name == "mc_map_sid")
        #expect(httpCookie?.value == "fake-token")
        #expect(httpCookie?.path == "/map")
    }
}

@Suite("Map JS 桥脚本")
struct MapWebScriptTests {
    @Test func documentStartScriptExposesAllMethods() {
        let js = MapWebScript.documentStartScript()
        #expect(js.contains("CompanionAndroidBridge"))
        #expect(js.contains("CompanionAndroidChannel"))
        for method in MapBridgeMethod.allCases {
            #expect(js.contains("bridge." + method.rawValue + " = function"))
        }
    }

    @Test func nativePushRejectsInvalidTypeOrData() {
        #expect(MapWebScript.dispatchNativePush(type: "room_cobuild_delta", dataJSON: "{}") != nil)
        #expect(MapWebScript.dispatchNativePush(type: "Bad-Type", dataJSON: "{}") == nil)
        #expect(MapWebScript.dispatchNativePush(type: "room_cobuild_delta", dataJSON: "not-json") == nil)
    }

    @Test func viewAndRenderModeScriptsQuoteArguments() {
        #expect(MapWebScript.switchView("scene").contains("__MC_SWITCH_VIEW__"))
        #expect(MapWebScript.switchRenderMode(.voxel).contains("voxel"))
        #expect(MapWebScript.readyProbeScript.contains("__MC_READY__"))
    }
}

@Suite("Map 原生子面板 / 明信片 / 快捷聊天")
struct MapNativePanelsTests {
    @Test func subViewTargetAliasesResolve() {
        for raw in ["privacy", "places", "location_privacy", "privacy_places"] {
            #expect(MapSubViewTarget.resolve(raw) == .privacyPlaces)
        }
        for raw in ["indoor", "indoor_stage", "indoor_3d", "room", "floorplan", "3d", "voxel", "cobuild"] {
            #expect(MapSubViewTarget.resolve(raw) == .indoorStage)
        }
        for raw in ["radar", "nearby", "nearby_radar", "local_radar"] {
            #expect(MapSubViewTarget.resolve(raw) == .localRadar)
        }
        for raw in ["trail", "footprint", "today_trail", "timeline"] {
            #expect(MapSubViewTarget.resolve(raw) == .todayTrail)
        }
    }

    @Test func subViewTargetUnknownOrBlankIsIgnored() {
        #expect(MapSubViewTarget.resolve(nil) == nil)
        #expect(MapSubViewTarget.resolve("") == nil)
        #expect(MapSubViewTarget.resolve("   ") == nil)
        #expect(MapSubViewTarget.resolve("privacy_places_v2") == nil)
    }

    @Test func subViewTargetNormalizesCaseAndWhitespace() {
        #expect(MapSubViewTarget.resolve("  PRIVACY ") == .privacyPlaces)
        #expect(MapSubViewTarget.resolve("Radar") == .localRadar)
        #expect(MapSubViewTarget.resolve("INDOOR_STAGE") == .indoorStage)
    }

    @Test func viewNameNormalizationMatchesAndroid() {
        for raw in ["map", "globe", "earth", "dual_city", "world"] {
            #expect(MapViewName.normalize(raw) == .map)
        }
        for raw in ["scene", "vn", "stage", "moment_scene"] {
            #expect(MapViewName.normalize(raw) == .scene)
        }
        for raw in ["indoor", "room", "floorplan", "indoor_stage", "indoor_3d", "3d", "voxel", "cobuild", "diorama"] {
            #expect(MapViewName.normalize(raw) == .indoor)
        }
        #expect(MapViewName.normalize(nil) == nil)
        #expect(MapViewName.normalize("unknown_view") == nil)
    }

    @Test func postcardDecodesPngDataURL() throws {
        let payload = try #require(MapPostcardPayload.decode(dataURL: "data:image/png;base64,iVBORw0KGgo="))
        #expect(payload.mimeType == "image/png")
        #expect(payload.fileExtension == "png")
        #expect(payload.bytes == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
    }

    @Test func postcardDecodesJpegAndWebpExtensions() throws {
        let jpeg = try #require(MapPostcardPayload.decode(dataURL: "data:image/jpeg;base64,AAEC"))
        #expect(jpeg.mimeType == "image/jpeg")
        #expect(jpeg.fileExtension == "jpg")
        let webp = try #require(MapPostcardPayload.decode(dataURL: "data:image/webp;base64,AAEC"))
        #expect(webp.fileExtension == "webp")
        let unknownImage = try #require(MapPostcardPayload.decode(dataURL: "data:image/gif;base64,AAEC"))
        #expect(unknownImage.fileExtension == "png")
    }

    @Test func postcardRejectsMalformedPayloads() {
        #expect(MapPostcardPayload.decode(dataURL: nil) == nil)
        #expect(MapPostcardPayload.decode(dataURL: "https://gateway.example.test/a.png") == nil)
        #expect(MapPostcardPayload.decode(dataURL: "data:image/png,iVBORw0KGgo=") == nil)
        #expect(MapPostcardPayload.decode(dataURL: "data:image/png;base64,") == nil)
        #expect(MapPostcardPayload.decode(dataURL: "data:image/png;base64") == nil)
        #expect(MapPostcardPayload.decode(dataURL: "data:image/png;base64,%%%") == nil)
    }

    @Test func postcardRejectsOversizedBase64() {
        let oversized = "data:image/png;base64," + String(repeating: "A", count: MapPostcardPayload.maxBase64Length + 1)
        #expect(MapPostcardPayload.decode(dataURL: oversized) == nil)
    }

    @Test func postcardSanitizesFileTitle() {
        #expect(MapPostcardPayload.sanitizedFileTitle("a/b:c*d?e\"f<g>h|i\r\nj") == "a_b_c_d_e_f_g_h_i_j")
        #expect(MapPostcardPayload.sanitizedFileTitle("   ") == "companion_postcard")
        #expect(MapPostcardPayload.sanitizedFileTitle(nil) == "companion_postcard")
        #expect(MapPostcardPayload.sanitizedFileTitle("___") == "companion_postcard")
        let long = String(repeating: "卡", count: 60)
        #expect(MapPostcardPayload.sanitizedFileTitle(long).count == 40)
    }

    @Test func postcardFileNameFollowsAndroidRule() {
        #expect(MapPostcardPayload.fileName(title: "我的卡片", fileExtension: "png", timestampMillis: 1_700_000_000_000)
            == "我的卡片_1700000000000.png")
        #expect(MapPostcardPayload.fileName(title: nil, fileExtension: "jpg", timestampMillis: 42)
            == "companion_postcard_42.jpg")
        #expect(MapPostcardPayload.fileName(title: "a/b", fileExtension: "webp", timestampMillis: 7) == "a_b_7.webp")
    }

    @Test func quickChatParsesAllFields() {
        let json = """
        {"place_name":"外滩","landmark_id":"lm-1","kind":"streetview","prompt":"帮我看看这里","sync_to_qq":true}
        """
        let context = MapQuickChatContext.parse(json)
        #expect(context.placeName == "外滩")
        #expect(context.landmarkID == "lm-1")
        #expect(context.kind == "streetview")
        #expect(context.promptHint == "帮我看看这里")
        #expect(context.syncToQQ)
        #expect(context.rawJSON.hasPrefix("{"))
    }

    @Test func quickChatAliasesAndDefaults() {
        let context = MapQuickChatContext.parse("""
        {"landmark_name":"豫园","place_id":"p-9","source":"memory","message":"晚安","push_to_qq":false}
        """)
        #expect(context.placeName == "豫园")
        #expect(context.landmarkID == "p-9")
        #expect(context.kind == "memory")
        #expect(context.promptHint == "晚安")
        #expect(context.syncToQQ == false)
        let defaults = MapQuickChatContext.parse("{}")
        #expect(defaults.placeName == "")
        #expect(defaults.kind == "landmark")
        #expect(defaults.syncToQQ == false)
        let empty = MapQuickChatContext.parse(nil)
        #expect(empty.kind == "landmark")
        #expect(empty.rawJSON == "")
    }

    @Test func quickChatNonJSONFallsBackToPromptHint() {
        let context = MapQuickChatContext.parse("[not json]")
        #expect(context.placeName == "")
        #expect(context.kind == "landmark")
        #expect(context.promptHint == "[not json]")
        #expect(context.rawJSON == "[not json]")
        let long = String(repeating: "x", count: 300)
        let longContext = MapQuickChatContext.parse(long)
        #expect(longContext.promptHint.count == 160)
        #expect(longContext.rawJSON.count == 300)
    }

    @Test func quickChatTruncatesOverlongFields() {
        let json = "{\"place_name\":\"" + String(repeating: "p", count: 100) + "\",\"kind\":\""
            + String(repeating: "k", count: 100) + "\",\"prompt\":\"" + String(repeating: "m", count: 300) + "\"}"
        let context = MapQuickChatContext.parse(json)
        #expect(context.placeName.count == 64)
        #expect(context.kind.count == 32)
        #expect(context.promptHint.count == 200)
    }

    @Test func quickChatOnlyAcceptsBooleanSyncFlag() {
        let numeric = MapQuickChatContext.parse("{\"sync_to_qq\":1}")
        #expect(numeric.syncToQQ == false)
        let stringFlag = MapQuickChatContext.parse("{\"sync_to_qq\":\"true\"}")
        #expect(stringFlag.syncToQQ == false)
        let camel = MapQuickChatContext.parse("{\"syncToQq\":true}")
        #expect(camel.syncToQQ)
    }
}
// MARK: - M12c 室内 2D 平面图（纯几何/布局，上游 IndoorFloorplanCanvas.kt:83-228 / 438 / 474-477 / 643-645 / 782-802）

@Suite("Map 室内平面图几何")
struct IndoorFloorplanGeometryTests {
    private let fixture = IndoorFloorplanFixture.defaultCozyApartment()

    @Test func fixtureMatchesAndroidFallbackLayout() {
        // 上游 IndoorFloorplanCanvas.kt:83-154 的兜底布局（脱敏 fixture）。
        #expect(fixture.id == "cozy_apartment")
        #expect(fixture.effectiveFloors.count == 1)
        #expect(fixture.effectiveFloors[0].rooms.count == 5)
        let living = fixture.effectiveFloors[0].rooms[0]
        #expect(living.id == "living")
        #expect(living.x == 0.04)
        #expect(living.y == 0.06)
        #expect(living.width == 0.50)
        #expect(living.height == 0.50)
    }

    @Test func effectiveFloorsFallsBackToRooms() {
        let room = IndoorRoom(id: "r", name: "房", x: 0, y: 0, width: 1, height: 1)
        let space = IndoorSpace(rooms: [room], floors: [])
        #expect(space.effectiveFloors.count == 1)
        #expect(space.effectiveFloors[0].floorId == "F1")
        #expect(IndoorSpace().effectiveFloors.isEmpty)
    }

    @Test func renderModeAndLayoutRevDefaults() {
        // 上游 GatewayModels.kt:1411-1415。
        #expect(IndoorSpace().effectiveRenderMode == "3d")
        var space = IndoorSpace()
        space.renderModeValue = "2D"
        #expect(space.effectiveRenderMode == "2d")
        space.renderModeValue = "voxel"
        #expect(space.effectiveRenderMode == "voxel")
        #expect(IndoorSpace().effectiveLayoutRev == 1)
        space.layoutRevValue = 0
        #expect(space.effectiveLayoutRev == 1)
        space.layoutRevValue = 7
        #expect(space.effectiveLayoutRev == 7)
    }

    @Test func aspectRatioClamp() {
        // 上游 IndoorFloorplanCanvas.kt:438 夹取 [1.15, 1.62]。
        var space = IndoorSpace()
        space.viewboxAspectRatio = 1.0
        #expect(IndoorFloorplanGeometry.aspectRatio(for: space) == 1.15)
        space.viewboxAspectRatio = 2.0
        #expect(IndoorFloorplanGeometry.aspectRatio(for: space) == 1.62)
        space.viewboxAspectRatio = 640.0 / 440.0
        #expect(abs(IndoorFloorplanGeometry.aspectRatio(for: space) - 640.0 / 440.0) < 0.0001)
    }

    @Test func resolveCompanionRoomIdThenNameThenContainsThenFirst() {
        // 上游 IndoorFloorplanCanvas.kt:156-174。
        let rooms = fixture.effectiveFloors[0].rooms
        #expect(IndoorFloorplanGeometry.resolveCompanionRoom(rooms, currentRoomName: "", currentRoomId: "STUDY")?.id == "study")
        #expect(IndoorFloorplanGeometry.resolveCompanionRoom(rooms, currentRoomName: "客厅")?.id == "living")
        // 名称互相包含：当前房间名含房间名。
        #expect(IndoorFloorplanGeometry.resolveCompanionRoom(rooms, currentRoomName: "观景阳台边")?.id == "balcony")
        #expect(IndoorFloorplanGeometry.resolveCompanionRoom(rooms, currentRoomName: "未知")?.id == "living")
        #expect(IndoorFloorplanGeometry.resolveCompanionRoom([], currentRoomName: "客厅") == nil)
    }

    @Test func resolveActiveFloorByFloorIdRoomIdNameThenFirst() {
        // 上游 IndoorFloorplanCanvas.kt:199-219。
        let multi = IndoorSpace(
            rooms: [],
            floors: [
                IndoorFloor(floorId: "F1", label: "1层", level: 1, rooms: [IndoorRoom(id: "a", name: "甲", x: 0, y: 0, width: 1, height: 1)]),
                IndoorFloor(floorId: "F2", label: "2层", level: 2, rooms: [IndoorRoom(id: "b", name: "乙", x: 0, y: 0, width: 1, height: 1)])
            ]
        )
        #expect(IndoorFloorplanGeometry.resolveActiveFloor(multi, currentFloorId: "f2", currentRoomId: "", currentRoomName: "").floorId == "F2")
        #expect(IndoorFloorplanGeometry.resolveActiveFloor(multi, currentFloorId: "", currentRoomId: "b", currentRoomName: "").floorId == "F2")
        #expect(IndoorFloorplanGeometry.resolveActiveFloor(multi, currentFloorId: "", currentRoomId: "", currentRoomName: "甲").floorId == "F1")
        #expect(IndoorFloorplanGeometry.resolveActiveFloor(multi, currentFloorId: "", currentRoomId: "", currentRoomName: "无").floorId == "F1")
    }

    @Test func resolveActiveSpacePriority() {
        // 上游 IndoorFloorplanCanvas.kt:176-197。
        var second = IndoorSpace(id: "sp2", name: "二号")
        second.rooms = [IndoorRoom(id: "room2", name: "二号房", x: 0, y: 0, width: 1, height: 1)]
        let spaces = [fixture, second]
        #expect(IndoorFloorplanGeometry.resolveActiveSpace(spaces, activeSpaceId: "SP2", currentRoomId: "", currentRoomName: "")?.id == "sp2")
        #expect(IndoorFloorplanGeometry.resolveActiveSpace(spaces, activeSpaceId: "", currentRoomId: "room2", currentRoomName: "")?.id == "sp2")
        #expect(IndoorFloorplanGeometry.resolveActiveSpace(spaces, activeSpaceId: "", currentRoomId: "", currentRoomName: "客厅")?.id == "cozy_apartment")
        #expect(IndoorFloorplanGeometry.resolveActiveSpace(spaces, activeSpaceId: "", currentRoomId: "", currentRoomName: "不存在")?.id == "cozy_apartment")
        #expect(IndoorFloorplanGeometry.resolveActiveSpace([], activeSpaceId: "", currentRoomId: "", currentRoomName: "") == nil)
    }

    @Test func hitTestRoomBoundariesAndMiss() {
        // 上游 IndoorFloorplanCanvas.kt:221-227。
        let rooms = fixture.effectiveFloors[0].rooms
        #expect(IndoorFloorplanGeometry.hitTestRoom(rooms, normX: 0.10, normY: 0.10)?.id == "living")
        #expect(IndoorFloorplanGeometry.hitTestRoom(rooms, normX: 0.04, normY: 0.06)?.id == "living") // 左上角含端点
        #expect(IndoorFloorplanGeometry.hitTestRoom(rooms, normX: 0.54, normY: 0.56)?.id == "living") // 右下角含端点
        #expect(IndoorFloorplanGeometry.hitTestRoom(rooms, normX: 0.99, normY: 0.99) == nil)
    }

    @Test func companionOnFloorRules() {
        // 上游 IndoorFloorplanCanvas.kt:292-302。
        let rooms = fixture.effectiveFloors[0].rooms
        #expect(IndoorFloorplanGeometry.isCompanionOnFloor(isUsingLiveSpaces: false, activeSpaceId: "", activeSpaceMatches: false, rooms: rooms, currentRoomId: "", currentRoomName: ""))
        #expect(IndoorFloorplanGeometry.isCompanionOnFloor(isUsingLiveSpaces: true, activeSpaceId: "", activeSpaceMatches: false, rooms: rooms, currentRoomId: "", currentRoomName: ""))
        #expect(IndoorFloorplanGeometry.isCompanionOnFloor(isUsingLiveSpaces: true, activeSpaceId: "x", activeSpaceMatches: true, rooms: rooms, currentRoomId: "", currentRoomName: ""))
        #expect(IndoorFloorplanGeometry.isCompanionOnFloor(isUsingLiveSpaces: true, activeSpaceId: "x", activeSpaceMatches: false, rooms: rooms, currentRoomId: "", currentRoomName: "书房"))
        #expect(!IndoorFloorplanGeometry.isCompanionOnFloor(isUsingLiveSpaces: true, activeSpaceId: "x", activeSpaceMatches: false, rooms: rooms, currentRoomId: "zzz", currentRoomName: "无"))
    }

    @Test func pixelGeometryTransformAndAvatarAnchor() {
        // 上游 IndoorFloorplanCanvas.kt:310-313 / 474-477 / 643-645 / 920。
        let living = fixture.effectiveFloors[0].rooms[0]
        let rect = IndoorFloorplanGeometry.roomRect(living, canvasWidth: 400, canvasHeight: 300)
        #expect(rect.x == 16)
        #expect(rect.y == 18)
        #expect(rect.width == 200)
        #expect(rect.height == 150)
        let point = IndoorFloorplanGeometry.screenPoint(normX: 0.5, normY: 0.5, canvasWidth: 400, canvasHeight: 300)
        #expect(point.x == 200)
        #expect(point.y == 150)
        let anchor = IndoorFloorplanGeometry.companionAnchor(for: living)
        #expect(anchor.x == 0.29)
        #expect(abs(anchor.y - (0.06 + 0.50 * 0.56)) < 0.0001)
        let origin = IndoorFloorplanGeometry.avatarOrigin(normCenter: IndoorPoint(x: 0.5, y: 0.5), canvasWidth: 400, canvasHeight: 300, avatarSize: 38)
        #expect(origin.x == 181)
        #expect(origin.y == 131)
        let door = IndoorDoorwaySpec(radiusNorm: 0.045)
        #expect(IndoorFloorplanGeometry.doorwayRadius(door, canvasWidth: 400, canvasHeight: 300) == 13.5)
        #expect(IndoorFloorplanGeometry.doorwayRadius(IndoorDoorwaySpec(radiusNorm: 1), canvasWidth: 400, canvasHeight: 300) == 24)
        #expect(IndoorFloorplanGeometry.doorwayRadius(IndoorDoorwaySpec(radiusNorm: 0), canvasWidth: 400, canvasHeight: 300) == 8)
    }

    @Test func flooringColorMatchesUpstreamPalette() {
        // 上游 IndoorFloorplanCanvas.kt:782-802。
        #expect(IndoorFloorplanGeometry.flooringColorRGB(flooring: "herringbone", kind: "room", isDark: false) == 0x9C7248)
        #expect(IndoorFloorplanGeometry.flooringColorRGB(flooring: "slate_tile", kind: "room", isDark: false) == 0xF3EFE4)
        #expect(IndoorFloorplanGeometry.flooringColorRGB(flooring: "terrazzo", kind: "room", isDark: false) == 0xF6F3EB)
        #expect(IndoorFloorplanGeometry.flooringColorRGB(flooring: "tatami", kind: "room", isDark: false) == 0xEDEBD9)
        #expect(IndoorFloorplanGeometry.flooringColorRGB(flooring: "oak_plank", kind: "room", isDark: false) == 0xF5ECE0)
        #expect(IndoorFloorplanGeometry.flooringColorRGB(flooring: "oak_plank", kind: "music", isDark: true) == 0x3A2C20)
        #expect(IndoorFloorplanGeometry.flooringColorRGB(flooring: "oak_plank", kind: "room", isDark: true) == 0x28241E)
    }
}

import Foundation
import Testing
@testable import CompanionKit

@Suite("GameRoomLink")
struct GameRoomLinkTests {
    private let token = "AbCdEf0123456789AbCdEf01"

    @Test func parsesNativeRoomLink() throws {
        let link = try #require(GameRoomLink(urlString: "http://127.0.0.1:6322/native/" + token))
        #expect(link.route == .native)
        #expect(link.code == token)
        #expect(link.statePath == "/api/native/" + token + "/state")
    }

    @Test func parsesRoomLinkBehindGatewayPrefix() throws {
        let link = try #require(GameRoomLink(urlString: "https://gw.example/astrbot_plugin_private_companion.reality/mobile/room/" + token + "?embed=1"))
        #expect(link.route == .room)
        #expect(link.code == token)
        #expect(link.url.query == "embed=1")
    }

    @Test func rejectsShortToken() {
        #expect(GameRoomLink(urlString: "http://127.0.0.1:6322/native/too-short") == nil)
        #expect(GameRoomLink(code: "too-short", baseURL: URL(string: "http://127.0.0.1:6322")!) == nil)
    }

    @Test func rejectsInvalidCharacters() {
        #expect(GameRoomLink(urlString: "http://127.0.0.1:6322/native/" + token + "%20x") == nil)
        #expect(GameRoomLink(code: token + "/../x", baseURL: URL(string: "http://127.0.0.1:6322")!) == nil)
    }

    @Test func rejectsNonRoomPath() {
        #expect(GameRoomLink(urlString: "http://127.0.0.1:6322/assets/native.js") == nil)
        #expect(GameRoomLink(urlString: "http://127.0.0.1:6322/health") == nil)
    }

    @Test func rebuildsRoomLinkFromCodeWithBasePrefix() throws {
        let base = try #require(URL(string: "http://127.0.0.1:6322/astrbot_plugin_private_companion.reality/mobile/"))
        let link = try #require(GameRoomLink(code: "  " + token + "  ", baseURL: base))
        #expect(link.url.absoluteString == "http://127.0.0.1:6322/astrbot_plugin_private_companion.reality/mobile/native/" + token)
        #expect(link.route == .native)
        #expect(GameRoomLink(code: token, baseURL: base, route: .room)?.statePath == "/api/room/" + token + "/state")
    }

    @Test func tokenRuleMatchesServerPattern() {
        #expect(GameRoomLink.isValidToken(token))
        #expect(GameRoomLink.isValidToken(String(repeating: "a", count: 24)))
        #expect(GameRoomLink.isValidToken(String(repeating: "a", count: 80)))
        #expect(!GameRoomLink.isValidToken(String(repeating: "a", count: 23)))
        #expect(!GameRoomLink.isValidToken(String(repeating: "a", count: 81)))
        #expect(!GameRoomLink.isValidToken("abc/def_ghijklmnopqrstuvwxyz"))
    }
}

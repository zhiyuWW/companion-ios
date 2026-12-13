import Foundation
import Testing
@testable import CompanionKit

@Suite struct TogetherTests {
    private func bytes(_ text: String) -> Data { Data(text.utf8) }

    // MARK: 下行帧

    @Test func watchCommentaryAudioFrames() {
        for type in ["audio", "audio_chunk", "tts_audio", "companion_audio"] {
            let frame = bytes(#"{"type":"\#(type)","data":"AQI="}"#)
            #expect(TogetherServerEvent.decode(frame) == .commentaryAudio(Data([1, 2]), mime: "audio/wav"))
        }
        let nested = bytes(#"{"type":"audio","data":{"audio":"Aw==","format":"audio/PCM"}}"#)
        #expect(TogetherServerEvent.decode(nested) == .commentaryAudio(Data([3]), mime: "audio/PCM"))
        let malformed = bytes(#"{"type":"audio","data":{"audio_base64":"!"}}"#)
        #expect(TogetherServerEvent.decode(malformed) == .unknown(type: "audio"))
    }

    @Test func outgoingWatchCommentCarriesPlaybackContext() throws {
        let state = WatchMediaState(paused: false, currentTimeSeconds: 12.5, durationSeconds: 90, title: "片名")
        let data = try #require(TogetherClientFrame.watchComment("  好看  ", state: state).encode())
        let frame = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(frame["type"] as? String == "user_text")
        #expect(frame["text"] as? String == "好看")
        #expect(frame["source"] as? String == "ios_native")
        #expect(frame["client_timezone"] as? String == TimeZone.current.identifier)
        #expect(ISO8601DateFormatter().date(from: frame["client_local_time"] as? String ?? "") != nil)
        #expect((frame["state"] as? [String: Any]).flatMap(WatchMediaState.parse) == state)
        #expect(frame["frame"] == nil)
        #expect(TogetherClientFrame.watchComment("  ", state: state).encode() == nil)
    }

    @Test func watchVisibleCommentary() {
        let reply = bytes(#"{"type":"reply","data":{"display_text":"好看<pc_tts>内部</pc_tts>","text":"备选"}}"#)
        #expect(TogetherServerEvent.decode(reply) == .watchComment("好看"))
        let audio = bytes(#"{"type":"audio","data":"AQI=","display_text":"精彩"}"#)
        #expect(TogetherServerEvent.decode(audio) == .commentaryAudio(Data([1, 2]), mime: "audio/wav", caption: "精彩"))
        for raw in [#"{"type":"chat","role":"user","text":"我说的"}"#, #"{"type":"chat","text":"主动承接占位"}"#] {
            #expect(TogetherServerEvent.decode(bytes(raw)) == .unknown(type: "chat"))
        }
    }

    @Test func watchSpeakingSignalsAreNotUnknown() {
        for type in ["speaking", "companion_speaking", "tts_state"] {
            #expect(TogetherServerEvent.decode(bytes(#"{"type":"\#(type)","data":{"is_speaking":true}}"#)) == .companionSpeaking(true))
        }
        #expect(TogetherServerEvent.decode(bytes(#"{"type":"status","data":{"state":"idle"}}"#)) == .companionSpeaking(false))
        #expect(TogetherServerEvent.decode(bytes(#"{"type":"stop_audio"}"#)) == .stopAudio)
        #expect(TogetherServerEvent.decode(bytes(#"{"type":"speaking","text":"点评"}"#)) == .unknown(type: "speaking"))
    }


    @Test func watchTtsFallbackDecodesOnlyNonemptySpeech() {
        let event = TogetherServerEvent.decode(bytes(#"{"type":"tts_fallback","data":{"text":"  ","display_text":"你好","language":"zh-CN"}}"#))
        #expect(event == .ttsFallback(text: "你好", language: "zh-CN"))
        #expect(TogetherServerEvent.decode(bytes(#"{"type":"tts_fallback","text":"  "}"#)) == .unknown(type: "tts_fallback"))
    }

    @Test func playbackSyncMillisecondsDecodes() throws {
        let data = bytes(#"{"type":"playback_sync","is_playing":true,"position_ms":12500,"duration_ms":60000,"title":"电影","media_url":"https://cdn.example.test/a.m3u8"}"#)
        guard case .playbackSync(let state)? = TogetherServerEvent.decode(data) else {
            Issue.record("应解析为 playbackSync"); return
        }
        #expect(state.paused == false)
        #expect(abs(state.currentTimeSeconds - 12.5) < 0.001)
        #expect(abs(state.durationSeconds - 60) < 0.001)
        #expect(state.title == "电影")
        #expect(state.source == "url")
    }

    @Test func playbackSyncAliasesAndCamelCase() throws {
        let data = bytes(#"{"type":"watch_sync","paused":true,"currentTimeSeconds":3.5,"playbackRate":1.5}"#)
        guard case .playbackSync(let state)? = TogetherServerEvent.decode(data) else {
            Issue.record("应解析"); return
        }
        #expect(state.paused == true)
        #expect(abs(state.currentTimeSeconds - 3.5) < 0.001)
        #expect(abs(state.playbackRate - 1.5) < 0.001)
    }

    @Test func playbackSyncMissingPausedIsIgnored() {
        let data = bytes(#"{"type":"sync","position_ms":1000}"#)
        guard case .unknown = TogetherServerEvent.decode(data) else {
            Issue.record("缺 paused/is_playing 应忽略"); return
        }
    }

    @Test func mediaStateJsonKeysAreExact() {
        let state = WatchMediaState(paused: false, currentTimeSeconds: 1, durationSeconds: 2, title: "t")
        let object = state.jsonObject()
        #expect(object["paused"] as? Bool == false)
        #expect(object["currentTimeSeconds"] as? Double == 1)
        #expect(object["durationSeconds"] as? Double == 2)
        #expect(object["title"] as? String == "t")
        #expect(object["source"] as? String == "url")
        #expect(object["playbackRate"] as? Double == 1)
    }

    @Test func playbackRateIsClamped() {
        #expect(WatchMediaState(paused: false, currentTimeSeconds: 0, playbackRate: 9).playbackRate == 4)
        #expect(WatchMediaState(paused: false, currentTimeSeconds: 0, playbackRate: 0.1).playbackRate == 0.25)
    }

    @Test func novelLibraryDecodesNestedData() throws {
        let data = bytes(#"{"type":"novel_library","data":{"books":[{"id":"b1","title":"书一","author":"作者","chapter_count":12}]}}"#)
        guard case .novelLibrary(let books)? = TogetherServerEvent.decode(data) else {
            Issue.record("应解析书库"); return
        }
        #expect(books.count == 1)
        #expect(books[0].id == "b1")
        #expect(books[0].chapterCount == 12)
    }

    @Test func novelChapterDecodesParagraphsTOCAndState() throws {
        let json = """
        {"type":"novel_chapter","book":{"id":"b2","title":"书二"},"chapter":{"title":"第一章","chapter_index":1,
        "paragraphs":["第一段",{"text":"第二段"}]},"chapters":[{"index":0,"title":"序"}],"state":{"chapter_index":1,"paragraph_index":1}}
        """
        guard case .novelChapter(let chapter)? = TogetherServerEvent.decode(bytes(json)) else {
            Issue.record("应解析章节"); return
        }
        #expect(chapter.bookID == "b2")
        #expect(chapter.chapterIndex == 1)
        #expect(chapter.paragraphs == ["第一段", "第二段"])
        #expect(chapter.chapters.count == 1)
        #expect(chapter.paragraphIndex == 1)
    }

    @Test func novelChapterKeepsMixedTitleAndObjectTOC() {
        let data = bytes(#"{"type":"novel_chapter","data":{"chapter":{"paragraphs":["正文"]},"chapters":["序章",{"index":1,"title":"启程"},"归途"]}}"#)
        guard case .novelChapter(let chapter)? = TogetherServerEvent.decode(data) else {
            Issue.record("应能打开章节"); return
        }
        #expect(chapter.chapters.map(\.title) == ["序章", "启程", "归途"])
        #expect(chapter.chapters.map(\.index) == [0, 1, 2])
    }

    @Test func novelStateWithoutValidChapterDoesNotMoveReader() {
        for state in [#"{}"#, #"{"chapter_index":"bad"}"#, #"{"chapter_index":false}"#, #"{"chapter_index":2.5}"#] {
            let frame = bytes(#"{"type":"novel_state","state":\#(state)}"#)
            if case .novelState? = TogetherServerEvent.decode(frame) {
                Issue.record("无有效章号不应移动读者：\(state)")
            }
        }
        let frame = bytes(#"{"type":"novel_state","data":{},"state":{"chapter_index":"3","paragraph_index":-2}}"#)
        guard case .novelState(let progress)? = TogetherServerEvent.decode(frame) else {
            Issue.record("应读取根层 state"); return
        }
        #expect(progress.chapterIndex == 3)
        #expect(progress.paragraphIndex == 0)
    }

    @Test func novelStateDecodes() throws {
        let data = bytes(#"{"type":"novel_state","state":{"chapter_index":3,"paragraph_index":7}}"#)
        guard case .novelState(let progress)? = TogetherServerEvent.decode(data) else {
            Issue.record("应解析进度"); return
        }
        #expect(progress.chapterIndex == 3)
        #expect(progress.paragraphIndex == 7)
    }

    @Test func modeNoticePongHangupDecode() {
        guard case .modeChanged(let mode)? = TogetherServerEvent.decode(bytes(#"{"type":"mode","mode":"watch"}"#)) else {
            Issue.record("mode"); return
        }
        #expect(mode == "watch")
        guard case .notice(let notice)? = TogetherServerEvent.decode(bytes(#"{"type":"notice","message":"已加入"}"#)) else {
            Issue.record("notice"); return
        }
        #expect(notice.message == "已加入")
        guard case .error(let error)? = TogetherServerEvent.decode(bytes(#"{"type":"media_error","message":"源不可用"}"#)) else {
            Issue.record("error"); return
        }
        #expect(error.message == "源不可用")
        guard case .pong = TogetherServerEvent.decode(bytes(#"{"type":"pong","ts":1}"#)) else {
            Issue.record("pong"); return
        }
        guard case .hangup = TogetherServerEvent.decode(bytes(#"{"type":"room_closed"}"#)) else {
            Issue.record("hangup"); return
        }
    }

    @Test func unknownTypeAndInvalidJSONAreIgnored() {
        guard case .unknown(let type)? = TogetherServerEvent.decode(bytes(#"{"type":"call_frame","active":true}"#)) else {
            Issue.record("未知类型应 unknown"); return
        }
        #expect(type == "call_frame")
        #expect(TogetherServerEvent.decode(bytes("not json")) == nil)
        #expect(TogetherServerEvent.decode(bytes("{}")) == nil)
    }

    // MARK: 上行帧

    @Test func playerStateFrameKeysAreExact() throws {
        let state = WatchMediaState(paused: false, currentTimeSeconds: 9, durationSeconds: 10, title: "t")
        let data = try #require(TogetherClientFrame.playerState(state: state, event: .seeked).encode())
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["type"] as? String == "player_state")
        #expect(root["event"] as? String == "seeked")
        let payload = try #require(root["state"] as? [String: Any])
        #expect(payload["paused"] as? Bool == false)
        #expect(payload["currentTimeSeconds"] as? Double == 9)
    }

    @Test func novelProgressOmitsZeroSequence() throws {
        let data = try #require(TogetherClientFrame.novelProgress(
            TogetherNovelProgress(bookID: "b1", chapterIndex: 2, paragraphIndex: 3), sequence: 0).encode())
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["type"] as? String == "novel_progress")
        #expect(root["book_id"] as? String == "b1")
        #expect(root["chapter_index"] as? Int == 2)
        #expect(root["paragraph_index"] as? Int == 3)
        #expect(root["progress_sequence"] == nil)
    }

    @Test func novelLibraryRequestHasOnlyType() throws {
        let data = try #require(TogetherClientFrame.novelLibraryRequest.encode())
        let frame = try JSONSerialization.jsonObject(with: data) as? [String: String]
        #expect(frame == ["type": "novel_library_request"])
    }

    @Test func openOnlineBookFrame() throws {
        for (index, seq) in [(-1, 0), (3, 7)] {
            let data = try #require(TogetherClientFrame.novelOpen(bookID: "book", chapterIndex: index, navigationSequence: seq).encode())
            let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(root["type"] as? String == "novel_open")
            #expect(root["book_id"] as? String == "book")
            #expect(root["chapter_index"] as? Int == max(0, index))
            #expect(root["navigation_sequence"] as? Int == (seq > 0 ? seq : nil))
        }
    }

    @Test func novelChapterRequestAndControlFrames() throws {
        let request = try #require(TogetherClientFrame.novelChapterRequest(bookID: "b1", chapterIndex: 4, navigationSequence: 2).encode())
        let root = try #require(try JSONSerialization.jsonObject(with: request) as? [String: Any])
        #expect(root["type"] as? String == "novel_chapter_request")
        #expect(root["chapter_index"] as? Int == 4)
        #expect(root["navigation_sequence"] as? Int == 2)
        let mode = try #require(TogetherClientFrame.setMode(.work).encode())
        let modeRoot = try #require(try JSONSerialization.jsonObject(with: mode) as? [String: Any])
        #expect(modeRoot["type"] as? String == "set_mode")
        #expect(modeRoot["mode"] as? String == "work")
        let ping = try #require(TogetherClientFrame.ping.encode())
        #expect(String(data: ping, encoding: .utf8) == #"{"type":"ping"}"#)
        let interrupt = try #require(TogetherClientFrame.interrupt.encode())
        #expect(String(data: interrupt, encoding: .utf8) == #"{"type":"interrupt"}"#)
    }

    // MARK: 同步状态机

    @Test func remotePauseWithinThresholdDoesNotSeek() {
        var machine = WatchSyncMachine()
        machine.noteLocal(position: 10, playing: true)
        let directive = machine.applyRemote(WatchMediaState(paused: true, currentTimeSeconds: 10.5))
        #expect(directive == .pause(at: 10.5))
    }

    @Test func remotePauseBeyondThresholdSeeks() {
        var machine = WatchSyncMachine()
        machine.noteLocal(position: 10, playing: true)
        let directive = machine.applyRemote(WatchMediaState(paused: true, currentTimeSeconds: 20))
        #expect(directive == .seek(to: 20, playing: false))
    }

    @Test func remotePlayWhenLocalPausedStartsPlayback() {
        var machine = WatchSyncMachine()
        machine.noteLocal(position: 10, playing: false)
        #expect(machine.applyRemote(WatchMediaState(paused: false, currentTimeSeconds: 10)) == .play(at: 10))
    }

    @Test func remotePlayWithinThresholdWhilePlayingIsNoop() {
        var machine = WatchSyncMachine()
        machine.noteLocal(position: 10, playing: true)
        #expect(machine.applyRemote(WatchMediaState(paused: false, currentTimeSeconds: 11)) == .none)
    }

    @Test func remotePlayBeyondThresholdSeeks() {
        var machine = WatchSyncMachine()
        machine.noteLocal(position: 10, playing: true)
        #expect(machine.applyRemote(WatchMediaState(paused: false, currentTimeSeconds: 13)) == .seek(to: 13, playing: true))
    }

    @Test func localStateReflectsEvent() {
        var machine = WatchSyncMachine()
        machine.noteLocal(position: 42, playing: true)
        let paused = machine.localState(event: .pause, duration: 100)
        #expect(paused.paused == true)
        #expect(paused.currentTimeSeconds == 42)
        #expect(paused.durationSeconds == 100)
        let playing = machine.localState(event: .play)
        #expect(playing.paused == false)
    }

    @Test func readSyncAppliesRemoteAndDetectsChapterChange() {
        var machine = ReadSyncMachine()
        #expect(machine.applyRemote(TogetherNovelProgress(bookID: "b1", chapterIndex: 0, paragraphIndex: 2)) == false)
        #expect(machine.chapterIndex == 0)
        #expect(machine.applyRemote(TogetherNovelProgress(bookID: "b1", chapterIndex: 2, paragraphIndex: 1)) == true)
        #expect(machine.progress().chapterIndex == 2)
        #expect(machine.progress().bookID == "b1")
    }

    @Test func readSyncNoteLocalClampsNegative() {
        var machine = ReadSyncMachine()
        machine.noteLocal(chapter: -3, paragraph: -1)
        #expect(machine.chapterIndex == 0)
        #expect(machine.paragraphIndex == 0)
    }

    // MARK: 本地导入

    @Test func importsTxtWithChapterHeadings() throws {
        let text = "第一章 起点\n第一段内容\n\n第二段内容\n\n第二章 归途\n只有一段。"
        let book = try LocalBookImporter.importBook(data: bytes(text), fileName: "story.txt")
        #expect(book.format == .txt)
        #expect(book.title == "story")
        #expect(book.chapters.count == 2)
        #expect(book.chapters[0].title == "第一章 起点")
        #expect(book.chapters[0].paragraphs == ["第一段内容", "第二段内容"])
        #expect(book.chapters[1].paragraphs == ["只有一段。"])
    }

    @Test func importsMarkdownHeadings() throws {
        let text = "前言内容\n\n# 第一章\n甲\n\n## 小节\n乙"
        let book = try LocalBookImporter.importBook(data: bytes(text), fileName: "book.md")
        #expect(book.format == .markdown)
        #expect(book.chapters.count == 3)
        #expect(book.chapters[0].title == "前言")
        #expect(book.chapters[1].title == "第一章")
        #expect(book.chapters[2].title == "小节")
    }

    @Test func singleLineFallbackBecomesParagraphs() {
        let paragraphs = LocalBookImporter.splitParagraphs(["一", "二", "三"])
        #expect(paragraphs == ["一", "二", "三"])
    }

    @Test func longLineIsNotHeading() {
        let line = "第1章 " + String(repeating: "很", count: 60)
        #expect(LocalBookImporter.headingTitle(for: line, format: .txt) == nil)
        #expect(LocalBookImporter.headingTitle(for: "第十二回 大结局", format: .txt) == "第十二回 大结局")
        #expect(LocalBookImporter.headingTitle(for: "这是正文第一句。", format: .txt) == nil)
    }

    @Test func decodesGB18030() throws {
        let gbRaw = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        let encoding = String.Encoding(rawValue: gbRaw)
        let data = try #require("第一章 中文".data(using: encoding))
        #expect(LocalBookImporter.decodeText(data) == "第一章 中文")
    }

    @Test func emptyInputThrows() {
        #expect(throws: BookImportError.empty) {
            try LocalBookImporter.importBook(data: bytes("   \n "), fileName: "x.txt")
        }

    }

    @Test func phaseTerminalFlags() {
        #expect(TogetherPhase.failed("x").isTerminal)
        #expect(TogetherPhase.dismissed.isTerminal)
        #expect(TogetherPhase.connected.isConnected)
        #expect(!TogetherPhase.connecting.isConnected)
    }
}

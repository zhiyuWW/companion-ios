import Foundation

/// 你画我猜快照（draw_guess.py:206-230 snapshot + provider.py:435-451）。
public struct NativeDrawGuessState: Decodable, Sendable, Equatable {
    public let type: String?
    public let difficulty: String?
    /// web_action 传 include_strokes=true，故抽屉一方能看到全量笔迹。
    public let strokes: [NativeDrawStroke]?
    public let revision: Int?
    public let guesses: [NativeDrawGuessEntry]?
    public let guessCount: Int?
    public let maxGuesses: Int?
    public let processing: Bool?
    public let finished: Bool?
    public let solved: Bool?
    public let timedOut: Bool?
    /// 超时是服务端惰性结算：只有 /state 被轮询时才翻成 finished（provider.py:1754-1769）。
    public let remainingSeconds: Int?
    public let paused: Bool?
    /// 仅 finished 或 viewer 为 drawer 时出现。
    public let answer: String?
    public let viewerRole: String?
    public let strokeCount: Int?
    public let hasDrawing: Bool?

    enum CodingKeys: String, CodingKey {
        case type, difficulty, strokes, revision, guesses, processing, finished, solved, paused, answer
        case guessCount = "guess_count"
        case maxGuesses = "max_guesses"
        case timedOut = "timed_out"
        case remainingSeconds = "remaining_seconds"
        case viewerRole = "viewer_role"
        case strokeCount = "stroke_count"
        case hasDrawing = "has_drawing"
    }

    /// 是否画者（网页按 ticket role 区分；drawer 可 strokes/undo/clear/bot_guess）。
    public var isDrawer: Bool { viewerRole == "drawer" }
}

/// 一笔：{color:"#rrggbb", width:1..32, points:[[x,y],...]}，坐标为 0..1 归一化
/// （draw_guess.py:17-60 normalize_strokes；native.js:594-613 按画布尺寸放大后绘制）。
public struct NativeDrawStroke: Codable, Sendable, Equatable {
    public let color: String
    public let width: Double
    public let points: [[Double]]

    public init(color: String = "#202522", width: Double = 4, points: [[Double]]) {
        self.color = color
        self.width = width
        self.points = points
    }

    enum CodingKeys: String, CodingKey { case color, width, points }
}

public struct NativeDrawGuessEntry: Decodable, Sendable, Equatable {
    public let guess: String?
    public let correct: Bool?

    enum CodingKeys: String, CodingKey { case guess, correct }
}

public extension NativeGame {
    var drawGuess: NativeDrawGuessState? { decodedState(NativeDrawGuessState.self) }
}

/// strokes 请求体：精确键集 {action,strokes}（provider.py:1885-1891）。
struct NativeDrawStrokesRequest: Encodable, Sendable {
    let action = "strokes"
    let strokes: [NativeDrawStroke]

    enum CodingKeys: String, CodingKey { case action, strokes }
}

/// guess 请求体：{action,guess}，guess <= 80 字符（provider.py:1900-1904）。
struct NativeDrawGuessRequest: Encodable, Sendable {
    let action = "guess"
    let guess: String

    enum CodingKeys: String, CodingKey { case action, guess }
}

/// bot_guess 请求体：{action,image_data_url}，<= 700000 字符（provider.py:1892-1899）。
struct NativeDrawBotGuessRequest: Encodable, Sendable {
    let action = "bot_guess"
    let imageDataUrl: String

    enum CodingKeys: String, CodingKey {
        case action
        case imageDataUrl = "image_data_url"
    }
}

/// undo / clear / give_up 请求体：只有 action。
struct NativeDrawSimpleRequest: Encodable, Sendable {
    let action: String
}

public extension NativeGameClient {
    /// 提交整份画布（仅抽屉角色；服务端会做归一化与上限校验）。
    func drawStrokes(_ strokes: [NativeDrawStroke]) async throws -> NativeGameSnapshot {
        let body = try JSONEncoder().encode(NativeDrawStrokesRequest(strokes: strokes))
        return try await sendSnapshot(method: "POST", path: actionPath, body: body)
    }

    /// 撤销最后一笔（仅抽屉）。
    func drawUndo() async throws -> NativeGameSnapshot {
        try await sendSnapshot(method: "POST", path: actionPath, body: JSONEncoder().encode(NativeDrawSimpleRequest(action: "undo")))
    }

    /// 清空画布（仅抽屉）。
    func drawClear() async throws -> NativeGameSnapshot {
        try await sendSnapshot(method: "POST", path: actionPath, body: JSONEncoder().encode(NativeDrawSimpleRequest(action: "clear")))
    }

    /// 让 Bot 猜整张画（仅抽屉；image_data_url 是 data:image/...;base64, 前缀的字符串）。
    func drawBotGuess(imageDataUrl: String) async throws -> NativeGameSnapshot {
        guard !imageDataUrl.isEmpty, imageDataUrl.count <= 700_000 else {
            throw NativeGameError(code: "invalid_game_arguments", httpStatus: 400)
        }
        let body = try JSONEncoder().encode(NativeDrawBotGuessRequest(imageDataUrl: imageDataUrl))
        return try await sendSnapshot(method: "POST", path: actionPath, body: body)
    }

    /// 提交猜测（仅猜者；<= 80 字符，provider.py:1900-1904）。
    func drawGuessAttempt(_ guess: String) async throws -> NativeGameSnapshot {
        let trimmed = guess.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else {
            throw NativeGameError(code: "invalid_game_arguments", httpStatus: 400)
        }
        let body = try JSONEncoder().encode(NativeDrawGuessRequest(guess: trimmed))
        return try await sendSnapshot(method: "POST", path: actionPath, body: body)
    }

    /// 放弃本局（任意角色）。
    func drawGiveUp() async throws -> NativeGameSnapshot {
        try await sendSnapshot(method: "POST", path: actionPath, body: JSONEncoder().encode(NativeDrawSimpleRequest(action: "give_up")))
    }
}

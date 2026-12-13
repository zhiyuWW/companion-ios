import Foundation

/// 对局手记的用户可见文案（M41 App 层接线）。
///
/// 铁律：草稿只落本机、0 网络（`GameDiaryDraft.requiresNetworkSync == false`），
/// 文案**不得**出现「已同步 / 已上传 / 已发送到服务端」这类表述。
public enum GameDiaryCopy {
    public static let saveButtonTitle = "存为手记草稿"
    public static let savedNotice = "已保存在本机，不会上传。"
    public static let libraryTitle = "手记草稿"
    public static let libraryEntryTitle = "手记草稿"
    public static let emptyLibraryText = "还没有对局手记。玩完一局后点「存为手记草稿」就会出现在这里。"
    public static let localOnlyBadge = "仅本机"
    public static let detailFooter = "这份手记只保存在这台设备上，不会发送到服务端。"
    /// 测试用禁词表：任何新增文案都不得包含（防止回归成「已同步」话术）。
    public static let forbiddenMarketingPhrases = ["已同步", "已上传", "已发送到服务端"]
}

public extension GameDiaryOutcome {
    /// 服务端结构化终局文本 → 终局枚举；未识别返回 nil（不臆测胜负）。
    static func fromOutcomeText(_ text: String?) -> GameDiaryOutcome? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        if t.contains("平") || t.contains("和棋") { return .draw }
        if t.contains("你赢") || t.contains("你获胜") || t.contains("合作猜中") || t.contains("你解开") || t.contains("解答成功") {
            return .win
        }
        if t.contains("对方赢") || t.contains("你输") { return .loss }
        return nil
    }
}

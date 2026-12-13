import Foundation

/// 社区准则与内容规范（App Store Guideline 1.2 的「使用前同意」前置）。
///
/// 文案口径（不得改写）：陪伴内容是**模型生成**的、可能出错；举报与屏蔽都**只在本机生效**；
/// 服务端没有举报/屏蔽端点，**未接入服务端审核**。不得出现「已上报/已提交给平台」类表述。
public enum CommunityGuidelines {
    /// 准则版本；内容改动必须同步升版本，已是旧版本的用户需要重新同意。
    public static let version = "2026-12-10"

    /// 准则标题（入口与页标题共用）。
    public static let title = "社区准则与内容规范"

    /// 同意按钮标题。
    public static let acceptanceTitle = "我已阅读并同意《社区准则与内容规范》"

    /// 未同意时的前置说明（配对页置于提交按钮附近）。
    public static let acceptanceRequiredNote = "同意社区准则后才能进入配对与主流程。"

    /// 同意后的确认文案。
    public static let acceptedNote = "已同意社区准则与内容规范"

    /// 本机处理的统一口径（AboutView / 举报回执 / 报告共用）。
    public static let acknowledgement = "本机处理，未接入服务端审核"

    /// 准则条目（逐条可判真假，不写空泛承诺）。
    public static let items: [String] = [
        "陪伴内容由模型生成，可能出错、过时或与事实不符；重要信息请自行核实。",
        "请勿发布或索取违法、色情、暴力、仇恨、骚扰与诈骗内容。",
        "举报入口在会话/通话界面与地图子面板中；举报只写入本机记录（未接入服务端审核），不会提交给平台、机构或人工审核。",
        "屏蔽只在本机隐藏该用户的内容与通知，不通知服务端，也不是封禁账号。",
        "不同意本准则时无法进入配对与主流程；可随时在「关于」页查看完整的治理方式与当前本机状态。"
    ]

    /// 是否已同意当前版本：只有「非空且与 version 完全一致」的历史版本算已同意（旧版本需重新同意）。
    public static func isAccepted(storedVersion: String?) -> Bool {
        guard let raw = storedVersion else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed == version
    }
}

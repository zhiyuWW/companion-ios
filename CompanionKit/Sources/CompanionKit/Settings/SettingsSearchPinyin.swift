import Foundation

// MARK: - M20 设置搜索拼音层 + 大白话同义簇（D7 复刻 Android CompanionPinyinTable + CompanionSearchEngine L2/L3）
//
// 取证（只读参考仓 /tmp/companion_android）：
// - 拼音 profile 生成：CompanionPinyinTable.kt:198-283（full/initials 变体、maxVariants=8 截断）
// - 混合 Hanzi+拼音匹配：CompanionPinyinTable.kt:291-360（DFS、160 预算、首字母前置重叠）
// - 打分权重与提前返回阈值：CompanionSearchEngine.kt:210-318（2a/2b/2c/2d + L3 clusters）
// - 大白话同义簇数据：CompanionSearchEngine.kt:403-434（13 簇，双向展开、token 长度 <2 不展开）
//
// 覆盖口径（如实）：拼音字表只覆盖 SettingsSearchIndex 条目文本里真实出现的 623 个汉字，
// 不是全字库；索引新增条目若引入表外汉字，对应字无拼音（full/initials 变体跳过该字），测试会报出。

/// 一段文本的拼音化表示（对齐 Android PinyinProfile）。
public struct SettingsPinyinProfile: Sendable {
    /// 参与拼音化的字符（汉字或 ASCII 字母/数字），保留原始 Character 下标。
    public struct CharToken: Sendable, Equatable {
        public let originalIndex: Int
        public let character: Character
        public let isHanzi: Bool
        public let readings: [String]
    }

    public let tokens: [CharToken]
    public let fullVariants: [String]
    public let initialsVariants: [String]
}

/// 内置拼音小字表（纯 Foundation、零第三方依赖）。
public enum SettingsPinyinTable {
    /// 便捷别名（嵌套类型在私有方法签名里使用）。
    private typealias CharToken = SettingsPinyinProfile.CharToken

    /// 字表惰性构建（首次查询才解析字符串，冷启动零成本，对齐 Android lazy）。
    static let charToReadings: [Character: [String]] = buildTable()

    /// 已索引汉字数（覆盖口径测试用）。
    public static var indexedCharCount: Int { charToReadings.count }

    public static func readings(of character: Character) -> [String] {
        charToReadings[character] ?? []
    }

    public static func primaryReading(of character: Character) -> String? {
        charToReadings[character]?.first
    }

    private static func buildTable() -> [Character: [String]] {
        var table: [Character: [String]] = [:]
        for group in SettingsPinyinTableData.syllableGroups.split(separator: "|") {
            guard let colon = group.firstIndex(of: ":") else { continue }
            let syllable = String(group[group.startIndex..<colon])
            let readings: [String]
            switch syllable {
            case "lv": readings = ["lv", "lu"]
            case "nv": readings = ["nv", "nu"]
            case "lve": readings = ["lve", "lue"]
            case "nve": readings = ["nve", "nue"]
            default: readings = [syllable]
            }
            for character in group[group.index(after: colon)...] where table[character] == nil {
                table[character] = readings
            }
        }
        for (character, readings) in SettingsPinyinTableData.polyphones {
            table[character] = readings
        }
        return table
    }

    /// 生成 full-pinyin / initials 变体（对齐 CompanionPinyinTable.kt:198-283）。
    /// - Parameters:
    ///   - rawText: 原始文本（会逐字符归一化：全角→半角、ü→v、小写）。
    ///   - maxVariants: 多音字组合上限（Android 标题 8、副标题 4）。
    public static func profile(for rawText: String, maxVariants: Int = 8) -> SettingsPinyinProfile {
        guard !rawText.isEmpty else { return SettingsPinyinProfile(tokens: [], fullVariants: [], initialsVariants: []) }
        var tokens: [CharToken] = []
        for (index, character) in rawText.enumerated() {
            let normalized = SettingsSearchNormalizer.normalize(String(character))
            guard let folded = normalized.first else { continue }
            if let readings = charToReadings[folded] {
                tokens.append(CharToken(originalIndex: index, character: folded, isHanzi: true, readings: readings))
            } else if folded.isLetter || folded.isNumber {
                tokens.append(CharToken(originalIndex: index, character: folded, isHanzi: false, readings: [String(folded)]))
            }
        }
        guard !tokens.isEmpty else { return SettingsPinyinProfile(tokens: [], fullVariants: [], initialsVariants: []) }

        var fullAcc: [String] = [""]
        var initialsAcc: [String] = [""]
        for token in tokens {
            if token.isHanzi {
                let readings = token.readings
                if readings.count == 1 || fullAcc.count >= maxVariants {
                    let primary = readings[0]
                    fullAcc = fullAcc.map { $0 + primary }
                } else {
                    var next: [String] = []
                    outer: for prefix in fullAcc {
                        for reading in readings {
                            if next.count >= maxVariants { break outer }
                            next.append(prefix + reading)
                        }
                    }
                    fullAcc = next
                }
                let initials = readings.count == 1 ? [String(readings[0].first!)] : Array(Set(readings.map { String($0.first!) })).sorted()
                if initials.count == 1 || initialsAcc.count >= maxVariants {
                    let initial = initials[0]
                    initialsAcc = initialsAcc.map { $0 + initial }
                } else {
                    var next: [String] = []
                    outer: for prefix in initialsAcc {
                        for initial in initials {
                            if next.count >= maxVariants { break outer }
                            next.append(prefix + initial)
                        }
                    }
                    initialsAcc = next
                }
            } else {
                let character = String(token.character)
                fullAcc = fullAcc.map { $0 + character }
                initialsAcc = initialsAcc.map { $0 + character }
            }
        }
        return SettingsPinyinProfile(
            tokens: tokens,
            fullVariants: Array(Set(fullAcc)).sorted(),
            initialsVariants: Array(Set(initialsAcc)).sorted()
        )
    }

    /// 混合匹配：目标文本每个 token 可被「原字符 / 完整拼音 / 拼音前缀（查询尾部）/ 单首字母」消费。
    /// 返回命中跨度（原始 Character 下标），无命中返回 nil（对齐 CompanionPinyinTable.kt:291-360）。
    public static func matchHybridSpan(_ profile: SettingsPinyinProfile, _ query: String) -> Range<Int>? {
        let tokens = profile.tokens
        guard !tokens.isEmpty, !query.isEmpty else { return nil }
        let queryCharacters = Array(query)
        for start in 0..<tokens.count {
            var budget = 160
            if let end = matchFromToken(tokens, start, queryCharacters, 0, &budget) {
                return tokens[start].originalIndex..<(tokens[end].originalIndex + 1)
            }
        }
        return nil
    }

    private static func matchFromToken(
        _ tokens: [CharToken],
        _ tokenIndex: Int,
        _ query: [Character],
        _ queryPosition: Int,
        _ budget: inout Int
    ) -> Int? {
        if queryPosition == query.count { return tokenIndex - 1 }
        if tokenIndex >= tokens.count { return nil }
        if budget <= 0 { return nil }
        budget -= 1
        let token = tokens[tokenIndex]
        let remaining = query.count - queryPosition

        // 1. 原字符直接匹配（汉字与 ASCII 数字/字母）
        if query[queryPosition] == token.character,
           let result = matchFromToken(tokens, tokenIndex + 1, query, queryPosition + 1, &budget) {
            return result
        }

        // 2. 汉字：完整拼音 / 拼音前缀 / 单首字母
        guard token.isHanzi else { return nil }
        let queryCharacter = query[queryPosition]
        guard queryCharacter.isASCII, queryCharacter.isLowercase, queryCharacter.isLetter else { return nil }
        for reading in token.readings {
            guard reading.first == queryCharacter else { continue }
            let readingCharacters = Array(reading)
            // 2a. 完整音节
            if remaining >= readingCharacters.count,
               Array(query[queryPosition..<(queryPosition + readingCharacters.count)]) == readingCharacters {
                if let result = matchFromToken(tokens, tokenIndex + 1, query, queryPosition + readingCharacters.count, &budget) {
                    return result
                }
            }
            // 2b. 查询尾部是音节前缀
            if remaining < readingCharacters.count,
               Array(readingCharacters.prefix(remaining)) == Array(query[queryPosition...]) {
                return tokenIndex
            }
            // 2c. 单首字母（允许 IME 首字母与其汉字重叠，如 "mb玻璃" → "毛玻璃"）
            if readingCharacters.count > 1 {
                if queryPosition + 1 < query.count, query[queryPosition + 1] == token.character,
                   let result = matchFromToken(tokens, tokenIndex + 1, query, queryPosition + 2, &budget) {
                    return result
                }
                if let result = matchFromToken(tokens, tokenIndex + 1, query, queryPosition + 1, &budget) {
                    return result
                }
            }
        }
        return nil
    }
}

/// 大白话同义簇（对齐 Android COLLOQUIAL_CLUSTERS，CompanionSearchEngine.kt:403-434）。
public enum SettingsColloquialClusters {
    /// 13 簇逐条照搬（含词条顺序），簇内双向展开。
    static let clusters: [[String]] = [
        ["耗电", "掉电", "费电", "续航", "发烫", "发热", "省电", "杀后台", "断连", "收不到消息", "后台", "保活", "常驻", "电池", "电量"],
        ["毛玻璃", "磨砂", "透明", "半透明", "通透", "换肤", "皮肤", "主题", "配色", "颜色", "深色", "夜间模式", "暗黑", "浅色", "外观", "染色", "色板"],
        ["外卖", "美团", "饿了么", "奶茶", "咖啡", "瑞幸", "霸王茶姬", "喜茶", "星巴克", "取餐码", "快递", "菜鸟", "顺丰", "取件码", "高铁", "12306", "机票", "航班", "打车", "滴滴", "导航"],
        ["隐身", "不看位置", "关闭定位", "暂停位置", "不想被看到", "隐私", "隐藏应用", "悄悄", "清空位置", "删位置"],
        ["扫码", "扫一扫", "二维码", "令牌", "token", "连不上", "断线", "重连", "配对", "换电脑", "换手机", "连接", "诊断", "修复", "局域网", "ip", "地址"],
        ["图标", "桌面图标", "换图标", "小组件", "插件", "widget", "桌面卡片", "壁纸", "背景图", "头像"],
        ["步数", "计步", "走路", "睡眠", "睡觉", "心率", "心跳", "血压", "跑步", "运动", "健身", "健康"],
        ["改名", "昵称", "称呼", "叫什么", "备注", "手记", "日记", "笔记本", "纪念日", "倒数日"],
        ["清缓存", "清理", "重置", "恢复默认", "太卡", "更新", "新版本", "版本", "升级", "关于", "开源"],
        ["听歌", "音乐", "播客", "小宇宙", "通话", "语音", "视频", "看片", "观影", "电影", "降音", "看书", "读书", "小说", "电子书", "护眼", "翻页", "滚屏", "字号", "排版"],
        ["微信", "wx", "qq", "短信", "验证码", "银行", "支付宝", "邮箱", "邮件", "通知", "权限", "白名单"],
        ["游戏", "小游戏", "下棋", "棋", "对弈", "桌游", "派对", "娱乐", "开黑", "五子棋", "象棋", "海龟汤", "你画我猜", "真心话"],
        ["地图", "纠偏", "偏移", "坐标系", "定位偏移", "室内空间", "双城"],
    ]

    /// 词 → 同簇其它词（归一化 compact 后）；token 长度 <2 不展开（对齐 expandColloquialCluster）。
    static let peersByTerm: [String: [String]] = {
        var map: [String: [String]] = [:]
        for cluster in clusters {
            let normalized = cluster.map(SettingsSearchNormalizer.compact).filter { !$0.isEmpty }
            for term in normalized {
                var bucket = map[term] ?? []
                for peer in normalized where !bucket.contains(peer) { bucket.append(peer) }
                map[term] = bucket
            }
        }
        return map
    }()

    /// 返回与归一化查询词同簇的其它词（不含自身）；少于 2 个字符返回空。
    public static func peers(of normalizedToken: String) -> [String] {
        guard normalizedToken.count >= 2 else { return [] }
        return (peersByTerm[normalizedToken] ?? []).filter { $0 != normalizedToken }
    }

    /// 簇总数（覆盖口径测试用）。
    public static var clusterCount: Int { clusters.count }
}

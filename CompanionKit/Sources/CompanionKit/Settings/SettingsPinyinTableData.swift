// 拼音小字表：仅覆盖 SettingsSearchIndex 条目文本（标题/关键词/分区/副标题）中真实出现的汉字。
// 数据来源：/tmp/companion_android app/src/main/java/com/companion/space/core/search/CompanionPinyinTable.kt
//   SYLLABLE_GROUPS（:16-77）+ POLYPHONE_OVERRIDES（:80-137），按「索引里出现的汉字」过滤；
//   多音字保留上游读音顺序（首读音优先）。上游表缺 2 个索引用字（昵/驿），按普通话读音补在 polyphones。
// 覆盖率口径（如实）：623 个索引汉字全表覆盖，非全字库（上游 3,800+ 字被裁剪到 623）。生成脚本不留仓库，重跑见 docs/02。
enum SettingsPinyinTableData {
    /// 单音字：syllable:chars|...，只含索引里真实出现的汉字。
    static let syllableGroups: String =
        "yi:一义以已异意易移臆议驿|" +
        "ding:丁叮定钉|" +
        "san:三|" +
        "shang:上|" +
        "xia:下|" +
        "bu:不步部|" +
        "yu:与于域宇雨预|" +
        "zhuan:专|" +
        "qie:且切茄|" +
        "dong:东动咚|" +
        "liang:两亮量|" +
        "ge:个各歌|" +
        "zhong:中钟|" +
        "feng:丰风|" +
        "lin:临|" +
        "wei:为伪位味围微未维|" +
        "zhu:主住注猪逐驻|" +
        "ju:举具局据矩|" +
        "me:么|" +
        "xi:习喜息熄细|" +
        "shu:书|" +
        "mai:买卖麦|" +
        "liao:了聊|" +
        "shi:事使失始实室市式时是示视试释|" +
        "er:二儿耳|" +
        "yun:云运|" +
        "xiang:享像相箱详项香|" +
        "jing:京净景精警静|" +
        "jin:今|" +
        "cang:仓|" +
        "fu:付副复服肤|" +
        "ling:令另灵零|" +
        "jian:件健剪检监简见键间|" +
        "ren:任认|" +
        "you:优有由邮|" +
        "huo:伙活火|" +
        "hui:会回恢|" +
        "ban:伴半板版班|" +
        "di:低底滴迪递|" +
        "ti:体踢题|" +
        "zuo:作坐昨|" +
        "gong:供公共功工|" +
        "bao:保包宝报暴|" +
        "xin:信心新|" +
        "xiu:修|" +
        "jia:假加家|" +
        "pian:偏片|" +
        "ke:克可客|" +
        "mian:免眠面|" +
        "ru:入如|" +
        "quan:全权|" +
        "guan:关官管观|" +
        "nei:内|" +
        "kuang:况|" +
        "zhun:准|" +
        "chu:出触除|" +
        "ji:击即姬机极级计记迹集|" +
        "fen:分氛|" +
        "ze:则择|" +
        "dao:到导|" +
        "zhi:制只址志指支智植知纸置致质|" +
        "shua:刷|" +
        "qian:前浅|" +
        "li:力理璃离立粒|" +
        "wu:务勿屋无误|" +
        "hua:化华画话|" +
        "qu:区去取|" +
        "sheng:升生|" +
        "xie:协携谢|" +
        "ting:厅听|" +
        "ya:压牙|" +
        "yuan:原源|" +
        "fan:反番范返饭|" +
        "fa:发|" +
        "kou:口|" +
        "jiao:叫胶|" +
        "tai:台太态|" +
        "hao:号耗|" +
        "si:司斯私|" +
        "chi:吃池|" +
        "tong:同统通|" +
        "ming:名命明|" +
        "hou:后|" +
        "fou:否|" +
        "han:含|" +
        "qi:启器期气起骑齐|" +
        "chao:吵抄|" +
        "hu:呼护糊|" +
        "ka:咖|" +
        "pin:品频|" +
        "ha:哈|" +
        "chang:唱常|" +
        "fei:啡费飞|" +
        "luo:啰络|" +
        "nang:囊|" +
        "tuan:团|" +
        "gu:固故|" +
        "tu:图|" +
        "zai:在载|" +
        "cheng:城称程诚|" +
        "mo:墨磨默|" +
        "bi:壁蔽闭|" +
        "bei:备背|" +
        "wai:外|" +
        "duo:多|" +
        "ye:夜页|" +
        "da:大打答达|" +
        "tian:天添|" +
        "tou:头透|" +
        "zou:奏走|" +
        "tao:套淘|" +
        "nai:奶|" +
        "mei:媒枚玫美|" +
        "zi:子字自|" +
        "cun:存|" +
        "xue:学雪|" +
        "shou:守手授收首|" +
        "an:安暗案|" +
        "wan:完晚|" +
        "zhou:宙昼|" +
        "mi:密米|" +
        "dui:对队|" +
        "she:射设|" +
        "xiao:小效消销|" +
        "ceng:层|" +
        "zhan:展站|" +
        "ba:巴霸|" +
        "gan:干感|" +
        "ping:平|" +
        "bing:并|" +
        "xing:幸星醒|" +
        "chuang:床窗|" +
        "ku:库|" +
        "ying:应影映硬|" +
        "dian:店点电|" +
        "kang:康|" +
        "kai:开|" +
        "yin:引银隐音饮|" +
        "qiang:强|" +
        "gui:归瑰规|" +
        "dang:当档|" +
        "lu:录路|" +
        "cai:彩菜裁采|" +
        "de:德|" +
        "mang:忙|" +
        "kuai:快|" +
        "zong:总纵|" +
        "qing:情清|" +
        "suo:所索锁|" +
        "sao:扫|" +
        "rao:扰|" +
        "la:拉|" +
        "zhao:招照|" +
        "ni:拟昵|" +
        "zhen:振真诊阵震|" +
        "lao:捞|" +
        "huan:换缓|" +
        "jie:捷接节|" +
        "diao:掉|" +
        "pai:排牌|" +
        "tui:推退|" +
        "cha:插查茶|" +
        "bo:搏播玻|" +
        "sou:搜|" +
        "cao:操曹|" +
        "gai:改该|" +
        "fang:放方防|" +
        "zheng:政整正证|" +
        "min:敏|" +
        "wen:文|" +
        "duan:断段短端锻|" +
        "ri:日|" +
        "jiu:旧纠酒|" +
        "zao:早造|" +
        "xian:显线限鲜|" +
        "zan:暂|" +
        "geng:更|" +
        "zui:最|" +
        "ben:本|" +
        "sha:杀砂|" +
        "tiao:条跳|" +
        "lai:来|" +
        "mou:某|" +
        "ran:染|" +
        "biao:标|" +
        "lan:栏蓝览|" +
        "zhuo:桌|" +
        "heng:横|" +
        "ci:次|" +
        "mao:毛猫锚|" +
        "yan:沿演眼颜验|" +
        "ce:测策|" +
        "hai:海|" +
        "dan:淡|" +
        "shen:深身|" +
        "gun:滚|" +
        "deng:灯登等|" +
        "lian:炼联连链|" +
        "tang:烫|" +
        "re:热|" +
        "ao:熬|" +
        "te:特|" +
        "zhuang:状装|" +
        "du:独读|" +
        "wang:王网|" +
        "rui:瑞|" +
        "yong:用|" +
        "liu:留|" +
        "bai:白百|" +
        "pi:皮|" +
        "he:盒荷|" +
        "mu:目|" +
        "kan:看|" +
        "shui:睡|" +
        "ma:码马|" +
        "piao:票|" +
        "zu:租组|" +
        "kong:空|" +
        "yue:约|" +
        "chun:纯|" +
        "bang:绑|" +
        "zhui:缀|" +
        "que:缺|" +
        "yao:耀|" +
        "neng:能|" +
        "nao:脑闹|" +
        "tuo:脱|" +
        "teng:腾|" +
        "hang:航|" +
        "se:色|" +
        "ruo:若|" +
        "rong:荣|" +
        "xu:虚许|" +
        "guo:裹过|" +
        "xun:讯|" +
        "zhang:账障|" +
        "pao:跑|" +
        "che:车|" +
        "ruan:软|" +
        "song:送|" +
        "xuan:选|" +
        "zhe:遮|" +
        "pei:配陪|" +
        "tie:铁|" +
        "shan:闪|" +
        "sui:随|" +
        "shun:顺|" +
        "can:餐|" +
        "e:饿|" +
        "kui:馈|" +
        "gao:高|" +
        "niao:鸟|" +
        ""

    /// 多音字（含上游表缺的 昵/驿）。
    static let polyphones: [Character: [String]] = [
        "乐": ["yue", "le"],
        "什": ["shen", "shi"],
        "似": ["si", "shi"],
        "单": ["dan", "shan"],
        "卡": ["ka", "qia"],
        "哪": ["na", "nei"],
        "地": ["di", "de"],
        "宿": ["su", "xiu"],
        "屏": ["ping", "bing"],
        "度": ["du", "duo"],
        "弹": ["tan", "dan"],
        "得": ["de", "dei"],
        "提": ["ti", "di"],
        "数": ["shu", "shuo"],
        "旅": ["lv", "lu"],
        "模": ["mo", "mu"],
        "没": ["mei", "mo"],
        "率": ["lv", "lu", "shuai"],
        "的": ["de", "di"],
        "省": ["sheng", "xing"],
        "系": ["xi", "ji"],
        "脉": ["mai", "mo"],
        "薄": ["bo", "bao"],
        "藏": ["cang", "zang"],
        "血": ["xue", "xie"],
        "行": ["xing", "hang"],
        "觉": ["jue", "jiao"],
        "解": ["jie", "xie"],
        "说": ["shuo", "shui"],
        "调": ["tiao", "diao"],
        "重": ["chong", "zhong"],
        "长": ["chang", "zhang"],
        "露": ["lu", "lou"],
    ]
}

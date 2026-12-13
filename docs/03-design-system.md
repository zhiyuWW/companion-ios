---
title: 03 设计系统（Android → iOS）
status: active
owner: UI 负责人
last_reviewed: 2026-12-10
related:
  - README.md
  - 01-architecture.md
---

# 03 设计系统（Android → iOS）

上游证据：/tmp/companion_android（Kotlin + Compose + M3，MIT，**只读**）。所有数值后标 `file:line`；源码未出现的写「需设计确认」。本文只描述**规范**，不搬实现；SwiftUI 落地约定见 §9。

## 0. 一屏记住

- 29 个语义色槽 × 浅/深 = 唯一真源；7 套色板只换 accent 四槽；第 8 套由头像 OKLCH 动态生成。
- 无自定义字体：SF Pro + PingFang SC，12 档字号（最小 12pt），两档负字距。
- 5 个圆角（**8/12/16/20/24**，M40 对齐上游 beta.3 `BotanicalRadius.kt`；旧值 8/12/18/24/30）+ 三个业务常用值：卡片 22、表 28、胶囊 999。
- 4 条弹簧：0.82/1400、0.78/700、0.68/480、1.0/1500；呼吸 1800ms。
- 对比度自设地板：主文字 11:1（超 AAA）、次文字 6.2:1、三级/强调 4.5:1。

## 1. 设计意图

一句话：**Botanical Warm Paper（暖纸）+ Deep Emerald Slate（深翠暗夜）**——浅色是"米白纸面 + 墨绿文字 + 一条高光纸沿"，深色是"深翠绒面 + 玉色发光"，全部对比度按 **WCAG AA/AAA 之上**自设地板（主文字 11:1）。（BotanicalPalette.kt:12-14、AvatarDynamicThemeEngine.kt:48-56）

## 2. 色彩系统

### 2.1 语义 token（唯一真源：`BotanicalColors`，29 槽）

定义 BotanicalPalette.kt:17-48；值 :94-122（浅）/ :63-91（深）。**iOS 不得自增同义色**。

| Token | Light | Dark | 语义/用法 |
|---|---|---|---|
| background | `#F6F8F5` :94 | `#0C1613` :63 | 页面底 |
| backgroundAccent | `#EDF3EE` :95 | `#10221C` :64 | 底纹分区 |
| surface | `#EEF3EE` :96 | `#13241E` :65 | 二级面（比 background 更深，反 M3 惯例）|
| surfaceElevated | `#F5F8F5` :97 | `#192E27` :66 | 浮起面 |
| frostedCard | `#FFFFFF` :98 | `#152822` :67 | 卡片填充（默认不透明）|
| frostedCardStrong | `#FFFFFF` :99 | `#193028` :68 | 底表/强强调卡 |
| hairlineRim | `#E3EAE4` :100 | `#28463B` :69 | 1dp 描边 |
| specularRimTop | `#FFFFFF` :101 | `#396152` :70 | 顶部高光沿 |
| textPrimary | `#1B2821` :102 | `#F5F7F2` :71 | 主文字 |
| textSecondary | `#42554B` :103 | `#C8D8D2` :72 | 次文字 |
| textTertiary | `#5E7166` :104 | `#93ABA1` :73 | 三级/说明 |
| accentPrimary | `#2D6A4F` :105 | `#7FD1A5` :74 | 品牌强调（可换 7 套）|
| accentOnPrimary | `#FFFFFF` :106 | `#092016` :75 | 强调上的字 |
| accentSoft | `#EAF2EC` :107 | `#1B3A2E` :76 | 强调浅底（pill）|
| accentBorder | `#CBE0D3` :108 | `#2D5947` :77 | 强调描边 |
| warmLamp | `#B67B3E` :109 | `#E5BD79` :78 | 暖灯/提醒色（secondary）|
| warmLampSoft | `#FCF6EE` :110 | `#272117` :79 | 暖灯浅底 |
| warmLampBorder | `#EEDCC3` :111 | `#4C3E28` :80 | 暖灯描边 |
| coralAlert | `#B42318` :112 | `#EB8B80` :81 | 错误/紧急（error）|
| coralAlertSoft | `#FDF2F2` :113 | `#2B1A19` :82 | 错误浅底 |
| coralAlertBorder | `#F4CECB` :114 | `#5A312D` :83 | 错误描边 |
| success | `#246A4C` :115 | `#7FD19E` :84 | 成功/在线 |
| navIslandBackground | `#FAFFFFFF`(98%) :116 | `#F513241F`(96%) :85 | 悬浮岛底（含 alpha）|
| navIndicator | `#EAF2EC` :117 | `#213F35` :86 | Tab 选中胶囊 |
| segmentedTrack | `#E9EFEA` :118 | `#13251F` :87 | 分段控件轨道 |
| segmentedActive | `#FFFFFF` :119 | `#213E34` :88 | 分段选中底 |
| switchUncheckedTrack | `#E2E8E4` :120 | `#253B34` :89 | 开关关态轨 |
| switchUncheckedBorder | `#C4CFC7` :121 | `#3F5B51` :90 | 开关关态描边 |
| switchThumb | `#FFFFFF` :122 | `#F5F7F2` :91 | 开关滑块 |

### 2.2 七套自然色板（BotanicalPalette.kt:190-261）

替换的是 accentPrimary / accentOnPrimary / accentSoft / accentBorder 四槽，其余 25 槽不变（:267-307）。

| Preset | 名称（PrivacySettings.kt:16-22） | L.primary | D.primary | L.soft / D.soft | L.onPrimary / D.onPrimary | L.border / D.border |
|---|---|---|---|---|---|---|
| BOTANICAL_JADE | 极光薄荷（默认） | `#2D6A4F` :192（:105） | `#7FD1A5` :196（:74） | `#EAF2EC` :194（:107）/ `#1B3A2E` :198（:76） | `#FFFFFF` :193（:106）/ `#092016` :197（:75） | `#CBE0D3` :195（:108）/ `#2D5947` :199（:77） |
| DEEP_SEA_BLUE | 深海静蓝 | `#1F5B8C` :202 | `#82C4F8` :206 | `#EAF2FA` / `#162D42` | `#FFFFFF` :203 / `#0A1F33` :207 | `#C5DBEE` :205 / `#284D6E` :209 |
| DUSK_ROSE | 暮色玫瑰 | `#9F3D5E` :212 | `#F2A1BA` :216 | `#FAEDF2` / `#381E28` | `#FFFFFF` :213 / `#330F1B` :217 | `#EBCAD6` :215 / `#5D3143` :219 |
| SUNSET_CORAL | 日落珊瑚 | `#B34D2E` :222 | `#F5A989` :226 | `#FCF0EB` / `#3A2218` | `#FFFFFF` :223 / `#33150A` :227 | `#F0D2C5` :225 / `#633B2A` :229 |
| FOREST_TEAL | 森林青绿 | `#1C6B66` :232 | `#76D6CE` :236 | `#E8F4F2` / `#153634` | `#FFFFFF` :233 / `#082422` :237 | `#C1E0DC` :235 / `#265A56` :239 |
| MIST_LILAC | 雾紫丁香 | `#654EA3` :242 | `#C4B0F7` :246 | `#F2EEFA` / `#2B2242` | `#FFFFFF` :243 / `#20143A` :247 | `#D8CEEE` :245 / `#49396E` :249 |
| MOONLIGHT_SILVER | 月光银灰 | `#455360` :252 | `#C4D1DC` :256 | `#EDF1F4` / `#222B33` | `#FFFFFF` :253 / `#161D24` :257 | `#CFD8DF` :255 / `#3C4B58` :259 |

> M24：8 槽全部是上游字面量、**无任何推导**；iOS `CompanionThemeEngine.staticPalette(theme:isDark:)` 逐字照搬
> （`CompanionTheme.swift` 每槽注释标上游行号），单测 `ThemeTintUnification.Tests.swift` 7 套 × 8 槽逐值钉死。

### 2.3 动态取色（头像驱动）

1. 输入头像 → 降采样到 **96px**、最多采样 **4096 像素**（AvatarDynamicThemeEngine.kt:74-75）。
2. RGB→OKLCH，**36 个色相桶**取众数；彩度 < **0.032** 判为无彩，回落固定色相 **232°**、彩度 **0.022**（:72-79）。
3. 由种子生成整条 accent 四槽并做 WCAG 校准（见 §7 地板值）。
4. 结果缓存：LRU **16 条**（BotanicalTheme.kt:32-37）。
5. 动态色只在 `dynamicAvatarSeedColor != null` 时启用，否则回落所选 preset（BotanicalPalette.kt:327-344）。
6. **优先级只有一个决策点**：上游 `BotanicalPalette.resolveColors(preset, isDark, frostedDepth, dynamicSeedColor)`（:327-344，被 `CompanionSpaceTheme` 在 BotanicalTheme.kt:297-304 调一次）= `if (dynamicSeedColor != null) forDynamicSeed else forPreset`；开关与种子在 `MainActivity.kt:146-147`、`BotanicalTheme.kt:264-267` 决定，**动态（开关开且取到种子）> 所选 preset**。iOS 对应唯一实现 `CompanionThemeEngine.resolve(preference:isDark:)`（:342-349），`ThemePreference.palette` / `RootView` 全局 tint / `ThemeSettingsView` / `DesignTokens` 全部走它，不存在第二条取色链。

### 2.4 Material3 桥接（BotanicalTheme.kt:39-97）

primary=accentPrimary，secondary=warmLamp，tertiary/error=coralAlert，surface=frostedCard，onSurface=textPrimary，surfaceVariant=surfaceElevated(深)/surface(浅)，outline=outlineVariant=hairlineRim。
注意：**surface 系五档在浅色下映射顺序与深色不同**（:86-90 vs :58-62），iOS 不要照抄 M3 语义，直接用 §2.1 token。

### 2.5 SwiftUI 命名映射

| Android | Asset（Asset Catalog 单色组，Any/Dark Appearance） | SwiftUI |
|---|---|---|
| background | `background` | `Brand.background` |
| frostedCard | `frostedCard` | `Brand.frostedCard` |
| hairlineRim | `hairlineRim` | `Brand.hairlineRim` |
| textPrimary | `inkPrimary` | `Brand.inkPrimary` |
| textSecondary | `inkSecondary` | `Brand.inkSecondary` |
| textTertiary | `inkTertiary` | `Brand.inkTertiary` |
| accentPrimary | `accentPrimary` | `Brand.accentPrimary` |
| …其余 22 槽 | 同名 camelCase | `Brand.<token>` |

规则：**一个 token = 一个 Asset，命名与 Kotlin 字段逐字一致**（仅 text* → ink* 一条别名），SwiftUI 访问器集中在 `Brand.swift`，视图层禁止出现 hex。

## 3. 字体与排版

源码**没有任何自定义字体**：全部 `FontFamily.SansSerif`，`res/` 下无 `font/` 目录（BotanicalTheme.kt:102-177；res 目录仅 drawable/drawable-nodpi/mipmap-anydpi-v26/values/values-night/xml）。→ iOS 用 **SF Pro（拉丁）+ PingFang SC（中文）** 系统栈，不内嵌字体。

| Compose 槽 | 字号/行高（sp） | 行高比 | 字重 | 字距 | iOS 对应 |
|---|---|---|---|---|---|
| displaySmall | 28 / 35 | 1.25 | SemiBold | -0.3 | `.title`(28) + tracking -0.3 |
| headlineMedium | 24 / 31 | 1.29 | SemiBold | -0.2 | `.title2`(22) 上浮或 `.system(24)` |
| headlineSmall | 20 / 27 | 1.35 | SemiBold | 0 | `.title3`(20) |
| titleLarge | 18 / 25 | 1.39 | SemiBold | 0 | `.headline`(17) 或 18 |
| titleMedium | 16 / 22 | 1.38 | SemiBold | 0 | `.callout`(16) + semibold |
| titleSmall | 14 / 20 | 1.43 | Medium | 0 | `.subheadline`(15) 或 14 |
| bodyLarge | 15 / 23 | 1.53 | Normal | 0 | `.subheadline`(15) |
| bodyMedium | 14 / 21 | 1.50 | Normal | 0 | `.footnote`(13) 或 14 |
| bodySmall | 13 / 19 | 1.46 | Normal | 0 | `.footnote`(13) |
| labelLarge | 14 / 20 | 1.43 | Medium | 0 | `.subheadline` + medium |
| labelMedium | 12 / 16 | 1.33 | Medium | 0 | `.caption`(12) |
| labelSmall | 12 / 16 | 1.33 | Medium | 0 | `.caption2`(11) 或 12 |

- 最小字号地板 **12sp**（BotanicalTheme.kt:100 注释）。
- 负字距仅 28/24 两档：`-0.3sp`、`-0.2sp`，其余 0（:108、:115）。
- 中英混排：Compose 走系统 fallback，iOS 用 `.font(.system(size:..., weight:...))` 即自动回退 PingFang；**不要**对中文套用 -0.3 tracking（会挤字）。
- Dynamic Type：用 `.custom(_:size:relativeTo:)` 绑定上表 iOS 基准档，见 §7。

## 4. 间距 · 圆角 · 描边 · 阴影 · 材质

**圆角（BotanicalShapes，BotanicalMotion.kt:101-107；M40 起对齐 beta.3 `BotanicalRadius.kt`）**：8 / 12 / 16 / 20 / 24 dp = extraSmall/small/medium/large/extraLarge（旧 8/12/18/24/30 已废）。
实用映射：卡片 **22dp**（GlassCard.kt:31）、普通 pill **999dp**（CompactActionPill.kt:36、PrivacyBadge.kt:43）、分段控件轨道 **16dp** / 选中块 **12dp**（CompanionSegmentedBar.kt:67-68）、底部表 **28dp**（CompanionBottomSheet.kt:39）、Tab 胶囊 **22dp**（FloatingNavIsland.kt:258）、悬浮岛 **30dp**（:185）。

**描边**：卡片 1dp hairline（GlassCard.kt:42）；悬浮岛 1dp（FloatingNavIsland.kt:227）；顶部高光沿 **0.85dp**（BotanicalGlassSurface.kt:47）；Tab 胶囊高光 **0.75dp**（FloatingNavIsland.kt:266）。

**阴影**：卡片深 3dp / 浅 1.5dp（GlassCard.kt:43）；悬浮岛深 10dp / 浅 5dp（FloatingNavIsland.kt:229）；分段选中深 1dp / 浅 2dp（CompanionSegmentedBar.kt:99）。tonalElevation 一律 0。

**间距**：页面内容 20dp（HomeScreen.kt:696）；卡片内边距 18dp（GlassCard.kt:32）；卡片头到正文 **10dp**（CardHeaderRhythmSpec.HeaderToBodySpacing，CompactActionPill.kt:40）；紧凑 pill 内距 10×5dp、图标 14dp（:34-37）；圆形图标钮 **32dp**/字形 18dp（:38-39）；底部表拖拽条 40×4.5dp（CompanionBottomSheet.kt:40-41）；悬浮岛外距 14dp(4Tab)/12dp(5Tab)、内距 5dp、高 **64dp**、图标 21dp、图标-文字 2dp（FloatingNavIsland.kt:187-188、209、319-321）。

**材质三层**（BotanicalGlassSurface.kt）：
1. **毛玻璃底**：真实模糊仅 API31+，半径 **6–18dp** 随 frostedDepth 线性插值，悬浮岛基础 **10dp**（:44-46、:60-74）。
2. **顶部高光沿**：横向渐变，峰值 alpha 浅 0.80 / 深 0.68；开启磨砂时浅 0.92 / 深 0.76–0.95（:165-170），两端 0→14% 渐入。
3. **玻璃光泽**：竖向渐变 sheen，顶部 alpha 浅 0.20 / 深 0.10，悬浮岛浅 0.30 / 深 0.14（:263-269），0.44 处衰减到 22%。
4. **不透明度模型**：frostedDepth=0 时卡片 1.00，=1 时降到 **0.78**（强卡 0.84，岛 0.78–0.95）（BotanicalPalette.kt:275-282）。iOS 用 `.ultraThinMaterial` 时须保证文字对比度不被材质吃掉。

> 源码**没有**纸纹贴图/噪声 shader（res 无 texture 资源，"暖纸"由色值 + 顶部高光 + sheen 合成）。iOS 若要加 grain，需设计确认（建议 2–3% 噪声，不超）。

## 5. 动效与触觉

### 5.1 弹簧 token（BotanicalMotion.kt:49-70）

| Token | 参数 | 物理近似（iOS） | 用途 |
|---|---|---|---|
| spatialFast | damping 0.82 / stiffness 1400 | `.spring(response:0.17, dampingFraction:0.82)` | 手势跟手、开关、紧凑 pill、Tab 按压 |
| spatialDefault | 0.78 / 700 | `.spring(response:0.24, dampingFraction:0.78)` | 卡片/表/Tab 指示器/页面位移 |
| spatialExpressive | 0.68 / 480 | `.spring(response:0.29, dampingFraction:0.68)` | 取消回弹、hero 入场 |
| effectsDefault | 1.0（无回弹）/ 1500 | `.spring(response:0.16, dampingFraction:1.0)` | 颜色/透明度淡入淡出 |

response 由 `2π/√stiffness` 换算，属工程近似，可微调 ±10%。

### 5.2 时长

呼吸脉冲 **1800ms** 往返，`FastOutSlowIn`（BotanicalMotion.kt:212-228）；距离药丸双呼吸 **2200ms**（DistancePill.kt:58、67）；氛围画布漂移 **12000ms** Linear（BotanicalAtmosphereCanvas.kt:266）；GPS 脉冲 1200ms、状态色 220ms（LiveGpsStatusChip.kt:86、95）。
Tab 选中胶囊：**22dp 圆角、按 slot 宽平移**，`graphicsLayer.translationX` 零重排（FloatingNavIsland.kt:246-268）；按压缩 **0.93**（:284-286）。

### 5.3 页面转场（CompanionNavHost.kt:319-341）

enter/popEnter = `fadeIn(effectsDefault)` + `spatialDefault` 的位移/缩放；exit/popExit = `fadeOut` 同参数。→ iOS：`.transition(.opacity.combined(with: .scale(0.98)))` + `.animation(spatialDefault)`，**进场缩放不超过 0.98**。

### 5.4 侧滑返回（预测式，GPU-only，:43-46、:77-96）

进度 p 经 `1-(1-p)^1.6` 缓出；缩放降幅 ≤ **0.08**；水平位移 ≤ 屏宽 **5.5%**；动态圆角 ≤ **28dp**；透明度降 ≤ **0.10**（下限 0.82）。取消时用 spatialExpressive 弹回。→ iOS 用 `interactivePopGestureRecognizer` 无法改形态，改为自定义 `DragGesture` 时按此曲线。

### 5.5 触觉映射（HapticEmotionEngine.kt:89-118；强度倍率 :61-65）

先按档位乘 scale（SUBTLE **0.45** / STANDARD **0.85**，OFF 直接不触发），再夹到 0.1–1.0（:132）。

| 事件 | Android 原语（强度, 延迟ms） | iOS（Core Haptics / SensoryFeedback） |
|---|---|---|
| TAB_TICK | TICK 0.55 | `UISelectionFeedbackGenerator().selectionChanged()` |
| COMPANION_REPLY | QUICK_RISE 0.7 → TICK 0.5 @45 | `.impact(.soft, 0.7)` + 45ms `.light, 0.5` |
| HOME_ARRIVAL | SLOW_RISE 0.75 → CLICK 0.8 @90 | `.impact(.soft, 0.75)` + 90ms `.medium, 0.8` |
| CALL_CONNECT | CLICK 0.85 → QUICK_RISE 0.75 @60 | `.rigid, 0.85` + 60ms `.soft, 0.75` |
| CALL_END | THUD 0.65 | `.impact(.heavy, 0.65)` |
| MOMENT_SENT | CLICK 0.75 → TICK 0.6 @55 | `.medium, 0.75` + 55ms `.light, 0.6` |
| GENTLE_ALERT | TICK 0.6 → TICK 0.75 @80 | `.light, 0.6` + 80ms `.light, 0.75` |

无线性马达降级用波形（:136-166），可作 Core Haptics 精确蓝本：TAB_TICK 12ms@90/255；COMPANION_REPLY 18ms@130 + 间隔40 + 14ms@100；HOME_ARRIVAL 28@140 + 65 + 22@175；CALL_CONNECT 20@170 + 50 + 24@190；CALL_END 32@130；MOMENT_SENT 16@155 + 45 + 16@120；GENTLE_ALERT 18@120 + 70 + 20@155。

## 6. 组件清单（ui/components，11 个文件 / 13 个可复用 composable）

**M27 首页信息层新增（App 层，非 DesignSystem 层）**：`HomeQuickEntryRow`（5 入口横向胶囊，圆角 14）、`PresencePulsePillView`（Capsule，呼吸 1.0→1.6 / 2200ms 往复）、`TodayRhythmCardView`（圆角 22 卡片，条目行 + 可关闭 xmark、空态单行）、`HealthQuickSheetView`（hero 18 + 三列 14 + 运动条 14，presentationDetents .medium）。均复用现有 Color(.secondarySystemBackground) / accentColor，无新 token。

| 组件 | 职责 | 关键尺寸/颜色 | 状态 | iOS 重写 |
|---|---|---|---|---|
| GlassCard :28 | 通用卡片 | r22、内 18、1dp hairline、阴影 1.5/3 | 可点击/静态 | `CardStyle` ViewModifier |
| CompactActionPill :49 | 卡头小药丸 | 10×5 内距、999r、icon14、labelMedium SemiBold | enabled α0.45 | `PillButton` |
| CompactCircleIconButton :103 | 卡头圆钮 | 32dp、hairline 边 | enabled | `IconCircleButton` |
| CompanionSwitch :14 | 开关（去 M3 淡紫）| 轨 accentPrimary、滑块 switchThumb、关态双色 | on/off/disabled(0.4/0.5) | 原生 `Toggle` + tint |
| CompanionSegmentedBar :58 | 分段控件 | 高 46dp、轨 16r、块 12r、icon16、labelLarge | 选中 accentPrimary/未选 textSecondary | 自定义 `SegmentedPicker` |
| CompanionBottomSheet :80 | 模态底部表 | 上圆角 28、拖拽条 40×4.5、scrim 黑 0.62(深)/更浅(浅) | 开/关/拖拽 | `.presentationDetents` + 自定义 grabber |
| PrivacyBadge :35 | 隐私精度 chip | 999r、compact 8×4 / 10×5、icon 13/14、边 tint α0.35 | 精度/暂停/隐身 | `Capsule().overlay(Stroke)` |
| DistancePill :43 | 双城距离 + 呼吸点 | 999r、14×8、点 14/10/7dp、呼吸 2200ms | 未配对/已同步/在线 | 组合 View |
| LiveGpsStatusChip :58 | GNSS/卫星/VPN HUD | FlowRow、5dp 间距、badge 999r 8×3、icon 9dp | fresh 120s 内/过期 | `Layout` wrap |
| QuickLocationUploadButton :209 | 立即上报 | 999r、12×6、icon13 描边1.8 | idle/loading | `Capsule` + `ProgressView` |
| CompanionAvatar :111 | 头像 | 描边 2dp、fallback 图标 30dp | loading/error/placeholder | `AsyncImage` + 静默占位 |
| FloatingNavIsland :173 | 悬浮 Tab 岛 | 见 §4 | 4Tab/5Tab、选中、按压0.93 | 自定义 `TabBar`（非 TabView 原生）|
| SafeWebView :— | 内嵌浏览器安全壳 | 骨架屏内距 24dp、spinner 32dp/描边2.5、骨架条 14dp r8（:559-616）| 加载/错误 | `WKWebView` 包装 |

`GoldenNavIsland`（ui/navigation:130）只是 4Tab/5Tab 路由包装，**无独立视觉 token**，不要重复实现。

## 7. 无障碍与对比度

- 硬地板（AvatarDynamicThemeEngine.kt:58-62）：主文字 ≥ **11.0:1**、次文字 ≥ **6.2:1**、三级 ≥ **4.5:1**、按钮前景 ≥ **4.5:1**、强调字于卡片 ≥ **4.5:1**。
- 校准目标（:65-70）：11.8 / 6.8 / 4.8 / 5.2(浅强调) / 5.6(深强调) / 4.8。
- → iOS：主文字实际达到 **AAA（≥7:1）**，正文对标 AAA；次要文字仍超 AA。走查时用 Xcode Accessibility Inspector 抽 10 组：textPrimary/textSecondary/textTertiary × {background, frostedCard, surfaceElevated}。
- 动态色必须**过同一条校准管线**（:601-714），iOS 自研取色时照抄地板值，而不是只做 M3 的 4.5:1。
- Dynamic Type：上表 12 档绑定到 `.custom(size:relativeTo:)`，最大放大到 AX3 时允许换行/堆叠，**不得截断 Tab 文案**（Android 侧 Tab 已有 `maxLines=1`+ellipsis，FloatingNavIsland.kt:328-330）；iOS 建议超 AX1 时隐藏 Tab 文字只留图标。
- Reduce Motion：Android 读 `ANIMATOR_DURATION_SCALE==0` 关闭呼吸/氛围动画（BotanicalTheme.kt:240-247、BotanicalMotion.kt:216-221）→ iOS 用 `@Environment(\.accessibilityReduceMotion)` 一票关闭：呼吸脉冲、氛围漂移、预测式返回缩放；保留颜色淡入。
- VoiceOver：Tab 需 `.accessibilityAddTraits(.isSelected)`（对应 :299 `semantics{selected}`）；装饰性高光/氛围画布 `.accessibilityHidden(true)`；头像 fallback 需读角色名（CompanionAvatar.kt:228-235）。

## 8. 九套图标与多主题

- 9 套：苔原绿叶(default)、晨光暖纸(warm_paper)、星夜蓝图(starlight)、樱雾柔粉(blossom)、琥珀手账(terracotta)、极简纯白(minimal)、星芒微光(starlight_glow)、经典陪伴(classic_companion)、和风陪伴(kazusa_companion)（AppIconManager.kt:54-151）。
- 机制：`<activity-alias>` 切换 + 自适应图标；输出尺寸 **256×256px**（:487），通知小图标 **128px**（:486）；矢量预设由代码绘制兜底（:265-267）。
- 资源：`res/drawable/ic_launcher_<preset>_bg|_fg.xml` 8 对 + `drawable-nodpi/ic_launcher_classic_companion.webp`、`ic_launcher_kazusa.webp`（位图两张）。自适应画布 108dp 为 Android 平台惯例，**源码未写常量，需设计确认**。
- iOS 落地：一个 `AppIcon` 只能一套；改用 **iOS 18 备用图标** `setAlternateIconName`，需要 9 套 1024×1024 母版（含深浅/着色变体则 ×3）。尺寸比例按「外框圆角由系统裁、前景安全区 ≈ 66%」重排，不要直接拉伸 Android 的 72/108 布局。

## 9. SwiftUI 落地约定

1. **文件切分**：`DesignSystem/Tokens/Color+Brand.swift`（29 槽 enum Brand）、`Font+Brand.swift`（12 档）、`Shape+Brand.swift`（5 档圆角 + 胶囊）、`Motion.swift`（4 弹簧 + 呼吸）、`Spacing.swift`（栅格 4/5/6/10/12/14/18/20/22/28/30）。
2. **颜色资产**：Asset Catalog 每个 token 一条，Appearances = Any, Dark；**不要**用 `.colorScheme` 手判。深色值直接取 §2.1 的 Dark 列。
3. **禁止硬编码 hex**：视图层只允许 `Brand.*` 与 `.foregroundStyle(.secondary)`（后者须先验证语义等价）。CI 加一条 lint：`Color(red:` / `Color(#` / `#` 十六进制字面量出现在 `Views/` 即失败。
4. **动态色**：把 `dynamicAccent(seed:)` 做成 `EnvironmentKey`，根视图注入；取色算法移植 §2.3（OKLCH + 36 桶 + 232° 回落），并复用 §7 地板值做校准，保证与 Android 同源。
5. **材质**：`frostedDepth` 建模为 `@Environment(\.frostedDepth)`（0…1），映射到 `.ultraThinMaterial` 的透明度与描边 α；默认 0 = 完全不透明纯色（对齐 GlassCard.kt:43 与 BotanicalPalette.kt:276）。
6. **圆角收敛**：只暴露 5 个 Shape + `RoundedRectangle(cornerRadius: 22)` 卡片常量，**不再新增 7/9/11dp 之类**。
7. **动效**：`Motion.spatialDefault` 等函数返回 `Animation`；禁止在视图里写裸 `.easeInOut(duration:)`（Android 侧同类违规见 §11-2）。

### 9.1 M21 token 落地表（2026-12-07）

| 层 | 文件 | 覆盖 | 上游证据 |
|---|---|---|---|
| CompanionKit 纯逻辑 | `CompanionKit/Sources/CompanionKit/DesignSystem/DesignTokens.swift` | 29 语义色槽（含 alpha 槽 `SRGBAColor(0xAARRGGBB)`）、7+1 套 accent 的 8 槽 `AccentSwatchSpec`、5 档圆角 + 5 个业务半径、12 档字号/行高/字重/字距 | BotanicalPalette.kt:17-48 / :50-59 / :63-122、BotanicalMotion.kt:101-107、BotanicalTheme.kt:102-177 |
| App 接线 | `CompanionApp/Shared/DesignTokens.swift` | SemanticColorToken → SwiftUI Color（保留 alpha）/ CGFloat / Font；禁止在 App 层新增 hex/字号（R4） | 同上 |
| M24 全局 tint | `CompanionApp/RootView.swift` | 唯一取色口 `.tint(themeSettings.accentColor(isDark:))`，底层 `CompanionThemeEngine.resolve`；设置页写偏好后发 `ThemeSettingsModel.preferenceDidChange` 通知，根视图 `reload()` 立即全局生效（不再读 M9 `AccentPalette`） | BotanicalPalette.kt:327-344、BotanicalTheme.kt:297-304（M24） |
| 生产引用 | `CompanionApp/System/ThemeSettingsView.swift` | 设置 → 主题预设页：29 槽色卡 + 5 圆角 + 12 字号真实渲染；行选中 icon 用 `DesignTokens.color(.accentPrimary)`、行容器圆角用 `DesignTokens.cornerRadius(.small)` | 本表、M21 |
| 单测 | `CompanionKit/Tests/CompanionKitTests/DesignTokens.Tests.swift` | 24 条：计数、29×深浅色值、alpha 96%/98% 与 source-over 合成、29×2 OKLCH 往返、WCAG 11/6.2/4.5 地板、主题只换 accent 四槽、未知 token/非法 hex 回退、5 圆角/12 字号 | — |

- **alpha 缺口**：M19 的 `SRGBColor` 无 alpha 槽；M21 新增 `SRGBAColor`，与上游 `Color(0xF513241F)`（深色岛 96.1%）/ `Color(0xFAFFFFFF)`（浅色岛 98.0%）逐字一致，并可用 `composited(over:)` 求等效实色。
- **spacing / elevation**：上游 `ui/theme/` 无 token 对象（间距散落在组件调用点字面量，如 HomeScreen.kt:696 的 20dp）→ 按 D8 未新增 token，不发明。
- **已知差异（M24 已收口）**：M19 时引擎对静态色板的 accent 四槽做 OKLCH 推导，jade 的 onPrimary/border 与 BotanicalPalette.kt:75/:77 不等。M24 起静态色板 8 槽全部改为上游硬编码逐字值（引擎不再对静态色板推导，OKLCH/WCAG 只留给头像动态），`staticPalette` 与 M21 色板层同源、无第二份真源（`SeedPalette` 已删）；决策点唯一化为 `resolve(preference:isDark:)`。**M28 已消除该残留（2026-12-07）**：`AccentPalette` 枚举、`AppSettings.accentPalette`、`SettingsModel.accentColor` / `setAccent` 与孤立 `Color(hex: String)` 全部删除；设置页不再有第二取色源（行内强调色统一用 `Color.accentColor`，即根视图/设置页施加的 `DesignTokens.tintColor` 链）；`grep -rn AccentPalette CompanionKit/Sources CompanionApp CompanionKit/Tests` = 0。

## 10. 设计走查清单

- [ ] 浅/深两套均无手写 hex，颜色全部来自 Asset。
- [ ] 主文字对比度 ≥ 11:1、次 ≥ 6.2:1、三级 ≥ 4.5:1（Inspector 实测截图留档）。
- [ ] 7 套色板切换后，accent 四槽全替换，hairline/warmLamp/coral 不变。
- [ ] 动态取色（头像）在极端种子（纯黑/纯白/霓虹）下仍过地板值。
- [ ] 12 档字号与行高逐一对表；最小 12pt；中文无负字距。
- [ ] AX1–AX3 下 Tab 不截断（AX1 起转图标模式）、卡片标题不裁切。
- [ ] Reduce Motion 开启后无呼吸/漂移/缩放转场，仅保留淡入。
- [ ] 卡片 r22 / 岛 r30 / 表 r28 / 胶囊 r999 四处无 1pt 误差。
- [ ] 阴影深 3dp→iOS 用 `.shadow(radius:3, y:1)` 级别，浅 1.5dp 相应减半。
- [ ] frostedDepth=0 时卡片完全不透明（无 `Material` 透底）。
- [ ] 7 个触觉事件与 §5.5 表逐条对齐，OFF 档位全静默。
- [ ] 悬浮岛 4Tab/5Tab 槽宽 ≥ 80dp（360pt 屏实测不裁）。
- [ ] VoiceOver 顺序：岛 → 内容 → 浮动动作；选中态播报。
- [ ] 9 套图标在 iOS 18 备用图标入口可达，且深浅两态各一张。

## 11. 源码缺失 / 不一致（需设计或实现侧裁定）

1. **无字体资源**：全部系统 SansSerif，中文观感完全依赖 ROM → iOS 用 PingFang 会与 Android 观感有差，需设计确认是否引入 1 套品牌字（如思源宋/黑）。
2. **动效 token 被组件绕过**：`CompanionSegmentedBar` 用 `spring(0.82, StiffnessMediumLow)`（:83-86）而非 `spatialDefault`；`DistancePill`/`PresencePulsePill` 用硬编码 `tween(2200)`（DistancePill.kt:58、PresencePulsePill.kt:229）。iOS 统一以 §5.1 为准。
3. **Typography 15 槽只覆写 12 槽**：displayMedium/displayLarge/headlineLarge 走 M3 默认（57/45/32sp，与"≤28sp 收口"的阶梯不一致）（BotanicalTheme.kt:102-177）→ iOS 不实现这三档，或由设计补值。
4. **浅色 surface #EEF3EE 比 background #F6F8F5 更深**（:96 vs :94），与 M3 "surface 更浅"相反；是刻意的纸叠纸效果，iOS 不要"修正"。
5. **frostedCard 与 frostedCardStrong 在浅色同为 #FFFFFF**（:98-99），浅色下无层级差，需设计确认是否给 strong 加 0.5% 暖调。
6. **"暖纸"无纹理资源**（见 §4 末），纯色建模；若 iOS 加 grain 属新增设计。
7. **深色岛底色 #F513241F 的 RGB(#13241F) 与 DarkSurface #13241E 差 1 蓝**（:85 vs :65）——可忽略，但说明 token 未严格收敛。
8. **SUBTLE 档触觉**：原语强度已 0.5–0.85，再乘 0.45 后实际 0.23–0.38（:61-65、:90-117），iOS 若照抄会明显更弱，建议单独标定。

## M28 头像动态取色落地（2026-12-07）

§2.3 的「动态头像取色」由「只有算法、无采样」升级为完整链路：App 层 ImageIO 缩略图降到 ≤96px → CGContext 取 0xAARRGGBB → CompanionKit `AvatarSeedSampler`（36 色相桶×2 明度带 = 72 槽、权重 = 明度吸引度×彩度权重、每槽 ≥2.5% 人口、灰度兜底 232° / C=0.014）→ `ThemePreference.seedHex` → `CompanionThemeEngine.resolve(preference:isDark:)`。常量复用引擎已落地的 0.032 / 232° / 0.022，不新增第二份真源；产出仍是 `dynamicPalette` 的双模式 8 槽（WCAG 按钮 ≥4.5、卡片 ≥4.5，target 5.2/5.6）。

## M30 工作间 WebView 肤色（2026-12-07）

一起工作页的 WebView 视觉增强不是 iOS 设计 token，而是逐字移植 Android `WorkRoomWebEnhancer.kt:145-153` 的页面 CSS 变量（真源 = 上游 Kotlin 文件，iOS 侧不另立第二套 token）：

| CSS 变量 | 浅色 | 深色 |
|---|---|---|
| `--bg` | `#F4F7F3` | `#111A16` |
| `--surface` | `#FFFFFF` | `#1A2621` |
| `--surface-2` | `#EBF1EB` | `#22312B` |
| `--text` | `#1D2621` | `#EFF5F0` |
| `--muted` | `#627067` | `#A4B3AA` |
| `--line` | `#D9E2DA` | `#2E4038` |
| `--green` | `#1E6B4B` | `#6EC99B` |
| `--green-strong` | `#16553B` | `#83D7AC` |
| `--green-soft` | `#E3F1E9` | `#1D362B` |

深浅切换由 `CompanionApp/Together/WorkRoomView.swift` 的 `colorScheme` 同步到 `WorkRoomModel.updateIsDark(_:)`，注入时读取（与上游 `remember(roleName, colors.isDark)` + onPageFinished 注入一致：切主题不主动重注入）。

## M48 一起读纸纹 / 护眼配色（2026-12-10）

一起读的「护眼纸纹主题」是**读者本地配色**，上游不在 `BotanicalColors` 29 槽内（`ReadTogetherScreen.kt:121-158`），因此 iOS 不往 29 槽里塞，而是：

- 纯逻辑真源：`CompanionKit/Sources/CompanionKit/Together/ReaderSettings.swift` 的 `ReaderPaperTheme.palette`（`ReaderPaperPalette` 5 色 × 4 套，值与上游逐字一致）。
- App 接线：`CompanionApp/Shared/DesignTokens.swift` 的 `DesignTokens.color(SRGBAColor)`，视图层**不写 hex**（与 §9 第 3 条同一纪律）。
- 无纹理资源：上游所谓「纸纹」是纯色建模（模块内无 grain/drawable），iOS 同样纯色，不自造纹理（与 §11 第 6 条「暖纸无纹理资源」同结论）。

| 主题（上游 label） | background | surface | textPrimary | textSecondary | border |
|---|---|---|---|---|---|
| 宣纸 XUAN_PAPER（默认） | `#F8F4EA` | `#FDFBF5` | `#24211C` | `#5D564B` | `#E5DEC9` |
| 暖杏 WARM_APRICOT | `#F5E9D3` | `#FAF2E3` | `#2E2419` | `#675442` | `#E1CFAF` |
| 松绿 PINE_GREEN | `#E7F0E6` | `#F2F7F1` | `#1C2B22` | `#476052` | `#C8DEC9` |
| 夜墨 NIGHT_INK | `#121715` | `#19221E` | `#DFE7E2` | `#9EB0A6` | `#283730` |

其它阅读体验 token（同文件，全部有上游出处）：

| 项 | 取值 | 上游证据 |
|---|---|---|
| 正文字号 | 14…24，步进 1.5，默认 17 | `PrivacySettings.kt:285`、`PrivacySettingsStore.kt:227`、`ReadTogetherViewModel.kt:794-800` |
| 行距（总行高倍率） | 紧凑 1.4 / 舒适 1.7 / 宽松 2.0 | `PrivacySettings.kt:85-89`、`ReadTogetherScreen.kt:524-526` |
| 字体样式 | 系统 / 宋体 / 黑体（iOS 映射 Default、.serif、Default） | `PrivacySettings.kt:91-95`、`ReadTogetherScreen.kt:445-449` |
| 护眼暖光滤镜 | 开关；整屏 `0x22FFAC41`（α≈13.3%）覆盖，非色温滑杆 | `ReadTogetherScreen.kt:604-611` |
| 自动滚屏 | 开关；等效速度 2.2pt / 45ms ≈ 48.9pt/s | `ReadTogetherScreen.kt:239-246` |

UI 复用既有控件、不新造卡片：`ReaderSettingsSheet` 用系统 `Form` + `Picker(.segmented)`（行距/字体）+ 原生 `Toggle`（护眼/滚屏）；纸纹色块 4 个一排、圆角取 `DesignTokens.cornerRadius(.small)`=12pt（对齐上游 12dp `ReadTogetherScreen.kt:1284`）、选中描边用全局 accent（即 §9.1 的 tint 链，不引入新 hex）。入口在读者页工具栏（上游 `:339-346` 同位置），不新开孤立设置页。

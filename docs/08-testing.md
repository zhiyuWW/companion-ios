---
title: 08 测试与验证
status: active
owner: QA / CI 负责人
last_reviewed: 2026-12-10
related:
  - 04-protocol.md
  - 06-roadmap.md
  - 01-architecture.md
---

# 08 测试与验证

一起看最近媒体隐私：WatchRecentMediaPolicyTests 覆盖只播放不留存、旧历史清理及普通链接保留。

TTS 回退和 stop_audio：两项协议测试通过、iOS 构建成功；未做真机听感测试。说话状态帧：定向测试 watchSpeakingSignalsAreNotUnknown 通过，一起看开关已通过 iOS 编译；真机声音、真实网关帧序列未验。

只改一项功能时，用 `./Scripts/swift-test.sh test --filter <测试名>` 做定向验证；检查输出里的实际执行条数。无参数的 `test` 才跑全套。

原则：**协议正确性优先于 UI 美学**。协议错一次，UI 做得再好也不可用。

## 1. 测试分层

| 层 | 跑在哪 | 测什么 | 门槛（P0 起） | 工具 |
|---|---|---|---|---|
| L1 契约测试 | `swift test`（无模拟器） | DTO 解码、信封解析、错误分类、缺字段/未知字段容忍、404/405 降级、401 刷新互斥、outbox 幂等/退避 | 每个端点 ≥1 条；CI 必绿；当前 217 条（M12b 追加 Map 原生面板/明信片/快捷聊天 15 条；M11d 追加 EPUB 接入 4 条；M11 首段追加 Together 28 条；M11c 并行分支追加 EPUB 21 条；M10 追加 Call 17 条；M7 追加 NativeGameVariants 19 条；其中 5 条解码 `docs/fixtures/captures/` 的真实抓包；M3 新增 `GameRoomLink.Tests.swift` 7 条；M4 新增 `NativeGame.Tests.swift` 7 条；M5 追加 `NativeGame.Tests.swift` 头像解析 2 条 + `LongRequest.Tests.swift` 2 条 + `TransportRetry.Tests.swift` 4 条） | swift-testing + fixtures + 脚本化假 transport；本机无 Xcode 时**只能**经 `Scripts/swift-test.sh` |
| L2 单元测试 | `swift test` | 纯逻辑：Kalman、围栏、轨迹去重、状态机、outbox 幂等、拼音/搜索 | 关键算法覆盖率 ≥60% | swift-testing |
| L3 集成测试 | 模拟器 + 本机网关 | 配对→status→建房→WS→通话 60s；MockURLProtocol 模拟 401/429/409 | 主链 5 条 | XCTest + MockURLProtocol |
| L4 真机矩阵 | 真机 | **当前唯一真机 = iOS 27.2**（与模拟器 runtime 一致，无需另下旧 runtime）；机型矩阵已知后补；弱网/飞行/锁屏/来电 | 每阶段收尾跑一次 | Network Link Conditioner |
| L5 体验验收 | 真机 | 冷启动 <2s、首页 60fps、通话 30min 不崩、内存峰值 <300MB、离线不丢 | P9 前达标 | Instruments |

## 2. Fixtures 规范（P0 唯一硬前置）

- 来源：Android 端真机会话抓包（Proxyman / mitmproxy 代理 6322 与 WS），导出：配对请求与响应、`/health`、`/status`、`/room/create`、`/ws` 前 30 帧、10 秒 `audio_utterance`。
- 存放：`docs/fixtures/<端点>-<场景>.json`（现有 9 个：envelope-success / -failure-code / -uncertain、pair-response、status、timeline-page、call-frame、ws-event、unavailable-404）。真机抓包后按 `docs/fixtures/captures/<域>/<端点>-<场景>.json` 归档；spec 推导样本保留为回归基线。
- file → DTO → 测试的映射表在 [docs/fixtures/README.md](fixtures/README.md)，**单一真源，加 fixture 必同步**。
- 现状（2026-12-07）：9 个样本**全部按 `spec/01` 推导**，不是真机报文；`allFixturesDecode` 一次喂完全部样本，换真机样本前先确认它能解。
- **脱敏硬规则**：session_token / pairing_token / device_id / 真实内网 IP / 角色名 一律替换为固定假值；提交前 `grep` 一遍。
- 每个 fixture 配一条断言：能解出类型 + 关键字段值；**降级场景必须有 fixture**（404/405/429/409/401 各一）。
- fixtures 变更视为**协议变更**，走 [04-protocol.md](04-protocol.md) §7 流程。

## 3. 必测清单（按优先级）

| # | 场景 | 期望 |
|---|---|---|
| T1 | 服务端 v7.5.2（V1）对 `/auth/*`、`/events/ws`、`/map/*` 返回 404 | 静默降级、不弹错、不重试、能力位正确 |
| T2 | 401 并发触发 | 只刷新一次（actor 互斥），其余等待后重试 |
| T3 | 刷新失败 | 置 `AUTH_EXPIRED`，UI 引导重新配对，不进入死循环 |
| T4 | 飞行模式写入 20 条 | 全进 outbox；联网后全量到达且无重复（幂等键复用） |
| T5 | 未知字段 / 缺字段 / null | 解码不崩；缺字段走 `decodeIfPresent` 默认值 |
| T6 | WS 断线与 `resume_token` 续接 | 续接成功不重复上屏；失败则重建房间态 |
| T7 | 音频 16k→WAV→base64 往返 | 帧长 640 样本、头 44 字节、服务端可解析 |
| T8 | 锁屏/来电中断 | 音频会话恢复；不崩；不丢正在写的草稿 |
| T9 | 权限拒绝（麦克风/相机/定位/健康/通知） | 每条路径有明确文案与「去设置」入口 |
| T10 | 数据迁移 v(n)→v(n+1) | 旧数据不丢，新列有默认值 |

### 3.1 P1 网络层用例（T1–T5 → 测试文件）

> 现状（2026-12-10 实测 `./Scripts/swift-test.sh`）：**1162 条全绿 / 130 套件（M49 可见面止血 +4 条 / 0 新套件：隐私预览投影 3 + 室内面板可用性 1；M48 一起读阅读体验追加 `TogetherReaderSettings.Tests.swift` 28 条 / +4 套件：字号 14…24 与步进 1.5、行距/字体/纸纹枚举逐字、4 套纸纹 × 5 色 ARGB 逐值、护眼滤镜 0x22FFAC41、自动滚屏 45ms×2.2pt 速度与段高估算、持久化往返/损坏/缺字段/未知枚举逐字段回退；本轮按实跑把此前 1130 条 / 126 套件（本文件曾记 1129，为 M48 前未刷新的旧数）校准；2026-12-10 鉴权过期终态 App 层接线 +1 条 / 0 新套件：`AuthExpiryPresentation` 判定与文案单点，见文末「鉴权过期终态」节；此前 2026-12-10 游戏手记草稿迁入本机 SQLite `diary_entries`（v4）追加 `Store.Tests.swift` 7 条 / 0 新套件：v4 建表 16 列列序/类型/可空性与两索引、`PRAGMA index_list`、v3→v4 升级保留 saved_places/anniversaries 且幂等、16 列往返（含 NULL 列与 R6 snake_case 编码键）、`tags_csv` 的 `game:`/`outcome:`/`draft:` 段往返不丢、`is_draft=1`/`synced_at_ms=NULL` 不造假、旧 JSON 一次性导入并按 id 去重 + 改名 `.migrated.bak`、损坏 JSON 不删不改按空库；此前 2026-12-10 本机库对齐盘点追加 `Store.Tests.swift` 6 条 / 0 新套件：迁移版本 1→3 连续、只建两张对齐表、两表列超集/默认值/`PRAGMA index_list` 索引断言；M46 设置内搜索条目级跳转接线追加 `SettingsSearchBuckets.Tests.swift` +2 条 / 0 新套件：47 条映射清单 15 已接真实目标 / 32 仍 `.notLinked` 且带中文原因、目标标识稳定（`app.call`/`settings.healthSummary`/`home.quick.*` 逐条锚定）、分区计数 14/14/19 与未移植棋种/置灰象棋仍禁用；2026-12-10 两个 App 层切片〔首页氛围条接本机纪念日、游戏徽章字形接 `GameEmblemGlyphCatalog`〕复核仍全绿：无新增 Kit 纯逻辑、计数不变；P1 两个可见缺口 2026-12-10 追加 `Anniversary.Tests.swift` 14 条 / 2 套件：v3 迁移幂等与旧库升级、DAO/内存实现对等、snake_case 编码、每年同月日跨年倒数、2/29 回落、非法日期、最近一条并列、小组件选取只含标题+日期、老快照缺 `anniversary_date_iso` 向后兼容；（M9d 小组件多尺寸 + 点按回首页 +4 条 / 0 新套件（Widget.Tests.swift +2、M43DeepLinkRouting.Tests.swift +2）；M34 App 层接线追加 AppWiringM34.Tests.swift 5 条 / 1 套件：图片失败四类中文降级文案、相对资源缓存键=绝对 URL、待发快照端点缺失保留/可用重放、同 request_id 去重；2026-12-10 健康投递 App 内开关追加 5 条：关闭不探测/不入队、关闭清空待发、打开走原逻辑、端点不可用仍只留本机、默认开（含旧设置缺键补齐）；M33 健康上报客户端离线半 + 图片 Bearer 鉴权追加 29 条 / 2 套件：`HealthUpload.Tests.swift` 18 条 / 1 套件（snake_case 键逐字、缺失指标省略而非写 0、空日裁剪、倒序+30 天上限、同日去重、本地时区 YYYY-MM-DD、固定 source、响应缺失容忍、端点登记与 request_id、探测三分类、可用才入队、不可用只留存、不可达 retryLater、空数据 nothingToUpload、重放复用 request_id 并清空留存）、`ImageAuth.Tests.swift` 12 条 / 1 套件（绝对/裸路径解析、拒绝协议相对与非 http(s) 与控制字符、同源归一、双鉴权头与缓存键、令牌裁剪、跨源不带头、失败分类）；M32 两处遗留接线追加 5 条 / 1 套件：`HomeQuickSignals.Tests.swift` +2（常用地点信号接线、降级文案归 M29 面板）、`WatchTogetherEnhance.Tests.swift` 增「一起看全屏（M32 补 M25 遗留）」3 条 / 1 套件；M31 局域网 mDNS 自动发现追加 `LanDiscovery.Tests.swift` 26 条 / 1 套件：服务类型与 `_http` 名称过滤、私网主机过滤、host:port 去重与丢失、companion/astrbot/6322 排序、两布尔状态机与 6s 窗口、上游文案；M30 一起工作 Web 视觉增强追加 `WorkRoomEnhancer.Tests.swift` 20 条 / 2 套件：脚本/配色逐字对齐上游、4 个名字元素白名单、ASCII slug 判定与 JS 转义、同源注入闸门；M27 首页信息层追加 HomeQuickSignals.Tests.swift 5 条、TodayRhythm.Tests.swift 10 条、PresencePulse.Tests.swift 8 条、HealthQuickSummary.Tests.swift 6 条，共 29 条 / 4 套件，全部打生产类型：5 信号顺序与注册表文案、只有健康速览 wired、6 类系统信号文案与上限/关闭、纪念日按年倒数与 2/29 回落、药丸 6 级降级、健康 hero 千分位/三列缺数据 "--"/不可用态中文降级；M24 tint 统一追加 `ThemeTintUnification.Tests.swift` 7 条 / 1 套件：7 套静态色板 8 槽逐值对齐上游硬编码、jade onPrimary/border 字面量、preset/动态两类输入的单一决策点、avatarDynamic 无 seed 三层回落 jade、29 槽 accent 只来自引擎、缺失 seed_hex 解码与未知主题回落；M23a 健康只读追加 `Health.Tests.swift` 20 条 / 1 套件：`HealthAvailability` 五态中文文案、跨夜睡眠按醒来日归属、同日多夜取最大睡长、缺失字段容忍、静息心率日均/HRV 区间、运动时长合计、7 天摘要窗口与均值、空数据「暂无数据」、0 点日界与输出顺序稳定，全部打生产类型；M22 设置内搜索三区段追加 `SettingsSearchBuckets.Tests.swift` 26 条 / 1 套件：bucket 标签逐字对齐上游四值、14/14/19 归属与 122 条唯一 id、groupOrderMap 4/5/6/7/8、47 条全 `.notLinked` 且有原因（与 `.notMigrated` 区分）、同条目跨 bucket 同分（1200/950/760/740/420+boost 阈值不变）、桶过滤/MY_RECORDS 恒空/多词 AND/limit/排序；M21 设计 token 追加 `DesignTokens.Tests.swift` 24 条 / 4 套件：29 槽计数与深浅色值、navIsland alpha 96%/98% 与 source-over 合成、29×2 OKLCH 往返、WCAG 11/6.2/4.5 地板、主题只换 accent 四槽与 AccentSwatchSpec 8 槽、未知 t... (line truncated to 2000 chars)

| # | 实际覆盖 | 测试（`Tests/CompanionKitTests/`） |
|---|---|---|
| T1 | 404/405 分层：V2-only 静默降级；V1 换旧前缀重试一次；仍失 → `configurationMismatch`；Outbox 不迭代重试 | `GatewayClient.Tests.swift` → `v2OnlyEndpointNotFoundDegradesSilently` / `v1NotFoundRetriesLegacyPrefixOnce` / `v1NotFoundAfterLegacyRetryIsConfigurationMismatch`；`Outbox.Tests.swift` → `notFoundMarksUnsupportedAndStopsRetrying` / `configurationMismatchIsFailedNotSilentDrop` |
| T2 | 401 单飞刷新：并发只刷 1 次；等待者拿到**新** access；刷新后同条目重试一次；401 仍保留信封 code | `AuthCoordinator.Tests.swift` → `concurrentUnauthorizedRefreshesExactlyOnce` / `concurrentWaitersSeeNewTokenAfterRefresh` / `unauthorizedRefreshesThenRetriesOnce`；`Outbox.Tests.swift` → `unauthorizedTriggersRefreshThenRetriesSameItem`；`GatewayClient.Tests.swift` → `unauthorizedKeepsCodeFromEnvelope` |
| T3 | 刷新失败：清令牌抛错；无 refresh_token → `notPaired`；`/auth/refresh` 404 → `refreshUnsupported` 且**保留**令牌 | `AuthCoordinator.Tests.swift` → `refreshFailureClearsTokensAndThrows` / `missingRefreshTokenReportsNotPaired` / `refreshEndpoint404KeepsTokensAndReportsUnsupported` |
| T4 | outbox：幂等键重试前后不变且落请求体；429 退避；并发 drain 重入只发一次 | `Outbox.Tests.swift` → `retryKeepsIdempotencyKeyAndBacksOff` / `rateLimitedAlsoBacksOff` / `concurrentDrainsDoNotDuplicateSends` / `gatewayClientPutsIdempotencyKeyIntoBody`；`WritePath.Tests.swift` → `offlineBacklogOfTwentyWritesDrainsInOrderExactlyOnce`（离线 20 条全保留 → 在线按序恰好一次、body 内幂等键稳定不变）；M16b 追加 `Outbox.Tests.swift` → `enqueuePolicyDropsPermanentFailures` / `enqueuePolicyEnqueuesRetryableFailures` / `enqueuePolicyGatesRealQueueReplay`（入队分类放行/拦截 + 策略门控真实队列按序重放）；`HTTPTransport.Tests.swift` → `urlSessionTransportSmokeAndConnectionFailureMapping` |
| T5 | 未知/缺字段/null 容忍；信封字段原样透传；`ok:true`+`uncertain:true` 不算成功 | `ContractTests.swift` → `unknownFieldsIgnored` / `missingOptionalFieldsDoNotThrow` / `envelopeFailureWithCode` / `envelopeUncertain`；`GatewayClient.Tests.swift` → `failureEnvelopePassesThroughFields` / `uncertainSuccessIsNotSuccess`；`Outbox.Tests.swift` → `uncertainWriteIsKeptForReview`；`WritePath.Tests.swift` → `writePathDTOsTolerateMissingAndUnknownFields`（12 个新响应 DTO 空对象不崩 + 未知键忽略） / `writePathMethodsUseVendorPathsAndRequestBodies` |

**假 transport 用法**：`ScriptedTransport.swift` 提供 `ScriptedHTTPTransport`（按序消费响应、记录 `RecordedRequest{url,method,headers,body}`）与 `ScriptedOutboxSender`（记录 `OutboxCall{path,method,body,requiresAuth,idempotencyKey}`）；纯 Foundation、确定性、无网络。`MockURLProtocol` 只用于 1 条 URLSessionTransport 冒烟（静态 handler 是进程级状态，两种场景合在同一测试内，避免并行测试互踩）。

### 3.2 验收口径：如何断言「传输层观测到的幂等键」

**不看 HTTP 头**——协议载体是请求体的协议字段（04 §6）。正确做法是让假 transport 记录 `URLRequest.httpBody`，再把 body 解成 JSON 断言字段名与值：

```swift
let transport = ScriptedHTTPTransport([.json(200, #"{"ok":true}"#)])
let client = GatewayClient(baseURL: URL(string: "http://demo-gateway:6322/astrbot_plugin_private_companion/mobile")!,
                          transport: transport,
                          tokenProvider: { "sess_demo" })
try await client.send(path: Endpoints.roomCreate.path,
                      body: jsonData(#"{"room":"x"}"#),
                      idempotencyKey: "req-abc")
let recorded = await transport.recordedRequests()
let object = try JSONSerialization.jsonObject(with: try #require(recorded.first?.body)) as? [String: Any]
#expect(object?["request_id"] as? String == "req-abc")   // 建房 → request_id
```

三条硬性断言（缺一即视为没测到）：

1. **字段名按端点**：建房/游戏 `request_id`、行程 `event_id`、其它写 `idempotency_key`（`Endpoints.idempotencyKeyField(forPath:)`）。
2. **值稳定**：同一 `OutboxItem` 重试前后 body 中该字段值不变（`retryKeepsIdempotencyKeyAndBacksOff` 用 sender 侧 `OutboxCall.idempotencyKey` 断言；body 侧由上面的 body 断言补足）。
3. **头里不出现**：`recorded.first?.headers` 不得含该键（防止有人回退成 header 载体）。

参考实现：`Outbox.Tests.swift:49` → `gatewayClientPutsIdempotencyKeyIntoBody`。

## 4. CI 计划

| 阶段 | 内容 | 触发 |
|---|---|---|
| P0 | `swift build` + `swift test`（包层，当前 1158 条测试全绿（M48 一起读阅读体验 +28 条 / +4 套件；此前 1130 条 / 126 套件；2026-12-10 鉴权过期终态 App 层接线 +1 条 / 0 新套件；2026-12-10 游戏手记草稿迁入 v4 `diary_entries` 追加 `Store.Tests.swift` 7 条 / 0 新套件，迁移版本 1→4 连续；此前 2026-12-10 本机库对齐盘点 +6 条 / 0 新套件：`Store.Tests.swift` 迁移版本连续 / 两表列·默认值·索引对齐 / 未建 8 表锁定；M46 设置内搜索条目级跳转 +2 条 / 0 新套件：47 条映射清单 15 接真实目标 / 32 仍 `.notLinked` 带中文原因、`targetIdentifier` 稳定标识逐条锚定、未移植棋种仍禁用；2026-12-10 两个 App 层切片无新增测试、基线不变；M9d 小组件多尺寸 + 点按回首页 +4 条 / 0 新套件；M34 App 层接线追加 AppWiringM34.Tests.swift 5 条 / 1 套件：图片失败四类中文降级文案、相对资源缓存键=绝对 URL、待发快照端点缺失保留/可用重放、同 request_id 去重；M33 健康上报客户端离线半 + 图片 Bearer 鉴权 +29 条 / +2 套件；M32 两处遗留接线 +5 条 / +1 套件；M31 局域网 mDNS 自动发现 26 条 / 1 套件；M30 一起工作 Web 视觉增强 +20/+2；M24 tint 统一 +7/+1；M23a 健康只读 +20 条 / +1 套件；M22 设置内搜索三区段 +26 条 / +1 套件；M20 设置搜索拼音层/大白话同义簇/M19 子页索引 +13/+3；M19 图标切换纯逻辑 +12/+1；M18 地图子面板 +15/+1；M17 位置共享 +22/+1；M16b Outbox 消费端 +3：入队前失败分类/永久失败不入队/瞬时失败入队；M16a 通知业务联动 +8；M15b 设置搜索 +27/+4；M15a 追加 CallMediaPolicy 14 条 + 复审修复 2 条；M14c 追加 `PerformanceTrace` 10 条；M14b 追加 `UserFacingError` 15 条）：23 契约 + 32 网络层 + M3 `GameRoomLink` 7 + M4/M5 `NativeGame` 9 + M5 长请求/重试 6 + M7 `NativeGameVariants` 19 + M9 `Settings` 16 + M10/M15a `Call` 33 + M11 `Together` 28 + M11c/M11d `EPUB` 25 + M48 一起读阅读体验 28 + M12a `Map` 20 + M12b Map 原生面板 15 + M12c 室内平面图几何 11 + M23a 健康只读 20 + M11b/M12b App 层（Together 三模式、地图子面板与系统分享）（`xcodebuild` 模拟器构建，无包内测试））；本机无完整 Xcode 时必须 `./Scripts/swift-test.sh`（已绕过 CLT 的两处 SwiftPM 打包缺陷，CI 用原生命令）；`Scripts/check-docs.sh`（`sh Scripts/check-docs.sh`；期望尾行 `汇总: N ERROR / M WARN`，有 ERROR 退出码 1） | 每次 push |
| P1+ | 加 `xcodebuild test`（模拟器）；加依赖方向静态检查（CompanionKit 禁 UI 框架、Feature 互引） | PR |
| P5+ | 加真机冒烟（可选自托管 runner）；音频/WS 回归 | 每周 / 发版前 |
| 恒定 | fixtures 解码回归：任一 fixture 解不出即红 | 每次 push |

CI 不做的事：不跑真机耗时用例、不跑视觉回归（人工并排截图，见 [03](03-design-system.md) §4）。

**自签链路人工验证（2026-12-07）**：`sh Scripts/selfsign.sh --execute` 在 Xcode 27.2 上实测 archive → export（导出 `CompanionApp.ipa`）→ `devicectl device install app` 全通，装到 iPhone 12 Pro（`<iOS-Device>`）成功。**导出产物形态随 Xcode 版本不同**：Xcode 15/16 导 `.app` 目录、Xcode 26+ 直接导 `.ipa`；脚本第 3 步两种都认（早先只认 `.app`，会在「导出成功」后误报失败）。免费账号仍 7 天过期需重签。

## 5. 通过标准（阶段 DoD 引用）

- L1+L2 全绿、覆盖率不降；L3 主链 5 条绿。
- 崩溃率与内存：连续使用 7 天无阻断性崩溃（M5）；内存峰值 <300MB。
- 冷启动 <2s（iPhone 15 基线上限）；首页稳定 60fps。

## 6. 维护触发

新增测试层、改 fixtures 规范、改 CI 流程、引入新测试框架时更新本文件；改了测试门槛必须同步 [06-roadmap.md](06-roadmap.md) 的 DoD。

## 12. 协议对齐 P0（2026-12-07，真实抓包接入后）

- **真实抓包已接入自动测试**：`realGatewayFixturesDecode` 套件（5 条）读 `docs/fixtures/captures/` 下 `status/status-success.json`、`pairing/pair-success.json`，断言完整解码（games 对象数组 7 条、connections/reality/telemetry/screen、pair 无 refresh/device_id/role_name）。captures 在子目录，`allFixturesDecode` 的 `count == 9` 不受影响。
- 测试总数：**52**（原 46 + 新增/改造 6）。
- 2026-12-07 写路径补齐后**总 55 条**（=52 + `WritePath.Tests.swift` 3 条），`./Scripts/swift-test.sh` 55/55；App 侧 `xcodebuild ... build` 仍 BUILD SUCCEEDED。
- 2026-12-07 M3 游戏大厅首链：新增 `GameRoomLink.Tests.swift` 7 条 → **总 62 条**，`./Scripts/swift-test.sh` 62/62；App 侧 `xcodebuild -destination 'platform=iOS Simulator,name=iPhone 17' build` BUILD SUCCEEDED（新增 `CompanionApp/Game/` 2 文件；App 层无公开枚举改动，`GatewayErrorText.swift` 穷尽 switch 无需改）。
- 2026-12-07 M5 首建「地址不可达」修复 + 棋盘对齐网页端：新增 `LongRequest.Tests.swift` 2 条（建房/游戏建房按 90s 发出、普通写请求不放大）+ `TransportRetry.Tests.swift` 4 条（恰好重试一次/二次失败即抛/业务错误不重试/可重试分类）+ `NativeGame.Tests.swift` 头像解析 2 条（相对路径按 origin 解析、空值/绝对/协议相对拒绝）→ **总 77 条**，`./Scripts/swift-test.sh` 77/77；App 侧 `xcodebuild ... -derivedDataPath /tmp/dd-m5 build` BUILD SUCCEEDED。根因：建房是文档 90s 长请求（docs/04:29）却按 URLSession 默认 10s 发出，冷启动首建必超时 → 显示「地址不可达：连接超时」。 （M9 更新 2026-12-07：`./Scripts/swift-test.sh` = **112 条 / 10 套件**，新增 `Settings.Tests.swift` 16 条；模拟器 xcodebuild BUILD SUCCEEDED。）
- 旧断言被真实契约证伪并已改：`isUncertainSuccess`（ok&&uncertain）删除；uncertain 只随 `ok:false + HTTP 409`，Outbox 改为原样重试；`api_version` 前缀 "2." 不再判 V2，改看 `execution_path/managed_by_v2`。
- 2026-12-07 M6 建房提速：新增 `GameRoomCreateCoordinator.Tests.swift` 7 条（预热复用只发 1 次、在飞单飞、失败/超时后同 request_id 重试、只允许一个预热类型、TTL 过期不复用、现场创建不缓存、game_starting/game_start_failed/mobile_game_timeout 错误分类）→ 总 84 条（该 7 条已于 M7 按 D8 删除，回到 77 条），`./Scripts/swift-test.sh` 84/84；App 侧 `xcodebuild -destination 'platform=iOS Simulator,name=iPhone 17' build` BUILD SUCCEEDED。实测（本机网关热态）：`/status` 0.046s、`/game/room/create` 1.0s；服务端 60s 硬超时（`MOBILE_GAME_CREATE_TIMEOUT_SECONDS`）与 90s 客户端长请求保持不变。 （M9 更新 2026-12-07：`./Scripts/swift-test.sh` = **112 条 / 10 套件**，新增 `Settings.Tests.swift` 16 条；模拟器 xcodebuild BUILD SUCCEEDED。）
- 2026-12-07 M10 音频通话首链： 新增 （WS URL 推导 ticket/resume + /事件/客户端帧编解码）、（idle→dialing→connecting→connected→reconnecting→ended/failed + 2s→30s ±25% 退避）、（ actor：10s  握手、25s ping、收帧循环）； 按 vendor/Android 实测改字段为 ///（保留旧键解码兼容）；新增  17 条 → **总 129 条 / 12 套件**（M11/M11c 更新 2026-12-07：`./Scripts/swift-test.sh` = **202 条 / 18 套件**，M11 `Together` 28 + M11c/M11d `EPUB` 25）
- 2026-12-07 M12b 地图原生面板第一批：新增 `Map.Tests.swift` 套件「Map 原生子面板 / 明信片 / 快捷聊天」15 条（子视图 target 白名单/别名/未知忽略、视图名归一、明信片 data URL 解码 4 种 MIME + 超 12,000,000 上限拒绝、文件名清洗与 `{title}_{ms}.{ext}`、快捷聊天字段别名/截断/布尔只认 CFBoolean/非 JSON 回退）→ **总 228 条 / 20 套件**，`./Scripts/swift-test.sh` 228/228；App 侧 `xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath /tmp/dd-m12b build` → BUILD SUCCEEDED（新增 `CompanionApp/Map/MapPanels.swift`，Info.plist 加 `NSPhotoLibraryAddUsageDescription`；ATS 未动）。
- 2026-12-07 M12c 室内 2D（档 B）：新增 CompanionKit/Sources/CompanionKit/Map/IndoorFloorplan.swift 与套件「Map 室内平面图几何」11 条（上游 IndoorFloorplanCanvas.kt:83-228/438/474-477/643-645/782-802 与 GatewayModels.kt:1186-1416 复刻）→ **总 228 条 / 20 套件**；App 新增 CompanionApp/Map/IndoorFloorplanView.swift（pbxproj 登记），xcodebuild -derivedDataPath /tmp/dd-m12c build → BUILD SUCCEEDED。数据源未接入已如实标注。
- 2026-12-07 M13a 系统集成第一批（②本地通知 / ⑤关于页+更新检查 / ⑧全局搜索））：新增 `System.Tests.swift` 31 条 / 3 套件（通知策略与队列 12、更新检查 9、搜索索引 10）→ **总 259 条 / 23 套件**，`./Scripts/swift-test.sh` 259/259；App 新增 `CompanionApp/System/` 6 文件（pbxproj 登记，ID 唯一），`xcodebuild -derivedDataPath /tmp/dd-m13a build` → BUILD SUCCEEDED；更新源显式未配置，未发网络请求。
Building for debugging...
[1 / 7]
Build complete! (0.29秒)
== swift test --package-path CompanionKit ==
Test Suite 'All tests' started at 2026-12-07 12:51:37.685.
Test Suite 'All tests' passed at 2026-12-07 12:51:37.686.
	 Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.001) seconds
◇ Test run started.
↳ Testing Library Version: 2403
↳ Target Platform: arm64e-apple-macos14.0
◇ Suite "Settings 存储与主题" started.
◇ Test v2OnlyEndpointNotFoundDegradesSilently() started.
◇ Suite "longRequest" started.
◇ Suite "GameRoomLink" started.
◇ Suite "Settings 临时缓存清理" started.
◇ Suite "CallProtocol" started.
◇ Suite "nativeGameVariants" started.
◇ Suite "realGatewayFixturesDecode" started.
◇ Suite "nativeGame" started.
◇ Suite "Settings 诊断组装" started.
◇ Test writePathMethodsUseVendorPathsAndRequestBodies() started.
◇ Suite "transportRetry" started.
◇ Suite "Settings 清单（Android 逐项可找到）" started.
◇ Test dualAuthHeaders() started.
◇ Suite "CallStateMachine" started.
◇ Test healthV2Detection() started.
◇ Test envelopeSuccess() started.
◇ Test failureEnvelopePassesThroughFields() started.
◇ Test pairRejectsInvalidPairingToken() started.
◇ Test missingRefreshTokenReportsNotPaired() started.
◇ Test numberAndBoolTypes() started.
◇ Test statusSuccessDecodesAndCarriesDualAuthHeaders() started.
◇ Test v1NotFoundAfterLegacyRetryIsConfigurationMismatch() started.
◇ Test gatewayClientPutsIdempotencyKeyIntoBody() started.
◇ Test healthAndPairDoNotCarryAccessToken() started.
◇ Test notFoundMarksUnsupportedAndStopsRetrying() started.
◇ Test uncertainConflictIsRetriedVerbatim() started.
◇ Test offlineBacklogOfTwentyWritesDrainsInOrderExactlyOnce() started.
◇ Test unauthorizedKeepsCodeFromEnvelope() started.
◇ Test unauthorizedTriggersRefreshThenRetriesSameItem() started.
◇ Test envelopeUncertain() started.
◇ Test urlSessionTransportSmokeAndConnectionFailureMapping() started.
◇ Test pairRejectionsAreDistinguishable() started.
◇ Test uncertainConflict409MustRetryVerbatim() started.
◇ Test envelopeFailureWithCode() started.
◇ Test concurrentUnauthorizedRefreshesExactlyOnce() started.
◇ Test writePathDTOsTolerateMissingAndUnknownFields() started.
◇ Test travelPlanTwoWrappings() started.
◇ Test configurationMismatchIsFailedNotSilentDrop() started.
◇ Test endpointUnavailable404And405() started.
◇ Test rateLimitedAlsoBacksOff() started.
◇ Test endpointRegistryV2Only() started.
◇ Test retryKeepsIdempotencyKeyAndBacksOff() started.
◇ Test wsEventIdempotency() started.
◇ Test concurrentWaitersSeeNewTokenAfterRefresh() started.
◇ Test unauthorizedRefreshesThenRetriesOnce() started.
◇ Test v1NotFoundRetriesLegacyPrefixOnce() started.
◇ Test concurrentDrainsDoNotDuplicateSends() started.
◇ Test okTrueWithUncertainFlagIsPlainSuccess() started.
◇ Test callFrameBase64RoundTrip() started.
◇ Test timelinePageDecode() started.
◇ Test snakeCaseVerbatim() started.
◇ Test refreshAuthDecodesSession() started.
◇ Test unknownFieldsIgnored() started.
◇ Test wavHeader44Bytes16kHz() started.
◇ Test transportFailureSurfacesAsUnreachable() started.
◇ Test successWithoutDataIsDecodingFailure() started.
◇ Test missingOptionalFieldsDoNotThrow() started.
◇ Test refreshEndpoint404KeepsTokensAndReportsUnsupported() started.
◇ Test devicesPayloadTwoShapes() started.
◇ Test allFixturesDecode() started.
◇ Test refreshFailureClearsTokensAndThrows() started.
◇ Test themeAndPaletteMatchAndroidEnumSurface() started.
◇ Test corruptDataFallsBackToDefaults() started.
◇ Test defaultsWhenNothingStored() started.
◇ Test resetAppearanceKeepsNonAppearancePreferences() started.
◇ Test roundTripKeepsAllFields() started.
◇ Test "长请求超时常量对齐文档的 90s" started.
◇ Test rebuildsRoomLinkFromCodeWithBasePrefix() started.
◇ Test "建房与游戏建房按 90s 发出；普通写请求仍走默认超时" started.
◇ Test tokenRuleMatchesServerPattern() started.
◇ Test rejectsShortToken() started.
◇ Test missingFieldsAreFilledWithDefaults() started.
◇ Test rejectsInvalidCharacters() started.
◇ Test missingDirectoryReturnsZero() started.
◇ Test parsesNativeRoomLink() started.
◇ Test rejectsNonRoomPath() started.
◇ Test inboundAudioUsesDataAndMime() started.
◇ Test callFrameEncodesDataURLAndDecodesLegacyField() started.
◇ Test removesContentsButKeepsDirectory() started.
◇ Test heartbeatAndHandshakeConstantsMatchAndroid() started.
◇ Test stopAudioAndHangupFramesDecode() started.
◇ Test "终局快照识别胜负并给出结果文案" started.
◇ Test parsesRoomLinkBehindGatewayPrefix() started.
◇ Test webSocketURLResumeReplacesTicket() started.
◇ Test statusRealGatewaySuccessDecodes() started.
◇ Test "海龟汤 give_up body 只有 action，解出即终局文案" started.
◇ Test pairRequestOmitsUnreadDeviceID() started.
◇ Test "骰子 method=cup 与 hold 的 body 键集精确" started.
◇ Test webSocketURLDerivedFromJoinTicket() started.
◇ Test "棋盘结构漂移（2x3）解码即失败，不渲染脏棋盘" started.
◇ Test gamesDecodeBothShapes() started.
◇ Test "404/405 走既有 endpointUnavailable 分层" started.
◇ Test bareAndPrefixedPaths() started.
◇ Test audioUtteranceDecodeAcceptsLegacyAndMeasured() started.
◇ Test nilInputsProduceSafeOfflineSnapshot() started.
◇ Test audioUtteranceUsesMeasuredFieldNames() started.
◇ Test "state 按 vendor 契约解码并读 GET 路径" started.
◇ Test "strokes body 键集 {action,strokes}，笔画只有 color/width/points" started.
◇ Test unknownServerEventIsIgnoredNotThrown() started.
◇ Test "410 链接过期按 HTTP 状态透出，不吞成空局面" started.
◇ Test controlFramesMatchAndroidPayloads() started.
◇ Test webSocketURLRejectsInvalidRoomURL() started.
◇ Test executionPathFallsBackToHealth() started.
◇ Test "message 是原生错误码时抛 NativeGameError（含 xiangqi 不可用）" started.
◇ Test "legacy room 路由不能构造原生客户端" started.
◇ Test "落子 POST action，body 只有 action/row/column 三键" started.
◇ Test buildsFromStatusAndHealth() started.
◇ Test "rematch 可选 force/difficulty/human_side 只在显式传值时出现" started.
◇ Test "partner.avatar_url 相对路径按房间 origin 解析为绝对 URL" started.
◇ Test "角色不符错误码可被客户端识别" started.
◇ Test "你画我猜超时终局文案取自 timed_out" started.
◇ Test pairRealGatewaySuccessDecodes() started.
◇ Test "海龟汤 state 解出公开题面与条目，hint body 只有 action" started.
◇ Test "rematch 返回新 ticket，body 为空对象、带 Origin" started.
◇ Test "五子棋 state 解码且 15x15 结构校验通过" started.
◇ Test "骰子 state 解码；roll 缺省不带 method 键" started.
◇ Test "骰子终局由 finished/winner 判定并给出胜负文案" started.
◇ Test readyFrameDecodesNestedRoomAndCall() started.
◇ Test "guess body 键集 {action,guess}，空串本地拒绝" started.
◇ Test "21 点 hit/stand body 只有 action 一键" started.
◇ Test "中文 message 不是错误码，仍走 GatewayError.httpStatus" started.
◇ Test "五子棋落子 body 精确三键，坐标 0..14" started.
◇ Test "五子棋棋盘不是 15x15 时解码失败，不渲染脏棋盘" started.
◇ Test "你画我猜 state 解出角色与笔迹" started.
◇ Test "网关不可达：恰好重试一次，第二次成功即返回" started.
◇ Test "只有网关不可达类传输错误可重试" started.
◇ Test "21 点 state 解码（庄家暗牌 + 手牌）且轮到我" started.
◇ Test "avatar_url 空值/绝对地址/协议相对地址一律拒绝，回退占位头像" started.
◇ Test muteAndSpeakerOnlyAllowedDuringCall() started.
◇ Test lifeHealthNeverPretendsToBeActionable() started.
◇ Test dialingToConnectedToHangup() started.
◇ Test "HTTP 业务错误不自动重试" started.
◇ Test connectionLossEntersReconnecting() started.
◇ Test failureAndRemoteHangupAreTerminal() started.
◇ Test connectionHasRealActions() started.
◇ Test deferredAndServerMissingAreHonestlyMarked() started.
◇ Test everyItemHasAndroidSourceAndUniqueID() started.
◇ Test fourCategoriesMatchAndroidTitles() started.
◇ Test "第二次仍失败：原样抛出，绝不重试第三次" started.
◇ Test reconnectBackoffDoublesCapsAt30sWithJitter() started.
✔ Test notFoundMarksUnsupportedAndStopsRetrying() passed after 0.005 seconds.
✔ Test uncertainConflictIsRetriedVerbatim() passed after 0.005 seconds.
✔ Test dualAuthHeaders() passed after 0.005 seconds.
✔ Test envelopeSuccess() passed after 0.005 seconds.
✔ Test unauthorizedTriggersRefreshThenRetriesSameItem() passed after 0.005 seconds.
✔ Test envelopeUncertain() passed after 0.005 seconds.
✔ Test healthV2Detection() passed after 0.005 seconds.
✔ Test statusSuccessDecodesAndCarriesDualAuthHeaders() passed after 0.005 seconds.
✔ Test numberAndBoolTypes() passed after 0.005 seconds.
✔ Test healthAndPairDoNotCarryAccessToken() passed after 0.005 seconds.
✔ Test failureEnvelopePassesThroughFields() passed after 0.005 seconds.
✔ Test missingRefreshTokenReportsNotPaired() passed after 0.005 seconds.
✔ Test unauthorizedKeepsCodeFromEnvelope() passed after 0.005 seconds.
✔ Test uncertainConflict409MustRetryVerbatim() passed after 0.005 seconds.
✔ Test pairRejectsInvalidPairingToken() passed after 0.005 seconds.
✔ Test gatewayClientPutsIdempotencyKeyIntoBody() passed after 0.005 seconds.
✔ Test pairRejectionsAreDistinguishable() passed after 0.005 seconds.
✔ Test v1NotFoundAfterLegacyRetryIsConfigurationMismatch() passed after 0.005 seconds.
✔ Test envelopeFailureWithCode() passed after 0.005 seconds.
✔ Test travelPlanTwoWrappings() passed after 0.005 seconds.
✔ Test configurationMismatchIsFailedNotSilentDrop() passed after 0.005 seconds.
✔ Test endpointUnavailable404And405() passed after 0.005 seconds.
✔ Test endpointRegistryV2Only() passed after 0.005 seconds.
✔ Test rateLimitedAlsoBacksOff() passed after 0.005 seconds.
✔ Test v2OnlyEndpointNotFoundDegradesSilently() passed after 0.005 seconds.
✔ Test retryKeepsIdempotencyKeyAndBacksOff() passed after 0.005 seconds.
✔ Test writePathDTOsTolerateMissingAndUnknownFields() passed after 0.006 seconds.
✔ Test okTrueWithUncertainFlagIsPlainSuccess() passed after 0.007 seconds.
✔ Test v1NotFoundRetriesLegacyPrefixOnce() passed after 0.007 seconds.
✔ Test wsEventIdempotency() passed after 0.007 seconds.
✔ Test timelinePageDecode() passed after 0.007 seconds.
✔ Test callFrameBase64RoundTrip() passed after 0.008 seconds.
✔ Test offlineBacklogOfTwentyWritesDrainsInOrderExactlyOnce() passed after 0.008 seconds.
✔ Test refreshAuthDecodesSession() passed after 0.008 seconds.
✔ Test unknownFieldsIgnored() passed after 0.008 seconds.
✔ Test snakeCaseVerbatim() passed after 0.008 seconds.
✔ Test writePathMethodsUseVendorPathsAndRequestBodies() passed after 0.009 seconds.
✔ Test missingOptionalFieldsDoNotThrow() passed after 0.008 seconds.
✔ Test devicesPayloadTwoShapes() passed after 0.008 seconds.
✔ Test transportFailureSurfacesAsUnreachable() passed after 0.008 seconds.
✔ Test successWithoutDataIsDecodingFailure() passed after 0.008 seconds.
✔ Test themeAndPaletteMatchAndroidEnumSurface() passed after 0.005 seconds.
✔ Test tokenRuleMatchesServerPattern() passed after 0.005 seconds.
✔ Test "长请求超时常量对齐文档的 90s" passed after 0.005 seconds.
✔ Test rejectsShortToken() passed after 0.005 seconds.
✔ Test parsesNativeRoomLink() passed after 0.005 seconds.
✔ Test "建房与游戏建房按 90s 发出；普通写请求仍走默认超时" passed after 0.005 seconds.
✔ Test missingFieldsAreFilledWithDefaults() passed after 0.005 seconds.
✔ Test rejectsInvalidCharacters() passed after 0.005 seconds.
✔ Test rejectsNonRoomPath() passed after 0.005 seconds.
✔ Test rebuildsRoomLinkFromCodeWithBasePrefix() passed after 0.005 seconds.
✔ Test heartbeatAndHandshakeConstantsMatchAndroid() passed after 0.005 seconds.
✔ Test stopAudioAndHangupFramesDecode() passed after 0.005 seconds.
✔ Test webSocketURLResumeReplacesTicket() passed after 0.005 seconds.
✔ Test inboundAudioUsesDataAndMime() passed after 0.005 seconds.
✔ Test parsesRoomLinkBehindGatewayPrefix() passed after 0.005 seconds.
✔ Test callFrameEncodesDataURLAndDecodesLegacyField() passed after 0.005 seconds.
✔ Test allFixturesDecode() passed after 0.009 seconds.
✔ Test defaultsWhenNothingStored() passed after 0.005 seconds.
✔ Test pairRequestOmitsUnreadDeviceID() passed after 0.005 seconds.
✔ Test wavHeader44Bytes16kHz() passed after 0.009 seconds.
✔ Test webSocketURLDerivedFromJoinTicket() passed after 0.005 seconds.
✔ Test "终局快照识别胜负并给出结果文案" passed after 0.005 seconds.
✔ Test bareAndPrefixedPaths() passed after 0.005 seconds.
✔ Test statusRealGatewaySuccessDecodes() passed after 0.005 seconds.
✔ Test gamesDecodeBothShapes() passed after 0.005 seconds.
✔ Test audioUtteranceDecodeAcceptsLegacyAndMeasured() passed after 0.005 seconds.
✔ Test nilInputsProduceSafeOfflineSnapshot() passed after 0.005 seconds.
✔ Test "404/405 走既有 endpointUnavailable 分层" passed after 0.005 seconds.
✔ Test missingDirectoryReturnsZero() passed after 0.005 seconds.
✔ Test unknownServerEventIsIgnoredNotThrown() passed after 0.005 seconds.
✔ Test "410 链接过期按 HTTP 状态透出，不吞成空局面" passed after 0.005 seconds.
✔ Test "棋盘结构漂移（2x3）解码即失败，不渲染脏棋盘" passed after 0.005 seconds.
✔ Test webSocketURLRejectsInvalidRoomURL() passed after 0.005 seconds.
✔ Test "海龟汤 give_up body 只有 action，解出即终局文案" passed after 0.005 seconds.
✔ Test audioUtteranceUsesMeasuredFieldNames() passed after 0.005 seconds.
✔ Test executionPathFallsBackToHealth() passed after 0.005 seconds.
✔ Test "message 是原生错误码时抛 NativeGameError（含 xiangqi 不可用）" passed after 0.005 seconds.
✔ Test "state 按 vendor 契约解码并读 GET 路径" passed after 0.005 seconds.
✔ Test buildsFromStatusAndHealth() passed after 0.005 seconds.
✔ Test "骰子 method=cup 与 hold 的 body 键集精确" passed after 0.005 seconds.
✔ Test controlFramesMatchAndroidPayloads() passed after 0.005 seconds.
✔ Test "partner.avatar_url 相对路径按房间 origin 解析为绝对 URL" passed after 0.005 seconds.
✔ Test "strokes body 键集 {action,strokes}，笔画只有 color/width/points" passed after 0.005 seconds.
✔ Test "角色不符错误码可被客户端识别" passed after 0.005 seconds.
✔ Test "落子 POST action，body 只有 action/row/column 三键" passed after 0.005 seconds.
✔ Test "legacy room 路由不能构造原生客户端" passed after 0.005 seconds.
✔ Test pairRealGatewaySuccessDecodes() passed after 0.005 seconds.
✔ Test removesContentsButKeepsDirectory() passed after 0.005 seconds.
✔ Test "rematch 可选 force/difficulty/human_side 只在显式传值时出现" passed after 0.005 seconds.
✔ Test roundTripKeepsAllFields() passed after 0.005 seconds.
✔ Test readyFrameDecodesNestedRoomAndCall() passed after 0.005 seconds.
✔ Test resetAppearanceKeepsNonAppearancePreferences() passed after 0.005 seconds.
✔ Test "中文 message 不是错误码，仍走 GatewayError.httpStatus" passed after 0.005 seconds.
✔ Test "骰子 state 解码；roll 缺省不带 method 键" passed after 0.005 seconds.
✔ Test "只有网关不可达类传输错误可重试" passed after 0.004 seconds.
✔ Test "rematch 返回新 ticket，body 为空对象、带 Origin" passed after 0.005 seconds.
✔ Test "网关不可达：恰好重试一次，第二次成功即返回" passed after 0.005 seconds.
✔ Test "骰子终局由 finished/winner 判定并给出胜负文案" passed after 0.005 seconds.
✔ Test "你画我猜超时终局文案取自 timed_out" passed after 0.005 seconds.
✔ Test "avatar_url 空值/绝对地址/协议相对地址一律拒绝，回退占位头像" passed after 0.005 seconds.
✔ Test "五子棋棋盘不是 15x15 时解码失败，不渲染脏棋盘" passed after 0.005 seconds.
✔ Test muteAndSpeakerOnlyAllowedDuringCall() passed after 0.004 seconds.
✔ Test corruptDataFallsBackToDefaults() passed after 0.005 seconds.
✔ Test lifeHealthNeverPretendsToBeActionable() passed after 0.004 seconds.
✔ Test "HTTP 业务错误不自动重试" passed after 0.004 seconds.
✔ Test connectionLossEntersReconnecting() passed after 0.004 seconds.
✔ Test dialingToConnectedToHangup() passed after 0.004 seconds.
✔ Test failureAndRemoteHangupAreTerminal() passed after 0.004 seconds.
✔ Test connectionHasRealActions() passed after 0.004 seconds.
✔ Test everyItemHasAndroidSourceAndUniqueID() passed after 0.004 seconds.
✔ Test reconnectBackoffDoublesCapsAt30sWithJitter() passed after 0.004 seconds.
✔ Test "第二次仍失败：原样抛出，绝不重试第三次" passed after 0.005 seconds.
✔ Test deferredAndServerMissingAreHonestlyMarked() passed after 0.004 seconds.
✔ Test fourCategoriesMatchAndroidTitles() passed after 0.004 seconds.
✔ Test unauthorizedRefreshesThenRetriesOnce() passed after 0.009 seconds.
✔ Test "你画我猜 state 解出角色与笔迹" passed after 0.005 seconds.
✔ Test refreshEndpoint404KeepsTokensAndReportsUnsupported() passed after 0.009 seconds.
✔ Test refreshFailureClearsTokensAndThrows() passed after 0.009 seconds.
✔ Suite "longRequest" passed after 0.010 seconds.
✔ Suite "GameRoomLink" passed after 0.010 seconds.
✔ Suite "realGatewayFixturesDecode" passed after 0.010 seconds.
✔ Suite "Settings 临时缓存清理" passed after 0.010 seconds.
✔ Suite "Settings 诊断组装" passed after 0.010 seconds.
✔ Suite "nativeGame" passed after 0.010 seconds.
✔ Suite "CallProtocol" passed after 0.010 seconds.
✔ Suite "CallStateMachine" passed after 0.010 seconds.
✔ Suite "Settings 清单（Android 逐项可找到）" passed after 0.010 seconds.
✔ Suite "transportRetry" passed after 0.010 seconds.
✔ Suite "Settings 存储与主题" passed after 0.010 seconds.
✔ Test concurrentDrainsDoNotDuplicateSends() passed after 0.009 seconds.
✔ Test "guess body 键集 {action,guess}，空串本地拒绝" passed after 0.005 seconds.
✔ Test concurrentUnauthorizedRefreshesExactlyOnce() passed after 0.010 seconds.
✔ Test "海龟汤 state 解出公开题面与条目，hint body 只有 action" passed after 0.005 seconds.
✔ Test "21 点 hit/stand body 只有 action 一键" passed after 0.005 seconds.
✔ Test "21 点 state 解码（庄家暗牌 + 手牌）且轮到我" passed after 0.005 seconds.
✔ Test urlSessionTransportSmokeAndConnectionFailureMapping() passed after 0.010 seconds.
✔ Test "五子棋落子 body 精确三键，坐标 0..14" passed after 0.006 seconds.
✔ Test concurrentWaitersSeeNewTokenAfterRefresh() passed after 0.011 seconds.
✔ Test "五子棋 state 解码且 15x15 结构校验通过" passed after 0.007 seconds.
✔ Suite "nativeGameVariants" passed after 0.012 seconds.
✔ Test run with 129 tests in 12 suites passed after 0.012 seconds. 129/129；App 侧新增 （CallModel/CallView/CallAudioEngine）+ 首页入口 +  麦克风/后台音频， → **BUILD SUCCEEDED**。无真机：30 分钟/切网/互通未验（见 05 §7 T12）。

## M14a 计数（2026-12-07）

`./Scripts/swift-test.sh test` → **320 条测试 / 27 套件全绿**（M14b 追加 `UserFacingError.Tests.swift` 15 条：401/403 重新配对、超时/离线/DNS 可重试、ok:false 透传脱敏、uncertain、未知兜底、原始 JSON 不进 UI）（M13b 291/26；本批 +14：`OutboxPersistence.Tests.swift` 落盘 14 条 = 入队落盘/启动重放顺序/同键去重/跨重启去重/损坏备份/版本不识别/legacy 迁移/上限 FIFO+日志/原子写无残留/写盘失败回滚/出队删除持久化/终态跨重启/空队列/40 并发）。

## M13b 计数（2026-12-07）

./Scripts/swift-test.sh test → 291 条测试 / 26 套件全绿（M13a 为 259/23；本批 +32：
System App 图标与切换计划 8 + System OKLCH 主题引擎 14 + System 定位授权与定位点校验 10）。
判定点为 OKLab 参考值、sRGB↔OKLCH 往返 <1e-6、动态色板 WCAG 地板（浅 5.2 / 深 5.6 / on-accent 4.5）、
经纬度范围与时间/精度门；App 层三页与图标资源走模拟器 xcodebuild build 验证（不改包内测试）。

## M14c 启动性能审计（2026-12-07）

- `./Scripts/swift-test.sh test` → **620 条测试 / 62 套件全绿**（M24 tint 统一 +7/+1；M23a 健康只读 +20 条 / +1 套件；M22 设置内搜索三区段 +26 条 / +1 套件；M20 设置搜索拼音层 / 大白话同义簇 / M19 子页索引 +13 条 / +3 套件；M19 图标切换纯逻辑 +12 条 / +1 套件；M18 地图子面板数据源 +15 条 / +1 套件；M17 位置共享 +22 条 / +1 套件；M16b Outbox 消费端 +3；M16a 通知业务联动 +8；M15b 设置搜索 +27/+4；M15a 追加 CallMediaPolicy 14 条 + 复审修复 2 条；此前 M14b 320/27 + `PerformanceTrace.Tests.swift` 10 条：阶段累计 / 乱序排序 / 未打点容错 / 空快照 / 可关闭不记录 / 重复阶段 / 早于起点钳 0 / 序列化往返 / 格式化 / 重置）。
- `./Scripts/swift-test.sh test` → **620 条测试 / 62 套件全绿**（M24 tint 统一 +7/+1；M23a 健康只读追加 `Health.Tests.swift` 20 条 / 1 套件；M22 设置内搜索三区段 `SettingsSearchBuckets.Tests.swift` 26 条 / 1 套件：四桶标签逐字对齐 `SearchResultBucket`、14/14/19 条目归属与 122 条唯一 id、groupOrderMap 4/5/6/7/8、47 条全 `.notLinked`（与 `.notMigrated` 区分）、同条目跨 bucket 同分（1200/950/760/740/420+boost 不变）、桶过滤 / MY_RECORDS 恒空 / 多词 AND / limit / 排序）。
- `xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath /tmp/dd-m14c build` → `** BUILD SUCCEEDED **`（整份日志 `/tmp/m14c-build.log`，`grep -c 'error:'` = 0）。
- `grep -rE '^import (SwiftUI|UIKit|AppKit)' CompanionKit/Sources | wc -l` = 0（R4）；`plutil -lint` pbxproj/Info.plist 均 OK（本轮未新增 pbxproj 对象）；`sh Scripts/check-docs.sh` exit=0 / 0 ERROR。
- 模拟器冷启动打点（`[LaunchTrace]`，iPhone 17 模拟器；含系统噪声，仅作趋势参考）：
  - 修前 3 次：首帧 110.5 / 116.4 / 126.0 ms，配对就绪 137.4 / 146.8 / 157.3 ms（另一次安装后首启 292.5 / 362.7 ms）。
  - 修后 3 次：首帧 132.9 / 107.9 / 105.2 ms，配对就绪 165.3 / 137.2 / 135.7 ms。
  - 结论：被移走的同步块（UserDefaults 读 + JSON 解码 + URLSession 构造 + 目录查询）量级个位数毫秒，落在模拟器运行间波动内，**不以数值声称提速**；可证的是这些调用已不在首帧路径上（结构审计 + 代码位置）。
- 未验证：真机冷启动耗时（禁真机）、Instruments App Launch 模板未接入、主线程停滞（hang）检测未做。


## M17 位置共享（2026-12-07）

| 层 | 文件 | 覆盖 |
|---|---|---|
| 纯逻辑 | `CompanionKit/Sources/CompanionKit/System/LocationSharePolicy.swift` | 三档采样参数（AdaptiveLocationEngine.kt:353-370）、功率模式分支（MotionGeofenceEngine.kt:459-493）、重复帧去重（LocationShareService.kt:442-483）、上传闸门（:487-493）、停止条件（:113-116/:220-225/:304-326）、POST /location 上报体（mobile_gateway.py:2172-2185） |
| 单测 | `CompanionKit/Tests/CompanionKitTests/LocationShare.Tests.swift` | 23 条 / 1 套件「Location 共享策略」：采样 1、功率模式 4、重复帧 4、上传闸门 5、停止条件 4、上报体 3、球面距离 1、**2026-12-10 撤销回执 1**（`/location/revoke` 回执三分支：`revoked:true` 才说已清空、`false` 说未清空、缺字段/`null` → 「以服务端回执为准」，判定在 `System/LocationRevokePolicy.swift`） |
| App | `CompanionApp/System/LocationShareController.swift` + `LocationSettingsView.swift` | CoreLocation 适配、权限三态、开关持久化、退后台/退出配对停止；**2026-12-10 清空云端位置（隐藏行踪）**：`.confirmationDialog` 二次确认 → `GatewayClient.locationRevoke()` → 复用 `stop(reason: .userTurnedOff)` 停本机上报 → 中文结果（本机停止 ≠ 云端已清空）；App 层无自动化测试 target ⇒ 不新建，只做 `xcodebuild` 构建验证，**真机未验** |

> 门禁：`./Scripts/swift-test.sh test` → **595 tests / 57 suites**；`xcodebuild ... build` → BUILD SUCCEEDED（`grep -c 'error:'` = 0）。

### M67（2026-12-12）：陪伴通知降噪、纯浅/深色 Apple 美学与省电联动、全新扁平图标与「我会牵起你的手」CEP v2 互动

| 项 | 证据 |
|---|---|
| CompanionKit 单测 | `M67AestheticsPowerAndTouch.Tests.swift`（+3 测试 / +1 套件）：`./Scripts/swift-test.sh` **1297 tests / 152 suites passed** |
| 插件单测与实装 | `astrbot_plugin_touch_companion` `pytest` 3/3 passed；已热加载至 AstrBot（`cep_connected=true, image_backend_ready=true`）；`astrbot_plugin_private_companion` **ZERO DIFF** |
| 构建与合规 | `xcodebuild -configuration Release -destination 'generic/platform=iOS'` **BUILD SUCCEEDED**；R4_OK / ATS_OK / CFBundleDisplayName=陪伴空间 / 90-120 / plutil 5 文件 OK / check-docs 0E/0W / ZERO_LEAK_OK |

### M68（2026-12-14）：CEP 生态插件未安装自动无感隐藏

| 项 | 证据 |
|---|---|
| CompanionKit 单测 | `M68CEPEcosystemGating.Tests.swift`（+4 测试 / +1 套件）：`./Scripts/swift-test.sh` **1301 tests / 153 suites passed** |
| 构建与合规 | `xcodebuild -configuration Release -destination 'generic/platform=iOS'` **BUILD SUCCEEDED**；PRIVATE_COMPANION_ZERO_DIFF_CONFIRMED / R4_OK / ATS_OK / 90-120 / plutil 5 文件 OK / check-docs 0E/0W / ZERO_LEAK_OK |

## M25 一起看增强（2026-12-07）

- ./Scripts/swift-test.sh test → **620 条测试 / 62 套件全绿**（M25 追加 WatchTogetherEnhance.Tests.swift 26 条 / 4 套件：一起看通知事件 7、清晰度标签 5、画中画 9、media_ready 解码 5；M24 tint 统一为 523/46）。
- App 侧：xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath /tmp/dd-m25 build → BUILD SUCCEEDED；新增 CompanionApp/Together/WatchPictureInPictureController.swift（pbxproj 已登记），WatchTogetherView/Model 改清晰度胶囊/画中画/通知触发。
- 未验：真机 PiP 起停与 PiP 窗口后台存活、一起看通知真实投递（模拟器无真机通知栏）。

### M26 游戏大厅（2026-12-07）

- `./Scripts/swift-test.sh test` → **620 条测试 / 62 套件全绿**（M26 追加 17 条 / 3 套件：`GameLobby.Tests.swift` 2 套件 = 分类五值与 19 条目录（10 条）、徽章规格与 19 棋种三元色（7 条）；`HapticEmotion.Tests.swift` 1 套件 = 7 情绪/原语/波形/档位倍率/强度夹取（6 条））。
- `xcodebuild ... -derivedDataPath /tmp/dd-m26 build` → 见本轮验收记录；R4 grep = 0。
- **M28（2026-12-07）**：`./Scripts/swift-test.sh test` → **620 条测试 / 62 套件全绿**（M28 追加 `SettingsSheets.Tests.swift` 24 条 / 5 套件：通知引导授权/拒绝/静默/文案、7 样本与 20 条 FIFO 与零原文报告、配对 6 步逐字、头像 512 与壁纸 1080×1920 与行文案、头像采样兜底/72 槽/stride/种子驱动动态色板；`Settings.Tests.swift` +1 条本地媒体字段默认值与重置清空）。


- **M29（2026-12-07）**：`./Scripts/swift-test.sh test` → **643 条测试 / 64 套件全绿**（M29 追加 `MapPlaces.Tests.swift` 23 条 / 2 套件：A10 常用地点面板 11 条〔距离紧凑格式三档边界、类型四档与未知回落 custom、id 升序无过滤、有无当前定位两种行投影、三态+不可用态、上游文案逐字、表单两条校验与编辑往返半径夹取、别名中英逗号/去空/截 8、滑杆 10 档〕；A18 三级反地理编码 12 条〔分级去重拼接、描述回落截 3 段、按 tier 顺序跳过占位、附近地点 1.8 倍半径阈值、坐标人文文案南北纬、占位清单、清洗开发术语、100m 网格缓存键与往返、pick 顶层优先嵌套、3.5s 超时常量〕，全部打生产类型）。

- **批次③ P1 缺口收尾（2026-12-10）**：`./Scripts/swift-test.sh test` → **全绿**（该轮计数未单独留存，当前基线见 §3 表格：1095 条 / 124 套件；本切片 +6 条 / +1 套件「Map 常用地点表单校验与写路径（A10 可写）」：空/空白名拒绝、纬度越界/经度越界/非数字拒绝、±90/±180 边界合法且名字 trim、条目↔`SavedPlace` 转换保留 id/created_at/updated_at、真实 SQLite 库上「新增后编辑」仅 1 行且 created_at 不变、删除后空库）；generic iOS build（`/tmp/dd-p3build`）→ **BUILD SUCCEEDED**（`error:` = 0）。
- **M46（2026-12-10）**：`./Scripts/swift-test.sh test` → **1084 条测试 / 123 套件全绿**（本切片 +5 条 / +1 套件「M46 坐标换算（CoordinateTransform）」：天安门 WGS84→GCJ02 与上游期望值误差 <1e-5°、东京境外四入口原样、BD09 链式对齐 <1e-12° 且与上游期望值一致、WGS84→GCJ02→WGS84 往返残差 <1e-6°（北京/上海/深圳）、NaN/±90/±180/越界不崩）；`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' build` → **BUILD SUCCEEDED**（EXIT 0，`error:` = 0）。R4 平台框架 import grep = 0。
- **M31（2026-12-07）**：`./Scripts/swift-test.sh test` → **M31 当轮实测全绿**（M31 追加 `LanDiscovery.Tests.swift` 26 条 / 1 套件：服务类型字面量带尾点与 NWBrowser/NetService 两种形式、`_http` 名称过滤 companion/astrbot/reality、私网主机过滤（RFC1918/CGNAT/link-local/IPv6 ULA/私网后缀/单标签/畸形 IPv4）、host:port 去重后写覆盖、serviceLost 按名删多条、companion/astrbot/6322 优先排序、baseURL 逐字拼装、两布尔状态机与 6s 超时窗口的 combine 压制语义、上游文案逐字）。
- **M32（2026-12-07）**：`./Scripts/swift-test.sh test` → **694 条测试 / 68 套件全绿**（M32 两处遗留接线追加 5 条 / 1 套件：① A10 首页「常用地点」信号接线——`HomeQuickSignals.Tests.swift` +2（savedPlaces 由 .notWired 改 .wired(.savedPlacesSheet)、入口字段与上游注册表逐字一致、降级说明归 M29 面板 `noDataSourceReason` 且其余三入口仍 notWired）；② M25 一起看顶栏全屏按钮——`WatchTogetherEnhance.Tests.swift` 新增「一起看全屏（M32 补 M25 遗留）」3 条（上游文案逐字、入口显隐跟随媒体载入、沉浸式容器仅全屏态）。真机全屏/PiP 未验；iOS 仅 Portrait（Info.plist 禁改）→ 竖屏全屏降级）。

## M33 追加（2026-12-07）

- HealthUpload.Tests.swift **23 条 / 1 套件**：snake_case 键逐字（request_id/captured_at/in_bed_min/duration_min）、缺失指标省略而非写 0、空日裁剪、倒序 + 30 天上限、同日去重、时区相关 YYYY-MM-DD、固定 source、响应缺失字段容忍/未知字段忽略、端点登记与 request_id 映射、探测三分类、可用才入队、不可用只留存、不可达 retryLater、空数据 nothingToUpload、重放复用 request_id 并清空留存、仍缺失时保持留存。
- ImageAuth.Tests.swift **12 条 / 1 套件**：绝对/裸路径解析、拒绝协议相对与非 http(s) 与控制字符、无 origin 失败、同源归一（默认端口/大小写）、同源双鉴权头 + 缓存键、令牌裁剪、跨源不带头、无令牌不带头、失败分类。
- 端点总数断言 38 → **39**（ContractTests.swift）。
- 累计：**886 条测试 / 95 套件全绿**（./Scripts/swift-test.sh test；M12c 真实数据源追加 M12cIndoorDataSource.Tests.swift 26 条 / 4 套件：viewbox 四数/两数/异常解析、非 640x440 的 x/y/w/h 归一化、anchor 640x440 口径差异、缺字段/类型不符容错、空数组不伪造房间、脱敏回包样例）。

## M35 追加（2026-12-07）：V2 能力位门控

- 新套件：`V2CapabilityGating.Tests.swift` 8 条 / 1 套件（`ScriptedHTTPTransport` 假 transport，不真连网）。
- 覆盖（**M38 反转后**）：7.5.7 `/health` 样本 ⇒ 不再整块置 false、五个能力位保持乐观 true（原 `explicitV1Pure` 断言已改）；404 后同实例再调**零请求**；
  按 serverURL 隔离；moment `savedLocalOnly` 语义；travel plan 四方法 method/query/`idempotency_key`；
  travel event 归一（六位小数 + 轨迹 64 上限）与回显降级；presence 成功/降级两路；`/moment` Outbox 转 unsupported 终态。
- 当前总数：**886 条 / 95 套件**（M41 追加 `M41AppWiring.Tests.swift` 23 条 / 5 套件；M40 追加 `M40VisibleIncrement.Tests.swift` 43 条 / 8 套件：入口三态 6、动态目录 6、rematch 6、手记草稿 5、能力雷达 4、weather_code 6、error_code 7、圆角 3；M39 基线 768/75）。

## M36 追加（2026-12-07）：/health 与 /status 的能力位接线

- 新套件：`M36StatusCapabilityWiring.Tests.swift` 9 条 / 1 套件（沿用 `ScriptedHTTPTransport`，不真连网）。
- 覆盖：`/status.capabilities` 五个 V2 键驱动能力位 + `statusProbed`；**缺键不覆盖已有值**、显式 `false` 覆盖；
  status 侧 v1 样本不再整块置 false（**M38 反转**，原 `isV1Pure` 断言已删）；`isV2` 三条判据（`2.` 前缀 / presence / refresh_token，
  `execution_path` 不参与）；按 serverURL 隔离（A 降级不影响 B，切回 A 仍降级）；共享 cache 注入后第二个客户端零额外请求；
  降级文案逐字（四条 + 可用时 nil）；`map` 裸布尔 / `{available}` 对象 / 缺失三形态解码；`map` 来源（`status.map.available` 或 `capabilities.map`）。
- 当前总数：**886 条 / 95 套件**（M41 追加 `M41AppWiring.Tests.swift` 23 条 / 5 套件；M40 追加 `M40VisibleIncrement.Tests.swift` 43 条 / 8 套件：入口三态 6、动态目录 6、rematch 6、手记草稿 5、能力雷达 4、weather_code 6、error_code 7、圆角 3；M39 基线 768/75）。

## M38 追加（2026-12-08）：协议与能力位对齐（行为反转批）

- 新套件：`M38ProtocolAlignment.Tests.swift` 12 条 / 1 套件（纯解码 + 能力位 `@MainActor` 断言，不真连网）。
- 覆盖：`/status` 顶层 `features` 11 键全解析且与 `/health.features` 同类型、缺省 nil；`GameDescriptor` 8 个元数据键 + 旧五键形状 + `type`/`id` 兜底 `resolvedID`；`RoomCreateResult` 7 字段 + `resolvedUrl` 优先级 + 旧形状 nil；`MomentUploadResult` 别名 `pinned`/`pin_id`（契约键优先）；**v1 行为反转回归**（7.5.7 `/health`/`/status` 样本不再关能力位、显式 false 仍覆盖）；`games` 三流推断（engine / `native_v2:` 前缀 / `external_plugin`）与「未 ready 不算可用」；`healthSnapshotSupported` 只由运行时应答改写。
- 旧断言的改动（不是删测试而是在新口径下重写）：`V2CapabilityGating.Tests.swift` ①②、`M36StatusCapabilityWiring.Tests.swift` ③④。
- 累计：**886 条测试 / 95 套件全绿**（M40 基线 837/86）。

## M39 测试增量（2026-12-08）

- 新增 `Tests/CompanionKitTests/M39NetworkSelfHealing.Tests.swift`：**26 条 / 3 套件**。
  - 套件「M39 地图聚合包」9 条：请求计划（lite / include_bootstrap / If-None-Match）、2xx 解码 + ETag 归一、**304 命中不重复解析**（请求 2 / 解码 1）、304 无缓存抛错、**404 并发降级三条老端点**（首轮 4 请求、次轮 3 请求、合并优先级）、2xx 无哨兵键降级、401 上交、reset 后可重走聚合、lite 不请求 bootstrap。
  - 套件「M39 局域网优先竞速」8 条：150ms 常量、LAN 先赢且公网不探测、有 LAN 时公网探测在 150ms 后、无 LAN 不延迟、LAN 全失败公网兜底、LAN 判定、1.5s 合并窗口、去重/空候选。
  - 套件「M39 鉴权终态与地图 401 熔断」9 条：403 终态清屏、404/405 终态留令牌、410 终态、5xx 非终态、四码映射纯函数、熔断窗口/冷却、归零条件、单飞与窗口淘汰、JS 桥 onAuthExpired 解析。
- 既有 `AuthCoordinator.Tests.swift` 的 404 用例语义随 M39 更新为 `authExpired(.refreshEndpointMissing)`（条数不变）。
- 既有 `Map.Tests.swift` 桥方法计数 13 → 14（新增 onAuthExpired），改 2 条断言、测试条数不变。

## M42 追加（2026-12-08）：首页氛围条轮询 / 深链棋盘再来一局

- 新增 `Tests/CompanionKitTests/M42LeftoverWiring.Tests.swift`：**13 条 / 2 套件**（纯逻辑，不真连网）。
  - 套件「M42 首页氛围条轮询」6 条：默认 60s 与非法间隔回落、连续失败 2×/4×/8× 且 300s 封顶（永不小于基础间隔）、`begin/end` 幂等启停（重复可见不叠任务）、失败保留上一次天气并累加计数、成功无天气（presence fallback）保留旧值、成功替换并清零失败计数（WMO 码仍优先）。
  - 套件「M42 深链棋盘再来一局」7 条：持久化键与大厅写入口径一致、深链有 room_id 可用且请求体 snake_case（`game_type`/`request_id`）、深链无 room_id 如实禁用且中文文案逐字、非法 room_id 不拼坏路径、缺 game_type 入口兜底棋种、404/405（`endpointUnavailable`/404/405）仍回落建房而 500/传输/配置错上抛、大厅入口沿用 M41 决策不回退。
- App 层验证走 `xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -derivedDataPath /tmp/dd-m42 build` → **BUILD SUCCEEDED**；SwiftUI `.task` 取消、真机轮询节奏与真实网关 presence 未验。

**当前基线：1121 tests / 126 suites 全绿**（批次③ P1 本地持久层追加 `Store.Tests.swift` 14 条 / 1 套件：空库迁移到最新版且 user_version 正确、重复迁移幂等、迁移失败回滚、saved_places CRUD（毫秒时间戳精度/中文名/空 aliases）、upsert 去重、delete、UPDATE 型归一化演示步、内存库全流程、坏库文件不崩溃、事务回滚、缺列取值 nil、InMemory 仓储降级、AppDatabase(:memory:) 就绪）（M45 追加 43 条 / 5 套件：Kalman 滤波 11 + 轨迹去重 10 + 诊断快照 6 + 崩溃记录 6 + 徽章字形 10；M42 追加 13 条 / 2 套件；M18 三块只读面板接真实数据源 +26/+1：sync_fields.nodes / presence / user_live_context.user_trail（≤120 抽样）/ .privacy 的 DTO 容错、非法坐标丢弃、空数组空态、只读隐私文案、面板三态；M12c 基线 886/95）。M18 同时更新 02-code-map.md §1.11/§2.1、04-protocol.md §4.2、15-v2-capability-gating.md §7.9 表；App 构建 `xcodebuild … -destination 'generic/platform=iOS'` → BUILD SUCCEEDED。（M18 三块只读面板接真实数据源 +26/+1：sync_fields.nodes / presence / user_live_context.user_trail（≤120 抽样）/ .privacy 的 DTO 容错、非法坐标丢弃、空数组空态、只读隐私文案、面板三态；M12c 基线 886/95）。M18 同时更新 02-code-map.md §1.11/§2.1、04-protocol.md §4.2、15-v2-capability-gating.md §7.9 表；App 构建 `xcodebuild … -destination 'generic/platform=iOS'` → BUILD SUCCEEDED。

## P1 beta.5 对齐追加（2026-12-10）

- 新增 CompanionKit/Tests/CompanionKitTests/P1Beta5Alignment.Tests.swift：**17 条 / 5 套件**（纯逻辑，不真连网）。
  - 套件「P1-beta5 (1) /health.capabilities 并集」5 条：只有 capabilities、只有 features、两侧冲突任一 true 胜、两侧都缺保留旧值、缺失/类型不符不抛错且不清零。
  - 套件「P1-beta5 (2) 地图兜底 cookie 与 /map 前缀幂等」2 条：mc_map_sid 合成 cookie；base 为 /、/map、/map/、/map/map 时 URL 只出现一层 /map，healthRequest 为 /map/health。
  - 套件「P1-beta5 (3) presence_update 回写地图可用态」5 条：未探测时回写、已探测不覆盖、gating=false 恒 false、缺键不覆盖、不同 serverURL 隔离。
  - 套件「P1-beta5 (4) GeoPoint 长/短键兼容」4 条：长键、短键、混用（两向）、全缺不崩。
  - 套件「P1-beta5 (5) Moment 幂等契约」1 条：同 payload 重放只有 1 条出站记录、幂等键与 body 保持不变、走 idempotency_key。
- 既有 Map.Tests.swift 兜底 cookie 断言名改 mc_map_sid（2 处，条数不变）。
- 累计：**1044 条测试 / 116 套件全绿**（P2 追加 14/2 后）。

## P2 beta.5 对齐追加（2026-12-10）

- 新增 CompanionKit/Tests/CompanionKitTests/P2Beta5Alignment.Tests.swift：**14 条 / 2 套件**（纯逻辑，不真连网）。
  - 套件「P2-beta5 (1) 静默续签注入门槛」10 条：服务端下发且域/路径/有效期有效的 cookie → refreshed 且可 reset 熔断；抛异常即便带看似有效 cookie 也只 failed(refreshThrew)；空 cookie → failed(noCookies)；仅合成兜底 cookie → failed(serverDidNotIssueCookie)；异域 cookie / 过期 cookie / 非 /map 路径 / 空 value → failed(noValidCookie)；/ 路径可用；熔断计数失败不归零、成功归零；成功/失败两条 JS 契约互斥且含 typeof 守卫与 try-catch。
  - 套件「P2-beta5 (2) Moment 幂等重放与回执」4 条：Outbox 401→刷新→重试两次调用幂等键逐字相同且 ≥32、body 不变；GatewayClient 线路体 idempotency_key 两次逐字相同；地图能力位 false ⇒ pin_to_map=false（true 时为 true）；回执解出 moment_id/delivered_to_chat/received_at。
- 累计：**1044 条测试 / 116 套件全绿**（此前 1030/114，本批 +14/+2）。
- **M9d（2026-12-10）小组件多尺寸 + 点按回首页**：`./Scripts/swift-test.sh test` = **1099 条 / 124 套件全绿**（此前 1095/124）。新增 4 条 / 0 新套件：`Widget.Tests.swift` +2（companion://home 常量可被 DeepLinkRouter 解析成 .home 的闭环；纪念日「尚未接入」中性文案且不含「已同步」）、`M43DeepLinkRouting.Tests.swift` +2（companion://home 大小写/尾斜杠/URL 入口三路径；未知目标与空串降级逐字不变）。App 层接线（AppRouter.apply(.home) 回 Tab 0、widgetURL 实际点按唤起）不进本测试目标，走 `xcodebuild -allowProvisioningUpdates` 编译验证（BUILD SUCCEEDED，0 error）；真机未验。



- **P1 两个可见缺口（2026-12-10）**：切片 A 通知前台展示——`CompanionApp/System/NotificationCenterAdapter.swift` 的 `CompanionNotificationDelegate` 补 `userNotificationCenter(_:willPresent:withCompletionHandler:)`，前台返回 `[.banner, .sound, .list]`；复核全仓无「前台不打扰/安静时段」既有策略，未新增权限、未改 Info.plist/entitlements（0 新测试）。切片 B 纪念日本地库——`Store/Migrations.swift` v3 建 `anniversaries`（上游 `Entities.kt:208-215` 列对齐 + 附加 created_at_ms/updated_at_ms，幂等）、`Store/Daos/AnniversaryStore.swift` DAO、`Home/AnniversarySchedule.swift` 每年同日倒数纯逻辑、`WidgetSnapshot` 增 `anniversary_date_iso`（可选键，老快照不崩）、`WidgetSharedStore.publishAnniversary` 只写标题+日期、小组件有数据显示「标题 · 还有 N 天」无数据仍「尚未接入」、`HomeQuickSignals` 纪念日改 wired + 首页 `AnniversaryPanelView` 本机编辑面板 + `HomeModel` 发布。新增 `Anniversary.Tests.swift` 14 条 / 2 套件。`./Scripts/swift-test.sh test` → 1113 条 / 126 套件；generic iOS build → BUILD SUCCEEDED（0 error）。真机未验：前台 banner 实际展示、小组件渲染与 App Group、纪念日面板交互。

- **首页氛围条接真实纪念日 + 游戏徽章字形接 catalog（2026-12-10）**：两切片均为 App 层接线，**无新增测试、总数仍 1113 条 / 126 套件**。切片 A——`HomeModel.nearestAnniversary`（`private(set)`）在 `refresh()` 开头从本机 `anniversaries` 表读取并投影成 `AnniversaryItem` → `AnniversaryCountdownMath.resolveNearest`（Kit 已有纯函数，2/29 回落/并列取小同一口径），`HomeView.pulseLabel` 由写死 `nil` 改为消费该值（`isToday` 同步）；读库失败保留上一状态、空库/非法日期回落既有中性文案，不伪造「还有 N 天」；纪念日面板关闭后 `HomeModel.refreshLocalSignals()` 只回读本机库（零网络），不触发整轮 `/status`。切片 B——`GameEmblemBadge` 不再收 `emoji`，改按 `gameKind` + `displayName` 取 `GameEmblemGlyphCatalog.glyph(...)` 的 token 渲染（19 棋种定长双字缩写 + 未知按显示名推导 + 「棋」兜底），`GameLobbyModel.GameItem.emoji` 随之删除（唯一消费者消失）；`M45EmblemGlyph.Tests.swift` 10 条已覆盖字形目录本身。`./Scripts/swift-test.sh test` EXIT 0 →「Test run with 1113 tests in 126 suites passed」；`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -allowProvisioningUpdates build` → **BUILD SUCCEEDED**（`error:` = 0）。真机/模拟器视觉未验（徽章双字在 52pt 内的实际排版、氛围条长标题截断）。


## M46 追加（2026-12-10）：设置内搜索条目级跳转

- 切片范围：M22 的 47 条跨页/全局/小游戏搜索结果全部 `.notLinked`（搜到也跳不过去）→ 把**目标页在本机真实存在**的 15 条接成真实目标，32 条目标页仍不存在的保留 `.notLinked` 并逐条中文原因。
- Kit（纯逻辑，R4 无 UI import）：`Settings/SettingsModels.swift` 的 `SettingsSearchDestination` 新增 `.subpage(SettingsSubpage)`（设置内 4 个子页）、`.appPage(SettingsAppPage)`（首页 6 个功能页）、`.homeQuick(HomeQuickSignal)`（首页快捷面板）；新增 `targetIdentifier`（只由枚举 rawValue + 条目 id 组成，不随文案漂移）；`Settings/SettingsSearchBuckets.swift` 15 条改写目标 + 32 条原因更新（含小组件 M9d 已交付等陈旧原因）。
- App（复用既有导航，不新增框架）：`SettingsView` 接 `AppRouter`，`.subpage` 走根 `NavigationStack` 的 `.navigationDestination(item:)` push；`.appPage` 经 `AppRouter.openHomePage` / `apply(.gameLobby)` 切首页 Tab；`.homeQuick` 打开首页纪念日/常用地点面板；`HomeView` 在 `onAppear` 与 `onChange` 两处消费 `pendingHomeOpen`（冷启动/常驻两种时序）；`SearchCatalog` 增 `.anniversaries`/`.savedPlaces` 去向。
- 测试：`SettingsSearchBuckets.Tests.swift`（既有套件，0 新套件）替换「47 条全禁用」为「映射条目有真实目标 + 未接条目有中文原因」并新增 2 条：目标标识稳定性（15 条逐条锚定 `app.*`/`settings.healthSummary`/`home.quick.*`）、分区计数（跨页 1 / 全局 8 / 小游戏 6）与未移植棋种仍禁用。
- 实测：`./Scripts/swift-test.sh test` 首跑即绿 →「Test run with 1115 tests in 126 suites passed」（上一次基线 1113/126，本批 +2 / +0）；`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -allowProvisioningUpdates build` → BUILD SUCCEEDED（0 error）。真机/模拟器观感未验：跨 Tab 跳转的实际动画、首页 sheet 在切 Tab 后的呈现时序、搜索行徽标换组的视觉。

## 游戏手记草稿迁入 v4 `diary_entries` 追加（2026-12-10）

- 范围：把全仓唯一有真实读写方的「日记类」数据——游戏结算「存为手记草稿」（原 `Games/GameDiaryDraft.swift` 的单 JSON 文件 `game-diary-drafts.json`）——迁入本机 SQLite。`StoreMigrator` 追加 v4 建 `diary_entries`（16 列对齐上游 Room v5 `5.json`：id/title/content/mood_emoji/author_role/created_at_ms/updated_at_ms/tags_csv/weather_label/location_label/image_uri/audio_uri/is_pinned/is_draft/synced_at_ms/sync_moment_id）+ `index_diary_entries_created_at_ms`/`index_diary_entries_updated_at_ms` 两索引；`currentVersion` 3→4。新增 `Store/Daos/DiaryEntryStore.swift`（`DiaryEntryRepository` + `SQLiteDiaryEntryRepository`：all/upsert/delete/count），`Store/Models/LocalModels.swift` 增 `DiaryEntry`（R6 显式 snake_case `CodingKeys`）。列映射与 `gameType`/`outcome`/草稿 id 走 `tags_csv` 的决定见 [ADR-0006](07-decisions/ADR-0006-game-diary-drafts-into-sqlite.md)。
- 调用方：`GameDiaryDraftStore`（actor）对外形状保留（`save`/`drafts`/`count`/`fileName` 不变，仅由同步 `throws` 改为 `async throws`——现有 App 调用点本来就在 `await`），内部改走 DAO；`GameDiarySupport` 由 `RootModel.bootstrap` 注入主库。旧 JSON 首次读写时按草稿 id 去重导入并改名 `game-diary-drafts.json.migrated.bak`，损坏文件不删不改按空库。
- 测试（既有 `Store` 套件，0 新套件，+7 条）：`diaryEntriesTableHas16ColumnsInAndroidOrder`、`v3ToV4UpgradeKeepsExistingDataAndAddsDiaryEntries`、`diaryEntryRoundTripPreservesAllColumnsIncludingNulls`、`gameDraftTagsCSVRoundTripsGameTypeAndOutcome`、`gameDiaryDraftStoreMapsIntoDiaryEntriesWithoutFakeSync`、`legacyJSONImportsOnceAndBacksUpOriginalFile`、`corruptLegacyJSONIsPreservedAndTreatedAsEmpty`。
- 实测：`./Scripts/swift-test.sh test` EXIT 0 →「Test run with 1128 tests in 126 suites passed」（此前基线 1121/126，本批 +7 / +0）；`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -allowProvisioningUpdates build` → **BUILD SUCCEEDED**（`error:` = 0）。**真机/真实老库上的 v4 迁移与旧 JSON 导入未验证**（本仓无真机）。

## 鉴权过期终态（AUTH_EXPIRED）App 层接线追加（2026-12-10）

- 范围：Kit 的 `/auth/refresh` 四码终态（M39）此前在 App 层 **0 引用**（`authExpired`/`AuthCoordinator` grep = 0），token 过期后用户看不到中文说明、也没有重新配对入口。本批只做「终态 → 展示 + 导航」最小闭环，不新造并行错误体系。
- Kit（纯逻辑，R4）：新增 `Network/AuthExpiryPresentation.swift` —— `resolve(for:)` 收 `AuthCoordinatorError.authExpired`/`unauthorized`/`GatewayError.httpStatus(401)`；`message` 逐字取 `AuthExpiryReason.userMessage`；`recovery == .rePairing`。**不收**业务 403/404/405/410（能力层降级，docs/04 §3 铁律），`notPaired`/`refreshFailed` 也不收。
- App（复用既有 `@Observable` 通道，无第三方/无新全局单例）：`AppRouter` 增 `authExpiry`（`markPaired()` 清空）；`HomeModel` 在 `/status` 失败分支先行 `AuthExpiryPresentation.resolve`，终态时上报且状态卡标题用 Kit 文案；`RootView` 用顶层 `.overlay(alignment: .top)` 展示全 App 横幅 + 「重新配对」→ `RootModel.unpair()`（清 Keychain，R7）。未配对态保留说明、隐藏按钮。
- 测试（既有套件，0 新套件，+1 条）：`M39NetworkSelfHealing.Tests.swift` 的套件「M39 鉴权终态与地图 401 熔断」新增 `authExpiryPresentationResolution`：四码终态原因透传、文案逐字、401/`unauthorized` 收，`notPaired`/`refreshFailed`/404/`endpointUnavailable`/transport/URLError 不收。
- 实测：`./Scripts/swift-test.sh test` EXIT 0 →「Test run with 1129 tests in 126 suites passed」（此前基线 1128/126，本批 +1 / +0）；`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -allowProvisioningUpdates -derivedDataPath /tmp/companion-dd-auth build` → **BUILD SUCCEEDED**（`error:` = 0）。
- **未做/未验**：App 层无自动化测试 target（不新建）；终态检测只接首页 `/status` 一个网络入口（设置诊断、地图/游戏宿主尚未上报；横幅本身全 App 可见）；**真机未验** token 过期/撤销后的横幅出现、按钮回配对页、重新配对后横幅消失。

## 本机库对齐盘点追加（2026-12-10）

- 范围：本机 SQLite 持久层「对齐安卓口径」的盘点切片——按上游 Room v5 的 10 张表（`spec/01` §5.1 / `5.json`）逐表比对 iOS 现状，只给「有真实读写方」的表建库。**本批结论：不新增表、不新增迁移版本**（`StoreMigrator.currentVersion` 仍为 3）——第二轮逐表 grep 生产代码后，其余 8 张表在 iOS 均无读写方（逐表理由与未来切片见 `docs/05-feature-matrix.md` 本地库行）。
- 已对齐 2/10：`saved_places`（v1）、`anniversaries`（v3）；两者都是上游列的超集（多 `created_at_ms`/`updated_at_ms` 两列 + 索引，无缺列），`saved_places.kind`/`radius_meters`/`aliases_csv` 的 SQL 默认值与上游 Kotlin 默认值同口径；迁移版本 1→2→3 连续、无 v2 空档。
- 新增测试（既有 `Store` 套件，0 新套件，+6 条）：
  - `migrationVersionSequenceIsContiguousFromOne`：版本序列必须 1..N 连续、`currentVersion` = 末位、迁移名不重复（防「版本号跳号/空档」回归）。
  - `onlyAlignedTablesAreCreated`：`sqlite_master` 用户表恰为 `saved_places`/`anniversaries`——把「其余 8 表不建」的决定落成断言，将来建表必须同批改这条测试与 `docs/05`。
  - `savedPlacesColumnsAreSupersetOfAndroidRoomV5` / `anniversariesColumnsAreSupersetOfAndroidRoomV5`：`PRAGMA table_info` 逐列断言上游列名/类型/NOT NULL 全在、iOS 附加列固定为 2 个毫秒时间戳。
  - `declaredIndexesExistOnBothTables`：`PRAGMA index_list` 断言两表各 2 个索引名逐字存在。
  - `columnDefaultsMatchAndroidKotlinDefaults`：最小 INSERT 后读回默认值（custom/150/空串/wgs84 与 ✨/空 note/0 时间戳）。
- 实测：`./Scripts/swift-test.sh test` EXIT 0 →「Test run with 1121 tests in 126 suites passed」（上次基线 1115/126，本批 +6 / +0）。**未跑 xcodebuild**：只改 Kit 测试与文档，无 App 层改动。真机/已有用户库迁移行为未验（本批无新迁移）。


## 真机首次运行与验收清单（2026-12-10）

- **本仓第一次真机运行**（此前所有验证都是 Kit 单测 + 模拟器/generic build）：
  - 设备：<iOS-Device> / iPhone 12 Pro / UDID `<DEVICE_UDID>`（available, paired）；bundle `com.companion.space.CompanionApp`；team `<TEAM_ID>`。
  - 构建：`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'platform=iOS,id=<DEVICE_UDID>' -allowProvisioningUpdates -derivedDataPath /tmp/companion-dd build` → **BUILD SUCCEEDED**，`error:` 计数 **0**。
  - 安装：`xcrun devicectl device install app --device <DEVICE_UDID> <App.app>` → `App installed`。
  - 启动：`xcrun devicectl device process launch --device <DEVICE_UDID> --console com.companion.space.CompanionApp` → 无崩溃、无异常行；`[LaunchTrace] firstFrame 启动 96.9 ms（首帧 96.9 ms）`、`[LaunchTrace] pairingReady 启动 127.9 ms`。
  - 顺带否证一条旧担心：iPhone 12 Pro（系统最高远低于 deployment target 27.2）**能装能启**，未出现版本拒装。
  - **口径**：以上只证明「能装、能启、首帧无崩」。下列交互项与能力项**尚未验**，任何文档/对用户说明都不得写成已验。

### A. 6 项交互点验（CLI 无法代办，需人点；逐项步骤 → 预期 → 失败优先查）

| # | 项目 | 操作 | 预期 | 失败优先查 |
|---|---|---|---|---|
| 1 | 小组件三尺寸 | 桌面长按 → 左上「+」→ 搜 CompanionApp → 依次加小/中/大 | 三尺寸均可渲染；无数据时显示中性空态「还没有可展示的内容」；有纪念日时显示「标题 · 还有 N 天」 | WidgetKit 扩展是否随主 App 安装；App Group `group.com.companion.space` 的 `containerURL` 是否为 nil；`WidgetSnapshot` 是否从未发布 |
| 2 | 点按回首页 | 点任一尺寸小组件 | 唤起 App 并回 **Tab 0 首页**（不是留在原页） | `WidgetDeepLink` 常量与 `DeepLinkRouter` 解析是否一致；冷启动下 `AppRouter.apply(.home)` 是否被消费 |
| 3 | 通知前台 banner | App 在前台时触发一条本地通知（配对/房间事件） | 顶部横幅 + 声音 + 通知列表留痕 | `CompanionNotificationDelegate` 的 `willPresent` 是否返回 `[.banner,.sound,.list]`；delegate 是否在启动时设置 |
| 4 | 纪念日显示与编辑 | 首页快捷面板 → 纪念日 → 新增一条 | 首页氛围条与面板显示「距离『X』还有 N 天」；小组件同步 | 本机 `anniversaries` 表是否建成；写失败是否有中文 alert；2/29 边界回落是否符合 `AnniversarySchedule` |
| 5 | 设置搜索跳转落点 | 设置 → 搜索框输入「健康」「纪念日」「一起看」→ 点结果 | 落到对应页面；未移植项仍禁用并给中文原因 | `SettingsSearchDestination.targetIdentifier` 与目的地注册是否一致；跨 Tab 跳转是否被 `pendingHomeOpen` 时序吞掉 |
| 6 | App Group 读写 | 与 #1 合并判据：小组件能读到主 App 写入的数据即通 | 数据可见 | 主 App 与 appex 两份 entitlements 是否都含 `group.com.companion.space`（源码侧已双份齐，真机签名仍需复验） |

### B. 7 项能力型真机验收（需真实网关/账号，未含在 A 内）

HealthKit 授权弹窗与只读数据落地 · 后台定位（顶部蓝条 + 真实上报）· 30 分钟通话不中断 · 局域网 mDNS 自动发现 · 免费 Apple ID 降级路径 · 通知后台投递 · 小组件刷新周期。

### C. 已知会在真机才暴露的既有缺口（不是回归）

- 本机 SQLite 老库 v4 迁移（`diary_entries`）与旧 JSON 一次性导入**从未在真实老库上跑过**。
- 设置搜索 32 条仍 `.notLinked`（目标页本身未实现，或只有页内 sheet，非跳转 bug）；其中一起读 3 条（纸纹/护眼/滚屏）在 M48 后已有读者页内设置 sheet，但仍无独立页与条目级路由。
- 本地库 7/10 表按「不建死表」未建（逐表理由见 [05](05-feature-matrix.md)）。

## M48 一起读阅读体验（2026-12-10）

- `./Scripts/swift-test.sh test` → **1158 条测试 / 130 套件全绿**（基线 1130 条 / 126 套件 + M48 `TogetherReaderSettings.Tests.swift` 28 条 / +4 套件；本轮把 §1 记录的 1129 校准为实跑的 1130）。新套件分布：取值域与默认值 10 条、纸纹 4 套 × 5 色 5 条、自动滚屏节奏 5 条、持久化 8 条。
- 阅读设置局部损坏回归：`./Scripts/swift-test.sh test --filter ReaderSettingsStoreTests`。字号、护眼或自动滚屏字段类型错误时，仅该项回落默认，不应覆盖已选纸纹。此项不验证真机开书排版。
- 动态字体点检：固定同一章节和阅读字号 18.5，将系统正文从默认调到辅助功能大字；正文与附加行距应一同放大、每行字数减少，返回阅读设置仍为 18.5。自动滚屏耗时按实际显示字号估算。
- 模拟器实测（f462104，iPhone 17）：独立测试容器直接启动共读页，以生产导入方法打开合成 TXT。系统字号从 large 调到 accessibility-large 后，同一首行从「Quartz meadow under amber skies. Quartz」缩为「Quartz meadow under amber」，截图 OCR 首行框高度占屏高从 1.74% 增至 2.49%。已恢复模拟器字号；未覆盖设置点按、文件选择器、网关或 VoiceOver。
- 快速换书回归（iPhone 17 模拟器，独立容器，无网关）：调用实际导入方法打开三段 TXT A，记录段落索引 1 后立即导入 TXT B，等待超过 1 秒，再检查本次两本书的续读记录。修复前仅 B:1；修复后仅 A:1。未模拟文件选择器点按。
- 本机书越界跟随（隔离模拟器，未连接网关）：打开单章 TXT 后向实际阅读模型输入章索引 7、段索引 2。修前章索引变为 7、正文消失；修后仍为 0、原段可读，并提示无法跟随。
- 在线书断线翻章（隔离模拟器，合成回包）：已加载两章书的第 1 章、未连接时执行下一章。修前正文消失并错误记录第 2 章；修后仍显示第 1 章正文，续读索引保持 0，且提示联网后再翻章。
- 在线目录保留服务端顺序和每项章号。独立模拟器载入共四章、当前章索引 0、目录按 3、0 排列的合成回包：模型输出 Fourth:3、First:0，当前项是 First。目录按钮使用该项索引而非列表行号；未实测真实房间点按。
- 在线共读回环联调（2646548）：隔离 iPhone 17 模拟器通过生产模型、HTTP 客户端及 WebSocket 连接仅监听回环的合成网关；建房后依次观察到 novel_library_request、novel_open(0)、novel_chapter_request(1)、novel_progress(1)。一条书目可打开，正文由 First passage 换为 Second passage，进度为第 2 / 2 章。操作由模型方法驱动，不是界面点按、真机或真实插件互通验收。
- 观影点评回环联调：隔离模拟器通过生产模型完成建房和 WS 握手，发送带首尾空格的点评；仅回环监听的合成网关收到去空格的 user_text，顶层字段为 type/text/source/state/client_local_time/client_timezone。网关先回用户角色 chat，再回伙伴点评；模型清空草稿并仅保留本人、伙伴各一条。未加载影片、未验证音频降音、真实网关或界面点按。
- 观影音频回环未通过（iPhone 17 模拟器）：服务端下发仅含静音样本的 WAV，无 speaking 帧。开启降音后，45 秒内主线程采样循环未完成；进程栈采样命中 WatchTogetherModel.handle → AVAudioPlayer.play → AudioQueuePrime。未取得 0.3 降音、自然结束或 stop_audio 恢复证据。此结果不能推断全部设备均有问题；应避免在界面线程等待音频启动，再用同一输入复测。
- 移出主线程后重跑上述回环：相同两段 WAV（第二段附 stop_audio），模拟器主线程完成 120 次采样并记录两条字幕 Natural、Interrupted。采样音量始终为 1.0，未观察到播放启动或降音，不作音频播放通过判定。真机仍需验证自然结束、替换与停止后音量恢复。
- `xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -allowProvisioningUpdates -derivedDataPath /tmp/companion-dd-readbuild build` → **BUILD SUCCEEDED**（`grep -c 'error:'` = 0）。
- **未真机验**：纸纹/护眼滤镜观感、字号与行距调整后的重排、自动滚屏流畅度与「滚动中手动上滑」的竞态、夜墨主题下导航栏与工具栏可读性、滚动中的进度上报去抖节奏。按 §7 A 的页内点检口径抽查，未装机前不得声称「阅读体验已验收」。
- 判定口径：设置项取值域/默认值/持久化键全部由 Kit 单测锁定；UI 只做应用与展示（R4：`CompanionKit/Sources` 内无 SwiftUI/UIKit/AppKit），故 UI 观感只能真机验。

## M52 追加（2026-12-10）：上游三项 PR（v7.5.10 + PR #1323/#1324/#1325）iOS 端协议全链路对接

- 新增 `CompanionKit/Tests/CompanionKitTests/M52UpstreamPRBridge.Tests.swift`：**6 条 / 1 套件**（纯逻辑与 `ScriptedHTTPTransport`，不真连网）。
- 覆盖：`companion://pair?...&v=2` 扫码链接解析与往返（含局域网优先 + 公网 HTTPS 备选 + 拒绝公网明文 HTTP 守住 ATS）、`DeepLinkRouter` 对 `companion://pair` / `companion://setup` 路由、`GatewayClient.qrRedeem`（免鉴权头 + `platform:"ios"`）、`/pair`/`/auth/refresh` 携带 `platform:"ios"` 与 `PairedDevice.platform` 解码、`/health` & `/status` 解析 `supported_platforms` 与显式 `health_snapshot:true` 刷新能力位、CEP v1 命名空间事件 `ext.<ns>.<event>` 识别。
- App 层接线：`PairingModel` / `PairingView` / `AppRouter` / `RootView` 接入原生 `companion://pair` → `POST /auth/qr-redeem`（拿 30 天 refresh token + 多候选地址顺序预检）；`HealthUploadService` 补齐按当前活跃线路（含远程 HTTPS）上报、端点可用时即时排空 Outbox 并如实展示送达批数。
- 实测：`./Scripts/swift-test.sh` → **1254 条测试 / 144 套件全绿**；`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -derivedDataPath /tmp/dd-m52 CODE_SIGNING_ALLOWED=NO build` → **BUILD SUCCEEDED**；`./Scripts/check-docs.sh` 0E/0W；R4/ATS/90-120/plutil/ZERO_LEAK_OK 全过。

## M53 追加（2026-12-10）：真机与陪伴小屋 9 项实测问题全量修复

- 新增 `CompanionKit/Tests/CompanionKitTests/M53RealDeviceFeedback.Tests.swift`：**3 条 / 1 套件**（动态 V2 能力位设置条目解析 + `BackgroundRefreshPolicy` 检查清单）。
- 实测：`./Scripts/swift-test.sh` → **1257 条测试 / 145 套件全绿**；`sh Scripts/selfsign.sh --team <TEAM_ID> --device <DEVICE_UDID> --execute` 三步全绿已安装至真机 `<iOS-Device>`；`./Scripts/check-docs.sh` 0E/0W；R4/ATS/plutil/ZERO_LEAK_OK 全过。
- **2026-12-11 远程接入 A/B/C 三方案验证与体检细化**：`ConnectionPreflight` 拆分 `.tlsError`（证书不受信任/SAN 不匹配）与 `502/503`（上游端口未监听）；新增 `Scripts/remote-tunnel.sh`（Cloudflare Tunnel / Tailscale Serve / frp 本地反代 + 自测证书导出），`M51ZeroConfigOnboarding.Tests` 追加 2 条单测（当前 **1259 条测试 / 145 套件全绿**）；实测方案 C（导出自签证书 + `https://lt.<节点域名>:<端口>` + 本机 18779 反代直通 6322）严格校验证书返回 HTTP 200。

## M54 追加（2026-12-11）：7 项真机运行期根因全量修复

- 新增 `CompanionKit/Tests/CompanionKitTests/M54RealDeviceRuntimeFixes.Tests.swift`：**4 条 / 1 套件**（`CallUtteranceAssembler` 连续 VAD 分句与对讲松手冲刷、`EventsSocket.deriveURL`、`ServerCapabilityRadar` 跟随 `events_ws` 真实能力位）。
- 实测：`./Scripts/swift-test.sh` → **1263 条测试 / 146 套件全绿**；`sh Scripts/selfsign.sh --team <TEAM_ID> --device <DEVICE_UDID> --execute` 三步全绿已安装至真机 `<iOS-Device>`；`./Scripts/check-docs.sh` 0E/0W；R4/ATS/plutil/ZERO_LEAK_OK 全过。

## M49 可见面止血（2026-12-10）

- 范围：首页「位置隐私透明预览」死入口接本机真数据；地图「室内空间」子面板接真实 `indoor_spaces`；设置「生活与健康感知」逐项口径校准 + 7 处陈旧文案校准。**只改 App/Kit 代码与文案，不新增端点、不改 Info.plist/entitlements、不动 Store 迁移。**
- `./Scripts/swift-test.sh test` → **1162 条测试 / 130 套件全绿**（M48 后基线 1158/130；本切片 **+4 条 / 0 新套件**：`LocationShare.Tests.swift` 既有套件「Location 共享策略」+3 条隐私预览投影，`M12cIndoorDataSource.Tests.swift` 既有套件 +1 条室内面板可用性；另有 4 条既有断言改写为真实状态：HomeQuickSignals 2 条、Settings 2 条，计数不变）。
- `xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -allowProvisioningUpdates -derivedDataPath /tmp/companion-dd-surfacefix build` → **BUILD SUCCEEDED**（`error:` = 0；warning 仅既有 `SQLiteDatabase.swift` 的 NoUsage 旧噪声）。
- 新增/改动文件：`CompanionKit/Home/PrivacyPreviewPanel.swift`（新，纯逻辑投影，230 行）、`CompanionApp/Home/PrivacyPreviewPanelView.swift`（新，208 行，App target 已登记 pbxproj）、`MapPanels.swift` 室内子面板、`MapPanelSources.swift` 的 `indoorSpaceCount`、`MapStageModel.openIndoorStage()`、`SettingsModels.swift` 的 `.platformUnavailable` 与 11 条设置内搜索 `.notMigrated` 原因校准（0 计数变化）、`SettingsView.swift` 可点条目与文案、`HealthSummaryView.swift` 的 /health/snapshot 口径。
- **未真机验**：隐私面板实时刷新/开关联动与权限拒绝路径、室内画布跳转后返回、设置徽标观感、HealthKit 真机授权流；App 层无自动化测试 target（不新建），UI 只做 `xcodebuild` 编译验证。
- 判定口径：能本机做的接真数据；缺端点的逐字写「需服务端 /xxx，当前版本未提供」；平台做不到的标「平台不支持」——禁止用「暂未接入」四字掩盖（ADR-0004 §4 第 6 条）。



### 可见面补洞 A/B（2026-12-10 · 真机审计 Top12 第一批）

- **改动范围**：A 批 4 个既有 App 文件（`GameLobbyView.swift` +84、`HomeView.swift` +56、`MapStageView.swift` +7、`DiagnosticsExport.swift` +41）；B 批 6 个既有 App 文件（`CallModel` +60、`CallView` +74、`WatchTogetherModel` +38、`WatchTogetherView` +42、`ReadTogetherModel` +126、`ReadTogetherView` +16）+ 3 个新 Kit 文件 + 3 个新测试文件。**未改 `project.pbxproj`**（Kit 文件由 SPM 目录自动发现，App 层未新建文件），未改 `Info.plist`、`GatewayClient.swift`、`HTTPTransport.swift`、`docs/spec/`。
- **Kit 测试**（Lead 在集成树亲跑一次）：`./Scripts/swift-test.sh test` → **1191 tests / 137 suites passed**（增量 +29 条 / +7 套件：通话本机偏好 10/2、最近媒体直链 10/2、本机续读 9/3；基线 1162/130）。
- **App 构建**（Lead 亲跑）：`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -derivedDataPath /tmp/dd-int -allowProvisioningUpdates build` → BUILD SUCCEEDED。
- **红线复核**：`GatewayClient.swift:54` = 90s、`HTTPTransport.swift:27` = 120s 逐字未变；`Info.plist` 的 `NSAllowsArbitraryLoads` 计数 0；R4 纯度 grep 0。
- **未验（真机交互全部）**：商品徽标观感与长棋种名截断、动态字体、三页引导一致性、首页「重新配对」跳转、剪贴板实际粘贴内容、对讲闸门跨端互通、TTS 语种（依赖系统语音包）、签名 URL 过期、同名书章节结构变化后的段落夹取偏移。以上均为本机交互，需真机点验。


### 可见面补洞 C/D（2026-12-10 · 审计 Top12 第二批）

- **C 批（通知点按）**：Kit `Routing/NotificationTap.swift` +89、`AppRouter.swift` +14、`HomeView.swift` 两处 hunk；测试 `M43DeepLinkRouting.Tests.swift` +4 条 / 0 新套件（通知套件 6 → 10）。
- **D 批（旅途本机版）**：新增 Kit `Travel/TravelPlan.swift`(395) + App `Home/TravelPlanPanelView.swift`(294) + `TravelPlan.Tests.swift`(+22 条 / +2 套件)；改 `HomeQuickSignals.swift`(+8)、`HomeQuickSignals.Tests.swift`（2 条旧断言改为「五个入口全部接线」）、`project.pbxproj`(+4 行登记新 App 文件)。
- **集成验证（Lead 在集成树亲跑）**：`./Scripts/swift-test.sh test` → **1217 tests / 139 suites passed**；`xcodebuild … -derivedDataPath /tmp/dd-int2 -allowProvisioningUpdates build` → **BUILD SUCCEEDED**，`error:` 计数 0。
- **红线**：`GatewayClient.swift:54`=90s、`HTTPTransport.swift:27`=120s 未变；`NSAllowsArbitraryLoads` 计数 0；R4 纯度 grep 0；docs/spec 未动。
- **未验（真机交互全部）**：通知投递与点按时序（含冷启动 `didReceive` 时序）、payload 真实形状、真实网关 `/room/create` 与 WS 握手、已在房间内不重开、旅途面板表单/倒计时/跨重启持久化。
- **后续校准**：设置「出行」文案及搜索去向已更新，见下节。

### 设置搜索与入口文案校准

- 搜索覆盖 30 个真实跳转与 17 条说明；回归用例锁定 6 个偏好条目不会走通话/阅读建房路由。小组件测试同步纪念日空态。
- 集成：`./Scripts/swift-test.sh test` 通过（1220 条 / 139 套件）；`xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -allowProvisioningUpdates -derivedDataPath /tmp/dd-slice-e build` 成功。真机跳转及实际网关房间仍未点验。

### M55 真机精修、低能耗策略与本地 STT 恢复（2026-12-11）

- **测试计数**：`./Scripts/swift-test.sh` **1269 条测试 / 147 套件全绿**（`M55RealDevicePolishAndPower.Tests.swift` +6/+1）。
- 覆盖范围：`CallServerEvent`（`bot_text` / `bot_delta` / `user_text` / `error`）、`CallUtteranceAssembler`（220 RMS 默认阈值）、`LocationEnergyStrategyPolicy`（后台严禁常开 GPS，改用显著位置变化 + Visit + 有界单次修正）、`BackgroundRefreshPolicy`（低电量 120m / 夜间 90m / 日间 30m + 新鲜度跳过）、`NativeGameClient.closeRoom`（退出关闭房间）与海龟汤 `solution`、`CompanionNotificationEventMapper`（纪念日与扩展推送）。

### M56 推进：手记/瞬间、生活信号上报与游戏战绩（2026-12-11）

- **测试计数**：`./Scripts/swift-test.sh` **1272 条测试 / 148 套件全绿**（`M56NotebookLifeSignalsGameStats.Tests.swift` +3/+1）。
- 覆盖范围：SQLite v5 `game_stats` 迁移幂等与同 `game_id` 防重复记账、`NotebookPolicy`（筛选/排序/瞬间构造/不造假同步态）、`LifeSignalsComposer`（电量/充电/音频/车载信号构造与 10m/30m 低能耗节流）。

### M57 真机深修、SQLite v6 三持久化与三样式小组件/AppIntents（2026-12-11）

- **测试计数**：`./Scripts/swift-test.sh` **1277 条测试 / 149 套件全绿**（`M57BugfixesPersistenceAndWidgets.Tests.swift` +5/+1）。
- 覆盖范围：`NativePigDiceEvent` 字典/数组双解、`NativeTurtlePuzzle.contentLevel` 字符串兼容、`TogetherClientFrame`（`set_watch_tts`/`watch_frame`）、SQLite v6（`watch_resume`/`local_books`/`location_trail`）迁移与 CRUD、`WidgetSnapshot` 双城字段向后兼容。

### M58 上游 Android v1.0.0-beta.4–beta.6 与 CEP v1（7.6.0）全链路对齐（2026-12-12）

- **测试计数**：`./Scripts/swift-test.sh` **1287 条测试 / 150 套件全绿**（`M58Beta6AndCEPHubAlignment.Tests.swift` +10/+1；同步校准 `Map.Tests.swift` 16 桥方法与 `Health.Tests.swift` 扫描线重叠睡眠去重断言）。
- 覆盖范围：7.6.0 `GamesStatus.game_items`、`CEPExtensionCatalog` & 能力雷达扩展摘要、67 顶点中国大陆+海南+港澳排除多边形、`RefreshRequest.retry_nonce`/`grace_retry`、`MomentUploadRequest` 语音动态字段、跨源重定向凭证剥离、伪装 IPv4 拒绝、零明文 Token 地图 URL + `navigateToCottage`/`closeMapView`、扫描线睡眠去重、抖音分享文案识别、`/map/api/scene/chat` 回复解析与 WS `ext_action_result`。

### M59 顶级 iOS 美学重构、本地 CEP v2 合并、游戏同源修复与精准低能耗定位（2026-12-12）

- **测试计数**：`./Scripts/swift-test.sh` **1288 条测试 / 150 套件全绿**（新增 `gameRoomRebasesToActiveGatewayOrigin`，同步校准 `BackgroundRefreshPolicy` 15m/45m/60m 节拍）。
- **本地插件合并**：基于上游 `main 6c2a4d9`（已含 #1344/#1362/#1365）按作者建议顺序本地合入 `#1341` → `#1342`（CEP v2）→ `#1335`，`compileall` 全通，热重载后 `map_companion` 实测升级至 `tier=cep_v2 (cep_v1=True, cep_v2=True)`。

### M60 独立 iOS 设计阶段启动：一起看 HIG 重构 + 全原生「桌面陪工」通话室（2026-12-12）

- **测试计数**：`./Scripts/swift-test.sh` **1288 条测试 / 150 套件全绿**（扩展 `CallServerEvent.workContext` 与 `CallClientFrame.userText / refreshWorkContext` 契约覆盖）。
- **UI/交互重塑**：`WatchTogetherView` 拆分为 Apple TV 纯净传输条 + 「一起聊」清晰「分享此刻画面」按钮 + 右上角 iOS 原生偏好 Form Sheet；`WorkRoomModel`/`WorkRoomView` 彻底去 WKWebView、改为 100% 原生 FaceTime 质感「桌面陪工」沉浸式通话/文字混合室，消除与外部入口的 4 功能重复设计。

### M61–M66 独立 iOS 原生旗舰升级 × 100% 干净 CEP v2 能力榨干（2026-12-12）

- **测试计数**：`./Scripts/swift-test.sh` **1294 条测试 / 151 套件全绿（零编译警告）**（新增 `M64CEPv2AndIOSNative.Tests.swift` 5 条 / 1 套件，覆盖 CEP v2 此刻状态原子替换/撤销 `removed_card_keys`、Live Activity 优先级归一、CEP v2 语音瞬间 `audio_base64` + `deliver_to_chat`、CEP 生态扩展中心动态归并与 25 条有界事件环；同步清理 `NativeGameVariants.Tests.swift` 3 处 `#NoUsage` 警告）。
- **核心交付与合规验证**：
  - 陪伴插件 `astrbot_plugin_private_companion` 保持 100% 干净 CEP v2 基线（`diff -rq` 零差异）；
  - Apple HIG 5 底部分栏（陪伴 / 游戏 / 地图 / 手记 / 设置）、62 款游戏缓存 + 去离屏模糊 60fps 流畅滚动、「与你」统一承载语音（含未开麦纯下行播放）/文字/相册/一起看（静谧蓝紫输入态 + B站短链整条分享文案 CEP 透传）/CUA 实时画面可隐藏控件；
  - iOS 独有能力全线落地：Live Activities 灵动岛与锁屏实时活动（ADR-0004 §11）、Core Haptics 情感触觉引擎、Apple StandBy 床头陪伴时钟、iOS 18+ ControlWidget 控制中心一键直达、语音瞬间直录 `POST /moment`、CEP 生态扩展中心与 `location_enriched` 小组件同步；
  - 红线全过：`R4_OK`、`ATS_OK`、`longRequestTimeout = 90` / `timeoutIntervalForResource = 120`、`plutil -lint` 5 文件全 OK、`./Scripts/check-docs.sh` **0 ERROR / 0 WARN**、`ZERO_LEAK_OK`，Release 已签名装机 `<iOS-Device>`。

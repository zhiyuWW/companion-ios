---
title: 01 架构总览
status: active
owner: iOS 架构
last_reviewed: 2026-12-10
related:
  - README.md
  - 02-code-map.md
  - 04-protocol.md
  - spec/00-PLAN.md
---

# 01 架构总览

上游论证见 [spec/00-PLAN.md](spec/00-PLAN.md) §3；本文件是**实施口径**，两者冲突时以本文件为准，并补 ADR 说明差异。

## 0. 一屏记住

- 一个 Xcode 工程 + **一个 Swift Package**（`CompanionKit`）。协议全部在包里，App 只做 UI 与平台能力。
- 包内纯逻辑：**无 SwiftUI / UIKit / AVFoundation 依赖**，因此 `swift test` 在无模拟器 CI 上可跑。
- 四条数据通道：**HTTP 网关**、**房间 WS**、**事件 WS**、**本地库 + 离线 outbox**。没有 WebRTC。
- 另有一个 **WidgetKit 扩展 target `CompanionWidget`**（ADR-0005）：与 App 经 App Group `group.com.companion.space` 交换脱敏只读快照，不发网络请求、不读健康/定位/令牌。
- 并发用 **actor + async/await**；UI 层用 `@Observable` + `@MainActor`，不引 Combine/重型 DI。

## 1. 分层（固定五层，不可增层）

```
CompanionApp (SwiftUI, iOS 18+)
├── App/            入口、Tab 壳、路由、依赖容器、启动装配
├── DesignSystem/   色板/字体/材质/动效/触觉/通用组件（无业务）
├── Features/       Pairing Home Together Timeline Map Games Settings
├── Platform/       Audio Camera QRScan Health Location Books Widgets WebView Keychain
└── CompanionKit (Swift Package)  ← 纯逻辑，可单测
    ├── Transport/   URLSession 封装、WS actor、重试、超时、多端点漫游
    ├── Protocol/    端点表 + DTO + 信封 + 能力探测
    ├── Auth/        Keychain 令牌库、刷新互斥、连接状态机
    ├── Store/       系统 SQLite3 + 迁移（P1 已落 saved_places）
    ├── Sync/        离线 outbox、退避、幂等键
    └── Diagnostics/ 错误分类与文案
```

**为什么 Platform 在 App 里而不在包里**：相机/音频/健康都要系统框架与权限，进包会污染 `swift test`。
**为什么 DesignSystem 独立成层**：Features 之间禁止互相 import，共享 UI 必须下沉到这里（见 §2 依赖规则）。

## 2. 依赖方向（单向，CI 可机械检查）

```
App ──► Features ──► Platform ──► CompanionKit
 │         │                         ▲
 └──► DesignSystem ───────────────────┘（DesignSystem 只依赖 SwiftUI）
```

| 规则 | 允许 import | 禁止 import | 违规后果 |
|---|---|---|---|
| D1 | App 可 import 全部 | — | — |
| D2 | Features 可 import DesignSystem / Platform / CompanionKit | 其他 Feature | 形成环，编译顺序失控 |
| D3 | Platform 可 import CompanionKit | Features / DesignSystem | 平台层反向依赖 UI |
| D4 | CompanionKit 只 import Foundation / Compression / CryptoKit / **SQLite3**（`Compression` 仅用于 `EPUB/` 的 ZIP deflate；`SQLite3` 是系统自带模块 libsqlite3.tbd，**不是第三方依赖**，`CompanionKit` 仍零外部依赖） | SwiftUI / UIKit / AVFoundation / AppKit | `swift test` 在 Linux/无模拟器 CI 上挂 |
| D5 | DesignSystem 只 import SwiftUI | 其他任何层 | 设计系统被业务污染 |

> 机械检查方式（P0 接入 CI）：`grep -rE '^import (SwiftUI|UIKit|AVFoundation)' Sources/CompanionKit/` 必须为空；
> Feature 之间的 import 用 `scripts/check-deps.sh` 静态扫描。

## 3. 数据流

### 3.1 读路径（UI 永不直接发网络请求）

```
View (@Observable Model) ──调用──► Repository (App 层)
                                   │
                     ┌─────────────┴─────────────┐
                     ▼                           ▼
              Store (SQLite3 本地库)       GatewayClient (CompanionKit)
              ↑ 先给缓存，再回填             │ Envelope<T> 解析
                                             ▼
                                      URLSession + 退避
```

规则：
1. **先本地后网络**：页面首帧用库里缓存渲染，网络回来再 diff 刷新（首页/时光/设置必须遵守，否则冷启动 >2s）。
2. **Repository 是唯一数据入口**；View 不碰 `GatewayClient`，也不碰 `AppDatabase`。
3. 写操作走 **outbox**（见 3.3），不直接 await 网络。
4. 本机库表随迁移版本增长：v1 `saved_places` → v3 `anniversaries` → v4 `diary_entries`。新表仍走同一条 Store 路径（`AppDatabase` 打开即迁移 → DAO → Repository），数据流图不变：游戏手记草稿由 Kit 的 `GameDiaryDraftStore`（actor）包 `SQLiteDiaryEntryRepository` 进入 Store 层，0 网络（ADR-0006）。

### 3.2 两条 WebSocket

| 通道 | 建立 | 生命周期 | 断线策略 | 承载 |
|---|---|---|---|---|
| 房间 WS `GET /ws?ticket=` | 通话/一起看/一起读时按需 | 进出房间即建/拆 | `?resume=<resume_token>` 续接；业务 ping 25s | `audio_utterance`、`call_frame`、播放同步、房间事件 |
| 事件 WS `GET /events/ws` | 登录后常驻（V2 服务端才支持） | 与连接状态机同步 | 指数退避 2s→30s，±25% 抖动；404 则永久关闭 | presence 心跳、服务端推送 |

两条 WS **不共享连接**，各自一个 actor；发送失败由上层状态机重建，不在 WS 内无限排队（背压见 §4）。

### 3.3 写路径与离线（outbox）

```
用户操作 ──► 先写本地（status=pending，生成幂等键）──► 立刻返回 UI
                                    │
                            Outbox 调度器（指数退避 30s 起，12 次上限）
                                    ▼
                        GatewayClient 发送（同键重试幂等）
                 成功 → 删除条目；404/405/uncertain → unsupported/failed/needsReview（见 §3.3 三类终态）
```

幂等键在**入队时**生成一次，重试全程复用，并写入**请求体**协议字段（`request_id` / `event_id` / `idempotency_key`，由 `Endpoints.idempotencyKeyField(forPath:)` 决定；HTTP 头不是载体）。
写操作有三类终态（详见 04 §6）：
- 仅 V2 才有的端点（v7.5.2 缺 `/moment`、`/travel/*`、`/device/life-signals`）→ outbox 落 `.unsupported`，本地生效，不重试；
- V1 端点换旧前缀后仍 404/405 → `.failed` 并**保留条目**（baseURL 前缀配错，必须暴露，不得静默丢写）；
- `ok:true` + `uncertain:true` → `.needsReview`，保留条目待核对，**不得当成功写库**。

### 3.4 一张图（含错误分支）

```
                  ┌──────────────────────────────────────────┐
   UI Action ────►│ Repository                               │
                  │  1. 读缓存 → 立即可渲染                    │
                  │  2. 写操作 → Outbox.enqueue(idempotency)  │
                  └───────┬──────────────────────┬───────────┘
                          │                      │
                    ┌─────▼──────┐        ┌──────▼────────┐
                    │ SQLite3 DB │        │ GatewayClient  │
                    │ 10 张表    │        │ 信封/降级/超时   │
                    └─────┬──────┘        └──────┬────────┘
                          │                      │
                          │              ┌───────▼────────┐
                          │              │ 错误分层 §5    │
                          │              └───────┬────────┘
                          │                      │
                ┌─────────▼──────────────────────▼─────────┐
                │ 状态机：UNPAIRED/CONNECTED_V1/CONNECTED_V2/ │
                │ RECONNECTING/OFFLINE/AUTH_EXPIRED          │
                │ → 驱动顶部横幅 + 设置页诊断 + 重试策略      │
                └───────────────────────────────────────────┘
```

## 4. 并发模型

| 场景 | 手段 | 纪律 |
|---|---|---|
| 网络请求 | `async/await` + `URLSession` | 不用 completion handler 回调地狱；不用 Combine 包网络 |
| WS 收发 | 每条 WS 一个 `actor`（`RoomSocket` / `EventsSocket`） | actor 内串行发送；**禁止**在 actor 内做长耗时解析，解析完再回投 |
| 令牌刷新 | `actor TokenVault` 内互斥（等价 Android 的 `Mutex`） | 并发 401 只触发一次刷新；失败置 `AUTH_EXPIRED` |
| UI 状态 | `@Observable @MainActor final class XxxModel` | 只在 Model 里改状态；View 无副作用 |
| 数据库 | 系统 SQLite3 单实例（内部锁，写走 `BEGIN IMMEDIATE`）+ 并发读 | 大查询/迁移放后台；不在主线程做同步 DB 读 |
| 音频 | 专用串行队列 + `AVAudioEngine` | 回调线程不做 UI；采集帧 → Data 后交给 WS actor |
| 后台任务 | `BGTaskScheduler` + 前台恢复校准 | 只做"尽力"逻辑，不承诺周期性 |

背压：房间 WS 的发送队列设上限（建议 32 帧），超限丢弃**最旧的音频帧**并记录诊断事件；绝不无限排队（会 OOM）。

## 5. 错误处理分层

| 层 | 谁负责 | 处理方式 |
|---|---|---|
| 传输层 | `Transport/HTTPClient` | 超时/断网/ATS 拒绝 → `TransportError`（可重试标记） |
| 协议层 | `Protocol/Envelope` | HTTP 非 2xx 且无信封、`ok:false`+code、`ok:true`+`uncertain:true`、JSON 结构漂移 → `GatewayError` |
| 能力层 | `Protocol/Capabilities` | 404/405 分层：V2-only 端点 → **静默降级**（不弹错）并写能力位；V1 端点换旧前缀重试一次仍失 → `configurationMismatch`（配置错误，可弹错/上报） |
| 鉴权层 | `Auth/ConnectionState` | 401 → 预刷新；刷新失败 → `AUTH_EXPIRED`，引导重新配对 |
| 业务层 | Repository | 决定"本地兜底 or 展示错误"；`serverUnsupported` 类错误不外露 |
| 展示层 | Features | 统一 `ErrorBanner` 文案表；**文案与 Android 对齐**（见 `spec/01` §6） |

关键不变量：
- 错误**分级不回退**：能力层识别出的降级不冒泡成 UI 错误；**唯一例外**是 V1 端点换旧前缀仍 404/405（`configurationMismatch`）——那是 baseURL 配错，必须冒泡到 UI/诊断。
- `ok:true` + `uncertain:true` **不得当作成功**：`GatewayClient` 抛 `GatewayError.uncertain`，Outbox 条目落 **`.needsReview`（`needs_review`）**，保留条目、不自动重试；宁可少写不可重复写。
- 任何错误进 `Diagnostics` 环形缓冲（不含令牌/正文），设置页可导出。

## 6. 关键选型（精简自 spec/00-PLAN §3.2）

| 能力 | 选型 | 一句话理由 | 替代方案（何时换） |
|---|---|---|---|
| UI | SwiftUI（iOS 18+，Observation） | 零第三方 UI 框架，原生体验最优 | 复杂自绘瓦片用 Canvas/Metal 局部兜底 |
| 架构 | `@Observable` + 协议注入 + `AppContainer` | 不引 Dagger 等价物，Repository 已接口化 | 模块数 >8 且依赖复杂时考虑 Factory |
| 网络 | URLSession + 自建 actor | 拦截器链用 async 包装即可，无需 Alamofire | 需要 HTTP/2 细粒度控制时再评 |
| WS | `URLSessionWebSocketTask` | 系统原生，够用 | — |
| 序列化 | `Codable` + 显式 `CodingKeys` | snake_case 逐字对齐，不依赖策略 | — |
| DB | **系统 SQLite3**（`import SQLite3` + 自研薄封装） | 零外部依赖、零网络；真 SQL 与 UPDATE 型迁移可控，可 1:1 对齐 Room v5 的 10 张表；选型见 [ADR-0003](07-decisions/ADR-0003-sqlite3-instead-of-grdb.md)（部分取代 [ADR-0002](07-decisions/ADR-0002-grdb-over-swiftdata.md) 的「用 GRDB 作实现」） | 只做简单 KV 时换 SwiftData；换回 GRDB 需再出 ADR |
| KV | `UserDefaults` + `Codable` 包 `AppSettings` | 键名照 `spec/01` §5.2 | — |
| 令牌 | Keychain + CryptoKit | `ThisDeviceOnly` 不进 iCloud | — |
| 音频 | AVAudioEngine + `.voiceChat` | 系统 AEC/AGC，优于 Android 自研 | — |
| 视频 | AVCaptureSession 抓 JPEG 帧 | 协议不是视频流 | — |
| 播放 | AVPlayer | 只支持 HLS/mp4，**DASH 是硬伤** | 服务端出 HLS（首选）；否则只做直链子集 |
| EPUB | 系统 `Compression.framework` + 自写最小 ZIP（中央目录）+ OPF spine（781 行，零第三方依赖） | 只需"章节→段落文本"，不需排版 | 需真实 EPUB 渲染才引 Readium |
| 地图 | WKWebView 宿主 + 双通道 JS 桥 | 保真度最高 | 三套 Canvas 用 SwiftUI Canvas 重绘 |
| 小组件 | WidgetKit + App Intents | 唯一选择 | — |
| 磁贴 | iOS 18 ControlWidget | QS Tile 无等价物 | 降级为 App Intents/快捷指令 |
| 后台 | BGTaskScheduler（尽力） | 无常驻服务 | 需常驻 → 服务端推送 + 前台恢复 |
| 依赖管理 | SPM（无 CocoaPods） | 与 Xcode 26 一致，便于 CI | 某依赖仅 Pod 时评估替代 |

## 7. 明确不做的事（防止架构被"顺便"扩张）

| 不做 | 理由 |
|---|---|
| WebRTC / 实时视频流 | 协议就是 base64 PCM + JPEG；引 WebRTC 是换了个项目 |
| 自建 DI 容器 / 事件总线 | 6 个 Feature 规模用不到；`AppContainer` + async 足够 |
| 自研网络栈 / 重写 URLSession | 收益为负 |
| 服务端改动 | 本仓库只做客户端；服务端需求写 ADR 提给服务端负责人 |
| 多端共享代码（KMP） | 首版按 A 路线；要共享是另一个 ADR（见 spec/02 §2.2） |
| 数据层双写（SwiftData + GRDB） | 单实现纪律：同一能力只有一套（参考生活插件 R19） |

## 8. 变更本文件的触发条件

新增/删除层、改变依赖方向、改变并发模型（引入 Combine/第三方并发库）、改变选型表中的任一项。
只改细节实现不改本文件；改完在本文件 `last_reviewed` 更新日期并在 PR 描述写「影响文档：docs/01-architecture.md」。

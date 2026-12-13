---
title: ADR-0001 采用 SwiftUI 原生而非 KMP 作为 iOS 实现路线
status: accepted
owner: Lead
last_reviewed: 2026-12-07
related:
  - README.md
  - ../spec/00-PLAN.md
  - ../spec/02-feature-and-platform-mapping.md
---

# ADR-0001：采用 SwiftUI 原生而非 KMP

- 状态：accepted
- 日期：2026-12-07
- 决策者：Lead（依据为 `docs/spec/` 三份调研）
- Supersedes：无

## 背景 / 问题

要把 Android 版「陪伴空间」（195 文件 / 88,653 行，Kotlin + Compose + Hilt + Room + OkHttp + Media3）移植到 iPhone。
四条候选路线：A. SwiftUI 原生 + 独立 Swift Package；B. KMP 共享协议层 + SwiftUI；C. KMP + Compose Multiplatform 全 UI；D. Flutter / RN。
必须先定路线，否则协议层、UI 层、测试策略都无法开工。

## 备选方案

| 方案 | 复用 Android | 额外工程 | iOS 原生体验 | 适合谁 |
|---|---|---|---|---|
| A SwiftUI 原生 + CompanionKit | 0（协议照文档重写） | — | ★★★★★ | 移植者 / 非 Android 作者 |
| B KMP 共享层 | 30–45% | +30–50pd 解耦 Android + KMP 工具链 | ★★★★★ | Android 作者、长期双端 |
| C KMP + CMP 全 UI | 50–70% | +40–60pd，锁 CMP 版本 | ★★★ | 不愿写 Swift 的 Compose 团队 |
| D Flutter / RN | 0 | 工具链 + 生态适配 | ★★★ | 已有 RN/Flutter 栈 |

## 决策

选 **A：Swift 6 + SwiftUI 原生，协议层做独立 Swift Package `CompanionKit`**，与 Android 仓库并行维护。

## 理由

1. **协议是最贵也最容易错的部分**（37 端点、双 WS、snake_case、幂等键、V1/V2 代差），把它做成"规格文档 + 契约测试 + 纯逻辑包"就能一次做对；KMP 的 30–45% 复用换不来这部分风险的下降。
2. **平台集成迟早要写 Swift**：CallKit、WidgetKit、HealthKit、Live Activity、AVAudioEngine，方案 B/C 里这些仍要原生桥，C 的"不写 Swift"预期不成立。
3. **维护权未知**：若 Android 仓库不由我们维护，B 的 30–50pd 重构前提不成立；A 不依赖上游改动。
4. **非模拟器 CI**：`CompanionKit` 无 UIKit 依赖 → `swift test` 可在无模拟器环境跑，契约测试成为廉价门禁。

## 后果

正面：首版最快；协议层可单测；UI 原生体验最好；无 KMP 工具链与版本锁定负担。
负面/代价：
- UI 100% 重写（约 43k 行 Android feature 代码对应重写），无代码复用；
- 若日后确实要双端共享协议，需要把 `CompanionKit` 的 DTO 与 Android 模型做**对等演进**（同一套 fixture 双向校验收敛）；
- 协议变更需要两份实现同时改（Android + iOS），靠 `docs/04` 与契约测试兜底。

## 触发重新评估的条件

- 明确获得 Android 仓库维护权且计划长期双端同步演进 → 可评估 B（此时 `CompanionKit` 已是干净的协议抽象，迁移成本低于现在）；
- 服务端协议大幅演进（如引入 WebRTC）→ 重评整条路线。

## 后续影响（追加）

- `docs/01-architecture.md` §6 的选型表以本 ADR 为前提；
- `AGENTS.md` R4（CompanionKit 禁 UI 框架）是本 ADR 的机械保障；
- 若改为 B，R4 需放宽并新增 KMP 目录规范。
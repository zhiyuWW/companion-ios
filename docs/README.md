---
title: 文档总索引
status: active
owner: iOS 主程（待指定）
last_reviewed: 2026-12-07
related:
  - ../README.md
  - ../AGENTS.md
  - ./10-maintenance.md
---

# 文档总索引

所有文档共同遵守：[10-maintenance.md](10-maintenance.md) 的维护机制与生命周期；[../AGENTS.md](../AGENTS.md) 的硬规则。

## 编号规则

| 段 | 含义 |
|---|---|
| `01`–`03` | 稳定事实层：架构 / 代码地图 / 设计系统。**改动最少** |
| `04`–`06` | 契约与计划层：协议 / 功能矩阵 / 路线图。**每阶段更新** |
| `07`–`09` | 决策与过程层：ADR / 测试 / 发布 |
| `10` | 元文档：文档自身怎么维护 |
| `spec/` | 上游方案快照，编号沿用上游（00/01/02/03），**只读** |
| `templates/` | 模板，不是文档；不参与"上次核对" |

## 文档清单与维护责任

| 文档 | 作用 | 维护人 | 更新触发条件 | 上次核对 |
|---|---|---|---|---|
| [01-architecture.md](01-architecture.md) | 分层、数据流、并发、错误分层、选型 | iOS 架构 | 新增层/新依赖/并发模型变化/选型变更 | 2026-12-07 |
| [02-code-map.md](02-code-map.md) | Android↔iOS 文件对照、目录树、依赖方向 | 各模块作者（按域分工） | 加/删/移动任何源文件；加页面；加端点；加表 | 2026-12-07 |
| [03-design-system.md](03-design-system.md) | Design Token、组件清单、Android 主题映射 | UI 负责人 | 改色板/字体/动效/组件 | 2026-12-07 |
| [04-protocol.md](04-protocol.md) | 协议速查、降级矩阵、变更流程 | 网络层负责人 | 任何端点/字段/鉴权/WS/超时变化 | 2026-12-07 |
| [05-feature-matrix.md](05-feature-matrix.md) | 功能×优先级×可行性×状态 | 产品/Lead | 排期变更、功能开始/完成/砍掉 | 2026-12-07 |
| [06-roadmap.md](06-roadmap.md) | P0–P9 阶段表与 DoD | Lead | 每阶段开始/收尾；里程碑判定 | 2026-12-07 |
| [07-decisions/](07-decisions/README.md) | ADR 索引与决策 | 决策提出者 | 任何不可逆/影响 ±1 周的选型 | 2026-12-07 |
| [08-testing.md](08-testing.md) | 测试分层、fixtures、CI | QA/CI 负责人 | 加测试层、改 fixtures 规范、改 CI | 2026-12-07 |
| [09-release.md](09-release.md) | 签名、分发、隐私清单、版本号 | 发布负责人 | 发版；权限文案变化；苹果政策变化 | 2026-12-07 |
| [10-maintenance.md](10-maintenance.md) | 文档维护机制与腐烂信号 | Lead | 矩阵失效；每月核对后 | 2026-12-07 |
| [14-plugin-contract-collaboration.md](14-plugin-contract-collaboration.md) | 与插件作者的双向契约、错误码语义、互相理解对照表与联调清单 | iOS 主程 | 插件契约变更；M23b 联调前 | 2026-12-07 |
| [15-v2-capability-gating.md](15-v2-capability-gating.md) | 与插件作者的双向契约、错误码语义、互相理解对照表与联调清单 | iOS 主程 | 插件契约变更；M23b 联调前 | 2026-12-07 |
| [spec/00-PLAN.md](spec/00-PLAN.md) | 上游主方案（只读快照） | — | **永不更新**，过时由新 ADR 覆盖 | 2026-12-07（复制日） |
| [spec/01-protocol-and-data.md](spec/01-protocol-and-data.md) | 协议/数据/鉴权全量证据（只读） | — | 同上 | 2026-12-07 |
| [spec/02-feature-and-platform-mapping.md](spec/02-feature-and-platform-mapping.md) | 24 页面清单、能力矩阵、人日（只读） | — | 同上 | 2026-12-07 |
| [spec/03-strategy-evidence.md](spec/03-strategy-evidence.md) | 路线调研与 App Store 约束（只读） | — | 同上 | 2026-12-07 |

> 维护人写"角色"不写人名：换人是常态，角色不变。当前无人认领的角色，默认由 Lead 代管。

## 阅读路径

| 你是谁 / 要做什么 | 读这条链 |
|---|---|
| 新人第一周 | [../README.md](../README.md) → [01](01-architecture.md) → [02](02-code-map.md) §1–§2 → [05](05-feature-matrix.md) |
| 改协议 / 加端点 | [04](04-protocol.md) → [spec/01](spec/01-protocol-and-data.md) 对应章节 → [08](08-testing.md) 契约测试节 |
| 改 UI / 加页面 | [03](03-design-system.md) → [05](05-feature-matrix.md) 找该页 → [02](02-code-map.md) 找 Android 原实现 → [templates/feature-spec.md](templates/feature-spec.md) |
| 改数据层 | [spec/01](spec/01-protocol-and-data.md) §5 → [02](02-code-map.md) database 段 → [08](08-testing.md) 迁移测试 |
| 排期 / 判断做不做 | [05](05-feature-matrix.md) → [06](06-roadmap.md) → [spec/02](spec/02-feature-and-platform-mapping.md) §D |
| 想知道"为什么这么定" | [07-decisions/README.md](07-decisions/README.md) → 对应 ADR |
| 准备发版 | [09](09-release.md) → [06](06-roadmap.md) P9 |

## 文档状态与生命周期

`draft`（可改可删，不承诺准确）→ `active`（**以它为准**，改动需评审）→ `deprecated`（还在但别信，头注明替代文档）。
状态写在每份文档的 YAML frontmatter 里；`docs/spec/` 例外，它天然是"冻结快照"，不参与状态流转。
详细规则见 [10-maintenance.md](10-maintenance.md) §3。

## 已知的文档债务

| 债务 | 影响 | 计划 |
|---|---|---|
| `02-code-map.md` 的 iOS 侧路径全是**计划路径**，工程未建 | 开工后需一次性对账，否则路径失真 | P0 收尾时按实际工程结构重写 §2 |
| `03-design-system.md` 只有 Token 表与组件清单，无视觉稿 | 无法据文档复刻像素级视觉 | P3 设计系统阶段补视觉基准截图 |
| 没有任何 ADR 记录"上游方案为什么可信" | 新人不解 spec 的可信度边界 | 已有 ADR-0001；后续补 ADR-0002（数据层）等 |

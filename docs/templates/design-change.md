---
title: 设计变更模板
status: active
owner: UI 负责人
last_reviewed: 2026-12-07
related:
  - ../03-design-system.md
---

# 设计变更模板（偏离 Android 视觉时必填）

> 用法：复制为 `docs/design-changes/DC-YYYYMMDD-<短语>.md`。P3 建该目录。
> 目的是让「iOS 为什么和 Android 不一样」有据可查，而不是某人当时觉得好看。

## 1. 变更摘要

| 项 | 内容 |
|---|---|
| 页面/组件 | <名称，链到 code-map 行> |
| 变更类型 | 布局 / 颜色 / 字体 / 动效 / 组件形态 / 新增组件 |
| 提出者 | <角色> |
| 是否需要产品确认 | 是 / 否 |

## 2. Android 依据

| 项 | 内容 |
|---|---|
| 源文件 | `ui/...kt:<行号>`（或 `feature/.../XxxScreen.kt`） |
| 原视觉要点 | <尺寸/颜色/层级/交互，尽量带具体值> |
| 截图 | `docs/assets/visual/<文件名>.png`（P3 建立） |

## 3. iOS 偏差与理由

| 偏差 | 理由（必须是平台约束或体验问题，不能是个人偏好） | 风险 |
|---|---|---|
| <例：导航岛高度 +8pt> | iOS 安全区与手势条不同 | 低 |
| <例：过渡 300ms→220ms> | SwiftUI 默认曲线感知不同 | 低 |

## 4. 视觉回归点

- [ ] 并排截图对照（iOS / Android 同页面同状态）
- [ ] 深色模式对照
- [ ] 动态字体（最大字号）不破版
- [ ] 低电量/降低动效（Reduce Motion）下可用

## 5. 需同步的文档

| 文档 | 动作 |
|---|---|
| [03-design-system.md](../03-design-system.md) | 若改 Token/组件：§2/§3 更新 |
| [02-code-map.md](../02-code-map.md) | 若新增组件文件 |
| [05-feature-matrix.md](../05-feature-matrix.md) | 若影响可行性（如降级视觉） |
| ADR | 若成为长期体系（如全面改字体） |
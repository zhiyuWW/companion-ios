---
title: 陪伴 iOS 客户端（companion-ios）
status: active
owner: zhiyuWW
last_reviewed: 2026-12-14
related:
  - AGENTS.md
  - CHANGELOG.md
  - docs/README.md
  - docs/01-architecture.md
  - docs/04-protocol.md
---

# 陪伴（companion-ios）

> **版本：`v0.1.0-beta.1`** · 基于 **CEP v2** 协议与 Apple HIG / Liquid Glass 美学设计的 iOS 原生 AI 陪伴客户端（Swift 6 + SwiftUI）。

「陪伴」是一款为 [AstrBot 陪伴插件（astrbot_plugin_private_companion）](https://github.com/menglimi/astrbot_plugin_private_companion) 及 CEP v2 生态打造的独立 iPhone 原生 App。它以纯浅色 / 纯深色 Apple 视觉语言、110 粒子连续物理意识光场、灵动岛 & StandBy 床头时钟、零侵入生态插件自动显隐机制，将语音、文字、相册、一起看、电脑同屏、互动形象与翻唱曲库统一融入随身陪伴体验。

---

## 核心功能与亮点

### 1. 旗舰「与你」全场景陪伴空间
- **110 粒子连续物理意识流体光场**：围绕固定在对话上方的伴侣头像实时演进，绝不随聊天记录增多被挤出屏幕；支持统一四态——**「静静等待」「在好好听」「在想回复」「正在讲话」**，状态切换丝滑连续不跳切。
- **真实上下行音频律动**：实时采集伴侣语音播放电平与用户开麦麦克风 RMS 能量，仅吸附约 1/3 内核粒子贴近头像承载主声波水波律动，外层粒子保留舒展空间层次。
- **流体触控交互**：触碰屏幕其他区域时粒子云泛起轻柔涟漪微扰；直接触摸或拖拽粒子云时，粒子像水一样被抹开与挤压，松手后通过弹簧阻尼柔和回流。
- **全能 `+` 扩展栏**：统一整合实时语音通话、文字气泡（本地持久化保留最近 60 条）、相册照片/视频发送、**一起看**（支持片源直链、B 站短链与整段分享文案）、**电脑实时画面**（CUA 同屏）与 **翻唱曲库**。

### 2. 零噪声 CEP v2 生态插件自动显隐
- 通过 `/status`、`/extensions` 与 `/events/ws` 实时探测电脑端已安装的生态插件；**未安装的插件对应入口（底部分栏、首页卡片、`+` 菜单、设置项、全局搜索、深链与快捷指令）全部自动隐藏，用户侧完全无感**。
- 已支持的生态联动（全部通过干净 CEP v2 协议无侵入透传，**不修改陪伴插件代码**）：
  - **「我会牵起你的手」（`touch_companion`）**：在「与你」顶部舞台完整无裁剪、无变形展示伴侣真实形象，支持轻触 / 抚摸 / 长按 / 自定义手势与提示词、Core Haptics 振感、聊天同源语音回复、对话/交互双神态同步开关，以及 `120 KB` 分片相册形象双向同步。
  - **「我生来一副好嗓音」（`singing_companion`）**：在「与你」`+` 菜单直连翻唱曲库，流式播放伴侣翻唱作品并驱动粒子声波律动。
  - **「我来帮你实现 AGI」（`pc_companion`）**：仅在她执行电脑操作且你在「与你」展开舞台时推送低流量实时画面，收起即停推，零额外 Token 消耗。
  - **「我会陪你看视频」（`video_watch`）**：通过 CEP 透传解析 B 站短链与分享文案，原生双轨音视频同步播放，伴侣讲话时自动降音。
  - **「陪伴游戏」（`game_companion`）**：独立底部分栏与 60/120Hz 流畅游戏大厅，支持原生对局与同源网页棋盘。
  - **「陪伴地图」（`map_companion`）**：独立地图分栏、3D/卫星/室内平面图、常用地点与低功耗位置共享。

### 3. iOS 原生深度集成
- **StandBy 床头 / 书桌陪伴时钟**：首页左上角极简表盘一键进入，支持 OLED 夜间微光模式；安装「我会牵起你的手」时自动以她的当前形象为全屏柔光背景，并结合位置与上下文动态生成非模板陪伴文案。
- **灵动岛 & 锁屏 Live Activities**：在「与你」通话/一起看/电脑协同/牵手互动或开启「此刻状态」时实时呈现，离开即清理零残留。
- **桌面与锁屏小组件 + iOS 18 控制中心控件**：自适应浅/深色光学玻璃设计，涵盖陪伴状态、纪念日倒数、双城天气与一键直达。
- **Apple HealthKit 健康同步**：隐私只读采集步数、睡眠与活动摘要，通过统一 `POST /health/snapshot` 上报伴侣。
- **省电模式联动 & 分类缓存管理**：自动跟随系统低电量模式与减弱动态效果收敛动画与轮询频率；设置页内置分类缓存管理（网络与图片 / 临时音频 / 网页与地图 / 本地聊天记录 / 外观偏好），一键清理不丢配对。
- **纯净陪伴通知**：过滤底层网关连接抖动，仅推送通话、一起看、纪念日、伙伴问候与互动回复。

---

## 系统要求与前置准备

| 项目 | 要求 |
|---|---|
| **iPhone** | iOS 18.0+（当前 Xcode 工程基线支持最新 iOS SDK） |
| **开发机** | macOS + Xcode 16+（Swift 6） |
| **服务端** | AstrBot + `astrbot_plugin_private_companion`（支持 CEP v2 / Mobile Gateway） |
| **可选生态插件** | `touch_companion`、`singing_companion`、`pc_companion`、`video_watch`、`game_companion`、`map_companion` |

---

## 快速开始（构建与安装）

### 1. 运行核心协议层测试（无需真机或模拟器）

```bash
git clone https://github.com/zhiyuWW/companion-ios.git
cd companion-ios
./Scripts/swift-test.sh
```

### 2. 使用 Xcode 打开并运行到真机

1. 双击打开 `CompanionApp.xcodeproj`。
2. 在 `CompanionApp` 与 `CompanionWidget` 两个 Target 的 **Signing & Capabilities** 中选择你自己的 Apple Developer Team（免费个人 Apple ID 也可自签，7 天重签一次；付费开发者账号可完整开启 HealthKit、App Group 与 1 年期签名）。
3. 连接 iPhone 并点击 **Run**，或使用仓库自带的一键自签安装脚本：

```bash
# 预览构建命令（不执行）
sh Scripts/selfsign.sh --team <YOUR_TEAM_ID> --device <YOUR_DEVICE_UDID>

# 执行 Release 归档、导出并安装到真机
sh Scripts/selfsign.sh --team <YOUR_TEAM_ID> --device <YOUR_DEVICE_UDID> --execute
```

> **注意**：免费个人账号如需构建，请按需在 Capabilities 中移除付费专属项（如 HealthKit / App Groups）。

---

## 配置与配对方式

### 1. 局域网一键扫码配对（推荐）
1. 在电脑端 AstrBot 的「陪伴小屋」→「手机端连接」中生成配对二维码或配对链接（`companion://pair?...`）。
2. 打开 iPhone 上的 **「陪伴」** App，选择 **扫码配对** 或 **粘贴配对链接**。
3. App 自动完成 `POST /auth/qr-redeem` 换取会话令牌，加密存入系统 **Keychain（`AfterFirstUnlockThisDeviceOnly`）**，永不写入明文 `UserDefaults`。

### 2. 局域网 / 远程 HTTPS 自动无感切线
- App 内置 `LanFirstRace` + `NWPathMonitor`：在家连 Wi-Fi 时优先走低延迟局域网直连，出门切蜂窝网络时自动切换至已配置的远程 HTTPS 线路。
- 出于 iOS ATS 安全合规要求，**公网远程地址必须为合法 `https://`**（App 绝不开启 `NSAllowsArbitraryLoads`）。
- 仓库 `Scripts/remote-tunnel.sh` 与 `Scripts/companion-frp-proxy.py` 提供三种远程 HTTPS 接入参考（Cloudflare Tunnel / Tailscale HTTPS / 本地反代 + 自建 CA 自测），可在「设置 → 连接与配对 → 一键体检」中实时诊断网络与证书状态。

---

## 架构与目录结构

```text
companion-ios/
├── CompanionKit/              # 纯 Foundation Swift Package（零 UIKit/SwiftUI 依赖，1300+ 契约单测）
│   ├── Sources/CompanionKit/  # Network / Protocol / Auth / Together / System / Settings / Games / Map / Health
│   └── Tests/CompanionKitTests/
├── CompanionApp/              # iOS 主应用（SwiftUI + Apple HIG Liquid Glass）
│   ├── Home/                  # 首页、StandBy 床头时钟、此刻状态、语音瞬间、手记
│   ├── Together/              # 「与你」主舞台、110 粒子意识流体光场、一起看、牵手互动、翻唱曲库、一起读
│   ├── Call/                  # 实时全双工/纯下行音频引擎与电平采集、相机推流
│   ├── Game/                  # 游戏大厅与原生/同源棋盘
│   ├── Map/                   # 地图、场景与室内平面图
│   ├── Settings/              # 分类缓存管理、CEP 生态扩展中心、一键体检、隐私与省电设置
│   └── System/                # CEP 生态门控、省电动效策略、Core Haptics、Live Activities、通知降噪
├── CompanionWidget/           # 桌面小组件、锁屏小组件、灵动岛 Live Activity、iOS 18 控制中心控件
├── Scripts/                   # swift-test.sh、selfsign.sh、check-docs.sh、remote-tunnel.sh 等工具脚本
└── docs/                      # 完整架构、协议、设计系统、测试与合规文档（见 docs/README.md）
```

---

## 隐私与安全基线

- **令牌零明文**：所有访问令牌与刷新令牌仅存 iOS Keychain（`AfterFirstUnlockThisDeviceOnly`），不进入日志与 iCloud 备份。
- **ATS 严格合规**：`Info.plist` 仅启用 `NSAllowsLocalNetworking = true`，禁止 `NSAllowsArbitraryLoads`。
- **隐私清单完备**：包含标准 `PrivacyInfo.xcprivacy`，无任何第三方埋点或广告 SDK。
- **零侵入架构**：严格遵循 CEP v2 协议，不要求修改陪伴插件核心代码。

---

## 许可协议

本项目采用 [MIT License](LICENSE) 开源。

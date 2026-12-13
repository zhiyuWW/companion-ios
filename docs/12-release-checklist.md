---
title: 12 发布检查清单（Release Checklist）
status: active
owner: 发布负责人
last_reviewed: 2026-12-10
related:
  - 09-release.md
  - 07-decisions/ADR-0004-appstore-compliance-baseline.md
  - 13-healthkit-bridge.md
  - 02-code-map.md
---

# 12 发布检查清单（Release Checklist）

[09-release.md](09-release.md) §5 是发布流程真源；本文件把它拆成可逐条打勾的核对项，并把**健康（HealthKit）**一项按 2026-12-10 用户裁定的如实口径固化。本文件只约束「发版前核对什么」，不改变功能范围。

## 1. 通用发布项（真源：09 §5）

| # | 检查项 | 判定方式 | 当前状态 |
|---|---|---|---|
| G1 | `swift test` / `xcodebuild test` 全绿 | 命令输出 | 本次只读复核未跑，发版时重跑 |
| G2 | 真机矩阵冒烟 | 真机记录 | 未核对 |
| G3 | 隐私清单与实际采集一致 | `plutil -p` + 代码 grep | ✅ 已满足（2026-12-10 补 `NSPrivacyCollectedDataTypeHealth`，清单现 5 类） |
| G4 | 权限文案齐全且与行为一致 | `Info.plist` 逐 key 比对 | ✅ 已满足（H4 已改为 App 内开关：默认开、可关；撤销读取仍走系统「设置 › 健康 › 数据访问」） |
| G5 | 无 `NSAllowsArbitraryLoads`，仅 `NSAllowsLocalNetworking` | grep = 0 | 本次复核确认（`CompanionApp/Info.plist:115-118`） |
| G6 | `GatewayClient` 90s / `HTTPTransport` 120s 未被改动 | git diff | 本次未改代码（工作树 clean） |
| G7 | 版本号递增、CHANGELOG 有本次条目 | 09 §4 | 发版时核对 |

## 2. 健康（HealthKit）—— 2026-12-10 用户裁定口径

**已定口径（不得再改回「不上传」）**：读取步数 / 睡眠 / 心率等健康数据 → 按日本地聚合 → 经 Outbox 上报到**用户自己配置的陪伴网关**（`POST /health/snapshot`），供已配对伙伴查看；不用于广告；不写入、不修改健康数据；未授权走空态、不显示任何数值。

### 2.1 口径与实现对照（只读复核结论）

| 口径 | 实现落点 | 结论 |
|---|---|---|
| 读取后经 Outbox 上报到用户自建网关 | `HealthUploadService.swift:129-148` → `HealthUploadPolicy.swift:87-100` → `Outbox.enqueue`（`HealthUploadPolicy.swift:44-48`） | 是，**有前置条件**（已配对且有 token、已授权、前台 30 分钟节流） |
| 真正发送 | `HomeModel.swift:140-142`（`/status` 成功后 `replayPending`）→ `Outbox.drain`（`Outbox.swift:257-304`） | 发送由首页 `/status` 成功触发，不是采集即发 |
| 端点 | `POST /health/snapshot`（V2-only；7.5.7 无此路由：`Endpoints.swift:69-71`） | 探测 404/405 时仅本机留存，不上报 |
| 失败重试 | 探测分类 `HealthEndpointProbe.swift:100-107`；Outbox 12 次上限、30s 指数退避（×2^(n-1)、±25%、上限 3600s）、404/405 终态、401 刷新一次（`Outbox.swift:155-157, 340-358, 384-404`） | 已实现 |
| 默认开关 | App 内开关 `AppSettings.healthUploadEnabled`（默认 **开**，口径向安卓看齐 = 保留上报）；设置页「生活与健康感知 › 健康数据投递到网关」系统 Toggle；关闭后 `HealthUploadService` 不探测/不入队，并清空本机待发与已入队健康快照（纯判定 `HealthUploadPolicy`） | **默认开（App 内可关）** |
| 未授权空态 | 二级页不渲染摘要 / 明细 / 上次读取卡，只显示状态卡与授权按钮（`HealthSummaryView.swift:17-21, 69-79`）；首页速览三列为 `--` 占位（`HomeQuickSheet.swift:176-190`） | 不显示数值；速览是占位符，不是空态卡 |
| 不写入 / 不修改健康数据 | 写权限恒空集（`HealthKitReader.swift:39, 88`）；无 `save` / `deleteObjects` / `HKObserverQuery` | 是 |
| 不用于广告 | 无广告 SDK、无 tracking；隐私清单 tracking=false | 是 |
| 未授权不得显示数值 | 同「未授权空态」 | 是 |

### 2.2 复核发现的阻塞项（H1–H5 已全部处理；各行标注状态与依据）

| # | 问题 | 证据 | 要求 |
|---|---|---|---|
| ~~H1~~ | ✅ 已修复（提交 `0d073f3`）：健康二级页改如实口径 | 复核 grep「未上传任何服务端」= 0 命中 | 无需再动 |
| ~~H2~~ | ✅ 已修复（提交 `0d073f3`） | 设置页健康行与说明同步改如实口径 | 无需再动 |
| ~~H3~~ | ✅ 已修复（提交 `0d073f3`） | 可用态说明与 `HealthKitReader` message 同步改如实口径 | 无需再动 |
| ~~H4~~ | ✅ 已改为「App 内开关」方案（2026-12-10 本轮）：设置页健康分组有默认开的系统 Toggle；`Info.plist` 文案如实补「可在 App 设置中关闭投递」；撤销读取仍走系统「设置 › 健康 › 数据访问」 | 文案与行为一致；真机授权流未验 |
| ~~H5~~ | ✅ 已解决（2026-12-10 本次） | 清单新增 `NSPrivacyCollectedDataTypeHealth`（Linked=true / Tracking=false / AppFunctionality），`plutil -lint` OK，现共 5 类 | 发版前用 `plutil -p` 复核一次 |

### 2.3 权限文案核对（`Info.plist:126-127`）

- 权限：`NSHealthShareUsageDescription`（读）；**无** `NSHealthUpdateUsageDescription`（不写）——与「不写入」口径一致。
- 文案必须覆盖：读取范围（步数 / 睡眠 / 心率等）、去向（用户自建陪伴网关）、用途（供已配对伙伴查看）、不用于广告、不写入健康数据。
- 出入项：H4 已落地 App 内开关（默认开）；以及「已开启」不等于「已发送」——发送依赖首页 `/status` 成功触发 Outbox 重放，文案**不要**写「实时 / 已同步」。

### 2.4 隐私清单（发布前必核）

- 必填：健康 / 健身数据类型（App Store Connect 隐私问答对应项），`Linked=true`（与已配对用户绑定）、`Tracking=false`、用途 `AppFunctionality`。
- 现状（2026-12-10 已补齐）：声明 5 类 —— DeviceID / UserID / AudioData / PreciseLocation / **Health**，全部 `Linked=true`、`Tracking=false`、用途 `AppFunctionality`；`plutil -lint` = OK。
- 仍待办：App Store Connect 隐私问答里同步勾选「健康与健身」并选择用途（App 功能），使三处口径一致（清单 / 权限文案 / ASC 问答）。

### 2.5 未真机验证项（如实标注，不得在商店描述里宣称）

- HealthKit entitlement 与真机授权弹窗：**未验**（免费 Apple ID 通常无法启用 capability，见 `09-release.md` §2 注、`ADR-0004` §3 第 6 条）。
- 真实网关 `/health/snapshot` 端到端：**未验**（7.5.7 无此路由，见 `13-healthkit-bridge.md` §9）。
- 30 分钟前台节流、退后台不联网的实际行为：**未真机验**。
- 授权拒绝 / 仅部分类型授权后的降级时序：**未真机验**。
- 端点探测 200 分支会真实写一行合成数据（今天 + `steps=1`，`HealthEndpointProbe.swift:86-98`）：**未与真实服务端联调**；需服务端确认是否按 `request_id` 的 `probe-` 前缀忽略。
- **结论：未真机验过授权流之前，发布材料不得声称「健康同步已可用 / 已验证」。**

### 2.6 发布打勾（健康项）

- [ ] H1–H3 文案改写并复跑 `plutil -lint`
- [x] H4 App 内开关落地（默认开）+ `Info.plist` 文案同步
- [ ] H5 隐私清单补健康数据类型
- [ ] 真机：HealthKit capability + 授权弹窗 + 拒绝路径
- [ ] 真实网关（实现 `/health/snapshot` 的版本）端到端一次，确认服务端回包 `accepted`
- [ ] 全仓确认无 UI 文案写「已同步到服务端」而未经服务端确认

## 3. 变更记录

| 日期 | 变更 | 依据 |
|---|---|---|
| 2026-12-10 | 新建本文件：健康一项按「读取后经 Outbox 上报到用户自建网关；不写入、不广告；未授权空态；未真机验授权流」固化，并登记 H1–H5 阻塞项 | 用户 2026-12-10 裁定；`ADR-0004` §4 第 4 条 |
| 2026-12-10 | 批次③ P3 判定：retry_nonce（硬阻塞）/ 中国轮廓多边形 / GPS 药丸 / PrivacyBadge 均登记为不做，本批无实现项 | `/tmp/upstream-sync/01-android-delta.md` §2/§4；`12-server-contract-verified.md:85,149,198` |

> 2026-12-10（health-toggle）：新增 App 内健康投递开关（默认开，口径向安卓看齐）；关闭 = 只本机读取展示、不再投递，已排队快照丢弃；同步 `Info.plist` 文案、docs/13 §9、ADR-0004 §4 第 4 条、docs/02 §1.8、docs/05 第 11 行。
## 4. 批次③ P3 遗留项判定（2026-12-10）

> 来源：上游 delta 报告 `/tmp/upstream-sync/01-android-delta.md` §2（P3 = #6/#7/#8/#9，#10 平台特有）与用户 2026-12-10 口径「没有上游/文档依据的项只登记，不凭空造 UI」。**结论：本批无可实现项、无代码/UI 改动**；G1（`swift test` / `xcodebuild test`）与 G6（90s/120s 未改）本轮不因本批变化，发版前仍按 §1 重跑。

| 项 | 判定 | 依据 | 发版影响 |
|---|---|---|---|
| 会话恢复 `retry_nonce` | **阻塞，不做** | 服务端 7.5.7/7.5.8 无 `/auth/*` 任何路由（[12-server-contract-verified.md](12-server-contract-verified.md):85,149,198）；上游 `AuthRepositoryImpl.kt:361-379`、`GatewayModels.kt:87`；iOS `GatewayClient.swift:124-135` 无该字段 | 无。会话到期仍只能重新 `/pair`（既有行为），不新增 404 调用 |
| 中国大陆轮廓多边形 | **不做（无消费者）** | Android `core/location/CoordinateSystemDetector.kt:175-178` 用于猜测坐标系；iOS CoreLocation 直出 WGS-84、不上报 coord_system（`LocationSharePolicy.swift:491`），M46 按显式 coord_system 换算（`SavedPlacesPanel.swift:270,289-294`） | 无。坐标合法性不受影响 |
| GPS 状态药丸 | **不做（无同层 UI）** | delta #8 + §4：iOS 无实景 3D 地球层/原生定位遥测条（`MapStageView.swift` 192 行仅 WKWebView 宿主），属新增功能非差异对齐；docs 无该层页面规格 | 无。地图主舞台行为不变 |
| PrivacyBadge | **不做（无宿主顶栏）** | delta #9 + §4：iOS 无该组件（Swift grep 0，仅 `DesignTokens.swift:282` 注释）；`03-design-system.md:208` 仅尺寸 token，无页面规格 | 无 |
| `SafeWebViewResourceInterceptor` | **不适用（平台特有）** | delta §4 可忽略清单 | 无 |
| #11–#13 / #15 | **不移植** | delta §2/§4；iOS 无对应物（#15 断言对象 GPS 药丸/拦截器/JS 注入均无等价层） | 无 |

**发版口径**：以上四项**不得**在商店描述或发布材料中声称已支持；`retry_nonce` 待服务端补 `/auth/*` 路由后另开 ADR/里程碑。

## 小组件审核与能力登记（ADR-0005，2026-12-10）

| 项 | 现状 | 审核口径 |
|---|---|---|
| target / 入口 | `CompanionWidget`（`.systemSmall`/`.systemMedium`/`.systemLarge` 三尺寸，Timeline 30 分钟；三尺寸共用同一份快照与同一套空态文案） | 与 Android 3 个部件不对齐，商店描述只能写「1 个小组件（3 种尺寸）」 |
| App Group capability | 双侧 entitlements 同组 `group.com.companion.space`，且**两侧 target 均已设 `CODE_SIGN_ENTITLEMENTS`**；2026-12-10 用付费账号 `-allowProvisioningUpdates` 构建后 `codesign -d --entitlements` 实测 App 与扩展**两份签名 entitlements 都含该组**（App 侧此前漏接，已修） | **免费 Apple ID 无 App Group** ⇒ 自动签名可能失败；失败须如实登记，不得关签名/删 entitlements 假装通过 |
| 网络 | 扩展**零网络请求**（不 import Network，不建 URLSession） | 无需 ATS 例外，不涉跟踪 |
| 健康 / 定位 | 扩展**不读 HealthKit / CoreLocation** | 隐私清单只需 UserDefaults CA92.1 |
| 快照字段 | `schema_version` / `paired` / `device_name` / `place_name` / `anniversary_title` / `anniversary_date` / `anniversary_date_iso` / `updated_at` | 无令牌、无 UMO/设备指纹、无健康原始数据、无经纬度 |
| 数据源 | `place_name` = 本机 `saved_places` 里 `updated_at` 最新的一条（并列取 id 大者），**只写名称、不写坐标**；无地点写 null。`anniversary_title`/`anniversary_date_iso` = 本机 `anniversaries` 表（v3 迁移）里「下一次最近」的一条，**只写标题 + YYYY-MM-DD**（不写 emoji/备注/时间戳） | 不得在商店描述/材料里声称小组件展示纪念日或地点坐标 |
| 空态降级 | App Group 不可用或快照损坏/版本不符 ⇒ 「还没有可展示的内容」，small/medium/large 逐字一致；large 的纪念日无数据时显示「纪念日 · 尚未接入」 | 不得伪造配对态或「已同步服务端」；不得用假日期/0 值填空 |
| 深链 | `companion://home` 已注册（`DeepLinkRouter.Route.home`），整块 `widgetURL` 指向它 ⇒ 点按回 App 首页（Tab 0，未配对也生效）；不设 `Link` 子控件，未知目标仍走中文降级 | 商店描述只能写「点按打开 App 首页」，不得声称跳到具体功能页 |
| 构建验证 | `xcodebuild -project CompanionApp.xcodeproj -scheme CompanionApp -destination 'generic/platform=iOS' -allowProvisioningUpdates build` = **BUILD SUCCEEDED**（2026-12-10 M9b 首验；2026-12-10 M9d 三尺寸 + widgetURL 后复跑仍 SUCCEEDED，0 个 error） | 换机器/换账号需重跑；CI 无账号时只能验证可编译 |
| 真机验证 | **未验**（App Group 读写、Widget 刷新、三尺寸实际渲染、`companion://home` 点按唤起、免费账号降级路径） | 未验前不得在提交材料里声称「小组件已可用」 |
| 诚实缺口 | 三尺寸与 home 深链已交付（2026-12-10）；**2026-12-10 补纪念日本地库**（v3 `anniversaries` 表 + DAO + 首页编辑面板 + 小组件 `anniversary_date_iso` 真实倒数），无数据时 large 仍显示「纪念日 · 尚未接入」；真机点按/尺寸渲染/前台通知 banner 未验 | 不造假数据：无纪念日时 `anniversary_*` 为 null，空态文案「还没有可展示的内容」不变；不宣称已同步服务端 |

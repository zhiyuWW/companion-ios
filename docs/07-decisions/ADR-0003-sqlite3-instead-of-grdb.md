---
title: ADR-0003 本地持久层实现降级：系统 SQLite3 模块替代 GRDB.swift（GRDB 在本机不可得）
status: accepted
owner: Lead
last_reviewed: 2026-12-10
related:
  - ADR-0002-grdb-over-swiftdata.md
  - ../01-architecture.md
  - ../02-code-map.md
---

# ADR-0003：持久层实现从 GRDB.swift 降级为系统 SQLite3 模块

- 状态：accepted（2026-12-10 Lead 采纳）｜Supersedes：**部分** ADR-0002（仅 §1 的「用 GRDB.swift 作实现」这一具体选型；ADR-0002 的核心否决理由——否决 SwiftData/CoreData 与「原始 JSON 文件库」、要求真 SQL + 可写 UPDATE 型数据归一化迁移——**继续有效**）
- 触发条件：ADR-0002 §5.2 的实施门禁 —— 首批 P1 落地前必须先验证 SPM 能解析到 GRDB。

## 1. 结论
**在 `CompanionKit` 内用系统 `SQLite3` 模块 + 自研薄封装（`Store/SQLiteDatabase.swift` 约 350 行、`Store/Migrations.swift` 约 250 行）实现持久层；`CompanionKit/Package.swift` 保持零外部依赖。**

## 2. 门禁实测结果（Lead 亲测，2026-12-10）
| 检查 | 结果 |
|---|---|
| `git ls-remote https://github.com/groue/GRDB.swift` | 挂起超时（>120s，未返回） |
| `curl https://github.com/groue/GRDB.swift.git/info/refs?service=git-upload-pack --max-time 10` | `http_code=000`，connection timed out |
| `curl https://github.com/groue/GRDB.swift --max-time 8` | `000`，8s 超时 |
| `curl https://codeload.github.com/groue/GRDB.swift/tar.gz/refs/tags/v7.0.0 --max-time 8` | **200**（tarball 可下） |
| `ls ~/Library/Caches/org.swift.swiftpm/repositories` | 空（无任何 SPM 缓存） |
| `find ~/Library/Developer/Xcode/DerivedData ~/Documents -iname 'GRDB*'` | 0 命中（磁盘无 GRDB） |
| `libsqlite3.tbd`（iPhoneOS.sdk / iPhoneOS27.2.sdk） | 均存在 |

⇒ SPM 走 git 协议取 GRDB **在本机不可行**；ADR-0002 §5 的退路依次是「vendored 源码 → 拆 `CompanionKitStore` 独立 target → 退回 JSON 文件模式」。

## 3. 为什么不用 vendored GRDB（§5 退路 1）
codeload 可下 tarball，技术上能 vendor。但代价：把约 3.5 万行 / 200+ 文件的第三方源码树塞进本仓库，且该仓库的硬约束是「零提交 + 逐文件文档对照 + 每次里程碑全量验证」；vendoring 会让 `02-code-map.md` 对照表失效、让 `git status` 基线从 9 条变成 200+ 条、并给每个后续里程碑加上第三方代码的编译时间与审计面。**为一个 `saved_places` 首表不值得。**

## 4. 为什么系统 SQLite3 满足 ADR-0002 的核心要求
- **真 SQL**：建表/索引/ORDER BY/事务全都有，`Store/Daos/*` 可直接照 `Entities.kt` 逐字段翻译。
- **UPDATE 型数据归一化迁移可表达**（这是否决 SwiftData 的唯一决定性理由）：自研迁移器每一步就是一个闭包，里面可以执行任意 DML —— 上游 Room 4→5 的 GCJ02/BD09→WGS84 `UPDATE` 循环照抄即可；本 ADR 附带要求：迁移器必须有「`UPDATE` 型迁移能跑通」的测试（P1 已落一条演示步）。
- **零外部依赖、零网络**：`import SQLite3` 是平台 SDK 自带模块（libsqlite3.tbd），SPM 不需要任何 `dependencies:`；对「本机常年无法访问 github.com」的环境是唯一可持续方案。
- **`swift test` 可跑**（R4 的全部意义）：Foundation-only，内存库 `:memory:` 直接单测，不需要模拟器。
- **合规可控**：`isExcludedFromBackup` + 文件保护等级由我们自己在 `AppDatabase` 里设（ADR-0002 §5.3 的要求不变）。

## 5. 代价与缓解
| 代价 | 缓解 |
|---|---|
| 失去 GRDB 的 `DatabaseMigrator` / Record / 观察能力 | 自研迁移器只做「顺序 + 事务 + `user_version` + 幂等」四件事（约 250 行）；DAO 手写 SQL，全部有单测 |
| 手写绑定/取值易错（类型、NULL、blob） | `SQLiteValue` 枚举闭合取值路径；`Row` 取不到返回 nil 不 crash；坏库文件有「可读错误而非崩溃」测试 |
| 并发模型要自己保证 | 单一 `SQLiteDatabase` 实例 + 内部锁；写走 `BEGIN IMMEDIATE`；`01-architecture.md:142`「禁止主线程同步 DB 读」不变 |
| 将来若想换 GRDB | 协议层（`SavedPlaceRepository` 等）不泄漏 sqlite 句柄；换实现只改 `Store/` 内部 |

## 6. 生效范围
- 本 ADR 生效后，ADR-0002 里所有出现「GRDB」「`DatabaseQueue`/`DatabasePool`」「`DatabaseMigrator`」的具体实现描述，实现细节以本 ADR 为准；表结构、迁移版本号（对齐 Room v5）、数据归一化要求、备份排除与文件保护、分阶段落地顺序（P1 saved_places → P2 写作域 → P3 位置域 → P4 剩余四表）**均不变**。
- 待同步文档（Lead 负责）：`docs/01-architecture.md`（D4 import 白名单加 `SQLite3`；删「GRDB 待定」措辞）、`docs/02-code-map.md`、`docs/07-decisions/README.md` 索引、ADR-0002 头部加 `amended by ADR-0003` 标注。
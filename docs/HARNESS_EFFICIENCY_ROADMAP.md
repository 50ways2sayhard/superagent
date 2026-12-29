# Harness 效率与 Inbox-Outbox 正交优化路线图（P1–P8）

> 制定日期：2026-12-25  
> 参考来源：MiniMax Code / Bunny（[`MiniMax-AI/minimax-code`](https://github.com/MiniMax-AI/minimax-code) v0.8.5，`arXiv:2612.13801` *MiniMax Code: Harness Engineering for Agent Efficiency*）  
> 约束基线：[`ARCHITECTURE.md`](../ARCHITECTURE.md)、[`AGENTS.md`](../AGENTS.md)、[`docs/adr/README.md`](adr/README.md)、[`docs/postmortems/README.md`](postmortems/README.md)

本路线图将借鉴自 Bunny（Token 效率、人类注意力效率、Inbox-Outbox 事件驱动、记忆与技能生态）的优化项拆分为 **8 个相互正交的独立计划（P1–P8）**，按 **Wave 1 → Wave 2 → Wave 3** 分批推进。

---

## 0. 状态总览

| 计划 | 名称 | 波次 | 状态 | 主要落点 | 独立验收指标 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **P7** | 注意力效率度量与非对称配型 | Wave 1 | ✅ | `src/hub/inspect/usage.ts`、`src/hub/repos/*`、`clients/cli/commands/inspect.ts`、`config/examples/*.yaml`、`clients/cli/commands/init.ts` | `superagent metrics` 输出 `attention` 成对指标；示例配置固化强协调 + 快执行分层 |
| **P1** | 前缀缓存冻结与头尾截断 | Wave 1 | ✅ | `src/protocol/text.ts`、`src/adapters/sessions/shared/prefix-freeze.ts`、`src/adapters/sessions/shared/mcp-codemode.ts`、`src/adapters/sessions/{main,role,plan}/*`、`src/hub/session/engine.ts`、`src/adapters/runner/agents/tool-summary.ts` | Compaction 窗口内改记忆/改 MCP 前缀字节 100% 稳定（增量转尾部 delta）；截断保留头尾与读取指针 |
| **P4** | Inbox-Outbox 调度韧性与削峰 | Wave 1 | ✅ | `src/hub/store/db.ts`（`effect` 增量列）、`src/hub/repos/effects.ts`、`src/hub/engine/effects.ts`、`src/hub/engine/reports.ts`、`src/config/{defaults,hub}.ts` | 后台事件让位真人直聊；Relay 60s 限流与 `sameOrigin` 同源分组；`effect` 租约与低频 Backstop 对账 |
| **P3** | 持久化 State-Delta 基线同步 | Wave 1 | ✅ | `src/hub/store/db.ts`（新增 `session_delivery_baseline`）、`src/hub/repos/delivery-baseline.ts`、`src/hub/inspect/brief.ts`、`src/adapters/sessions/main/pi.ts` | 后台状态变化下轮自动差量同步、自写 `absorb` 防回声、提交后推进基线、压缩后全量对齐 |
| **P2** | 长会话全文回查与低水位压缩 | Wave 2 | ✅ | `src/hub/store/db.ts`（新增 `conversation_fts`）、`src/hub/repos/conversations.ts`、`src/hub/inspect/conversation-search.ts`、`src/adapters/sessions/shared/pi-host.ts`、`src/adapters/sessions/{main,plan}/*` | 跨 compaction 周期检索与回读历史原话；评估将自动压缩水位降至 `0.6–0.7 L_max` |
| **P5** | 执行槽位池与防失控守卫 | Wave 2 | ✅ | `src/hub/engine/assignments.ts`、`src/hub/engine/stall.ts`、`src/adapters/sessions/shared/dispatch-guard.ts`、`src/config/{defaults,workers}.ts` | Worker 并发上限 + 等人工让槽；重复报错静默标 `[stalled]`；Router 首轮防抢活软拦截 |
| **P6** | 记忆遗忘墓碑与空闲期结构化整理 | Wave 3 | ✅ | `src/hub/services/memory.ts`、`src/hub/services/memory-consolidation.ts`、`src/hub/repos/memory.ts` | `deleted` 记忆作遗忘墓碑防复发；忽略提炼提案持久化 `promotion_dismissed_at`；空闲 30 分钟后无锁 0-token `lint` 合并重复 `note` 与归档过期短记忆（语义捕获与提炼保持由语言无关的 `sa_memories` / 问答「记住」 / `propose_memory_promotion` 驱动） |
| **P8a** | 技能目录预算与按需加载 | Wave 3 | ✅ | `src/protocol/skills.ts`、`src/hub/services/skill-budget.ts`、`src/hub/orchestration/roles.ts`、`src/adapters/sessions/role/role-tools.ts`、`src/hub/hub.ts` | 收紧 `directSolo` 内联 16KB Skill，按 30 天衰减频次控制目录预算 |
| **P8b** | 跨工单 Deliverables Library | Wave 3 | ✅ | `src/hub/repos/{assignments,plans}.ts`、`src/hub/inspect/{views,index}.ts`、`src/api/routes/tickets.ts`、`clients/gui/lib/core/models/insights_models.dart`、`clients/gui/lib/features/tickets/ui/inspector/artifact_detail_dialog.dart`、`clients/gui/lib/features/tickets/ui/board/deliverables_library_view.dart` | 汇总正式产出（排除 `handoff`），衔接 [`design/artifacts-list-demo.html`](design/artifacts-list-demo.html) 反跳原会话 |

> 状态标记：`⏳` 待开始 · `🚧` 进行中 · `✅` 已完成

---

## 1. 正交性原则与软协同

1. **单一问题域**：每个计划只解决一类明确瓶颈，可独立分支、独立测试、独立回滚。
2. **文件与 Schema 隔离**：核心模块与新增 SQLite 表/列各自归属单一计划，仅在总装配文件（`db.ts`、`hub.ts`、`config/defaults.ts`）有极轻触碰。
3. **软协同关系（非硬阻塞）**：
   - **P7 → 全部**：先立「token 成本 vs 人类注意力税」成对标尺，后续 P1–P5 均可用前后数据验收。
   - **P2 内部先后**：先落 `conversation_search` / `conversation_read`，再调低压缩水位（避免无回查导致记忆准确率下跌）。
   - **P5 → P3**：P3 的 Delta 基线可直接承载 P5 的 `[stalled]` 静默标记，但双方各自独立可运行。

---

## 2. 各计划范围与验收标准

### P7 — 注意力效率度量与非对称配型（Wave 1）
- **度量**：在 `MetricsView`（`src/hub/inspect/usage.ts`）新增 `attention` 字段，汇总人类干预次数（跟进 `input` + 已回答人类提问）、每单平均干预数、用户侧可读消息数/字符/估算 token、以及首轮审查通过率（`review.verdict` round=1）。在 `superagent metrics` 中并列展示。
- **配型模板**：`config/examples/{capabilities,workers,roles}.example.yaml` 增加 `coder.fast` 与 `claude-fast` 示例，固化「强协调模型（Router / Role / Plan，约 10% token）+ 快/重分层 Worker（约 90% token）」推荐；`superagent init` 保持现有探测行为不变并补充配型注释提示。

### P1 — 前缀缓存冻结与头尾截断（Wave 1）
- **统一头尾截断**：在 `src/protocol/text.ts` 提供 `truncateHeadTail()`（安全处理 UTF-16 代理对、保留原文指针、支持单行/多行模式），接入 `eval.recentConversation`、`readMessage`、`handbackDeliverable` 与 `tool-summary.ts` 的 `head-tail` 选项。
- **Compaction 窗口前缀冻结**：在 `src/adapters/sessions/shared/prefix-freeze.ts` 提供 `PrefixWindowFreezer`，按 `pi-durable` 的 `headId` + `pi.system` 窗口判断是否冻结。窗口内 `adaptive_memories` 与 `mcp-codemode` 工具声明字节不变；中途变更经持久化 `sa.prefix_delta` 用户消息追加至尾部（重启安全）；`compact()` 重建窗口后自动刷新前缀基线并停止发送冗余 delta。

### P4 — Inbox-Outbox 调度韧性与削峰（Wave 1）
- 真人 `explicit` 优先、后台 `eval`（`cron` / `inferred` / `session_notice`）在有待处理人类输入时让位（FIFO yield）。
- 在现有 `relayBatchWindowMs` 基础上补滚动 60s 限流（联动延后 `relay_deadline`）、按 `originChannel` 做 `sameOrigin` 同源分组、外部渠道 `retriedOnFailure` 中间报错降噪。
- `effect` 表增轻量 claim lease（重启回收过期租约）+ Watchdog 5 分钟低频 Backstop 孤儿终态对账（带补捞上限）。

### P3 — 持久化 State-Delta 基线同步（Wave 1）
- 新增 `session_delivery_baseline(session_key, entry_key, fingerprint, updated_at)` 表。
- 每次主会话开 Turn 前生成增量 `[State Delta]`（超额按优先级只报计数且标记 `pending` 不推进基线）；仅在提交入史后 `advance`（带 `updated_at <= prepared_at` 防覆盖）；本轮自写操作 `absorb` 防回声；`compact()` 清空基线退回全量 L0 Brief。

### P2 — 长会话全文回查与低水位压缩（Wave 2）
- 对 `conversation` 建 FTS5 索引，提供只读 `conversation_search`（关键词/OR/时间窗/scope 过滤/分页/`relaxed`）与 `conversation_read`（`around` 邻居 + `offset` 分片），维持不可信文本隔离。
- 检索就绪后再评估将 `pi-durable` 自动压缩水位调低至 `0.6–0.7 L_max`。

### P5 — 执行槽位池与防失控守卫（Wave 2）
- 全局 / 按 Profile `max_concurrent_workers` 槽位池，`pending` FIFO 排队，Ticket 进入 `waiting`/`person/*` 时自动释放槽位。
- 基于重复错误/无进展窗口的轻量静默 `stalled` 打标（进 L0 Brief，不弹窗打扰人）。
- 复用 `prose-question-guard` 的“首拦次放”模式，为 Router 增加 `first-lookup` 防抢活软拦截与 `round-budget` 提示。

### P6 — 记忆遗忘墓碑与空闲期结构化整理（Wave 3）
- `deleted` 记忆作为遗忘墓碑约束后续写入与提炼，防止已删除偏好复发；用户忽略提炼建议后持久化 `promotion_dismissed_at` 防止重复提议。
- 主会话空闲 30 分钟后触发每日最多一次的无锁 0-token `lint`（语言无关）：自动合并重复 `note`、归档过期/超期短记忆，异常指数退避且启动可降级；语义偏好捕获与晋升提案统一由语言无关的 `sa_memories`、问答卡「记住」与 `propose_memory_promotion` 入口发起。

### P8a / P8b — 技能目录预算与交付物库（Wave 3）
- **P8a**：收紧 `role-tools.ts` `directSolo` 内联全文，按 30 天衰减频次配额目录描述并按需加载（对接 `ARCHITECTURE.md` §9）。
- **P8b**：跨工单/Plan 聚合正式交付物 API 与 GUI 视图（排除内部 `handoff`），支持反跳原会话。

---

## 3. 明确不做与工程红线

1. **严守不可信文本隔离**：外部消息正文绝不拼进 System Prompt、RoleCard 或 `journal`；回查工具与 `sa.prefix_delta` 只搬运受控数据通道内容或已确认记忆，不绕过权限边界。
2. **严守授权与数据分级**：Policy 版本、`Gate -> Mandate`、Data Class 与 `roles.workers` 白名单始终由宿主代码强制执行，任何优化不得放宽授权。
3. **不削弱既有架构守卫**：严禁调松 `test/architecture.test.ts` 或 `test/e2e/milestones.test.ts` 断言；所有新增 SQL 必须封装在 `src/hub/repos/` 内。
4. **保持 `erasableSyntaxOnly` 兼容**：禁止 `enum` / `namespace` / 构造参数属性，相对导入带 `.ts`，纯类型使用 `import type`。

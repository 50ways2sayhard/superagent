# SuperAgent 参考 Eta 全面优化改造方案（Eta Optimization Plan）

> 基于对 `eta v0.5.0`（[`0xfe-project/eta`](https://github.com/0xfe-project/eta)）本地运行实例与开源架构的深度体验，结合 SuperAgent v0.6 单节点控制面与 Flutter GUI 现状（[`ARCHITECTURE.md`](../ARCHITECTURE.md)、[`docs/GUI.md`](GUI.md)、[`docs/UX_OVERHAUL_PLAN.md`](UX_OVERHAUL_PLAN.md)）制定本全栈优化路线。

---

## 1. 目标原则与边界

### 1.1 核心目标
吸收 `eta` 在**视觉清晰度、上下文透明度、分层自治降噪、任务规划与运维可视化**上的优秀实践，同时**坚守 SuperAgent 的核心控制面护城河**：
- 单机单进程 + 单 SQLite 文件的零重依赖简洁架构；
- 不可变 `Trigger`、确定性 `Gate`、不可变 `Mandate` 授权边界；
- 唯一出口 `Router`（主会话）+ `Role` 协作层；
- 严格不可信文本隔离、全链路 `journal` 可观测、Decision Log 与 `replay` 规则回测。

### 1.2 明确不做（Non-Goals）
1. **不恢复多机 Daemon / BYOM**：v0.6 已明确收拢为单机控制面，本计划不重新引入远程节点、租约或跨机调度。
2. **不把单出口 Router 退化为自由群聊**：保持“角色不对人直接说话、出口唯一、授权由代码强制执行”的治理纪律，只借鉴 eta 的可视化透明度和交互顺滑度。
3. **不引入重型外部 Sidecar**：不引入 Python + PostgreSQL/pgvector 记忆服务或自研 ESM 沙箱运行时。

### 1.3 必须遵守的工程红线与 Standing Rules
本计划所有增量实现均须严格遵循 [`docs/postmortems/README.md`](postmortems/README.md)、[`src/AGENTS.md`](../src/AGENTS.md) 与 [`clients/gui/AGENTS.md`](../clients/gui/AGENTS.md)：
- **不可信文本隔离（Rule #1）**：外部消息正文绝不拼进 prompt、RoleCard 或 `journal`；上下文检查与副作用审计只展示路径、命令前缀、工具名与成败标记，不泄露未清洗正文。
- **同事务记录（Rule #6）**：所有状态变更（重试、Lead 自答、自动归档、依赖唤醒、Cron 变更）必须在同一 `tx(db, ...)` 内写入 `journal`。
- **可注入时钟与确定性（Rule #7）**：自动归档 TTL、Cron 预览与调度、重试计时一律使用注入的 `now`，测试通过推进时钟 + `drain()` 驱动，禁止 `sleep`。
- **Phase 语义不变量（Rule #29、#36）**：任何需人工操作才可推进的状态必须使用 `person/*`；系统可自动唤醒的等待（如依赖未满足、积压 `backlog`、`later` 闹钟）使用 `idle` 配合 `statusReason`。普通非 `long_lived` `ready` 无未闭环 PR/审查/`needsDecision: true` 时保持自动进入 `ended`。
- **模块依赖与语法守卫**：严守 `test/architecture.test.ts`（`hub` 不得直接导入 `runner` 或 `server`，须经 `protocol` / 注入接口桥接）及 `tsconfig.json` 的 `erasableSyntaxOnly`（禁用 `enum`/`namespace`/构造参数属性，相对导入带 `.ts`，类型导入用 `import type`）。
- **配置严肃性（Rule #38、#39、#43）**：所有新增配置项必须被真实执行；角色配置热保存须同步更新缓存的 `(role, ticketId)` 会话。
- **角色兜底与 GUI 健壮性（Rule #32、#46、#47）**：Role 处理完 `worker_report` 若未行动须由 Engine 兜底避免掉入 `idle`；BLoC 周期 `Timer` 必须可注入且在测试中保持 `null`；折叠展开按钮必须用 `TextPainter.didExceedMaxLines` 判定真实溢出。

---

## 2. 总体路线图与阶段总览

本计划分为 **3 个阶段（P0 / P1 / P2）、9 个独立可交付工作项（E1–E9）**，每项均可独立实现、验证与回滚：

| 阶段 | 编号 | 工作项主题 | 涉及端 | 状态 | 核心验收命令 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Phase 1 (P0)** | **E1** | Run 留档耗时分解条、工具副作用审计与折叠思考过程 | `src/` + `clients/gui/` | 已完成 | `npm run typecheck && npm test` + `flutter analyze && flutter test` |
| **Phase 1 (P0)** | **E2** | Composer 显式「路由 / 指定角色 + 当前项目」响应者状态条与语义色板头像 | `src/` + `clients/gui/` | 已完成 | `npm run typecheck && npm test` + `flutter analyze && flutter test` |
| **Phase 1 (P0)** | **E3** | 失败 / 未匹配（`unplaced`）内联原因卡片、级联状态提示与一键重试 | `src/` + `clients/gui/` | 已完成 | `npm run typecheck && npm test` + `flutter analyze && flutter test` |
| **Phase 2 (P1)** | **E4** | Role 层「Lead-First 回答 Worker 提问」降噪策略 | `src/` + `clients/gui/` | 待开始 | `npm run typecheck && npm test` + `flutter analyze && flutter test` |
| **Phase 2 (P1)** | **E5** | Session 上下文 `stable` / `adaptive` 分层统计与 Prompt Cache 优化 | `src/` + `clients/gui/` | 待开始 | `npm run typecheck && npm test` + `flutter analyze && flutter test` |
| **Phase 2 (P1)** | **E6** | 右侧面板升级（上下文 / 产物 / 诊断）+ 可拖拽分栏 + 自动归档 TTL | `src/` + `clients/gui/` | 待开始 | `npm run typecheck && npm test` + `flutter analyze && flutter test` |
| **Phase 3 (P2)** | **E7** | GUI 定时任务（Cron）可视化管理与下次触发预览 | `src/` + `clients/gui/` | 待开始 | `npm run typecheck && npm test` + `flutter analyze && flutter test` |
| **Phase 3 (P2)** | **E8** | GUI 本地 Skills 可视化浏览器 & 本机运行时版本探针 | `src/` + `clients/gui/` | 待开始 | `npm run typecheck && npm test` + `flutter analyze && flutter test` |
| **Phase 3 (P2)** | **E9** | 工单看板多视图（看板 / 列表 / 依赖计划）、Token 显示开关与任务前置依赖（DAG） | `src/` + `clients/gui/` | 待开始 | `npm run typecheck && npm test` + `flutter analyze && flutter test` |

---

## 3. 详细改造方案

### Phase 1（P0）：执行透明度、派单确定性与错误恢复

#### E1：Run 留档耗时分解条、工具副作用审计（`effects`）与折叠思考过程

**目标**：将原始 `.runs/<assignment>/stream.jsonl` 与 `summary.json` 转化为一眼可读的四段耗时比例条、结构化副作用清单和对话流折叠步骤，消除排障黑盒。

- **后端改造（`src/`）**
  - [x] 新增 `src/hub/inspect/run-analysis.ts`（纯只读解析器）：
    - 按需读取 `<workRoot>/.runs/<assignment>/stream.jsonl` 与 `summary.json`，兼容 Claude Code `stream-json`、Codex JSONL、pi JSONL 以及 `superagent.turn` 边界记录。
    - 产出结构化 `RunAnalysis`：
      - `timingBreakdown`: `{ generationMs: number, readSearchMs: number, commandMs: number, toolMs: number, totalMs: number }`（按相邻事件时间戳差值归类计算，缺时间戳时安全降级为基于总耗时与调用数的估计或仅返回步骤统计）。
      - `effects`: `{ kind: 'fs.read' | 'fs.write' | 'shell' | 'tool', target: string, failed?: boolean, count?: number }[]`（仅提取路径、命令前缀、工具名与失败状态，**严禁回传文件内容或敏感正文**，遵守 Rule #1）。
      - `steps`: `{ index: number, kind: 'thinking' | 'tool' | 'text', label: string, durationMs?: number, failed?: boolean }[]`。
  - [x] `src/runner/archive.ts`：保持写入容错（吞掉写盘异常）不变；在 `RunArchiveWriter.stdout()` / `process()` 侧按需记录轻量时间锚点或 `summary.json` 补充 `stepStats`，确保解析稳定、零破坏性。
  - [x] `src/hub/clients/http.ts`：扩展 `GET/POST /api/v1/run` 响应，在保留原有 `entry` 与 `files` 字段的基础上附带 `analysis?: RunAnalysis`。
- **GUI 改造（`clients/gui/`）**
  - [x] `clients/gui/lib/core/models/ticket_models.dart`（经 `hub_models.dart` 导出）：新增 `RunAnalysisView`、`RunTimingBreakdown`、`RunEffectEntry`、`RunStepEntry`。
  - [x] `clients/gui/lib/features/shell/widgets/inspector/right_inspector_pane.dart`（`Runs` Tab）：
    - 顶部渲染等宽字体 + 4 色分段比例条（生成 / 读取与搜索 / 命令 / 其他工具）与各段耗时图例；
    - 下方展示结构化 `副作用清单 (effects)` 徽章（失败项高亮警示）及可展开步骤明细。
  - [x] `clients/gui/lib/features/shell/widgets/workbench/activity_widgets.dart` & `conversation_bubble.dart`：
    - 将已完成的执行步骤折叠为 Agent 回复顶部的单行轻量条 `> 思考与执行过程 (N 步 · 耗时)`，默认收起、点击展开；溢出展开开关严格使用 `TextPainter.didExceedMaxLines`（Rule #47）。
- **测试与验收**
  - [x] `test/hub/observability.test.ts`：覆盖 Claude Code / Codex / pi 样例 `stream.jsonl` 解析、无时间戳降级、以及敏感正文不泄露断言。
  - [x] `clients/gui/test/shell_helpers_test.dart` & `widget_test.dart`：验证比例条渲染、副作用徽章及折叠思考过程交互。

---

#### E2：Composer 显式「路由 / 指定角色 + 当前项目」响应者状态条与语义色板头像

**目标**：发消息前明确告知用户“谁会接手、落在哪个项目”，消灭路由黑盒焦虑，并提升多角色消息流辨识度。

- **后端改造（`src/`）**
  - [x] `src/hub/clients/http.ts`：`GET/POST /api/v1/roles` 响应补充 `defaultRole?: string`（取自 `settings.defaultRole`），与 `src/hub/session/tools.ts` 及 `src/hub/engine/eval.ts` 的路由优先级（`@role` > 项目 `ownerRole` > Router 自动分派 > `defaultRole`）完全对齐。
- **GUI 改造（`clients/gui/`）**
  - [x] `clients/gui/lib/core/models/governance_models.dart` & `clients/gui/lib/features/governance/governance_bloc.dart`：解析并保存 `defaultRole`。
  - [x] 新增 `clients/gui/lib/features/shell/widgets/center/composer_routing_bar.dart`，嵌入 `clients/gui/lib/features/shell/widgets/center/workbench_composer.dart` 输入框正上方：
    - 左侧：可点击快捷切换 Pill（`自动路由` + 各非只读角色带色块头像 Pill），选中角色时同步维护草稿中的 `@<role>` 或显式目标；旁侧展示当前已绑定的 `@<project>` Chip。
    - 右侧：实时响应者预测指示灯（绿点 + `将由 <角色名> 接手` / `将由总控自动分派`；在工单详情态则清晰显示 `跟进当前工单 · <角色名>`）。
    - 窄屏（`compact` / `medium`）自动将溢出角色折叠为 `+N` 下拉菜单。
  - [x] 升级 `clients/gui/lib/features/shell/widgets/common/role_avatar.dart`：为角色名称分配稳定的低饱和语义色板，统一用于消息气泡、侧边栏与 Composer 状态条。
- **测试与验收**
  - [x] `test/hub/client-api.test.ts`：验证 `/api/v1/roles` 返回 `defaultRole`。
  - [x] `clients/gui/test/shell_helpers_test.dart` & `widget_test.dart`：覆盖响应者预测纯函数（`@role` / `@project` / `defaultRole` / 工单详情态优先级）与切换 Pill 交互。

---

#### E3：失败 / 未匹配（`unplaced`）内联原因卡片、级联状态提示与一键重试

**目标**：让模型缺失、执行器不满足（`unplaced`）、环境失败或手动停止等故障态在对话流中自带清晰原因与一键恢复入口。

- **后端改造（`src/`）**
  - [x] `src/hub/inspect/views.ts`：`TicketView` 新增 `statusDetail?: string` 与 `canRetry?: boolean`（汇总自 `role_session_failed:<id>`、`placement.roleUnplaced`、最新 `assignment.failure` 或 `unplaced` `journal` 原因码，不含不可信正文）。
  - [x] `src/hub/engine/assignments.ts`、`src/hub/hub.ts`、`src/hub/clients/http.ts`：
    - 新增 `retryTicket(ticketId, by)` 与 `POST /api/v1/retry`（发起人或管理员可调用）：针对 `person/failed`、`person/blocked`、`unplaced`、`ticket_stopped` 工单，在同一 `tx(db, ...)` 内清除失败/停止/未匹配标记、记录 `journal('ticket.retried', ...)` 并重新入队 `role_card` 或 `launch`（若存在失败的 `eval` effect 则重排之）。
  - [x] `src/cli/commands/tasks.ts`：确保 `superagent retry <ticketId>` 走统一的 `/api/v1/retry` API。
- **GUI 改造（`clients/gui/`）**
  - [x] `clients/gui/lib/core/models/ticket_models.dart` & `superagent_client.dart`：同步 `statusDetail` / `canRetry` 字段与 `retryTicket(ticketId)` 方法。
  - [x] `clients/gui/lib/features/shell/widgets/workbench/ticket_conversation_view.dart` & `router_history_card.dart`：
    - 当工单处于 `person/failed`、`unplaced`、`statusReason == 'stopped'` 或存在重试倒计时（`retryAt`）时，在对话流底部渲染醒目内联原因卡片，包含：具体原因、下次自动重试倒计时、`立即重试` 按钮，以及 `unplaced` 场景下的 `前往执行器设置` 快捷跳转。
    - 对同会话内因前序失败而未执行的排队指令，渲染级联状态提示 `此消息未执行，原因同上`。
- **测试与验收**
  - [x] `test/hub/client-api.test.ts`：覆盖 `/api/v1/retry` 的鉴权（发起人/管理员/无权用户 403）、幂等性与各类故障态恢复。
  - [x] `clients/gui/test/blocs_test.dart` & `widget_test.dart`：覆盖内联错误卡片、一键重试加载态与级联未执行提示。

---

### Phase 2（P1）：分层自治、Prompt Cache 成本优化与工作台升级

#### E4：Role 层「Lead-First 回答 Worker 提问」降噪策略

**目标**：践行「注意力是预算」原则——Worker 遇到上下文内可解答的澄清问题时，先交由负责角色尝试回答并 `steer` 续跑，确实需要人工拍板或超限后再升级为 `person/answer`。

- **后端改造（`src/`）**
  - [x] `src/hub/settings.ts`、`src/hub/hub.ts`（`validateRoles`）、`src/server/config.ts`：
    - `RoleConfig` 新增 `leadFirstAnswer?: boolean`（`delegate`/`review` 角色默认 `true`，`solo` 可选）与 `maxLeadAnswers?: number`（默认 `2`，须为非负整数；遵守 Rule #38 严格校验与执行）。
  - [x] `src/hub/roles.ts`：
    - `RoleCard` 的 `worker_report` 分支增加可选字段 `workerWaiting?: { attempt: number; maxAttempts: number }`。
    - `handleRoleWorkerReport()` 收到 Worker 上报 `status: 'waiting'`（且未设 `later`）时：若所属角色开启 `leadFirstAnswer` 且 `hub_state` 中 `lead_answer_count:<ticketId>` 小于 `maxLeadAnswers`，向 Role 派发带 `workerWaiting` 信息的卡片；Role 调用 `steer` 回复该 Worker 时在事务内递增 `lead_answer_count:<ticketId>` 并记 `journal('role.lead_answered')`；若未开启或已达上限，则引导直接升级给人。
    - 扩展 `sessionEnded()`（遵守 Rule #46）：若 Role 处理 `worker_report (status: 'waiting')` 回合结束却既未 `steer`/`spawn` 也未 `report`/`handback`，Engine 自动兜底将原 Worker 提问转入 `person/answer` 并通知用户，绝不静默掉进 `idle`。
  - [x] `src/hub/session/role-tools.ts`：更新 `rolePrompt`，明确指引 Role 在收到 `workerWaiting` 时先查 `ticket_context` 与 `decision_log`，能明确答复则 `steer`，缺业务决策或已达上限则 `report(status: 'waiting', summary: ...)` 升级给人。
- **GUI 改造（`clients/gui/`）**
  - [x] `clients/gui/lib/core/models/governance_models.dart` & `clients/gui/lib/features/shell/widgets/stages/role_editor_card.dart`：在角色编辑表单中暴露「优先由角色回答执行器提问」开关与「最大自答次数」数字项（仅在有 worker 的协作模式下展示）。
- **测试与验收**
  - [x] `test/hub/roles.test.ts`：覆盖 Role 直接 `steer` 解惑、超 `maxLeadAnswers` 强制升级 `person/answer`、Role 沉默触发 `sessionEnded` 兜底、关闭开关直达 `person/answer`。
  - [x] `clients/gui/test/widget_test.dart`：验证角色表单保存与回显 `leadFirstAnswer` / `maxLeadAnswers`。

---

#### E5：Session 上下文 `stable` / `adaptive` 分层统计与 Prompt Cache 优化

**目标**：按 Prompt Cache 友好顺序拆分系统提示词（静态前缀在前、动态内容在后），并在 GUI 暴露实时上下文水位与分段明细，既降本提速又方便排查上下文膨胀。

- **后端改造（`src/`）**
  - [x] `src/hub/session/tools.ts` & `src/hub/session/role-tools.ts`：将单一 `section` 拆分为有序的 `pi-durable` 分区：
    - **Stable 前缀区（高度稳定，最大化缓存命中）**：`base`（协议与安全红线）、`persona`（角色定义与协作规则）、`skills`（已绑定技能摘要）、`platform`（工具契约）。
    - **Adaptive 尾部区（按回合变化）**：`steps`（当前工单阶段与活跃步骤）、`decisions`（高信任 `decision_log` 定论）、`memory`（预留 `[untrusted notes]` 低信任槽位，严格与 `decision_log` 分离，绝不扩大授权）。
  - [x] 新增 `src/hub/session/context-inspect.ts`：
    - 为 `PiMainSession` 与 `PiRoleSessions` 增加只读方法 `inspectContext(ticketId?)`，返回 `SessionContextSnapshot`：
      - `target`（`'main'` 或 `ticketId`）、`model`、`contextWindow`、`estimatedTokens`、`utilizationRatio`；
      - `stable: { totalTokens, sections: { id, label, tokens, text }[] }`；
      - `adaptive: { totalTokens, sections: { id, label, tokens, text }[] }`；
      - `cacheStats?: { cacheReadTokens, cacheWriteTokens, hitRate }`（由会话最新 usage 聚合）。
  - [x] `src/hub/clients/http.ts`：新增 `GET/POST /api/v1/context`（支持 `target: 'main'` 或 `ticketId`，校验发起人或管理员权限，严守 Rule #1 不拼接未清洗外部正文）。
- **GUI 改造（`clients/gui/`）**
  - [x] `clients/gui/lib/core/models/insights_models.dart` & `superagent_client.dart`：新增 `SessionContextView`、`ContextZoneView`、`ContextSectionView` 与 `fetchContext()`。
  - [x] 在右侧面板「上下文」Tab 中展示：Token 进度条（`已用 / 上限 · 占比%`）、缓存命中率徽章，以及可展开/一键复制的 `Stable（缓存区）` 与 `Adaptive（动态区）` 树状卡片。
- **测试与验收**
  - [x] `test/hub/main-session.test.ts`、`test/hub/roles.test.ts`：验证 `stable` section 顺序及内容不随动态工单状态变化。
  - [x] `test/hub/client-api.test.ts`：验证 `/api/v1/context` 权限控制与数据结构。
  - [x] `clients/gui/test/widget_test.dart`：验证上下文水位条与分段展开复制交互。

---

#### E6：右侧面板升级（上下文 / 产物 Deliverables / 诊断）+ 可拖拽分栏 + 自动归档 TTL

**目标**：让右侧面板从纯排障抽屉升级为日常可用的上下文/产物工作台，桌面端支持拖拽调宽，长会话提供 Minimap，同时为已结束工单补齐自动归档闭环。

- **后端改造（`src/`）**
  - [x] **产物聚合**：`src/hub/inspect/views.ts` & `src/hub/inspect/index.ts` 新增 `deliverables(ticketId?)`，从 `report` 表提取所有含 `deliverable`（`title`、`body`、`links`）与关联 `pr` 的交付物，按时间倒序返回 `DeliverableView[]`；`src/hub/clients/http.ts` 暴露 `GET/POST /api/v1/deliverables`。
  - [x] **自动归档 TTL**：
    - `src/hub/settings.ts`：`Timing` 新增 `autoArchiveAfterMs: number`（默认 `7 * 24 * 60 * 60_000`，即 7 天；设 `0` 关闭）；`src/server/hub-config.ts` 支持 `hub.yaml` `timing.auto_archive_days` 解析与校验。
    - `src/hub/engine/assignments.ts`：新增 `sweepAutoArchive(c)`，扫描 `ended IS NOT NULL AND archived IS NULL` 且 `ended.at + autoArchiveAfterMs <= c.now()` 的工单，在单事务内调用 `archiveTicketRecord(c, id, { by: 'system', at: c.now(), reason: 'auto_archive_ttl' })` 并写 `journal('ticket.auto_archived')`。既有 `reply`/`reopen`/`attach` 已自动解除归档。
    - `src/hub/hub.ts`：在 `drain()` 与 `start()` 定时 sweep 中调用 `sweepAutoArchive(c)`（使用注入 `now`，遵守 Rule #7）。
    - `src/hub/clients/http.ts`：在设置相关端点暴露读取与更新 `autoArchiveDays`（admin）。
- **GUI 改造（`clients/gui/`）**
  - [x] `clients/gui/lib/features/shell/lobe_shell_view.dart` & `shell_layout_cubit.dart` & `connection_storage.dart`：桌面端（`expanded`）引入左右栏可拖拽分隔条，并将用户调节的栏宽持久化到 `SharedPreferences`。
  - [x] `clients/gui/lib/features/shell/widgets/inspector/right_inspector_pane.dart`：将 `InspectorTab` 升级为 4 Tab——`上下文`（Token 水位 + Stable/Adaptive + 角色状态）、`产物`（Deliverables Markdown 渲染与外链打开）、`过程`（Trace + Runs 耗时条）、`详情`（Meta + Feedback）。
  - [x] `clients/gui/lib/features/shell/widgets/workbench/`：新增可选开启的右侧「对话索引」Minimap（圆点/方块快速跳至指定消息轮次）；设置页外观/常规项中增加「自动归档天数」与「对话索引 Minimap」开关。
- **测试与验收**
  - [x] `test/hub/hub.test.ts`：通过推进注入时钟验证自动归档 TTL 触发、写 `journal` 以及收到跟进回复后自动取消归档激活。
  - [x] `test/hub/client-api.test.ts`：验证 `/api/v1/deliverables` 聚合与排序。
  - [x] `clients/gui/test/widget_test.dart`：验证右侧 4 Tab 切换、产物渲染、分栏宽度状态与 Minimap 开关。

---

### Phase 3（P2）：定时任务、技能浏览器、运行时探针与任务依赖 DAG

#### E7：GUI 定时任务（Cron）可视化管理与下次触发预览

**目标**：把后端已有但仅靠手写配置的 `cron` 能力产品化，支持内联可视化创建、编辑、启停、立即执行与未来触发时间预览。

- **后端改造（`src/`）**
  - [x] 扩展 `src/hub/cron.ts`：
    - `CronJob` 支持 `job`、`enabled?: boolean`、`prompt?: string`、`role?: string`、`project?: string`、`ticketMode?: 'per_run' | 'long_lived'`、`at?: string[]`、`every_ms?: number`、`weekdays?: number[]`（0–6）、`timezone?: string`、`cron?: string`（零依赖纯 TS 5 段标准 cron 表达式解析器）。
    - 新增纯函数 `previewNextRuns(job: CronJob, now: number, count = 5): number[]`，计算未来 N 次精确触发时间戳。
    - `dueSlots()` 跳过 `enabled === false` 的任务，并兼容新调度字段（严格使用注入 `now`）。
  - [x] `src/server/config.ts` & `src/hub/hub.ts`：支持 `cron.yaml`（与同目录自动发现机制一致）的读写持久化与运行期热更新 `setCronJobs()`、`runCronJobNow(job, by)`。
  - [x] `src/hub/clients/http.ts`：新增 `GET/POST /api/v1/cron`（返回任务列表、最近触发时间、关联工单及 `nextRuns`）、`POST /api/v1/cron/save`（admin）、`POST /api/v1/cron/delete`（admin）、`POST /api/v1/cron/run-now`（admin）。
- **GUI 改造（`clients/gui/`）**
  - [x] `clients/gui/lib/core/models/governance_models.dart` & `governance_bloc.dart`：新增 `CronJobView` 及加载/保存/删除/立即执行事件。
  - [x] 新增 `clients/gui/lib/features/shell/widgets/stages/cron_stage.dart`（接入 `SettingsStage` 或主导航），采用 **Master-Detail 内联分栏**：
    - 左栏：任务列表（名称、启停开关、频率摘要、最近状态、一键立即运行）。
    - 右栏：内联表单（名称、任务要求、指定角色/项目、长期工单模式、频率切换 `每天 / 每周 / 间隔 / 自定义 Cron`、周几 Pill、时间、时区、**实时预览未来 5 次触发时间**）。
- **测试与验收**
  - [x] `test/hub/cron.test.ts`：覆盖 `weekdays`、5 段 `cron` 表达式、`timezone`、`previewNextRuns`、禁停状态、`run-now` 及热更新持久化。
  - [x] `test/hub/client-api.test.ts` & `clients/gui/test/widget_test.dart`。

---

#### E8：GUI 本地 Skills 可视化浏览器 & 本机运行时版本探针

**目标**：无需切终端翻目录，在 GUI 内即可浏览本机加载的 `SKILL.md` 文件树与元数据，并在执行器页实时看到本机 `Claude Code` / `Codex` / `Pi` 版本与可用状态。

- **后端改造（`src/`，严守 `test/architecture.test.ts` 模块边界）**
  - [x] `src/protocol/assignment.ts`：在 `Executor` 接口上扩展可选只读方法（避免 `hub` 导入 `runner`）：
    - `listSkills?(): LocalSkillSummary[]`（含 `name`、`version`、`bind`、`when`、`report`、`description`、`files: string[]`）
    - `readSkillFile?(name: string, relPath: string): { path: string; content: string } | null`
    - `reloadSkills?(): LocalSkillSummary[]`
    - `probeRuntimes?(): Promise<RuntimeProbeResult[]>`（`agent`、`bin`、`available`、`version?`、`error?`）
  - [x] `src/runner/config.ts` & `src/runner/runner.ts`：
    - 实现上述只读接口：解析 `SKILL.md` YAML Frontmatter（`name` / `description`）与相对文件清单；`readSkillFile` 做严格的 `resolve` + 前缀校验防止路径穿越；支持 `reloadSkills()` 刷新 `localSkills`。
    - 复用/抽象 `cli/commands/init.ts` 的 CLI 探测逻辑实现 `probeRuntimes()`（探测 `claude`、`codex`、`pi` 版本与可用性）。
  - [x] `src/hub/clients/http.ts`：暴露 `GET/POST /api/v1/skills`、`GET/POST /api/v1/skills/file`、`POST /api/v1/skills/reload`（admin）、`GET/POST /api/v1/runtimes/probe`（admin）。
- **GUI 改造（`clients/gui/`）**
  - [x] 新增 `clients/gui/lib/features/shell/widgets/stages/skills_stage.dart`：按名称搜索 + `bind` 模式筛选 + 刷新按钮；点击任意 Skill 进入内联文件浏览器（面包屑路径 + 目录树 + 折叠 Frontmatter 元数据 + Markdown 正文渲染）。
  - [x] 升级 `clients/gui/lib/features/shell/widgets/stages/executors_section.dart`：顶部增加「本机运行环境自检」状态栏（展示各 CLI 探测版本、可用状态与缺失提示 + `重新检测` 按钮）。
- **测试与验收**
  - [x] `test/architecture.test.ts`：确保零越界依赖。
  - [x] `test/runner/`：覆盖 Frontmatter 解析、路径穿越拦截（`../` 返回 `null`/400）、`reloadSkills` 与 `probeRuntimes`（用 fake CLI）。
  - [x] `test/hub/client-api.test.ts` & `clients/gui/test/widget_test.dart`。

---

#### E9：工单看板多视图（看板 / 列表 / 依赖计划）、Token 显示开关与任务前置依赖（DAG）

**目标**：让复杂多步骤工程任务可以拆成带前后依赖的工单图（DAG），上游完成后自动解锁下游执行，并在看板中支持多视图切换与 Token 成本透明展示。

- **后端改造（`src/`）**
  - [x] `src/hub/store.ts`：`SCHEMA` 新增 `CREATE TABLE IF NOT EXISTS ticket_dep (ticket_id TEXT NOT NULL, depends_on TEXT NOT NULL, created_at INTEGER NOT NULL, PRIMARY KEY (ticket_id, depends_on))` 及反向索引 `ticket_dep_on (depends_on)`（自动兼容既有 `hub.db`）。
  - [x] 新增 `src/hub/engine/dependencies.ts`：
    - `detectCycle(db, ticketId, dependsOn)`：DFS 环检测，存在环时拒绝并返回错误。
    - `hasUnmetDependencies(db, ticketId)`：检查所有前置 `depends_on` 是否均处于 `ended` 或 `archived`。
    - `unlockDependentTickets(c, completedTicketId)`：当任意工单进入 `ended` / `archived` 时，在**同一事务**内查找所有等待它的下游工单；若某下游工单的全部依赖均已满足且非 `backlog`，写 `journal('ticket.unblocked', ...)` 并入队 `role_card` / `launch` 自动启动。
  - [x] `src/hub/engine/eval.ts`、`src/hub/engine/assignments.ts`、`src/hub/roles.ts`、`src/hub/inspect/views.ts`：
    - 支持创建工单时携带 `dependsOn?: string[]` 与 `startMode?: 'immediate' | 'backlog'`。
    - 存在未满足依赖或处于 `backlog` 时暂不派发执行，`phaseOf()` 返回 `idle` 且 `statusReason` 为 `'waiting_deps'` 或 `'backlog'`（严守 Rule #29，不误占 `person/*` 红点）。
    - `TicketView` 补充 `dependsOn?: string[]`、`blocks?: string[]`、`usageSummary?: { totalTokens: number; costUsd?: number }`。
  - [x] `src/hub/clients/http.ts`：扩展 `ask` / `instruct` 接收可选 `dependsOn` / `startMode`；新增 `POST /api/v1/tickets/deps`（更新依赖关系并做环检测）与 `POST /api/v1/tickets/start`（将 `backlog` 工单转为立即执行）。
- **GUI 改造（`clients/gui/`）**
  - [x] 升级 `clients/gui/lib/features/shell/widgets/stages/board_stage.dart`：
    - 顶栏增加三视图切换：`看板` / `列表` / `依赖计划`（按拓扑层级分组展示上游 → 下游阻塞链与阻塞徽章）。
    - 增加 `视图` 弹出菜单开关：「显示 Token 与成本用量」，开启后卡片与列表行展示累计 Token 与 USD。
    - 增加 `+ 新建任务` 弹窗：支持项目/角色选择、多行 Markdown 要求、`等待（前置工单）` 多选器、以及 `就绪即开始` vs `先放积压` 切换。
- **测试与验收**
  - [x] 新增 `test/hub/dependencies.test.ts`：覆盖链式自动唤醒、多前置汇聚唤醒、循环依赖 400 拒绝、`backlog` 手动启动与重启恢复。
  - [x] `test/hub/client-api.test.ts` & `clients/gui/test/widget_test.dart`。

---

## 4. 跨栈变更清单总览

### 4.1 新增 / 扩展 Client API（`/api/v1/*`）
| 端点 | 方法 | 权限 | 所属工作项 | 用途 |
| :--- | :--- | :--- | :--- | :--- |
| `run`（扩展） | `GET` / `POST` | 登录用户 | E1 | 返回既有留档与 `analysis`（耗时占比、副作用、步骤） |
| `roles`（扩展） | `GET` / `POST` | 登录用户 | E2 / E4 | 补充 `defaultRole` 与角色 `leadFirstAnswer`/`maxLeadAnswers` |
| `retry`（新增） | `POST` | 发起人 / Admin | E3 | 对失败/未匹配/已停止工单清错并重新入队执行 |
| `context`（新增） | `GET` / `POST` | 发起人 / Admin | E5 | 返回主会话或工单角色的 `stable`/`adaptive` 上下文快照 |
| `deliverables`（新增） | `GET` / `POST` | 登录用户 | E6 | 聚合展示工单或全局 `Report.deliverable` 与关联 PR |
| `cron` / `cron/save` / `cron/delete` / `cron/run-now` | `GET` / `POST` | 读全员 / 写 Admin | E7 | 定时任务查询（含 `nextRuns`）、热保存、删除与立即触发 |
| `skills` / `skills/file` / `skills/reload` | `GET` / `POST` | 读全员 / 重载 Admin | E8 | 本机本地 Skills 列表、受控文件读取与热刷新 |
| `runtimes/probe` | `GET` / `POST` | Admin | E8 | 探测本机 `claude` / `codex` / `pi` CLI 版本与可用性 |
| `tickets/deps` / `tickets/start`（及扩展 `ask`/`instruct`/`tickets`） | `POST` | 发起人 / Admin | E9 | 维护工单前置依赖（含环检测）、启动 `backlog` 工单 |

### 4.2 SQLite Schema、配置与文档同步
- **新增表**：`ticket_dep`（E9，使用 `CREATE TABLE IF NOT EXISTS` 兼容既有库）。
- **新增 `hub_state` 键**：`lead_answer_count:<ticketId>`（E4）、`ticket_backlog:<ticketId>`（E9）。
- **配置扩展**：
  - `roles.yaml`：`lead_first_answer`、`max_lead_answers`（E4）；
  - `hub.yaml`：`timing.auto_archive_days`（E6）；
  - `cron.yaml`：定时任务持久化与热加载（E7）。
- **设计文档同步**：若任一工作项在落地时与 [`ARCHITECTURE.md`](../ARCHITECTURE.md) 产生实现出入，须在当次增量中同步更新 `ARCHITECTURE.md` §14 偏差表，严禁删减或放松架构与里程碑守卫测试。

---

## 5. 执行与验收纪律

1. **逐项交付**：严格按 **E1 → E2 → E3 → E4 → E5 → E6 → E7 → E8 → E9** 顺序增量实施，每项保持小步、可测试、可独立回滚。
2. **双端门禁**：每完成一项必须运行并确认全绿：
   ```bash
   npm run typecheck && npm test
   cd clients/gui && flutter analyze && flutter test
   ```
3. **提交前人工确认**：未经用户明确确认，不执行 `git commit`、`git push` 或破坏性操作；如在实施中触发 [`docs/AGENT_WORKFLOW.md`](AGENT_WORKFLOW.md#postmortems) 条件，及时补写 Postmortem 并更新 Standing rules。

# 主会话收口与摘要通知（Main Session Inbox & Entry Cards）PRD

> 状态：**Phase 1 & Phase 2 已实现**（2026-12-07 整理，源自多 Plan 并发真实使用场景）
> 相关：[`../ARCHITECTURE.md`](../ARCHITECTURE.md) §1 设计原则、[`PLAN_MODE_PRD.md`](PLAN_MODE_PRD.md)、[`RIGHT_DOCK_PRD.md`](RIGHT_DOCK_PRD.md)、[`GUI.md`](GUI.md)

## 1. 问题定义

**真实场景**（2026-12-07 实证）：同时创建并执行两个计划 `@plan:tracking-issues-7196666923` 与 `@plan:result-status-t6730c1aa`。执行过程中，两个计划下的多个步骤并发推进，角色不断往主会话（`main`）直接输出长篇回复与 Review 结论——上一条回复还没看完，另一个任务的回复就顶了进来，注意力被彻底撕裂。

这不是 UI 排版小毛病，而是**四个叠加的结构性问题**：

1. **主会话混入了三种冲突的数据流**：
   - **指挥流（Command）**：用户给 Router 下指令、审批 Plan、确认控制面 Proposal；
   - **收件箱流（Inbox / Attention）**：真正需要人类决策或验收的关键节点（`waiting` / `blocked` / `failed` / Plan `pending_acceptance`）；
   - **执行过程日志（Execution Firehose）**：Plan A Step 1 完成、Step 1 Review 通过、Plan B Step 2 完成……
2. **角色旁路直写 `main` + Router `relay` 空转的双轨错配**（核心根因）：
   - `src/hub/roles.ts`（`report`、`review verdict`、`handback`、`sessionEnded` 等）无条件调用 `appendConversation` 且不设置 `to`（默认落入 `main`），把角色完整 `deliverable`/`summary` 原文直接灌进主会话——既不区分是否属于 Plan 中间步骤，也绕过了 `tell === 'needed'`；
   - 与此同时，`roles.ts` 又调用 `speak()` 触发 `MainSession.relay`（唤醒 Router LLM 汇总整理），而 `src/hub/effects.ts` 的 `runOutbox` 里 `if (!hasRole && ...)` 又把带角色的 Ticket 经 Router `deliver()` 整理出的摘要从 `conversation` 中丢弃了。结果是：**既浪费了 Router token，又把最吵的原始长文直灌给了用户**。
3. **Router 短期上下文被中间日志洗掉**：
   - `src/hub/session/engine.ts` 的 `buildRecentConversation` 拉取最近 20 条 `main` 对话作为路由上下文。两个 Plan 并发时，几十条步骤汇报迅速淹没用户的真实对话历史，降低 Router 后续路由准确度。
4. **GUI 后台到达自动抢焦点**：
   - `ChatScrollCoordinator` 在用户靠近底部（`<= 48px`）时，任何后台新消息都会触发 `_scheduleScrollToBottom`，在用户阅读任务 A 时强行把视口拉到任务 B。

**本质结论**："一个统一总控入口"没有错，但把"所有后台并行任务的执行过程和长篇对话"直接打进同一个 `main` 聊天流，是个架构错误——它直接违背了 [`ARCHITECTURE.md`](../ARCHITECTURE.md) §1 的第一条铁律（"注意力是预算"）和第六条铁律（"角色不对人，出口只有一个"）。

## 2. 现状资产（已有地基，只需接对管道）

系统里其实已经建好了大部分隔离与卡片基础设施，只是没有连成闭环：

| 机制 | 现有位置 | 现状 |
| :--- | :--- | :--- |
| 会话作用域过滤 | `src/hub/clients/gui-source.ts`、`src/hub/clients/http.ts` | `conversation` 已支持 `to` 字段过滤（`main` vs 指定目标）；GUI 主会话查询固定传 `to: 'main'` |
| Ticket 独立对话 | `clients/gui/.../right_panel_task_detail.dart`、`workbench_composer.dart` | 右侧任务详情与工单视图发回复时**已传 `to: ticketId`**，且 `messages` API 读取每张 Ticket 独立的 `cli_message` / `inputs` / `activity` |
| Plan 独立视图与结项总结 | `src/hub/plans.ts`（`notePlanStatus` / `buildPlanCompletionSummary`）、`plan_detail_view.dart` | Plan 进入 `pending_acceptance` 时已自动生成完整 `completion_summary`，并已有独立详情页与进度条 |
| 入口卡片与 UI 跳转 | `conversation_bubble.dart`（`_InlinePlanCard`）、`src/hub/control/ui-actions.ts` | 已有内联 `planCard`（且在 `hydrateConversationRows` 中实时水合状态）与 `open_plan` / `open_ticket` 动作 |
| 总控中继端口 | `src/hub/engine/reports.ts`（`speak` / `runRelay`）、`src/hub/session/tools.ts` | Router 已有 `relay` → `deliver(reportId, text)` 摘要投递机制，只是被 `roles.ts` 旁路 + `effects.ts` 的 `!hasRole` 短路了 |

## 3. 核心设计原则（收口为入口卡片 + 总控摘要通知）

把主会话的定位从「全员混聊大群」重新收敛为 **「总控台 + 摘要收件箱（Command & Notification Hub）」**：

1. **所有异步任务在 `main` 收口为「入口卡片 + 摘要通知」**：
   - 无论是多步骤 Plan 还是独立异步 Ticket，**绝不把冗长的执行对话和长文直接拍进 `main`**；
   - `main` 只呈现紧凑的**入口卡片**（实时状态、进度、1~3 行核心摘要、关键链接、直达按钮与快捷操作），让用户一眼扫清全局；
   - 想看完整正文、排查细节或做多轮追问时，点入口卡片进入该 Plan 或 Ticket 的独立上下文，零串台。
2. **执行过程留在各自作用域**：
   - 完整角色汇报、Review 往返、子任务追问全部归属到 `plan:<planId>` 或 `<ticketId>` 作用域，一条数据不丢，但不污染 `main`，也不污染 Router 的近期对话窗口。
3. **静默推进，只在「需要人」或「到达里程碑」时出声**：
   - Plan 的正常中间步骤完成与 Review 通过**彻底静音**，仅静默刷新入口卡片与顶部活跃计划条的进度（如 `2/5 → 3/5`）；
   - 仅当出现 **Plan 里程碑（待审批 / 全部完成待验收）** 或 **任一步骤需要人介入（`waiting` / `blocked` / `failed` / `needsDecision` / Review 耗尽）** 时，由总控往 `main` 发一条紧凑摘要通知。

## 4. 方案设计

### 4.1 统一 `conversation.to` 作用域规范

复用现有 `conversation` 表与 `conversationToFilter(to)`，零新表、零破坏性迁移，明确三类 `to` 作用域：

| `to` 值 | 归属含义 | 写入内容 | 消费界面 |
| :--- | :--- | :--- | :--- |
| `'main'`（及历史 `NULL`） | 总控台 & 摘要收件箱 | 用户在主会话发的指令、Router 同步直答/控制面 Proposal、**任务/计划入口卡片与总控摘要通知** | 主会话（`RouterConversationView`） |
| `'plan:<planId>'` | 单个 Plan 专属频道 | 该 Plan 下所有执行步骤的完整角色汇报、Review 结论、Plan 内追问与回复 | `PlanDetailPane`「动态/对话」视图 |
| `'<ticketId>'` | 单个独立 Ticket 频道 | 该 Ticket 的完整角色汇报、交接说明、用户在右侧面板/工单页发起的追问 | `RightPanelTaskDetail` / `TicketConversationView` |

### 4.2 统一分流矩阵（消除特殊情况）

| 场景 / 事件 | 写入独立作用域 | 是否写入 `main` | `main` 呈现形态 | 是否唤醒 Router `relay` |
| :--- | :--- | :--- | :--- | :--- |
| Router 同步直答 / 控制面操作 / 澄清提问 | 无 | 是 | 正常 Router 气泡（不变） | 否 |
| `/plan` 起草完成（`pending_review`） | `plan:<planId>` | 是 | `planCard` 入口卡片（待审批 + 方案简述 + 批准按钮） | 否（已有卡片） |
| Plan 执行中步骤 `ready`（无 `needsPerson`） | `plan:<planId>`（+ `cli_message`） | **否（静音）** | 不发新消息；已有 `planCard` & Composer Strip 实时刷新 `completed/total` | **否（省 token & 防污染）** |
| Plan 步骤 Review `approve` | `plan:<planId>`（+ `cli_message`） | **否（静音）** | 不发新消息 | **否** |
| Plan 步骤异常（`waiting`/`blocked`/`failed`/`needsDecision`/Review 耗尽） | `plan:<planId>`（+ `cli_message`） | **是** | 紧凑异常通知卡片（`@plan:<slug>` + 步骤名 + 1~2 行阻塞原因 + 「去处理」） | 可选（Phase 2 摘要润色） |
| Plan 全部完成（`pending_acceptance`） | `plan:<planId>` | **是** | 紧凑结项通知卡片（`planCard` + 2~3 行核心成果摘要 + 「验收通过」/「查看总结」） | 可选（Phase 2） |
| 独立 Ticket（非 Plan）派发创建 | `<ticketId>` | 是（随指令确认） | 紧凑「任务入口卡片（`taskCard`）」：标题、角色、项目、实时状态徽章、一键打开详情 | 否 |
| 独立 Ticket 完成/阻塞/失败汇报 | `<ticketId>`（完整原文） | **是** | **总控摘要入口卡片（`taskCard`）**：1~3 行摘要 + 关键产出链接 + 状态徽章 + 「查看完整结果」；若原文 ≤ 200 字且单段，卡片内直接完整可读 | Phase 1 确定性裁剪；Phase 2 Router 精炼 |
| 用户在 Plan / Ticket 详情内发出的追问与角色回复 | `plan:<planId>` / `<ticketId>` | **否** | 仅在当前上下文闭环，不打断 `main`（若离开后阻塞，侧栏红点提示） | 否 |

> **关键不变量**：
> - `src/hub/roles.ts` 中任何写入 `conversation` 的路径都必须经由统一的路由辅助函数 `resolveConversationTarget(c, ticketId)` 决定归属作用域，禁止再裸写无 `to` 的全局长文。
> - `src/hub/effects.ts` 的 `runOutbox` 清理 `!hasRole` 的历史短路补丁，统一由总控通知路径负责 `main` 的摘要卡片写入，避免双轨重复或静音丢失。

### 4.3 入口卡片数据契约（`taskCard` 与 `planCard` 同构）

在 `ConversationEntry`（`src/hub/clients/gui-source.ts`）中新增与 `planCard` 同构的可选 `taskCard?: TaskCardPayload`：

```ts
export interface TaskCardPayload {
  ticketId: string
  title: string
  role?: string
  phase: string
  /** 触发该卡片时的语义事件：派发 / 完成 / 待补充 / 受阻 / 失败 / 移交 */
  event: 'dispatched' | 'ready' | 'waiting' | 'blocked' | 'failed' | 'handback'
  /** 若该 Ticket 属于某个 Plan（如异常步骤通知），附带归属 Plan 信息 */
  planId?: number
  planSlug?: string
  stepKey?: string
  project?: string
  /** 总控输出的紧凑摘要（<= 300 字符，纯结论要点，不灌长文） */
  summary: string
  /** 关键产物链接（PR URL / Deliverable links，最多展示 3 条） */
  links?: string[]
  /** 当前是否需要人工介入 */
  needsPerson?: boolean
  /** 完整原文是否超过摘要长度（true 时显示「查看完整结果」按钮） */
  hasFullReport?: boolean
}
```

**实时水合（Live Hydration）**：
- 在 `hydrateConversationRows` 中（与 `planCard` 同理），按 `ticketId` 实时查询最新 `ticket` 标题、`phase`、`role`、`needsPerson` 与归档状态，避免用户在主会话里看到过期的「进行中」卡片。
- 对 Plan 级通知（`pending_acceptance` / `needs_attention`），复用并扩展 `PlanCardPayload` 增加可选 `noticeKind`（`draft_ready` / `needs_attention` / `pending_acceptance`）与 `noticeSummary`（2~3 行紧凑摘要），避免为 Plan 造两套卡片类型。

### 4.4 总控通知与摘要生成策略

分两阶段演进，保证 Phase 1 零延迟、确定性可靠，Phase 2 具备真正的多任务智能汇总能力：

- **Phase 1（确定性摘要提取，零额外延迟与成本）**：
  - 优先取 `deliverable.title` + 首段有效要点 / `report.summary` 的前 2~3 行（上限 280~300 字符），清洗代码块噪音与多余空行，提取 `pr` 与 `deliverable.links`；
  - 若原始文本本身很短（如 ≤ 200 字且不超过 4 行），`summary` 直接等于原文且 `hasFullReport = false`——**简单任务不用多点一次，直接在主会话读完**；
  - 若原始文本较长，`hasFullReport = true`，卡片底部提供「查看完整结果」一键打开右侧任务详情（`open_ticket`）或 Plan 详情（`open_plan`）。
  - 去重守卫：按 `reportId`（Ticket）与 `(planId, statusTransitionId)`（Plan 结项）做幂等保护，确保同一事件最多往 `main` 发一条通知卡片。
- **Phase 2（总控 Router 摘要润色 + 短窗聚合）**：
  - 真正打通 `MainSession.relay` → `deliver(reportId, summaryText)` 到 `main` 的 `taskCard.summary`；
  - 支持短时间窗口内（如 5~10 秒）多个独立任务连续完成时，由总控输出一条聚合播报（内嵌多张紧凑 `taskCard` 列表），彻底消除连续弹窗式干扰。

### 4.5 GUI 交互与防打断设计

1. **主会话入口卡片组件（`_InlineTaskCard` + 增强 `_InlinePlanCard`）**：
   - 与现有 `_InlinePlanCard` 视觉语言一致，控制单卡最大高度紧凑（标题 + 角色头像 + 实时状态徽章 + 2~3 行摘要 + 快捷操作栏）；
   - 点击卡片主体或「查看完整结果」→ 直接在右侧 Dock 打开 `RightPanelTaskDetail`（或在 `Plan` 卡片上跳入 `PlanDetailPane`），主会话位置不动；
   - 异常卡片（`needsPerson: true`）带醒目边框与「去处理」按钮，处理完或关闭后状态徽章自动实时回落。
2. **主会话防抢焦点（`ChatScrollCoordinator` 修复）**：
   - **明确区分「用户主动发送」与「后台异步到达」**：
     - 仅在首次加载完成、切换会话、或用户刚点击发送（`_pendingScrollToBottom == true`）时自动滚底；
     - 后台异步新通知到达时，**即使当前位于底部附近，若用户正在停留阅读或刚滚动过，也不强行把视口拽走**；统一在输入框上方弹出轻量的 `"有 N 条新通知 ↓"` 悬浮胶囊，点击后再平滑滚底并清空计数。
3. **主会话视图筛选**：
   - 主会话顶栏（`CenterStageHeader`）增加轻量筛选切换：`全部` / `待我处理`（仅显示当前 `needsPerson` 或 `pending_review` / `pending_acceptance` 的未结卡片），多任务并发时一键聚焦。
4. **Plan 独立频道视图（Phase 2）**：
   - `PlanDetailPane` 新增「动态 / 对话」Tab，拉取 `GET /api/v1/conversation?to=plan:<planId>`，完整呈现该 Plan 下各步骤角色的长篇输出、Review 意见与讨论，底部提供绑定该 Plan 的输入框（发送时自动带 `to: 'plan:<planId>'` 与 `@plan:<slug>`）；
   - 左侧边栏在「计划」入口下方支持展开当前活跃的 Plan 快捷项（显示实时进度 `3/5` 与待处理红点），点击即进入该计划的独立专注空间。

## 5. 分阶段实施路线

### Phase 1：止血与收口（优先落地，解决 80% 痛点）
1. **后端路由分流**：
   - `src/hub/roles.ts`：Plan 执行步骤的 `report`/`review`/`handback` 改写 `to: 'plan:<planId>'`，中间正常步骤不写 `main` 且不触发 `speak()`/`relay`；
   - `src/hub/plans.ts`：`notePlanStatus` 进入 `pending_acceptance` 时向 `main` 写入一条带结项摘要的 `planCard` 通知（带去重）；
   - 独立异步 Ticket 汇报：完整正文写入 `to: '<ticketId>'`（及原有 `cli_message`），`main` 改为写入紧凑 `taskCard` 摘要入口卡片；
   - `src/hub/clients/gui-source.ts`：`ConversationEntry` 支持 `taskCard`，`hydrateConversationRows` 实时水合 `taskCard` 最新状态；
   - `src/hub/effects.ts`：清理 `!hasRole` 旁路冲突，确保 `main` 通知唯一出口；
   - `src/hub/session/engine.ts`：`buildRecentConversation` 同步识别 `taskCard`/`planCard` 摘要，保证 Router 短期上下文简洁干净。
2. **前端入口卡片与防打断**：
   - `clients/gui` DTO（`conversation_models.dart`）同步 `TaskCardMeta`；
   - `conversation_bubble.dart` 新增 `_InlineTaskCard`，支持一键打开右侧任务详情与快捷关闭/归档；
   - `chat_scroll_coordinator.dart` 修复后台消息抢滚动条，增加 `"有 N 条新通知 ↓"` 胶囊；
   - `center_stage_header.dart` + `router_conversation_view.dart` 增加「全部 / 待我处理」过滤。

### Phase 2：Plan 独立频道与总控智能聚合
1. `PlanDetailPane` 接入 `conversation?to=plan:<planId>` 独立对话流与底部追问框；
2. 左侧边栏活跃 Plan 快捷入口与未读/待办角标；
3. 打通 Router `relay` 生成高质量通知摘要，支持短窗内多任务完成通知聚合播报。

## 6. 明确不做的（边界）

- **不砍掉主会话退化成纯多窗口聊天工具**：保留唯一总控 Router、跨项目调度与统一收件箱心智；
- **不新建对话表或做破坏性 Schema 迁移**：完全复用 `conversation` 的 `to` 字段与现有 `ticket` / `plan` / `cli_message` 表；
- **不丢弃任何完整执行输出**：所有角色的长篇正文与 Review 意见完整保留在 `plan:<planId>`、`<ticketId>` 与 `report` 留档中，只是不再污染 `main`；
- **不改变既有外部源与执行权边界**：GitHub / CLI Source 的投递语义、`executePlan` 门槛与 Read-Only 守卫保持不变。

## 7. 风险点与缓解

| 风险 | 评估 | 缓解 |
| :--- | :--- | :--- |
| 简单小任务每次都要点卡片才能看答案，变啰嗦 | 中：如果 1 句话回复也强行折叠，体验倒退 | 原文 ≤ 200 字且单段时直接在 `taskCard.summary` 完整显示（`hasFullReport: false`），零额外点击 |
| 历史 `conversation` 记录无 `taskCard` / `to` | 低：老用户升级后打开主会话 | `conversationToFilter('main')` 保持兼容 `to IS NULL`，无 `taskCard` 的历史气泡原样渲染 |
| Plan 静默执行时用户担心"卡住了没动静" | 中：主会话变安静后需要可见的进度锚点 | 已有 `ActivePlansComposerStrip`（输入框上方常驻）+ `_InlinePlanCard` 实时水合 `completed/total` + 异常立即冒泡 |
| 同一 Ticket 在 `RightPanelTaskDetail` 重复显示 `cli_message` 与 `conversation` | 中：需要明确单一读取源 | Ticket 详情继续以 `messages`（`cli_message` + `inputs` + `activity`）为准，或由 `conversation?to=<ticketId>` 承载结构化角色气泡，落地时统一数据源避免双显 |
| Plan 异常步骤与 Plan `needs_attention` 状态转换同时发两条 `main` 通知 | 中：重复通知依然烦人 | 异常通知归口到步骤级 `taskCard`（携带 `planId`/`planSlug`/`stepKey`），`notePlanStatus` 切到 `needs_attention` 时不再重复发第二条 |

## 8. 验证计划

### 后端（`npm run typecheck && npm test`）
1. `test/hub/plans.test.ts` & `test/hub/roles.test.ts`：
   - 并发执行两个 Plan，验证中间步骤 `ready` 与 `review approve` 写入 `to: 'plan:<planId>'`，`readConversationPage(db, { to: 'main' })` 不新增任何中间步骤气泡，且不入队 `relay` effect；
   - 验证 Plan 步骤发生 `waiting` / `blocked` / `failed` 时，向 `main` 投递 1 条带 `planSlug` / `stepKey` 的 `taskCard` 异常通知（且不与 `needs_attention` 重复）；
   - 验证 Plan 全部步骤完成进入 `pending_acceptance` 时，向 `main` 投递 1 条结项 `planCard` 摘要通知（幂等不重复）。
2. `test/hub/client-api.test.ts`：
   - 独立 Ticket 完成长篇报告时，`to: '<ticketId>'` 保存全文，`to: 'main'` 返回紧凑 `taskCard`（`hasFullReport: true`，摘要长度受控）；短回复（≤ 200 字）`hasFullReport: false` 且全文可读；
   - 校验 `hydrateConversationRows` 能实时反映 Ticket 最新 `phase` 与 `title`；
   - 验证 `buildRecentConversation` 不再混入 `plan:<planId>` 中间日志。

### 前端（`cd clients/gui && flutter analyze && flutter test`）
1. `test/widget_test.dart`：
   - 渲染 `_InlineTaskCard`，验证摘要展示、实时状态徽章、点击「查看完整结果」打开右侧任务详情、`hasFullReport == false` 时不显示多余展开按钮；
   - 验证主会话「待我处理」过滤切换正确筛选卡片；
   - 验证历史无 `taskCard` 气泡渲染无回归。
2. `test/shell_helpers_test.dart` / `test/blocs_test.dart`：
   - 模拟后台推送到达时 `ChatScrollCoordinator` 不强行抢滚动条，正确更新未读计数并在点击胶囊后滚底。

## 9. 待决策的开放问题

1. **派发占位卡片 vs 完成通知卡片**：独立 Ticket 派发时是否要在 `main` 立刻生成一张 `event: 'dispatched'` 卡片（并在完成时再在底部发一条 `event: 'ready'` 摘要通知），还是只保留「派发时的原位实时更新卡片 + 仅长耗时/需要人时底部补通知」？（倾向：Plan 走"原位进度更新 + 仅结项/异常底部通知"；独立 Ticket 走"派发原位态 + 完成时底部紧凑摘要卡片"，配合防抢滚，时间线最清晰）
2. **短回复直出阈值**：`≤ 200` 字符（且 ≤ 4 行、无代码块）是否在卡片内直接完整呈现？（倾向：是，兼顾极简问答零点击和长文不刷屏）
3. **Phase 2 总控摘要润色开关**：Router `relay` 润色摘要会增加 1~3 秒延迟和一次小模型调用，是否默认开启还是做成可配置（默认使用确定性摘要，配置开启 LLM 聚合润色）？（倾向：Phase 1 确定性零延迟上线，Phase 2 实测体感后再决定是否默认开 LLM 润色）

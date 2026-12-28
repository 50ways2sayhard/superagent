# Plan Orchestrator（`PlanSession`）架构设计

> 状态：**Phase 1 & Phase 2 已实现**（基于 2026-12-08 `/grill-me` 达成的 D1–D8 共识）
> 相关文档：[`../ARCHITECTURE.md`](../ARCHITECTURE.md)、[`MAIN_SESSION_INBOX_PRD.md`](MAIN_SESSION_INBOX_PRD.md)、[`PLAN_MODE_PRD.md`](PLAN_MODE_PRD.md)、[`postmortems/README.md`](postmortems/README.md)

---

## 1. 背景与痛点

在多步骤复杂任务与长期编排场景中（例如自定义编排角色 `PlanOrchestrator` 持续维护多仓槽位、账本表与分步验证），当前的 **「全局单 Router + 无状态 Plan + 孤立短命 Ticket」** 模型暴露出四个结构性问题：

1. **计划内短回复导致 Ticket 爆炸**：
   - 现有 `PlanConversationTab` 提交消息时自动拼接 `@plan:<slug>` 并调用 `POST /api/v1/instruct`（`to: 'plan:<id>'`）交给全局 Router；
   - `PROMPT_PLATFORM` 处理 `mentionedPlans` 时只有 `execute_plan`、`route(accept, planId)`（新建 ad-hoc Ticket）、`revise_plan` 与 `sa_plans`，没有计划作用域内的会话续接能力；
   - 结果用户在计划里回复「合并吧」「好，继续验证吧」「好，跑完吧」「派吧」「后续交给父单处理」，每一句都被全局 Router 派成一个独立的新 Ticket，上下文被硬切碎，看板被大量一次性短单污染。
2. **Plan 本身缺少长驻大脑**：
   - Plan 只是数据库里的静态 Markdown 与 `plan_step` 表，没有自己的长驻会话；每次新 Ticket 只能靠拼装 `planContext` 摘要临时补记忆，既耗 token 又丢细粒度决策脉络。
3. **全局 Router 职责过载**：
   - 全局 Router 同时承担跨项目 Inbox 分流、全局 `sa_*` 控制面维护、以及读每个 Plan 细粒度状态去猜用户短回复意图，上下文窗口与路由准确率互相挤压。
4. **编排型 Role 被迫手工套壳**：
   - 编排型 Role（如 `PlanOrchestrator`）只能在单张短命 Ticket 内手工维护 `tickets.yaml` / `events.jsonl` 来模拟计划编排器，无法直接使用平台一等公民的派单、续单与步骤管理原语。

**核心解药**：将全局 Router 的工单编排能力抽象为可复用的作用域编排引擎（`orchestration`），为每个 Plan 配备一个按需唤醒、持久化的 **`PlanSession`（Plan Orchestrator）**，形成清晰的 **三层架构：`Global Router → PlanSession → Ticket/Role → Worker`**。

---

## 2. 已对齐的核心设计决策（D1–D8）

| 编号 | 决策点 | 最终共识 |
| :--- | :--- | :--- |
| **D1** | **身份与 Role 关系（按 ID 引用）** | 为 `RoleConfig` 引入稳定 `id?: string`（对齐 `ProjectConfig.id`）。Plan 存储 `orchestrator_role_id`（权威引用）+ `orchestrator_role`（展示快照，角色改名自动同步、删除保留快照）；解析回退链：`findRoleByRef(orchestrator_role_id, orchestrator_role)` → `plan.author_role` → `project.ownerRole` → Hub `mainSessionModel`。直接复用该 Role 的 prompt、模型与 bound skills，并注入 Plan 作用域编排工具包，避免两层经理套娃。 |
| **D2** | **生命周期与预分配 Session** | **创建即预分配 1:1 专属 Session**：每张 Plan 在创建事务内即原子分配并持久化唯一非空的 `plan.session_id`（存量老 Plan 在启动迁移时补齐），从数据结构层杜绝「找不到会话而意外退回建新 Ticket」。`/plan` 起草、修订、审批、派单执行、过程追问到验收全程共享同一个 `session_id`（不再另建一次性 `planningTicketId`）；底层 `session.sqlite` 仍按需打开，空闲零内存/零 token 开销。 |
| **D3** | **工作区权限（分阶段）** | `drafting` / `pending_review` 阶段保持**严格只读**（`read` + 只读 `bash`，复用 `read-only-mode.ts` 守卫，防止批准前改动文件）；进入 `executing` / `pending_acceptance` 后对 `PlanSession` 开放**完整工作区读写权限**（`read` / `write` / `edit` / `bash`），便于直接维护编排脚本、账本表与临时文件；具体哪些目录可写、生产代码仓改动须派子 Ticket 由 Role prompt 规则约束。 |
| **D4** | **子单回报与推进机制** | **Plan 级 Lead-First 主动统筹**：子 Ticket 的终态回报（`ready` / `waiting` / `failed` / `blocked`）统一唤醒 `PlanSession` 审阅，由它自主决定续接原单（`continue_task`）、修正步骤并派发下一步（`execute_steps` / `dispatch_task`）、直接答复子单疑问，或仅在需要人工拍板/验收/无法自愈时通知主会话；同时保留结构化 `plan_step` + DAG 供 UI 视图展示与批量展开。 |
| **D5** | **审批闸门与分级知会** | **三类人工审批闸门**：1) 启动执行（`pending_review → executing`）；2) 最终验收（`pending_acceptance → completed`）；3) **执行期重大变化**（推翻先前结论/大改范围）调用 `request_plan_reapproval` 重新进入 `pending_review`，暂停派发新步骤（默认不强杀已在跑的子单），并向主会话 Inbox 推送带 `needsPerson: true` 的审批卡进入「待我处理」。<br>**常规更新分级知会**：执行期 `update_plan` / `patch_plan_step` / 追加未展开步骤无需打回 `drafting`，但**必填 `changeSummary`** 并递增 `version`，自动记入 `plan_timeline` 并在 `plan:<id>` 频道插入紧凑的「计划变更回执」卡片（侧边栏计划未读角标 +1，不打扰主会话）。 |
| **D6** | **三层路由与通用 `notify` 沟通出口** | 1) 计划频道（`plan:<id>`）消息**直达 `PlanSession`**，不再经过全局 Router；2) 主会话中 `@plan:<slug>`、回复 `PlanCard`/`PlanNotice` 或明确的活跃计划自然语言指令，由全局 Router 通过 `forward_to_plan` 转发给对应 `PlanSession`（全局 Router 仅保留跨计划查询/归档/删除等全局控制）；3) 子工单不直接向主会话冒泡，统一先报给 `PlanSession`，由 `PlanSession` 通过带显式结构化目标的通用 **`notify(target, ...)`** 工具（无隐式默认目标，受 `allowedNotifyTargets` 校验）决定发往本计划频道 `{ kind: 'plan', planId }` 或升级至主会话 `{ kind: 'main' }`；4) 用户手动点进具体子 Ticket 详情页直接回复时仍直达该子 Ticket 会话，完成后其新回报同步唤醒 `PlanSession`。 |
| **D7** | **严格三层分层** | `Global Router → PlanSession → Ticket/Role → Worker`。抽离共享的 `orchestration` 底层引擎供全局 Router 与 `PlanSession` 按作用域复用；`PlanSession` 只编排子 Ticket，**不直接 `spawn` 裸 Worker**，确保所有执行任务均有 Ticket 载体、看板状态、Run Archive 与 Review 闭环。 |
| **D8** | **交付节奏与兼容** | 先落盘本设计文档评审，再分两期交付：<br>• **Phase 1（后端核心）**：共享编排引擎 + `PlanSession` 持久运行时 + 计划频道直连 / 主会话转发 + 子单回报闭环 + 存量 Plan 懒初始化兼容 + 回归与 E2E 测试；<br>• **Phase 2（GUI 与体验收口）**：Plan 对话 tab 展示 `PlanSession` 过程步骤、`planChangeReceipt` 回执卡与重大变更重审横幅、支持指定/切换 `orchestratorRole`，并同步收紧主会话非计划短回复的续接判断。 |

---

## 3. 目标架构与模块划分

### 3.1 三层协作拓扑

```mermaid
flowchart TD
    UserMain["用户 · 主会话 (main)"]
    UserPlan["用户 · 计划对话 (plan:id)"]
    UserTicket["用户 · 子工单详情 (ticketId)"]

    Router["Global Router (PiMainSession)\n跨项目分流 · 全局 sa_* · 跨计划汇总"]
    Orch["Shared Orchestration Engine\nsrc/hub/orchestration.ts\n(scope: global | plan:id)"]
    PlanSess["PlanSession (PiPlanSessions)\n每 Plan 1 个长驻 durable session\norchestratorRole + 分阶段工作区权限"]
    RoleSess["Role Session (PiRoleSessions)\n每 Ticket 1 个独立会话"]
    Worker["Local Runner + Coding Workers\n(Claude Code / Codex / pi)"]

    UserMain --> Router
    Router -->|"forward_to_plan / create_plan_session"| PlanSess
    Router -->|"非 Plan 独立工单"| Orch
    UserPlan -->|"直连 (绕过 Router)"| PlanSess
    PlanSess -->|"notify(main) (审批/阻塞/验收)"| UserMain
    PlanSess -->|"notify(plan:id) / planChangeReceipt"| UserPlan
    PlanSess -->|"dispatch_task / continue_task / execute_steps"| Orch
    Orch --> RoleSess
    UserTicket -->|"直连 reply / reopen"| RoleSess
    RoleSess -->|"spawn / steer"| Worker
    Worker -->|"worker_report"| RoleSess
    RoleSess -->|"子工单终态回报 (plan_id 非空)"| PlanSess
    RoleSess -->|"独立工单回报 (plan_id 为空)"| Router
```

### 3.2 模块边界划分（符合 `test/architecture.test.ts`）

所有新增模块均位于 `src/hub/` 下，仅依赖 `src/domain/` 与 `src/protocol/`，不破坏现有单向依赖守卫：

| 模块路径 | 职责与核心抽象 |
| :--- | :--- |
| `src/hub/orchestration.ts` *(新增)* | **共享作用域编排与沟通引擎**。抽取原散落在 `src/hub/engine/eval.ts`、`src/hub/plans.ts`、`src/hub/session/engine.ts` 的工单派发、续接（`reply`/`reopen`）、停止、步骤展开、状态查询以及通用 `notify(target, ...)` 沟通原语；统一按 `OrchestrationScope` 与 `allowedNotifyTargets` 在代码层强制校验作用域边界。 |
| `src/hub/plan-sessions.ts` *(新增)* | **PlanSession 领域协调层**。定义 `PlanSessions` 接口、`PlanEngine` 引擎门面、`PlanCardEvent` 联合类型、测试替身 `ScriptedPlanSessions`，以及核心调度逻辑：按 `plan.session_id` 路由卡片入队（`enqueuePlanCard`）、首次唤醒上下文引导、Plan 级 Lead-First 防循环计数、以及 `PlanSession` 失败/无动作时的兜底通知。 |
| `src/hub/session/plan-pi.ts` *(新增)* | **`PiPlanSessions` 持久运行时**（对齐 `role-pi.ts`）。每个 Plan 独占一个按 `plan.session_id` 命名的 `pi-durable` SQLite 存储 `<sessionDir>/plans/<sessionId>/session.sqlite`，实现幂等 `requestId` 投递、`Submission.wait()` 监控、`updateRoles` 热重载配置、Hub 重启恢复与 `plan_activity` 流式落库。 |
| `src/hub/session/plan-tools.ts` *(新增)* | **`PlanSession` 系统提示词与工具契约**。实现 `planPromptSections` 与 `planExtension`，注册 Plan 作用域编排工具、通用 `notify` 工具（含显式 `allowedNotifyTargets` 校验）、计划维护工具、受控读工具及受阶段守卫的工作区工具（`drafting`/`pending_review` 拦截写操作，`executing`/`pending_acceptance` 放行读写）。 |
| `src/hub/plans.ts` *(演进)* | 创建 Plan 时原子预分配 `session_id`；扩展 `orchestratorRoleId` / `orchestratorRole` 与 `pendingReapprovalReason` CRUD；放开 `executing` / `pending_acceptance` 状态的增量修订（必填 `changeSummary` + `version++` + `planChangeReceipt`）；新增 `requestPlanReapproval` 与 `grantPlanApproval` 状态流转原语；子工单终态时统一经 `enqueuePlanCard` 唤醒 `PlanSession`。 |
| `src/hub/roles.ts` & `src/hub/engine/reports.ts` *(演进)* | 当 `ticket.plan_id` 非空时，Role 终态 `report`（`ready` / `waiting` / `blocked` / `failed`）落盘 `report` 表并写入 `plan:<id>`（或工单自身记录）后，统一向 `PlanSession` 投递 `child_report` 卡片，不再直接往 `main` 发异常 `taskCard`（除非 `PlanSession` 不可用触发兜底）。 |
| `src/hub/session/engine.ts` & `src/hub/session/tools.ts` *(演进)* | Global Router 新增 `forward_to_plan` 与 `create_plan_session` 工具；移除 Router 自行 `accept(planId)` 建 ad-hoc Ticket 的路径；保留 `sa_plans` 用于跨计划查询、归档与删除。 |
| `src/hub/clients/http.ts` & `src/hub/hub.ts` *(演进)* | `POST /api/v1/instruct` 当 `to` 匹配 `^plan:(\d+)$` 时在 Hub 入口直连 `PlanSession`（跳过 Global Router）；新增 `POST /api/v1/plans/message` 与 `GET /api/v1/plans/activity`；在 `openHub` 中装配 `planSessions`。 |

---

## 4. 数据模型、持久化与存量兼容

### 4.1 `RoleConfig.id` 与 SQLite 增量迁移（`src/hub/store.ts`，零破坏性）

1. **`RoleConfig` 引入稳定 `id`**（对齐 `ProjectConfig.id`）：
   - `src/hub/settings.ts` 中 `RoleConfig` 增加 `id?: string`（格式 `role_<shortId>`）；
   - `src/server/config.ts` 新增 `loadRolesWithMeta`（加载 `roles.yaml` 时为缺失 `id` 的角色自动生成并回写持久化，与 `loadProjectsWithMeta` 同构）；
   - 新增 `findRoleByRef(roles, { id, name })` 统一解析角色引用，角色改名时同步刷新关联 `plan.orchestrator_role` 名称快照，角色删除后保留快照可读。

2. **`plan` 表新增 4 列**（`openStore` 内 `PRAGMA table_info(plan)` 幂等 `ALTER TABLE`）：
   ```sql
   ALTER TABLE plan ADD COLUMN session_id TEXT;
   ALTER TABLE plan ADD COLUMN orchestrator_role_id TEXT;
   ALTER TABLE plan ADD COLUMN orchestrator_role TEXT;
   ALTER TABLE plan ADD COLUMN pending_reapproval_reason TEXT;
   ```
   - `session_id`：**每张 Plan 创建事务内原子预分配的专属会话 ID**（如 `plan_sess_<planId>_<shortUuid>`）。启动迁移时为存量 `session_id IS NULL` 的历史 Plan 一次性回填并建唯一索引 `CREATE UNIQUE INDEX IF NOT EXISTS plan_session_id ON plan (session_id)`；新插入的 Plan 行均保证非空唯一，从数据结构层杜绝「无会话而回退新建 Ticket」。
   - `orchestrator_role_id` / `orchestrator_role`：权威角色 ID + 可读名称快照；均为空时按 `author_role → project.ownerRole → mainSessionModel` 回退。
   - `pending_reapproval_reason`：执行期重大变化触发重新送审时写入的理由摘要；人工重新批准后置 `NULL`。

3. **新增 `plan_activity` 表**（独立于 `activity` 表，避免污染按 `ticket_id` 查询的工单日志）：
   ```sql
   CREATE TABLE IF NOT EXISTS plan_activity (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     plan_id INTEGER NOT NULL REFERENCES plan(id) ON DELETE CASCADE,
     turn_id TEXT NOT NULL,
     kind TEXT NOT NULL,
     text TEXT NOT NULL,
     at INTEGER NOT NULL
   );
   CREATE INDEX IF NOT EXISTS plan_activity_plan ON plan_activity (plan_id, id);
   ```
   - 记录 `PlanSession` 每一轮的思考摘要、工具调用（如 `dispatch_task` / `continue_task` / `read_report` / `update_plan` / `notify`）与工作区检查步骤，供 GUI「对话」tab 渲染可折叠的「N 个过程步骤」。

4. **`conversation` 载荷扩展**（`src/hub/clients/gui-source.ts`，无表结构改动）：
   - `PlanSession` 的对外回复沿用 `to: 'plan:<planId>'`、`speaker: 'role'`、`role: <orchestratorRole>`、`planId: <planId>`（**不设 `ticketId`**），天然复用现有角色头像与气泡样式。
   - 新增可选 `planChangeReceipt` 字段，用于渲染执行期常规计划更新的紧凑知会卡：
     ```ts
     export interface PlanChangeReceiptPayload {
       planId: number
       slug: string
       version: number
       changeSummary: string
       updatedFields: string[]     // e.g. ['bodyMarkdown', 'steps']
       stepsChanged?: string[]     // e.g. ['+ s5: 补跑回归', '~ s3: 调整验收标准']
       reapprovalRequired?: boolean
     }
     ```
   - `PlanNoticePayload` / `PlanCardPayload` 补充可选 `reapprovalReason?: string`，使主会话「待我处理」卡片能清晰区分「首次待审批」与「执行期重大变更重审」。

### 4.2 `pi-durable` 会话存储与按需唤醒

- 存储路径直接绑定预分配的 `plan.session_id`：`<sessionDir>/plans/<sessionId>/session.sqlite`（与主会话 `<sessionDir>/session.sqlite`、角色会话 `<sessionDir>/roles/<role>-<ticketId>/session.sqlite` 同级隔离）。
- **预分配标识 vs 按需打开文件**：创建 Plan 时立刻写入 `plan.session_id`（零内存/零 token 成本）；底层 `session.sqlite` 与 `Harness` 在该 Plan 首次收到事件唤醒时才打开并驻留缓存，空闲 Plan 不占活跃连接或 LLM 配额。
- 隔离收益：每个 Plan 的对话历史、工作区观察与子单回报完全隔离在独立 SQLite 中，不会跨 Plan 泄露不可信文本，且支持 `pi-durable` 自带的 `compaction` 压缩、上下文指标查询与崩溃恢复。

### 4.3 存量 Plan 与 Adopt Plan 首次唤醒引导

- 存量老 Plan 在 `openStore` 启动迁移时自动补齐 `session_id`；work 模式 `create_plan` adopt 的 Plan 在创建事务内即预分配 `session_id`。
- 当任一 `session_id` 对应的 `session.sqlite` 尚未有历史轮次，首次收到 `human_message`、`approval_granted` 或 `child_report` 时：
  1. `PiPlanSessions.ensureSession(planId, sessionId)` 自动打开并初始化 `<sessionId>/session.sqlite`；
  2. 在首条卡片中附带 `bootstrap: true` 标记，提示 `PlanSession` 首轮先调用 `plan_context` 读取完整计划正文、现有步骤、已关联子 Ticket 状态及最近 `plan:<id>` 对话历史，平滑接管上下文；
  3. 原有 `planning_ticket_id` 列保留只读兼容（历史计划仍可在详情页展示「产出自工单 T-xxx」来源徽章），新创建的 `/plan` 不再生成独立草拟工单。

---

## 5. 状态机、审批闸门与权限矩阵

### 5.1 Plan 状态流转图

```mermaid
stateDiagram-v2
    [*] --> drafting: "/plan 或 create_plan"
    drafting --> pending_review: "submit_plan"
    pending_review --> executing: "人工批准 (按钮 / 自然语言)"
    pending_review --> drafting: "人工要求打回重写"
    executing --> pending_review: "request_plan_reapproval (重大变化重审)"
    executing --> needs_attention: "子单无法自愈 / 阻塞需人介入"
    needs_attention --> executing: "人工决策后继续"
    executing --> pending_acceptance: "全部步骤完成 / complete_plan_for_acceptance"
    pending_acceptance --> executing: "人工提出返工反馈"
    pending_acceptance --> completed: "人工验收通过 (按钮 / 自然语言)"
    drafting --> cancelled: "人工取消"
    pending_review --> cancelled: "人工取消"
    executing --> cancelled: "人工取消"
    needs_attention --> cancelled: "人工取消"
    pending_acceptance --> cancelled: "人工取消"
    completed --> archived: "归档"
    cancelled --> archived: "归档"
```

### 5.2 分阶段权限与闸门矩阵

| Plan 状态 | 工作区工具（D3） | 计划正文/步骤修改（D5） | 派发/续接子 Ticket | 关键人工闸门与知会行为 |
| :--- | :--- | :--- | :--- | :--- |
| `drafting` | **只读**（`read` + 只读 `bash`） | 允许自由 `update_plan` / `set_plan_steps` / `patch_plan_step` | **禁止**（草拟期不派写单） | 完成后调用 `submit_plan` 进入 `pending_review`，并在 `main` 发待审批 `PlanCard` |
| `pending_review` | **只读** | 若系人工在审批前提出修改意见，允许修订并保持 `pending_review`（写变更回执） | **禁止新派步骤**（若系执行期重审，已在跑子单默认不强杀） | **闸门 1 & 3**：必须由人工触发（按钮或自然语言确认）才可进入 `executing` |
| `executing` | **完整读写**（`read` / `write` / `edit` / `bash`） | 允许增量 `update_plan` / `patch_plan_step` / 追加未展开步骤（**必填 `changeSummary`**，不可删改已展开步骤的 `ticket_id`） | **允许**（`dispatch_task` / `continue_task` / `execute_steps` / `stop_task`） | 常规更新：`version++` + 写 `plan_timeline` + 在 `plan:<id>` 发紧凑 `planChangeReceipt`（侧边栏未读 +1，不扰 `main`）；重大推翻：调用 `request_plan_reapproval` 回 `pending_review` 并向 `main` 推 `needsPerson` 审批卡 |
| `needs_attention` | **完整读写** | 同 `executing` | 仅允许响应人工指示后恢复派发/续接 | 已通过 `notify({ target: { kind: 'main' }, kind: 'attention', needsPerson: true, ... })` 进入主会话「待我处理」 |
| `pending_acceptance` | **完整读写** | 禁用 `update_plan`（回复、文件清理等走 `notify` / `publish_artifact` / `save_memory`）；若需返工，可用 `patch_plan_step` 追加返工步骤并自动切回 `executing` | 若人工反馈需返工，追加步骤或派单/续单后自动回 `executing` | **闸门 2**：禁止 `PlanSession` 自行标记 `completed`，必须由人工确认验收 |
| `completed` / `cancelled` / `archived` | 只读（仅答疑） | 禁止修改 | 禁止派发 | 仅可回答历史查询或由全局 Router 归档/删除 |

### 5.3 重大变更重审 vs 规范更新 vs 过程动作的精确语义

- **常规规范/步骤更新**（严格区分 **Plan 规范** 与 **执行进度/过程动作**）：
  - **步骤修订**（细化未展开步骤描述、追加补测/返工步骤）：`PlanSession` 调用 `patch_plan_step` / `set_plan_steps` 并传入非空 `changeSummary`；`set_plan_steps` 在执行期独立写 `updatedFields: ['steps']` 回执（不借道 `update_plan`），`patch_plan_step` 在 `pending_acceptance` 追加步骤后立刻通过 `notePlanStatus` 切回 `executing`。
  - **规范修订**（仅当范围、技术方案、验收标准或前置事实自身改变时）：`PlanSession` 在 `executing` / `needs_attention` 调用 `update_plan`，**必须**同时传入结构化 `changeKind`（`scope_change` | `approach_change` | `acceptance_change` | `spec_correction`）与非空 `changeSummary`；引擎拒绝空变更及未声明 `replaceBody: true` 将已批准正文大幅缩水（< 50%，排除自动追加的 `## 决策记录` 段）为状态短笺。`pending_acceptance` 阶段禁用 `update_plan`。
  - **非规范过程动作**（子单完成、commit/push 哈希、删改无关临时文件、问答确认、日常回复）：严禁调用 `update_plan`，统一改用 `notify`、`publish_artifact` 或 `save_memory(scopeKind: "plan")`；
  - 每次合法修订由引擎原子完成：`version += 1` → 写 `plan_timeline` → 往 `conversation`（`to: 'plan:<id>'`）插入携带 `planChangeReceipt` 的紧凑系统回执 → 发射 `hub.changed({ kind: 'plan', planId })` 与 `hub.changed({ kind: 'conversation', planId, to: 'plan:<id>' })`；
  - **不往 `main` 发消息**，保持主会话安静，侧边栏对应 Plan 的未读角标自动 +1。
- **重大变化重审**（如执行中途发现原方案前提不成立、需推翻先前结论、大改模块范围或需要越界修改其他组代码仓）：
  - `PlanSession` 先更新计划正文/步骤说明新方案，然后调用 `request_plan_reapproval({ reason, changeSummary })`；
  - 引擎将 `plan.status` 置为 `pending_review`、写入 `pending_reapproval_reason = reason`、递增 `version`；
  - **已在运行中的子 Ticket 默认不强杀**（防止打断无关验证或丢失进行中现场；如需中止某子单，`PlanSession` 须显式调用 `stop_task`），但 `dispatch_task` / `execute_steps` 会被引擎拒绝直到重新获批；
  - 引擎同时在 `plan:<id>` 插入带 `reapprovalRequired: true` 的变更卡，并在 `main` 推送带 `needsPerson: true` 的 `PlanCard` / `PlanNotice`（进入「待我处理」筛选，支持点击「批准变更并继续」或直接回复「同意，按新方案继续」恢复 `executing`）。

---

## 6. 工具契约与路由重构

### 6.1 `PlanSession` 工具集（`src/hub/session/plan-tools.ts`）

| 类别 | 工具名 | 核心参数与行为 |
| :--- | :--- | :--- |
| **受控读（不可信文本隔离）** | `plan_context` | 读取本 Plan 快照，载荷顺序固定为 `trigger`（唤醒本轮的卡片；`human_message` 卡片附带该消息全文）→ `recentConversation`（最近 12 条、id 升序、每条正文截断 240 字符并带 `chars` / `truncated`）→ `childTickets` → 精简 `plan`（基本信息、`status` / `version`、Markdown 正文、全部 `plan_step` 与 DAG 依赖、子 Ticket 实时状态；不含 `artifacts` / `timeline` / `roleDetails`）→ `sessionId` / `orchestratorRole` / `allowedNotifyTargets` / `isReadOnly`。顺序与体积受工具输出上限约束，见 §7.2 第 6 条。 |
| | `read_report` | 参数：`{ reportId }`（校验该 report 所属 Ticket 的 `plan_id === currentPlanId`），读取子工单的完整 `deliverable` / `summary` / `pr` / `verdict`。 |
| | `inspect_task` | 参数：`{ ticketId }`（校验归属本 Plan），查看指定子 Ticket 的最近对话、阶段、活动日志与关联产物。 |
| **共享编排原语（绑定 `planId`）** | `execute_steps` | 参数：`{ stepKeys?, mode?: 'auto' \| 'backlog', roleOverrides? }`。展开未展开的计划步骤为子 Ticket；仅在 `executing` 状态下允许（或在收到显式人工批准事件时解锁）。 |
| | `dispatch_task` | 参数：`{ role, title, instructions, stepKey?, dependsOn? }`。在当前 Plan 下派发一个新子 Ticket（自动绑定 `planId` 与 `project`）；禁止把不可信人类原文直接粘贴进 `instructions`，而是写入结构化任务指令（完整背景由子工单通过 `context.json` 获取）。 |
| | `continue_task` | 参数：`{ ticketId, instructions, reopen?: boolean }`。**核心止血工具**：向本 Plan 下已有子 Ticket（`working` / `person/*` / `ended`）投递后续指令或答复其 `waiting` 提问，复用原 Role/Worker 会话而非新建 Ticket。 |
| | `start_backlog` | 参数：`{ ticketIds? }`。启动本 Plan 下处于 `backlog` 的子 Ticket。 |
| | `stop_task` | 参数：`{ ticketId, reason }`。中止本 Plan 下某个异常或不再需要的子 Ticket。 |
| **计划生命周期与活文档** | `update_plan` | 参数：`{ title?, slug?, summary?, bodyMarkdown?, changeKind?, changeSummary?, replaceBody? }`。仅用于修订 Plan 规范本身（禁止写进度日记、文件清理或问答同步）；`executing`/`needs_attention` 时必填 `changeKind`（`scope_change \| approach_change \| acceptance_change \| spec_correction`）与 `changeSummary`，并拒绝空变更或未传 `replaceBody` 的大幅缩水；`pending_acceptance` 禁用。 |
| | `set_plan_steps` | 参数：`{ steps, changeSummary? }`。草拟期可全量替换；执行期仅允许保留已展开步骤的映射并增改未展开步骤。 |
| | `patch_plan_step` | 参数：`{ stepKey, title?, description?, role?, dependsOn?, changeSummary }`。增量更新单个未展开步骤并触发 `planChangeReceipt`。 |
| | `submit_plan` | 参数：`{ summary? }`。草拟完成送审（`drafting → pending_review`），自动在 `main` 发待审批 `PlanCard`。 |
| | `request_plan_reapproval` | 参数：`{ reason, changeSummary }`。执行期重大变更送审（`executing → pending_review`），暂停派发新步骤并向 `main` 推 `needsPerson` 审批卡。 |
| | `complete_plan_for_acceptance` | 参数：`{ completionSummary }`。标记所有工作就绪进入 `pending_acceptance`，生成结项摘要并向 `main` 推验收通知卡。 |
| **通用沟通出口（显式目标）** | `notify` | 参数：`{ target: NotifyTarget, kind: 'reply' \| 'attention' \| 'milestone' \| 'info', text, needsPerson?, ticketId? }`。<br>其中 `target` 为**必填结构化目标**（**无隐式默认值、无 `'plan'` 别名隐藏逻辑**），受 `allowedNotifyTargets` 硬校验；发往 `{ kind: 'plan', planId }` 写入本计划频道（**0 新 Ticket**），发往 `{ kind: 'main' }` 写入主会话紧凑 `PlanNotice`。 |
| **分阶段工作区工具** | `read` / `write` / `edit` / `bash` | 在项目工作区目录执行；`drafting` / `pending_review` 下由 `checkReadOnlyToolCall` 强拦截所有 `write` / `edit` 与写型 `bash`；`executing` / `pending_acceptance` 下开放完整读写（同时继续沿用 `isWaitingCommand` 禁止 sleep/轮询）。 |

> **关键约束**：
> - `PlanSession` **不注册** `spawn` / `steer`（保持 D7 三层分层），也**不注册**全局 `sa_roles` / `sa_projects` / `sa_executors` / `sa_settings` / `sa_cron`（防止越权修改全局配置）。
> - **通用 `notify` 数据结构与 ACL 校验**（无隐藏别名逻辑）：
>   ```ts
>   export type NotifyTarget =
>     | { kind: 'main' }
>     | { kind: 'plan'; planId: number }
>     | { kind: 'ticket'; ticketId: string }
>     // 未来可扩展：{ kind: 'external'; source: string; threadId: string }
>   ```
>   - 每个会话（Global Router 或 PlanSession）在上下文（`plan_context`）与工具边界均持有显式 `allowedNotifyTargets: NotifyTarget[]`。例如 Plan 42 的 `PlanSession` 合法集合明确为 `[{ kind: 'plan', planId: 42 }, { kind: 'main' }]`；传入未授权目标（如其他 `planId`）在工具边界直接拒绝并返回合法集合。
>   - 频道序列化由纯函数 `formatNotifyChannel(target)` 唯一定义：`{ kind: 'main' } → 'main'`、`{ kind: 'plan', planId } → 'plan:<planId>'`、`{ kind: 'ticket', ticketId } → '<ticketId>'`。
>   - 保持语义正交：`notify` 仅用于**面向人类的频道沟通**，而**唤醒/驱动子 Ticket 的 Role/Worker** 一律走 `continue_task(ticketId, instructions)`。

### 6.2 `Global Router` 路由重构（`src/hub/session/tools.ts` & `engine.ts`）

| 场景 | 旧行为 | 新行为（PlanSession 架构） |
| :--- | :--- | :--- |
| 用户在 `plan:<id>` 频道发消息 | 自动拼 `@plan:<slug>` → 走 `instruct` → 全局 Router 猜测并 `accept(planId)` 建新 Ticket | Hub 入口识别 `to = 'plan:<id>'`，**直接入队 `PlanSession`**，完全绕过全局 Router。 |
| 用户在主会话发 `/plan ...` | Router `route(accept, mode: 'plan')` 建独立草拟 Ticket | Router 调用 `create_plan_session({ triggerId, title?, orchestratorRole?, project? })` 直接创建 Plan 并唤醒其 `PlanSession` 起草。 |
| 用户在主会话提 `@plan:<slug>`、回复 `PlanCard`/`PlanNotice`，或自然语言操作活跃计划 | Router 自己调 `execute_plan` / `revise_plan` / `accept(planId)` | Router 调用 `forward_to_plan({ triggerId, planRef, humanIntent?: 'approve' \| 'accept' \| 'message' })`，把用户意图直接转交对应 `PlanSession`（若 `humanIntent === 'approve'` 且处于 `pending_review`，同步解除审批闸门；若 `humanIntent === 'accept'` 且处于 `pending_acceptance`，同步完成验收）。 |
| 跨计划列出、归档、删除 | Router 调用 `sa_plans` | 保持不变，全局治理仍留在 Global Router。 |

---

## 7. 事件契约、安全红线与工程护栏

### 7.1 `PlanCardEvent` 卡片协议与幂等键

严格遵守 Standing Rule「不可信文本绝不拼进 prompt / card / journal」：发给 `PlanSession` 的卡片只携带 IDs 与结构化元数据，消息正文与子单报告一律通过 `plan_context` / `read_report` 按需读取。

```ts
export type PlanCardEvent =
  | { kind: 'start_draft'; planId: number; triggerId: string; initiator: string; bootstrap?: boolean }
  | { kind: 'human_message'; planId: number; messageId: number; triggerId?: string; actor: string; source: 'plan_channel' | 'main_forward'; bootstrap?: boolean }
  | { kind: 'approval_granted'; planId: number; actor: string; approvalKind: 'execute' | 'reapprove' | 'accept'; mode?: 'auto' | 'backlog'; stepKeys?: string[]; roleOverrides?: Record<string, string>; triggerId?: string }
  | { kind: 'child_report'; planId: number; ticketId: string; stepKey?: string; reportId: number; status: 'ready' | 'waiting' | 'blocked' | 'failed'; needsPerson?: boolean; waitingAttempt?: number; maxWaitingAttempts?: number }
  | { kind: 'recovery'; planId: number; recoveredAt: number }
```

- **幂等 `requestId`**（对齐 `cardRequestId`）：
  - `start_draft:${planId}:${triggerId}`
  - `human_message:${planId}:${messageId}`
  - `approval:${planId}:${approvalKind}:${version}:${triggerId ?? at}`
  - `child_report:${planId}:${reportId}`
  - `recovery:${planId}:${recoveredAt}`

### 7.2 工程护栏（对齐历史 Postmortem Standing Rules）

1. **防 Lead-First 死循环**：
   - 针对同一子 Ticket 的连续 `waiting` 回报，`PlanSession` 最多自动 `continue_task` **3 次**（`maxPlanLeadContinues = 3`，在 `hub_state` 以 `plan_lead_attempts:<ticketId>` 持久化，子单完成后清零）。
   - 达到上限后，下一条 `child_report` 卡片显式标记 `mustEscalate: true`，引擎拒绝继续自动 `continue_task`，要求 `PlanSession` 调用 `notify({ target: { kind: 'main' }, kind: 'attention', needsPerson: true, ... })` 升级给人。
2. **禁止静默吞错与无动作退出**（对齐 `2026-11-24-pi-session-errors-swallowed.md` & `2026-11-26-worker-env-error-swallowed-and-fake-expand.md`）：
   - `PiPlanSessions` 必须监控每次 `Submission.wait()` 与 `onReport`；
   - 若 `PlanSession` 因模型/环境异常失败，或处理完 `human_message` / `child_report(failed|blocked|waiting)` 后未调用任何 `notify` / `continue_task` / `dispatch_task` 就结束回合：
     - 引擎自动向 `plan:<id>` 写入兜底错误/原报告摘要；
     - 若触发源是阻塞类 `child_report`，同步向 `main` 推送兜底 `PlanNotice(needsPerson: true)`，确保绝不静默丢失。
3. **Role 热更新同步**（对齐 `2026-11-26-role-session-stale-model.md`）：
   - `hub.updateRoles(roles)` 必须同时调用 `planSessions.updateRoles(roles)`，对已缓存的活跃 `PlanSession` 调用 `root.configure(...)` 同步新模型与 `thinkingLevel`，并在下一轮动态解析最新的 Role prompt 与 bound skills。
4. **Hub 重启自动恢复**：
   - `PiPlanSessions.open()` 扫描状态为 `drafting` / `executing` / `needs_attention` 且存在未完成 `effect`（`kind = 'plan_card'`）的 Plan，调用 `harness.resume()` 恢复中断回合。
5. **审批闸门服务端强校验（防 prompt 注入绕过）**：
   - `PlanSession` 工具层**不提供**「自行批准执行」或「自行标记 `completed`」的无鉴权工具；
   - `pending_review → executing` 与 `pending_acceptance → completed` 只能由以下两条可信路径触发：
     1. GUI / CLI 显式调用 `POST /api/v1/plans/execute` 或 `POST /api/v1/plans/accept`（校验人工 token）；
     2. Global Router 或 `plan:<id>` 直连收到 `actor.human === true` 的消息后，经由明确的人工批准事件解锁。
6. **`plan_context` 载荷预算**（对齐 `postmortems/2026-12-14-plan-context-tool-output-truncation.md`）：
   - pi-durable 会把工具输出截断为**前 50KB / 2000 行**（`retain: 'head'`），被砍掉的尾部不会补偿；因此 `plan_context` 必须把「本轮卡片指向的内容」放在最前，并把自身体积压到远低于上限；
   - 顺序固定为 `trigger` → `recentConversation`（最近 12 条、id 升序即末尾最新、每条正文截断 240 字符 + `chars` / `truncated`）→ `childTickets` → 精简 `plan`（不含 `artifacts` / `timeline` / `roleDetails`）；
   - 卡片本身仍只携带 IDs 与结构化元数据（不可信文本隔离不变）：触发消息正文经 `trigger.message.text` 走受控读返回，完整旧正文经 `read_report` / `inspect_task` 获取。

---

## 8. HTTP / WS 协议与 GUI 变更概览

### 8.1 后端 API 与 WS 变更（向后兼容）

| 接口 / 事件 | 变更内容 |
| :--- | :--- |
| `POST /api/v1/instruct` | 当 `to` 为 `plan:<planId>` 时，服务端直接校验 Plan 存在性，写入 `conversation(to: 'plan:<planId>')` 并向 `PlanSession` 投递 `human_message`，**不再创建全局 Router `eval` 效果**（返回 `{ ok: true, planId, routedTo: 'plan_session' }`）。旧 GUI 客户端零改动即可立刻享受直连！ |
| `POST /api/v1/plans/message` *(新增语义别名)* | `{ planRef, text, images? }`，与 `instruct(to: 'plan:<id>')` 共用同一后端入口，语义更清晰。 |
| `POST /api/v1/plans/create` / `plans/update` | 新增可选 `orchestratorRoleId?: string \| null` / `orchestratorRole?: string \| null` 字段；`plans/detail` 与 `plans/list` 返回 `sessionId`、`orchestratorRoleId`、`orchestratorRole`（解析后的有效角色信息 + 名称快照）及 `pendingReapprovalReason`。 |
| `GET /api/v1/plans/activity` *(新增)* | 参数：`planId`、`after?`。返回 `plan_activity` 记录列表，供 GUI 渲染 `PlanSession` 过程步骤。 |
| WS `hub.changed` | 复用现有 `kind: 'plan'` 与 `kind: 'conversation'`（携带 `planId`、`to: 'plan:<id>'`），新增 `kind: 'plan_activity'`（携带 `planId`）驱动计划对话 tab 的实时过程步骤流。 |

### 8.2 GUI 变更规划（Phase 2）

1. **`PlanConversationTab` 升级**（`clients/gui/lib/features/shell/widgets/stages/plan_conversation_tab.dart`）：
   - 展示 `PlanSession` 实时运行态与可折叠的「N 个过程步骤」（订阅 `plan_activity`，类似主会话角色进度条）；
   - 渲染紧凑的 `planChangeReceipt` 卡片（版本号徽章 `v3` + `changeSummary` + 变更步骤折叠列表）；
   - 当 `plan.status == pendingReview && plan.pendingReapprovalReason != null` 时，在对话顶部与主会话卡片显示「重大变更待重审」横幅及「批准变更并继续」按钮；
   - 发送消息直接调用 `plans/message`（或 `instruct(to: 'plan:<id>')`），不再强制在用户正文前拼接可见的 `@plan:<slug>` 前缀。
2. **Plan 编排角色选择与展示**：
   - `PlanEditor`、`PlanDetailPane` 顶栏与 `/plan` 创建入口展示并支持选择/切换 `orchestratorRole`（显示角色头像与名称）。
3. **同步收紧非 Plan 主会话短回复体验**：
   - 在 `evalContext.recentTickets` 中附带 `planId` 元数据，并收紧 Global Router 对非 Plan 短跟进的 `attach` 判断与澄清策略，减少无关工单碎片。

---

## 9. 分期实施路线与验收测试清单

### Phase 1：后端共享编排引擎 + `PlanSession` 核心闭环

- [x] **1.1 共享编排与沟通引擎**：抽离 `src/hub/orchestration.ts`（`dispatchTicket`、`continueTicket`、`stopTicketScoped`、`expandPlanStepsScoped`、`inspectTicketScoped` 以及带 `NotifyTarget` / `allowedNotifyTargets` 校验的通用 `notify` 原语），在 `src/hub/session/engine.ts` 中复用，保证零回归。
- [x] **1.2 Role ID 与 SQLite / Plan 领域升级**：`src/hub/settings.ts` & `src/server/config.ts` 引入 `RoleConfig.id` 与 `findRoleByRef`；`src/hub/store.ts` 增量迁移 `plan.session_id`（含存量回填与唯一索引）、`orchestrator_role_id`、`orchestrator_role`、`pending_reapproval_reason`、`plan_activity`；`src/hub/plans.ts` 创建 Plan 时原子预分配 `session_id`，支持执行期 `changeSummary` 修订、`planChangeReceipt`、`requestPlanReapproval` 与审批闸门校验。
- [x] **1.3 `PlanSession` 运行时与工具集**：实现 `src/hub/plan-sessions.ts`、`src/hub/session/plan-pi.ts`（按 `<sessionId>/session.sqlite` 存储）、`src/hub/session/plan-tools.ts`（含分阶段只读/读写守卫、显式 `notify(target, ...)` ACL、Lead-First 防循环、失败兜底、`updateRoles` 热重载与重启恢复）。
- [x] **1.4 路由与回报接管**：
  - `src/hub/clients/http.ts` 与 `src/hub/hub.ts`：`to: 'plan:<id>'` 直连 `PlanSession`；新增 `plans/message`、`plans/activity`；
  - `src/hub/session/tools.ts` & `engine.ts`：Global Router 新增 `forward_to_plan` / `create_plan_session`；
  - `src/hub/roles.ts` & `src/hub/engine/reports.ts`：Plan 子工单终态回报改路由至 `PlanSession`。
- [x] **1.5 Phase 1 验收测试**：
  - 新增 `test/hub/plan-sessions.test.ts`，覆盖：
    1. 创建 Plan（`/plan`、`adopt`、`plans/create`）原子预分配唯一 `session_id`；`RoleConfig.id` 重命名跟随与删除保快照；
    2. `/plan` 直接在 `PlanSession` 起草并送审（不建 `planningTicketId`），草拟期写操作被拦截；人工批准后进入 `executing`，工作区写工具放行；
    3. 计划频道发送「好，继续验证吧」「派吧」「先核对吧」直达 `PlanSession`，可零新单直接 `notify({ target: { kind: 'plan', planId } })` 或 `continue_task` 续接已有子 Ticket，不再爆炸建新单；
    4. 通用 `notify` 的 `allowedNotifyTargets` 硬校验（允许本计划频道与 `main`，拒绝跨计划目标或省略 `target`）；
    5. 子工单 `waiting` 回报唤醒 `PlanSession` 做 Lead-First `continue_task`，超过 3 次强制通过 `notify({ target: { kind: 'main' }, kind: 'attention', needsPerson: true })` 升级；
    6. 常规 `update_plan` / `patch_plan_step` 校验必填 `changeSummary`、递增版本号、写入 `planChangeReceipt` 且不打扰 `main`；
    7. 重大变更 `request_plan_reapproval` 切回 `pending_review`、不强杀在跑子单、拦截新步骤派发并向 `main` 推 `needsPerson` 审批卡，人工重批后恢复；
    8. 存量 Plan 启动补齐 `session_id` 并在首次唤醒引导上下文 + `PlanSession` 报错/无动作兜底 + Hub 重启恢复 + `updateRoles` 热切换模型。
  - 更新 `test/hub/plans.test.ts` 与 `test/architecture.test.ts`，全量 `npm test` 与 `npm run typecheck` 零新增错误通过。

### Phase 2：GUI 升级、跨栈联调与文档同步

- [x] **2.1 Flutter 模型与协议同步**：更新 `clients/gui/lib/core/models/{governance_models,plan_models,conversation_models}.dart`、`superagent_client.dart`、`plans_bloc.dart`（新增 `sessionId`、`orchestratorRoleId`、`orchestratorRole`、`pendingReapprovalReason`、`planChangeReceipt`、`plan_activity` 订阅与 `plans/message` 直连）。
- [x] **2.2 GUI 视图升级**：升级 `plan_conversation_tab.dart`（过程步骤折叠条、计划变更回执卡、重审横幅与按钮）、`plan_detail_view.dart` / `plan_editor_dialog.dart`（`orchestratorRole` 选择器与徽章）、`conversation_bubble.dart`（主会话 `PlanCard` / `PlanNotice` 的 `待重审` 状态与 `批准变更并继续` 操作）。
- [x] **2.3 主会话非 Plan 短跟进收紧**：`RecentTicketContext` 附带 `planId` 元数据，清晰区分 Plan 子单与非 Plan 独立工单。
- [x] **2.4 Phase 2 验收与文档闭环**：补充 `clients/gui/test/plans_test.dart` 覆盖新卡片/过程步骤/重审操作/编排角色展示与编辑，`flutter analyze` 0 issues + `flutter test` 全绿；同步更新本设计文档状态。

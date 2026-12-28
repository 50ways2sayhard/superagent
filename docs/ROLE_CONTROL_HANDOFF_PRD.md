# Role 只读治理查询与控制面变更移交（Role Control Handoff）PRD

> 状态：**提案待评审**（2026-12-08 整理，源自真实用户场景；尚未实现）
> 相关：[`CONVERSATIONAL_CONTROL_PRD.md`](CONVERSATIONAL_CONTROL_PRD.md)、[`PLAN_ADOPTION_PRD.md`](PLAN_ADOPTION_PRD.md)、[`../ARCHITECTURE.md`](../ARCHITECTURE.md) §8 / §11、[`postmortems/2026-12-08-handback-invisible-in-ticket-conversation.md`](postmortems/2026-12-08-handback-invisible-in-ticket-conversation.md)

## 1. 问题定义

**真实场景**（2026-12-08）：用户想更新某个角色的工作流（`roles.yaml` 中的 `prompt` 等配置），先把新工作流发给主会话（Router）。由于部分细节需要讨论和打磨，对话自然落到了一张 Ticket 上，由 Role 协助用户逐轮细化并最终敲定。等到定稿准备落地时，Role 提示“没有修改角色配置的权限”，流程戛然而止——用户被迫手动把工单里敲定的内容复制回主会话，再让 Router 重新发起更新。

一个本来连续的自然对话，被硬生生拆成了“在工单里写完 → 手动搬运 → 回主会话再下指令”两段。

**更普遍的共性问题**：凡是涉及治理配置（Role 工作流、Worker Profile / Executor、Project 归属、Cron 规则等）且需要多轮调研或打磨的任务，都很容易在 Ticket 里完成定稿；但因为执行侧（Role）既**看不见当前治理配置**、又**没有把定稿安全移交给 Router 出 Proposal 的闭环路径**，导致最后一步总是断链。

## 2. 现状机制（设计必须贴合的事实）

| 机制 | 现状与具体卡点 |
| :--- | :--- |
| **Role 工具集**（`src/hub/session/role-tools.ts`） | 有 `ticket_context`、`read_report`、`read_plan` / `create_plan` 等，但**没有任何只读治理查询工具**（看不到完整 `roles` / `executors` / `projects` / `skills` 配置） |
| **Router 控制面**（`src/hub/control/{tools,engine}.ts`） | 已有完整的 `sa_roles`、`sa_executors`、`sa_projects`、`sa_settings`、`sa_cron`、`sa_tickets`、`sa_proposals`，支持 diff 预览、乐观锁 `baseHash`、热重载与 `hub.changed` 推送 |
| **控制面门禁**（`src/hub/control/guard.ts`） | Layer 1 要求 `actor.human === true`、`addressed === 'direct'`、`source ∈ {gui, cli}`、`!origin`、`disposition === 'queued'`；**问题**：当前未区分普通直连触发器与带 `meta.handbackFrom` 的移交触发器，导致来自工单的移交若命中 L1 写操作（如新增角色、改 `collaboration`/`skills`）可能绕过确认直接生效 |
| **`handback` 通道**（`src/hub/roles.ts`） | Role 可调用 `handback({ reason })` 将超出工单权限/范围的事项重新入队给 Router，并写入 `meta: { handbackFrom: ticketId, handbackReason }`；**卡点**：1) `handback` 无法附带结构化定稿（`deliverable`）；2) 若 Role 先调用 `report(ready)` 结束了工单，再调 `handback` 会被 `liveTicket` 拒绝 |
| **`evalContext`**（`src/hub/session/engine.ts`） | 仅透出 `handbackFrom: ticketId`，**未透出 `handbackReason` 和定稿报告引用（`handbackReportId`）**；Router 只看到用户简短回复（如“好了，按这个更新吧”），拿不到工单敲定的完整工作流 |
| **工单定稿读取**（`src/hub/control/engine.ts`） | `sa_tickets(get)` 已返回工单完整 `deliverables`（未截断），Router 已有读取交付物的现成能力 |

## 3. 关键洞察与架构边界

> **读写分离 + 单一控制面权威（Single Control-Plane Authority）**

1. **只读可以放开给 Role，写（甚至建 Proposal）必须收口在 Router**：
   - Role / Worker 接触不可信输入（仓库代码、外部 Issue/PR、日志），存在 Prompt Injection 风险；
   - 让 Role **零控制面写权**（连直接建 `ControlProposal` 的工具也不给），可以彻底避免第二条控制面写通路和垃圾确认卡片攻击面；
   - Router 持有全局上下文（最新配置、并发待确认提案、主会话历史），是生成带 diff 确认卡片的唯一合法出口。
2. **来自工单移交的控制面写操作，Host 层一律强制 L2 Proposal**：
   - 直连主会话的某些低风险写操作允许 L1 自动生效，但**任何经由 `handbackFrom` 移交回 Router 的写操作，Host 层必须强制要求人类点击确认卡片**（禁止 L1 静默落盘）；
   - 同时保留 `guard.ts` 对来源的硬门禁：GitHub / Cron / 内部事件触发的工单即使 `handback`，也永远无法调用 `sa_*` 控制面写工具。

## 4. 方案设计

### 4.1 Role 只读治理查询工具

在 `src/hub/session/role-tools.ts` 与 `RoleEngine`（`src/hub/roles.ts`）为 Role 暴露严格只读、无凭据泄露的治理查询工具：

- `read_roles`（支持 `list` / `get(name)`）：返回角色名称、协作模式、`prompt`、`model`（provider/modelId）、`thinkingLevel`、`workers`、`skills`、`maxRework` 等，支撑打磨角色工作流与拆解 Plan 步骤；
- `read_executors`（支持 `list`）：返回可用 Worker Profile（`id`、`agent`、`provider.name/kind`、`satisfies`、`capabilities`）与可用能力类列表，不暴露任何敏感环境变量或密钥；
- `read_projects`（支持 `list` / `get(name)`）：返回项目 `id`、`name`、`kind`、`location`、`branch`、`ownerRole`、`description`；
- `read_skills`（支持 `list`）：返回本机已发现技能名称与描述列表（不含敏感路径）。

> 约束：全部只读工具声明 `replay: 'safe'`，在 `work` 与 `plan` 模式下均可使用（不触发 read-only 写拦截）。

### 4.2 增强 `handback` 与 `evalContext`（定稿无损移交 Router）

打通“工单定稿 → Router 读取完整内容 → 发起 Proposal”的无损交接：

1. **扩展 `handback` 参数**（`src/hub/roles.ts`、`src/hub/session/role-tools.ts`）：
   - `reason: string`（必填）：简要说明移交给 Router 的目的（如“将 `@coder` 的工作流更新为本工单敲定的定稿”）；
   - `deliverable?: { title?: string; body: string; links?: string[] }`（可选）：若工单刚敲定完整方案/新工作流，直接随 `handback` 写入 `report` 表生成 `handbackReportId`，避免 Role 先调 `report(ready)` 导致工单关闭或触发重复 `relay`；
   - `endTicket?: boolean`（可选，默认 `false`）：当原工单的全部工作就是产出这份定稿且已完整移交时，允许 Role 将其置为 `true` 干净结束原工单，避免工单一直悬在 `person/answer`。
2. **遵守不可信文本隔离规范**：
   - `deliverable.body` **绝不**拼进 `trigger.text`、RoleCard 或 `journal`；`trigger.meta` 仅记录 `{ handbackFrom: ticketId, handbackReason: reason, ...(handbackReportId ? { handbackReportId } : {}) }`。
3. **补齐 `evalContext` 透出字段**（`src/hub/session/engine.ts`、`src/hub/session/types.ts`）：
   - 当 `t.meta.handbackFrom` 存在时，同步透出 `handbackReason` 与 `handbackReportId`；
   - Router 通过既有读工具 `report(handbackReportId)` 或 `sa_tickets(get, handbackFrom)` 按需读取完整定稿正文，再组装 `sa_roles` / `sa_executors` / `sa_projects` 参数。

### 4.3 Host 层强制 L2 Proposal 门禁（`handbackFrom` 禁止 L1 直写）

1. **`src/hub/control/guard.ts`**：
   - `ControlCaller` 新增可选字段 `handedBackFrom?: string`；
   - `authorizeControlTrigger` 仍严格校验 `human === true && addressed === 'direct' && DIRECT_CONTROL_SOURCES.has(source) && !origin`（GitHub / Cron / internal 工单仍 100% 返回 `403 FORBIDDEN_SOURCE`）；
   - 若 `trigger.meta.handbackFrom` 为非空字符串，透出到 `caller.handedBackFrom`。
2. **`src/hub/control/engine.ts`**：
   - 在 `shouldRequireProposal` 判定处引入 `forceConfirm: Boolean(auth.caller.handedBackFrom)`：只要请求来自工单移交，**无论原本风险等级是 L1 还是 L2、无论全局 `confirmMode` 是 `tiered` 还是其他模式，一律强制走 L2 Proposal 确认卡片**；
   - 生成的 `ControlProposal` 在 `summary` 或 `diff.warnings` 中注明来源工单（如 `来源工单：T-xxx`），并继续沿用现有 `baseHash` 乐观锁防止并发覆盖。

### 4.4 Role & Router 双向 Prompt 知识补齐

- **Role Prompt**（`src/hub/session/role-tools.ts`）：
  - 告知 Role 可用只读工具查看当前 `roles` / `executors` / `projects` / `skills`；
  - 明确边界：Role **无权**直接修改 Hub 治理配置；当用户在工单中敲定了角色、执行器、项目或定时任务的修改方案时，**不要**仅回复“无权限”终止流程，而是将完整定稿放入 `handback({ reason, deliverable })`（**不传 `endTicket: true`**）移交 Router 发起变更确认卡片；原工单在路由期间保持 `working`（`handback_routing` / 生成审批中），提案创建后进入 `person/review`（`pending_approval` / 待审批），用户确认应用后自动关闭为 `ended`（`proposal_applied`）；若用户取消或提案过期，原工单保持 `person/review` 以便继续修订或手动关闭。
- **Router Prompt**（`src/hub/session/tools.ts`、`src/hub/control/tools.ts`）：
  - 收到带有 `handbackFrom`（及 `handbackReason` / `handbackDeliverable` / `handbackReportId`）的候选时，直接从 `eval` 返回的 `handbackDeliverable` 读取定稿内容（仅在缺失或截断时回退调用 `report(handbackReportId)` 或 `sa_tickets(get)`），省去额外一轮 LLM 工具往返；
  - 若属于控制面变更诉求，直接调用对应 `sa_*` 工具生成确认卡片，并用 `reply` 简洁说明变更摘要与“请确认卡片后生效”，最后以 `route([{ triggerId, decision: "direct", note: "control_direct" }])` 结束（继续严守“绝不 `attach` 回 `handbackFrom` 原工单”规则）。

### 4.5 GUI 衔接与溯源

- **Proposal 卡片来源标注**：`ControlProposalCardPayload` 可选携带 `sourceTicketId?: string`（来自 `handedBackFrom`），在主会话确认卡片上展示可点击的 `来自工单 T-xxx`（点击触发 `open_ticket`）；
- **原工单体验连贯**：原工单对话流已有 `handback` 气泡（见 `2026-12-08` postmortem），可补充简短提示说明“已移交主会话发起变更确认”，方便用户回到主会话点击确认。

## 5. 明确不做的（边界）

- **不给 Role 任何控制面写工具**（包括直接创建 `ControlProposal`），控制面写与 Proposal 生成唯一收口在 Router；
- **一期不给底层 CLI Worker（Claude Code / Codex / pi 子进程）开放 Hub MCP/控制面通道**：CLI Worker 若在执行中发现需要调整配置，仍向所属 Role 汇报，由 Role 读取配置并移交 Router；
- **不放宽非直连来源门禁**：GitHub / Cron / `internal` 触发的工单即使调用 `handback`，仍被 `guard.ts` 拒绝调用 `sa_*`；
- **不允许 `handbackFrom` 触发任何 L1 自动生效写操作**：所有来自工单移交的控制面变更必须经过人类确认卡片。

## 6. 风险点与缓解

| 风险 | 评估 | 缓解 |
| :--- | :--- | :--- |
| 工单内不可信代码/外部文本诱导 Role `handback` 篡改配置 | 中 | 三道防线：1) 非 `gui`/`cli` 人类触发器直接被 `guard.ts` 拒绝；2) Router 语义审核，可拒绝异常移交；3) Host 强制 L2 Proposal + diff 预览，必须人类（admin）点击确认才落盘 |
| 来自工单的移交借 L1 低风险写操作静默生效 | 中 | `handedBackFrom` 强制 `forceConfirm`，所有写操作 100% 进 Proposal，测试覆盖 |
| Role 先 `report(ready)` 再 `handback` 导致 `ticket is not live` 报错，或产生重复 `relay` | 中 | `handback` 原生支持 `deliverable` + `endTicket`，单次调用完成定稿留档、移交与工单收口 |
| 工单讨论期间用户在设置页同时改了同一配置 | 低 | 复用 `ControlProposal` 既有 `baseHash` 乐观锁，确认时冲突直接提示 |

## 7. 验证计划

1. **Role 只读工具测试**（`test/hub/roles.test.ts`）：
   - `work` 与 `plan` 模式下均可调用 `read_roles` / `read_executors` / `read_projects` / `read_skills` 获取准确元数据，且不包含敏感凭据。
2. **`handback` 定稿与 `evalContext` 测试**（`test/hub/roles.test.ts`、`test/hub/main-session.test.ts`）：
   - `handback({ reason, deliverable, endTicket: true })` 将定稿持久化到 `report` 表、正确关闭原工单、在 `evalContext` 中透出 `handbackFrom` / `handbackReason` / `handbackReportId`，且不把 `deliverable.body` 拼入 `journal` 或卡片文本。
3. **Host 强制 L2 门禁测试**（`test/hub/control.test.ts`）：
   - 来自 GUI/CLI 工单 `handbackFrom` 的控制面写请求，即便是原本 L1 的变更（如新增角色、修改 `collaboration`、upsert project）也必须返回 `status: 'proposal_created'`，绝不直接落盘；
   - 来自 GitHub / Cron 工单的 `handback` 调用 `sa_*` 仍返回 `403 FORBIDDEN_SOURCE`。
4. **端到端场景测试**（`test/hub/control.test.ts`）：
   - 完整复现用户场景：主会话发起改角色工作流 → 进入 Ticket 讨论 → Role 用 `read_roles` 查当前 prompt → 敲定后 `handback({ reason, deliverable, endTicket: true })` → Router 读取 `handbackReportId` 定稿并调 `sa_roles(upsert)` 生成 L2 Proposal → 管理员确认 → `roles.yaml` 更新并热重载生效。
5. **GUI 测试**（`clients/gui/test/`）：
   - 带 `sourceTicketId` 的 `ControlProposalCard` 渲染来源工单链接，点击可 `open_ticket` 跳回原工单。

## 8. 待决策的开放问题

1. **只读工具粒度**：拆成 `read_roles` / `read_executors` / `read_projects` / `read_skills` 四个语义清晰的小工具，还是合并为一个 `read_hub_config(domain, action, name?)`？（倾向按域拆成小工具，参数简单、LLM 不易传错）
2. **移交后原工单状态**：`handback` 移交定稿后，原工单默认保持打开还是由 Role 传 `endTicket: true` 自动结束？（倾向支持可选 `endTicket`，默认 `false` 保持向后兼容，Prompt 引导在“整张工单已定稿移交”时传 `true`）
3. **确认卡片展示位置**：Router 生成的 `ControlProposalCard` 只出在主会话（并在原工单 `handback` 气泡上给一个“前往主会话确认”跳转提示），还是也同步回显到原工单对话流？（倾向**只出在主会话 + 原工单给跳转链接**，保持“控制面确认统一在主会话”的单点语义，避免两边重复确认状态同步）
4. **底层 CLI Worker（二期）**：一期先在 Role Session 闭环是否足够，还是需要规划二期给 Claude Code / Codex / pi 子进程注入只读 MCP Server？（倾向一期只做 Role 层，验证实际使用频次后再决定是否给 CLI Worker 开只读 MCP）

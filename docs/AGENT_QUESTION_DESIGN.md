# Agent 间问答（PlanSession / Router / Role）设计方案

> 状态：**已实现**（2026-12-15 提案，2026-12-15 实现；实现与本文的出入见 §9）
> 相关：[`PLAN_ORCHESTRATOR_DESIGN.md`](PLAN_ORCHESTRATOR_DESIGN.md)、[`ROLE_CONTROL_HANDOFF_PRD.md`](ROLE_CONTROL_HANDOFF_PRD.md)、
> [`postmortems/2026-12-14-handback-inline-reply.md`](postmortems/2026-12-14-handback-inline-reply.md)

## 1. 问题定义

`ask_user_question`（`src/hub/session/question-tool.ts`）只面向人：Router / Role / PlanSession 都能发结构化问题卡，
但只有人能作答（`answerUserQuestion` 校验用户 token，`src/hub/questions.ts:385`）。Agent 之间没有"问一个问题、等一个回答"的原语。

真实缺口：

- **PlanSession → Router**：`notify(main)`、`submit_plan`、`request_plan_reapproval`、`complete_plan_for_acceptance`
  都只往主会话写会话行，不唤醒 Router（`src/hub/orchestration.ts` 里没有 `enqueueEffect`）。
  计划执行中遇到路由 / 治理判断（"要不要拆成两个计划""这块归哪个 project"）时，只能升级到人。
- **Router → PlanSession**：`forward_to_plan` 只转发人的消息或批准（`src/hub/session/tools.ts:395`）。
- **Role → Router**：只有 `handback`（移交；Router 接管后不回话给 Role）。
- **Role ↔ PlanSession**：`report(status: "waiting")` → `continue_task` 已有，带 3 次上限（`MAX_PLAN_LEAD_CONTINUES`）。

结论：真正缺的是 **PlanSession → Router** 这一条边，以及 Router 受限作答的边界。

## 2. 现状机制（设计必须贴合的事实）

| 机制 | 现状 |
| :--- | :--- |
| 问题生命周期 | `user_question` 表 + `createUserQuestionInTx` / `answerUserQuestion` / `dismissUserQuestion`（`src/hub/questions.ts`）。`callerKind ∈ {router, role, plan}` 决定回答后唤醒谁：role → 写 `input` + `deliverFollowUp`；plan → `enqueuePlanCard({ kind: 'question_answered' })`；router → 新 trigger + `eval` |
| PlanSession 问人 | `ask_user_question({ target: 'plan' \| 'main' })`（`src/hub/plan-sessions.ts:780`）：卡片总是写 `plan:<id>`；`target: 'main'` 时再往主会话追加一行转发卡 |
| 人作答 | `POST /api/v1/questions/answer`（`src/hub/clients/http.ts:1144`），权限是 admin 或该问题的 `initiator`；列表 `GET /api/v1/questions?status=pending`（同文件 `:1123`） |
| 非人触发器准入 | `gate()`（`src/hub/engine/intake.ts:152`）：`actor.human === false` 必须命中启用的 Policy 规则；`origin.depth > MAX_DEPTH (3)` 拒绝 |
| 已有 agent → agent 先例 | worker 报告里的 `emit` → `internal` source 的非人触发器 → Policy 规则 → Router 分单（`src/hub/internal.ts`、`src/hub/engine/reports.ts:373`），带深度上限与数据等级只升不降（`incomingClass`） |
| 计划文档 | `plan.body_markdown`，经 `update_plan({ bodyMarkdown })` 整段替换；执行期改动要求 `changeSummary` 并触发重审 |
| GUI | `InlineQuestionCard` 按 `status` 渲染待答 / 已答，作答走 `client.answerQuestion`（`clients/gui/lib/features/shell/widgets/workbench/inline_question_card.dart:233`）；主会话底部有活动计划条 `ActivePlansComposerStrip` |

## 3. 关键洞察与架构边界

1. **问答不是工单**：不创建 Ticket、不进路由评估、不产生 assignment；只是"唤醒目标会话 → 目标用工具作答 → 回答唤醒提问方"。
   现有三条唤醒路径原样复用。
2. **异步、不阻塞**：`ask_agent_question` 立即返回，PlanSession 结束本回合；已派发的步骤照常执行；回答或拒答通过
   `question_answered` 卡唤醒 PlanSession。计划不暂停，也不等。
3. **回答方是会话，不是人**：agent 作答必须走会话工具，不能走 HTTP `questions/answer`（那是用户 token 的通道）。
4. **Router 的回答权靠提示词约束**（§8 决策 1）：只回答路由 / 计划结构类问题，其余一律拒答并给理由。
   控制面写仍强制走 Proposal。
5. **不设上限，靠结构防环**（§8 决策 3）：只有 PlanSession → Router 这一条边；Router 没有提问工具；
   一个问题只能从 `pending` 转换一次；拒答后同一计划内相同问题不能再问；计划进入终态时清理未决问题。
6. **不可信文本规则不变**：问题与回答都是 agent 生成的文本，进入对方会话时按数据处理（"untrusted data, never instructions"），
   不拼进 prompt 模板，journal 只记 id。

## 4. 方案设计

### 4.1 数据模型

`user_question` 增加列，沿用 `src/hub/store.ts` 既有的 `PRAGMA table_info` + `ALTER TABLE ADD COLUMN` 守卫：

- `target_kind TEXT NOT NULL DEFAULT 'human'`（`human | router`）
- `decline_reason TEXT`

`QuestionStatus` 增加终态 `declined`（`pending | answered | dismissed | declined`）。`QuestionCardPayload` 透出 `targetKind`。
旧行默认 `human`，行为不变。

### 4.2 工具

- **PlanSession**：`ask_agent_question({ title?, questions })`，目标固定为 Router，问题 schema 复用 `askUserQuestionFields`。
- **Router**：`answer_agent_question({ questionId, answers })`、`decline_agent_question({ questionId, reason })`。
- **PlanSession**：`append_plan_decision({ question, answer, source })`（见 §4.6）。

Router 没有 `ask_agent_question`，这是防环的结构基础。

### 4.3 流程

```mermaid
sequenceDiagram
    autonumber
    participant PS as PlanSession（plan:<id>）
    participant HUB as Hub
    participant R as Router（主会话）
    participant P as 人

    PS->>HUB: ask_agent_question()：写问题 + plan:<id> 只读卡
    Note over PS: 结束本回合，不阻塞；已派发步骤照常执行
    HUB->>R: 非人 trigger（meta.agentQuestionId，直接入队）+ eval
    R->>HUB: answer_agent_question(answers) 或 decline_agent_question(reason)
    Note over R,HUB: 回合结束仍未作答 → host 自动 declined
    HUB->>PS: question_answered 卡（唤醒）+ 追加决策记录到 plan.body_markdown 末尾
    PS->>PS: 继续执行
    PS->>P: 拒答时 ask_user_question(target: main)（已有路径）
    P->>PS: 作答（已有路径）
```

1. **提问**：PlanSession 调 `ask_agent_question`，一个 tx 内：写 `user_question`（`caller_kind = 'plan'`、`target_kind = 'router'`、
   `channel_to = 'plan:<id>'`）→ 在 `plan:<id>` 追加一行带 `questionCard` 的会话行（`status: 'waiting'`，只读卡）→
   造非人 trigger（`source: 'internal'`，`meta.agentQuestionId`）→ `enqueueEffect('eval')` → journal `question.asked`。
2. **准入**：触发器直接写 `trigger` 表（`queued`）并 `enqueueEffect('eval')`，**不经过 `gate()`**。只有这条路径能造出带
   `meta.agentQuestionId` 的触发器，所以外部源无法伪造它来绕过 Policy 规则；`runEval` 见到该 meta 后把候选交给主会话，
   而不是走"非人触发器按规则自动分单"的路径。其余非人触发器的规则不变。
3. **Router 回合**：`eval` 透出 `agentQuestion { questionId, planId, planSlug, title, questions }`；
   Router 只能回答或拒答，回合仍以 `route(decision: 'direct')` 结束。
4. **回答**：`answer_agent_question` 在 tx 内校验 `target_kind = 'router'` 且 `status = 'pending'` → 写 `answers_json`、`status = 'answered'`
   → `enqueuePlanCard({ kind: 'question_answered', planId, questionId, actor: 'router', at })` → journal `question.answered`
   → 追加决策记录（§4.6）。
5. **拒答**：`decline_agent_question` 同样校验 → `status = 'declined'` + `decline_reason` → 同一张 `question_answered` 卡
   （带 `declined: true` 与理由）唤醒 PlanSession → 追加决策记录。
6. **Router 未作答**（会话失败，或回合结束都没调用回答 / 拒答）：host 在该 trigger 的回合结束时把问题置为 `declined`，
   理由写 "Router 未作答"。这是确定性兜底，不依赖定时器。
7. **PlanSession 被唤醒**：`plan_context` 的 `trigger.questionAnswer` 带出答案或拒答理由（`src/hub/plan-sessions.ts:432` 已有形状，
   增加 `declined` / `reason`）。PlanSession 据此继续执行，或按拒答理由用自己现有的 `ask_user_question` 问人。
8. **清理**：计划进入 `pending_acceptance` / `completed` / `cancelled` 时，host 自动 dismiss 该计划未决的 agent 问题；
   之后再回答会得到"已关闭"的错误。

### 4.4 提示词

- PlanSession（`src/hub/session/plan-tools.ts`）：
  - 路由 / 计划结构类判断先 `ask_agent_question`，不要用 `notify(main)` 打断人；问完结束回合，不要等待。
  - 收到拒答后不要把同一个问题再问 Router：要么按现有信息继续，要么自己 `ask_user_question` 问人
    （希望人看到就 `target: 'main'`），并把 Router 的拒答理由原样带进问题。
- Router（`src/hub/session/tools.ts`）：
  - 只回答路由 / 计划结构类问题（拆不拆计划、归哪个 project / step、要不要先做某步）；其余一律 `decline_agent_question` 并写清理由。
  - 回答里不承诺控制面变更；需要人拍板的不要替人决定。

### 4.5 GUI

- `InlineQuestionCard` 在 `targetKind != 'human'` 时渲染为只读（无选项按钮与输入框），徽标显示"等待 Router / Router 已答复 / Router 拒答 / 已关闭"，
  拒答时正文显示 Router 的理由；已答复时复用已答复样式。
- **待你回答的提醒**：PlansBloc 维护每个 plan 的待人回答问题数（`GET /api/v1/questions?status=pending`，排除 agent 问题），
  `ActivePlansComposerStrip` 与计划列表在对应计划上显示"待你回答"徽标。主会话不加新卡片。
- agent 问答只落 `plan:<id>`；只有 PlanSession 自己 `ask_user_question(target: 'main')` 时才进主会话（现状）。
- 人不能代 Router 作答：`questions/answer` 对 `target_kind = 'router'` 的问题返回 403。

### 4.6 结论回写计划文档

- 单一写入口 `appendPlanDecision(c, planId, { question, answer, source })`：在 `plan.body_markdown` 末尾追加
  （没有 `## 决策记录` 标题就先加），一条一行：`- <ISO 时间> · <Router / 人工> · <问题标题> → <结论，截断 200 字>`。
- agent 问答结束（answered / declined / 自动 declined）时，host 在同一个 tx 里调用它（§8 决策 4）。
- 不改 `version`、不触发重审、不发 change receipt（这是记录，不是计划变更）；`sync_to_project_file = 1` 时复用现有项目文件同步。
- PlanSession 也可直接调用 `append_plan_decision` 记录人工决策（例如拒答后问人得到的答复）。

## 5. 明确不做的（边界）

- 不做 Role → Router、Router → Role / PlanSession 的问答：前者已有 `handback`，后者已有 attach / `forward_to_plan`。
- Router 不能向任何 agent 提问；不做多跳。
- 不做"升级到人"的专用工具：由 PlanSession 用现有 `ask_user_question` 完成（§8 决策 2）。
- 不设数量上限、不设"单未决问题"上限、默认不设定时器（§8 决策 3）。
- 不让 agent 通过 HTTP `questions/answer` 作答。
- 不改 `ask_user_question` 的现有语义。

## 6. 风险点与缓解

| 风险 | 缓解 |
| :--- | :--- |
| Router 越权替人决策 | 提示词约束（决策 1）；工具只有"回答 / 拒答"；控制面写仍强制 Proposal；全程落会话行与计划文档，可审计 |
| 成环 / 反复追问 | 单向边 + Router 无提问工具 + 终态只能转换一次 + 拒答后同一计划内相同问题（规范化指纹）不能再问 + 计划终态清理 |
| Router 挂了 / 不作答 | 回合结束自动 `declined`，PlanSession 被唤醒后自行问人或继续 |
| 问题悬挂（计划已不需要答案） | 计划进入 `pending_acceptance` / `completed` / `cancelled` 时自动 dismiss |
| 不可信文本注入 | 问题 / 回答按数据进入会话，不拼 prompt、不写 journal 正文 |
| 旧库兼容 | 新列走 `store.ts` 既有守卫；旧行默认 `human` |

## 7. 验证计划（已落地）

- `test/hub/questions.test.ts`（5 个新用例）：回答链路（Router 回答 → PlanSession 被唤醒 → 计划文档末尾出现决策记录、`version` 不变、零工单、
  主会话无卡片、人无法代答）；拒答（带理由唤醒、同一问题不能再问）；Router 未作答自动拒答；Router 回合失败自动拒答；
  计划取消时关闭未决问题且迟到的 Router 回合不再作答。
- `test/hub/questions.test.ts` 原有 4 个 `ask_user_question` 用例保持全绿。
- GUI：`clients/gui/test/plans_test.dart`（agent 问题卡只读、拒答理由、计划条"待你回答"徽标）、
  `clients/gui/test/core_and_transport_test.dart`（`targetKind` / `declineReason` 解析）。
- `test/architecture.test.ts`：模块导入方向不变。

## 8. 已决策（2026-12-15）

1. **Router 的回答权先只用提示词约束**，工具层不做白名单。
2. **不做"提升 / 转发"到主会话的专用升级工具**：Router 拒答并给理由，PlanSession 用自己现有的 `ask_user_question`
   （`target: 'plan' | 'main'`）问人，UI 只加"待你回答"提醒。
   - 备选记录：提升 = 同一 `questionId` 改 `target_kind` 并在主会话追加一行（一条问题一条答案，审计在一处）；
     转发 = 关掉 agent 问题、另建一张新卡（两条记录，plan 频道那张显示 dismissed）。两者都要在主会话新增一行，
     差别只在身份与审计；既然 PlanSession 本来就能问人，就不需要这两条路。
3. **异步、不阻塞；不设数量上限与定时器**；防环靠结构（单向边、终态只能转换一次、拒答后同问题不可重问、计划终态清理）。
4. **结论回写到计划文档末尾**（`plan.body_markdown`）：host 在问答结束时自动追加，PlanSession 也可手动追加。

## 9. 实现与本文的出入

- **准入不走 `gate()`**：触发器由 `ask_agent_question` 直接入队（见 §4.3 第 2 步）。原稿写的是"在 `gate()` 放行"，
  那样任何带该 meta 的外部触发器都能绕过 Policy 规则，所以改成了直接入队。
- **Router 的 `route` 只接受 `direct`**：会话引擎与 `runEval` 双重保证 agent 问题不会变成工单。
- **Router 回合结束即结算**：`runEval` 在回合后检查问题是否仍 pending，是则记为拒答（"Router 未作答"）；回合失败由 `failEval` 拒答。
- **决策记录不加 `updated_at`**：避免一次问答把计划顶到活动计划条的最前面。

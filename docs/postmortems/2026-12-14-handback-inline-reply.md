# 2026-12-14 回执卡答复要在主会话、工单面板、主会话之间来回跳转；改为卡片内联答复

> 后续（2026-12-15）：本记录描述的 handback `options` 与卡片内联答复已被 `ask_user_question` + `InlineQuestionCard`
> 取代并移除（提交 `c6925a4`），本文仅作历史保留；现行规则见 `docs/postmortems/README.md`。

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

用户截图：主会话里 `PlanOrchestrator` 对 `T-4ba52195` 的 handback 回执卡列出了 A / B / C 三种处置，
但卡片上只有「去处理」。答复路径是：点「去处理」→ 右侧工单面板打开 → 再回到主会话 → 在输入框里打字；
hover 才出现的引用按钮同样需要打字。用户要求直接在卡片上点 A / B / C。

## Root cause

1. handback 的后续属于主会话 Router（`src/hub/session/engine.ts` 硬拒 attach 回 `handbackFrom` 工单），
   但卡片上唯一的动作 `InlineTaskCard._openTicket` 只是打开工单面板；而工单面板的 composer 回复的是工单
   （role session），不是 Router——所以「去处理」之后也没有一个地方能答复。
2. A / B / C 是 Role 写在 handback `reason` 里的自由文本，不是结构化数据，无法可靠地从 Markdown 里解析成按钮。
3. 结果是「答复」这个动作在卡片上根本不存在，只能靠导航绕回主会话输入框。

## Fix

- `handback` 工具新增可选 `options: [{ key, label }]`（schema：最多 5 个，`key` ≤ 16、`label` ≤ 40 字符）；
  `roleEngine.handback` 归一化（trim / 丢空 key / 首键优先），随主会话回执卡 `taskCard.options` 落库，不写 journal。
  Plan 步骤工单没有主会话卡片，带 `options` 的 handback 在工具边界明确报错而不是静默丢弃。
- GUI `InlineTaskCard` 在主会话表面（显式 `enableQuickReply`，默认 `false`）渲染选项按钮 + 内联 `FTextField`；
  点击 / 回车 = `MainSessionAskSubmitted(replyToId = 卡片 conversation id)`，即在主会话 composer 里引用该卡打字走的
  同一条 `instruct`；主会话里出现引用该卡的 person 行后整块隐藏；发送中禁用，失败保留已输入的文字。
- **放弃的方案**：在卡片里嵌入共享 `WorkbenchComposer`。理由：它带跨会话草稿、焦点、`@` 提及等共享状态，
  每张卡片一个实例会互相抢焦点且体积过大，而卡片只需要「一句话答复」。这与 `clients/gui/AGENTS.md`
  「对话交互统一」规则有出入，例外已写进该规则。
- 回归测试：
  - `test/hub/roles.test.ts` — *handback options land on the main-session task card as one-tap choices*
    （修复前 `taskCard.options` 为 `undefined`）；*handback options survive the client conversation API, and an inline
    answer quotes the card there*（选项经会话 API 水合仍在；答复以 `replyToId` = 卡片 id 落进主会话——GUI 隐藏内联控件所依赖的契约）。
  - `test/hub/plans.test.ts` — *a handback from a Plan step rejects quick-reply options instead of dropping them*（去掉守卫即红）。
  - `clients/gui/test/plans_test.dart` — *handback card answers inline: option buttons and free-text reply quote the card*
    （选项点击、自由文本、失败保留、加载时已答复）。
  - `clients/gui/test/core_and_transport_test.dart` — `TaskCardMeta` 解析 `options`（trim / 去空 / 去重）。

## Related paths checked

- 工单详情 / 计划频道也复用 `ConversationBubble`，但那里的条目不带 `taskCard`；内联控件仍用显式 `enableQuickReply`
  限定在主会话的两个渲染点，避免将来复用时把 Router 答复带进工单面板（发送会触发 `RouterModeEntered`，把用户从工单面板切走）。
- `RouterHistoryCard` 只渲染一轮里最后一条 role 的卡片，`quoteTarget.conversationId` 正是该条 id，内联答复引用的是卡片自身。
- 选项的数量与长度只在工具 schema 限制；引擎与 Dart 解析不再设上限（Dart 侧按 key 去重，避免重复的 `Wrap` 子 key）。
- `deliverable` / `endTicket` 与 `options` 的组合走同一条附加字段路径，无专门用例（范围外）。

## Rules adopted

- 回执（handback）的后续答复属于主会话 Router：只能在主会话卡片上以内联控件答复（带 `replyToId` 的 `instruct`），
  不得回给来源工单的 role session；内联控件只在主会话表面出现，并在主会话出现引用该卡的 person 行后消失。
- A / B / C 这类离散选项必须由 Role 在工具边界结构化传入（`handback.options`），不得从 `reason` 的自由文本里解析。
- 卡片上的内联答复用独立的轻量输入框（Forui `FTextField`），不嵌入共享 `WorkbenchComposer`。
- 屏幕上留着进行中的 spinner（working 工单、发送中的 ask）时，widget 测试用有界 `pump` 收尾，不用 `pumpAndSettle`。

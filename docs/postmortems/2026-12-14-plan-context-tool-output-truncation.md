# 2026-12-14 plan_context 工具输出被截断，PlanSession 看不到刚发的人类消息正文

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

用户在 `plan:6`（`t-f6f246c7-continuation-leak-fix`）频道发「帮我整理这个 bug 对debug/DB包/发布包的影响。」，
`PlanOrchestrator` 回复：

> 收到你的新消息；上下文截断导致未看到正文。请再发一句，或我先按「当前进度」回报。

用户重发一遍才得到答案。会话库 `~/.superagent/hub.db-session-plans/plan_sess_6b376262-a9b/session.sqlite` 里的证据：

- entry 296（11:50:44）= `human_message` 卡片，只有 `messageId: 861` 等元数据，没有正文（按设计如此）；
- entry 299 → 301：调用 `plan_context`，结果 43,027 字符 / 51,177 字节，结尾带
  `<harness>[warn] Output truncated to its beginning: 124 lines, 9874 bytes dropped</harness>`；
- entry 309 → 311：重试一次，同样截断（丢 10,161 字节）——确定性失败；
- 模型自述：*"The plan_context keeps truncating the recent conversation and I can't see message 861's text."* /
  *"The tool truncates from the beginning, so the end containing message 861 is missing."*，随后用 14 轮 `bash`
  直接查 `hub.db`（entry 367，13,446 字节）才取回正文；
- 同一会话更早的 entry 265（11:35:35）也已被截断 → 复发型缺陷；
- 会话内**没有** compaction entry（193 条 entries，cacheRead 153–187k tokens）→ 不是模型上下文压缩。

## Root cause

1. 卡片按设计只带 IDs，正文必须经 `plan_context` 读取（`docs/PLAN_ORCHESTRATOR_DESIGN.md` §7.1）；
2. `plan_context` 一次性返回整个快照，顺序为 `plan`（含 `artifacts` 18.7KB、`timeline` 19.6KB、`tasks` 5.2KB、
   `steps` 3.2KB、`bodyMarkdown` 2.0KB、`roleDetails` 1.4KB）→ … → `recentConversation` → `childTickets`；
3. `recentConversation` 取最新 30 条后 `reverse()` 成 id 升序（`hub/clients/gui-source.ts` `readConversationPage`），
   **最新消息在数组末尾**，且 `childTickets` 排在更后面；
4. pi-durable 对工具输出按 `maxBytes = 50KB` / `maxLines = 2000`、`retain: 'head'` 截断
   （`node_modules/@earendil-works/pi-durable/dist/truncate.js`、`dist/harness/tool.js` 的 `outputLimits`），
   保留开头、丢弃尾部，只留一行 warn。

于是「本轮卡片指向的那条最新消息」恰好落在被砍掉的尾部：22 条会话只保住最旧 17 条（止于 id 853），
最新 14 条（含 861/863）与整个 `childTickets` 全部丢失。

现有测试为什么没抓到：`test/hub/plan-sessions.test.ts` 只断言 `plan_context` **内容存在**
（`recentConversation.at(-1)`、`origin` / `stepKey`），没有任何用例测量「内容在工具输出上限内的**位置**」，
所以载荷再大也照样绿。

## Fix

`src/hub/plan-sessions.ts`：

- 载荷顺序改为 `trigger` → `recentConversation` → `childTickets` → 精简 `plan` → 其余元数据；
- 精简 `plan`：去掉 `artifacts` / `timeline` / `roleDetails`（UI 导向，正文可经 `read_report` / `inspect_task` 获取）；
- 限量而非重排：`recentConversation` 取最近 12 条、仍按 id 升序（末尾=最新的语义不变），
  每条正文截断 240 字符并带 `chars` / `truncated`；
- 新增 `trigger`：引擎在 `sessionStarted` 记录本轮卡片、`sessionEnded` / `sessionFailed` 清除，
  `plan_context` 据此返回该卡片，`human_message` 卡片附带该消息全文（`trigger.message.text`，走受控读路径，
  卡片本身仍不含正文）。

`src/hub/session/plan-tools.ts`：提示词与工具描述同步说明 `trigger`、窗口上限与 `truncated` 的读法。

回归测试（`test/hub/plan-sessions.test.ts`）：
`plan_context keeps the waking human message inside the harness 50KB tool-output bound, points at it explicitly, and caps the conversation window`
—— 用 80KB 计划正文 + 15 条超长会话消息，断言唤醒消息在序列化载荷中的起始字节 < 50KB、`trigger.message.text` 等于原文、
键顺序、窗口 12 条且 id 升序、每条正文 ≤ 241 字符、`plan` 不含 `artifacts` / `timeline` / `roleDetails`。
修复前失败（`started at 177253 bytes`），修复后通过；`npm run typecheck` 与 `npm test`（390 passed）均绿。

## Related paths checked

- Global Router 的 `buildRecentConversation`（`src/hub/session/engine.ts`）已是「DESC 取 20 → 每条 240 字符 →
  最多 6 条 → `reverse()` 回 id 升序」并配 `read_message` 读全文，本次 PlanSession 改动与其语义一致，未改。
- `read_report` / `inspect_task` 同样受 50KB 上限约束，但报告正文以结论开头、head 截断可接受；
  若将来出现超长报告被截断，需要单独处理（本次未改，列为范围外）。
- 卡片内嵌图片走 `planCardInput` 的 image content，不经工具输出上限，未受影响。

## Rules adopted

- 工具输出会被 harness 截断为前 50KB / 2000 行（`retain: 'head'`）时，必须把「本轮卡片指向的内容」放在载荷最前并把体积压到上限之下，
  不得让最新条目落在大快照的尾部；`plan_context` 固定为 `trigger` → `recentConversation`（最近 12 条、id 升序、正文截断带 `chars`/`truncated`）
  → `childTickets` → 精简 `plan`（不含 `artifacts` / `timeline` / `roleDetails`）。
- 测试一个受上限约束的量时，要测这个量本身（内容在上限内的位置），而不是只测「内容存在」。

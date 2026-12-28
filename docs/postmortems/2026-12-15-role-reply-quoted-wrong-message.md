# 2026-12-15 主会话里角色回复引用了别的工单的提问

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

用户截图：主会话里工单 `T-7f5a59bd` 的任务卡（灵动岛排查）上方引用了
「@plan_orchestrator 帮我排查 ios 发现页文字对齐问题…」，而这条消息属于**另一张工单** `T-b1566223`。

真实库 `~/.superagent/hub.db` 的证据：

- `1066`（截图那张卡，`T-7f5a59bd`）真正回答的是 `1064`「不是查内部缺陷，看看外部有没有反馈过类似问题」，
  而 `1064` 的 `to` 是 `T-7f5a59bd`（从工单详情面板发出），按 `to = main` 拉取时**不在主会话流里**。
- 客户端 `originPersonForRole` 往前找最近的 person 消息，于是抓到了 `1059`（`T-b1566223` 的提问）。
- 用同一算法跑客户端真实流（`to IS NULL OR to = 'main'`）里全部 role 转发行：**7 条可判定条目全部错配，0 条正确**。

## Root cause

1. 引用是客户端**猜**的：`originPersonForRole` 往前扫描最近的 person 行，只在双方 `ticketId` 都非空且不等时才跳过。
   两张工单交错时，最近的 person 行属于另一张工单。
2. 被回答的提问可能根本不在主会话流里：工单面板发出的回复 `to = <ticketId>`，被 `to = main` 过滤掉。
3. `person` 行入库时 `ticketId` 可能为空（`intake.ts`），由 `eval` 之后 `attachPersonTicketId` 补写；
   客户端按游标增量追加，不会回填已缓存的行，跳过条件因此失效。重启后重读仍错配（只是换成另一条错的消息）。
4. 现有测试 `pairs concurrent interleaved asks and follow-ups without cross-quoting` 断言的是猜测结果，
   交错时恰好猜对，因此没有拦住。

## Fix

- **hub**：`ConversationOriginMeta` 新增 `answersTo`（`{ id, author, preview }`）；新增
  `personMessageAnswered(db, ticketId)`，从工单的 mandate trigger 与全部带 trigger 的 `input` 行解析出
  **最新的 person 会话行**（带 author/preview 快照，目标行不在 `to = main` 流里也能显示）。
  `appendRoleOutcomeConversation` 的每个写入点、role 的 `ask_user_question` 卡片、以及 relay 投递的
  `emitMainTaskCardForReport` 都写入该字段；三处都在 `appendConversation` **之前**解析，
  所以一条回复永远不会引用之后才到达的 person 消息。
- **GUI**：`ConversationOriginMeta` 解析 `answersTo`；`buildRouterTimelinePlan` 的 role 引用改为**只读**该字段，
  不再扫描猜测；没有 `answersTo` 的条目不显示引用块。
- **判定口径**：必须是「该工单**全部** person 输入」而非「仅已送达」——`1069` 的「结束掉吧」输入尚未派给 worker，
  但角色本轮确实看到了它；用「仅已送达」会指回 `1064`。用真实数据复核：14 条从错配变正确，16 条本就正确，0 条变错。
- **回归测试**：
  - `test/hub/roles.test.ts` — *a forwarded role reply records the person message it answers, even when two tickets interleave*：
    两张工单交错时，A 的追问回复必须指向 A 的追问而非 B 的提问，且任何回复都不得引用晚于它的消息。
    修复前失败（`answersTo` 为 `undefined`）。
  - `clients/gui/test/shell_helpers_test.dart` — *a role reply quotes the person message the hub says it answers, never a guessed one*
    与 *a role reply with no hub-recorded answer shows no quote*。修复前失败。
  - 既有守卫 `widget_test.dart` 的两条用例按新契约补了夹具 `answersTo`，**断言未改动**。
- **验证**：`npm run typecheck`、`npm test`（407 通过）、`flutter analyze`（无问题）、`flutter test`（361 通过）。

## Related paths checked

- 历史行（本次修复前写入的条目）没有 `answersTo`，按「宁可没有也不猜」不再显示引用块。
- 计划编排工单（`T-af88997a`、`T-8d2e0392` 等）本身没有 person 消息可引，同样不显示引用。
- `originPersonForRole` 仍被 `turnRoleItemsForHistoryEntry`、`claimedRoleForPerson`、`shouldDefaultFork` 用于
  回合归属与 Fork 默认值（不是引用展示），未改动。
- 工单详情视图（`ticket_conversation_view.dart`）用自己的 input 序号规则显示引用，未改动。
- Router 批量汇总卡（`session/engine.ts`）不涉及单条引用，未改动。
- 计划级卡片（`plans.ts` / `plan-sessions.ts` 写的 `to = main` 行）没有 `ticketId`，没有可解析的工单输入链，
  按「宁可没有」不显示引用。

## Rules adopted

- 主会话里角色回复引用哪条 person 消息，由 Hub 写入的 `originMeta.answersTo` 决定；客户端不再从相邻行推断。
- 客户端拿不到权威链接时**不显示引用**，不退回猜测——错误的引用比没有引用更糟。
- 引用目标可能不在本频道流里（如工单面板发出的 `to = <ticketId>` 消息），Hub 写入时必须带 author/preview 快照。

# 2026-12-15 主会话里同一计划的历史卡片都显示当前状态，看起来像三张一样的卡

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

用户截图：主会话里「控件库 oncall 能力接入」出现三张卡——18:39 的提交审批卡、19:19 的 host 验收通知、
19:20 的 PlanSession 收尾通知——三张都显示「待验收」和「验收通过」。

真实库 `~/.superagent/hub.db` 的证据（`conversation` 表里 `to = 'main'` 且带 `planCard`/`planNotice` 的行）：
7 个计划里 6 个在主会话有多张计划卡（计划 1 有 44 张，计划 6 有 12 张），计划 5 和计划 7 与截图同为
「提交卡 → host 验收通知 → PlanSession 收尾通知」三连。

## Root cause

1. 计划的每个生命周期事件各有一个写端往主会话写一行带卡片的行：`submitPlan`（`planCard`）、
   `notePlanStatus` 进入 `pending_acceptance`（`planNotice`）、PlanSession `notify(main)`（`planNotice`）、
   `completePlanForAcceptance`、`requestPlanReapproval`（`planCard`）。
2. 水合层 `hydrateConversationRows`（`src/hub/clients/gui-source.ts`）和 GUI 的
   `InlinePlanCard._findLivePlan` / `InlinePlanNoticeCard` 都把**当前**计划的状态、计数和按钮盖到每一张历史卡上，
   所以 18:39 的「提交审批」卡（库里存的是 `pending_review`）也显示「待验收 + 验收通过」。
3. 现有测试只断言「水合后状态是实时的」（`conversation API hydrates planCard with live plan status and deleted flag`），
   没有任何用例断言历史卡不应携带当前操作。

## Fix

- **hub**：`hydrateConversationRows` 在覆盖前把写入时的状态/版本/步骤数（`planCard`）与状态/计数（`planNotice`）
  保留到新增的 `emitted` 快照字段；`status` 等实时字段语义不变。
- **GUI**：两个模型解析 `emitted`；`buildRouterTimelinePlan` 按 planId 找最新一张卡片（只统计实际渲染的行：
  可见会话行 + 每个 router-history 回合的最后一条 role 行），其余标记 `isSupersededPlanCard`；
  两张卡片组件在 superseded 时改用 `emitted` 状态、去掉全部按钮、徽标改 outline、标题弱化、元信息加「· 历史」；
  「待我处理」过滤不再把 superseded 卡算进去。
- **没有改写端**。用户明确否决了「把 PlanSession 的收尾总结并入已有验收通知行」：
  (1) 较晚产生的内容会出现在较早的位置，中间有消息时回答会落在问题上面；
  (2) GUI 按游标只拉更新的行（`main_session_bloc.dart` 的 `after: conversationCursor`），改写旧行不会被重新拉到。
- **回归测试**：
  - `test/hub/plans.test.ts` — planCard 的 `emitted` 在计划状态变化后保持不变（扩展既有用例）；
    新增 *conversation API keeps a plan notice's emitted status and counts while status follows the live plan*。
    修复前失败（`emitted` 为 `undefined`）。
  - `clients/gui/test/plans_test.dart` — *only the newest plan card per plan stays live; earlier cards render as history without actions*：
    只有最新一张有验收按钮，旧卡显示当时状态与「历史」，「待我处理」只剩最新一张。修复前失败。
    既有的 pivot-reapproval 用例按新行为改了断言（PlanCard 被更新的重审通知取代后不再有批准按钮）。
  - `clients/gui/test/shell_helpers_test.dart` — router-history 回合里的旧卡标记为 superseded。
- **验证**：`npm run typecheck`、`npm test`（398 通过）、`flutter analyze`、`flutter test`（349 通过）；
  独立审查（Codex，只读）无阻塞。

## Related paths checked

- 计划频道 / 工单详情也复用 `ConversationBubble`，但计划卡片行只写主会话；`planCardSuperseded` 默认 `false`，这些视图行为不变。
- `_entryNeedsAttention` 对 router-history 回合从不考虑计划卡（既有问题，不在本次范围）：
  最新一张卡若落在 history 回合里，「待我处理」不会显示它，除非其工单需要人处理。
- router-history 路径的组件接线（`RouterHistoryCard` → `RouterHistoryReplyBubble` → 卡片）只有 builder 层测试覆盖，
  接线本身靠独立审查确认。
- 写端去重（同一验收事件只发一张卡）未做，用户选择只做「旧卡冻结」。
- 计数冻结在 hub 用例里没有被单独证明（发出时与验收后都是 1/1），只证明了状态冻结。

## Rules adopted

- 主会话里同一计划同一时刻只有最新一张卡片是「活」的（实时状态 + 操作按钮）；旧卡显示写入时的状态、无按钮、标「历史」，
  「待我处理」不计入。
- 水合层覆盖历史行的状态时，必须同时保留写入时的快照（`emitted`），否则历史卡无法与当前卡区分。
- 不要通过改写旧的会话行来去重：内容会错位到较早的位置，且按游标分页的客户端不会重新拉到旧行。

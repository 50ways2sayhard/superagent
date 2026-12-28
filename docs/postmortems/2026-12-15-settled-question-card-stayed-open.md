# 2026-12-15 已结算的提问卡关不掉，点任何选项都报 already dismissed

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

用户截图：工单 `T-7f5a59bd`（PlanOrchestrator）已结案，主会话里那张「本单下一步？」提问卡仍然显示
「待答复」徽章、三个可点选项和输入框；点选项或发送都只得到红色英文报错
`question Q-92edc40a is already dismissed`，卡片没有任何可以关掉它的入口。

真实库 `~/.superagent/hub.db` 的证据：

| 时间 | 记录 |
| --- | --- |
| 16:23:41.283 | `user_question` `Q-92edc40a`（`caller_kind=role`、`ticket_id=T-7f5a59bd`、`status=pending`）；`conversation` 行 1067 带 `questionCard`、`status: waiting` |
| 16:24:07.575 | `user_question.status → dismissed`、`answered_at` 写入（`answered_by` 为空）；`conversation` 行 1068：人回「结束掉吧」 |
| 16:24:12.899 | `conversation` 行 1069：工单结案回报；`ticket.ended`（`reason: ready`） |

也就是说服务端**早已**把这张卡结算掉了，卡片在 GUI 里显示「待答复」是客户端缓存陈旧，而不是状态没落库。

## Root cause

1. **主会话从不重读已加载的会话行**。`MainSessionBloc` 只用游标拉增量
   （`conversation(after: cursor)`），而 `readConversationPage` 的 `after` 分支只返回 `id > after` 的行。
   Hub 侧 `hydrateQuestionCard`（`src/hub/clients/gui-source.ts`）会把每张卡的状态从 `user_question`
   实时水合出来，但那只对**重新拉到的行**生效；已加载的那一行永远不会被再次读取。
2. **结算发生在客户端自己的动作之外**。`dismissPendingQuestionsForTicket`（人工回复、工单结束/归档、
   新问题取代旧问题）把 `status` 置为 `dismissed` 并推送 `hub.changed { kind: 'question' }`，
   但 `MainSessionBloc` 没有订阅 `hub.changed`——`TicketBoardCubit`、`PlansBloc`、`GovernanceBloc`
   都订阅了，唯独拥有主会话缓存的它没有，于是推送到了客户端也没有消费者
   （与 [2026-12-15 派单后看不到进行中](2026-12-15-role-ticket-invisible-until-ended.md) 同一类缺陷）。
3. **卡片没有「关闭」入口**。`InlineQuestionCard` 只实现了 `answerQuestion`，`dismissQuestion`
   在传输层（`SuperAgentTransport.dismissQuestion` → `POST /api/v1/questions/dismiss`）与服务端
   （`dismissUserQuestion`）早已存在，GUI 从来没有调用它——一张人不想答的卡只能等工单结束。
4. **测试缺口**：`InlineQuestionCard` 的用例只覆盖「pending → answered」，没有任何用例断言
   「服务端在客户端之外结算后，卡片会跟着变」或「人可以主动关掉一张卡」；`MainSessionBloc` 的
   用例也只断言游标分页，没有任何用例断言 `hub.changed` 会刷新已加载的行。

## Fix

- **GUI**（`clients/gui/lib/features/main_session/main_session_bloc.dart`）：`MainSessionBloc` 在
  `ConnectionFollower.onSync` 里绑定 `client.hubChanges`，收到 `kind: 'question'` 的推送即发
  `MainSessionQuestionRefreshRequested`；处理器按 `questionId` 找到本地那张卡所在的会话行，用
  `before: 行 id + 1` + `limit: 1` 重读**这一行**（窗口不依赖游标，也不依赖已加载行数），
  **按会话 id 合并**——只有 Hub 重新发来的行会变，已加载的行不会丢、不会乱序，游标与更早的分页不动。
  推送带 `to: plan:<id>` 时跳过（`PlansBloc` 已经对该通道做整段重读）；推送带 `questionId`
  而本地没有这张卡时跳过，不为别的通道发请求。合并时**拒绝把已结算的卡写回 `pending`**
  （在本客户端作答之前序列化的重读仍会报 `pending`，不得覆盖已结算的行）。断连时解绑、`close()` 时解绑。
- **GUI**（`clients/gui/lib/features/shell/widgets/workbench/inline_question_card.dart`）：待人答复的
  卡片右上角新增「关闭」按钮（走 `client.dismissQuestion`，就地结算成「该提问已关闭」，不发 `person` 气泡）；
  回答或关闭撞上 409（服务端已结算）时不再把 Hub 的英文原文甩给用户，而是提示
  「该提问已在服务端结算，正在刷新状态…」并让拥有该行的 bloc 重读这张卡。
- **服务端语义不变**：`dismissUserQuestion` / `dismissPendingQuestionsForTicket` 早已正确，无需改动。

## Regression tests

- `clients/gui/test/blocs_test.dart` — *MainSessionBloc re-reads a loaded question card when the Hub
  settles it and pushes a question change*：连上后行 2 的卡是 `pending`；Hub 侧把该行水合成
  `dismissed` 并推送 `hub.changed(question, Q-stale, to: main)` 后，客户端该行必须变成 `dismissed`，
  且已加载的 id 序列保持 `[1, 2]`；随后推送一张本地没有的 `Q-elsewhere` 不得触发任何请求。
  修复前 5s 超时（把订阅关掉即红）。
- `clients/gui/test/plans_test.dart` — *a question card the person no longer wants can be dismissed,
  and an already-settled card refreshes instead of showing the raw Hub error*：点「关闭」调用
  `questions/dismiss`、卡片就地变成「该提问已关闭」、选项消失、不发 `instruct`；对一张服务端已结算
  的卡（`dismissQuestion` 抛 409）不得显示 Hub 原文，客户端按行 id 重读（`conversation:before=43:limit=1`）
  后该卡片必须渲染为「该提问已关闭」且选项消失。去掉 `_requestRefresh` 即红。
- `clients/gui/test/blocs_test.dart` — *MainSessionBloc never lets a stale re-read put a settled
  question card back to pending*：本地已 `answered` 的卡，Hub 侧重读仍报 `pending` 时，客户端不得回写
  （答案与状态保持 `answered`）。去掉 `_unsettlesQuestion` 即红。

## Related paths checked

- `PlansBloc` 早已订阅 `hub.changed` 的 `question` 并整段重读计划通道（`PlanConversationRequested(reset: true)`），
  所以计划通道里的卡本来就会跟着结算变；本次只补主会话通道，不重复处理。
- `TicketBoardCubit` 对携带 `ticketId` 的推送会重拉列表，与本次无交集。
- WebSocket 断线期间错过的结算不在本次范围内：重连后不会补推已发生的 `hub.changed`，
  届时用户仍可用卡片上的「关闭」按钮自行结算（409 会触发一次重读）。
- 服务端 `dismissUserQuestion` 未校验 `target_kind`，即人可以关掉一张 Router 作答的问题；
  GUI 只对 `targetKind == 'human'` 的卡显示「关闭」，因此不会走到这条路径，服务端语义留待需要时单独收紧。
- `questions/answer` 与 `questions/dismiss` 在 409 时服务端其实**带回了已结算的卡片**
  （`res.question`），但路由层 `if (!res.ok) return fail(res.status, res.error)` 把它丢掉了，
  客户端只能重读。若将来要让 409 直接就地结算，改的是路由层这一处，客户端无需再发第二次请求。

## Rules adopted

- 客户端缓存的某类行会被**客户端自己动作之外**的服务端写入改变时，拥有该缓存的 state holder 必须订阅
  `hub.changed` 并按行 id 重读；只靠游标增量（`after: cursor`）拉取，已加载的行永远不会反映状态变化。
- 一条已存在的服务端能力（这里是 `questions/dismiss`）如果对应的人可以合理需要的动作，GUI 必须有入口；
  只有服务端实现而没有客户端入口，等于功能不存在。

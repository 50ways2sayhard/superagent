# 2026-12-15 派单后在右侧工作区看不到「进行中」，直到任务结束才收到结单消息

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

用户截图：13:56 主会话回复「开一张 `@plan_orchestrator` 工单：对照 iOS 灵动岛…先只读排查建议」，
但右侧工作区「任务」里没有出现任何「进行中」条目；直到 14:02 才出现一张「来自任务 · PlanOrchestrator · T-7f5a59bd…
已结束」的转报卡片。也就是说，用户看到的唯一痕迹就是结单。

真实库 `~/.superagent/hub.db` 的证据：

| 时间 | 记录 |
| --- | --- |
| 13:56:11.964 | `conversation` 行 1037：Router `direct` 气泡（尚无工单） |
| 13:56:24.240 | `journal`：`ticket.created` + `role.dispatched` + `ticket.phase_changed → working`（T-7f5a59bd） |
| 14:00:05.570 | `assignment.created` / `role.spawned`（角色会话启动，阶段 `working/queued → working`） |
| 14:02:11.568 | `ticket.ended`（`ready`） |
| 14:02:27.651 | `conversation` 行 1038：唯一一条 `role → main` 转发（截图 2） |

13:56:24 到 14:02:27 之间，主会话 `conversation` 里**没有任何新行**：角色工单只在结束时才向主会话回报。
而 `tickets` 表里这段时间它的 `phase` 一直是 `working` / `working/queued`（`phaseOf` 也是实时算的），
所以问题不在服务端状态，而在 GUI 没有重新拉列表。

## Root cause

1. **GUI 的工单列表只在主会话前进时才刷新**。`MainSessionBloc._onPolled`
   （`clients/gui/lib/features/main_session/main_session_bloc.dart`）里
   `if (conversationAdvanced) { polledTickets = await active.tickets(); }` —— 这个门控是 09d6f40
   为省请求加的性能优化，前提假设是「UI 关心的工单一定被某个会话行或 router-history 回合引用」。
   Router 派单给角色恰恰打破这个假设：主会话里该工单在结单前没有任何行，于是 3 秒一次的轮询永远不会发现它。
2. **`TicketBoardCubit` 没有订阅 `hub.changed`**。Hub 侧其实早已把每条 journal（含 `ticket.created`、
   `ticket.phase_changed`、`role.dispatched`）连同 `ticketId` 作为 `hub.changed` 帧推给所有客户端
   （`src/hub/engine/journal.ts`，f197d21「WS hub.changed push」），另有若干显式 `kind: 'ticket'` 站点
   （`orchestration.ts` 派单、stop/archive、questions）。但治理、计划两个 state holder 都订阅了，
   唯独拥有工单列表缓存的 `TicketBoardCubit` 没订阅，推送到了客户端也没有消费者。
3. **测试缺口**：`TicketBoardCubit` 的用例都是先由 `MainSessionBloc` 的 connect sync / ask / poll 拉一次列表，
   再断言内容；没有任何用例断言「没有新会话行时，仅凭推送也要把新工单纳入列表」。所以这条门控的假设
   从来没被检验过。

## Fix

- **GUI**（`clients/gui/lib/features/tickets/ticket_board_cubit.dart`）：`TicketBoardCubit` 在
  `ConnectionFollower.onSync` 里绑定 `client.hubChanges`，订阅一旦收到**带 `ticketId`** 的 `hub.changed`
  就静默重拉列表（journal 推送与显式 `kind: 'ticket'` 都满足），但排除 `ticket.activity` 与
  `conversation` 这两个高频且不改变列表行的 kind；一次 in-flight + 最多一次 follow-up 合并一波
  （单次 run 会 journal 多条）。断开时解绑并推进 `_pushEpoch`，让已在途的响应作废；重连时按 transport
  实例重新绑定。
- **GUI**（`clients/gui/lib/features/main_session/main_session_bloc.dart`）：工单列表新增整表写入版本号
  （`listVersion`），轮询把「基于旧快照派生的列表」写回时传 `ifVersion:`，若期间已有整表写入（推送刷新、
  其它加载器）就跳过——避免推送刚补上的新工单被旧快照盖掉；单行 `patchPhase` 不推进版本号，不会造成
  轮询自相残杀。
- **Hub 推送本身不用改**。第一版改动在 `notePhase` 里补发 `kind: 'ticket'`，随后发现 `journal()` 已经推了
  `ticket.phase_changed`/`ticket.created`（带 `ticketId`），属于重复推送，已撤回。
- **主会话可见性**（`src/hub/roles.ts` 的 `announceDispatch`）：派单瞬间补一条带 `ticketId` 的系统卡片，
  让中心区与任何跟随会话的客户端从第一秒就能看到这条工单在跑；同时（`reportFileLinks`）把角色汇报里
  真实存在的交付物路径转成 `open_file` 芯片，点击直接在右侧文件浏览器打开。

## Regression tests

- `clients/gui/test/blocs_test.dart` — *TicketBoardCubit picks up a ticket the Hub pushes while the main
  conversation stays silent*：连上后只有 `T-102` 在「进行中」，模拟 Hub 推送 `hub.changed`
  (`kind: ticket.created`, `ticketId: T-201`) 后，`T-201` 必须在进行中列表里；不带 `ticketId` 的
  `roles` 事件与 `ticket.activity`/`conversation` 都不得触发额外拉取。修复前 5s 超时（列表始终只有初始 3 张）。
  另两条：*ignores a full list a poll derived from an older snapshot*（旧版本快照不得盖掉推送刷新，
  当前版本可以）、*stops following hub.changed while disconnected and rebinds on reconnect*。
- `test/hub/client-api.test.ts` — *a role ticket dispatched by the Router pushes ticket-scoped hub.changed
  while it is still in flight*：角色卡被扣住（不回报），断言工单处于 `working*` 且已有带 `ticketId` 的
  `hub.changed`，同时主会话没有该工单的会话行——把客户端依赖的推送契约钉住。
- `test/hub/client-api.test.ts` — 派单测试同时断言主会话里出现 `taskCard.event === 'dispatched'`、
  带 `ticketId`、`phase` 以 `working` 开头的卡片：没有 `announceDispatch` 时这条断言失败。
- `test/hub/roles.test.ts` — *a role report that names an existing workspace file attaches open_file chips
  to the forwarded card*：汇报里写 `` `plans/T-1-diag.md` ``（存在）与 `` `plans/absent.md` ``（不存在）时，
  只为前者生成一个 `open_file` 芯片，`payload.path` 为项目根下的绝对路径（把 `MAX_REPORT_FILE_LINKS` 临时置 0
  即变红）。

## Related paths checked

- 看板（`board_stage`）、计划详情、右侧「任务」tab 都读同一个 `TicketBoardCubit`，本次一到修复全部生效。
- 角色派单后的 6 分钟耗时已核实**不是**启动卡顿（早先判断有误）：`assignment` 表只记录角色内 `spawn` 出来的 worker，
  所以「派单 → 第一条 assignment」的空档看着像 3.7 分钟。真实分布是：派单 13:56:24 → 角色首条 activity 13:56:39
  （**14.8s** 启动+首 token）→ 调查 191s → 14:00:05 角色 `spawn` 只读 scout（引擎要求先有 worker 回报）→
  scout 102s → 编排 24s → 14:02:12 交给主会话 relay → 主会话 15.6s 内 `deliver`。与本次可见性缺陷无关。
- 主会话里原本也没有「已派单、进行中」的实时卡片：`pollConversationWorkingTickets` 只跟随被会话行引用
  的工单，而 Router 的派单气泡不带 `ticketId`，所以中心区在结单前一直安静。现在 `enqueueRoleCard()` 在
  入队 `role_card` 的同时写一条系统派单卡片（`speaker: 'router'`、`origin: 'system'`、
  `taskCard(event: 'dispatched')`、带 `ticketId`，计划内工单写进 `plan:<id>` 通道），只发一次
  （`hub_state.dispatch_announced:<ticketId>` 去重）；GUI 侧不改：卡片照常读 `TicketBoardCubit` 的
  `live` 工单，所以派单瞬间就能看到进行中卡片、worker 与实时活动。角色回报后这张卡片会被
  `router_timeline_builder` 的「同工单已有角色气泡就隐藏 Router 气泡」规则让位给结果卡片。
- 角色汇报里的交付物路径（如 `` `plans/T-…-diag.md` ``）原先只是纯文本，用户得自己去文件浏览器里找。
  现在 `reportFileLinks()` 会把「落在工单工作区/项目根下、确实存在的文件」转成 `open_file` 芯片
  （`appendRoleOutcomeConversation` 与 relay meta 两处出口都带），点击即在右侧文件浏览器打开；不存在的
  路径不生成链接，模型文本也无法指向任意宿主机路径。
- 推送刷新每次重新拉全量列表；在 142 张工单的真实库上 `tickets()` 实测 **17.5 ms/次**（其中 `usage()`
  1.55ms，其余是每张工单 5 次左右的 `phaseOf` 查询），单次 run 约 18–30 次推送（已合并），可接受；若
  工单量级增大，应改为按 `ticketId` 的增量接口或加节流。

## Rules adopted

- 客户端缓存了 Hub 的某张表（列表）时，必须在拥有该缓存的 state holder 里订阅 `hub.changed`，并对任何
  携带该行 id 的事件刷新；用「另一个视图的轮询前进」当作变更信号，会让安静的服务端新建记录一直不可见。

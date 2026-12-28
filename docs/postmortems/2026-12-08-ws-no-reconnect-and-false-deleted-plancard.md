# 2026-12-08 WebSocket never reconnected after Hub restart & PlanCard falsely showed 已删除

- **Severity**: user-facing
- **Commits**: (pending user commit)

## What happened
After restarting the Hub while the macOS GUI remained open, a newly created plan (`Inbox 功能测试方案 3`, `@plan:inbox-test-plan-3`, `planId: 5`, `status: pending_review` in `~/.superagent/hub.db`) rendered in Main Session with badge **`已删除`** and no action buttons.

## Root cause
1. **No WebSocket reconnect after Hub restart**: `ConnectionBloc` only called `connectWebSocket()` once during initial connection (`connection_bloc.dart:897`). When the Hub restarted, `SuperAgentClient._resetWs()` cleared `_channel = null`, and neither `_onHealthCheckTicked` nor `_onRefreshed` ever reconnected the WebSocket. HTTP polling in `MainSessionBloc` kept working, so `conv 161` (`planCard: planId 5`) arrived, while `PlansBloc` (which reloads on WebSocket `hub.changed` `kind: 'plan'`) stayed permanently stuck on its pre-restart plan list `[1, 2, 3, 4]`.
2. **False-positive `已删除` heuristic**: `_InlinePlanCard`, `_InlinePlanNoticeCard` (`conversation_bubble.dart`), and `_entryNeedsAttention` (`router_conversation_view.dart`) computed `isDeleted = card.deleted || (plansState.hasLoaded && live == null && card.planId > 0)`. Whenever `MainSessionBloc` received a brand-new `planCard` before `PlansBloc` refreshed (or while WS was down), `live == null` with `hasLoaded == true` falsely marked the live plan as `已删除`—even though the server already hydrates `card.deleted = true` from SQLite when a plan is genuinely missing.

## Fix
- **`clients/gui/lib/core/protocol/superagent_client.dart` & `clients/gui/lib/features/connect/connection_bloc.dart`**:
  - Exposed `isWebSocketConnected` and `connectWebSocket()` on `SuperAgentTransport` (and guarded `SuperAgentClient` with `_closed`).
  - In `ConnectionBloc._onHealthCheckTicked` and `_onRefreshed`, automatically reconnect the WebSocket when `!active.isWebSocketConnected` and trigger `ConnectionRefreshed()` (bumping `syncGeneration`) so `PlansBloc`, `GovernanceBloc`, and `TicketBoardCubit` catch up on any `hub.changed` events missed while WS was down.
- **`clients/gui/lib/features/plans/plans_bloc.dart`, `conversation_bubble.dart`, `router_conversation_view.dart`**:
  - Added `PlansState.deletedPlanIds` populated only on explicit `PlanDeleted` or when a previously loaded plan ID disappears from a full `includeArchived: true` list refresh; replaced `plansState.hasLoaded && live == null` with `plansState.deletedPlanIds.contains(planId)` across `_InlinePlanCard`, `_InlinePlanNoticeCard`, and `_entryNeedsAttention`.
  - Also triggered `PlansRequested()` when a `conversation` `hub.changed` event references an unknown non-deleted `planId`.
- **Regression test**: `clients/gui/test/plans_test.dart` verifies a newly arrived `PlanCardMeta` not yet in `PlansBloc` renders `待确认` (never `已删除`), `ConnectionHealthCheckTicked` reconnects a dropped WebSocket and bumps `syncGeneration`, and `PlanDeleted` records the ID in `deletedPlanIds`.

## Related paths checked
- `_InlinePlanCard` & `_InlinePlanNoticeCard` in `clients/gui/lib/features/shell/widgets/workbench/conversation_bubble.dart`
- `_entryNeedsAttention` in `clients/gui/lib/features/shell/widgets/workbench/router_conversation_view.dart`
- `ConnectionBloc._onRefreshed` & `_onHealthCheckTicked` in `clients/gui/lib/features/connect/connection_bloc.dart`

## Rules adopted
- Never infer `deleted` from `plansState.hasLoaded && live == null` on a `PlanCard`/`PlanNotice`; rely on server-hydrated `card.deleted` plus explicit `PlansState.deletedPlanIds`, and have `ConnectionBloc` auto-reconnect a dropped WebSocket + bump `syncGeneration` on health/refresh probes so fast Hub restarts never leave WS push permanently dead.

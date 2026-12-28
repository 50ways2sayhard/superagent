# 2026-12-18 Plan conversation footer stuck on "正在处理计划…" after a dropped `hub.changed` event

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

In Plan `@plan:t-0b47ac4f-drop-sdk-bypass` (Plan #10, `pending_acceptance`), the user asked three follow-up questions at `2026-12-18T10:02:29Z`. `PlanOrchestrator` answered at `10:03:13Z` (`conversation` id 1962), yet the conversation tab kept showing the bottom live footer — `正在调用工具…` with `plan_context` / `read` ×3 / `notify`, plus `PlanOrchestrator · 正在处理计划…` — indefinitely.

Hub-side state was already clean: `hub_state` had no `plan_session_active:*` row, no `plan_card` effect with `done = 0`, and `GET /api/v1/plans` returned `sessionActive: false` for Plan #10. `plan_session.started` was journaled at `10:02:30Z` and every `pi-durable` submission/task in `plan_sess_c7d22aa2-191/session.sqlite` was `done` / `terminal`.

## Root cause

1. `PlanConversationTab.build` computed `sessionWorking = plan.sessionActive || hasFreshTurnActivity` (`clients/gui/lib/features/plans/ui/plan_conversation_tab.dart`). The reply was already rendered, so `items.last.isPerson` was false and `hasFreshTurnActivity` was false — the footer was driven solely by the cached `plan.sessionActive`.
2. That cached flag lives in `PlansState.detail`, which was only refetched by a WS `hub.changed` event (`_PlanHubChanged` → `PlansRequested` + `PlanSelected`). `PlansBloc` built its `HubSyncCoordinator` with only `onSync` / `onReset` / `onChange` — no `onRefresh` and no `pollInterval` — so there was no fallback: one dropped `hub.changed` plan event left `sessionActive` stuck true for the rest of the app session, with no way to self-heal.
3. The hub itself was not at fault: `sessionEnded` (`src/hub/orchestration/plans/plan-sessions.ts`) has called `c.notifyChange?.({ kind: 'plan', planId })` since 2026-12-10, and the 12-17 hub build already carried it.
4. **Why existing tests missed it**: every `sessionActive` test in `clients/gui/test/plans_test.dart` seeded `sessionActive: true` and asserted the footer *was* shown; none covered the flag going stale after a missed event, and no test drove `PlansBloc` without a `hub.changed` event.

## Fix

- **`clients/gui/lib/features/plans/state/plans_bloc.dart`**: added an injectable `pollInterval` plus a `_PlansPolled` catch-up handler that refetches the open plan's `planDetail` and upserts it into `plans`/`detail` without touching loading flags or `deletedPlanIds` (silent on error, so it never raises a banner). The timer starts on `onSync`, stops on `onReset`, and is cancelled in `close()`.
- **`clients/gui/lib/app/app.dart` / `clients/gui/lib/main.dart`**: threaded `plansPollInterval` through `SuperAgentGuiApp` and wired production to `AppDefaults.defaultPollInterval`; tests keep it `null`.
- **Regression test**: `clients/gui/test/plans_test.dart` — `PlansBloc catch-up poll heals a stale sessionActive after a dropped hub.changed event`. It times out (fails) when `_startPoll` is disabled and passes with the poll wired.

## Related paths checked

- `MainSessionBloc` / `TicketDetailBloc`: already have an injectable `pollInterval` with start/stop on sync/reset and `close()` — the pattern `PlansBloc` now follows.
- `hasPendingPlanCardEffect` (`src/hub/repos/effects.ts`): the second input to `sessionActive`; a pending `plan_card` effect also counts as active, but Plan #10 had none pending.
- `_awaitingReplyAfterSend` and `_currentTurnPlanActivities` in `plan_conversation_tab.dart`: both already bounded by `_lastAskAt()` / `_lastReplyAt()`; only `plan.sessionActive` was unbounded.

## Rules adopted

- Any GUI state that is only refreshed by a WS `hub.changed` event and would otherwise stay wrong for the rest of the session must also have a catch-up poll (injectable interval, off in tests, cancelled on disconnect/`close()`), and its regression test must drive the state change *without* emitting that event.

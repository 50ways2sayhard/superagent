# 2026-12-25 Plan step PR follows deadlock and post-submit_plan ask_user_question

- **Severity**: user-facing
- **Commits**: pending (working tree)

## What happened
After manually closing the original planning ticket `T-f3cf12a2` for Plan #18 (`@plan:t-f3cf12a2-hang-watchdog`) at `2026-12-24 20:42:24`, the user noticed repeated red error cards in the Plan conversation and Main Session when continuing follow-up work:

> `子工单 T-65491c0a 回报 ready（PlanSession 未输出处理动作，已自动兜底通知）。` (2026-12-24 21:49)
> `子工单 T-bc473e82 回报 ready（PlanSession 未输出处理动作，已自动兜底通知）。` (2026-12-25 09:48)

Read-only diagnostics (`superagent doctor`, `superagent debug`, and Client API) showed that closing `T-f3cf12a2` did not break Plan #18; instead, two separate bugs combined to leave `T-f3cf12a2` lingering open and to deadlock step tickets `T-65491c0a`, `T-bc473e82`, and `T-85a60c1c` in `person/review` (with Plan #18 stuck in `needs_attention` at `5/8`).

## Root cause
1. **Plan step tickets bound open PR/MR `follows`, never ended on `ready`, deadlocked downstream steps, and triggered spurious `PlanSession` fallback errors**:
   - Steps 6 (`T-65491c0a`), 7 (`T-bc473e82`), and 8 (`T-85a60c1c`) reported a resolvable GitLab MR URL (`pr: "https://gitlab.example.com/mobile/core-sdk/-/merge_requests/1852"`).
   - `applyReport` in `src/hub/engine/reports.ts` unconditionally bound the MR into `ticket.follows` (`closed: false`) and subscribed each step ticket to the MR thread.
   - `roleEngine.report` in `src/hub/orchestration/roles.ts` checked `openFollows = ticketFollows(c, ticketId).filter((f) => !f.closed).length > 0`, setting `needsPerson = true` even on normal `ready` step reports. Those step tickets stayed stuck in `person/review` instead of ending, so downstream `dependsOn` steps stayed deadlocked in `idle` (`hasUnmetDependencies === true`).
   - When `PlanSession` tried to unblock them via `continue_task`, the old step re-reported `ready`, still could not end, and emitted `child_report(status: 'ready', needsPerson: true)`. Staying silent under Single-Voice rules triggered `sessionEnded`'s blocking-child fallback error card. Subscribing multiple step tickets to the same MR thread also risks fanning out future webhook comments to all completed steps.
2. **Work-mode ticket could call `ask_user_question` after `submit_plan` handed the Plan to `PlanSession`**:
   - On `T-f3cf12a2` (`2026-12-24 16:55:29`), `PlanOrchestrator` called `submit_plan` (setting `plan_handed_over:T-f3cf12a2 = "18"` and enqueueing `plan_submitted`) and 2 ms later called `ask_user_question` (`Q-0f7eca07`).
   - Neither `roleEngine.askUserQuestion` nor `roleEngine.canAskStructuredQuestion` blocked questions once `plan_handed_over` was set, so `Q-0f7eca07` prevented both `sessionEnded` and `executePlan` (`endLingeringPlanningTicketInTx`) from auto-ending `T-f3cf12a2`.

Existing tests missed both defects because previous `plan-sessions.test.ts` cases never had a Plan step ticket report a resolvable PR URL with `resolveDynamicArtifact` / `githubSource`, and `roles.test.ts` only tested `submit_plan` followed directly by `report` without calling `ask_user_question` in between.

## Fix
- **`src/hub/engine/reports.ts`**: In `applyReport`, identify plan-scoped step tickets (`typeof placement.planId === 'number' && placement.mode !== 'plan'`), skip binding `ticket.follows` / PR thread subscriptions for them (preserving `report.pr` on report data and Plan deliverables), and guard the non-role `openFollows` check with `!isPlanScoped`.
- **`src/hub/orchestration/roles.ts`**:
  - Guard `openFollows` with `!isPlanScoped` in `roleEngine.report` (so both new and legacy Plan step tickets with open `follows` end cleanly on normal `ready` reports) and with `!isPlanScopedPlacement(p)` in `handleRoleWorkerReport`.
  - Fall back to `report.pr` in `handleRoleWorkerReport` and `cycle.pr` in `finishReviewVerdict` so `collaboration: 'review'` Plan steps still carry PR URLs without running unnecessary `startWrapUp` turns.
  - Return `handedOverToPlanSession: true` plus an explicit `hint` from `roleEngine.submitPlan` when `c.planSessions` is active.
  - Reject `roleEngine.askUserQuestion` and report `allowed: false` from `roleEngine.canAskStructuredQuestion` once `plan_handed_over:<ticketId>` is set.
- **`src/adapters/sessions/role/role-tools.ts`**: Document in `submit_plan`'s tool description not to call `ask_user_question` afterwards when `PlanSession` is active.
- **Docs**: Updated `ARCHITECTURE.md` §7.3 with the Plan-scoped PR `follows` boundary.
- **Regression tests**:
  - `test/hub/plan-sessions.test.ts`: `Plan step tickets reporting a PR end cleanly without binding follows, unblock dependent steps, preserve PR deliverables, and never trigger PlanSession fallback` (also covers legacy stuck step tickets with pre-existing open `follows` and verifies standalone tickets still bind `follows` and enter `person/review`).
  - `test/hub/roles.test.ts`: `work-mode submit_plan with PlanSession rejects subsequent ask_user_question and still ends the planning ticket on sessionEnded`.

## Related paths checked
- Standalone (non-Plan) tickets retain unchanged `ticket.follows` binding, PR thread subscriptions, and `person/review` behavior (verified by both `test/hub/hub.test.ts` and the new standalone sub-case in `test/hub/plan-sessions.test.ts`).
- `deliverablesForTickets` / `mergeDeliverablesByPr` / `buildPlanCompletionSummary` read `report.pr` directly from `report.data`, so Plan artifacts still surface PR links without `ticket.follows`.
- `test/hub/plans.test.ts` (`executePlan ends lingering planningTicketId...`) runs without `planSessions`, where `submit_plan` does not set `plan_handed_over`, so its guard semantics remain intact.
- Live `~/.superagent/hub.db` was not modified; after restarting the Hub with this fix, closing `T-65491c0a`, `T-bc473e82`, and `T-85a60c1c` moves Plan #18 cleanly back to `pending_acceptance` (`8/8`).

## Rules adopted
- Plan-scoped step tickets (`typeof placement.planId === 'number' && placement.mode !== 'plan'`) never bind PR `follows` / PR thread subscriptions or stay in `person/review` on `openFollows`; `report.pr` stays on report data for Plan deliverables while `PlanSession` coordinates multi-step PR lifecycles.
- Once `roleEngine.submitPlan` hands a Plan over to its `PlanSession` (`plan_handed_over:<ticketId>`), `ask_user_question` is rejected on that ticket so the turn finishes with `report(status: "ready", ...)` and auto-ends cleanly.

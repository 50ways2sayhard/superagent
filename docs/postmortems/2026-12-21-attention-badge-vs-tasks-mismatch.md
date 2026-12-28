# 2026-12-21 Top-right attention pill stuck at 4 and mismatched Right Tasks list

- **Severity**: user-facing
- **Commits**: pending (working tree)

## What happened
The user reported that the top-right `待你决定 (4)` pill stayed at `4` even though the Right Dock `工作区 → 任务` tab did not match that count.

Inspecting `~/.superagent/hub.db` (read-only) showed the 4 counted entries were:
- 1 legacy unclosed planning ticket `T-97b20529` (`person/answer`, `plan_orchestrator`), which was actually `planning_ticket_id` of Plan #12 (`release-slot-1`) created before commit `01471a0`.
- 3 `pending_acceptance` Plans: Plan #7 (`oncall`, `oncall-lead`), Plan #10 (`t-0b47ac4f-drop-sdk-bypass`, `plan_orchestrator`), and Plan #12 (`release-slot-1`, `plan_orchestrator`).

Opening the pill landed on Right Dock `工作区 → 任务`, which showed only tickets (at most `T-97b20529`, or zero under a different project scope), hiding the 3 Plans in the left `计划` section.

## Root cause
1. **Metric/destination mismatch**: `CenterStageHeader` rendered `computeAttentionSummary().totalCount` (all projects across Tickets, Plans, Proposals, and Questions), whereas tapping `shell.header.needsPersonPill` opened `RightInspectorPane`'s `任务` tab, which rendered only `TicketSummary` items filtered by the active project scope and search query.
2. **Double counting across linked entities**: `computeAttentionSummary()` keyed `ticket:<id>`, `plan:<id>`, `question:<qid>`, `proposal:<propId>`, and `plan_question:<planId>:<i>` separately. A legacy `planning_ticket_id` (`T-97b20529`) and its Plan (#12) counted twice; questions and proposals attached to an already-counted ticket or plan also inflated the count.
3. **Legacy planning tickets left open**: Plans created before `01471a0` stayed in `person/answer` even after `executePlan` or `acceptPlan` ran, because neither transition closed an idle `planning_ticket_id`.

Existing tests missed this because `computeAttentionSummary` unit tests asserted the un-deduplicated total (6 instead of 5/3) and widget tests for `shell.header.needsPersonPill` only seeded tickets, not pending Plans or linked `planningTicketId` rows.

## Fix
- **Backend (`src/hub/orchestration/plans/plans.ts`)**: Added `endLingeringPlanningTicketInTx` and called it in `executePlan` (skipping tickets belonging to another plan, active assignments/role turns, or non-plan-mode tickets with pending human questions) and `acceptPlan` (including the idempotent `completed` branch, with `{ allowWithPendingQuestion: true }`).
- **Attention model (`clients/gui/lib/features/shell/state/attention_summary.dart`)**: Extracted `isPlanTerminal`, `effectivePendingPlanQuestionCounts`, `planNeedsPersonAttention`, and `coveredPlanningTicketIds`. Deduplicated `computeAttentionSummary()` so each owning Plan (including its `planningTicketId` even while snoozed and its plan questions) and each owning Ticket (including its linked questions and proposals) is counted once, skipping stale questions/proposals on terminal/ended/snoozed owners. Extended `hiddenAttentionBySearch()` to cover both tickets and plans.
- **Right Dock & Inspector (`clients/gui/lib/features/shell/ui/dock/right_dock_pane.dart`, `clients/gui/lib/features/tickets/ui/inspector/right_inspector_pane.dart`, `clients/gui/lib/features/tickets/state/ticket_board_cubit.dart`)**: Passed `PlansState` into `RightInspectorPane`, rendered pending-decision Plans inside `待你决定` (and snoozed Plans inside `已暂缓`) via `_AttentionPlanTile` with explicit local `Material` ancestors, click-to-open navigation to `NavSection.plans`, and snooze/unsnooze actions (emitting `planId` on `snooze` local change events). Added `shell.rightTasks.hiddenOtherProjectAttentionBanner` when project scope hides pending items in other projects.
- **Regression tests**:
  - `test/hub/plans.test.ts`: `executePlan ends lingering planningTicketId unless it belongs to another plan or has a pending question` and `acceptPlan ends a lingering legacy planningTicketId stuck in person/answer`.
  - `clients/gui/test/shell_helpers_test.dart`: updated deduplication contract test and added `planningTicketId` (active & snoozed) + executing-plan-with-questions deduplication test.
  - `clients/gui/test/widget_test.dart`: `header attention pill matches Right Tasks pending Plans + deduplicated Tickets, supports plan snooze/unsnooze, scope banner, and navigation`.

## Related paths checked
- `LeftSidebarPane` and `LobeShellView` bottom nav badge both consume `computeAttentionSummary()`, so they automatically inherit the deduplicated counts.
- `deletePlan` was intentionally left untouched to preserve `adopt plan lifecycle isolation` (deleting a work-created draft plan must not stop the live work ticket).
- `~/.superagent/hub.db` was not modified; users clear the existing 3 pending_acceptance plans and legacy ticket via the UI (or future accept/close actions).

## Rules adopted
- Any global attention pill must open a view that renders every counted entity kind (with project-scope overflow surfaced explicitly), and `computeAttentionSummary` deduplicates linked `planningTicketId`s, questions, and proposals against their owning Plan or Ticket.
- `executePlan` and `acceptPlan` close idle lingering `planningTicketId`s (never closing a ticket owned by another plan, carrying an active assignment/role turn, or — on `executePlan` — a work-mode ticket with an open human question).

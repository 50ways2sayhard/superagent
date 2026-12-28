# 2026-12-01 Router misattached bare `commit` to a working ticket

- **Severity**: user-facing
- **Commits**: (pending user confirmation)

## What happened

In a live GUI main-session conversation:
1. Ticket `T-4961ccb3` ("给输入框添加一个粘贴图片的功能…") was actively running (`phase: working`, worker `A-95013474` running). Right after spawning `A-95013474`, the `Coder` role erroneously called `report(status: "blocked", summary: "占位")`, which succeeded and persisted `lastOutcome: "占位"`.
2. Ticket `T-ef2ade94` (shimmer follow-up) finished (`phase: ended`) and reported that it had already committed `a0d4241`.
3. Three minutes later, the user sent a bare `"commit"` in the main session.
4. Main Session (`session.sqlite` entry #679) reasoned by process of elimination: *"I see the shimmer work is committed, but the paste-image ticket is still in progress. The user likely wants to commit the pasted image work... so I'll attach this commit there, despite some uncertainty about the user's intent."* It routed `attach` onto the actively `working` ticket `T-4961ccb3`.

## Root cause

Three interlocking defects:
1. **Role `report()` active-worker guard hole** (`src/hub/roles.ts`): the `activeWork` check only rejected `waiting` and `ready` (when `!hasWorkerReady`), allowing `blocked` and `failed` to succeed while a newly spawned worker had not yet reported. That produced a bogus `"占位"` report and polluted `role_final_report` / `conversation`.
2. **Stale `lastOutcome` on `working` tickets in `evalContext`** (`src/hub/session/engine.ts`): `buildRecentTickets` surfaced `lastOutcome` even when a ticket had an active worker (`working` / `working/queued`), and `recentConversation` lacked `agoSec` recency metadata and Router clarification messages.
3. **No prohibition against elimination-attaching bare follow-ups onto `working` tickets, and no clean GUI Router clarification path** (`src/hub/session/tools.ts`, `src/hub/session/engine.ts`, `src/hub/engine/eval.ts`, `clients/gui/lib/features/main_session/main_session_bloc.dart`): `reply()` only wrote to `cli_message` (invisible in GUI main `conversation`), and `ignore` always appended a `status: 'dropped'` (`未创建工单`) bubble.

## Fix

1. **`src/hub/roles.ts` & `src/hub/session/role-tools.ts`**: Guard `roleEngine.report()` against ANY status whenever a `work` assignment is `pending` or `running` with no non-progress `report` row for that assignment (`unreportedActiveWork`). This still allows reporting as soon as the worker emits a report (even before `turn_end`), while blocking premature `blocked`/`failed`/`waiting`/`ready`/`dropped` reports right after `spawn`/`steer` (including on reopened tickets).
2. **`src/hub/session/engine.ts`, `src/hub/session/types.ts`, `src/hub/engine/eval.ts`, `clients/gui/lib/features/main_session/main_session_bloc.dart`**:
   - Add `hasActiveWorker: true` and omit stale `lastOutcome` on `working` / `working/queued` tickets in `buildRecentTickets`.
   - Add `agoSec` to `recentConversation` items and include the user's own `speaker: 'router'` bubbles (matched via `triggerId`'s actor).
   - Make `reply()` on `gui` threads append a clean `speaker: 'router'` bubble (no `status: 'dropped'`) to `conversation`; skip the fallback `未创建工单` `'dropped'` bubble in `applyDecision('ignore')` when `conversation` already has a `router` entry for that `triggerId`; update `MainSessionBloc._hasHubSettledRouterBubble` to prune optimistic `routerHistory` entries on `status == null` / `'waiting'` router bubbles too.
3. **`src/hub/session/tools.ts`**: Explicitly forbid attaching bare post-completion / referent-less commands (`commit`, `push`, `merge`, `提交`, `继续`, etc.) to `working` tickets by process of elimination, and instruct the Router to clarify via `reply(threadId, text)` + `route(decision: "ignore", note: "clarify_target")` when ambiguous or contradictory.
4. **Regression tests**: Added tests in `test/hub/roles.test.ts`, `test/hub/main-session.test.ts`, and `clients/gui/test/blocs_test.dart`.

## Related paths checked

- Verified `test/e2e/m6.test.ts` and `test/hub/roles.test.ts` worker-report-before-`turn_end` flows remain valid because `unreportedActiveWork` checks `NOT EXISTS (... report WHERE assignment_id = a.id AND status != 'progress')`.
- Verified `buildRecentConversation` still isolates per-user (`actorLogin`) so Router clarification bubbles never leak across users.

## Rules adopted

- `roleEngine.report()` must reject all statuses while any `work` assignment on the ticket is `pending`/`running` without a non-progress `report` row of its own; never rely on ticket-wide historical `hasWorkerReady` or allow `blocked`/`failed` before the active worker reports.
- Direct-message `evalContext.recentTickets` must flag active workers (`hasActiveWorker: true`) and omit stale `lastOutcome` while a ticket is `working`/`working/queued`; GUI `reply()` writes a clean `router` conversation bubble (suppressing the duplicate `ignore` `dropped` notice) so the Router can clarify ambiguous bare follow-ups instead of elimination-attaching to a `working` ticket.

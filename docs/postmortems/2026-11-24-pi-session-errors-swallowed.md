# 2026-11-24 pi-durable session errors swallowed during routing

- **Severity**: user-facing
- **Commits**: pending

## What happened

Sending an instruction from the GUI main session (`@superagent 把 file picker 改成下拉菜单 AutoComplete 模式吧...`) left the card stuck indefinitely on `正在由总控分单…`.

Inspecting the live `~/.superagent/hub.db` and `~/.superagent/hub.db-session/session.sqlite` showed:
- `session.sqlite` had already retried `pi.generation` 4 times and settled submission `256` (`requestId = "gui:instruct:gui-ask-1795526219014-0"`) as `status = 'unanswered'`, `reason = 'model_error'`, with `detail` containing `429: Devin: usage limit reached: Your weekly usage quota has been exhausted`.
- Yet `hub.db` recorded `effect #114` (`eval`) as `done = 1, last_error = NULL`, `trigger.disposition = 'queued'`, and zero error entries in `journal`.
- `/api/v1/updates` kept returning `{ outcome: "queued", reason: "awaiting_eval", settled: false }`.

## Root cause

1. `PiMainSession.route()` (`src/hub/session/pi.ts`) called `this.root.submit(...)` without awaiting or observing the returned `Submission`. It only polled `engine.decisionFor(triggerId)` up to `evalWaitMs` (120s) and returned `[]` on timeout.
2. `runEval()` (`src/hub/engine/eval.ts`) treated `r === undefined` (`if (!r) return`) as a no-op success, causing `runEffects()` (`src/hub/effects.ts`) to mark the `eval` effect `done = 1`.
3. Because `pi-durable` deduplicates `requestId` permanently even after `status = 'unanswered'` or `'done'`, a failed submission cannot simply be retried under the same `triggerId`.
4. The sibling `PiRoleSessions` (`src/hub/session/role-pi.ts`) had the same blind spot: `submitCard()` ignored the `Submission` lifecycle, and `serve.ts` did not log `onReport` callbacks.
5. On the client side, `/api/v1/updates` did not forward `why.detail`, and the GUI only rendered `outcomeError` in a small header slot while relying on `routerHistory` updates during polling without reporting async `eval_failed` transitions to the error banner.

## Fix

- **`PiMainSession` (`src/hub/session/pi.ts`)**: Race `engine.decisionFor(triggerId)`, `sub.wait(waitCtx)`, and `evalWaitMs` timeout. When `sub.wait` settles as `unanswered` (e.g. `model_error`, `no_model`, `faulted`) or `done` without a decision (`no_decision`), reject immediately with `{ transient: false, reason, detail }`; on timeout reject with `{ status: 408, reason: 'eval_timeout' }`.
- **Effects & Eval (`src/hub/effects.ts`, `src/hub/engine/eval.ts`, `src/hub/hub.ts`)**: Respect `err.transient === false` to give up immediately, include `triggerId`/`ticketId` in `effect.failed`/`effect.gave_up` journal refs, and run `onGiveUp.eval` (`failEval`) inside the same transaction to mark `trigger.disposition = 'eval_failed'`, `trigger.reason`, and journal `eval.failed`.
- **Inspect, API & CLI (`src/hub/inspect/why.ts`, `src/hub/clients/http.ts`, `src/cli/commands/tasks.ts`)**: Add `'eval_failed'` to `WhyOutcome` with `detail` from `effect.last_error`, include `detail` in `/api/v1/updates` and CLI failure output.
- **Role sessions & Server logging (`src/hub/session/role-pi.ts`, `src/hub/roles.ts`, `src/hub/inspect/views.ts`, `src/server/serve.ts`)**: Watch `sub.wait` in `PiRoleSessions` to invoke `RoleEngine.sessionFailed`, transitioning failed role cards to `person/failed` (or `review_cycle.status = 'unplaced'` for reviewer sessions) with `role.failed` journaled and an error message delivered; wire `onReport` logging in `serve.ts`.
- **GUI (`clients/gui/`)**: Parse `detail` on `TicketUpdatesSnapshot`, format `eval_failed` via `formatOutcomeError`, report async poll failures to `ConnectionBloc`, skip re-polling settled failures, and display `outcomeError` prominently inside `RouterHistoryReplyBubble`.
- **Regression tests**:
  - `test/hub/main-session.test.ts`: real `PiMainSession` + HTTP 429 stub (`model_error`), `no_model`, and `no_decision`.
  - `test/hub/client-api.test.ts`: `/api/v1/updates` settling on `eval_failed`.
  - `test/hub/roles.test.ts`: real `PiRoleSessions` failing with `no_model` -> `person/failed` and clearing on follow-up.
  - `clients/gui/test/{core_and_transport_test,blocs_test,widget_test}.dart`: `detail` parsing, async poll `eval_failed` handling, and `RouterHistoryCard` error display.

## Related paths checked

- `PiRoleSessions` (`src/hub/session/role-pi.ts`): had the same swallowed `Submission` failure bug; fixed in this change.
- `MainSession.relay` (`src/hub/engine/reports.ts`, `src/hub/session/pi.ts`): already protected by `relay_deadline` verbatim fallback in `reports.ts`, so a failed relay never drops a worker reply; `serve.ts` now logs `onReport` for visibility.
- `AutoRoleSessions` (`src/hub/roles.ts`): synchronous in-process session without an async model queue; unaffected.

## Rules adopted

- Never submit work to a durable `pi-durable` session without observing `Submission.wait()` (and `onReport`); terminal `unanswered` or decision-less `done` settlements must fail explicitly with `transient: false` rather than timing out into a silent retry or `queued` limbo.

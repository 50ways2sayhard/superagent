# 2026-11-28 Reopened ended role ticket reverted to person/review ("待你决定")

- **Severity**: user-facing
- **Commits**: pending user confirmation

## What happened
After ticket `T-ef2ade94` (`Coder` role) completed with `status: "ready"` and entered `ended`, a follow-up message in the main session was routed as `attach` and reopened `T-ef2ade94`. Immediately after the `followup` `role_card` was submitted to `Coder`, the ticket jumped back into the sidebar's **待你决定** (`person/review`) section and hid the stop button on the live card for ~34 seconds (while `Coder` was actively running `ticket_context` / `spawn` before finally calling `steer`), even though the journal only showed `ended -> working`.

## Root cause
Three interacting gaps:
1. **Stale `role_final_report` not cleared on reopen**: When `T-ef2ade94` ended on its prior `ready` report (`#66`), `hub_state['role_final_report:T-ef2ade94']` remained set. Neither `applyDecision` (`attach` reopen in `src/hub/engine/eval.ts`) nor `reopenTicket` (`src/hub/engine/assignments.ts`) deleted `role_final_report:<ticketId>` or `role_session_failed:<ticketId>` (only `spawn`, `steer`, and `retryTicket` did).
2. **`phaseOf()` priority inversion**: `PiRoleSessions.submitCard()` returns as soon as the card is submitted and `sessionStarted` sets `role_session_active:<ticketId>`, after which `runEffects` immediately marks the `role_card` effect `done = 1`. In `src/hub/inspect/views.ts`, `phaseOf()` checked `role_final_report` **before** `role_session_active`, so during the window between `effect.done = 1` and `spawn`/`steer`, `phaseOf()` read the stale `ready` report `#66` and returned `person/review`.
3. **Premature `notePhase` before `effect.done = 1`**: `runRoleCard` called `notePhase` before `runEffects` set `effect.done = 1`, so `ticket.phase` and `journal` never observed the transient mismatch while `inspect.tickets()` exposed it live to the GUI.

Existing tests did not catch this because `AutoRoleSessions` and synchronous `ScriptedRoleSessions` stubs called `spawn`/`steer` inside `send()` (before `effect.done = 1`), never exercising the async window where `effect.done = 1`, `role_session_active` is set, and no new assignment exists yet.

## Fix
- Clear `role_final_report:<ticketId>` and `role_session_failed:<ticketId>` alongside `ticket_stopped:<ticketId>` on reopen in `applyDecision` (`src/hub/engine/eval.ts`) and `reopenTicket` (`src/hub/engine/assignments.ts`). Intentionally keep `role_final_report` intact in `enqueueRoleCard` so an out-of-scope follow-up on an open `person/*` ticket handed back via `handback()` still restores the prior `person/*` state.
- Check `role_session_active` **before** `role_final_report` and `role_session_failed` in `phaseOf()` (`src/hub/inspect/views.ts`).
- Clear `role_session_active:<ticketId>` in owning-role `report()`, `handback()`, and `sessionFailed()` (`src/hub/roles.ts`) so settled/handed-back/failed turns immediately leave `working`, and invoke `sessionStarted` on every submission in `PiRoleSessions.watchSubmission` (`src/hub/session/role-pi.ts`) so rapid follow-ups steered onto a finishing turn refresh `role_session_active`.
- Move `notePhase` for `role_card` effects into `runEffects` (`src/hub/effects.ts`) right after `UPDATE effect SET done = 1`.
- Regression tests in `test/hub/roles.test.ts`:
  - `reopened ended role ticket stays working during async followup and does not swallow sessionFailed`
  - `role report clears role_session_active immediately, followup/reopen clear role_final_report, and active session beats stale report in phaseOf`

## Related paths checked
- `retryTicket` (`src/hub/engine/assignments.ts`): already deleted `role_final_report` and `role_session_failed`.
- `handback` (`src/hub/roles.ts`): confirmed open `person/review` tickets rely on `role_final_report` remaining intact across `enqueueRoleCard` until `spawn`/`steer`/`report`; clearing `role_session_active` in `handback()` restores `person/review` immediately.
- `sessionFailed` (`src/hub/roles.ts`): moved `delState(role_session_active)` above early returns so a failed turn never leaves `role_session_active` dangling; reopened tickets now have `role_final_report` cleared on reopen so `sessionFailed` properly surfaces `person/failed`.
- `src/hub/session/engine.ts`: falls back to the latest non-progress `report` row when `role_final_report` is absent, so clearing it on reopen does not break Router `lastOutcome` summaries.

## Rules adopted
- Reopening an ended/archived ticket must clear stale `role_final_report` and `role_session_failed` alongside `ticket_stopped`; `enqueueRoleCard` preserves `role_final_report` on open `person/*` tickets for `handback`, while `phaseOf` checks `role_session_active` before `role_final_report` and `report`/`handback`/`sessionFailed` clear `role_session_active` (with `watchSubmission` refreshing it on every card).

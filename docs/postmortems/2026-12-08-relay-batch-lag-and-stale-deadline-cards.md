# 2026-12-08 Main Session card lag (unconditional batch wait + Router LLM blocking) & stale deadline zombie cards

- **Severity**: user-facing
- **Commits**: (pending user commit)

## What happened
In a real macOS GUI session (`T-9732fd14` and `T-9901df30` in `~/.superagent/hub.db`):
1. After the bottom `ActivePlansComposerStrip` appeared on `submit_plan`, the Main Session card took another ~15–24 seconds to appear (`+6.7s` waiting on `relayBatchWindowMs = 6_000` with 0 other running tickets, plus `+7.8s` waiting on a Router LLM `relay` turn).
2. On a blocking plan step (`T-9901df30`, `status: 'waiting'`), the urgent confirmation card took 28–38 seconds to appear in Main Session behind the serialized Router LLM queue, and a superseded `relay_deadline` (`reportId: 101`) fired 120s later—12 seconds *after* the user had already replied `"确认"`—posting a zombie `"等待用户确认..."` card.

## Root cause
1. `speak()` in `src/hub/engine/reports.ts` unconditionally delayed non-urgent relays by `relayBatchWindowMs` (`6_000ms` in `src/server/serve.ts`) even when no other non-plan-step ticket was active or pending relay.
2. `roleEngine.report()` in `src/hub/roles.ts` routed GUI `waiting`/`blocked`/`failed`, `needsPerson`, `planCard`, and already-short solo `ready` Role reports through the single-threaded Router LLM `relay` queue instead of emitting them synchronously to Main Session.
3. Neither `speak()`, `roleEngine.report()`, nor human follow-ups (`intake.ts:fanOut`, `eval.ts:attach`) superseded older pending `relay` / `relay_deadline` effects for the same ticket, and `runRelayDeadline` did not check whether a newer report or phase transition had already superseded the report.

## Fix
- **`src/hub/engine/reports.ts`**:
  - Added `hasConcurrentRelayWork(c, ticketId)` so `speak()` only applies `relayBatchWindowMs` when another non-plan-step ticket is active (`working` / `working/queued`) or another ticket's `relay` effect is already pending (aligning `run_at` to the earliest pending relay).
  - Added `supersedePendingRelays(c, ticketId)` called on `speak()`, `roleEngine.report()`, and human follow-ups (`intake.ts`, `eval.ts`), and guarded `runRelayDeadline` against newer non-progress reports or tickets that have already left `person/*` phase.
- **`src/server/serve.ts`**: Lowered default `relayBatchWindowMs` from `6_000` to `3_000`.
- **`src/hub/roles.ts`**: Emitted GUI `planCard`, urgent (`waiting`/`blocked`/`failed` / `needsPerson`), and already-short solo `ready` (`!hasFullReport && !hasConcurrentRelayWork`) Role cards synchronously to `main` (0ms) without queuing redundant Router LLM `relay` turns, while keeping Router `relay` / `relayBatch` for long reports, concurrent batches, and non-GUI channels.
- **Regression tests**: `test/hub/relay.test.ts` updated for genuine concurrent batching and extended with solo no-stall and superseded `relay_deadline` zombie-prevention tests.

## Related paths checked
- `src/hub/engine/intake.ts` (`fanOut` human follow-up)
- `src/hub/engine/eval.ts` (`attach` human follow-up)
- `src/hub/roles.ts` (all 4 branches of `roleEngine.report()`)
- `src/server/serve.ts` (default timing)

## Rules adopted
- `relayBatchWindowMs` in `speak()` must only delay when another non-plan-step ticket is active or another `relay` is already pending; GUI `planCard`, urgent `needsPerson`/`waiting`/`blocked`/`failed`, and already-short solo Role reports emit synchronously without blocking on Router LLM.
- Every new report or human follow-up on a ticket must supersede pending `relay` / `relay_deadline` effects for that ticket, and `runRelayDeadline` must skip superseded reports so zombie cards never fire after newer outcomes or user replies.

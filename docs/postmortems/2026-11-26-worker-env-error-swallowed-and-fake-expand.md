# 2026-11-26 worker environment error swallowed and fake expand toggle

- **Severity**: user-facing
- **Commits**: pending

## What happened
1. A worker failed with a permanent model/account error (`API Error: 502 Devin: This model is no longer available for your account. Please switch to a different model. (HTTP 502)...`), yet the Role (`Coder`) never received a `worker_report` card and did not report the failure back to the user. The ticket stayed stuck without a reply.
   - In addition, each Claude Code worker run hung for ~534s (~9 min) retrying the HTTP 502 9 times internally; `system/init` + `<synthetic>` API error frames marked `accepted = 1` prematurely (causing retries to `--resume` dead sessions without the original prompt); `CliAgent` dropped child `'error'` events (`ENOENT`/`EACCES`); `solo` roles could not respawn after an unaccepted worker failure; and if a Role session ended a `worker_report (status: 'failed')` turn without calling `report`/`spawn`/`steer`/`handback`, the ticket sank into `idle`.
2. In the GUI's `MainSessionProgressView`, 2–3 line progress steps showed `展开完整步骤…` even when the full text was already visible; clicking it revealed no additional lines.

## Root cause
1. `FailureKind` in `src/protocol/assignment.ts` only distinguished `'quota' | 'transient'`, and `classifyError` in `src/runner/agents/cli-agent.ts` only matched rate-limit/quota patterns. Permanent environment/configuration errors (model unavailable, not logged in, missing local workspace, spawn/CLI/4xx errors) fell back to `'transient'`, so `scheduleRetry` in `src/hub/engine/assignments.ts` silently scheduled a 5-minute retry backoff instead of reporting a `failed` worker report to the owning Role (`handleRoleWorkerReport`), and repeated up to 10 attempts before giving up. Meanwhile, `TicketSummary` in the GUI did not surface `retryAt` when `phase` was `idle`.
2. `ClaudeCodeAdapter` left `CLAUDE_CODE_MAX_RETRIES` unset (defaulting to 9 internal retries ≈ 9–10 min in Claude Code `2.1.332`), emitted synthetic API error frames (`is_api_error_message` / `model: '<synthetic>'`) as assistant `text` events, and `Runner` counted `session` init events toward `accepted = 1`.
3. `roleEngine.spawn` checked a monotonic `role_spawns` counter instead of active/accepted assignments, `roleEngine.sessionEnded` had no fallback when a role dropped a `worker_report (status: 'failed')` without reporting, and `executorEvents` did not `kick()` the Hub pump on `report` / `ended`.
4. `_MainSessionStepRow` (`clients/gui/lib/features/shell/widgets/workbench/main_session_progress.dart`) and `_ActivityTile` (`activity_widgets.dart`) used a fixed character-count threshold (`> 120` / `> 72`) instead of measuring actual text layout overflow against `maxLines` (`TextPainter.didExceedMaxLines`).

## Fix
1. Added `'environment'` to `FailureKind` (`src/protocol/assignment.ts`), matched permanent model/auth/workspace/spawn/4xx/git errors in `classifyError` (`src/runner/agents/cli-agent.ts`) and `Runner` (`src/runner/runner.ts`), and updated `scheduleRetry` (`src/hub/engine/assignments.ts`) so `'environment'` failures fail fast and immediately deliver a `worker_report` (`status: 'failed'`) to the owning Role via `handleRoleWorkerReport`. Also surfaced pending `retryAt` notices in the GUI (`ticket_models.dart`, `ticket_merge.dart`, `router_history_bubbles.dart`, `live_working_reply_card.dart`).
2. Added `CliAgent.env()` hook and child `'error'` capture (`src/runner/agents/cli-agent.ts`); capped default `CLAUDE_CODE_MAX_RETRIES=2` and suppressed synthetic API error `text` events while capturing `apiError` in `ClaudeCodeAdapter` (`src/runner/agents/claude-code.ts`); excluded `ev.type === 'session'` from marking `accepted = 1` in `Runner` (`src/runner/runner.ts`).
3. Checked `status != 'ended' OR accepted = 1` for `solo` `spawn` (`src/hub/roles.ts`), added `sessionEnded` fallback to `person/failed` + user reply when a role drops a failed `worker_report`, added explicit role prompt guidance (`src/hub/session/role-tools.ts`), and wired `kick()` into `executorEvents` (`src/hub/engine/assignments.ts`, `src/hub/hub.ts`).
4. Replaced fixed character-count thresholds in `_MainSessionStepRow` and `_ActivityTile` with `LayoutBuilder` + `TextPainter.didExceedMaxLines` so expand toggles appear only when text actually overflows.
5. Regression tests:
   - `test/runner/claude-code.test.ts`: `'permanent model and auth failures are classified as environment errors rather than transient or quota'`, `'caps CLAUDE_CODE_MAX_RETRIES to 2 by default and preserves explicit user override'`, `'synthetic API error messages are not emitted as assistant text and still surface as environment errors'`, `'spawn ENOENT error is captured and classified as an environment error'`
   - `test/runner/run-archive.test.ts`: `'system init and synthetic API error frames do not mark the assignment accepted'`
   - `test/hub/roles.test.ts`: `'environment worker errors skip retry backoff, echo worker_report failed to the owning role, and surface person/failed'`, `'solo role can respawn after an unaccepted worker failure on follow-up, while still rejecting double-spawn after acceptance'`, `'sessionEnded falls back to person/failed and notifies user when role drops a failed worker_report without reporting'`
   - `clients/gui/test/widget_test.dart`: `'Reply cards flatten nested progress/quote boxes and soften working borders in light/dark themes'` (overflow toggle + pending retry notice checks)

## Related paths checked
- Checked `src/runner/agents/codex.ts` and `src/runner/agents/pi.ts`: both delegate error classification to `classifyError` and inherit child spawn error capture and `session` non-acceptance automatically.
- Checked `test/hub/hub.test.ts`: transient retry backoff and quota wait behavior remain unchanged for non-environment errors.

## Rules adopted
- Non-retryable worker environment/configuration errors (unavailable model, auth/login failure, missing local directory, spawn `ENOENT`/`EACCES`) must be classified as `kind: 'environment'` and reported immediately to the owning Role (or person) instead of entering `transient` retry backoff; `transient` retries also expose `retryAt` in GUI when `phase` is `idle`
- Worker `session` init frames (`system/init`, `thread.started`) and synthetic API error frames do not count as `accepted = 1`; cap `ClaudeCodeAdapter` default `CLAUDE_CODE_MAX_RETRIES` to `2` so persistent gateway/model errors fail fast
- If a Role session ends a `worker_report (status: 'failed')` turn (`sessionEnded`) without reporting, spawning, steering, or handing back, the Engine falls back to `person/failed` and notifies the user instead of dropping the ticket to `idle`
- Truncation expand toggles (`展开完整步骤…` / `展开详情`) must measure actual rendered overflow via `TextPainter.didExceedMaxLines` rather than guessing from character length

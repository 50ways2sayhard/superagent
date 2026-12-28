# 2026-12-26 pi models.json ignored per-model api override (codemode Grammar tool call failure)

- **Severity**: user-facing
- **Commits**: fix(hub): honor per-model api in loadPiModels and auto-reset poisoned role sessions

## What happened
On ticket `T-a5c2b60a` (`Coder` role, `pi-durable` session using `local-gateway/custom/reasoning-1.5`), the first turn failed after 1.63s and every retry failed instantly (~24ms) with:

```text
Role Coder failed (model_error): Grammar tool call "codemode" requires argument "code" to be a string.
Reply to try again.
```

No worker assignment had been created (`assignments: []`). In the GUI activity view, the failing `codemode` tool call showed only `使用了 1 个其他工具` with no error detail (`invalid_arguments` diagnostics were missing).

## Root cause
1. `loadPiModels()` in `src/adapters/sessions/shared/models.ts` only read the provider-level `cfg.api` and registered a single API in `createProvider({ api: { [api]: APIS[api] } })`, ignoring per-model `d.api` (and `d.thinkingLevelMap`). However, it still merged per-model `d.compat` (`{ ...(cfg.compat ?? {}), ...(d.compat ?? {}) }`).
   - In `~/.pi/agent/models.json`, provider `local-gateway` defaulted to `api: "openai-completions"`, while model `custom/reasoning-1.5` overrode `api: "openai-responses"` with `compat: { supportsOpenAIGrammarTools: true, supportsStrictMode: true }`.
   - As a result, `pi-durable` sent `codemode` (a grammar-constrained custom tool) over `openai-completions`. When the malformed `codemode` tool call came back without a string `code`, `ToolTask` rejected it with `harnessError('invalid_arguments', ...)` and persisted the broken call into durable history.
   - On the immediately following turn (and every retry), `openai-completions.js` called `getGrammarToolInput()` while replaying history and threw synchronously before any network request was sent.
2. In `src/adapters/sessions/role/role-tools.ts`, the `ToolTask` `afterTool` hook used `result.output ?? (result.diagnostics?.length ? ... : undefined)`. Because `pi-durable`'s `harnessError` returns `{ output: [], isError: true, diagnostics: [...] }`, `result.output` was non-nullish and the `diagnostics` fallback never ran, dropping error details.
3. Existing tests (`test/spike/models.test.ts`, `test/hub/roles.test.ts`) only tested single-API providers and non-empty string `output` in `afterTool`.

## Fix
- **`src/adapters/sessions/shared/models.ts`**: Resolve `api` and `baseUrl` per model (`d.api ?? providerApi`, `d.baseUrl ?? providerBaseUrl`), skip models whose explicit `api` is unsupported instead of falling back to the provider default, register every distinct model API in `createProvider({ api: apiMap })`, forward `d.thinkingLevelMap`, and keep `catalog` aligned with the resolved runtime model list.
- **`src/adapters/sessions/role/role-tools.ts`**: Extract `result.output` first and fall back to joined `result.diagnostics` messages whenever output yields no extracted text (for both `detail` and `rawPreview`).
- **Local `~/.superagent/workers.yaml`**: Fixed the `pi` worker profile to match `pi --list-models` (`pi_provider: local-gateway`, `provider.name: local-gateway`, `model: custom/reasoning-1.5`).
- **Regression tests** (both failed before the fix and pass after):
  - `test/spike/models.test.ts`: mixed-API provider test verifying per-model `api`, `thinkingLevelMap`, skipping unsupported explicit `api`, provider omitting top-level `api`, and actual `models.stream()` dispatch to `/responses`.
  - `test/hub/roles.test.ts`: `afterTool` with `output: []` and `diagnostics` recording `meta.detail`.

## Related paths checked
- `src/adapters/sessions/plan/plan-tools.ts`: only registers `beforeTool` for activity logging (no `afterTool` activity hook).
- `src/adapters/sessions/main/tools.ts`: `afterTool` only appends a round-budget warning and does not extract `result.diagnostics`.
- `~/.superagent/workers.yaml`: fixed `pi` profile (`custom` / `custom/model-1.5` → `local-gateway` / `custom/reasoning-1.5`).

## Follow-up resilience hardening (same day)
Even after fixing `loadPiModels()`, reopening or retrying `T-a5c2b60a` still hit the same error because the malformed `codemode` call was already persisted in `Coder-T-a5c2b60a/session.sqlite`, and Router re-attached a fresh report to the manually closed ticket because `recentTickets` only showed `phase: "ended"`.

- **Auto-reset poisoned durable Role sessions** (`src/hub/orchestration/roles.ts`, `src/adapters/sessions/role/role-pi.ts`, `src/adapters/sessions/shared/pi-host.ts`): `sessionFailed` marks `role_session_reset:<ticketId>:<role>` immediately on poisoned history/serialization `model_error`s (via `isPoisonedRoleSessionError`) or after 2 consecutive `model_error`s (cleared on clean progress). `runRoleCard` calls `roleSessions.reset(ticketId, role)` outside SQLite transactions before retrying `send()`, journals `role.session_reset` (`role`, `reason`, `trigger` codes only), `PiRoleSessions.reset()` bumps session generation, closes any open harness, and deletes `<role>-<ticketId>/` on disk, and `SubmissionWatcher.clearKey()` now also clears `${sessionKey}:*` entries from `watchedSubs` so newly reset `session.sqlite` instances (whose submission IDs restart from `1`) are never silently ignored.
- **Closed-failure routing visibility** (`src/hub/session/types.ts`, `src/hub/session/engine.ts`, `src/adapters/sessions/main/tools.ts`): `recentTickets` now exposes `endedReason` and `lastFailedReason`, and Router guidance tells it to prefer `accept` (new Ticket) when the user posts a fresh request after manually closing a failed ticket (`endedReason: "closed"`), unless explicitly asking to retry/reopen that ID.
- **Tests**: `test/hub/roles.test.ts` (`isPoisonedRoleSessionError`, `runRoleCard` auto-reset cases, `PiRoleSessions.reset` disk reset) and `test/hub/main-session.test.ts` (`endedReason`/`lastFailedReason` and Router prompt).

## Rules adopted
- `loadPiModels()` must honor per-model `api` (registering every distinct model API in `createProvider({ api })`, skipping models with unsupported explicit `api` rather than silently pairing `d.compat` with the provider's default `api`) and forward `thinkingLevelMap`.
- `ToolTask` `afterTool` hooks must fall back to `result.diagnostics` whenever `result.output` yields no extracted text (not only when `result.output` is nullish, because `pi-durable` `harnessError` returns `output: []`).
- Poisoned durable Role sessions (history/tool-serialization `model_error`, or 2 consecutive `model_error`s) must auto-reset before the next `runRoleCard` send outside SQLite transactions; `recentTickets` must expose `endedReason` and `lastFailedReason` so Router does not silently re-attach fresh reports to manually closed failed tickets.

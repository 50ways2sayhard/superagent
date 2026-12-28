# 2026-11-26 role session kept stale model after roles/save

- **Severity**: user-facing
- **Commits**: pending

## What happened
After updating role `Coder`'s model in `roles.yaml` via the GUI (`roles.updated` logged in journal) and sending a follow-up `"继续"` on existing ticket `T-6327b089`, `Coder` failed again with the exact same 429 error from the previous model:

```text
Role Coder failed (model_error): 429: {"code":null,"message":"Devin: usage limit reached: Your weekly usage quota has been exhausted..."}
```

Inspecting `~/.superagent/hub.db-session-roles/Coder-T-6327b089/session.sqlite` confirmed `document_revisions` for the conversation still stored `{"model":{"provider":"local-gateway","modelId":"claude-sonnet-5-5"}}` even though `roles.yaml` had already switched `Coder` to `local-gateway/gpt-5.6-sol`.

## Root cause
1. `PiRoleSessions.updateRoles()` (`src/hub/session/role-pi.ts`) replaced `this.roles`, but `PiRoleSessions.ensureSession()` immediately returned the cached `{ harness, root }` entry from `this.sessions` without calling `root.configure({ model })` when the role's configured model changed.
2. `roleExtension()` (`src/hub/session/role-tools.ts`) captured the initial `RoleConfig` snapshot at session creation time instead of resolving the current role via a getter, so prompt/collaboration edits also stayed stale on cached `(role, ticketId)` sessions.

Existing tests verified `AutoRoleSessions.updateRoles()` and new role creation, but did not test sending a follow-up turn to an already-open `PiRoleSessions` ticket session after `updateRoles()`.

## Fix
- Updated `roleExtension` (`src/hub/session/role-tools.ts`) to accept `RoleConfig | (() => RoleConfig)` and read `getRole()` dynamically in `section('role', ...)`, tool handlers, and hooks.
- Updated `PiRoleSessions.ensureSession()` (`src/hub/session/role-pi.ts`) to compare the cached `root.agent(ctx).model` against `this.roles.get(roleName)?.model` and call `root.configure({ model })` before returning an existing session, and to pass `() => this.roles.get(roleName) ?? role` to `roleExtension`.
- Added regression test `'PiRoleSessions reconfigures cached ticket session model and prompt after updateRoles'` in `test/hub/roles.test.ts`.

## Related paths checked
- `PiMainSession.setModel()` (`src/hub/session/pi.ts`): already calls `this.root.configure({ model }, ctx)` and updates `this.model`.
- `Runner.updateProfiles()` (`src/runner/runner.ts`): rebuilds `this.agents` and `this.profiles` on update for subsequent assignments.
- `AutoRoleSessions.updateRoles()` (`src/hub/roles.ts`): replaces `this.roles` in place and reads from it on each `send()`.

## Rules adopted
- Updating role config at runtime (`updateRoles`) must reconfigure cached `(role, ticketId)` sessions' model (`root.configure`) and resolve prompts/metadata dynamically on subsequent turns.

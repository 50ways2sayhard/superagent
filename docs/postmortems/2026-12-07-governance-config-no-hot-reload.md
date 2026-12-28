# 2026-12-07 Governance config changes do not hot-reload in the GUI

- **Severity**: user-facing
- **Commits**: (fix in working tree at time of writing)

## What happened

User report: after asking SuperAgent itself to register a project (`plan_orchestrator`) and its owner role, the main session confirmed creation and the GUI even rendered the confirmation card — but the new project did not appear in project pickers, `@project` completion, or the projects settings page until the app was restarted.

## Root cause

Two independent breaks in one invalidation chain:

1. **Server never emitted the events.** `setRoles`/`setProjects` in `src/hub/hub.ts` journaled and persisted the mutation but never called `notifyChange` — unlike every sibling mutation (`profiles`, `cron`, `settings`, `main_session`, `skills`), which already did. So no `hub.changed` frame with kind `roles`/`projects` ever reached a client, no matter how it mutated (GUI `roles/save`, CLI, or the Router's `sa_roles`/`sa_projects` control-plane tools — all share these two choke points).

2. **GUI dropped the push channel entirely.** `SuperAgentClient._onWsFrame` handled only RPC responses (frames with `id`) and `ui.action`; `hub.changed` frames fell through and were discarded. `GovernanceBloc` loaded roles/projects/profiles/cron/skills once per connect (`syncGeneration`) and never again, so *every* server-side governance mutation — including kinds the server did emit — required an app restart to become visible.

Existing tests did not catch it because the two sides were tested in isolation: server tests asserted persistence and API responses, GUI tests drove `GovernanceBloc` through `ConnectionFollower` syncs only, and no test ever crossed the WS-push → client-parse → bloc-reload chain.

## Fix

- `src/hub/hub.ts`: emit `notifyChange({ kind: 'roles' })` / `notifyChange({ kind: 'projects' })` at all four mutation sites — `setRoles`, its cascade that clears/renames project owners, the `setProfiles` cascade that rewrites role workers on profile rename, and `setProjects`.
- `clients/gui/lib/core/protocol/superagent_client.dart`: parse `hub.changed` frames into a broadcast `hubChanges` stream on the transport interface.
- `clients/gui/lib/features/governance/governance_bloc.dart`: subscribe to `hubChanges` for the session's transport; on governance kinds (`roles`, `projects`, `profiles`, `cron`, `skills`, `main_session`) run a silent reload (no `isLoading` spinner), coalescing events that arrive mid-reload into one follow-up pass.

Regression tests:

- `test/hub/client-api.test.ts` — *roles/save and projects/save push hub.changed events over /api/v1/ws* (fails before: no frames emitted).
- `clients/gui/test/blocs_test.dart` — *GovernanceBloc hot-reloads when the Hub pushes governance hub.changed events* (fails before: no subscription exists).
- `clients/gui/test/core_and_transport_test.dart` — *pushed hub.changed WS frames surface on the hubChanges stream*.

## Related paths checked

- All `c.roles`/`c.projects` mutation sites in `hub.ts` now emit; control-plane writes (`sa_roles`/`sa_projects`, proposals) and client API writes (`roles/save`, `projects/save`) all funnel through these choke points, so one fix covers every writer — including writes made by the GUI itself (a harmless self-echo reload).
- Same staleness, out of scope: the settings stage loads control confirm-mode/auto-archive itself outside `GovernanceBloc` (server emits `settings` changes; no client consumer yet), and `InsightsBloc` decision log has no server push kind at all. Reported, not fixed.
- Pre-existing unrelated red test: `test/e2e/control-plane.test.ts` *C4 sa_cron & sa_status* fails identically on clean master (introduced with 7cc72d1 or environment-dependent); not caused by and not fixed in this change.

## Rules adopted

- A server-side mutation that any client may cache must emit its `hub.changed` kind at the single choke point where the mutation commits; when adding a mutation, check the invalidate-push chain end to end (emit → WS frame → client parse → bloc reload), not just persistence.

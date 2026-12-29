// Shared Lifecycle Hook command execution contract referenced by Main Session and
// PlanSession tools/prompts so agents never invent incompatible bash 4 syntax or
// nonexistent `SA_HOOK_CONTEXT_FILE` keys.
// Zero imports; erasableSyntaxOnly compliant; contains no internal risk-tier jargon.

export const HOOK_COMMAND_CONTRACT_BRIEF = [
  'Execution contract: runs via `/bin/sh -c <command>` (POSIX sh, NOT bash 4+; never use `set -o pipefail`, `[[ ... ]]`, `< <(...)`, or `mapfile` directly in `command`).',
  'Prefer a concise single-line invocation of a versioned script in the project repo (default `cwd: "project"`, e.g. `python3 ./scripts/on-plan-completed.py`) instead of pasting large multi-line inline scripts.',
  'Injected env vars (secrets stripped): `SA_HOOK_ID`, `SA_HOOK_RUN_ID`, `SA_HOOK_EVENT`, `SA_PLAN_ID`, `SA_PLAN_SLUG`, `SA_PLAN_STATUS`, `SA_PROJECT_ID`, `SA_PROJECT_NAME`, `SA_PROJECT_DIR`, `SA_VAR_<KEY>`, `SA_HOOK_CONTEXT_FILE`.',
  '`SA_HOOK_CONTEXT_FILE` JSON schema: `{ hookId, hookName, runId, event, triggeredAt, triggeredBy, plan: { id, slug, title, status, initiator }, project: { id?, name, kind, dir? } | null, tickets: [{ id, stepKey?, phase, title? }], targets: [{ key, path, kind, note?, baseline? }], vars: Record<string, string> }` (plan fields live under `plan.*` and child tickets are the `tickets[]` array; there are NO top-level `planId`, `planSlug`, or `ticketId` keys).',
].join(' ')

export const HOOK_COMMAND_CONTRACT_PROMPT = [
  'Lifecycle Hook execution contract (STRICT):',
  '- Executed via `/bin/sh -c <command>` (POSIX sh, NOT bash 4+): never use `set -o pipefail`, `[[ ... ]]`, `< <(...)`, or `mapfile` directly in `command`.',
  '- Prefer a concise single-line command invoking a versioned script in the project repo (default `cwd: "project"`, e.g. `python3 ./scripts/on-plan-completed.py`) rather than multi-line inline scripts. If the repo lacks an entrypoint script, delegate script creation/updates to the project Role or PlanSession instead of embedding a large shell script in `command`, and pass dynamic per-plan parameters via `set_plan_hook_context` / `register_plan_target`.',
  '- Injected env vars (secrets stripped): `SA_HOOK_ID`, `SA_HOOK_RUN_ID`, `SA_HOOK_EVENT`, `SA_PLAN_ID`, `SA_PLAN_SLUG`, `SA_PLAN_STATUS`, `SA_PROJECT_ID`, `SA_PROJECT_NAME`, `SA_PROJECT_DIR`, `SA_VAR_<KEY>`, `SA_HOOK_CONTEXT_FILE`.',
  '- Exact `SA_HOOK_CONTEXT_FILE` JSON schema: `{ hookId, hookName, runId, event, triggeredAt, triggeredBy, plan: { id, slug, title, status, initiator }, project: { id?, name, kind, dir? } | null, tickets: [{ id, stepKey?, phase, title? }], targets: [{ key, path, kind, note?, baseline? }], vars: Record<string, string> }` (plan fields live under `plan.*` and child tickets are the `tickets[]` array; there are NO top-level `planId`, `planSlug`, or `ticketId` keys).',
].join('\n')

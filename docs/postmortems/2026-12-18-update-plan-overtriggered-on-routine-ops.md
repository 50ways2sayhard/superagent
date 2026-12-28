# 2026-12-18 `update_plan` over-triggered on routine execution ops and file reverts

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

When the user asked Plan `@plan:t-0b47ac4f-drop-sdk-bypass` (Plan #10, `status: pending_acceptance`) to clean up two unneeded untracked DemoTools files in `core-kit` (`Q-cdcf4652`, `delete_local` at `2026-12-17T11:42:42Z`), `PlanOrchestrator` removed those files locally and also called `update_plan` (`v99 -> v100`), overwriting `summary` and replacing `bodyMarkdown` with a ~230-char status note (`## 状态 / ## 刚清理 / ## 提醒`), while emitting an extra `planChangeReceipt` alongside `notify(plan:10)`.

Inspecting `~/.superagent/hub.db` and `plan_sess_c7d22aa2-191/session.sqlite` showed this was systematic across live plans:
- Plan #10 reached `version: 100` (`70` `plan.updated` + `25` `plan.step_patched` journal entries), with **38** `plan.updated` calls in `pending_acceptance`, **16** in `needs_attention`, **15** in `executing`, and only **1** in `pending_review`.
- Other live plans showed the same inflation (`Plan #1` v67, `Plan #9` v67, `Plan #11` v29, `Plan #6` v28), turning `plan.summary` and `plan.body_markdown` into a turn-by-turn status log.

## Root cause

1. **Prompt & design framing conflated Plan spec with progress diary**: `planPromptSections` in `src/adapters/sessions/plan/plan-tools.ts` grouped `update_plan` under "Routine mid-execution updates", and `docs/PLAN_ORCHESTRATOR_DESIGN.md` §5.3 explicitly listed "更新进度账本段落" as an example use. Once the orchestrator overwrote `summary`/`bodyMarkdown` with live status text, `plan_context` fed that status text back into every subsequent turn, reinforcing the habit.
2. **`pending_acceptance` allowed `update_plan`**: `updatePlanInExecution` (`src/hub/orchestration/plans/plans.ts`) and `planEngine.updatePlan` (`src/hub/orchestration/plans/plan-sessions.ts`) treated `pending_acceptance` as editable via `update_plan`, even though execution had finished and post-execution replies, file cleanups, or deliverables belong in `notify` / `save_memory` / `publish_artifact` (and rework belongs in `patch_plan_step` + `execute_steps`/`continue_task`).
3. **No mechanical gate in `executing` / `needs_attention`**: `updatePlanInExecution` accepted any non-empty `changeSummary` without requiring a closed-vocabulary specification `changeKind`, did not reject no-op updates (because `planEngine.setPlanSteps` piggybacked on `updatePlanInExecution(c, planId, { changeSummary })` to emit receipts, misreporting `updatedFields: ['bodyMarkdown']`), and did not block replacing an approved Plan specification with a brief status blurb.
4. **`patchPlanStepInExecution` lacked `notePlanStatus`**: appending an unexpanded rework step in `pending_acceptance` left `plan.status` at `pending_acceptance` until dispatch instead of immediately transitioning back to `executing`.
5. **Why existing tests missed it**: `test/hub/plan-sessions.test.ts` and `test/hub/memory.test.ts` only checked `changeSummary` non-emptiness and `## 决策记录` preservation; no test checked `pending_acceptance` blocking, spec-change classification, no-op rejection, or destructive `bodyMarkdown` shrinkage.

## Fix

- **`src/protocol/plans.ts`**: added `PLAN_UPDATE_CHANGE_KINDS` (`scope_change`, `approach_change`, `acceptance_change`, `spec_correction`) and `PlanUpdateChangeKind`.
- **`src/hub/orchestration/plans/plans.ts` & `src/hub/orchestration/plans/plan-sessions.ts`**:
  - Hard-rejected `update_plan` in `pending_acceptance` with actionable guidance (`notify` / `publish_artifact` / `save_memory` / `patch_plan_step`).
  - Required valid `changeKind` + `changeSummary` in `executing` / `needs_attention` and rejected no-op `updatePlan` calls (`updatedFields.length === 0`).
  - Added core-body shrinkage guard (`stripDecisionLogSection` excludes auto-appended `## 决策记录`; blocks shrinking a >= 300-char spec to < 50% unless `replaceBody: true` is passed).
  - Moved execution-phase `setPlanSteps` receipt emission directly into `setPlanSteps` (`updatedFields: ['steps']`, journal `plan.steps_updated`), eliminating the secondary `updatePlanInExecution` call.
  - Added `notePlanStatus(c, planId)` inside `patchPlanStepInExecution` so rework steps added during `pending_acceptance` immediately restore `executing`.
- **`src/adapters/sessions/plan/plan-tools.ts`**: tightened `planPromptSections` (`Plan Specification vs. Execution Activity`) and the `update_plan` schema/description (`changeKind`, `changeSummary`, `replaceBody`, explicit non-uses).
- **Regression test**: `test/hub/plan-sessions.test.ts` — `update_plan guardrails: spec-only contract, no-op/shrink rejection, pending_acceptance block, rework status transition, and setPlanSteps receipt accuracy`.

## Related paths checked

- `RoleEngine.updatePlan` (`src/hub/orchestration/roles.ts`): already enforces `{ requireDrafting: !resolved.isBoundPlanModeTicket }` via `updatePlanMetaAndBody`, so non-planning Role tickets cannot call `update_plan` during execution.
- `sa_plans` (`src/hub/control/engine.ts`): only invoked by Global Router on explicit human governance instructions (`updatePlan` API), not per-turn execution updates.
- `appendPlanDecisionInTx` (`src/hub/store/plan-state.ts`): appends `## 决策记录` directly in DB without calling `update_plan` or bumping `version`.

## Rules adopted

- `update_plan` during `executing` / `needs_attention` mutates only the Plan specification (requiring `changeKind` + `changeSummary`, non-empty field diffs, and core-body shrinkage protection via `stripDecisionLogSection`) and is blocked in `pending_acceptance`; progress updates, file reverts/cleanups, Q&A syncs, and step-list edits stay on `notify` / `save_memory` / `publish_artifact` / `patch_plan_step` / `set_plan_steps`.

# 2026-12-07 Role passed a worker profile name as spawn capability; assignment died unplaced

- **Severity**: user-facing
- **Commits**: (fix in working tree at time of writing)

## What happened

User report: plan step ticket `T-b60562c2` (fix-a of a 13-step DAG) surfaced "no profile on this machine may take this ticket" and stalled in `person/answer` — even though the `codex` worker profile was sitting right there, satisfying `coder.high`, idle.

## Root cause

The owning role `PlanOrchestrator` called `spawn(prompt, capability)` with `capability: "codex"` — the **worker profile id**, not a capability class. Evidence chain: `journal` `role.spawned` carried `{"capability":"codex"}` and `hub_state` `assignment_cap` stored `"codex"`; placement then required a class literally named `codex`, which no profile satisfies, so the only candidate (`codex` itself, the role's single configured worker) was rejected `class_not_satisfied` and the assignment ended `unplaced`.

Two design gaps made this inevitable rather than unlucky:

1. **The vocabulary was unknowable.** The `spawn` tool accepted an optional `capability` string but neither the tool description nor the role prompt ever said what the valid values are (`coder.high`, `reviewer.readonly`). The only identifiers the role actually knew were its worker names — so it guessed one. Same hallucination pattern as agents inventing a "planning role" when plan-library intake was undocumented.
2. **The bad value was accepted silently.** `spawn` stored whatever string it got into `assignment_cap` and the mistake only detonated later, deep inside Placement, where the rejection reason (`class_not_satisfied`) reads as if the machine had no workers — the opposite of the truth. Had the role simply omitted the parameter, the ticket's own `coder.high` class would have placed cleanly.

## Fix

- `src/hub/roles.ts`: `spawn` now validates `args.capability` at the tool boundary against `knownCapabilityClasses()` — the union of declared `placement.classes`, `defaultClass`, the review capability, and every loaded profile's `satisfies`. An unknown class is rejected immediately with an error that *is* the documentation: it names the bad value, says capability is a class rather than a worker/profile name, lists the valid classes, and points out the parameter can be omitted to inherit the ticket default. Validation runs before assignment creation, so a rejected spawn never consumes the solo role's single-worker slot.
- The valid class list is exposed as `RoleEngine.capabilityClasses()` and rendered into the `spawn` tool description in `src/hub/session/role-tools.ts`, so roles know the vocabulary before they ever have to guess.

Regression test: `test/hub/roles.test.ts` — *spawn rejects a worker/profile name passed as capability and lists the valid classes* (fails before: spawn accepted `w-coder` silently; also asserts the solo slot survives the rejection and `capabilityClasses()` returns the expected union).

## Related paths checked

- The review-spawn path shares the same validation since the check sits before the `isReview` branch; system-computed fallbacks (`reviewer.readonly` default) are unaffected because validation only applies to role-supplied input.
- `steer` takes no capability — nothing to validate.
- The client API's separate `capabilityClasses` (`Object.keys(placement.classes)`, GUI dropdown semantic) is deliberately narrower and unchanged; the spawn validation needs the wider classes-in-use union.
- Unplaced tickets already tell the user to "reply to try again" — with the bad `assignment_cap` gone on retry, placement recovers without any migration.

## Rules adopted

- A tool parameter drawn from a closed vocabulary must be validated at the tool boundary, with the valid set spelled out in the rejection; never let an invalid enum-like value travel deeper into the system to fail with a reason that describes the wrong problem. If the agent cannot know the valid values, the tool contract is incomplete — put the vocabulary in the tool description.

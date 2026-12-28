# 2026-12-10 Router opened a ticket in silence for a follow-up to its own control-plane turn

- **Severity**: user-facing
- **Commits**: `b614133` (silent-accept guard, continuation path, `routerNote`, `read_message`), `414de35` (Role `read_executors` model/effort)

## What happened

In a live GUI main-session conversation (`~/.superagent/hub.db`, `~/.superagent/hub.db-session/session.sqlite`):

1. 11:35 — the user asked the Router to fix the remaining worker/role configuration. The Router handled it as a control-plane turn (`sa_*` + `reply` + `route(decision: "direct")`, no ticket) and ended its reply with the pending items and "要继续就说一声".
2. 11:38 — the user answered that reply: `没问题，继续吧。开始之前你可以给现在的neon发个消息确认下连通性`.
3. The Router called `eval` and then `route` with a single decision — `{"decision":"accept","note":"planner/neon 连通性验证","project":"plan_orchestrator","role":"PlanOrchestrator","shortName":"planner 连通性验证"}` — creating `T-920a0049`. It never called `reply` and never called an `sa_*` tool in that turn (`session.sqlite` entries 2495–2504: `eval` → `route` only).
4. The user saw **no Router text at all** in the main session, only a new ticket card. The mechanical `On it — tracking as T-…` notice is suppressed from `conversation` (`src/hub/effects.ts` `mechanicalNotice`), so an accept had no channel to say anything.
5. The Role received only the raw anaphoric message — `ticket_context.inputs` was `[{"text": "没问题，继续吧。开始之前你可以给现在的neon发个消息确认下连通性"}]`, with no Router note — and had to guess ("This is a follow-up from a previous ticket presumably…").
6. The dispatched Role then needed 9 model round trips before it could spawn: `ticket_context` → `read_executors` + `read_roles` → `ls` project + `read_plan` → `rg -il neon` → `ls ~` → `cat ~/.superagent/hub.yaml workers.yaml`, which is where it finally learned that "neon" is the planner profile's model (`cursor/gemini-4-neon@1m`). `role.dispatched → assignment.created` took 23.5s, four of those round trips existed only because `read_executors` showed no model.
7. Only the ping half of the request was executed. The "继续" half (role wiring) was dropped without notice and had to be re-driven by the user twice more (11:40 `继续吧`, 11:48 `ok，干`), round-tripping through Role → handback → Router → proposal.

## Root cause

Five defects, none of which the existing tests could see:

1. **No continuation path for a follow-up to a `direct` control-plane turn** (`src/hub/session/tools.ts` `PROMPT_PERSONA`). Every follow-up rule is framed around tickets (`attach` / `clarify_target`). A `route(direct)` turn creates no ticket, so `recentTickets` had nothing to attach to (`eval` returned `tickets: []`, 8 unrelated ended tickets), and "继续" fell through to the "when uncertain, prefer `accept`" rule.
2. **The accept path had no way to speak** (`src/hub/engine/eval.ts`, `src/hub/effects.ts`). `route(accept)` carries no text, the Router did not call `reply`, and the mechanical notice is suppressed — a silent accept by construction. The Router's own reasoning shows it intended to tell the user its plan and ask a question; that intent was discarded.
3. **The Router's `note` never reached the Role** (`src/hub/roles.ts` `ticketContext`). The decision row held `planner/neon 连通性验证`, but the Role only saw the raw user text.
4. **The Role's read-only governance view dropped a profile's model** (`src/hub/roles.ts` `readExecutors`). The projection returned only `id`/`agent`/`provider`/`satisfies`/`capabilities`, while `ProfileInfo` carries `model`/`effort` and the Router's `sa_executors(list)` returns the profile in full. A request phrased by model could not be resolved from the Role's own tools, so it read `~/.superagent/*.yaml` through `bash` instead.
5. **Lossy continuity in `eval`** (`src/hub/session/engine.ts` `buildRecentConversation`). Summaries are head-truncated at 240 chars with no id and no truncation marker, so the referent of a follow-up (typically the *end* of the Router's own last reply) can be invisible, with no way to fetch it. In this incident the Router's durable session still held the full text, so truncation was not the trigger — but the same gap silently loses context after compaction, a session restart, or for Role/Worker readers.

## Fix

1. **`src/hub/session/tools.ts` + `src/hub/session/engine.ts` + `src/hub/session/types.ts`** — a direct human `accept` is refused at the `route` tool boundary until the Router has replied on that trigger and set a `note`. `reply()` now records `session_replied:<triggerId>` in `hub_state`; `acceptGuard(triggerId, note)` returns the missing pieces and the tool returns them in `rejected` without touching the Engine. The guard sits at the tool boundary, not in `sessionEngine.route()`, because non-model callers (`ExplicitAcceptSession`, the pi `direct` safety nets, tests) drive the Engine directly.
2. **`src/hub/session/tools.ts`** — prompt: continuing your own previous `direct` turn is a first-class path (`sa_*` + `reply` + `route(direct)`); mixed intent must be handled in one turn (reply first, then `accept` for the worker part); `read_message` is called when a summary is `truncated`.
3. **`src/hub/roles.ts`** — `ticketContext` exposes `routerNote` (the latest `decision.note` for the ticket), so the Role reads what the Router said the ticket covers instead of inferring it.
4. **`src/hub/session/engine.ts` + `src/hub/session/types.ts`** — `recentConversation` items carry `id`, `chars` and `truncated`; the new `read_message(triggerId, id)` tool returns one entry in full (8 000-char cap, marked when cut) and applies the same visibility rule as `eval`, so reading never widens what the Router is shown.
5. **`src/hub/roles.ts`** — `readExecutors` also returns `model` and `effort` (`bin`/`args`/`piProvider` stay out: local paths and launch flags are noise for a Role).
6. **Regression tests** (`test/hub/main-session.test.ts`): "the route tool refuses a silent accept on a direct human message until the Router replied and noted the scope", "recentConversation summaries carry id/chars/truncated, and read_message returns the full text only to who may see it", "the Role reads what the Router said the ticket covers". All three fail on the pre-fix tree (verified in a clean `HEAD` worktree) and pass after. `test/hub/roles.test.ts` ("Role read-only governance tools …") asserts a profile's `model`/`effort` reach the Role and that a profile without a model omits the key — fails on a clean `HEAD` worktree (`model` undefined), passes after.

## Related paths checked

- Measured across the 10 most recent Role sessions: only this ticket spent pre-spawn round trips hunting config. The other nine explored the project workspace with `bash` (11–90 calls; `role.dispatched → assignment.created` of 131.8s / 160.6s / 491s on `T-73b74ed1` / `T-a38e6726` / `T-785562d0`). So exposing `model` is a correctness fix that saves ~10–13s on model-phrased requests, not the main latency lever — pre-spawn exploration volume and thinking levels stay the dominant cost (out of scope, reported).
- `applyDecision`'s `ignore`/`stop` paths already avoid a duplicate bubble when the Router replied (`alreadyReplied`); the accept path had no equivalent check — now enforced at the tool boundary.
- The guard deliberately applies only to `actor.human && addressed === 'direct'` triggers, so shared-thread mentions and inferred candidates are unaffected (covered by the test's step 4).
- **Out of scope, reported**: there is still no control-plane tool that can verify a model's connectivity (`sa_executors(probe)` only probes CLI binaries/versions, `src/runner/config.ts` `probeLocalRuntimes`), which is why "确认 neon 连通性" could only be served by a ticket. A real `ping_model` needs approval for a live external model call.
- **Residual risk**: if the Router replies, is refused, and then ends its turn without routing again, `waitForCandidate`'s existing safety net settles the trigger as `direct` — the user sees the promise but no ticket. Hardening that would need the Engine to record refused accepts; not done.

## Rules adopted

- A direct human `accept` must be preceded by `reply()` on that trigger and carry a `note`; the `route` tool refuses a silent accept, and the mechanical `On it — tracking as T-…` notice never counts as telling the person.
- A follow-up that continues the Router's own previous `direct` control-plane turn continues that turn (`sa_*` + `reply` + `route(direct)`); a mixed-intent message is answered in one turn (reply first, then `accept` for the worker part) and never partially dropped in silence.
- What the Router said a ticket covers (`decision.note`) must reach the Role through `ticketContext.routerNote`; a Role never infers a ticket's purpose from a bare follow-up message.
- `eval` conversation summaries must carry `id`/`chars`/`truncated` and the full text must be one `read_message(triggerId, id)` call away under the same visibility rule; a head-truncated summary with no way to fetch the rest is a context loss.
- A Role's read-only governance view must expose what identifies a profile, including `model`/`effort`: if the Router can see a field through `sa_*`, the Role's `read_*` projection must not silently drop it and push the Role into reading `~/.superagent/*.yaml` via `bash`.

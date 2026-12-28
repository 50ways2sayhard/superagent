# 2026-12-08 Handback content never reaches the user: silent ticket conversation and silent Router accept

- **Severity**: user-facing
- **Commits**: (fix in working tree at time of writing)

## What happened

User report: ticket `T-46e88798` clearly showed two role replies in the execution log — the handback notice and the role's turn text answering the user's three questions — yet the ticket conversation had nothing new, and the ticket sat in `person/review` as if waiting for input.

## Root cause

The role bundled everything into one `handback`: answers to the in-scope questions (q1/q3) went into the handback *reason* alongside the genuine out-of-scope ask (q2, create the fix-f ticket). Three independent visibility breaks then compounded:

1. **Handback is not a user-facing channel.** `handback()` journaled, wrote an activity row (the execution log), and re-queued the ask to the Router — but never wrote to `conversation`. Everything the role packed into the reason was visible to the Router and invisible to the person who asked. Meanwhile `report()` *does* write conversation rows directly, so the user-facing contract existed one tool over and the role simply had no prompt guidance telling it which tool carries answers.
2. **The Router accepts handbacks silently.** `applyDecision`'s accept path writes no conversation rows at all — normally the main session's own speech covers ticket creation, but a handback reads as an internal routing task rather than a conversation with the person, so the Router created `T-427a2001` without a word anywhere. The loop never closed: the user neither saw the answer nor learned that a new ticket existed.
3. **The role's session text is archive-only.** The role literally wrote "答复你的问题 1…" as turn output, which the activity feed stores for the execution log but nothing delivers — reinforcing the false impression that a reply existed somewhere in the conversation layer.

## Fix

- **A1 — `src/hub/roles.ts`**: `handback()` now also appends a conversation row in the origin ticket (speaker role, prefixed 移交 Router 处理 + full reason). Even if a role misuses the reason as an answer channel, the content reaches the person.
- **A2 — `src/hub/engine/eval.ts`**: when `applyDecision` accepts a trigger carrying `meta.handbackFrom`, it mechanically appends a router bubble to the *origin* ticket conversation naming the newly created ticket — closing the loop where the question was asked instead of depending on the Router session's mood.
- **B — `src/hub/session/role-tools.ts`**: the role prompt now states the contract — handback is routing context for the Router, never the user's answer channel; mixed follow-ups are answered with `report` first and only the out-of-scope part handed back.

Regression test: `test/hub/roles.test.ts` — *handback is visible in the origin ticket conversation and its accept closes the loop there* (fails before: no handback bubble, no outcome bubble; also asserts `report(waiting)` + `handback` compose in one turn).

## Related paths checked

- `ignore` decisions on human triggers already write a router bubble keyed by triggerId; `attach` decisions already `enqueueReply` — the accept path was the only silent outcome.
- `report(status: 'waiting')` does not end the ticket, so `report` then `handback` in one turn is mechanically sound; verified in the regression test.
- Handback bubbles use no `status` field, same shape as person rows; GUI rendering tolerant.

## Rules adopted

- Every state transition a watching user can perceive as "the system responded" must land in `conversation`, not only in `activity`/journal; internal channels (handback, eval accepts) that cross a user-visible boundary must close the loop mechanically where the user is looking, never rely on the counterparty session choosing to speak.

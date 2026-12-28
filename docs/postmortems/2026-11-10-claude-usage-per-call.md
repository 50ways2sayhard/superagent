# 2026-11-10 claude `result.usage` is per-call, not cumulative

- **Severity**: user-facing
- **Commits**: working tree (uncommitted)

## What happened

Real-run check of the CLI channel (`ask` then `reply` on the same ticket) showed `superagent usage`
reporting fewer input tokens for the ticket than a single one of its runs had spent:

```
total  runs=2  in=6783  costUsd=0.197126
  T-19100f24  runs=2  in=6783  costUsd=0.197126
```

while `run A-fa9e8ba3` showed `inputTokens: 19790` on its own. The second run had resumed the same
claude session; its "cumulative" input dropped 19790 → 6783 and silently overwrote the first.

## Root cause

The claude-code adapter marked `result.usage.input_tokens`/`output_tokens` as `cumulative: true`,
assuming (from Claude Code 2.1.277 release notes) that a resumed session reports its whole spend.
Inspection of the real archives (`work/.runs/A-*/stream.jsonl`, claude 2.1.311) shows that is only
true for `total_cost_usd` and `modelUsage`: `result.usage` covers just that result's own calls, and
can therefore go down between runs. The hub's dedup keeps the latest cumulative value per session,
so a smaller later value erased the earlier spend. Token columns were under-reported while cost was
right, which made the numbers look inconsistent rather than obviously broken.

The unit test fed the adapter a `result` with only `usage` (no `modelUsage`), so the fixture never
reproduced the real event shape.

## Fix

- `src/runner/agents/claude-code.ts`: when `result.modelUsage` is present, report the sum of its
  per-model `inputTokens`/`outputTokens` (session-cumulative) plus `total_cost_usd`. Without
  `modelUsage`, `result.usage` is reported as per-call (no `cumulative`, so the runner adds it up
  across runs), and on a resume `total_cost_usd` is dropped — it may be cumulative itself and
  would double-count.
- Regression tests in `test/runner/claude-code.test.ts` using the real 2.1.311 event shape:
  `usage sums the session-cumulative modelUsage, not the last call's usage` (fails before,
  passes after), plus the per-call fallback and the empty-`modelUsage` edge.
- Verified in a real run: after the fix, ask + reply on one ticket reports `in=26596` (monotonic
  session total), matching `Σ modelUsage.inputTokens` in the archive.
- Historical `assignment.ended` journal entries keep the under-reported token figures; the fix
  only affects new runs.

## Related paths checked

- `codex` adapter: `turn.completed` usage is documented as the thread's running total — semantics
  unchanged, no fix needed.
- `pi` adapter: reports per-run usage without `cumulative` — unaffected.
- `src/hub/inspect/usage.ts` aggregation (latest cumulative per session + non-cumulative sum):
  correct once the adapter reports true session totals; left unchanged.
- While verifying, `superagent why <ticket-id>` returned "nothing found"; `why` now also resolves a
  ticket id to the trigger that created it (`src/hub/inspect/why.ts`, test in
  `test/hub/observability.test.ts`).

## Rules adopted

- Adapter `cumulative` usage must come from a field verified to be a session total against a real
  run archive, not from a field that merely looks like one — claude: `modelUsage`/`total_cost_usd`
  are session-cumulative, `result.usage` is per-call.

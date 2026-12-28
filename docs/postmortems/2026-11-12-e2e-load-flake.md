# 2026-11-12 e2e timeouts under machine load

- **Severity**: caught in development
- **Commits**: none (no code defect)

## What happened
During verification of the live-activity feature, a full `npm test` reported three timeouts in
unrelated files — `test/e2e/m5.test.ts` (`timed out after 60000ms`), `test/hub/node-api.test.ts` and
`test/runner/claude-code.test.ts` (`timed out after 10000ms`). A subsequent `m5`-only run timed out
again on a *different* test (`m5.test.ts:9` instead of `m5.test.ts:37`), which ruled out a single
deterministic defect.

## Root cause
Machine load, not the diff. `ps` showed no orphaned test processes but `uptime` reported
`load average: 2.12, 5.23, 5.13` with three user sessions active — something else on the box was
saturating CPU. e2e tests spawn real `node` processes and wait on real-time deadlines
(`waitFor` 8s, `setTimeout 2500`), so under contention child startups and `sa` calls crawl until
per-test timeouts fire. Once load subsided, `m5` alone passed in 17.7s and the full suite went
green (228 tests, ~50s) with no code change.

## Fix
No code fix — the correct response was re-running at normal load before suspecting the change.
The earlier red run is why §5's "distinguish pre-existing failures from introduced failures"
matters in practice.

## Related paths checked
All three timed-out files were re-run in isolation and in the full suite; every test passed.
`test/support/e2e.ts` helpers were reviewed for leaks (background processes are killed in
`t.after`; no orphans found).

## Rules adopted
- e2e tests spawn real processes on real time; a red run under machine load must be re-run at
  normal load (and the failing file in isolation) before being treated as a regression

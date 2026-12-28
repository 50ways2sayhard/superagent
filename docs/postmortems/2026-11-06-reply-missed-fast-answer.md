# 2026-11-06 `reply --wait` missed a fast answer; a red commit slipped in

- **Severity**: caught in development (intermittent test failure)
- **Commits**: `937c321` (fix); `1c81420` was committed while the test was flaky

## What happened
`superagent reply … --wait` sometimes printed only `ended`, without the agent's answer.

## Root cause
The client read the message cursor *after* sending the reply; an answer delivered in between was before the cursor and skipped. The commit went in red because the gate was `npm test | grep …; git commit`, and `grep` exited 0.

## Fix
`reply` returns the cursor taken before the reply goes in. Regression test at the client API with an agent that answers immediately; CLI tests then ran 6× clean.

## Rules adopted
- Take a cursor before the action whose results you wait for.
- Gate commits on the check command's own exit status.

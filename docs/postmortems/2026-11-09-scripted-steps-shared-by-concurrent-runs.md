# 2026-11-09 Scripted agent steps shared by concurrent runs

- **Severity**: caught in development (1 of 3 full runs, before commit)
- **Commits**: the commit that adds this record

## What happened
The new M4 e2e test failed once in a full run: the reply to the digest came back as `ended` with no message instead of "Expanded the third article".

## Root cause
The fake `claude` picked its step by call order (n-th run → n-th step). The test's cron job (`every_ms: 2000`) started another digest run while the follow-up was pending, which took step 2 (the follow-up's answer) and left the follow-up with step 3 (`dropped`). The test only passed when the follow-up happened to be the second call. (At the time, slot ids were cut to the minute, so the second run only came when a minute boundary was crossed, which is why it failed rarely; an independent review found that, and slots now carry seconds.)

## Fix
A scripted step may say `when: <pattern>`; it is used whenever the prompt matches, regardless of order. The M4 test keys its steps on the prompt ("started by rule" vs "new message"). Ran 5× alone and 5× in the full suite clean.

## Related paths checked
The other e2e tests run one ticket at a time, where call order is the order of the script.

## Rules adopted
- A scripted agent shared by work that can run concurrently picks its step from the prompt, not from call order.

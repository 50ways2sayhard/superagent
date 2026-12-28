# 2026-11-09 Chains of agents asking agents were not bounded

- **Severity**: caught in development (independent review, two rounds), before any real run
- **Commits**: `6390fb7` (first attempt), the commit that adds this record (second)

## What happened
§6.3 bounds chains of agent requests (`emit`) at depth 3. Round 1 of an independent review of the M4 commits found that a long-lived ticket emitting its own topic looped forever (one `drain()` never returned). The first fix took a run's depth from the inputs it was started for. Round 2 found that a `later` reminder carried no depth, so a run woken by one started chains again at 0: in a scripted run, tickets grew 4 → 16 → 64 → 256 per two-minute step, and the test added here measured chains 15 tickets long. Retries, recoveries, reviews and wrap-ups, which have no inputs of their own, also fell back to the depth of the ticket's first Trigger.

## Root cause
Depth was derived on demand from whatever Triggers looked related (the ticket's opening Trigger, then the run's inputs), instead of being a property of each run. Every path that starts a run without a fresh agent Trigger (long-lived fan-out, reminder, retry, recovery, review, wrap-up) was a way to lose it. The tests checked the depth recorded on refused Triggers, which a reset keeps small, so they could not see a chain growing past 3.

## Fix
Each Assignment stores its depth (`assignment_depth`). A first run takes the opening Trigger's depth; a follow-up takes the deepest of its inputs (a person's message 0, an agent request or reminder its own); everything else continues the ticket's latest run. A reminder carries the depth of the run that set it. Regression tests: `a retried run keeps the depth of the run that failed`, `a reminder does not reset the chain` (measures each ticket's real distance from the asked one by following origins; failed with distances up to 15) and `a long-lived ticket that keeps asking for its own kind of work still stops at depth 3` (never finished before the first fix).

## Related paths checked
Round 2 also found, and this commit fixes: `tell: needed` judged "a person is waiting" by time, so a message sent while a run was going lost its answer (now: a person's input handed to a run after the previous result); emitted work joining an existing long-lived ticket did not pin it and could join another person's ticket (now pinned by ratchet, one long-lived ticket per rule and person); an unreadable Node report vanished silently (now `report.rejected` and a blocked report). Cron trigger ids changed format in `6390fb7`; a pre-existing M4 database would run each job's latest slot once more after upgrading — none exists outside tests. Likewise, runs and pending reminders from before `assignment_depth` count as depth 0, so an upgraded database could extend an existing chain by up to 3 once per ticket.

## Rules adopted
- A limit that must hold across a chain of runs is stored on each run and passed on explicitly; never re-derived from related records.
- A test for a bound measures the bounded quantity itself (chain length), not a value a defect could keep small.

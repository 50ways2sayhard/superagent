# 2026-11-08 A pid file read before it was written

- **Severity**: caught in development (1 of ~30 full runs)
- **Commits**: the commit that adds this record

## What happened
`cancel stops the agent together with the processes it started` (test/runner/claude-code.test.ts) failed once in a full run with `AssertionError: Missing expected exception`.

## Root cause
The test waited for the grandchild's pid file to exist, then read it. `writeFileSync` creates the file before it writes the content, so under load the read could return `''`; `Number('')` is `0`, and `process.kill(0, 0)` signals the test's own process group, which does not throw (`node -e "process.kill(Number(''), 0)"` returns normally). It passed alone because the window is a few microseconds.

## Fix
Wait until the file holds a pid, not just until it exists. The race cannot be forced from the test, so the evidence is the mechanism above; the full suite then ran 5× clean.

## Related paths checked
`test/e2e/m1.test.ts` (hub killed mid-run) read the hanging agent's pid file in cleanup the same way; an empty file there would have sent SIGTERM to the whole test process group. It now skips pid 0. No other test reads pid files.

## Rules adopted
- A file another process writes is read when its content is complete, not when it exists; never pass a parsed pid of 0 to `process.kill`.

## Second occurrence (2026-11-09)
The test failed again the same way (1 of 5 full runs) after the fix above, with the pid guaranteed non-zero, so the empty read was at most part of the story. 22 further full runs with the test logging `ps` state on failure did not reproduce it, so the cause is not confirmed. The likely remaining one: the test checked `kill(pid, 0)` the instant `cancel()` returned, while a process killed with SIGKILL exists until it is reaped (its parent has died, so launchd reaps it later). The test now polls for up to 2 s and, if the process stays, fails with its `ps` line; removing the process-group kill from `cancel()` still turns it red (gone after 2 s never happens).

- Rule added: assert that a process is gone by polling with a deadline, not with one `kill(pid, 0)` right after killing it.

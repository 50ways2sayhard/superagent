# 2026-11-10 unknown CLI option crashes with a stack trace

- **Severity**: user-facing
- **Commits**: working tree (uncommitted)

## What happened

`superagent ask "say ok" --profile codex` printed a full `ERR_PARSE_ARGS_UNKNOWN_OPTION` stack
trace and exited 1 instead of a usage error:

```
TypeError [ERR_PARSE_ARGS_UNKNOWN_OPTION]: Unknown option '--profile'. ...
    at file:///…/src/cli/options.ts:39:10
```

## Root cause

`parseArgs` (node:util) throws `TypeError` for unknown options and missing values. `options.ts`
let it propagate, and `main.ts` called `parse()` above the `try` that maps `UsageError` to
usage + exit 64, so the error escaped every handler. No test drove the binary with a bad flag.

## Fix

- `src/cli/options.ts`: `parseArgs` errors are re-thrown as `UsageError`.
- `src/cli/main.ts`: `parse()` moved inside the `try`; `main()` takes `o: Opts` as a parameter
  instead of closing over a module-scope `o`.
- Regression test `an unknown option is a usage error, not a stack trace` in
  `test/cli/cli.test.ts` (exit 64, usage text, no `node:internal`/`node_modules` frames).

## Related paths checked

- All commands share the one `parse`/`main` path; a single fix covers every flag typo.
- `parse`'s `--token` pre-processing still runs before `parseArgs` and is unaffected.

## Rules adopted

- Errors thrown while parsing argv are `UsageError` (usage + exit 64); anything user-facing must
  be reachable by `main`'s error mapping — put the parse call inside the `try` it reports to.

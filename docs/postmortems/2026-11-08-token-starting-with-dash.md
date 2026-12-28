# 2026-11-08 A token starting with a dash was refused by the CLI

- **Severity**: user-facing (about one token in 64); caught as a full-suite flake
- **Commits**: `e14e042`

## What happened
`test/cli/cli.test.ts` failed now and then in full runs (`node add … that command works`, `login remembers the hub`), never alone. Logging every CLI call caught it:

```
superagent node add          → superagent runner enroll --hub http://127.0.0.1:64089 --token -WJrV5i2DwcRac8UpYldgYlrzpG37ALK
superagent runner enroll …   → TypeError [ERR_PARSE_ARGS_INVALID_OPTION_VALUE]: Option '--token' argument is ambiguous.
```

## Root cause
User, enroll and admin tokens are `randomBytes(…).toString('base64url')`, so about one in 64 starts with `-`. `node:util` `parseArgs` refuses such a value after `--token` in strict mode. A real user pasting the printed `superagent login` or `superagent runner enroll` command would hit the same error. Tests used whatever token was drawn, so it only showed as a rare flake.

## Fix
`src/cli/options.ts`: the argument after `--token` is always its value. Existing tokens keep working, so the token format is unchanged. Regression test: `a token that starts with a dash is still read as the --token value` (cli.test.ts) logs in with a fixed `-starts-with-a-dash` token; it failed with the same `ambiguous` error before the fix.

## Related paths checked
Every place a token reaches the command line goes through `parse()`: `login --token`, `runner enroll --token`, and the admin login line `serve` prints on first start. `SA_TOKEN` and `client.json` do not go through argv. Node secrets never appear on the command line.

## Rules adopted
- Random values a user pastes into a command line are tested with a fixed worst-case value (leading `-`), not only with freshly drawn ones.

# 2026-12-30 node-pty macOS spawn-helper missing execute bit

- **Severity**: user-facing
- **Commits**: (pending)

## What happened
Opening a terminal tab in the macOS GUI failed immediately with:

> `failed to spawn shell: posix_spawnp failed.`

The same error reproduced for both `/usr/local/bin/fish` and `/bin/zsh`, and `node --test test/hub/terminal.test.ts` failed on `real node-pty smoke test` with `Error: posix_spawnp failed.`.

## Root cause
`node-pty@1.1.0` extracted `prebuilds/darwin-arm64/spawn-helper` and `prebuilds/darwin-x64/spawn-helper` with mode `0644` (`-rw-r--r--`). Its `scripts/prebuild.js` and `scripts/post-install.js` do not restore `+x`. On macOS, `node-pty/lib/unixTerminal.js` spawns `spawn-helper` via `posix_spawnp`, so every shell spawn failed with `EACCES` reported only as `posix_spawnp failed.`. CI's `backend-verify` runs on `ubuntu-latest`, which does not use the macOS `spawn-helper` prebuilds, so the failure stayed invisible to CI.

## Fix
- Added idempotent [`scripts/fix-node-pty.mjs`](../../scripts/fix-node-pty.mjs) and wired it to `package.json` `"postinstall"` so `npm install` / `npm ci` ensures execute bits on `node_modules/node-pty/prebuilds/darwin-*/spawn-helper` on macOS.
- Added `diagnoseNodePtySpawnError` in [`src/adapters/terminal/node-pty.ts`](../../src/adapters/terminal/node-pty.ts) so a non-executable `spawn-helper` throws an actionable error naming the path and `chmod +x` command instead of opaque `posix_spawnp failed.`.
- Added unit tests in [`test/scripts/fix-node-pty.test.ts`](../../test/scripts/fix-node-pty.test.ts) and [`test/hub/terminal.test.ts`](../../test/hub/terminal.test.ts). The existing `real node-pty smoke test` failed before running `npm run postinstall` and passes afterward.

## Related paths checked
- `node_modules/node-pty/prebuilds/darwin-x64/spawn-helper` had the same `0644` mode; `scripts/fix-node-pty.mjs` iterates all `darwin-*` prebuild directories.
- `build/Release/spawn-helper` and `build/Debug/spawn-helper` are also checked by `diagnoseNodePtySpawnError` in the same lookup order as `node-pty/lib/utils.js`.
- Verified `/usr/local/bin/fish` and `/Users/johngong/Documents/work/ftc_orchestrator` directly; neither was faulty.

## Rules adopted
- Keep `scripts/fix-node-pty.mjs` wired to `package.json` `postinstall` so macOS `node-pty` prebuild `spawn-helper` binaries always have execute bits after install, and diagnose non-executable `spawn-helper` explicitly in `src/adapters/terminal/node-pty.ts`.

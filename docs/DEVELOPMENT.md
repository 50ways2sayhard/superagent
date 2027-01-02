# Development guide

SuperAgent is a hub that turns incoming events (GitHub comments, `superagent ask` from the CLI) into Tickets and hands them to coding agents (Claude Code, Codex, pi) running on the user's own machines. The design lives in `../ARCHITECTURE.md` (Chinese); its glossary (§0) is the vocabulary used in code and tests: Trigger, Thread, Eval, Decision, Mandate, Ticket, Assignment, Report, Node, Profile, Placement, Skill.

## Commands

- `npm install` installs dependencies and runs the `prepare` script (`git config core.hooksPath .githooks`) to activate `.githooks/pre-commit`, which checks staged JS/TS files across `src`, `clients/cli`, `plugins`, `scripts`, and `test` with `oxfmt --check` and `oxlint --deny-warnings` (and staged `.json` files in those directories with `oxfmt --check`), and staged `.dart` files with `fvm dart format --output=none --set-exit-if-changed` (falling back to `~/fvm/versions/3.47.9/bin/dart` or `dart` on `PATH` when `fvm` is absent).
- `npm test` runs the whole backend test suite (no network; agent CLIs and GitHub are faked).
- One file: `node --test test/hub/hub.test.ts`. One test: add `--test-name-pattern="<part of the name>"`.
- `npm run format` formats both JS/TS (`npm run format:ts`, powered by `oxfmt src clients/cli plugins scripts test` with `.oxfmtrc.json`) and Flutter Dart (`npm run gui:format`, powered by `dart format lib test tool`). `npm run format:check` (`npm run format:ts:check` + `npm run gui:format:check`) checks both stacks in strict mode.
- `npm run typecheck` (`npx tsc`) typechecks and `npm run lint` runs Oxlint with `--deny-warnings` (`.oxlintrc.json`) across `src`, `clients/cli`, `plugins`, `scripts`, and `test`, failing on warnings as well as errors. There is no build step.
- `npm run gui:format`, `npm run gui:format:check`, `npm run gui:analyze`, `npm run gui:test`, and `npm run gui:pub-get` run Dart/Flutter checks via `scripts/run-dart.mjs` and `scripts/run-flutter.mjs` (resolving `DART_BIN`/`FLUTTER_BIN` → `fvm` → `~/fvm/versions/3.47.9/bin/` → `PATH`, bootstrapping `pub get` on clean checkouts and preserving `--no-pub` when `clients/gui/.dart_tool/package_config.json` exists).
- `npm run verify` runs the full cross-stack check (`format:check`, `typecheck`, `lint`, `test`, `gui:analyze`, `gui:test`).
- `npm run superagent -- <args>` runs the CLI from source; `npm link` puts `superagent` on PATH, pointing at this checkout.

## Runtime constraints

Node ≥ 24 runs the `.ts` files directly by stripping types, so only erasable TypeScript works: no constructor parameter properties, enums or namespaces, and relative imports carry the `.ts` extension.

Storage is `node:sqlite`. The schema in `src/hub/store.ts` uses `CREATE TABLE IF NOT EXISTS` and has no migrations: after a schema change, existing databases (`~/.superagent/hub.db`, stray `*.db` files) must be deleted.

## Architecture

`src/` is split into modules whose import directions are enforced by `test/architecture.test.ts`; extend its `ALLOWED` / `EXCEPTIONS` tables rather than working around them.

- `protocol/` is the only contract between Hub and Runner: `AssignmentSpec`, `Report`, and the `Executor` port, including the Profiles it offers for Placement.
- `domain/` holds source-neutral `Trigger` and the `Source` port. `sources/github` implements it; the CLI channel is built into the Hub (`hub/clients/cli-source.ts`).
- `hub/` is the control plane. `hub/engine/` is the single writer of domain state. Every side effect is first written to `effect` / `outbox` in the same transaction as the state change, and executed after commit by `hub/effects.ts` with backoff. `hub/engine/placement.ts` is the pure Profile choice (Capability Class, Data Class, affinity) made at launch. `hub/skills/` (registry, pure `resolve.ts`) is not wired in on a single node yet (ARCHITECTURE §9). `hub/inspect/` holds read-only views, and `hub/clients/` the client API (`/api/v1/*`) plus user tokens.
- `runner/` runs Assignments: workspace, run archive, skill cache, and agent adapters built on `agents/cli-agent.ts`. It is always the Hub's in-process Executor, configured by `workers.yaml`.
- `cli/` is the `superagent` client. It talks to the Hub only through the client API. The exception is `cli/commands/serve.ts`, which starts the Hub through `server/`.
- `server/` wires a Hub from `hub.yaml` and `workers.yaml` (both written by `superagent init`), with `SA_*` env overrides. Removed keys are refused at startup, not ignored.

Rules that came out of past incidents and decisions (untrusted text, journaling, injected time, verified CLI facts) are in [`postmortems/`](postmortems/README.md).

## Tests

Development is test-first, and tests sit at public seams, with fakes only at system boundaries (`test/support/`: fake GitHub, scripted agents, fake agent binaries, temp SQLite files):

- `test/hub/`: the Hub end to end through `receive` / `drain` and its queries; the client API over real HTTP and WebSocket; the pure Placement function.
- `test/runner/`: adapters against fake CLI executables that print the real event formats.
- `test/server/`: loading `hub.yaml`, including refusing removed keys.
- `test/cli/`: the `superagent` binary as a subprocess against a live Hub, including `init` → `serve` → `ask`.
- `test/e2e/`: each milestone's acceptance criteria (ARCHITECTURE §14), one file per milestone (`m<N>.test.ts`, tests named `M<N>: …`; required for every milestone marked ✅ or 🚧, enforced by `test/e2e/milestones.test.ts`), through the CLI only: a fresh HOME, `init` → `serve` → commands, a scripted fake `claude` on PATH (`test/support/e2e.ts`), hub.yaml `timing` shrunk to milliseconds. No imports from `src/`.

Tests that use real time (CLI, e2e) are run several times before committing to catch flakes.

## Design document

When the implementation departs from `../ARCHITECTURE.md`, record it in the milestone's deviation table (§14.1–14.5) and mark progress in the §14 roadmap.

## Read-only troubleshooting & external agent setup

Never query `hub.db` directly with `sqlite3` or ad-hoc `node:sqlite` scripts. Use the redacted diagnostic interfaces instead:

- **Mint a read-only debug token** (cannot mutate state, run terminal commands, or read host files):
  ```bash
  superagent user add debug-agent --readonly-debug --json
  ```
- **Online CLI** (against a running Hub):
  ```bash
  superagent doctor --json
  superagent debug queues --state all --json
  superagent debug journal --since 1h --limit 50 --json
  superagent debug ticket <ticketId> --json
  superagent debug bundle --format markdown --out /tmp/sa-diag.md
  ```
- **Offline read-only CLI** (when the Hub is down; opens SQLite with `PRAGMA query_only = ON` and never runs migrations):
  ```bash
  superagent doctor --offline --dir ~/.superagent --json
  superagent debug queues --offline --db ~/.superagent/hub.db --json
  ```
- **External MCP clients (Claude Code / Codex / Cursor)**: register `superagent mcp` over stdio with `SA_HUB` and a `readonly_debug` `SA_TOKEN` (or `superagent mcp --offline --dir ~/.superagent` when the Hub is stopped). It exposes 9 read-only `sa_debug_*` tools (`sa_debug_doctor`, `sa_debug_journal`, `sa_debug_triggers`, `sa_debug_queues`, `sa_debug_ticket`, `sa_debug_assignment`, `sa_debug_archive`, `sa_debug_state`, `sa_debug_bundle`).

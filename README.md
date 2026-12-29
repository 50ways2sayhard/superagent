# SuperAgent

A hub that takes tasks, hands them to coding agents (Claude Code, Codex, pi) on your own machines,
and reports back. Design: [ARCHITECTURE.md](ARCHITECTURE.md).

## Quick start (one machine)

Needs Node.js ≥ 24 and at least one agent CLI (`claude`, `codex`, or `pi`) installed and logged in.

```bash
npm install && npm link        # puts `superagent` on your PATH

superagent init                # writes ~/.superagent/{hub.yaml,workers.yaml}, starts daemon, logs you in
superagent doctor              # verifies Hub state, worker CLIs, auth status, and main_session credentials
superagent ask "write hello.py that prints hello" --wait
```

If you used `superagent init --no-start`, run `superagent serve` in one terminal (or `superagent daemon start` in the background). To configure AI provider credentials for conversational routing, role sessions, and `/plan`—or refresh newly installed agent CLIs without rotating tokens—run `superagent setup`.

## Everyday commands

| | |
|---|---|
| `superagent ask "<task>" --wait` / `superagent ticket reply <ticket> "<text>" --wait` | give work, answer questions |
| `superagent ticket list`, `superagent status`, `superagent ticket messages <ticket>` | what is going on |
| `superagent ticket close <ticket> [--reason "<why>"]` / `superagent ticket reopen <ticket> "<text>" --wait` | stop a ticket's work and end it / take it up again (the asker or an admin) |
| `superagent trace <ticket>`, `superagent why <ref>`, `superagent run <assignment>` | what happened and why |
| `superagent doctor`, `superagent debug <subcommand>` | check runtime/auth health and inspect Hub diagnostics (`--offline` when Hub is down) |
| `superagent setup`, `superagent projects`, `superagent roles`, `superagent daemon <start\|stop\|restart\|status>` | manage provider credentials, projects, roles, and background Hub daemon |
| `superagent user add <login> [--readonly-debug]` | let someone else (or a read-only diagnostic agent) in (admin) |

Agents work in `~/.superagent/work/<ticket>/`, an empty folder unless `workspace.prepare` in
`workers.yaml` sets one up (e.g. a git worktree). Agent options, such as Claude Code's
`--permission-mode`, go in each profile's `args` in `workers.yaml`.

## Development

```bash
npm test          # node --test, no network
npm run typecheck
```

## Acknowledgments

The GUI's file type icons (`clients/gui/assets/file_icons/`) are a vendored subset of the
[Material Icon Theme](https://github.com/PKief/vscode-material-icon-theme) (MIT,
Copyright (c) 2025 Material Extensions); see `MATERIAL_ICON_THEME_LICENSE` in that directory.


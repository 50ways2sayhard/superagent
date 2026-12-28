# SuperAgent

A hub that takes tasks, hands them to coding agents (Claude Code, Codex, pi) on your own machines,
and reports back. Design: [ARCHITECTURE.md](ARCHITECTURE.md).

## Quick start (one machine)

Needs Node.js ≥ 24 and at least one agent CLI (`claude` or `codex`) logged in.

```bash
npm install && npm link        # puts `superagent` on your PATH

superagent init                        # writes ~/.superagent/{hub.yaml,runner.yaml}, logs you in
superagent serve                       # runs the hub; keep it open
superagent ask "write hello.py that prints hello" --wait     # in another terminal
```

`superagent init --mode remote` sets the hub up for separate Runner processes; this machine is then
already its first Node: run `superagent serve`, then `superagent runner run --config ~/.superagent/runner.yaml`.

## Everyday commands

| | |
|---|---|
| `superagent ask "<task>" --wait` / `superagent reply <ticket> "<text>" --wait` | give work, answer questions |
| `superagent tickets`, `superagent status`, `superagent messages <ticket>` | what is going on |
| `superagent close <ticket> [--reason "<why>"]` / `superagent reopen <ticket> "<text>" --wait` | stop a ticket's work and end it / take it up again (the asker or an admin) |
| `superagent trace <ticket>`, `superagent why <ref>`, `superagent run <assignment>` | what happened and why |
| `superagent node add`, `superagent profiles`, `superagent profile approve <node>/<profile>` | add machines (admin) |
| `superagent user add <login>` | let someone else in (admin) |

Agents work in `~/.superagent/work/<ticket>/`, an empty folder unless `workspace.prepare` in
runner.yaml sets one up (e.g. a git worktree). Agent options, such as Claude Code's
`--permission-mode`, go in each profile's `args`.

## Development

```bash
npm test          # node --test, no network
npm run typecheck
```

## Acknowledgments

The GUI's file type icons (`clients/gui/assets/file_icons/`) are a vendored subset of the
[Material Icon Theme](https://github.com/PKief/vscode-material-icon-theme) (MIT,
Copyright (c) 2025 Material Extensions); see `MATERIAL_ICON_THEME_LICENSE` in that directory.


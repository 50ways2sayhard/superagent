#!/usr/bin/env node
// `superagent`: the SuperAgent client. Talks to the Hub only through its client API (§17.4).
// Exit codes: 0 ok, 1 failed / not found / turned away, 2 hub unreachable or component failing,
// 4 timed out waiting, 64 usage, 130 interrupted.
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import {
  ApiError,
  Client,
  HubUnreachable,
  UsageError,
  formatApiError,
  resolveConfig,
} from './client.ts'
import { PromptInterruptedError } from './confirm.ts'
import { print } from './format.ts'
import { USAGE, USAGE_ALL, commandUsage, parse, peekCommand, type Opts } from './options.ts'
import {
  archive,
  ask,
  checkpoints,
  close,
  conversation,
  instruct,
  messages,
  reopen,
  reply,
  retry,
  rewind,
  stop,
  ticket,
  unarchive,
} from './commands/tasks.ts'
import { plan, proposal, question } from './commands/governance.ts'
import { issue } from './commands/issues.ts'
import {
  decide,
  decisions,
  deliverables,
  feedback,
  metrics,
  projects,
  replay,
  roles,
  runInfo,
  status,
  tickets,
  trace,
  usage,
  why,
} from './commands/inspect.ts'
import { debug, doctor } from './commands/debug.ts'
import { mcp } from './commands/mcp.ts'
import { plugin } from './commands/plugin.ts'
import { integrations } from './commands/integrations.ts'
import { cron } from './commands/cron.ts'
import { hooks } from './commands/hooks.ts'
import { login, logout, pause, resume, user, whoami } from './commands/admin.ts'
import { daemon } from './commands/daemon.ts'
import {
  askDesktopHandoff,
  openInDesktop,
  planDesktopHandoff,
  ticketDesktopHandoff,
} from './commands/desktop.ts'
import { init } from './commands/init.ts'
import { setup } from './commands/setup.ts'

type Command = (api: Client, o: Opts, rest: string[]) => Promise<number>

const COMMANDS: Record<string, Command> = {
  ask,
  issue,
  ticket,
  plan,
  question,
  proposal,
  instruct,
  conversation,
  reply,
  retry,
  stop,
  close,
  archive,
  unarchive,
  reopen,
  messages,
  checkpoints,
  rewind,
  tickets,
  deliverables,
  status,
  doctor,
  debug,
  projects,
  roles,
  why,
  trace,
  run: runInfo,
  usage,
  metrics,
  feedback,
  replay,
  decide,
  decisions,
  user,
  pause,
  resume,
  whoami,
  setup,
  integrations,
  cron,
  hooks,
}

const LEGACY_ALIAS_REPLACEMENTS: Record<string, string> = {
  instruct: 'superagent ask --main-session',
  tickets: 'superagent ticket list',
  reply: 'superagent ticket reply',
  retry: 'superagent ticket retry',
  stop: 'superagent ticket stop',
  close: 'superagent ticket close',
  archive: 'superagent ticket archive',
  unarchive: 'superagent ticket unarchive',
  reopen: 'superagent ticket reopen',
  messages: 'superagent ticket messages',
}

function maybeWarnDeprecatedAlias(cmd: string, o: Opts): void {
  const replacement = LEGACY_ALIAS_REPLACEMENTS[cmd]
  if (!replacement) return
  if (o.json || !process.stderr.isTTY) return
  console.error(`hint: \`superagent ${cmd}\` is deprecated; use \`${replacement}\` instead.`)
}

function hasRawJsonFlag(argv: string[]): boolean {
  const dashDash = argv.indexOf('--')
  const flags = dashDash === -1 ? argv : argv.slice(0, dashDash)
  return flags.includes('--json')
}

function formatJsonError(
  e: unknown,
  activeCmd?: string,
  activeSubcmd?: string,
): Record<string, unknown> {
  if (e instanceof UsageError) {
    const command = activeCmd ? (activeSubcmd ? `${activeCmd} ${activeSubcmd}` : activeCmd) : ''
    return {
      ok: false,
      code: 'usage_error',
      error: e.message,
      ...(command ? { command } : {}),
    }
  }
  if (e instanceof HubUnreachable) {
    return {
      ok: false,
      code: 'hub_unreachable',
      error: e.message,
    }
  }
  if (e instanceof ApiError) {
    return {
      ok: false,
      code: 'api_error',
      status: e.status,
      error: formatApiError(e),
      ...(e.hub ? { hub: e.hub } : {}),
      ...(e.path ? { path: e.path } : {}),
    }
  }
  return {
    ok: false,
    code: 'error',
    error: e instanceof Error ? e.message : String(e),
  }
}

const rawArgv = process.argv.slice(2)
const peeked = peekCommand(rawArgv)
let activeCmd: string | undefined = peeked.cmd
let activeSubcmd: string | undefined = peeked.subcmd
let jsonMode = hasRawJsonFlag(rawArgv)
try {
  const { values: o, positionals, cmd } = parse(rawArgv)
  activeCmd = cmd
  activeSubcmd = positionals[1]
  jsonMode = o.json
  if (o.version) {
    const pkg = JSON.parse(
      readFileSync(resolve(import.meta.dirname, '../../package.json'), 'utf8'),
    ) as { version?: string }
    console.log(`superagent ${pkg.version ?? '0.0.0'}`)
    process.exitCode = 0
  } else if (o.help) {
    console.log(
      cmd && cmd !== 'help' ? commandUsage(cmd, positionals[1]) : o.all ? USAGE_ALL : USAGE,
    )
    process.exitCode = 0
  } else if (positionals[0] === 'help') {
    const target = positionals[1]
    const subtarget = positionals[2]
    console.log(target ? commandUsage(target, subtarget) : o.all ? USAGE_ALL : USAGE)
    process.exitCode = 0
  } else {
    process.exitCode = await main(positionals, o)
  }
} catch (e) {
  if (e instanceof PromptInterruptedError) {
    process.exitCode = e.exitCode
  } else {
    if (jsonMode) {
      print(formatJsonError(e, activeCmd, activeSubcmd))
    } else if (e instanceof UsageError) {
      console.error(`${e.message}\n\n${activeCmd ? commandUsage(activeCmd, activeSubcmd) : USAGE}`)
    } else if (e instanceof ApiError) {
      console.error(formatApiError(e))
    } else {
      console.error(e instanceof Error ? e.message : String(e))
    }
    process.exitCode = e instanceof UsageError ? 64 : e instanceof HubUnreachable ? 2 : 1
  }
}

async function main([cmd, ...rest]: string[], o: Opts): Promise<number> {
  // These work before there is a login.
  if (cmd === 'init') return init(o)
  // Loaded only here: it pulls in the Hub (and node:sqlite), which client commands never need.
  if (cmd === 'serve') {
    quietSqliteWarning()
    return (await import('./commands/serve.ts')).serve(o)
  }
  if (cmd === 'daemon') return daemon(o, rest)
  if (cmd === 'login') return login(o)
  if (cmd === 'logout') return logout(o)
  if (cmd === 'mcp') {
    if (o.offline) quietSqliteWarning()
    return mcp(o)
  }
  if (cmd === 'plugin') return plugin(o, rest)
  if (cmd === 'open') return openInDesktop(o, rest)
  if (cmd === 'ask' && o.desktop) return askDesktopHandoff(o, rest)
  if (cmd === 'ticket' && (rest[0] === 'open' || o.desktop)) return ticketDesktopHandoff(o, rest)
  if (cmd === 'plan' && (rest[0] === 'open' || o.desktop)) return planDesktopHandoff(o, rest)
  if ((cmd === 'doctor' || cmd === 'debug') && o.offline) {
    quietSqliteWarning()
    const { createOfflineDebugClient } = await import('./commands/serve.ts')
    const offline = createOfflineDebugClient({ dir: o.dir, db: o.db })
    try {
      return cmd === 'doctor' ? await doctor(offline, o) : await debug(offline, o, rest)
    } finally {
      offline.close()
    }
  }
  const command = cmd ? COMMANDS[cmd] : undefined
  if (!command) throw new UsageError(cmd ? `unknown command ${cmd}` : 'no command')
  maybeWarnDeprecatedAlias(cmd!, o)
  return command(new Client(resolveConfig(o)), o, rest)
}

// node:sqlite is still flagged experimental; the Hub relies on it knowingly, so drop just that
// one warning and keep printing any other.
function quietSqliteWarning() {
  process.removeAllListeners('warning')
  process.on('warning', (w) => {
    if (w.name === 'ExperimentalWarning' && /SQLite/.test(w.message)) return
    console.error(`${w.name}: ${w.message}`)
  })
}

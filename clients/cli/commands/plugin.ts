// `superagent plugin <list|install|setup|update|remove|reload|logs|test|auth>`:
// manages `sa-plugin` v1 / `sa-ext/v1` plugin packages under `<hubDir>/plugins/<id>/`
// (local dirs, cross-platform `--link` pointers, `.tgz`, `github:`, `npm:`), runs explicit
// setup/prerequisites, hot-reloads via Hub API, and executes protocol conformance checks.
import { existsSync, statSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { PluginProcessClient } from '../../../src/adapters/sources/plugin/client.ts'
import {
  discoverInstalledPlugins,
  loadPluginManifest,
} from '../../../src/adapters/sources/plugin/discovery.ts'
import {
  PluginConfirmationRequiredError,
  PluginInstaller,
} from '../../../src/adapters/sources/plugin/installer.ts'
import { probePrerequisites } from '../../../src/adapters/sources/plugin/prerequisites.ts'
import { expandHome } from '../../../src/config/path.ts'
import {
  SA_EXT_PROTOCOL_VERSION,
  parseHealthCheckResult,
  parseInitializeResult,
} from '../../../src/protocol/extension.ts'
import { Client, resolveConfig, UsageError } from '../client.ts'
import { print } from '../format.ts'
import type { Opts } from '../options.ts'
import { runWatchLoop } from '../watch.ts'

const MAX_TIMEOUT_MS = 2_147_483_647

function parseTimeoutMs(raw: string | undefined, fallbackMs = 15_000): number {
  if (raw === undefined) return fallbackMs
  const s = raw.trim().toLowerCase()
  const m = /^(\d+(?:\.\d+)?)\s*(ms|s|m|h)?$/.exec(s)
  if (!m) {
    throw new UsageError(`invalid --timeout "${raw}" (expected duration like 500ms, 15s, 5m, 1h)`)
  }
  const val = Number(m[1])
  const unit = m[2] ?? 's'
  const mult = unit === 'ms' ? 1 : unit === 'm' ? 60_000 : unit === 'h' ? 3_600_000 : 1_000
  const ms = Math.floor(val * mult)
  if (!Number.isFinite(ms) || ms < 500) {
    throw new UsageError(`invalid --timeout "${raw}" (must be at least 500ms)`)
  }
  if (ms > MAX_TIMEOUT_MS) {
    throw new UsageError(`invalid --timeout "${raw}" (must be at most ${MAX_TIMEOUT_MS}ms)`)
  }
  return ms
}

function formatConfirmationLines(
  preview: Awaited<ReturnType<PluginInstaller['previewInstall']>>,
  modeLabel: string,
  runPrerequisites: boolean,
  runSetup: boolean,
): string[] {
  return [
    `plugin ${preview.plugin.id}${preview.plugin.version ? ` v${preview.plugin.version}` : ''} (${modeLabel}) requires confirmation before running commands:`,
    ...(runPrerequisites
      ? preview.missingPrerequisites
          .filter((p) => p.installCommand)
          .map((p) => `  - [prerequisite] ${p.label}: ${p.installCommand}`)
      : []),
    ...(runSetup
      ? preview.setupSteps.map(
          (s) => `  - [setup] ${s.label}: ${[s.command, ...(s.args ?? [])].join(' ')}`,
        )
      : []),
    'Re-run with --yes to approve and execute.',
  ]
}

async function runConfirmedInstallOrUpdate(input: {
  o: Opts
  modeLabel: string
  runPrerequisites: boolean
  runSetup: boolean
  execute: (
    confirm: (preview: Awaited<ReturnType<PluginInstaller['previewInstall']>>) => boolean,
  ) => Promise<Awaited<ReturnType<PluginInstaller['install']>>>
}): Promise<
  | { ok: true; res: Awaited<ReturnType<PluginInstaller['install']>> }
  | { ok: false; exitCode: number }
> {
  let lastPreview: Awaited<ReturnType<PluginInstaller['previewInstall']>> | undefined
  const confirm = (preview: Awaited<ReturnType<PluginInstaller['previewInstall']>>): boolean => {
    lastPreview = preview
    if (preview.compatibilityError) return false
    const requiresConfirm =
      !input.o.yes && ((input.runSetup && preview.setupSteps.length > 0) || input.runPrerequisites)
    return !requiresConfirm
  }

  try {
    const res = await input.execute(confirm)
    return { ok: true, res }
  } catch (err) {
    if (err instanceof PluginConfirmationRequiredError) {
      const { preview } = err
      if (preview.compatibilityError) {
        if (input.o.json) {
          print({ ok: false, error: preview.compatibilityError, preview })
          return { ok: false, exitCode: 1 }
        }
        console.error(`incompatible plugin: ${preview.compatibilityError}`)
        return { ok: false, exitCode: 1 }
      }
      const lines = formatConfirmationLines(
        preview,
        input.modeLabel,
        input.runPrerequisites,
        input.runSetup,
      )
      if (input.o.json) {
        print({ ok: false, confirmationRequired: true, preview })
        return { ok: false, exitCode: 1 }
      }
      console.error(lines.join('\n'))
      return { ok: false, exitCode: 1 }
    }
    if (input.o.json) {
      print({
        ok: false,
        ...(lastPreview ? { plugin: lastPreview.plugin } : {}),
        error: err instanceof Error ? err.message : String(err),
      })
      return { ok: false, exitCode: 1 }
    }
    throw err
  }
}

function resolvePluginsDir(o: Opts): string {
  const hubDir = expandHome(o.dir?.trim() || '~/.superagent')
  return join(resolve(hubDir), 'plugins')
}

function resolveManifestTarget(dirOrId: string, pluginsDir: string) {
  const asPath = resolve(dirOrId)
  if (existsSync(asPath) && statSync(asPath).isDirectory()) {
    if (
      existsSync(join(asPath, 'plugin.yaml')) ||
      existsSync(join(asPath, 'plugin.yml')) ||
      existsSync(join(asPath, 'install.json'))
    ) {
      return loadPluginManifest(asPath)
    }
  }
  const byId = join(pluginsDir, dirOrId)
  if (existsSync(byId) && statSync(byId).isDirectory()) {
    return loadPluginManifest(byId)
  }
  throw new Error(`plugin not found at "${dirOrId}" or "${byId}"`)
}

function parseTailBytes(raw: string | undefined): number | undefined {
  if (!raw?.trim()) return undefined
  const n = Number(raw.trim())
  return Number.isFinite(n) && n > 0 ? Math.floor(n) : undefined
}

export async function plugin(o: Opts, rest: string[]): Promise<number> {
  const [sub, arg, ...extra] = rest
  const pluginsDir = resolvePluginsDir(o)
  const installer = new PluginInstaller({ pluginsDir })
  const extOpts = o

  if (sub === 'list') {
    if (arg !== undefined) throw new UsageError('superagent plugin list [--dir <dir>] [--json]')
    const plugins = discoverInstalledPlugins(pluginsDir)
    if (o.json) return print({ pluginsDir, plugins })
    if (plugins.length === 0) {
      console.log(`no plugins installed in ${pluginsDir}`)
      return 0
    }
    for (const p of plugins) {
      const ver = p.version ? ` v${p.version}` : ''
      const mode = p.installMeta?.mode ? ` [${p.installMeta.mode}]` : ''
      const src = p.sourceName ? ` source=${p.sourceName}` : ''
      const missing = (p.prerequisiteStatus ?? []).filter((x) => x.status !== 'ok' && !x.optional)
      const warn = missing.length > 0 ? ` missing=${missing.map((x) => x.command).join(',')}` : ''
      console.log(`${p.id}${ver}${mode}  ${p.name}${src}${warn}`)
    }
    return 0
  }

  if (sub === 'install') {
    if (!arg || extra.length > 0) {
      throw new UsageError(
        'superagent plugin install <src> [--dir <dir>] [--link] [--force] [--yes] [--run-prerequisites] [--skip-setup] [--ref <ref>] [--json]',
      )
    }
    const mode = extOpts.link ? 'link' : 'managed'
    const runPrerequisites = extOpts['run-prerequisites'] === true
    const runSetup = extOpts['skip-setup'] !== true

    const outcome = await runConfirmedInstallOrUpdate({
      o,
      modeLabel: mode,
      runPrerequisites,
      runSetup,
      execute: (confirm) =>
        installer.install({
          source: arg,
          mode,
          ref: extOpts.ref,
          force: o.force,
          runPrerequisites,
          runSetup,
          confirm,
        }),
    })
    if (!outcome.ok) return outcome.exitCode
    const { res } = outcome
    if (!res.ok) {
      if (o.json) {
        print(res)
        return 1
      }
      console.error(
        `FAIL ${res.plugin.id}: ${res.error ?? 'install failed'}${res.installLogPath ? ` (log: ${res.installLogPath})` : ''}`,
      )
      return 1
    }
    if (o.json) return print(res)
    const ver = res.plugin.version ? ` v${res.plugin.version}` : ''
    console.log(`installed ${res.plugin.id}${ver} [${res.mode}] -> ${res.installedDir}`)
    return 0
  }

  if (sub === 'setup') {
    if (!arg || extra.length > 0) {
      throw new UsageError(
        'superagent plugin setup <id> [--dir <dir>] [--yes] [--run-prerequisites] [--skip-setup] [--json]',
      )
    }
    const runPrerequisites = extOpts['run-prerequisites'] === true
    const runSetup = extOpts['skip-setup'] !== true
    const manifest = resolveManifestTarget(arg, pluginsDir)
    const requiresConfirm =
      !extOpts.yes && ((runSetup && (manifest.setup?.steps.length ?? 0) > 0) || runPrerequisites)
    if (requiresConfirm) {
      const msg = `plugin "${manifest.id}" setup will execute declared commands; re-run with --yes to proceed`
      if (o.json) {
        print({ ok: false, confirmationRequired: true, id: manifest.id, error: msg })
        return 1
      }
      console.error(msg)
      return 1
    }
    const res = await installer.runSetup({ id: manifest.id, runPrerequisites, runSetup })
    if (o.json) {
      print(res)
    } else if (res.ok) {
      console.log(
        `setup ok for ${res.plugin.id}${res.installLogPath ? ` (log: ${res.installLogPath})` : ''}`,
      )
    } else {
      console.error(`FAIL setup ${res.plugin.id}: ${res.error ?? 'setup failed'}`)
    }
    return res.ok ? 0 : 1
  }

  if (sub === 'update') {
    if (!arg || extra.length > 0) {
      throw new UsageError(
        'superagent plugin update <id> [--source <src>] [--ref <ref>] [--dir <dir>] [--yes] [--run-prerequisites] [--skip-setup] [--json]',
      )
    }
    const runPrerequisites = extOpts['run-prerequisites'] === true
    const runSetup = extOpts['skip-setup'] !== true

    const outcome = await runConfirmedInstallOrUpdate({
      o,
      modeLabel: 'update',
      runPrerequisites,
      runSetup,
      execute: (confirm) =>
        installer.update({
          id: arg,
          source: extOpts.source,
          ref: extOpts.ref,
          runPrerequisites,
          runSetup,
          confirm,
        }),
    })
    if (!outcome.ok) return outcome.exitCode
    const { res } = outcome
    if (o.json) {
      print(res)
    } else if (res.ok) {
      console.log(
        `updated ${res.plugin.id}${res.plugin.version ? ` v${res.plugin.version}` : ''} -> ${res.installedDir}`,
      )
    } else {
      console.error(`FAIL update ${res.plugin.id}: ${res.error ?? 'update failed'}`)
    }
    return res.ok ? 0 : 1
  }

  if (sub === 'remove') {
    if (!arg || extra.length > 0) {
      throw new UsageError('superagent plugin remove <id> [--dir <dir>] [--force] [--json]')
    }
    const res = await installer.remove({ id: arg, force: o.force })
    if (o.json) {
      print(res)
    } else if (res.ok) {
      console.log(`removed ${res.id} [${res.mode ?? 'managed'}]`)
    } else {
      console.error(`FAIL remove ${res.id}: ${res.error ?? 'remove failed'}`)
    }
    return res.ok ? 0 : 1
  }

  if (sub === 'reload') {
    if (!arg || extra.length > 0) {
      throw new UsageError('superagent plugin reload <id> [--hub <url>] [--token <token>] [--json]')
    }
    const client = new Client(resolveConfig(o))
    const res = await client.call<{
      ok: boolean
      id: string
      reloadedCount: number
      integrations: string[]
    }>('plugins/reload', { id: arg })
    if (o.json) return print(res)
    console.log(`reloaded ${res.id} (${res.reloadedCount} integration(s))`)
    return 0
  }

  if (sub === 'logs') {
    if (!arg || extra.length > 0) {
      throw new UsageError('superagent plugin logs <id> [--dir <dir>] [--tail <bytes>] [--json]')
    }
    const res = await installer.readInstallLog(arg, { tailBytes: parseTailBytes(extOpts.tail) })
    if (o.json) {
      print(res)
    } else if (!res.ok) {
      console.error(`FAIL logs ${arg}: ${res.error ?? 'logs unavailable'}`)
    } else if (!res.content) {
      console.log(`no install logs for ${res.id}`)
    } else {
      process.stdout.write(res.content)
    }
    return res.ok ? 0 : 1
  }

  if (sub === 'test') {
    if (!arg || extra.length > 0) {
      throw new UsageError(
        'superagent plugin test <dirOrId> [--dir <dir>] [--timeout <dur>] [--json]',
      )
    }
    const timeoutMs = parseTimeoutMs(o.timeout, 15_000)
    const manifest = resolveManifestTarget(expandHome(arg), pluginsDir)
    const prerequisites = await probePrerequisites(manifest.prerequisites)
    const client = new PluginProcessClient({
      integrationId: `cli-test-${manifest.id}`,
      settings: {
        command: manifest.entry.command,
        ...(manifest.entry.args ? { args: manifest.entry.args } : {}),
        ...(manifest.entry.env ? { env: manifest.entry.env } : {}),
        config: {},
        timeoutMs,
      },
    })
    try {
      client.start()
      const initRaw = await client.request(
        'initialize',
        {
          protocolVersion: SA_EXT_PROTOCOL_VERSION,
          integrationId: `cli-test-${manifest.id}`,
          hub: { version: '0.6', publicUrl: 'http://127.0.0.1:0' },
          config: {},
          dryRun: true,
        },
        timeoutMs,
      )
      const init = parseInitializeResult(initRaw)
      const healthRaw = await client.request('health/check', {}, timeoutMs)
      const health = parseHealthCheckResult(healthRaw)
      const result = {
        ok: health.ok,
        id: manifest.id,
        protocolVersion: init.protocolVersion,
        plugin: init.plugin,
        capabilities: init.capabilities,
        prerequisites,
        health,
      }
      if (o.json) {
        print(result)
      } else {
        console.log(
          `${health.ok ? 'PASS' : 'FAIL'} ${manifest.id} (${init.protocolVersion}, source=${init.plugin.sourceName}): ${health.summary}`,
        )
      }
      return health.ok ? 0 : 1
    } catch (err) {
      const error = err instanceof Error ? err.message : String(err)
      const stderr = client.stderrTail
      if (o.json) {
        print({ ok: false, id: manifest.id, error, prerequisites, ...(stderr ? { stderr } : {}) })
      } else {
        console.error(`FAIL ${manifest.id}: ${error}${stderr ? ` (${stderr.slice(-200)})` : ''}`)
      }
      return 1
    } finally {
      await client.close('cli_test')
    }
  }

  if (sub === 'auth') {
    if (!arg || extra.length > 0) {
      throw new UsageError(
        'superagent plugin auth <integrationId> [--mode <device_code|browser_redirect|external_cli>] [--session <sessionId>] [--logout] [--wait] [--timeout <dur>] [--hub <url>] [--token <token>] [--json]',
      )
    }
    const resumeSessionId = o.session?.trim()
    if (o.session !== undefined && !resumeSessionId) {
      throw new UsageError('--session requires a non-empty sessionId')
    }
    if (o.logout && o.session !== undefined) {
      throw new UsageError('--logout cannot be combined with --session')
    }
    if (o.session !== undefined && o.mode !== undefined) {
      throw new UsageError('--session cannot be combined with --mode')
    }
    const timeoutMs = parseTimeoutMs(o.timeout, 300_000)
    const client = new Client(resolveConfig(o))
    if (o.logout) {
      const res = await client.call<{
        ok: boolean
        integrationId: string
        cleared: boolean
        message?: string
      }>('integrations/auth/logout', { id: arg })
      if (o.json) return print(res)
      console.log(
        `logged out ${res.integrationId} (cleared=${res.cleared})${res.message ? `: ${res.message}` : ''}`,
      )
      return 0
    }

    let sessionId: string
    let delayMs = 2_000
    if (resumeSessionId) {
      sessionId = resumeSessionId
    } else {
      const begin = await client.call<{
        ok: boolean
        integrationId: string
        sessionId?: string
        mode?: string
        verificationUrl?: string
        verificationUrlComplete?: string
        userCode?: string
        intervalSec?: number
        authorizationUrl?: string
        redirectUri?: string
        loginCommand?: string
        expiresAt?: number
        message?: string
      }>('integrations/auth/begin', {
        id: arg,
        ...(o.mode?.trim() ? { mode: o.mode.trim() } : {}),
      })
      if (o.json && !o.wait) return print(begin)

      const out = o.json ? console.error : console.log
      if (begin.mode === 'external_cli') {
        if (o.json) return print(begin)
        out(
          `Run this command to authenticate "${begin.integrationId}":\n  ${begin.loginCommand ?? ''}`,
        )
        if (begin.message) out(begin.message)
        return 0
      }
      if (begin.mode === 'device_code') {
        out(
          `Open ${begin.verificationUrlComplete ?? begin.verificationUrl} and enter code: ${begin.userCode}`,
        )
      } else if (begin.mode === 'browser_redirect') {
        out(
          `Open this URL in your browser to authorize "${begin.integrationId}":\n  ${begin.authorizationUrl}`,
        )
      }
      if (!begin.sessionId) {
        if (o.json) return print(begin)
        return 0
      }
      sessionId = begin.sessionId
      delayMs = Math.max(500, Math.floor((begin.intervalSec ?? 2) * 1_000))
    }

    return runWatchLoop({
      timeoutMs,
      onInterrupt: () =>
        `\nDetached from authorization of "${arg}". Resume with: superagent plugin auth ${arg} --session ${sessionId} --wait`,
      onTimeout: () => {
        if (o.json) {
          print({
            ok: false,
            integrationId: arg,
            sessionId,
            status: 'timeout',
            error: 'timed out waiting for authorization',
          })
        } else {
          console.error(`timed out waiting for authorization of "${arg}"`)
        }
      },
      step: async (ctx) => {
        const poll = await client.call<{
          ok: boolean
          integrationId: string
          sessionId: string
          status: 'pending' | 'completed' | 'expired' | 'denied' | 'error'
          intervalSec?: number
          message?: string
          vault?: Record<string, unknown>
        }>(
          'integrations/auth/poll',
          {
            id: arg,
            sessionId,
          },
          { signal: ctx.signal },
        )
        if (poll.status === 'completed') {
          if (o.json) return { done: true, exitCode: print(poll) }
          console.log(
            `authenticated ${poll.integrationId}${poll.message ? `: ${poll.message}` : ''}`,
          )
          return { done: true, exitCode: 0 }
        }
        if (poll.status !== 'pending') {
          if (o.json) {
            print(poll)
          } else {
            console.error(
              `FAIL auth ${poll.integrationId} (${poll.status}): ${poll.message ?? 'authorization failed'}`,
            )
          }
          return { done: true, exitCode: 1 }
        }
        if (
          typeof poll.intervalSec === 'number' &&
          Number.isFinite(poll.intervalSec) &&
          poll.intervalSec > 0
        ) {
          delayMs = Math.max(500, Math.floor(poll.intervalSec * 1_000))
        }
        return { done: false, delayMs }
      },
    })
  }

  throw new UsageError(
    'superagent plugin <list|install|setup|update|remove|reload|logs|test|auth> [options]',
  )
}

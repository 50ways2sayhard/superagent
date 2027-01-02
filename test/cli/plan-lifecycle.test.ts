import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { Readable } from 'node:stream'
import { plan as cliPlan } from '../../clients/cli/commands/governance.ts'
import type { Client } from '../../clients/cli/client.ts'
import type { Opts } from '../../clients/cli/options.ts'
import { ScriptedPlanSessions } from '../../src/hub/orchestration/plans/plan-sessions.ts'
import { clientHub } from '../support/client-hub.ts'
import { tempDir } from '../support/tmp.ts'

const CLI = resolve(import.meta.dirname, '../../clients/cli/main.ts')

function spawnCli(args: string[], env: Record<string, string> = {}) {
  const child = spawn(process.execPath, ['--no-warnings', CLI, ...args], {
    env: {
      ...process.env,
      SA_CLIENT_CONFIG: join(tempDir('sa-plan-cli-'), 'client.json'),
      ...env,
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  let out = ''
  let err = ''
  child.stdout.on('data', (d) => {
    out += String(d)
  })
  child.stderr.on('data', (d) => {
    err += String(d)
  })
  const done = new Promise<{
    code: number | null
    signal: NodeJS.Signals | null
    out: string
    err: string
  }>((resolveDone) => {
    child.on('close', (code, signal) => resolveDone({ code, signal, out, err }))
  })
  return { child, done }
}

function sa(args: string[], env: Record<string, string> = {}) {
  return spawnCli(args, env).done
}

test('CLI help documents new plan subcommands, flags, and ask --plan --wait', async () => {
  const [planHelp, activityHelp, deleteHelp, exportHelp, askHelp, badSub] = await Promise.all([
    sa(['plan', '--help']),
    sa(['plan', 'activity', '--help']),
    sa(['plan', 'delete', '--help']),
    sa(['plan', 'export', '--help']),
    sa(['ask', '--help']),
    sa(['plan', 'unknown-sub']),
  ])

  assert.equal(planHelp.code, 0, planHelp.err)
  for (const sub of ['activity', 'archive', 'unarchive', 'delete', 'export']) {
    assert.match(planHelp.out, new RegExp(`\\b${sub}\\b`))
  }

  assert.equal(activityHelp.code, 0, activityHelp.err)
  assert.match(activityHelp.out, /--follow/)
  assert.match(activityHelp.out, /--after/)
  assert.match(activityHelp.out, /--timeout/)

  assert.equal(deleteHelp.code, 0, deleteHelp.err)
  assert.match(deleteHelp.out, /--yes/)

  assert.equal(exportHelp.code, 0, exportHelp.err)
  assert.match(exportHelp.out, /--write-to-project/)

  assert.equal(askHelp.code, 0, askHelp.err)
  assert.match(askHelp.out, /--plan 12 --wait/)

  assert.equal(badSub.code, 64)
  assert.match(badSub.err, /activity.*archive.*unarchive.*delete.*export/)
})

test('plan archive, unarchive, export (stdout & --write-to-project), and delete work end to end against Hub', async (t) => {
  const projectDir = tempDir('sa-plan-export-proj-')
  const h = await clientHub(t, {
    overrides: {
      projects: [{ name: 'demo', kind: 'local', path: projectDir }],
      planSessions: new ScriptedPlanSessions(() => {}),
    },
  })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  const created = await h.call('/api/v1/plans/create', {
    title: 'Lifecycle Plan',
    slug: 'lifecycle-plan',
    project: 'demo',
    bodyMarkdown: '# Lifecycle Plan\n\nDetails here.',
    steps: [{ stepKey: 'S1', title: 'Step one' }],
  })
  assert.equal(created.status, 200)
  const planId = created.body.plan.id as number

  // Export to stdout and --json
  const [exportMd, exportJson, exportWrite] = await Promise.all([
    sa(['plan', 'export', 'lifecycle-plan'], env),
    sa(['plan', 'export', String(planId), '--json'], env),
    sa(['plan', 'export', String(planId), '--write-to-project'], env),
  ])
  assert.equal(exportMd.code, 0, exportMd.err)
  assert.match(exportMd.out, /# Lifecycle Plan/)
  assert.match(exportMd.out, /Details here\./)

  assert.equal(exportJson.code, 0, exportJson.err)
  const exportPayload = JSON.parse(exportJson.out) as {
    planId: number
    slug: string
    markdown: string
    suggestedFilename: string
  }
  assert.equal(exportPayload.planId, planId)
  assert.equal(exportPayload.suggestedFilename, 'lifecycle-plan.md')
  assert.match(exportPayload.markdown, /# Lifecycle Plan/)

  assert.equal(exportWrite.code, 0, exportWrite.err)
  const writtenPath = exportWrite.out.trim()
  assert.ok(writtenPath.endsWith(join('.superagent', 'plans', 'lifecycle-plan.md')), writtenPath)
  const diskMd = readFileSync(writtenPath, 'utf8')
  assert.match(diskMd, /# Lifecycle Plan/)

  // Archive hides from default plan list, still visible with --all.
  const archived = await sa(['plan', 'archive', String(planId), '--json'], env)
  assert.equal(archived.code, 0, archived.err)
  assert.equal(JSON.parse(archived.out).plan.status, 'archived')

  const [listDefault, listAll] = await Promise.all([
    sa(['plan', 'list', '--json'], env),
    sa(['plan', 'list', '--all', '--json'], env),
  ])
  assert.equal(listDefault.code, 0, listDefault.err)
  assert.equal(JSON.parse(listDefault.out).length, 0)
  assert.equal(listAll.code, 0, listAll.err)
  assert.equal(JSON.parse(listAll.out).length, 1)

  // Unarchive restores plan to default plan list.
  const unarchived = await sa(['plan', 'unarchive', 'lifecycle-plan'], env)
  assert.equal(unarchived.code, 0, unarchived.err)
  assert.match(unarchived.out, new RegExp(`plan ${planId}\\s+pending_review\\s+lifecycle-plan`))

  const listAfterRestore = await sa(['plan', 'list', '--json'], env)
  assert.equal(listAfterRestore.code, 0, listAfterRestore.err)
  assert.equal(JSON.parse(listAfterRestore.out).length, 1)

  // Delete with --yes removes plan immediately.
  const deleted = await sa(['plan', 'delete', String(planId), '--yes', '--json'], env)
  assert.equal(deleted.code, 0, deleted.err)
  const delPayload = JSON.parse(deleted.out) as { deleted: boolean; planId: number; slug: string }
  assert.equal(delPayload.deleted, true)
  assert.equal(delPayload.planId, planId)
  assert.equal(delPayload.slug, 'lifecycle-plan')

  const listAfterDelete = await sa(['plan', 'list', '--all', '--json'], env)
  assert.equal(listAfterDelete.code, 0, listAfterDelete.err)
  assert.equal(JSON.parse(listAfterDelete.out).length, 0)
})

test('plan delete prompts in interactive TTY without --yes and respects cancellation', async () => {
  const calls: { op: string; body: unknown }[] = []
  const fakeApi = {
    call: async (op: string, body?: unknown) => {
      calls.push({ op, body })
      return { deleted: true, planId: 12, slug: 'my-plan' }
    },
  } as unknown as Client

  const baseOpts = (overrides: Partial<Opts> = {}): Opts =>
    ({
      json: false,
      help: false,
      version: false,
      wait: false,
      follow: false,
      rotate: false,
      force: false,
      'no-start': false,
      'no-project': false,
      link: false,
      yes: false,
      'run-prerequisites': false,
      'skip-setup': false,
      all: false,
      'token-stdin': false,
      'readonly-debug': false,
      'stop-running': false,
      'write-to-project': false,
      ...overrides,
    }) as Opts

  const origStdin = process.stdin
  const origStderrWrite = process.stderr.write.bind(process.stderr)
  const origLog = console.log
  const logs: string[] = []
  let stderr = ''
  console.log = (...args: unknown[]) => logs.push(args.join(' '))
  process.stderr.write = ((chunk: unknown) => {
    stderr += String(chunk)
    return true
  }) as typeof process.stderr.write

  try {
    // Decline in TTY -> exit 1 without calling plans/delete.
    const declineStream = Readable.from(['n\n']) as unknown as typeof process.stdin
    Object.defineProperty(declineStream, 'isTTY', { value: true, configurable: true })
    Object.defineProperty(process, 'stdin', { value: declineStream, configurable: true })

    const cancelCode = await cliPlan(fakeApi, baseOpts({ yes: false }), ['delete', '12'])
    assert.equal(cancelCode, 1)
    assert.equal(calls.length, 0)
    assert.equal(logs.includes('cancelled'), false)
    assert.match(stderr, /cancelled/)

    // Confirm with 'y' in TTY -> calls plans/delete and exits 0.
    const confirmStream = Readable.from(['y\n']) as unknown as typeof process.stdin
    Object.defineProperty(confirmStream, 'isTTY', { value: true, configurable: true })
    Object.defineProperty(process, 'stdin', { value: confirmStream, configurable: true })

    const confirmCode = await cliPlan(fakeApi, baseOpts({ yes: false }), ['delete', '12'])
    assert.equal(confirmCode, 0)
    assert.deepEqual(calls, [{ op: 'plans/delete', body: { planId: 12 } }])
  } finally {
    Object.defineProperty(process, 'stdin', { value: origStdin, configurable: true })
    process.stderr.write = origStderrWrite
    console.log = origLog
  }
})

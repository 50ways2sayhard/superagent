import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { existsSync, mkdirSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { PassThrough, Writable } from 'node:stream'
import { test } from 'node:test'
import { UsageError } from '../../clients/cli/client.ts'
import type { Client } from '../../clients/cli/client.ts'
import { pause } from '../../clients/cli/commands/admin.ts'
import { cron } from '../../clients/cli/commands/cron.ts'
import { plan } from '../../clients/cli/commands/governance.ts'
import { hooks } from '../../clients/cli/commands/hooks.ts'
import { projects, roles } from '../../clients/cli/commands/inspect.ts'
import { integrations } from '../../clients/cli/commands/integrations.ts'
import { plugin } from '../../clients/cli/commands/plugin.ts'
import { close, rewind, stop } from '../../clients/cli/commands/tasks.ts'
import { confirmAction, promptYesNo } from '../../clients/cli/confirm.ts'
import { commandUsage, parse, type Opts } from '../../clients/cli/options.ts'
import { tempDir } from '../support/tmp.ts'

const CLI = resolve(import.meta.dirname, '../../clients/cli/main.ts')

function baseOpts(overrides: Partial<Opts> = {}): Opts {
  return {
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
    logout: false,
    offline: false,
    'main-session': false,
    active: false,
    fresh: false,
    'stop-running': false,
    'api-key-stdin': false,
    'skip-agents': false,
    'agents-only': false,
    local: false,
    enabled: false,
    disabled: false,
    ...overrides,
  } as Opts
}

function makeTtyInput(isTTY = true): PassThrough & { isTTY: boolean } {
  const stream = new PassThrough() as PassThrough & { isTTY: boolean }
  stream.isTTY = isTTY
  return stream
}

function makeCaptureOutput(): { stream: Writable; text: () => string } {
  let buf = ''
  const stream = new Writable({
    write(chunk, _enc, cb) {
      buf += String(chunk)
      cb()
    },
  })
  return { stream, text: () => buf }
}

async function withMockStdio<T>(
  opts: { isTTY: boolean; answer?: string },
  fn: () => Promise<T>,
): Promise<{ result: T; stdout: string; stderr: string }> {
  const origStdin = process.stdin
  const origStderrWrite = process.stderr.write.bind(process.stderr)
  const origLog = console.log
  const origError = console.error

  const fakeStdin = makeTtyInput(opts.isTTY)
  let stdout = ''
  let stderr = ''

  Object.defineProperty(process, 'stdin', { value: fakeStdin, configurable: true })
  process.stderr.write = ((chunk: unknown) => {
    stderr += String(chunk)
    return true
  }) as typeof process.stderr.write
  console.log = (...args: unknown[]) => {
    stdout += `${args.map(String).join(' ')}\n`
  }
  console.error = (...args: unknown[]) => {
    stderr += `${args.map(String).join(' ')}\n`
  }

  if (opts.answer !== undefined) {
    queueMicrotask(() => {
      fakeStdin.write(opts.answer)
      fakeStdin.end()
    })
  } else {
    fakeStdin.end()
  }

  try {
    const result = await fn()
    return { result, stdout, stderr }
  } finally {
    Object.defineProperty(process, 'stdin', { value: origStdin, configurable: true })
    process.stderr.write = origStderrWrite
    console.log = origLog
    console.error = origError
  }
}

test('confirmAction handles --yes, TTY accept/decline, non-TTY fail-fast, and --json without prompting', async () => {
  // 1. --yes bypasses immediately without touching stdin/stderr.
  const outYes = makeCaptureOutput()
  assert.equal(
    await confirmAction({
      yes: true,
      json: false,
      prompt: 'Delete thing?',
      input: makeTtyInput(false),
      output: outYes.stream,
    }),
    true,
  )
  assert.equal(outYes.text(), '')

  // 2. TTY accept ('y' and 'YES').
  for (const answer of ['y\n', 'YES\n']) {
    const input = makeTtyInput(true)
    const out = makeCaptureOutput()
    const p = confirmAction({
      yes: false,
      json: false,
      details: ['Detail line 1'],
      prompt: 'Proceed?',
      input,
      output: out.stream,
    })
    input.write(answer)
    assert.equal(await p, true)
    assert.match(out.text(), /Detail line 1/)
    assert.match(out.text(), /Proceed\? \[y\/N\] /)
    assert.doesNotMatch(out.text(), /cancelled/)
  }

  // 3. TTY decline ('n' and empty Enter) writes cancelled to stderr.
  for (const answer of ['n\n', '\n']) {
    const input = makeTtyInput(true)
    const out = makeCaptureOutput()
    const p = confirmAction({
      yes: false,
      json: false,
      prompt: 'Proceed?',
      input,
      output: out.stream,
    })
    input.write(answer)
    assert.equal(await p, false)
    assert.match(out.text(), /cancelled\n$/)
  }

  // 4. Non-TTY fails fast and instructs caller to pass --yes.
  const outNonTty = makeCaptureOutput()
  assert.equal(
    await confirmAction({
      yes: false,
      json: false,
      details: ['Preview step'],
      prompt: 'Proceed?',
      input: makeTtyInput(false),
      output: outNonTty.stream,
    }),
    false,
  )
  assert.match(outNonTty.text(), /Preview step/)
  assert.match(outNonTty.text(), /--yes/)

  // 5. --json never prompts even on TTY and emits machine-readable confirmationRequired JSON.
  const {
    result: jsonConfirmed,
    stdout,
    stderr,
  } = await withMockStdio({ isTTY: true }, () =>
    confirmAction({
      yes: false,
      json: true,
      prompt: 'Proceed?',
      jsonData: { target: 'demo' },
    }),
  )
  assert.equal(jsonConfirmed, false)
  assert.equal(stderr, '')
  const parsed = JSON.parse(stdout) as {
    ok: boolean
    confirmationRequired: boolean
    target: string
  }
  assert.equal(parsed.ok, false)
  assert.equal(parsed.confirmationRequired, true)
  assert.equal(parsed.target, 'demo')
})

test('promptYesNo exits 130 on both SIGINT and SIGTERM via main.ts', async () => {
  const runSignalCase = (signal: 'SIGINT' | 'SIGTERM') =>
    new Promise<number | null>((resolveDone) => {
      const child = spawn(
        process.execPath,
        [
          '--no-warnings',
          '--input-type=module',
          '-e',
          `Object.defineProperty(process.stdin, 'isTTY', { value: true, configurable: true });
           const origWrite = process.stderr.write.bind(process.stderr);
           let sent = false;
           process.stderr.write = (chunk, ...rest) => {
             if (!sent && String(chunk).includes('[y/N]')) {
               sent = true;
               setImmediate(() => process.kill(process.pid, ${JSON.stringify(signal)}));
             }
             return origWrite(chunk, ...rest);
           };
           process.argv = [process.execPath, ${JSON.stringify(CLI)}, 'pause', '--hub', 'http://127.0.0.1:1', '--token', 'tok'];
           await import(${JSON.stringify(CLI)});`,
        ],
        {
          env: { ...process.env, SA_CLIENT_CONFIG: join(tempDir('sa-sig-'), 'client.json') },
          stdio: ['pipe', 'pipe', 'pipe'],
        },
      )
      child.on('close', (code) => resolveDone(code))
    })

  const [sigintCode, sigtermCode] = await Promise.all([
    runSignalCase('SIGINT'),
    runSignalCase('SIGTERM'),
  ])
  assert.equal(sigintCode, 130)
  assert.equal(sigtermCode, 130)
})

test('promptYesNo writes a newline and returns false on EOF without throwing', async () => {
  const sigintBefore = process.listenerCount('SIGINT')
  const sigtermBefore = process.listenerCount('SIGTERM')
  const input = makeTtyInput(true)
  const out = makeCaptureOutput()
  const p = promptYesNo('Proceed?', { input, output: out.stream })
  input.end()
  assert.equal(await p, false)
  assert.match(out.text(), /^Proceed\? \[y\/N\] /)
  assert.match(out.text(), /\n$/)
  assert.equal(process.listenerCount('SIGINT'), sigintBefore)
  assert.equal(process.listenerCount('SIGTERM'), sigtermBefore)
})

test('destructive Hub commands guard mutations across TTY, non-TTY, --json, and --yes', async () => {
  const calls: Array<{ op: string; body: unknown }> = []
  const fakeApi = {
    call: async (op: string, body?: unknown) => {
      calls.push({ op, body })
      if (op === 'plans/cancel') {
        return { plan: { id: 12, status: 'cancelled', slug: 'p12' } }
      }
      if (op === 'projects/save') return { projects: [] }
      if (op === 'roles/save') return { roles: [] }
      if (op === 'stop') return { ok: true }
      if (op === 'pause') return { paused: true }
      return {}
    },
  } as unknown as Client

  // plan cancel --stop-running: non-TTY blocks, TTY decline blocks, TTY accept runs
  const planNonTty = await withMockStdio({ isTTY: false }, () =>
    plan(fakeApi, baseOpts({ 'stop-running': true }), ['cancel', '12']),
  )
  assert.equal(planNonTty.result, 1)
  assert.match(planNonTty.stderr, /--yes/)
  assert.equal(calls.length, 0)

  const planDecline = await withMockStdio({ isTTY: true, answer: 'n\n' }, () =>
    plan(fakeApi, baseOpts({ 'stop-running': true }), ['cancel', '12']),
  )
  assert.equal(planDecline.result, 1)
  assert.equal(planDecline.stdout, '')
  assert.match(planDecline.stderr, /stop its running tickets/)
  assert.match(planDecline.stderr, /cancelled/)
  assert.equal(calls.length, 0)

  const planAccept = await withMockStdio({ isTTY: true, answer: 'y\n' }, () =>
    plan(fakeApi, baseOpts({ 'stop-running': true }), ['cancel', '12']),
  )
  assert.equal(planAccept.result, 0)
  assert.equal(calls.at(-1)?.op, 'plans/cancel')

  // ticket stop: non-TTY blocks, TTY accept runs
  calls.length = 0
  const stopNonTty = await withMockStdio({ isTTY: false }, () =>
    stop(fakeApi, baseOpts(), ['T-1234']),
  )
  assert.equal(stopNonTty.result, 1)
  assert.equal(calls.length, 0)

  const stopAccept = await withMockStdio({ isTTY: true, answer: 'y\n' }, () =>
    stop(fakeApi, baseOpts(), ['T-1234']),
  )
  assert.equal(stopAccept.result, 0)
  assert.equal(calls.at(-1)?.op, 'stop')

  // projects remove: non-TTY blocks, TTY decline writes cancelled to stderr
  calls.length = 0
  const projDecline = await withMockStdio({ isTTY: true, answer: '\n' }, () =>
    projects(fakeApi, baseOpts(), ['remove', 'backend']),
  )
  assert.equal(projDecline.result, 1)
  assert.equal(projDecline.stdout, '')
  assert.match(projDecline.stderr, /cancelled/)
  assert.equal(calls.length, 0)

  // roles remove: --force does NOT bypass confirmation; requires --yes in non-TTY
  calls.length = 0
  const roleForceOnly = await withMockStdio({ isTTY: false }, () =>
    roles(fakeApi, baseOpts({ force: true }), ['remove', 'eng']),
  )
  assert.equal(roleForceOnly.result, 1)
  assert.match(roleForceOnly.stderr, /--yes/)
  assert.equal(calls.length, 0)

  const roleForceYes = await withMockStdio({ isTTY: false }, () =>
    roles(fakeApi, baseOpts({ force: true, yes: true }), ['remove', 'eng']),
  )
  assert.equal(roleForceYes.result, 0)
  assert.deepEqual(calls.at(-1), { op: 'roles/save', body: { delete: 'eng', force: true } })

  // pause: non-TTY blocks, TTY decline writes cancelled to stderr (not stdout), TTY accept runs
  calls.length = 0
  const pauseNonTty = await withMockStdio({ isTTY: false }, () => pause(fakeApi, baseOpts()))
  assert.equal(pauseNonTty.result, 1)
  assert.equal(calls.length, 0)

  const pauseDecline = await withMockStdio({ isTTY: true, answer: 'n\n' }, () =>
    pause(fakeApi, baseOpts()),
  )
  assert.equal(pauseDecline.result, 1)
  assert.equal(pauseDecline.stdout, '')
  assert.match(pauseDecline.stderr, /cancelled/)
  assert.equal(calls.length, 0)

  const pauseAccept = await withMockStdio({ isTTY: true, answer: 'y\n' }, () =>
    pause(fakeApi, baseOpts()),
  )
  assert.equal(pauseAccept.result, 0)
  assert.equal(calls.at(-1)?.op, 'pause')
})

test('ticket close never swallows pre-check failures and ticket rewind uses shared confirmAction', async () => {
  // 1. Pre-check throws -> non-TTY fails fast without calling close.
  const calls: string[] = []
  const failingLookupApi = {
    call: async (op: string) => {
      calls.push(op)
      if (op === 'tickets') throw new Error('hub 503 unavailable')
      return {}
    },
  } as unknown as Client

  const nonTtyFail = await withMockStdio({ isTTY: false }, () =>
    close(failingLookupApi, baseOpts(), ['T-999']),
  )
  assert.equal(nonTtyFail.result, 1)
  assert.match(nonTtyFail.stderr, /hub 503 unavailable/)
  assert.match(nonTtyFail.stderr, /--yes/)
  assert.deepEqual(calls, ['tickets'])

  // 2. Pre-check throws + --json -> emits confirmationRequired JSON without closing.
  calls.length = 0
  const jsonFail = await withMockStdio({ isTTY: true }, () =>
    close(failingLookupApi, baseOpts({ json: true }), ['T-999']),
  )
  assert.equal(jsonFail.result, 1)
  const jsonBody = JSON.parse(jsonFail.stdout) as {
    ok: boolean
    confirmationRequired: boolean
    lookupError: string
  }
  assert.equal(jsonBody.ok, false)
  assert.equal(jsonBody.confirmationRequired, true)
  assert.match(jsonBody.lookupError, /hub 503 unavailable/)
  assert.deepEqual(calls, ['tickets'])

  // 3. Pre-check throws + TTY decline -> does not close; TTY accept -> closes.
  calls.length = 0
  const ttyDecline = await withMockStdio({ isTTY: true, answer: 'n\n' }, () =>
    close(failingLookupApi, baseOpts(), ['T-999']),
  )
  assert.equal(ttyDecline.result, 1)
  assert.match(ttyDecline.stderr, /warning: could not verify/)
  assert.match(ttyDecline.stderr, /cancelled/)
  assert.deepEqual(calls, ['tickets'])

  calls.length = 0
  const ttyAccept = await withMockStdio({ isTTY: true, answer: 'y\n' }, () =>
    close(failingLookupApi, baseOpts(), ['T-999']),
  )
  assert.equal(ttyAccept.result, 0)
  assert.deepEqual(calls, ['tickets', 'close'])

  // 4. Working ticket in non-TTY without --yes fails fast.
  calls.length = 0
  const workingApi = {
    call: async (op: string) => {
      calls.push(op)
      if (op === 'tickets') return { tickets: [{ id: 'T-WORK', phase: 'working' }] }
      return {}
    },
  } as unknown as Client
  const workingNonTty = await withMockStdio({ isTTY: false }, () =>
    close(workingApi, baseOpts(), ['T-WORK']),
  )
  assert.equal(workingNonTty.result, 1)
  assert.match(workingNonTty.stderr, /working/)
  assert.match(workingNonTty.stderr, /--yes/)
  assert.deepEqual(calls, ['tickets'])

  // 5. ticket rewind with uncommitted changes: non-TTY blocks without --yes, TTY decline writes cancelled to stderr.
  calls.length = 0
  const rewindApi = {
    call: async (op: string) => {
      calls.push(op)
      if (op === 'tickets/checkpoints') {
        return {
          ticketId: 'T-RW',
          isGitWorkspace: true,
          hasUncommittedChanges: true,
          checkpoints: [{ id: 'cp_1', ticketId: 'T-RW', ref: 'abc', kind: 'turn', createdAt: 1 }],
        }
      }
      return {
        ok: true,
        ticketId: 'T-RW',
        restoredCheckpoint: { id: 'cp_1' },
        safetyCheckpoint: { id: 'cp_2' },
      }
    },
  } as unknown as Client
  const rwNonTty = await withMockStdio({ isTTY: false }, () =>
    rewind(rewindApi, baseOpts(), ['T-RW']),
  )
  assert.equal(rwNonTty.result, 1)
  assert.match(rwNonTty.stderr, /--yes/)
  assert.deepEqual(calls, ['tickets/checkpoints'])

  calls.length = 0
  const rwDecline = await withMockStdio({ isTTY: true, answer: 'n\n' }, () =>
    rewind(rewindApi, baseOpts(), ['T-RW']),
  )
  assert.equal(rwDecline.result, 1)
  assert.equal(rwDecline.stdout, '')
  assert.match(rwDecline.stderr, /cancelled/)
  assert.deepEqual(calls, ['tickets/checkpoints'])
})

test('plugin install, setup, update, and remove preview commands and confirm inline on TTY', async () => {
  const hubDir = tempDir('sa-plug-confirm-hub-')
  const srcDir = tempDir('sa-plug-confirm-src-')
  mkdirSync(srcDir, { recursive: true })
  writeFileSync(
    join(srcDir, 'index.mjs'),
    `import { createInterface } from 'node:readline'
createInterface({ input: process.stdin }).on('line', (l) => {
  const msg = JSON.parse(l)
  if (msg.method === 'initialize') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 'sa-ext/v1', plugin: { name: 'confirm-plug', version: '1.0.0', sourceName: 'confirmplug' }, capabilities: { notices: true } } }) + '\\n')
  } else if (msg.method === 'health/check') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { ok: true, summary: 'ok' } }) + '\\n')
  }
})
`,
    'utf8',
  )
  writeFileSync(
    join(srcDir, 'setup.mjs'),
    `import { writeFileSync } from 'node:fs'
writeFileSync('setup-ran.txt', 'yes\\n', 'utf8')
`,
    'utf8',
  )
  writeFileSync(
    join(srcDir, 'plugin.yaml'),
    `id: confirm-plug
name: Confirm Plug
version: 1.0.0
sourceName: confirmplug
prerequisites:
  - id: fake-cli
    command: definitely-not-a-real-binary-xyz-999
    label: Fake CLI
    install:
      linux: echo install-fake-cli
      darwin: echo install-fake-cli
setup:
  steps:
    - label: Create setup marker
      command: ${process.execPath}
      args: [./setup.mjs]
entry:
  command: ${process.execPath}
  args: [./index.mjs]
capabilities:
  notices: true
`,
    'utf8',
  )

  const localOpts = (overrides: Partial<Opts> = {}) =>
    baseOpts({ dir: hubDir, local: true, ...overrides })

  // 1. plugin install on TTY: decline aborts without installing or re-printing re-run hint.
  const installDecline = await withMockStdio({ isTTY: true, answer: 'n\n' }, () =>
    plugin(localOpts(), ['install', srcDir]),
  )
  assert.equal(installDecline.result, 1)
  assert.match(installDecline.stderr, /\[setup\] Create setup marker:/)
  assert.match(installDecline.stderr, /cancelled/)
  assert.equal(existsSync(join(hubDir, 'plugins', 'confirm-plug')), false)

  // 2. plugin install on TTY: accept executes inline in a single invocation.
  const installAccept = await withMockStdio({ isTTY: true, answer: 'y\n' }, () =>
    plugin(localOpts(), ['install', srcDir]),
  )
  assert.equal(installAccept.result, 0, installAccept.stderr)
  assert.match(installAccept.stderr, /\[setup\] Create setup marker:/)
  assert.equal(existsSync(join(hubDir, 'plugins', 'confirm-plug', 'setup-ran.txt')), true)

  // 3. plugin setup without --yes on non-TTY lists setup steps AND missing prerequisite install command.
  rmSync(join(hubDir, 'plugins', 'confirm-plug', 'setup-ran.txt'))
  const setupNonTty = await withMockStdio({ isTTY: false }, () =>
    plugin(localOpts({ 'run-prerequisites': true }), ['setup', 'confirm-plug']),
  )
  assert.equal(setupNonTty.result, 1)
  assert.match(setupNonTty.stderr, /\[prerequisite\] Fake CLI: echo install-fake-cli/)
  assert.match(setupNonTty.stderr, /\[setup\] Create setup marker:/)
  assert.match(setupNonTty.stderr, /--yes/)
  assert.equal(existsSync(join(hubDir, 'plugins', 'confirm-plug', 'setup-ran.txt')), false)

  // 4. plugin setup on TTY prompts inline with setup preview and executes on 'y'.
  const setupAccept = await withMockStdio({ isTTY: true, answer: 'y\n' }, () =>
    plugin(localOpts(), ['setup', 'confirm-plug']),
  )
  assert.equal(setupAccept.result, 0, setupAccept.stderr)
  assert.match(setupAccept.stderr, /\[setup\] Create setup marker:/)
  assert.equal(existsSync(join(hubDir, 'plugins', 'confirm-plug', 'setup-ran.txt')), true)

  // 5. plugin update on TTY prompts inline with setup preview and executes on 'y'.
  rmSync(join(hubDir, 'plugins', 'confirm-plug', 'setup-ran.txt'))
  const updateAccept = await withMockStdio({ isTTY: true, answer: 'y\n' }, () =>
    plugin(localOpts(), ['update', 'confirm-plug']),
  )
  assert.equal(updateAccept.result, 0, updateAccept.stderr)
  assert.match(updateAccept.stderr, /\[setup\] Create setup marker:/)
  assert.equal(existsSync(join(hubDir, 'plugins', 'confirm-plug', 'setup-ran.txt')), true)

  // 6. plugin remove without --yes on non-TTY (even with --force) fails fast and preserves files.
  const rmBlocked = await withMockStdio({ isTTY: false }, () =>
    plugin(localOpts({ force: true }), ['remove', 'confirm-plug']),
  )
  assert.equal(rmBlocked.result, 1)
  assert.match(rmBlocked.stderr, /--yes/)
  assert.equal(existsSync(join(hubDir, 'plugins', 'confirm-plug')), true)

  // 7. plugin remove on TTY accepts 'y' and deletes plugin.
  const rmAccept = await withMockStdio({ isTTY: true, answer: 'y\n' }, () =>
    plugin(localOpts(), ['remove', 'confirm-plug']),
  )
  assert.equal(rmAccept.result, 0, rmAccept.stderr)
  assert.equal(existsSync(join(hubDir, 'plugins', 'confirm-plug')), false)
})

test('all four delete commands enforce confirmAction across TTY, non-TTY, --json, --yes, and --force', async () => {
  const calls: Array<{ op: string; body: unknown }> = []
  const fakeApi = {
    c: { hub: 'http://127.0.0.1:8787' },
    call: async (op: string, body?: unknown) => {
      calls.push({ op, body })
      if (op === 'plans/delete') return { deleted: true, planId: 12, slug: 'my-plan' }
      if (op === 'integrations/delete')
        return { ok: true, deleted: 'github-main', integrations: [] }
      if (op === 'cron/delete') return { jobs: [] }
      if (op === 'hooks/delete') return { hooks: [], configurable: true }
      return {}
    },
  } as unknown as Client

  const cases: Array<{
    label: string
    run: (opts: Opts) => Promise<number>
    expectedOp: string
    expectedBody: Record<string, unknown>
    expectedJsonField: [string, unknown]
  }> = [
    {
      label: 'plan delete',
      run: (opts) => plan(fakeApi, opts, ['delete', '12']),
      expectedOp: 'plans/delete',
      expectedBody: { planId: 12 },
      expectedJsonField: ['planId', 12],
    },
    {
      label: 'integrations delete',
      run: (opts) => integrations(fakeApi, opts, ['delete', 'github-main']),
      expectedOp: 'integrations/delete',
      expectedBody: { id: 'github-main' },
      expectedJsonField: ['integration', 'github-main'],
    },
    {
      label: 'cron delete',
      run: (opts) => cron(fakeApi, opts, ['delete', 'nightly-check']),
      expectedOp: 'cron/delete',
      expectedBody: { job: 'nightly-check' },
      expectedJsonField: ['job', 'nightly-check'],
    },
    {
      label: 'hooks delete',
      run: (opts) => hooks(fakeApi, opts, ['delete', 'notify-done']),
      expectedOp: 'hooks/delete',
      expectedBody: { id: 'notify-done' },
      expectedJsonField: ['hook', 'notify-done'],
    },
  ]

  for (const tc of cases) {
    // 1. TTY decline ('n' and empty Enter) -> exit 1, cancelled on stderr, no API call
    for (const answer of ['n\n', '\n']) {
      calls.length = 0
      const declined = await withMockStdio({ isTTY: true, answer }, () => tc.run(baseOpts()))
      assert.equal(declined.result, 1, `${tc.label} TTY decline should exit 1`)
      assert.equal(declined.stdout, '', `${tc.label} TTY decline should not write stdout`)
      assert.match(declined.stderr, /\[y\/N\]/, `${tc.label} should prompt on stderr`)
      assert.match(declined.stderr, /cancelled/, `${tc.label} should write cancelled to stderr`)
      assert.equal(calls.length, 0, `${tc.label} TTY decline must not call Hub API`)
    }

    // 2. TTY accept ('y' and 'yes') -> exit 0, calls Hub delete API
    for (const answer of ['y\n', 'yes\n']) {
      calls.length = 0
      const accepted = await withMockStdio({ isTTY: true, answer }, () => tc.run(baseOpts()))
      assert.equal(accepted.result, 0, `${tc.label} TTY accept should exit 0`)
      assert.deepEqual(calls, [{ op: tc.expectedOp, body: tc.expectedBody }])
    }

    // 3. Non-TTY without --yes -> exit 1, stderr instructs --yes, no API call
    calls.length = 0
    const nonTty = await withMockStdio({ isTTY: false }, () => tc.run(baseOpts()))
    assert.equal(nonTty.result, 1, `${tc.label} non-TTY without --yes should exit 1`)
    assert.equal(nonTty.stdout, '')
    assert.match(nonTty.stderr, /--yes/, `${tc.label} non-TTY error should mention --yes`)
    assert.equal(calls.length, 0, `${tc.label} non-TTY must not call Hub API`)

    // 4. --json without --yes -> exit 1, confirmation_required JSON on stdout, no API call
    calls.length = 0
    const jsonBlocked = await withMockStdio({ isTTY: true }, () => tc.run(baseOpts({ json: true })))
    assert.equal(jsonBlocked.result, 1, `${tc.label} --json without --yes should exit 1`)
    assert.equal(jsonBlocked.stderr, '')
    const jsonBody = JSON.parse(jsonBlocked.stdout) as Record<string, unknown>
    assert.equal(jsonBody.ok, false)
    assert.equal(jsonBody.code, 'confirmation_required')
    assert.equal(jsonBody.confirmationRequired, true)
    assert.equal(jsonBody[tc.expectedJsonField[0]], tc.expectedJsonField[1])
    assert.equal(calls.length, 0, `${tc.label} --json without --yes must not call Hub API`)

    // 5. --yes bypasses confirmation in non-TTY and --json modes
    calls.length = 0
    const yesBypass = await withMockStdio({ isTTY: false }, () =>
      tc.run(baseOpts({ yes: true, json: true })),
    )
    assert.equal(yesBypass.result, 0, `${tc.label} --yes should succeed in non-TTY --json`)
    assert.deepEqual(calls, [{ op: tc.expectedOp, body: tc.expectedBody }])
  }

  // plan delete --force preserves backward-compatible confirmation bypass in non-TTY
  calls.length = 0
  const planForce = await withMockStdio({ isTTY: false }, () =>
    plan(fakeApi, baseOpts({ force: true }), ['delete', '12']),
  )
  assert.equal(planForce.result, 0)
  assert.deepEqual(calls, [{ op: 'plans/delete', body: { planId: 12 } }])

  // integrations delete --force does NOT bypass confirmation; still requires --yes in non-TTY
  calls.length = 0
  const intForceOnly = await withMockStdio({ isTTY: false }, () =>
    integrations(fakeApi, baseOpts({ force: true }), ['delete', 'github-main']),
  )
  assert.equal(intForceOnly.result, 1)
  assert.match(intForceOnly.stderr, /--yes/)
  assert.equal(calls.length, 0)

  // integrations delete --force --yes proceeds and forwards force: true to Hub
  calls.length = 0
  const intForceYes = await withMockStdio({ isTTY: false }, () =>
    integrations(fakeApi, baseOpts({ force: true, yes: true }), ['delete', 'github-main']),
  )
  assert.equal(intForceYes.result, 0)
  assert.deepEqual(calls, [{ op: 'integrations/delete', body: { id: 'github-main', force: true } }])
})

test('CLI help documents --yes, -y consistently and removes --force confirmation aliases', () => {
  const helpTargets: Array<[string, string?]> = [
    ['plan', 'cancel'],
    ['plan', 'delete'],
    ['integrations', 'delete'],
    ['cron', 'delete'],
    ['hooks', 'delete'],
    ['ticket', 'stop'],
    ['stop'],
    ['ticket', 'close'],
    ['close'],
    ['ticket', 'rewind'],
    ['rewind'],
    ['projects', 'remove'],
    ['roles', 'remove'],
    ['plugin', 'remove'],
    ['pause'],
  ]

  for (const [cmd, subcmd] of helpTargets) {
    const help = commandUsage(cmd, subcmd)
    assert.match(help, /--yes, -y/, `${cmd} ${subcmd ?? ''} help should list --yes, -y`)
  }

  // Duplicate --force confirmation aliases are gone from help and rejected by parse().
  for (const [cmd, subcmd] of [
    ['ticket', 'close'],
    ['close'],
    ['ticket', 'rewind'],
    ['rewind'],
    ['pause'],
  ] as Array<[string, string?]>) {
    assert.doesNotMatch(commandUsage(cmd, subcmd), /--force/)
  }
  assert.throws(() => parse(['pause', '--force']), UsageError)
  assert.throws(() => parse(['ticket', 'close', 'T-1', '--force']), UsageError)
  assert.throws(() => parse(['close', 'T-1', '--force']), UsageError)
  assert.throws(() => parse(['ticket', 'rewind', 'T-1', '--force']), UsageError)
  assert.throws(() => parse(['rewind', 'T-1', '--force']), UsageError)

  // Semantic backend --force overrides remain on integrations delete, roles remove, plugin install, and plugin remove.
  assert.match(commandUsage('integrations', 'delete'), /--force/)
  assert.match(commandUsage('roles', 'remove'), /--force/)
  assert.match(commandUsage('plugin', 'install'), /--force/)
  assert.match(commandUsage('plugin', 'remove'), /--force/)
})

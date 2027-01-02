// Tests for `superagent open <target>` and `--desktop` CLI deep-link handoff.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import test from 'node:test'
import { promisify } from 'node:util'
import { UsageError } from '../../clients/cli/client.ts'
import {
  MAX_DEEP_LINK_PROMPT_LENGTH,
  buildNewTaskDeepLinkUri,
  buildPlanDeepLinkUri,
  buildQuestionDeepLinkUri,
  buildSettingsDeepLinkUri,
  buildThreadDeepLinkUri,
  buildTicketDeepLinkUri,
  resolveDesktopLaunchSpec,
  validateDeepLinkUri,
} from '../../clients/cli/commands/desktop.ts'

const execFileAsync = promisify(execFile)
const CLI_PATH = resolve(import.meta.dirname, '../../clients/cli/main.ts')

interface CliResult {
  code: number
  stdout: string
  stderr: string
}

async function runCli(args: string[], env: NodeJS.ProcessEnv): Promise<CliResult> {
  try {
    const { stdout, stderr } = await execFileAsync(process.execPath, [CLI_PATH, ...args], {
      env: { ...process.env, ...env },
    })
    return { code: 0, stdout, stderr }
  } catch (err) {
    const e = err as { code?: number; stdout?: string; stderr?: string }
    return {
      code: typeof e.code === 'number' ? e.code : 1,
      stdout: e.stdout ?? '',
      stderr: e.stderr ?? '',
    }
  }
}

test('CLI deep-link URI builders and validators enforce scheme, host, control-char, and 8000-char limits', () => {
  assert.equal(buildTicketDeepLinkUri('T-1234abcd'), 'superagent://ticket/T-1234abcd')
  assert.equal(buildPlanDeepLinkUri('auth-refactor'), 'superagent://plan/auth-refactor')
  assert.equal(buildQuestionDeepLinkUri('Q-42'), 'superagent://question/Q-42')
  assert.equal(buildThreadDeepLinkUri('main-session'), 'superagent://thread/main-session')
  assert.equal(buildSettingsDeepLinkUri(), 'superagent://settings')
  assert.equal(buildSettingsDeepLinkUri('providers'), 'superagent://settings/providers')
  assert.equal(
    buildNewTaskDeepLinkUri({
      project: 'superagent-core',
      branch: 'feat/deep-links',
      prompt: 'Fix flaky test',
      issue: 'ENG-142',
      source: 'cli',
    }),
    'superagent://new?project=superagent-core&branch=feat%2Fdeep-links&prompt=Fix%20flaky%20test&issue=ENG-142&source=cli',
  )

  assert.throws(() => validateDeepLinkUri('https://example.com/ticket/1'), UsageError)
  assert.throws(() => validateDeepLinkUri('superagent://unknown/1'), UsageError)
  assert.throws(
    () => buildNewTaskDeepLinkUri({ prompt: 'a'.repeat(MAX_DEEP_LINK_PROMPT_LENGTH + 1) }),
    UsageError,
  )
  assert.throws(() => buildNewTaskDeepLinkUri({ prompt: 'bad\x00prompt' }), UsageError)
  assert.throws(() => buildTicketDeepLinkUri('T-1\nnewline'), UsageError)
})

test('resolveDesktopLaunchSpec selects platform launcher or SA_DESKTOP_OPEN_CMD override', () => {
  assert.deepEqual(resolveDesktopLaunchSpec('superagent://ticket/T-1', 'darwin', {}), {
    command: 'open',
    args: ['superagent://ticket/T-1'],
  })
  assert.deepEqual(resolveDesktopLaunchSpec('superagent://ticket/T-1', 'win32', {}), {
    command: 'cmd',
    args: ['/c', 'start', '', 'superagent://ticket/T-1'],
  })
  assert.deepEqual(resolveDesktopLaunchSpec('superagent://ticket/T-1', 'linux', {}), {
    command: 'xdg-open',
    args: ['superagent://ticket/T-1'],
  })
  assert.deepEqual(
    resolveDesktopLaunchSpec('superagent://ticket/T-1', 'linux', {
      SA_DESKTOP_OPEN_CMD: '/tmp/mock-open',
    }),
    {
      command: '/tmp/mock-open',
      args: ['superagent://ticket/T-1'],
    },
  )
})

test('CLI open and --desktop handoffs work without Hub login and pass canonical URIs to the OS launcher', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-deep-link-cli-'))
  try {
    const logPath = join(dir, 'opened.log')
    const mockOpener = join(dir, 'mock-opener.sh')
    writeFileSync(mockOpener, `#!/bin/sh\nprintf '%s\\n' "$1" >> "${logPath}"\n`, 'utf8')
    chmodSync(mockOpener, 0o755)

    // Deliberately point HOME to empty temp dir with no saved Hub login or SA_HUB/SA_TOKEN.
    const env: NodeJS.ProcessEnv = {
      HOME: dir,
      SA_HUB: '',
      SA_TOKEN: '',
      SA_DESKTOP_OPEN_CMD: mockOpener,
    }

    const r1 = await runCli(['open', 'ticket', 'T-1234abcd'], env)
    assert.equal(r1.code, 0, r1.stderr)
    assert.match(r1.stdout, /superagent:\/\/ticket\/T-1234abcd/)

    const r2 = await runCli(['open', 'plan', '42', '--json'], env)
    assert.equal(r2.code, 0, r2.stderr)
    assert.deepEqual(JSON.parse(r2.stdout), {
      ok: true,
      uri: 'superagent://plan/42',
      launched: true,
    })

    const r3 = await runCli(['open', 'settings', 'providers'], env)
    assert.equal(r3.code, 0, r3.stderr)

    const r4 = await runCli(['open', 'superagent://question/Q-99'], env)
    assert.equal(r4.code, 0, r4.stderr)

    const r5 = await runCli(
      [
        'ask',
        'fix',
        'flaky',
        'test',
        '--scope',
        'web',
        '--branch',
        'main',
        '--issue',
        'ENG-142',
        '--desktop',
      ],
      env,
    )
    assert.equal(r5.code, 0, r5.stderr)

    const r6 = await runCli(['ticket', 'open', 'T-555'], env)
    assert.equal(r6.code, 0, r6.stderr)

    const r7 = await runCli(['ticket', 'messages', 'T-556', '--desktop'], env)
    assert.equal(r7.code, 0, r7.stderr)

    const r8 = await runCli(['plan', 'open', 'auth-refactor'], env)
    assert.equal(r8.code, 0, r8.stderr)

    const r9 = await runCli(['plan', 'show', '12', '--desktop'], env)
    assert.equal(r9.code, 0, r9.stderr)

    // Combining --desktop with --wait must exit 64 (UsageError).
    const rBad = await runCli(['ask', 'fix', 'bug', '--desktop', '--wait'], env)
    assert.equal(rBad.code, 64)
    assert.match(rBad.stderr, /--desktop cannot be combined with --wait/)

    const opened = readFileSync(logPath, 'utf8').trim().split('\n')
    assert.deepEqual(opened, [
      'superagent://ticket/T-1234abcd',
      'superagent://plan/42',
      'superagent://settings/providers',
      'superagent://question/Q-99',
      'superagent://new?project=web&branch=main&prompt=fix%20flaky%20test&issue=ENG-142&source=cli',
      'superagent://ticket/T-555',
      'superagent://ticket/T-556',
      'superagent://plan/auth-refactor',
      'superagent://plan/12',
    ])
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

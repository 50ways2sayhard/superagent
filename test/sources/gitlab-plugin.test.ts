// Unit, subprocess, and standalone CLI copy tests for `plugins/gitlab/` (`sa-ext/v1`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { chmodSync, existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import {
  normalizeGitLabWebhook,
  normalizeHost,
  parseWatchedMrRef,
  probeGitLab,
  // @ts-expect-error standalone zero-dep ESM plugin module without generated .d.mts
} from '../../plugins/gitlab/gitlab.mjs'
import { PluginDriverManager } from '../../src/adapters/sources/plugin/driver.ts'
import { validateIntegrationConfig } from '../../src/config/integrations.ts'
import { tempDir } from '../support/tmp.ts'

const GITLAB_PLUGIN_DIR = resolve(import.meta.dirname, '../../plugins/gitlab')
const GITLAB_PLUGIN_ENTRY = resolve(GITLAB_PLUGIN_DIR, 'index.mjs')
const CLI_MAIN = resolve(import.meta.dirname, '../../clients/cli/main.ts')

function runCli(args: string[]): Promise<{ code: number; stdout: string; stderr: string }> {
  return new Promise((res) => {
    execFile(
      process.execPath,
      ['--no-warnings', CLI_MAIN, ...args],
      { timeout: 10_000 },
      (err, stdout, stderr) => {
        const code =
          err && typeof (err as { code?: unknown }).code === 'number'
            ? (err as { code: number }).code
            : 0
        res({ code, stdout: String(stdout ?? ''), stderr: String(stderr ?? '') })
      },
    )
  })
}

async function waitFor(fn: () => boolean, label: string, timeoutMs = 6_000): Promise<void> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (fn()) return
    await new Promise((r) => setTimeout(r, 30))
  }
  throw new Error(`timed out waiting for ${label}`)
}

function writeFakeGlab(
  dir: string,
  stateFile: string,
  replyLogFile: string,
  notesPollLogFile: string,
): string {
  const binPath = join(dir, 'fake-glab')
  writeFileSync(
    binPath,
    `#!/usr/bin/env node
import { appendFileSync, readFileSync } from 'node:fs'

const args = process.argv.slice(2)
const state = JSON.parse(readFileSync(${JSON.stringify(stateFile)}, 'utf8'))

if (state.authFail) {
  process.stderr.write('401 Unauthorized: run glab auth login\\n')
  process.exit(1)
}

const isPost = args.includes('-X') && args.includes('POST')
const endpoint = args[1] || ''
if (isPost) {
  let body = ''
  for await (const chunk of process.stdin) body += chunk
  appendFileSync(${JSON.stringify(replyLogFile)}, JSON.stringify({ endpoint, body: JSON.parse(body || '{}') }) + '\\n')
  process.stdout.write(JSON.stringify({ id: 777 }) + '\\n')
  process.exit(0)
}

if (endpoint === 'user') {
  process.stdout.write(JSON.stringify({ username: 'alice', name: 'Alice Chen' }) + '\\n')
  process.exit(0)
}
if (endpoint.includes('/notes')) {
  appendFileSync(${JSON.stringify(notesPollLogFile)}, 'poll\\n')
  process.stdout.write(JSON.stringify(state.notes || []) + '\\n')
  process.exit(0)
}
if (endpoint.includes('/merge_requests/908')) {
  process.stdout.write(JSON.stringify(state.mr) + '\\n')
  process.exit(0)
}
process.stdout.write('[]\\n')
`,
    'utf8',
  )
  chmodSync(binPath, 0o755)
  return binPath
}

test('gitlab helper normalizes hosts, MR refs, and webhooks (token check, MR merge, note mention, pipeline, allowedEvents)', () => {
  assert.deepEqual(normalizeHost('git.corp.internal'), {
    host: 'git.corp.internal',
    origin: 'https://git.corp.internal',
    apiBase: 'https://git.corp.internal/api/v4',
  })
  assert.equal(normalizeHost('http://127.0.0.1:9999/').origin, 'http://127.0.0.1:9999')
  assert.deepEqual(parseWatchedMrRef('ios/growth!908'), { projectPath: 'ios/growth', mrIid: 908 })
  assert.equal(parseWatchedMrRef('invalid'), null)

  // Missing webhookSecret fails closed with 401 unless allowUnauthenticated is explicitly true
  const missingSecret = normalizeGitLabWebhook('gl-1', {}, Buffer.from('{}'), {}, {})
  assert.equal(missingSecret.status, 401)
  const optInUnauth = normalizeGitLabWebhook(
    'gl-1',
    { 'x-gitlab-event': 'Pipeline Hook' },
    Buffer.from(
      JSON.stringify({
        object_kind: 'pipeline',
        object_attributes: { id: 77, status: 'success', ref: 'main' },
      }),
    ),
    { allowUnauthenticated: true },
    {},
  )
  assert.equal(optInUnauth.status, 200)

  // Invalid webhook token -> 401
  const bad = normalizeGitLabWebhook(
    'gl-1',
    { 'x-gitlab-token': 'wrong' },
    Buffer.from('{}'),
    {},
    { webhookSecret: 'sec' },
  )
  assert.equal(bad.status, 401)

  // Merged MR -> notice + thread_closed
  const mrRes = normalizeGitLabWebhook(
    'gl-1',
    { 'x-gitlab-token': 'sec', 'x-gitlab-event': 'Merge Request Hook' },
    Buffer.from(
      JSON.stringify({
        object_kind: 'merge_request',
        project: { path_with_namespace: 'ios/growth' },
        user: { username: 'alice' },
        object_attributes: {
          iid: 908,
          state: 'merged',
          title: 'Fix banner',
          updated_at: '2026-01-01T00:00:00Z',
        },
      }),
    ),
    { allowedEvents: ['merged', 'comment'] },
    { webhookSecret: 'sec' },
  )
  assert.equal(mrRes.status, 200)
  assert.equal(mrRes.notices[0].eventType, 'merged')
  assert.equal(mrRes.notices[0].merged, true)
  assert.equal(mrRes.channelEvents[0].kind, 'thread_closed')

  // Note mentioning @bot -> notice + channelEvent(mention)
  const noteRes = normalizeGitLabWebhook(
    'gl-1',
    { 'x-gitlab-token': 'sec', 'x-gitlab-event': 'Note Hook' },
    Buffer.from(
      JSON.stringify({
        object_kind: 'note',
        project: { path_with_namespace: 'ios/growth' },
        user: { username: 'bob', name: 'Bob' },
        merge_request: { iid: 908, title: 'Fix banner' },
        object_attributes: { id: 55, note: '@superbot please check', system: false },
      }),
    ),
    { botLogin: 'superbot' },
    { webhookSecret: 'sec' },
  )
  assert.equal(noteRes.status, 200)
  assert.equal(noteRes.notices[0].eventType, 'comment')
  assert.equal(noteRes.channelEvents[0].addressed, 'mention')
  assert.deepEqual(noteRes.channelEvents[0].replyAddress, { projectPath: 'ios/growth', mrIid: 908 })

  // Filtered pipeline event
  const pipeRes = normalizeGitLabWebhook(
    'gl-1',
    { 'x-gitlab-token': 'sec', 'x-gitlab-event': 'Pipeline Hook' },
    Buffer.from(
      JSON.stringify({
        object_kind: 'pipeline',
        project: { path_with_namespace: 'ios/growth' },
        object_attributes: { id: 88, status: 'failed', ref: 'main' },
      }),
    ),
    { allowedEvents: ['merged'] },
    { webhookSecret: 'sec' },
  )
  assert.equal(pipeRes.status, 200)
  assert.equal(pipeRes.notices.length, 0)
})

test('probeGitLab requires webhookSecret or allowUnauthenticated in webhook_only mode', async () => {
  assert.deepEqual(await probeGitLab({ authMode: 'webhook_only' }, {}), {
    ok: false,
    mode: 'webhook_only',
    setupRequired: true,
    error: 'webhookSecret is not configured',
  })
  assert.deepEqual(
    await probeGitLab({ authMode: 'webhook_only' }, { webhookSecret: 'wh-secret' }),
    { ok: true, mode: 'webhook_only' },
  )
  assert.deepEqual(
    await probeGitLab({ authMode: 'webhook_only', allowUnauthenticated: true }, {}),
    { ok: true, mode: 'webhook_only' },
  )
})

test('gitlab plugin handles missing glab, auth_required, polling transitions, MR reply, webhook, and artifactPatterns', async (t) => {
  const dir = tempDir('sa-gitlab-drv-')
  const stateFile = join(dir, 'state.json')
  const replyLogFile = join(dir, 'replies.jsonl')
  const notesPollLogFile = join(dir, 'notes-polls.log')
  writeFileSync(
    stateFile,
    JSON.stringify({
      authFail: false,
      mr: {
        iid: 908,
        state: 'opened',
        title: 'Growth MR 908',
        web_url: 'https://git.example.com/ios/growth/-/merge_requests/908',
        updated_at: 't1',
      },
      notes: [{ id: 10, body: 'initial note', system: false, author: { username: 'alice' } }],
    }),
  )
  const fakeGlab = writeFakeGlab(dir, stateFile, replyLogFile, notesPollLogFile)

  const notices: Array<{ eventType: string; artifactRef?: string }> = []
  const channelEvents: Array<{ kind: string; text?: string; addressed: string | null }> = []
  const mgr = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    dataRoot: join(dir, 'data'),
    onNoticeEvent: (_cfg, ev) => {
      notices.push({ eventType: ev.eventType, artifactRef: ev.artifactRef })
    },
    onChannelEvent: (_cfg, _meta, ev) => {
      channelEvents.push({ kind: ev.kind, text: ev.text, addressed: ev.addressed })
    },
  })
  t.after(() => mgr.close())

  // 1) Missing glab -> setup_required
  await mgr.sync([
    validateIntegrationConfig({
      id: 'gl-missing',
      kind: 'plugin',
      name: 'GL Missing',
      enabled: true,
      settings: {
        command: process.execPath,
        args: [GITLAB_PLUGIN_ENTRY],
        config: { authMode: 'glab', glabBinary: join(dir, 'no-such-glab') },
      },
    }),
  ])
  await waitFor(
    () => mgr.getStatus('gl-missing').state === 'setup_required',
    'gl-missing setup_required',
  )
  assert.match(mgr.getStatus('gl-missing').remediation?.installCommand ?? '', /brew install glab/)
  assert.doesNotMatch(mgr.getStatus('gl-missing').remediation?.summary ?? '', /[\u4e00-\u9fff]/)

  // 2) Authenticated glab -> connected + baseline silent -> poll detects merge & @mention note + reply + webhook + artifactPatterns
  const glCfg = validateIntegrationConfig({
    id: 'gl-live',
    kind: 'plugin',
    name: 'GL Live',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [GITLAB_PLUGIN_ENTRY],
      config: {
        authMode: 'glab',
        host: 'git.example.com',
        glabBinary: fakeGlab,
        watchedMrs: ['ios/growth!908'],
        pollIntervalSec: 0.5,
        botLogin: 'superbot',
      },
      secrets: { webhookSecret: 'wh-sec' },
    },
  })
  await mgr.sync([glCfg])
  await waitFor(
    () =>
      mgr.getStatus('gl-live').state === 'connected' &&
      /glab.*@alice/.test(mgr.getStatus('gl-live').detail ?? ''),
    'gl-live connected with glab detail',
  )
  const authBegin = await mgr.beginAuth('gl-live')
  assert.equal(authBegin.ok, true)
  assert.equal(authBegin.mode, 'external_cli')
  assert.match(authBegin.loginCommand ?? '', /glab auth login --hostname git\.example\.com/)
  assert.doesNotMatch(authBegin.message ?? '', /[\u4e00-\u9fff]/)
  assert.doesNotMatch(mgr.getStatus('gl-live').detail ?? '', /[\u4e00-\u9fff]/)

  // Wait until at least two notes polls run so poll #1 is guaranteed to have
  // finished seeding the baseline before we mutate state.json (prevents load flakiness).
  await waitFor(
    () =>
      existsSync(notesPollLogFile) &&
      readFileSync(notesPollLogFile, 'utf8').trim().split('\n').filter(Boolean).length >= 2,
    'baseline poll completed',
  )
  assert.equal(notices.length, 0)

  // Mutate MR to merged and append a mention note -> poll emits both
  writeFileSync(
    stateFile,
    JSON.stringify({
      authFail: false,
      mr: {
        iid: 908,
        state: 'merged',
        title: 'Growth MR 908',
        web_url: 'https://git.example.com/ios/growth/-/merge_requests/908',
        updated_at: 't2',
      },
      notes: [
        { id: 10, body: 'initial note', system: false, author: { username: 'alice' } },
        {
          id: 11,
          body: '@superbot MR merged!',
          system: false,
          author: { username: 'bob', name: 'Bob' },
        },
      ],
    }),
  )
  await waitFor(
    () =>
      notices.some((n) => n.eventType === 'merged') &&
      channelEvents.some((e) => e.kind === 'message' && e.addressed === 'mention'),
    'poll detects merge and mention note',
  )

  // Send bidirectional MR note via glab api --input -
  await mgr.sendChannelReply(
    'gl-live',
    { projectPath: 'ios/growth', mrIid: 908 },
    'Ack from SuperAgent',
  )
  const logged = JSON.parse(readFileSync(replyLogFile, 'utf8').trim()) as {
    endpoint: string
    body: { body: string }
  }
  assert.match(logged.endpoint, /merge_requests\/908\/notes/)
  assert.equal(logged.body.body, 'Ack from SuperAgent')

  // Artifact pattern resolves GitLab MR URL synchronously
  const resolved = mgr.resolveArtifact('https://git.example.com/ios/growth/-/merge_requests/908')
  assert.equal(resolved?.threadId, 'gitlab:gl-live:ios/growth!908')

  // Webhook transform routes through PluginDriverManager
  const wh = await mgr.handleWebhook(glCfg, {
    method: 'POST',
    headers: { 'x-gitlab-token': 'wh-sec', 'x-gitlab-event': 'Pipeline Hook' },
    rawBody: Buffer.from(
      JSON.stringify({
        object_kind: 'pipeline',
        project: { path_with_namespace: 'ios/growth' },
        merge_request: { iid: 908 },
        object_attributes: { id: 99, status: 'failed', ref: 'main' },
      }),
    ),
  })
  assert.equal(wh.status, 200)
  await waitFor(
    () => notices.some((n) => n.eventType === 'pipeline_failed'),
    'webhook pipeline_failed notice',
  )

  // 3) Unauthenticated glab -> auth_required + mode-gated webhookTransform
  writeFileSync(stateFile, JSON.stringify({ authFail: true }))
  const glUnauthCfg = validateIntegrationConfig({
    id: 'gl-unauth',
    kind: 'plugin',
    name: 'GL Unauth',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [GITLAB_PLUGIN_ENTRY],
      config: { authMode: 'glab', host: 'git.example.com', glabBinary: fakeGlab },
    },
  })
  const glWhClosedCfg = validateIntegrationConfig({
    id: 'gl-wh-closed',
    kind: 'plugin',
    name: 'GL WH Closed',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [GITLAB_PLUGIN_ENTRY],
      config: { authMode: 'webhook_only' },
    },
  })
  const glWhOptInCfg = validateIntegrationConfig({
    id: 'gl-wh-optin',
    kind: 'plugin',
    name: 'GL WH OptIn',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [GITLAB_PLUGIN_ENTRY],
      config: { authMode: 'webhook_only', allowUnauthenticated: true },
    },
  })
  await mgr.sync([glCfg, glUnauthCfg, glWhClosedCfg, glWhOptInCfg])
  await waitFor(
    () => mgr.getStatus('gl-unauth').state === 'auth_required',
    'gl-unauth auth_required',
  )
  await waitFor(
    () => mgr.getStatus('gl-wh-closed').state === 'setup_required',
    'gl-wh-closed setup_required',
  )
  await waitFor(() => mgr.getStatus('gl-wh-optin').state === 'connected', 'gl-wh-optin connected')

  const glWhClosedStatus = mgr.getStatus('gl-wh-closed')
  assert.deepEqual(glWhClosedStatus.remediation?.missing, ['webhookSecret'])
  assert.doesNotMatch(glWhClosedStatus.detail ?? '', /[\u4e00-\u9fff]/)
  assert.doesNotMatch(glWhClosedStatus.remediation?.summary ?? '', /[\u4e00-\u9fff]/)

  const glWhClosedHealth = await mgr.testConnection(glWhClosedCfg)
  assert.equal(glWhClosedHealth.ok, false)
  assert.equal(glWhClosedHealth.details?.state, 'setup_required')
  assert.deepEqual(
    (glWhClosedHealth.details?.remediation as { missing?: string[] } | undefined)?.missing,
    ['webhookSecret'],
  )
  assert.match(glWhClosedHealth.summary, /webhookSecret/i)
  assert.doesNotMatch(glWhClosedHealth.summary, /[\u4e00-\u9fff]/)

  const glWhOptInHealth = await mgr.testConnection(glWhOptInCfg)
  assert.equal(glWhOptInHealth.ok, true)
  assert.equal(glWhOptInHealth.details?.state, 'ok')
  assert.doesNotMatch(glWhOptInHealth.summary, /[\u4e00-\u9fff]/)

  assert.equal(mgr.getStatus('gl-unauth').callbackUrl, undefined)
  const glUnauthWh = await mgr.handleWebhook(glUnauthCfg, {
    method: 'POST',
    headers: { 'x-gitlab-event': 'Note Hook' },
    rawBody: Buffer.from('{}'),
  })
  assert.equal(glUnauthWh.status, 404)

  const glWhClosedRes = await mgr.handleWebhook(glWhClosedCfg, {
    method: 'POST',
    headers: { 'x-gitlab-event': 'Note Hook' },
    rawBody: Buffer.from('{}'),
  })
  assert.equal(glWhClosedRes.status, 404)

  const glWhOptInRes = await mgr.handleWebhook(glWhOptInCfg, {
    method: 'POST',
    headers: { 'x-gitlab-event': 'Pipeline Hook' },
    rawBody: Buffer.from(
      JSON.stringify({
        object_kind: 'pipeline',
        object_attributes: { id: 100, status: 'success', ref: 'main' },
      }),
    ),
  })
  assert.equal(glWhOptInRes.status, 200)
})

test('plugins/gitlab installs cleanly as a standalone package via superagent plugin install', async () => {
  const hubDir = tempDir('sa-gitlab-cli-install-')
  const inst = await runCli(['plugin', 'install', GITLAB_PLUGIN_DIR, '--dir', hubDir, '--json'])
  assert.equal(inst.code, 0, inst.stderr)
  const instJson = JSON.parse(inst.stdout) as {
    ok: boolean
    plugin: { id: string; sourceName: string }
  }
  assert.equal(instJson.ok, true)
  assert.equal(instJson.plugin.id, 'gitlab')
  assert.equal(instJson.plugin.sourceName, 'gitlab')
})

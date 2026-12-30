// Unit, subprocess, and standalone CLI copy tests for `plugins/webhook/` (`sa-ext/v1`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { createHmac } from 'node:crypto'
import { join, resolve } from 'node:path'
import {
  normalizeGenericWebhook,
  verifyGenericWebhookSecret,
  // @ts-expect-error standalone zero-dep ESM plugin module without generated .d.mts
} from '../../plugins/webhook/webhook.mjs'
import { PluginDriverManager } from '../../src/adapters/sources/plugin/driver.ts'
import { savePlugins, validateIntegrationConfig } from '../../src/config/integrations.ts'
import { serve } from '../../src/server/serve.ts'
import { tempDir } from '../support/tmp.ts'

const WEBHOOK_PLUGIN_DIR = resolve(import.meta.dirname, '../../plugins/webhook')
const WEBHOOK_PLUGIN_ENTRY = resolve(WEBHOOK_PLUGIN_DIR, 'index.mjs')
const GITHUB_PLUGIN_ENTRY = resolve(import.meta.dirname, '../../plugins/github/index.mjs')
const GITLAB_PLUGIN_ENTRY = resolve(import.meta.dirname, '../../plugins/gitlab/index.mjs')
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

async function waitFor(fn: () => boolean, label: string, timeoutMs = 5_000): Promise<void> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (fn()) return
    await new Promise((r) => setTimeout(r, 30))
  }
  throw new Error(`timed out waiting for ${label}`)
}

test('generic webhook helper verifies plain tokens, HMAC-SHA256, allowedEvents, and custom dot paths', () => {
  const body = Buffer.from(
    JSON.stringify({
      id: 'evt-1',
      event: { type: 'deploy.done' },
      meta: { title: 'Prod deploy finished', summary: 'v2.4.1 rolled out', target: 'app@v2.4.1' },
    }),
  )
  const hmac = `sha256=${createHmac('sha256', 'sec-123').update(body).digest('hex')}`

  assert.equal(
    verifyGenericWebhookSecret({ 'x-webhook-secret': 'sec-123' }, body, {}, { secret: 'sec-123' }),
    true,
  )
  assert.equal(
    verifyGenericWebhookSecret(
      { 'x-custom-sig': hmac },
      body,
      { signatureHeader: 'x-custom-sig' },
      { secret: 'sec-123' },
    ),
    true,
  )
  assert.equal(
    verifyGenericWebhookSecret({ 'x-webhook-secret': 'wrong' }, body, {}, { secret: 'sec-123' }),
    false,
  )
  assert.equal(verifyGenericWebhookSecret({}, body, {}, {}), false)
  assert.equal(verifyGenericWebhookSecret({}, body, { allowUnauthenticated: true }, {}), true)

  const missingSecret = normalizeGenericWebhook('ci-hook', {}, body, {}, {})
  assert.equal(missingSecret.status, 401)
  const optInUnauth = normalizeGenericWebhook(
    'ci-hook',
    {},
    body,
    { allowUnauthenticated: true },
    {},
  )
  assert.equal(optInUnauth.status, 200)

  const bad = normalizeGenericWebhook(
    'ci-hook',
    { 'x-webhook-secret': 'wrong' },
    body,
    {},
    { secret: 'sec-123' },
  )
  assert.equal(bad.status, 401)

  const ok = normalizeGenericWebhook(
    'ci-hook',
    { 'x-custom-sig': hmac },
    body,
    {
      signatureHeader: 'x-custom-sig',
      allowedEvents: ['deploy.done'],
      eventField: 'event.type',
      titleField: 'meta.title',
      summaryField: 'meta.summary',
      artifactField: 'meta.target',
    },
    { secret: 'sec-123' },
  )
  assert.equal(ok.status, 200)
  assert.equal(ok.notices.length, 1)
  assert.equal(ok.notices[0].eventType, 'deploy.done')
  assert.equal(ok.notices[0].title, 'Prod deploy finished')
  assert.equal(ok.notices[0].summary, 'v2.4.1 rolled out')
  assert.equal(ok.notices[0].artifactRef, 'app@v2.4.1')
  assert.equal(ok.notices[0].threadId, 'webhook:ci-hook:app@v2.4.1')

  const filtered = normalizeGenericWebhook(
    'ci-hook',
    { 'x-webhook-secret': 'sec-123' },
    Buffer.from(JSON.stringify({ eventType: 'noise' })),
    { allowedEvents: ['deploy.done'] },
    { secret: 'sec-123' },
  )
  assert.equal(filtered.status, 200)
  assert.equal(filtered.notices.length, 0)
})

test('generic webhook plugin connects, exposes callbackUrl, and transforms webhooks into notices', async (t) => {
  const dir = tempDir('sa-webhook-drv-')
  const notices: Array<{ eventType: string; title: string }> = []
  const mgr = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:8787',
    dataRoot: dir,
    onNoticeEvent: (_cfg, ev) => {
      notices.push({ eventType: ev.eventType, title: ev.title })
    },
  })
  t.after(() => mgr.close())

  const cfg = validateIntegrationConfig({
    id: 'custom-ci',
    kind: 'plugin',
    name: 'Custom CI Hook',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [WEBHOOK_PLUGIN_ENTRY],
      config: { signatureHeader: 'x-ci-token', allowedEvents: ['build.ok'] },
      secrets: { secret: 'ci-secret' },
    },
  })
  const openCfg = validateIntegrationConfig({
    id: 'wh-open',
    kind: 'plugin',
    name: 'Open Hook',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [WEBHOOK_PLUGIN_ENTRY],
      config: {},
    },
  })
  const optInCfg = validateIntegrationConfig({
    id: 'wh-optin',
    kind: 'plugin',
    name: 'Opt-In Hook',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [WEBHOOK_PLUGIN_ENTRY],
      config: { allowUnauthenticated: true },
    },
  })
  await mgr.sync([cfg, openCfg, optInCfg])
  await waitFor(() => mgr.getStatus('custom-ci').state === 'connected', 'custom-ci connected')
  await waitFor(() => mgr.getStatus('wh-open').state === 'setup_required', 'wh-open setup_required')
  await waitFor(() => mgr.getStatus('wh-optin').state === 'connected', 'wh-optin connected')
  assert.equal(mgr.getStatus('custom-ci').callbackUrl, 'http://127.0.0.1:8787/webhooks/custom-ci')

  const openStatus = mgr.getStatus('wh-open')
  assert.deepEqual(openStatus.remediation?.missing, ['secret'])
  assert.doesNotMatch(openStatus.detail ?? '', /[\u4e00-\u9fff]/)
  assert.doesNotMatch(openStatus.remediation?.summary ?? '', /[\u4e00-\u9fff]/)

  const openHealth = await mgr.testConnection(openCfg)
  assert.equal(openHealth.ok, false)
  assert.equal(openHealth.details?.state, 'setup_required')
  assert.deepEqual(
    (openHealth.details?.remediation as { missing?: string[] } | undefined)?.missing,
    ['secret'],
  )
  assert.match(openHealth.summary, /secret/i)
  assert.doesNotMatch(openHealth.summary, /[\u4e00-\u9fff]/)

  const configuredHealth = await mgr.testConnection(cfg)
  assert.equal(configuredHealth.ok, true)
  assert.equal(configuredHealth.details?.state, 'ok')
  assert.doesNotMatch(configuredHealth.summary, /[\u4e00-\u9fff]/)

  const optInHealth = await mgr.testConnection(optInCfg)
  assert.equal(optInHealth.ok, true)
  assert.equal(optInHealth.details?.state, 'ok')
  assert.doesNotMatch(optInHealth.summary, /[\u4e00-\u9fff]/)

  const openRejected = await mgr.handleWebhook(openCfg, {
    method: 'POST',
    headers: {},
    rawBody: Buffer.from(JSON.stringify({ id: 'o-1', eventType: 'deploy.done' })),
  })
  assert.equal(openRejected.status, 401)

  const optInAccepted = await mgr.handleWebhook(optInCfg, {
    method: 'POST',
    headers: {},
    rawBody: Buffer.from(
      JSON.stringify({ id: 'o-2', eventType: 'deploy.done', title: 'Opt-in allowed' }),
    ),
  })
  assert.equal(optInAccepted.status, 200)

  const bad = await mgr.handleWebhook(cfg, {
    method: 'POST',
    headers: { 'x-ci-token': 'nope' },
    rawBody: Buffer.from(JSON.stringify({ eventType: 'build.ok' })),
  })
  assert.equal(bad.status, 401)

  const ok = await mgr.handleWebhook(cfg, {
    method: 'POST',
    headers: { 'x-ci-token': 'ci-secret' },
    rawBody: Buffer.from(JSON.stringify({ id: 'b-1', eventType: 'build.ok', title: 'CI Passed' })),
  })
  assert.equal(ok.status, 200)
  await waitFor(
    () => notices.some((n) => n.eventType === 'build.ok' && n.title === 'CI Passed'),
    'notice delivered',
  )
})

test('plugins/webhook installs cleanly as a standalone package via superagent plugin install', async () => {
  const hubDir = tempDir('sa-webhook-cli-install-')
  const inst = await runCli(['plugin', 'install', WEBHOOK_PLUGIN_DIR, '--dir', hubDir, '--json'])
  assert.equal(inst.code, 0, inst.stderr)
  const instJson = JSON.parse(inst.stdout) as {
    ok: boolean
    plugin: { id: string; sourceName: string }
  }
  assert.equal(instJson.ok, true)
  assert.equal(instJson.plugin.id, 'webhook')
  assert.equal(instJson.plugin.sourceName, 'webhook')
})

test('Hub serve() rejects unauthenticated webhooks across bundled GitHub, GitLab, and generic plugins and filters missing GitHub repo', async (t) => {
  const dir = tempDir('sa-hub-fail-closed-')
  const pluginsPath = join(dir, 'plugins.yaml')
  savePlugins(pluginsPath, [
    {
      id: 'gh-poll',
      kind: 'plugin',
      name: 'GH Poll',
      enabled: true,
      settings: {
        command: process.execPath,
        args: [GITHUB_PLUGIN_ENTRY],
        config: { authMode: 'gh', repos: ['acme/app'], ghBinary: join(dir, 'no-gh') },
      },
    },
    {
      id: 'gh-signed',
      kind: 'plugin',
      name: 'GH Signed',
      enabled: true,
      settings: {
        command: process.execPath,
        args: [GITHUB_PLUGIN_ENTRY],
        config: { authMode: 'webhook_only', repos: ['acme/app'] },
        secrets: { webhookSecret: 'signed-secret' },
      },
    },
    {
      id: 'gl-poll',
      kind: 'plugin',
      name: 'GL Poll',
      enabled: true,
      settings: {
        command: process.execPath,
        args: [GITLAB_PLUGIN_ENTRY],
        config: { authMode: 'glab', glabBinary: join(dir, 'no-glab') },
      },
    },
    {
      id: 'wh-open',
      kind: 'plugin',
      name: 'WH Open',
      enabled: true,
      settings: {
        command: process.execPath,
        args: [WEBHOOK_PLUGIN_ENTRY],
        config: {},
      },
    },
  ])

  const served = await serve({
    port: 0,
    publicUrl: 'http://127.0.0.1:0',
    db: join(dir, 'hub.db'),
    admin: { login: 'admin' },
    allowlist: ['admin'],
  })
  t.after(() => served.close())

  const addr = served.server.address()
  assert.ok(addr && typeof addr === 'object')
  const baseUrl = `http://127.0.0.1:${addr.port}`

  const ghRes = await fetch(`${baseUrl}/webhooks/gh-poll`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-github-event': 'issue_comment' },
    body: JSON.stringify({
      action: 'created',
      repository: { full_name: 'acme/app' },
      issue: { number: 1, title: 'Test issue' },
      comment: { id: 101, body: '@superbot hello', user: { login: 'admin', type: 'User' } },
    }),
  })
  assert.ok(
    ghRes.status === 401 || ghRes.status === 404,
    `expected 401 or 404 for gh-poll, got ${ghRes.status}`,
  )

  const glRes = await fetch(`${baseUrl}/webhooks/gitlab`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-gitlab-event': 'Note Hook' },
    body: JSON.stringify({
      object_kind: 'note',
      project: { path_with_namespace: 'acme/app' },
      user: { username: 'admin' },
      merge_request: { iid: 7, title: 'Test MR' },
      object_attributes: { id: 201, note: '@superbot hello', system: false },
    }),
  })
  assert.ok(
    glRes.status === 401 || glRes.status === 404,
    `expected 401 or 404 for gitlab fallback, got ${glRes.status}`,
  )

  const whRes = await fetch(`${baseUrl}/webhooks/wh-open`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ id: 'test-wh-1', eventType: 'deploy.done', title: 'Unauth marker' }),
  })
  assert.ok(
    whRes.status === 401 || whRes.status === 404,
    `expected 401 or 404 for wh-open, got ${whRes.status}`,
  )

  // Signed GitHub ping with no repository field is filtered when config.repos is configured
  const pingRaw = JSON.stringify({ zen: 'Practicality beats purity.' })
  const pingSig = `sha256=${createHmac('sha256', 'signed-secret').update(pingRaw).digest('hex')}`
  const pingRes = await fetch(`${baseUrl}/webhooks/gh-signed`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-github-event': 'ping',
      'x-hub-signature-256': pingSig,
    },
    body: pingRaw,
  })
  assert.equal(pingRes.status, 200)
  const pingBody = (await pingRes.json()) as { filtered?: boolean; notices?: number }
  assert.equal(pingBody.filtered, true)
  assert.equal(pingBody.notices, 0)
})

// Unit, mock-GitHub E2E (Device Flow + Vault + ETag polling + Webhook HMAC + PR reply),
// fake gh CLI, and standalone CLI copy tests for `plugins/github/` (`sa-ext/v1`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { chmodSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join, resolve } from 'node:path'
import {
  matchRepo,
  normalizeGitHubWebhook,
  probeGitHub,
  verifyGitHubSignature,
  // @ts-expect-error standalone zero-dep ESM plugin module without generated .d.mts
} from '../../plugins/github/github.mjs'
import { PluginDriverManager } from '../../src/adapters/sources/plugin/driver.ts'
import { MemoryCredentialVault } from '../../src/adapters/vault/index.ts'
import { validateIntegrationConfig } from '../../src/config/integrations.ts'
import { createHmac } from 'node:crypto'
import { tempDir } from '../support/tmp.ts'

const GITHUB_PLUGIN_DIR = resolve(import.meta.dirname, '../../plugins/github')
const GITHUB_PLUGIN_ENTRY = resolve(GITHUB_PLUGIN_DIR, 'index.mjs')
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

function sign(secret: string, body: Buffer): string {
  return `sha256=${createHmac('sha256', secret).update(body).digest('hex')}`
}

test('github helper matches repos, verifies HMAC-SHA256, and normalizes webhooks', () => {
  assert.equal(matchRepo('acme/*', 'acme/app'), true)
  assert.equal(matchRepo('acme/app', 'acme/other'), false)

  const payloadBuf = Buffer.from('{"hello":"world"}')
  assert.equal(verifyGitHubSignature('s', payloadBuf, sign('s', payloadBuf)), true)
  assert.equal(verifyGitHubSignature('s', payloadBuf, 'sha256=bad'), false)
  assert.equal(verifyGitHubSignature('', payloadBuf, sign('s', payloadBuf)), false)
  assert.equal(verifyGitHubSignature('', payloadBuf, undefined), false)

  // Missing webhookSecret fails closed with 401 unless allowUnauthenticated is explicitly true
  const unauthBlocked = normalizeGitHubWebhook(
    'gh-1',
    { 'x-github-event': 'ping' },
    Buffer.from(JSON.stringify({ zen: 'keep it safe' })),
    {},
    {},
  )
  assert.equal(unauthBlocked.status, 401)

  const unauthAllowed = normalizeGitHubWebhook(
    'gh-1',
    { 'x-github-event': 'ping' },
    Buffer.from(JSON.stringify({ zen: 'opt-in' })),
    { allowUnauthenticated: true },
    {},
  )
  assert.equal(unauthAllowed.status, 200)

  // Signed ping payload with no repository field is filtered when config.repos is non-empty
  const pingBody = Buffer.from(JSON.stringify({ zen: 'no repo' }))
  const missingRepoFiltered = normalizeGitHubWebhook(
    'gh-1',
    { 'x-github-event': 'ping', 'x-hub-signature-256': sign('wh-s', pingBody) },
    pingBody,
    { repos: ['acme/app'] },
    { webhookSecret: 'wh-s' },
  )
  assert.equal(missingRepoFiltered.status, 200)
  assert.equal(missingRepoFiltered.body.filtered, true)
  assert.equal(missingRepoFiltered.body.notices, 0)
  assert.equal(missingRepoFiltered.notices.length, 0)

  // issue_comment mentioning @bot passes; self comment filtered; out-of-scope filtered
  const cmtBody = Buffer.from(
    JSON.stringify({
      action: 'created',
      repository: { full_name: 'acme/app' },
      issue: { number: 42, title: 'Fix bug', html_url: 'https://github.com/acme/app/issues/42' },
      comment: {
        id: 1,
        body: '@superbot help',
        html_url: 'https://github.com/acme/app/issues/42#1',
        user: { login: 'alice', type: 'User' },
      },
    }),
  )
  const cmt = normalizeGitHubWebhook(
    'gh-1',
    { 'x-github-event': 'issue_comment', 'x-hub-signature-256': sign('wh-s', cmtBody) },
    cmtBody,
    { repos: ['acme/*'], botLogin: 'superbot' },
    { webhookSecret: 'wh-s' },
  )
  assert.equal(cmt.status, 200)
  assert.equal(cmt.notices[0].eventType, 'comment')
  assert.equal(cmt.channelEvents[0].addressed, 'mention')

  const selfBody = Buffer.from(
    JSON.stringify({
      action: 'created',
      repository: { full_name: 'acme/app' },
      issue: { number: 42 },
      comment: { id: 2, body: 'echo', user: { login: 'superbot', type: 'Bot' } },
    }),
  )
  const selfCmt = normalizeGitHubWebhook(
    'gh-1',
    { 'x-github-event': 'issue_comment', 'x-hub-signature-256': sign('wh-s', selfBody) },
    selfBody,
    { repos: ['acme/*'], botLogin: 'superbot' },
    { webhookSecret: 'wh-s' },
  )
  assert.equal(selfCmt.status, 200)
  assert.equal(selfCmt.notices.length, 0)
  assert.equal(selfCmt.channelEvents.length, 0)

  const prBody = Buffer.from(
    JSON.stringify({
      action: 'closed',
      repository: { full_name: 'acme/app' },
      sender: { login: 'alice', type: 'User' },
      pull_request: {
        number: 42,
        merged: true,
        title: 'PR 42',
        closed_at: 't1',
        html_url: 'https://github.com/acme/app/pull/42',
      },
    }),
  )
  const prMerged = normalizeGitHubWebhook(
    'gh-1',
    { 'x-github-event': 'pull_request', 'x-hub-signature-256': sign('wh-s', prBody) },
    prBody,
    { repos: ['acme/app'] },
    { webhookSecret: 'wh-s' },
  )
  assert.equal(prMerged.status, 200)
  assert.equal(prMerged.notices[0].eventType, 'merged')
  assert.equal(prMerged.channelEvents[0].kind, 'thread_closed')
})

test('probeGitHub requires webhookSecret or allowUnauthenticated in webhook_only mode', async () => {
  assert.deepEqual(await probeGitHub({ authMode: 'webhook_only' }, {}), {
    ok: false,
    mode: 'webhook_only',
    setupRequired: true,
    error: 'webhookSecret is not configured',
  })
  assert.deepEqual(
    await probeGitHub({ authMode: 'webhook_only' }, { webhookSecret: 'wh-secret' }),
    { ok: true, mode: 'webhook_only' },
  )
  assert.deepEqual(
    await probeGitHub({ authMode: 'webhook_only', allowUnauthenticated: true }, {}),
    { ok: true, mode: 'webhook_only' },
  )
})

test('github plugin supports Device Flow OAuth into Vault, ETag 304 polling, PR reply, webhook HMAC, and gh CLI mode', async (t) => {
  let tokenPollCount = 0
  let prState: 'open' | 'closed' = 'open'
  let prEtag = '"etag-v1"'
  let notModifiedCount = 0
  const postedComments: Array<{ auth: string | undefined; body: unknown }> = []

  const mockServer = createServer(async (req, res) => {
    const url = req.url ?? '/'
    const sendJson = (status: number, body: unknown, extraHeaders: Record<string, string> = {}) => {
      res
        .writeHead(status, { 'content-type': 'application/json', ...extraHeaders })
        .end(JSON.stringify(body))
    }
    const readBody = async () => {
      let raw = ''
      for await (const chunk of req) raw += chunk
      return raw ? JSON.parse(raw) : {}
    }

    if (req.method === 'POST' && url === '/login/device/code') {
      return sendJson(200, {
        device_code: 'dev-code-123',
        user_code: 'GHUB-5678',
        verification_uri: 'https://github.com/login/device',
        interval: 1,
        expires_in: 300,
      })
    }
    if (req.method === 'POST' && url === '/login/oauth/access_token') {
      tokenPollCount += 1
      if (tokenPollCount === 1) return sendJson(200, { error: 'authorization_pending' })
      return sendJson(200, {
        access_token: 'gho_mock_secret_token',
        token_type: 'bearer',
        scope: 'repo read:user',
      })
    }
    if (req.method === 'GET' && url === '/user') {
      if (req.headers.authorization !== 'Bearer gho_mock_secret_token') {
        return sendJson(401, { message: 'Bad credentials' })
      }
      return sendJson(200, { login: 'octocat' })
    }
    if (req.method === 'GET' && url.startsWith('/repos/acme/app/pulls')) {
      if (req.headers['if-none-match'] === prEtag) {
        notModifiedCount += 1
        res.writeHead(304, { etag: prEtag }).end()
        return
      }
      return sendJson(
        200,
        [
          {
            number: 42,
            state: prState,
            merged_at: prState === 'closed' ? '2026-01-01T00:00:00Z' : null,
            title: 'Mock PR 42',
            html_url: 'https://github.com/acme/app/pull/42',
            user: { login: 'alice' },
          },
        ],
        { etag: prEtag },
      )
    }
    if (req.method === 'POST' && url === '/repos/acme/app/issues/42/comments') {
      postedComments.push({ auth: req.headers.authorization, body: await readBody() })
      return sendJson(201, { id: 321 })
    }
    sendJson(404, { message: `unhandled ${req.method} ${url}` })
  })
  await new Promise<void>((r) => mockServer.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => mockServer.close(() => r())))
  const mockOrigin = `http://127.0.0.1:${(mockServer.address() as AddressInfo).port}`

  const vault = new MemoryCredentialVault()
  const notices: Array<{ eventType: string }> = []
  const dir = tempDir('sa-github-drv-')
  const mgr = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    dataRoot: join(dir, 'data'),
    vault,
    onNoticeEvent: (_cfg, ev) => {
      notices.push({ eventType: ev.eventType })
    },
  })
  t.after(() => mgr.close())

  const ghCfg = validateIntegrationConfig({
    id: 'gh-dev',
    kind: 'plugin',
    name: 'GH Device',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [GITHUB_PLUGIN_ENTRY],
      config: {
        authMode: 'device_code',
        oauthClientId: 'client-id-123',
        oauthBaseUrl: mockOrigin,
        apiBaseUrl: mockOrigin,
        repos: ['acme/app'],
        botLogin: 'octocat',
        pollIntervalSec: 0.5,
      },
      secrets: { webhookSecret: 'gh-wh-secret' },
    },
  })
  await mgr.sync([ghCfg])
  await waitFor(() => mgr.getStatus('gh-dev').state === 'auth_required', 'initial auth_required')

  // Device Flow: begin -> poll pending -> poll completed -> Vault populated -> connected
  const begin = await mgr.beginAuth('gh-dev', { mode: 'device_code' })
  assert.equal(begin.ok, true)
  assert.equal(begin.userCode, 'GHUB-5678')

  const p1 = await mgr.pollAuth('gh-dev', begin.sessionId!)
  assert.equal(p1.status, 'pending')

  const p2 = await mgr.pollAuth('gh-dev', begin.sessionId!)
  assert.equal(p2.status, 'completed')
  assert.equal(p2.vault?.accountLabel, 'octocat')
  assert.equal((await vault.get('gh-dev'))?.accessToken, 'gho_mock_secret_token')
  await waitFor(() => mgr.getStatus('gh-dev').state === 'connected', 'connected after device login')

  // Wait for initial poll baseline + at least one 304 Not Modified response
  await waitFor(() => notModifiedCount >= 1, 'ETag 304 Not Modified observed')
  assert.equal(notices.length, 0)

  // Flip PR state and ETag -> poll detects merged PR
  prState = 'closed'
  prEtag = '"etag-v2"'
  await waitFor(() => notices.some((n) => n.eventType === 'merged'), 'poll detects PR merge')

  // Outbound PR comment uses Vault Bearer token
  await mgr.sendChannelReply('gh-dev', { repo: 'acme/app', number: 42 }, 'Shipped!')
  assert.equal(postedComments[0]?.auth, 'Bearer gho_mock_secret_token')
  assert.deepEqual(postedComments[0]?.body, { body: 'Shipped!' })

  // Artifact pattern resolves GitHub PR URL
  const resolved = mgr.resolveArtifact('https://github.com/acme/app/pull/42')
  assert.equal(resolved?.threadId, 'github:gh-dev:acme/app#42')

  // Webhook HMAC verification via PluginDriverManager
  const rawWh = Buffer.from(
    JSON.stringify({
      action: 'created',
      repository: { full_name: 'acme/app' },
      issue: { number: 42, title: 'PR 42' },
      comment: { id: 9, body: 'hi', user: { login: 'bob', type: 'User' } },
    }),
  )
  const badWh = await mgr.handleWebhook(ghCfg, {
    method: 'POST',
    headers: { 'x-github-event': 'issue_comment', 'x-hub-signature-256': 'sha256=nope' },
    rawBody: rawWh,
  })
  assert.equal(badWh.status, 401)
  const goodWh = await mgr.handleWebhook(ghCfg, {
    method: 'POST',
    headers: {
      'x-github-event': 'issue_comment',
      'x-hub-signature-256': sign('gh-wh-secret', rawWh),
    },
    rawBody: rawWh,
  })
  assert.equal(goodWh.status, 200)
  await waitFor(() => notices.some((n) => n.eventType === 'comment'), 'webhook comment notice')

  // gh CLI mode: missing -> setup_required, logged in -> connected
  const fakeGh = join(dir, 'fake-gh')
  writeFileSync(
    fakeGh,
    `#!/usr/bin/env node
process.stdout.write(JSON.stringify({ login: 'cli-octocat' }) + '\\n')
`,
    'utf8',
  )
  chmodSync(fakeGh, 0o755)
  const ghCliOkCfg = validateIntegrationConfig({
    id: 'gh-cli-ok',
    kind: 'plugin',
    name: 'GH CLI OK',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [GITHUB_PLUGIN_ENTRY],
      config: { authMode: 'gh', ghBinary: fakeGh },
    },
  })
  const ghWhClosedCfg = validateIntegrationConfig({
    id: 'gh-wh-closed',
    kind: 'plugin',
    name: 'GH WH Closed',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [GITHUB_PLUGIN_ENTRY],
      config: { authMode: 'webhook_only' },
    },
  })
  const ghWhOptInCfg = validateIntegrationConfig({
    id: 'gh-wh-optin',
    kind: 'plugin',
    name: 'GH WH OptIn',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [GITHUB_PLUGIN_ENTRY],
      config: { authMode: 'webhook_only', allowUnauthenticated: true },
    },
  })
  await mgr.sync([
    ghCfg,
    validateIntegrationConfig({
      id: 'gh-missing',
      kind: 'plugin',
      name: 'GH Missing',
      enabled: true,
      settings: {
        command: process.execPath,
        args: [GITHUB_PLUGIN_ENTRY],
        config: { authMode: 'gh', ghBinary: join(dir, 'no-such-gh') },
      },
    }),
    ghCliOkCfg,
    ghWhClosedCfg,
    ghWhOptInCfg,
  ])
  await waitFor(
    () => mgr.getStatus('gh-missing').state === 'setup_required',
    'gh-missing setup_required',
  )
  await waitFor(() => mgr.getStatus('gh-cli-ok').state === 'connected', 'gh-cli-ok connected')
  await waitFor(
    () => mgr.getStatus('gh-wh-closed').state === 'setup_required',
    'gh-wh-closed setup_required',
  )
  await waitFor(() => mgr.getStatus('gh-wh-optin').state === 'connected', 'gh-wh-optin connected')

  const ghMissingStatus = mgr.getStatus('gh-missing')
  assert.doesNotMatch(ghMissingStatus.remediation?.summary ?? '', /[\u4e00-\u9fff]/)

  const ghWhClosedStatus = mgr.getStatus('gh-wh-closed')
  assert.deepEqual(ghWhClosedStatus.remediation?.missing, ['webhookSecret'])
  assert.doesNotMatch(ghWhClosedStatus.detail ?? '', /[\u4e00-\u9fff]/)
  assert.doesNotMatch(ghWhClosedStatus.remediation?.summary ?? '', /[\u4e00-\u9fff]/)

  const ghWhClosedHealth = await mgr.testConnection(ghWhClosedCfg)
  assert.equal(ghWhClosedHealth.ok, false)
  assert.equal(ghWhClosedHealth.details?.state, 'setup_required')
  assert.deepEqual(
    (ghWhClosedHealth.details?.remediation as { missing?: string[] } | undefined)?.missing,
    ['webhookSecret'],
  )
  assert.match(ghWhClosedHealth.summary, /webhookSecret/i)
  assert.doesNotMatch(ghWhClosedHealth.summary, /[\u4e00-\u9fff]/)

  const ghWhOptInHealth = await mgr.testConnection(ghWhOptInCfg)
  assert.equal(ghWhOptInHealth.ok, true)
  assert.equal(ghWhOptInHealth.details?.state, 'ok')
  assert.doesNotMatch(ghWhOptInHealth.summary, /[\u4e00-\u9fff]/)

  const ghCliHealth = await mgr.testConnection(ghCliOkCfg)
  assert.equal(ghCliHealth.ok, true)
  assert.doesNotMatch(ghCliHealth.summary, /[\u4e00-\u9fff]/)
  assert.doesNotMatch(mgr.getStatus('gh-cli-ok').detail ?? '', /[\u4e00-\u9fff]/)

  // Mode-gated webhookTransform: gh CLI mode without secret and webhook_only without secret/opt-in return 404
  assert.equal(mgr.getStatus('gh-cli-ok').callbackUrl, undefined)
  const cliWh = await mgr.handleWebhook(ghCliOkCfg, {
    method: 'POST',
    headers: { 'x-github-event': 'ping' },
    rawBody: Buffer.from('{}'),
  })
  assert.equal(cliWh.status, 404)

  const whClosedRes = await mgr.handleWebhook(ghWhClosedCfg, {
    method: 'POST',
    headers: { 'x-github-event': 'ping' },
    rawBody: Buffer.from('{}'),
  })
  assert.equal(whClosedRes.status, 404)

  // Explicit opt-in with webhook_only + allowUnauthenticated: true enables webhookTransform
  const whOptInRes = await mgr.handleWebhook(ghWhOptInCfg, {
    method: 'POST',
    headers: { 'x-github-event': 'ping' },
    rawBody: Buffer.from(JSON.stringify({ zen: 'allowed' })),
  })
  assert.equal(whOptInRes.status, 200)
})

test('plugins/github installs cleanly as a standalone package via superagent plugin install', async () => {
  const hubDir = tempDir('sa-github-cli-install-')
  const inst = await runCli(['plugin', 'install', GITHUB_PLUGIN_DIR, '--dir', hubDir, '--json'])
  assert.equal(inst.code, 0, inst.stderr)
  const instJson = JSON.parse(inst.stdout) as {
    ok: boolean
    plugin: { id: string; sourceName: string }
  }
  assert.equal(instJson.ok, true)
  assert.equal(instJson.plugin.id, 'github')
  assert.equal(instJson.plugin.sourceName, 'github')
})

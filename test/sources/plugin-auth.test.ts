// Unit & end-to-end tests for ADR-0006 Phase 3:
// - `sa-ext/v1` auth/token protocol parsers (`src/protocol/extension.ts`)
// - Hub `device_code` + `browser_redirect` OAuth callback flows
// - Strict secret isolation (zero raw tokens in HTTP responses, plugins.yaml, or hub.db)
// - Plugin `auth/tokens_refreshed` persists to Vault without rewriting plugins.yaml
// - Single-use OAuth state anti-replay + XSS-safe HTML escaping
// - Logout, delete cleanup, and integration rename Vault migration
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import type { AddressInfo } from 'node:net'
import { join } from 'node:path'
import {
  parseAuthBeginResult,
  parseAuthCompleteResult,
  parseAuthLogoutResult,
  parseAuthPollResult,
  parseAuthTokensRefreshedParams,
  parseVaultCredentials,
} from '../../src/protocol/extension.ts'
import { serve } from '../../src/server/serve.ts'
import { tempDir } from '../support/tmp.ts'

function writeAuthPlugin(dir: string): string {
  const scriptPath = join(dir, 'auth-plugin.mjs')
  writeFileSync(
    scriptPath,
    `import { createInterface } from 'node:readline'

let currentToken = null
let pollCount = 0
let modeHint = 'device_code'

function send(obj) {
  process.stdout.write(JSON.stringify(obj) + '\\n')
}

const rl = createInterface({ input: process.stdin, crlfDelay: Infinity })
rl.on('line', (line) => {
  const msg = JSON.parse(line)
  const { id, method, params } = msg
  if (method === 'initialize') {
    currentToken = params?.credentials?.accessToken ?? null
    modeHint = params?.config?.defaultAuthMode || 'device_code'
    send({
      jsonrpc: '2.0',
      id,
      result: {
        protocolVersion: 'sa-ext/v1',
        plugin: {
          name: 'Auth Demo Plugin',
          version: '1.0.0',
          sourceName: 'authdemo',
          humanChannel: true,
          display: { label: 'AuthDemo', avatar: 'lucide:shield', accentColor: '#6366F1' },
        },
        capabilities: {
          channel: { inbound: true, outbound: true },
          auth: { modes: ['device_code', 'browser_redirect', 'external_cli'] },
        },
      },
    })
    return
  }
  if (method === 'initialized') {
    if (currentToken) {
      send({
        jsonrpc: '2.0',
        method: 'status/update',
        params: { state: 'connected', detail: 'authenticated' },
      })
    } else {
      send({
        jsonrpc: '2.0',
        method: 'status/update',
        params: {
          state: 'auth_required',
          detail: 'sign in required',
          remediation: { summary: 'Please authenticate to connect AuthDemo.' },
        },
      })
    }
    return
  }
  if (method === 'auth/begin') {
    const mode = params?.mode || modeHint
    if (mode === 'device_code') {
      pollCount = 0
      send({
        jsonrpc: '2.0',
        id,
        result: {
          mode: 'device_code',
          sessionId: 'plug-dev-1',
          verificationUrl: 'https://auth.example.com/device',
          userCode: 'DEMO-1234',
          intervalSec: 1,
          expiresAt: Date.now() + 60_000,
        },
      })
      return
    }
    if (mode === 'browser_redirect') {
      const authUrl = new URL('https://auth.example.com/oauth/authorize')
      if (params?.redirectUri) authUrl.searchParams.set('redirect_uri', params.redirectUri)
      if (params?.state) authUrl.searchParams.set('state', params.state)
      send({
        jsonrpc: '2.0',
        id,
        result: {
          mode: 'browser_redirect',
          sessionId: 'plug-oauth-1',
          authorizationUrl: authUrl.toString(),
          expiresAt: Date.now() + 60_000,
        },
      })
      return
    }
    send({
      jsonrpc: '2.0',
      id,
      result: {
        mode: 'external_cli',
        sessionId: 'plug-cli-1',
        loginCommand: 'authdemo login',
      },
    })
    return
  }
  if (method === 'auth/poll') {
    pollCount += 1
    if (pollCount === 1) {
      send({ jsonrpc: '2.0', id, result: { status: 'pending', intervalSec: 1, message: 'waiting for user' } })
      return
    }
    send({
      jsonrpc: '2.0',
      id,
      result: {
        status: 'completed',
        message: 'device login ok',
        credentials: {
          accessToken: 'tok-device-secret-999',
          refreshToken: 'ref-device-secret-999',
          accountLabel: 'alice@example.com',
          scope: 'read write',
          expiresAt: Date.now() + 3_600_000,
        },
      },
    })
    return
  }
  if (method === 'auth/complete') {
    if (params?.code === 'good-code') {
      send({
        jsonrpc: '2.0',
        id,
        result: {
          ok: true,
          message: 'oauth login ok',
          credentials: {
            accessToken: 'tok-oauth-secret-777',
            refreshToken: 'ref-oauth-secret-777',
            accountLabel: 'oauth-user',
            expiresAt: Date.now() + 3_600_000,
          },
        },
      })
      return
    }
    send({ jsonrpc: '2.0', id, result: { ok: false, message: params?.errorDescription || 'bad code' } })
    return
  }
  if (method === 'auth/logout') {
    currentToken = null
    send({ jsonrpc: '2.0', id, result: { ok: true, message: 'logged out' } })
    return
  }
  if (method === 'channel/send') {
    if (params?.body === 'trigger-refresh') {
      send({
        jsonrpc: '2.0',
        method: 'auth/tokens_refreshed',
        params: {
          credentials: {
            accessToken: 'tok-refreshed-secret-888',
            refreshToken: 'ref-refreshed-secret-888',
            accountLabel: 'alice-refreshed',
            expiresAt: Date.now() + 7_200_000,
          },
        },
      })
    }
    send({ jsonrpc: '2.0', id, result: { ok: true, externalMessageId: 'msg-1' } })
    return
  }
  if (method === 'health/check') {
    if (currentToken) {
      if (currentToken === 'tok-device-secret-999') {
        currentToken = 'tok-refreshed-secret-888'
        send({
          jsonrpc: '2.0',
          method: 'auth/tokens_refreshed',
          params: {
            credentials: {
              accessToken: 'tok-refreshed-secret-888',
              refreshToken: 'ref-refreshed-secret-888',
              accountLabel: 'alice-refreshed',
              expiresAt: Date.now() + 7_200_000,
            },
          },
        })
      }
      send({ jsonrpc: '2.0', id, result: { ok: true, state: 'ok', summary: 'token=' + (currentToken.startsWith('tok-') ? 'present' : 'other') } })
    } else {
      send({ jsonrpc: '2.0', id, result: { ok: false, state: 'auth_required', summary: 'missing token' } })
    }
    return
  }
  if (method === 'shutdown') {
    send({ jsonrpc: '2.0', id, result: { ok: true } })
    process.exit(0)
  }
})
`,
    'utf8',
  )
  return scriptPath
}

async function waitFor(
  fn: () => Promise<boolean>,
  label: string,
  timeoutMs = 6_000,
): Promise<void> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (await fn()) return
    await new Promise((r) => setTimeout(r, 40))
  }
  throw new Error(`timed out waiting for ${label}`)
}

test('extension auth and vault credential parsers validate strictly', () => {
  const creds = parseVaultCredentials({
    accessToken: 'abc',
    refreshToken: 'def',
    expiresAt: 1234,
    accountLabel: 'Alice',
    extra: { ws: 'main' },
  })
  assert.equal(creds.accessToken, 'abc')
  assert.throws(() => parseVaultCredentials({}), /must include/)
  assert.throws(
    () => parseVaultCredentials({ accessToken: 'a', expiresAt: 'bad' }),
    /finite number/,
  )

  const dev = parseAuthBeginResult({
    mode: 'device_code',
    sessionId: 's1',
    verificationUrl: 'https://example.com/device',
    userCode: '1234-5678',
    intervalSec: 2,
  })
  assert.equal(dev.mode, 'device_code')
  assert.throws(
    () =>
      parseAuthBeginResult({
        mode: 'device_code',
        sessionId: 's1',
        verificationUrl: 'ftp://bad',
        userCode: 'x',
      }),
    /http/,
  )
  assert.throws(
    () => parseAuthBeginResult({ mode: 'browser_redirect', sessionId: 's1' }),
    /authorizationUrl/,
  )

  const oauth = parseAuthBeginResult({
    mode: 'browser_redirect',
    sessionId: 's2',
    authorizationUrl: 'https://example.com/auth',
  })
  assert.equal(oauth.mode, 'browser_redirect')

  assert.equal(parseAuthPollResult({ status: 'pending', intervalSec: 3 }).status, 'pending')
  assert.equal(
    parseAuthPollResult({ status: 'completed', credentials: { accessToken: 'x' } }).credentials
      ?.accessToken,
    'x',
  )
  assert.throws(() => parseAuthPollResult({ status: 'bogus' }), /invalid auth\/poll\.status/)

  assert.equal(parseAuthCompleteResult({ ok: true, credentials: { accessToken: 'y' } }).ok, true)
  assert.equal(parseAuthLogoutResult({ ok: true, message: 'bye' }).ok, true)
  assert.equal(
    parseAuthTokensRefreshedParams({ credentials: { accessToken: 'z' } }).credentials.accessToken,
    'z',
  )
})

test('Hub device_code, browser_redirect callback, token refresh, logout, rename, and delete work end-to-end with strict Vault isolation', async (t) => {
  const dir = tempDir('sa-hub-auth-')
  const scriptPath = writeAuthPlugin(dir)
  const dbPath = join(dir, 'hub.db')
  const pluginsYamlPath = join(dir, 'plugins.yaml')
  const vaultDir = join(dir, 'vault')

  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: dbPath,
      admin: { login: 'admin' },
      allowlist: ['admin'],
    },
    () => {},
  )
  t.after(() => served.close())

  const token = served.hub.users.add('admin-cli', { admin: true })
  const addr = served.server.address() as AddressInfo
  const baseUrl = `http://127.0.0.1:${addr.port}`

  const post = async (route: string, body: unknown = {}) => {
    const res = await fetch(`${baseUrl}/api/v1/${route}`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify(body),
    })
    return { status: res.status, raw: await res.text() }
  }
  const postJson = async (route: string, body: unknown = {}) => {
    const res = await post(route, body)
    return { status: res.status, data: JSON.parse(res.raw) as any, raw: res.raw }
  }
  const getInst = async (id: string) => {
    const list = await postJson('integrations')
    return (list.data.integrations as Array<any>).find((i) => i.id === id)
  }

  // 1) Save enabled plugin integration -> starts in auth_required
  const saved = await postJson('integrations/save', {
    integration: {
      id: 'auth-demo',
      kind: 'plugin',
      name: 'Auth Demo',
      enabled: true,
      settings: { command: process.execPath, args: [scriptPath] },
    },
  })
  assert.equal(saved.status, 200)
  await waitFor(
    async () => (await getInst('auth-demo'))?.status?.state === 'auth_required',
    'initial auth_required',
  )

  // 2) Device code flow: begin -> poll pending -> poll completed
  const devBegin = await postJson('integrations/auth/begin', {
    id: 'auth-demo',
    mode: 'device_code',
  })
  assert.equal(devBegin.status, 200)
  assert.equal(devBegin.data.mode, 'device_code')
  assert.equal(devBegin.data.verificationUrl, 'https://auth.example.com/device')
  assert.equal(devBegin.data.userCode, 'DEMO-1234')

  const poll1 = await postJson('integrations/auth/poll', {
    id: 'auth-demo',
    sessionId: devBegin.data.sessionId,
  })
  assert.equal(poll1.status, 200)
  assert.equal(poll1.data.status, 'pending')

  const poll2 = await postJson('integrations/auth/poll', {
    id: 'auth-demo',
    sessionId: devBegin.data.sessionId,
  })
  assert.equal(poll2.status, 200)
  assert.equal(poll2.data.status, 'completed')
  assert.equal(poll2.data.vault?.configured, true)
  assert.equal(poll2.data.vault?.accountLabel, 'alice@example.com')
  assert.equal(poll2.data.vault?.backend, 'file')
  // Raw secrets MUST NEVER leak in HTTP response, integrations.yaml, or hub.db
  assert.ok(!poll2.raw.includes('tok-device-secret-999'))
  assert.ok(!poll2.raw.includes('ref-device-secret-999'))

  await waitFor(
    async () => (await getInst('auth-demo'))?.status?.state === 'connected',
    'connected after device login',
  )

  const yamlBefore = readFileSync(pluginsYamlPath, 'utf8')
  const yamlMtimeBefore = statSync(pluginsYamlPath).mtimeMs
  assert.ok(!yamlBefore.includes('tok-device-secret-999'))
  assert.ok(existsSync(join(vaultDir, 'auth-demo.enc')))
  const encContent = readFileSync(join(vaultDir, 'auth-demo.enc'), 'utf8')
  assert.ok(!encContent.includes('tok-device-secret-999'))

  // 3) Plugin emits auth/tokens_refreshed during health/check -> Vault updates without rewriting plugins.yaml
  const refreshTest = await served.hub.testIntegration({ id: 'auth-demo' })
  assert.equal(refreshTest.ok, true)
  await waitFor(
    async () => (await getInst('auth-demo'))?.status?.vault?.accountLabel === 'alice-refreshed',
    'vault updated via auth/tokens_refreshed',
  )
  const dbRaw = readFileSync(dbPath)
  assert.ok(!dbRaw.includes(Buffer.from('tok-device-secret-999')))
  assert.ok(!dbRaw.includes(Buffer.from('tok-refreshed-secret-888')))
  assert.equal(statSync(pluginsYamlPath).mtimeMs, yamlMtimeBefore)
  const encAfterRefresh = readFileSync(join(vaultDir, 'auth-demo.enc'), 'utf8')
  assert.ok(!encAfterRefresh.includes('tok-refreshed-secret-888'))

  // 4) Logout clears Vault and returns plugin to auth_required
  const logout = await postJson('integrations/auth/logout', { id: 'auth-demo' })
  assert.equal(logout.status, 200)
  assert.equal(logout.data.cleared, true)
  assert.equal(existsSync(join(vaultDir, 'auth-demo.enc')), false)
  await waitFor(
    async () => (await getInst('auth-demo'))?.status?.state === 'auth_required',
    'auth_required after logout',
  )

  // 5) Browser redirect OAuth flow: unauthenticated GET callback with bound port (not :0)
  const oauthBegin = await postJson('integrations/auth/begin', {
    id: 'auth-demo',
    mode: 'browser_redirect',
  })
  assert.equal(oauthBegin.status, 200)
  assert.equal(oauthBegin.data.mode, 'browser_redirect')
  assert.equal(oauthBegin.data.redirectUri, `${baseUrl}/api/v1/integrations/auth/callback`)
  const authUrl = new URL(oauthBegin.data.authorizationUrl as string)
  const state = authUrl.searchParams.get('state')
  assert.ok(state && state.length > 10)

  const cbOk = await fetch(
    `${baseUrl}/api/v1/integrations/auth/callback?code=good-code&state=${encodeURIComponent(state)}`,
  )
  assert.equal(cbOk.status, 200)
  assert.match(cbOk.headers.get('content-type') ?? '', /^text\/html/)
  assert.equal(cbOk.headers.get('cache-control'), 'no-store')
  assert.equal(cbOk.headers.get('referrer-policy'), 'no-referrer')
  assert.equal(cbOk.headers.get('x-content-type-options'), 'nosniff')
  const cbOkHtml = await cbOk.text()
  assert.match(cbOkHtml, /<html lang="en">/)
  assert.match(cbOkHtml, /Authorization Successful/)
  await waitFor(
    async () => (await getInst('auth-demo'))?.status?.state === 'connected',
    'connected after oauth callback',
  )

  // Replaying same single-use state fails with 400
  const cbReplay = await fetch(
    `${baseUrl}/api/v1/integrations/auth/callback?code=good-code&state=${encodeURIComponent(state)}`,
  )
  assert.equal(cbReplay.status, 400)
  const cbReplayHtml = await cbReplay.text()
  assert.match(cbReplayHtml, /<html lang="en">/)
  assert.match(cbReplayHtml, /Authorization Link Invalid or Expired/)

  // Poll reflects completed status immediately after callback without hitting plugin again
  const oauthPoll = await postJson('integrations/auth/poll', {
    id: 'auth-demo',
    sessionId: oauthBegin.data.sessionId,
  })
  assert.equal(oauthPoll.status, 200)
  assert.equal(oauthPoll.data.status, 'completed')
  assert.equal(oauthPoll.data.vault?.accountLabel, 'oauth-user')

  // HTML escaping on error_description prevents XSS
  const xssBegin = await postJson('integrations/auth/begin', {
    id: 'auth-demo',
    mode: 'browser_redirect',
  })
  const xssState = new URL(xssBegin.data.authorizationUrl as string).searchParams.get('state')!
  const cbXss = await fetch(
    `${baseUrl}/api/v1/integrations/auth/callback?error=access_denied&error_description=${encodeURIComponent('<script>alert(1)</script>')}&state=${encodeURIComponent(xssState)}`,
  )
  assert.equal(cbXss.status, 400)
  const xssHtml = await cbXss.text()
  assert.match(xssHtml, /<html lang="en">/)
  assert.match(xssHtml, /Authorization Not Completed/)
  assert.ok(!xssHtml.includes('<script>alert(1)</script>'))
  assert.ok(xssHtml.includes('&lt;script&gt;alert(1)&lt;/script&gt;'))

  // 6) Rename migrates Vault record to new integration ID
  const renamed = await postJson('integrations/save', {
    renameFrom: 'auth-demo',
    integration: {
      id: 'auth-demo-v2',
      kind: 'plugin',
      name: 'Auth Demo V2',
      enabled: true,
      settings: { command: process.execPath, args: [scriptPath] },
    },
  })
  assert.equal(renamed.status, 200)
  assert.equal(existsSync(join(vaultDir, 'auth-demo.enc')), false)
  assert.equal(existsSync(join(vaultDir, 'auth-demo-v2.enc')), true)
  await waitFor(
    async () => (await getInst('auth-demo-v2'))?.status?.state === 'connected',
    'connected after rename',
  )

  // 7) Delete integration cleans up Vault record automatically
  const del = await postJson('integrations/delete', { id: 'auth-demo-v2' })
  assert.equal(del.status, 200)
  assert.equal(existsSync(join(vaultDir, 'auth-demo-v2.enc')), false)
})

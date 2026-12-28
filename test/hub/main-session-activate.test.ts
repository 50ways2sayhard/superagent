import assert from 'node:assert/strict'
import { chmodSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { loadPiModels, saveProviderCredentials } from '../../src/adapters/sessions/shared/models.ts'
import { serve } from '../../src/server/serve.ts'
import { loadHubConfig } from '../../src/config/hub.ts'
import { openHub } from '../../src/hub/hub.ts'
import { ExplicitAcceptSession } from '../../src/hub/session/main-session.ts'

test('saveProviderCredentials writes auth.json (0600), strips stale models.json apiKey, and validates URLs/providers', () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-cred-unit-'))
  try {
    chmodSync(dir, 0o755)
    // Seed a stale models.json with a hardcoded apiKey on builtin anthropic.
    writeFileSync(
      join(dir, 'models.json'),
      JSON.stringify(
        {
          providers: {
            anthropic: {
              api: 'anthropic-messages',
              baseUrl: 'https://api.anthropic.com',
              apiKey: 'sk-ant-stale-shadow-key',
              models: [{ id: 'claude-sonnet-4-5' }],
            },
          },
        },
        null,
        2,
      ),
      { mode: 0o644 },
    )

    const loaded = saveProviderCredentials(
      {
        provider: 'anthropic',
        modelId: 'claude-sonnet-4-5',
        apiKey: 'sk-ant-test-secret-1234',
      },
      dir,
      {},
    )
    assert.ok(loaded.catalog.providers.some((p) => p.id === 'anthropic'))
    // Pre-existing agentDir tightened to 0700, auth.json and models.json tightened to 0600.
    assert.equal(statSync(dir).mode & 0o777, 0o700)
    const authPath = join(dir, 'auth.json')
    assert.equal(statSync(authPath).mode & 0o777, 0o600)
    const auth = JSON.parse(readFileSync(authPath, 'utf8'))
    assert.equal(auth.anthropic.key, 'sk-ant-test-secret-1234')

    // Stale apiKey in models.json was deleted so it cannot shadow auth.json.
    const modelsPath = join(dir, 'models.json')
    assert.equal(statSync(modelsPath).mode & 0o777, 0o600)
    const modelsAfter = JSON.parse(readFileSync(modelsPath, 'utf8'))
    assert.equal(modelsAfter.providers.anthropic.apiKey, undefined)
    assert.equal(readFileSync(modelsPath, 'utf8').includes('sk-ant-stale-shadow-key'), false)

    // Reloading without env vars picks up saved auth.json credentials.
    const reloaded = loadPiModels(dir, {})
    assert.ok(reloaded.catalog.providers.some((p) => p.id === 'anthropic'))

    // Custom provider writes models.json without leaking apiKey into models.json.
    const customLoaded = saveProviderCredentials(
      {
        provider: 'my-gateway',
        modelId: 'custom-model-v1',
        apiKey: 'sk-custom-secret-5678',
        baseUrl: 'https://gateway.example.com/v1',
        api: 'openai-completions',
      },
      dir,
      {},
    )
    assert.ok(
      customLoaded.catalog.providers.some(
        (p) => p.id === 'my-gateway' && p.models.some((m) => m.id === 'custom-model-v1'),
      ),
    )
    const modelsJsonRaw = readFileSync(modelsPath, 'utf8')
    assert.equal(modelsJsonRaw.includes('sk-custom-secret-5678'), false)

    // Loopback http:// is permitted for local proxies.
    const localLoaded = saveProviderCredentials(
      {
        provider: 'local-proxy',
        modelId: 'local-v1',
        baseUrl: 'http://127.0.0.1:8080/v1',
        api: 'openai-completions',
      },
      dir,
      {},
    )
    assert.ok(localLoaded.catalog.providers.some((p) => p.id === 'local-proxy'))

    // Prototype property names are rejected.
    for (const badProvider of ['constructor', 'toString', 'valueOf', '__proto__']) {
      assert.throws(() =>
        saveProviderCredentials(
          {
            provider: badProvider,
            modelId: 'm1',
            apiKey: 'sk-test-1234',
            baseUrl: 'https://gateway.example.com/v1',
          },
          dir,
          {},
        ),
      )
    }

    // Plaintext non-loopback http://, URL userinfo, and metadata IPs (including IPv4-mapped IPv6) are rejected.
    for (const badUrl of [
      'http://gateway.example.com/v1',
      'https://user:pass@gateway.example.com/v1',
      'http://169.254.169.254/latest/meta-data',
      'https://169.254.169.254/v1',
      'https://[::ffff:169.254.169.254]/v1',
      'https://[::ffff:169.254.170.2]/v1',
      'https://metadata.google.internal/v1',
    ]) {
      assert.throws(() =>
        saveProviderCredentials(
          {
            provider: 'bad-url-provider',
            modelId: 'm1',
            baseUrl: badUrl,
          },
          dir,
          {},
        ),
      )
    }

    // Invalid api enum is rejected.
    assert.throws(() =>
      saveProviderCredentials(
        {
          provider: 'bad-api-provider',
          modelId: 'm1',
          baseUrl: 'https://gateway.example.com/v1',
          api: 'invalid-api' as never,
        },
        dir,
        {},
      ),
    )
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('openHub activateMainSession serializes concurrent calls, passes live roles, closes previous before reopen, and rolls back on persist failure', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-hub-activate-unit-'))
  try {
    const events: string[] = []
    let activeCalls = 0
    let maxConcurrent = 0
    let updatedRoleNames: string[] = []
    let updatedPlanRoleNames: string[] = []
    let receivedCtxRoles: string[] = []
    let failPersist = true

    const initialMain = new ExplicitAcceptSession()
    ;(initialMain as { close?: () => Promise<void> }).close = async () => {
      events.push('close:initialMain')
    }

    const hub = openHub({
      dbPath: join(dir, 'hub.db'),
      allowlist: ['alice'],
      sources: [],
      executor: {
        id: 'local',
        workRoot: dir,
        profiles: [],
        attach: () => {},
        close: async () => {},
        run: async () => ({ ok: true as const, summary: '' }),
        cancel: () => {},
        active: () => 0,
      } as never,
      roles: [
        {
          name: 'coder',
          prompt: 'initial coder',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-opus-5-5',
          },
          workers: ['coder.high'],
          collaboration: 'solo',
        },
      ],
      mainSession: initialMain,
      buildInfo: {
        commit: 'testsha',
        dirty: false,
        startedAt: Date.now(),
        mainSessionStatus: 'degraded',
        degradedReasons: ['main_session_not_configured'],
      },
      onMainSessionModelChanged: () => {
        if (failPersist) {
          throw new Error('disk full writing hub.yaml')
        }
      },
      onActivateMainSession: async (input, ctx) => {
        activeCalls += 1
        maxConcurrent = Math.max(maxConcurrent, activeCalls)
        receivedCtxRoles = ctx.roles.map((r) => r.name)
        events.push(`start:${input.modelId}`)
        try {
          ctx.persistModel({ provider: input.provider, modelId: input.modelId })
          await ctx.closePrevious()
          await new Promise((r) => setTimeout(r, 20))
          events.push(`open:${input.modelId}`)
          const nextMain = new ExplicitAcceptSession()
          ;(nextMain as { close?: () => Promise<void> }).close = async () => {
            events.push(`close:${input.modelId}`)
          }
          const nextRoles = {
            bind: () => {},
            updateRoles: (rs: Array<{ name: string }>) => {
              updatedRoleNames = rs.map((r) => r.name)
            },
            close: async () => {},
          } as never
          const nextPlans = {
            bind: () => {},
            updateRoles: (rs: Array<{ name: string }>) => {
              updatedPlanRoleNames = rs.map((r) => r.name)
            },
            close: async () => {},
          } as never
          return {
            mainSession: nextMain,
            roleSessions: nextRoles,
            planSessions: nextPlans,
            modelCatalog: {
              providers: [
                {
                  id: input.provider,
                  name: input.provider,
                  local: false,
                  models: [{ id: input.modelId, name: input.modelId, contextWindow: 200_000 }],
                },
              ],
              defaultModel: { provider: input.provider, modelId: input.modelId },
            },
            model: { provider: input.provider, modelId: input.modelId },
          }
        } finally {
          activeCalls -= 1
        }
      },
    })

    try {
      // Edit roles while degraded before activation.
      hub.apiDeps.setRoles?.('alice', [
        {
          name: 'coder',
          prompt: 'updated coder',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-opus-5-5',
          },
          workers: ['coder.high'],
          collaboration: 'solo',
        },
        {
          name: 'architect',
          prompt: 'new role',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-opus-5-5',
          },
          workers: ['coder.high'],
          collaboration: 'solo',
        },
      ])

      // Persistence failure aborts before mutating live status to active.
      await assert.rejects(
        () =>
          hub.apiDeps.activateMainSession!('alice', {
            provider: 'anthropic',
            modelId: 'claude-sonnet-4-5',
            apiKey: 'sk-ant-fail-persist',
          }),
        /disk full/,
      )
      assert.equal(hub.apiDeps.buildInfo?.mainSessionStatus, 'degraded')

      // Enable persistence and run two concurrent activations: must serialize and close previous before reopen.
      failPersist = false
      const [res1, res2] = await Promise.all([
        hub.apiDeps.activateMainSession!('alice', {
          provider: 'anthropic',
          modelId: 'claude-sonnet-4-5',
          apiKey: 'sk-ant-key-1',
        }),
        hub.apiDeps.activateMainSession!('alice', {
          provider: 'anthropic',
          modelId: 'claude-opus-5-5',
          apiKey: 'sk-ant-key-2',
        }),
      ])
      assert.equal(res1.model.modelId, 'claude-sonnet-4-5')
      assert.equal(res2.model.modelId, 'claude-opus-5-5')
      assert.equal(maxConcurrent, 1)
      assert.deepEqual(receivedCtxRoles, ['coder', 'architect'])
      assert.deepEqual(updatedRoleNames, ['coder', 'architect'])
      assert.deepEqual(updatedPlanRoleNames, ['coder', 'architect'])
      // Previous session was closed before opening the second activation's session.
      assert.ok(events.indexOf('close:claude-sonnet-4-5') < events.indexOf('open:claude-opus-5-5'))
    } finally {
      await hub.close()
    }
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('POST /api/v1/main-session/activate enforces RBAC, method, redaction, WS hub.changed, re-activation, and validation', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-activate-hub-'))
  const agentDir = join(dir, 'pi-agent')
  const hubYamlPath = join(dir, 'hub.yaml')
  const prevPiAgentDir = process.env.SA_PI_AGENT_DIR
  process.env.SA_PI_AGENT_DIR = agentDir

  const adminToken = 'admin-secret-token'
  writeFileSync(
    hubYamlPath,
    [
      'port: 7788',
      `db: ${join(dir, 'hub.db')}`,
      `public_url: http://127.0.0.1:0`,
      'admin:',
      '  login: alice',
      `  token: ${adminToken}`,
    ].join('\n'),
  )

  const cfg = {
    ...loadHubConfig(hubYamlPath, {
      SA_PI_AGENT_DIR: agentDir,
    }),
    port: 0,
  }
  const running = await serve(cfg, () => {})

  try {
    const addr = running.server.address()
    assert.ok(addr && typeof addr === 'object')
    const baseUrl = `http://127.0.0.1:${addr.port}`

    const effectiveAdminToken = running.hub.users.add('alice-admin', { admin: true })
    const memberToken = running.hub.users.add('bob', { admin: false })
    const readonlyDebugToken = running.hub.users.add('inspector', {
      admin: false,
      scope: 'readonly_debug',
    })

    // Subscribe to hub.changed events to verify main_session broadcast.
    const changedKinds: string[] = []
    const unsub = running.hub.apiDeps.subscribeChanges?.((ev: { kind: string }) => {
      changedKinds.push(ev.kind)
    })

    // 1. Initial health reports degraded main_session.
    const healthBefore = await fetch(`${baseUrl}/api/v1/health`).then((r) => r.json())
    assert.equal(healthBefore.mainSessionStatus, 'degraded')
    assert.deepEqual(healthBefore.degradedReasons, ['main_session_not_configured'])

    const mainBefore = await fetch(`${baseUrl}/api/v1/main-session`, {
      headers: { authorization: `Bearer ${effectiveAdminToken}` },
    }).then((r) => r.json())
    assert.equal(mainBefore.model, null)
    assert.equal(mainBefore.configurable, false)

    // 2. GET is rejected with 405.
    const getMethodRes = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
      method: 'GET',
      headers: { authorization: `Bearer ${effectiveAdminToken}` },
    })
    assert.equal(getMethodRes.status, 405)

    // 3. Non-admin and readonly_debug are rejected with 403.
    for (const token of [memberToken, readonlyDebugToken]) {
      const forbidden = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
        method: 'POST',
        headers: {
          authorization: `Bearer ${token}`,
          'content-type': 'application/json',
        },
        body: JSON.stringify({
          provider: 'anthropic',
          modelId: 'claude-sonnet-4-5',
          apiKey: 'sk-ant-forbidden-key',
        }),
      })
      assert.equal(forbidden.status, 403)
    }

    // 4. Invalid api / baseUrl / provider return 400 and short 1-3 char keys do not corrupt error text.
    const badApiRes = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${effectiveAdminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        provider: 'custom',
        modelId: 'm1',
        apiKey: 'a',
        baseUrl: 'https://gateway.example.com/v1',
        api: 'bogus-api',
      }),
    })
    assert.equal(badApiRes.status, 400)
    const badApiBody = await badApiRes.json()
    assert.equal(badApiBody.error.includes('[REDACTED]'), false)

    for (const nonStringApi of [123, true, { name: 'openai-completions' }]) {
      const nonStringApiRes = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
        method: 'POST',
        headers: {
          authorization: `Bearer ${effectiveAdminToken}`,
          'content-type': 'application/json',
        },
        body: JSON.stringify({
          provider: 'custom',
          modelId: 'm1',
          apiKey: 'sk-non-string-api-test',
          baseUrl: 'https://gateway.example.com/v1',
          api: nonStringApi,
        }),
      })
      assert.equal(nonStringApiRes.status, 400)
    }

    const badUrlRes = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${effectiveAdminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        provider: 'custom',
        modelId: 'm1',
        apiKey: 'sk-secret-url-test',
        baseUrl: 'http://gateway.example.com/v1',
        api: 'openai-completions',
      }),
    })
    assert.equal(badUrlRes.status, 400)
    const badUrlText = await badUrlRes.text()
    assert.equal(badUrlText.includes('sk-secret-url-test'), false)

    // 5. Admin activates Anthropic main session in-app.
    const secretKey = 'sk-ant-live-activation-secret-xyz'
    const activateRes = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${effectiveAdminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        provider: 'anthropic',
        modelId: 'claude-sonnet-4-5',
        apiKey: secretKey,
      }),
    })
    assert.equal(activateRes.status, 200)
    const activated = await activateRes.json()
    assert.equal(activated.mainSessionStatus, 'active')
    assert.deepEqual(activated.degradedReasons, [])
    assert.equal(activated.configurable, true)
    assert.deepEqual(activated.model, {
      provider: 'anthropic',
      modelId: 'claude-sonnet-4-5',
    })
    assert.equal(JSON.stringify(activated).includes(secretKey), false)
    assert.ok(changedKinds.includes('main_session'))

    // 6. Health & main-session endpoints immediately reflect active PiMainSession.
    const healthAfter = await fetch(`${baseUrl}/api/v1/health`).then((r) => r.json())
    assert.equal(healthAfter.mainSessionStatus, 'active')
    assert.deepEqual(healthAfter.degradedReasons, [])

    const mainAfter = await fetch(`${baseUrl}/api/v1/main-session`, {
      headers: { authorization: `Bearer ${effectiveAdminToken}` },
    }).then((r) => r.json())
    assert.equal(mainAfter.configurable, true)
    assert.deepEqual(mainAfter.model, {
      provider: 'anthropic',
      modelId: 'claude-sonnet-4-5',
    })

    // 7. Re-activation while already active succeeds cleanly (closes previous before reopening same dir).
    const reactivateRes = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${effectiveAdminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        provider: 'openai',
        modelId: 'gpt-5.6-sol',
        apiKey: 'sk-openai-reactivate-key-789',
      }),
    })
    assert.equal(reactivateRes.status, 200)
    const reactivated = await reactivateRes.json()
    assert.deepEqual(reactivated.model, {
      provider: 'openai',
      modelId: 'gpt-5.6-sol',
    })

    // 8. hub.yaml persisted latest main_session.model without leaking API keys.
    const hubYamlAfter = readFileSync(hubYamlPath, 'utf8')
    assert.ok(hubYamlAfter.includes('openai/gpt-5.6-sol'))
    assert.equal(hubYamlAfter.includes(secretKey), false)
    assert.equal(hubYamlAfter.includes('sk-openai-reactivate-key-789'), false)

    // 9. auth.json stored with 0600 permissions.
    const authPath = join(agentDir, 'auth.json')
    assert.equal(statSync(authPath).mode & 0o777, 0o600)

    // 10. Hub journal recorded activation without leaking API keys.
    const journalRes = await fetch(`${baseUrl}/api/v1/debug/journal`, {
      headers: { authorization: `Bearer ${effectiveAdminToken}` },
    }).then((r) => r.text())
    assert.ok(journalRes.includes('main_session.activated'))
    assert.equal(journalRes.includes(secretKey), false)
    assert.equal(journalRes.includes('sk-openai-reactivate-key-789'), false)

    unsub?.()
  } finally {
    if (prevPiAgentDir === undefined) {
      delete process.env.SA_PI_AGENT_DIR
    } else {
      process.env.SA_PI_AGENT_DIR = prevPiAgentDir
    }
    await running.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('serve() rolls back hub.yaml and credentials and reopens or degrades when makeRoleSessions throws after persistModel + closePrevious', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-activate-rollback-'))
  const agentDir = join(dir, 'pi-agent')
  const hubYamlPath = join(dir, 'hub.yaml')
  const prevPiAgentDir = process.env.SA_PI_AGENT_DIR
  process.env.SA_PI_AGENT_DIR = agentDir

  const adminToken = 'admin-rollback-token'
  writeFileSync(
    hubYamlPath,
    [
      'port: 7788',
      `db: ${join(dir, 'hub.db')}`,
      `public_url: http://127.0.0.1:0`,
      'admin:',
      '  login: alice',
      `  token: ${adminToken}`,
    ].join('\n'),
  )

  let roleSessionFailMode: 'none' | 'fail-new-only' | 'fail-all' = 'none'
  let roleSessionOpenCount = 0
  let closedCount = 0

  const cfg = {
    ...loadHubConfig(hubYamlPath, {
      SA_PI_AGENT_DIR: agentDir,
    }),
    port: 0,
  }
  const running = await serve(cfg, () => {}, {
    makeRoleSessions: async (nextCfg) => {
      if (!nextCfg.mainSession) return undefined
      if (
        roleSessionFailMode === 'fail-all' ||
        (roleSessionFailMode === 'fail-new-only' &&
          nextCfg.mainSession.model === 'openai/gpt-5.6-sol')
      ) {
        throw new Error(`simulated role session open failure for ${nextCfg.mainSession.model}`)
      }
      roleSessionOpenCount += 1
      return {
        bind: () => {},
        updateRoles: () => {},
        close: async () => {
          closedCount += 1
        },
      } as never
    },
  })

  try {
    const addr = running.server.address()
    assert.ok(addr && typeof addr === 'object')
    const baseUrl = `http://127.0.0.1:${addr.port}`
    const effectiveAdminToken = running.hub.users.add('alice-admin', { admin: true })

    const changedKinds: string[] = []
    const unsub = running.hub.apiDeps.subscribeChanges?.((ev: { kind: string }) => {
      changedKinds.push(ev.kind)
    })

    // 1. Initial activation succeeds -> Hub is active on anthropic/claude-sonnet-4-5.
    const initRes = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${effectiveAdminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        provider: 'anthropic',
        modelId: 'claude-sonnet-4-5',
        apiKey: 'sk-ant-initial-good-key',
      }),
    })
    assert.equal(initRes.status, 200)
    assert.equal(roleSessionOpenCount, 1)
    assert.ok(readFileSync(hubYamlPath, 'utf8').includes('anthropic/claude-sonnet-4-5'))

    // 2. Re-activation fails in makeRoleSessions AFTER persistModel + closePrevious,
    //    but reopening previous anthropic sessions succeeds -> hub.yaml & auth.json rolled back, Hub stays active with reopened handle.
    roleSessionFailMode = 'fail-new-only'
    const failReopenOkRes = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${effectiveAdminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        provider: 'openai',
        modelId: 'gpt-5.6-sol',
        apiKey: 'sk-openai-failed-attempt-1',
      }),
    })
    assert.equal(failReopenOkRes.status, 400)
    assert.equal(closedCount, 1)
    // Reopened previous roleSessions once after rollback.
    assert.equal(roleSessionOpenCount, 2)
    // hub.yaml rolled back to anthropic/claude-sonnet-4-5.
    const hubYamlAfterReopen = readFileSync(hubYamlPath, 'utf8')
    assert.ok(hubYamlAfterReopen.includes('anthropic/claude-sonnet-4-5'))
    assert.equal(hubYamlAfterReopen.includes('openai/gpt-5.6-sol'), false)
    // auth.json rolled back (no failed openai key, still has anthropic key).
    const authAfterReopen = JSON.parse(readFileSync(join(agentDir, 'auth.json'), 'utf8'))
    assert.equal(authAfterReopen.anthropic?.key, 'sk-ant-initial-good-key')
    assert.equal(authAfterReopen.openai, undefined)
    // Hub remains active with live reopened session handles.
    const healthAfterReopen = await fetch(`${baseUrl}/api/v1/health`).then((r) => r.json())
    assert.equal(healthAfterReopen.mainSessionStatus, 'active')
    assert.deepEqual(healthAfterReopen.degradedReasons, [])

    // 3. Re-activation fails AND reopening previous sessions also fails ->
    //    hub.yaml & auth.json rolled back, Hub transitions to degraded and emits hub.changed (main_session).
    changedKinds.length = 0
    roleSessionFailMode = 'fail-all'
    const failDegradeRes = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${effectiveAdminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        provider: 'openai',
        modelId: 'gpt-5.6-sol',
        apiKey: 'sk-openai-failed-attempt-2',
      }),
    })
    assert.equal(failDegradeRes.status, 400)
    assert.equal(closedCount, 2)
    // hub.yaml & auth.json rolled back to anthropic/claude-sonnet-4-5.
    const hubYamlAfterDegrade = readFileSync(hubYamlPath, 'utf8')
    assert.ok(hubYamlAfterDegrade.includes('anthropic/claude-sonnet-4-5'))
    assert.equal(hubYamlAfterDegrade.includes('openai/gpt-5.6-sol'), false)
    const authAfterDegrade = JSON.parse(readFileSync(join(agentDir, 'auth.json'), 'utf8'))
    assert.equal(authAfterDegrade.anthropic?.key, 'sk-ant-initial-good-key')
    assert.equal(authAfterDegrade.openai, undefined)
    // Health reports degraded (never active with closed handles) and hub.changed main_session was emitted.
    const healthAfterDegrade = await fetch(`${baseUrl}/api/v1/health`).then((r) => r.json())
    assert.equal(healthAfterDegrade.mainSessionStatus, 'degraded')
    assert.deepEqual(healthAfterDegrade.degradedReasons, ['main_session_activation_failed'])
    assert.ok(changedKinds.includes('main_session'))

    // 4. Subsequent activation after failure recovers cleanly back to active.
    roleSessionFailMode = 'none'
    const recoverRes = await fetch(`${baseUrl}/api/v1/main-session/activate`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${effectiveAdminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        provider: 'openai',
        modelId: 'gpt-5.6-sol',
        apiKey: 'sk-openai-recovered-key',
      }),
    })
    assert.equal(recoverRes.status, 200)
    const healthRecovered = await fetch(`${baseUrl}/api/v1/health`).then((r) => r.json())
    assert.equal(healthRecovered.mainSessionStatus, 'active')
    assert.deepEqual(healthRecovered.degradedReasons, [])
    assert.ok(readFileSync(hubYamlPath, 'utf8').includes('openai/gpt-5.6-sol'))

    unsub?.()
  } finally {
    if (prevPiAgentDir === undefined) {
      delete process.env.SA_PI_AGENT_DIR
    } else {
      process.env.SA_PI_AGENT_DIR = prevPiAgentDir
    }
    await running.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

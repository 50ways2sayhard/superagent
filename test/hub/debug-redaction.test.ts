import { test } from 'node:test'
import assert from 'node:assert/strict'
import { DatabaseSync } from 'node:sqlite'
import { isSensitiveKey, redactJsonString, redactValue } from '../../src/hub/inspect/redact.ts'
import { clientHub } from '../support/client-hub.ts'

const sentinel = (label: string) => ['redaction', 'check', 'sentinel', label].join('_')

test('redactValue and redactJsonString normalize camelCase, PascalCase, and hyphenated sensitive keys', () => {
  const sample = {
    login: 'alice',
    ticketId: 'T-123',
    keyPrefix: 'memory/plan/',
    stepKey: 'step-1',
    cacheKey: 'cache-abc',
    hasRefreshToken: true,
    hasSecret: false,
    webhookSecretConfigured: true,
    inputTokens: 42,
    tokenCount: 150,
    tokenUsage: 420,
    tokenLimit: 8192,
    tokenBudget: 16000,
    maxToken: 4096,
    token_hash: sentinel('token_hash'),
    apiKey: sentinel('api_key_camel'),
    webhookSecret: sentinel('webhook_secret'),
    accessToken: sentinel('access_token'),
    refreshToken: sentinel('refresh_token'),
    clientSecret: sentinel('client_secret'),
    botToken: sentinel('bot_token'),
    signingSecret: sentinel('signing_secret'),
    appPassword: sentinel('app_password'),
    'x-api-key': sentinel('header_x_api_key'),
    'api-key': sentinel('header_api_key'),
    'X-API-Key': sentinel('header_upper_api_key'),
    privateKey: sentinel('private_key'),
    sessionKey: sentinel('session_key'),
    signingKey: sentinel('signing_key'),
    authKey: sentinel('auth_key'),
    passphrase: sentinel('passphrase'),
    passPhrase: sentinel('pass_phrase'),
    encryptionKey: sentinel('encryption_key'),
    decryptionKey: sentinel('decryption_key'),
    masterKey: sentinel('master_key'),
    hmacKey: sentinel('hmac_key'),
    accessKey: sentinel('access_key'),
    apiKey2: sentinel('api_key_2'),
    token1: sentinel('token_1'),
    secret2: sentinel('secret_2'),
    secrets: { customField: sentinel('secrets_map_entry') },
    passwords: { primary: sentinel('passwords_map_entry') },
    cookies: { session: sentinel('cookies_map_entry') },
    credentials: { raw: sentinel('credentials') },
    nested: { authorization: sentinel('authorization'), ok: true },
  }

  for (const key of ['login', 'ticketId', 'keyPrefix', 'stepKey', 'cacheKey', 'inputTokens']) {
    assert.equal(isSensitiveKey(key), false, `expected benign key not to be sensitive: ${key}`)
  }

  for (const key of [
    'hasRefreshToken',
    'hasSecret',
    'has_secret',
    'has_password',
    'has_refresh_token',
    'hasApiKey',
    'webhookSecretConfigured',
    'secrets',
    'passwords',
    'cookies',
    'passphrase',
    'passPhrase',
    'encryptionKey',
    'decryptionKey',
    'masterKey',
    'hmacKey',
    'accessKey',
    'apiKey2',
    'token1',
    'secret2',
  ]) {
    assert.equal(isSensitiveKey(key), true, `expected key to be sensitive: ${key}`)
  }

  for (const obj of [
    redactValue(sample) as Record<string, any>,
    redactJsonString(JSON.stringify(sample)) as Record<string, any>,
  ]) {
    assert.equal(obj.login, 'alice')
    assert.equal(obj.ticketId, 'T-123')
    assert.equal(obj.keyPrefix, 'memory/plan/')
    assert.equal(obj.stepKey, 'step-1')
    assert.equal(obj.cacheKey, 'cache-abc')
    assert.equal(obj.hasRefreshToken, true)
    assert.equal(obj.hasSecret, false)
    assert.equal(obj.webhookSecretConfigured, true)
    assert.equal(obj.inputTokens, 42)
    assert.equal(obj.tokenCount, 150)
    assert.equal(obj.tokenUsage, 420)
    assert.equal(obj.tokenLimit, 8192)
    assert.equal(obj.tokenBudget, 16000)
    assert.equal(obj.maxToken, 4096)
    assert.equal(obj.token_hash, '[REDACTED]')
    assert.equal(obj.apiKey, '[REDACTED]')
    assert.equal(obj.webhookSecret, '[REDACTED]')
    assert.equal(obj.accessToken, '[REDACTED]')
    assert.equal(obj.refreshToken, '[REDACTED]')
    assert.equal(obj.clientSecret, '[REDACTED]')
    assert.equal(obj.botToken, '[REDACTED]')
    assert.equal(obj.signingSecret, '[REDACTED]')
    assert.equal(obj.appPassword, '[REDACTED]')
    assert.equal(obj['x-api-key'], '[REDACTED]')
    assert.equal(obj['api-key'], '[REDACTED]')
    assert.equal(obj['X-API-Key'], '[REDACTED]')
    assert.equal(obj.privateKey, '[REDACTED]')
    assert.equal(obj.sessionKey, '[REDACTED]')
    assert.equal(obj.signingKey, '[REDACTED]')
    assert.equal(obj.authKey, '[REDACTED]')
    assert.equal(obj.passphrase, '[REDACTED]')
    assert.equal(obj.passPhrase, '[REDACTED]')
    assert.equal(obj.encryptionKey, '[REDACTED]')
    assert.equal(obj.decryptionKey, '[REDACTED]')
    assert.equal(obj.masterKey, '[REDACTED]')
    assert.equal(obj.hmacKey, '[REDACTED]')
    assert.equal(obj.accessKey, '[REDACTED]')
    assert.equal(obj.apiKey2, '[REDACTED]')
    assert.equal(obj.token1, '[REDACTED]')
    assert.equal(obj.secret2, '[REDACTED]')
    assert.equal(obj.secrets, '[REDACTED]')
    assert.equal(obj.passwords, '[REDACTED]')
    assert.equal(obj.cookies, '[REDACTED]')
    assert.equal(obj.credentials, '[REDACTED]')
    assert.equal(obj.nested.authorization, '[REDACTED]')
    assert.equal(obj.nested.ok, true)
  }
})

test('non-boolean presence flags and non-numeric token metrics are redacted', () => {
  const sample = {
    hasSecret: sentinel('has_secret_string'),
    has_secret: sentinel('has_secret_snake'),
    has_password: sentinel('has_password_snake'),
    has_refresh_token: sentinel('has_refresh_token_snake'),
    hasApiKey: { raw: sentinel('has_api_key_obj') },
    webhookSecretConfigured: sentinel('webhook_configured_string'),
    tokenCount: sentinel('token_count_string'),
    maxToken: sentinel('max_token_string'),
    secretTokenCount: 99,
    hasRefreshToken: true,
    hasSecretBool: false,
  }

  for (const obj of [
    redactValue(sample) as Record<string, any>,
    redactJsonString(JSON.stringify(sample)) as Record<string, any>,
  ]) {
    assert.equal(obj.hasSecret, '[REDACTED]')
    assert.equal(obj.has_secret, '[REDACTED]')
    assert.equal(obj.has_password, '[REDACTED]')
    assert.equal(obj.has_refresh_token, '[REDACTED]')
    assert.equal(obj.hasApiKey, '[REDACTED]')
    assert.equal(obj.webhookSecretConfigured, '[REDACTED]')
    assert.equal(obj.tokenCount, '[REDACTED]')
    assert.equal(obj.maxToken, '[REDACTED]')
    assert.equal(obj.secretTokenCount, '[REDACTED]')
    assert.equal(obj.hasRefreshToken, true)
    assert.equal(obj.hasSecretBool, false)
  }
})

test('diagnostic HTTP routes redact camelCase and hyphenated secret keys for readonly_debug tokens', async (t) => {
  const h = await clientHub(t)

  const created = await h.call('/api/v1/users/add', {
    login: 'dbg-redact',
    scope: 'readonly_debug',
  })
  assert.equal(created.status, 200)
  const dbgToken = created.body.token as string
  assert.ok(dbgToken)

  const sensitivePayload = {
    webhookSecret: sentinel('webhook_secret'),
    accessToken: sentinel('access_token'),
    refreshToken: sentinel('refresh_token'),
    clientSecret: sentinel('client_secret'),
    botToken: sentinel('bot_token'),
    signingSecret: sentinel('signing_secret'),
    appPassword: sentinel('app_password'),
    'x-api-key': sentinel('header_x_api_key'),
    'api-key': sentinel('header_api_key'),
    login: 'alice',
    stepKey: 'step-1',
    hasRefreshToken: true,
  }
  const sensitiveKeys = [
    'webhookSecret',
    'accessToken',
    'refreshToken',
    'clientSecret',
    'botToken',
    'signingSecret',
    'appPassword',
    'x-api-key',
    'api-key',
  ] as const
  const sentinels = sensitiveKeys.map((k) => sensitivePayload[k])

  const db = new DatabaseSync(h.dbPath)
  t.after(() => db.close())
  const now = Date.now()
  db.prepare("INSERT INTO journal (at, kind, data) VALUES (?, 'test.redact_canary', ?)").run(
    now,
    JSON.stringify(sensitivePayload),
  )
  db.prepare(
    "INSERT INTO effect (kind, payload, next_at, done, attempts) VALUES ('eval', ?, 0, -1, 1)",
  ).run(JSON.stringify(sensitivePayload))

  const journalRes = await h.call(
    '/api/v1/debug/journal',
    { kind: 'test.redact_canary', limit: 10 },
    dbgToken,
  )
  assert.equal(journalRes.status, 200)
  const journalStr = JSON.stringify(journalRes.body)
  for (const s of sentinels) {
    assert.equal(journalStr.includes(s), false, `sentinel leaked in debug/journal: ${s}`)
  }
  assert.equal(journalRes.body.entries.length, 1)
  for (const k of sensitiveKeys) {
    assert.equal(
      journalRes.body.entries[0].data[k],
      '[REDACTED]',
      `expected [REDACTED] for journal.${k}`,
    )
  }
  assert.equal(journalRes.body.entries[0].data.login, 'alice')
  assert.equal(journalRes.body.entries[0].data.stepKey, 'step-1')
  assert.equal(journalRes.body.entries[0].data.hasRefreshToken, true)

  const queuesRes = await h.call('/api/v1/debug/queues', { state: 'dead' }, dbgToken)
  assert.equal(queuesRes.status, 200)
  const queuesStr = JSON.stringify(queuesRes.body)
  for (const s of sentinels) {
    assert.equal(queuesStr.includes(s), false, `sentinel leaked in debug/queues: ${s}`)
  }
  assert.equal(queuesRes.body.effects.length, 1)
  for (const k of sensitiveKeys) {
    assert.equal(
      queuesRes.body.effects[0].payload[k],
      '[REDACTED]',
      `expected [REDACTED] for effect.${k}`,
    )
  }
  assert.equal(queuesRes.body.effects[0].payload.login, 'alice')
  assert.equal(queuesRes.body.effects[0].payload.stepKey, 'step-1')
  assert.equal(queuesRes.body.effects[0].payload.hasRefreshToken, true)

  const bundleJsonRes = await h.call('/api/v1/debug/bundle', { format: 'json' }, dbgToken)
  assert.equal(bundleJsonRes.status, 200)
  const bundleJsonStr = JSON.stringify(bundleJsonRes.body)
  for (const s of sentinels) {
    assert.equal(bundleJsonStr.includes(s), false, `sentinel leaked in debug/bundle (json): ${s}`)
  }
  const bundleJournalEntry = (bundleJsonRes.body.bundle.recentJournal.entries as any[]).find(
    (e) => e.kind === 'test.redact_canary',
  )
  assert.ok(bundleJournalEntry, 'expected sentinel journal entry in debug/bundle')
  for (const k of sensitiveKeys) {
    assert.equal(
      bundleJournalEntry.data[k],
      '[REDACTED]',
      `expected [REDACTED] for bundle.recentJournal.${k}`,
    )
  }
  const bundleEffect = bundleJsonRes.body.bundle.queues.effects[0]
  assert.ok(bundleEffect, 'expected sentinel effect in debug/bundle')
  for (const k of sensitiveKeys) {
    assert.equal(
      bundleEffect.payload[k],
      '[REDACTED]',
      `expected [REDACTED] for bundle.queues.effects.${k}`,
    )
  }

  const bundleMdRes = await h.call('/api/v1/debug/bundle', { format: 'markdown' }, dbgToken)
  assert.equal(bundleMdRes.status, 200)
  const bundleMdStr = JSON.stringify(bundleMdRes.body)
  for (const s of sentinels) {
    assert.equal(bundleMdStr.includes(s), false, `sentinel leaked in debug/bundle (markdown): ${s}`)
  }
})

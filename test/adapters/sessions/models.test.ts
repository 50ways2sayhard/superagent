// models.ts: pi config value resolution and the models.json → provider build path.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { loadPiModels, resolveConfigValue } from '../../../src/adapters/sessions/shared/models.ts'

const dir = () => mkdtempSync(join(tmpdir(), 'sa-spike-models-'))

test('resolveConfigValue: literals, env refs, escapes, commands', () => {
  const env = { KEY: 'k-value' }
  assert.equal(resolveConfigValue('plain-key', env), 'plain-key')
  assert.equal(resolveConfigValue('$KEY', env), 'k-value')
  assert.equal(resolveConfigValue('${KEY}', env), 'k-value')
  assert.equal(resolveConfigValue('pre-${KEY}-post', env), 'pre-k-value-post')
  assert.equal(resolveConfigValue('$$KEY', env), '$KEY')
  assert.equal(resolveConfigValue('$!cmd', env), '!cmd')
  assert.equal(resolveConfigValue('$MISSING', env), undefined)
  assert.equal(resolveConfigValue('!echo hi', env), 'hi')
  assert.equal(resolveConfigValue('!definitely-not-a-real-cmd-xyz', env), undefined)
})

test('loadPiModels builds providers from a models.json + auth.json + settings.json', () => {
  const d = dir()
  writeFileSync(
    join(d, 'models.json'),
    JSON.stringify({
      providers: {
        'local-gateway': {
          api: 'openai-completions',
          apiKey: '$SPIKE_TEST_KEY',
          baseUrl: 'http://127.0.0.1:1/v1',
          models: [{ id: 'm1', contextWindow: 1_048_576 }, { id: 'm2' }],
        },
        deepseek: { baseUrl: 'https://gw.example/v1' }, // builtin fallback list, key from auth.json
      },
    }),
  )
  writeFileSync(join(d, 'auth.json'), JSON.stringify({ deepseek: { type: 'api_key', key: 'k' } }))
  writeFileSync(
    join(d, 'settings.json'),
    JSON.stringify({ defaultProvider: 'deepseek', defaultModel: 'deepseek-v4-flash' }),
  )

  const old = process.env.SPIKE_TEST_KEY
  process.env.SPIKE_TEST_KEY = 'test-key'
  try {
    const loaded = loadPiModels(d)
    assert.deepEqual(loaded.defaultModel, { provider: 'deepseek', modelId: 'deepseek-v4-flash' })
    assert.ok(loaded.models.getModel('local-gateway', 'm1'))
    assert.ok(loaded.models.getModel('local-gateway', 'm2'))
    assert.ok(loaded.models.getModel('deepseek', 'deepseek-v4-flash'))
    assert.equal(loaded.models.getModel('local-gateway', 'missing'), undefined)
    const gateway = loaded.catalog.providers.find((p) => p.id === 'local-gateway')
    assert.equal(gateway?.models.find((m) => m.id === 'm1')?.contextWindow, 1_048_576)
    assert.equal(gateway?.models.find((m) => m.id === 'm2')?.contextWindow, 128_000)
  } finally {
    if (old === undefined) delete process.env.SPIKE_TEST_KEY
    else process.env.SPIKE_TEST_KEY = old
  }
})

test('loadPiModels ignores providers without an api or baseUrl', () => {
  const d = dir()
  writeFileSync(
    join(d, 'models.json'),
    JSON.stringify({
      providers: { broken: { apiKey: 'k' }, also_broken: { api: 'openai-completions' } },
    }),
  )
  const loaded = loadPiModels(d, {})
  assert.equal(loaded.models.getModels().length, 0)
})

test('loadPiModels registers built-in anthropic and openai providers from env keys without models.json', () => {
  const d = dir()
  const loaded = loadPiModels(d, {
    ANTHROPIC_API_KEY: 'sk-ant-test',
    OPENAI_API_KEY: 'sk-openai-test',
  })
  assert.ok(loaded.models.getModel('anthropic', 'claude-sonnet-4-5'))
  assert.ok(loaded.models.getModel('openai', 'gpt-5.6-sol'))
  assert.equal(
    loaded.catalog.providers.some((p) => p.id === 'anthropic' && !p.local),
    true,
  )
  assert.equal(
    loaded.catalog.providers.some((p) => p.id === 'openai' && !p.local),
    true,
  )
  assert.deepEqual(loaded.defaultModel, { provider: 'anthropic', modelId: 'claude-sonnet-4-5' })
})

test('loadPiModels preserves models.json precedence over env API keys', () => {
  const d = dir()
  writeFileSync(
    join(d, 'models.json'),
    JSON.stringify({
      providers: {
        anthropic: {
          api: 'anthropic-messages',
          baseUrl: 'https://custom-gateway.example/v1',
          apiKey: 'custom-gw-key',
          models: [{ id: 'custom-claude' }],
        },
      },
    }),
  )
  const loaded = loadPiModels(d, {
    ANTHROPIC_API_KEY: 'sk-ant-env',
    OPENAI_API_KEY: 'sk-openai-env',
  })
  const anthropic = loaded.catalog.providers.find((p) => p.id === 'anthropic')
  assert.deepEqual(
    anthropic?.models.map((m) => m.id),
    ['custom-claude'],
  )
  assert.equal(loaded.models.getModel('anthropic', 'claude-sonnet-4-5'), undefined)
  assert.ok(loaded.models.getModel('openai', 'gpt-5.6-sol'))
})

test('loadPiModels honors per-model api override, registers mixed APIs, forwards thinkingLevelMap, and skips unsupported explicit api', async () => {
  const d = dir()
  writeFileSync(
    join(d, 'models.json'),
    JSON.stringify({
      providers: {
        'local-gateway': {
          api: 'openai-completions',
          apiKey: 'test-key',
          baseUrl: 'http://127.0.0.1:1/v1',
          compat: { sendSessionAffinityHeaders: true },
          models: [
            { id: 'm-completions' },
            {
              id: 'm-responses',
              api: 'openai-responses',
              compat: { supportsOpenAIGrammarTools: true, supportsStrictMode: true },
              thinkingLevelMap: { high: 'high', low: 'low', medium: null },
            },
            { id: 'm-unsupported', api: 'unknown-api' },
          ],
        },
      },
    }),
  )

  const loaded = loadPiModels(d, {})
  const completionsModel = loaded.models.getModel('local-gateway', 'm-completions')
  const responsesModel = loaded.models.getModel('local-gateway', 'm-responses')
  assert.equal(completionsModel?.api, 'openai-completions')
  assert.equal(responsesModel?.api, 'openai-responses')
  assert.deepEqual(responsesModel?.compat, {
    sendSessionAffinityHeaders: true,
    supportsOpenAIGrammarTools: true,
    supportsStrictMode: true,
  })
  assert.deepEqual(responsesModel?.thinkingLevelMap, { high: 'high', low: 'low', medium: null })
  assert.equal(loaded.models.getModel('local-gateway', 'm-unsupported'), undefined)
  const gatewayCatalog = loaded.catalog.providers.find((p) => p.id === 'local-gateway')
  assert.deepEqual(
    gatewayCatalog?.models.map((m) => m.id),
    ['m-completions', 'm-responses'],
  )

  const seenUrls: string[] = []
  assert.ok(responsesModel)
  const stream = loaded.models.stream(
    responsesModel,
    { messages: [{ role: 'user', content: 'hi', timestamp: Date.now() }] },
    {
      apiKey: 'test-key',
      fetch: async (input) => {
        seenUrls.push(String(input))
        throw new Error('sentinel-stop')
      },
    },
  )
  for await (const _ev of stream) {
    // Drain stream until error event completes.
  }
  assert.ok(seenUrls.length >= 1, 'expected stream to invoke fetch')
  assert.match(seenUrls[0], /\/responses(?:\?|$)/)
  assert.doesNotMatch(seenUrls[0], /\/chat\/completions(?:\?|$)/)
})

test('loadPiModels loads models with valid per-model api when provider omits api', () => {
  const d = dir()
  writeFileSync(
    join(d, 'models.json'),
    JSON.stringify({
      providers: {
        mixed: {
          apiKey: 'test-key',
          baseUrl: 'http://127.0.0.1:1/v1',
          models: [{ id: 'only-responses', api: 'openai-responses' }, { id: 'no-api' }],
        },
      },
    }),
  )
  const loaded = loadPiModels(d, {})
  assert.equal(loaded.models.getModel('mixed', 'only-responses')?.api, 'openai-responses')
  assert.equal(loaded.models.getModel('mixed', 'no-api'), undefined)
})

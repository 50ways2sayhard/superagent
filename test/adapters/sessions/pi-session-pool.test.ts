import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdtempSync, rmSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import { createModels, createProvider } from '@earendil-works/pi-ai/models'
import { defineExtension } from '@earendil-works/pi-durable'
import type { McpSessionBridge } from '../../../src/domain/integration.ts'
import { PI_BACKGROUND_CTX, PiSessionPool } from '../../../src/adapters/sessions/shared/pi-host.ts'

function sseText(text: string): string {
  return [
    `data: ${JSON.stringify({
      id: 'chatcmpl-1',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'm1',
      choices: [{ index: 0, delta: { role: 'assistant', content: text }, finish_reason: null }],
    })}`,
    `data: ${JSON.stringify({
      id: 'chatcmpl-1',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'm1',
      choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
    })}`,
    'data: [DONE]',
    '',
  ].join('\n\n')
}

async function startStubLlm(t: test.TestContext) {
  const requests: Array<{ model?: string; messages: Array<{ role: string; content: unknown }> }> =
    []
  const server = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8')) as {
        model?: string
        messages?: Array<{ role: string; content: unknown }>
      }
      requests.push({ model: body.model, messages: body.messages ?? [] })
      res.writeHead(200, { 'content-type': 'text/event-stream' })
      res.end(sseText('ok'))
    })
  })
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
  const { port } = server.address() as AddressInfo
  t.after(() => new Promise<void>((resolve) => server.close(() => resolve())))

  const baseUrl = `http://127.0.0.1:${port}/v1`
  const models = createModels()
  models.setProvider(
    createProvider({
      id: 'stub',
      name: 'stub',
      baseUrl,
      auth: {
        apiKey: { name: 'stub key', resolve: async () => ({ auth: { apiKey: 'stub-key' } }) },
      },
      models: [
        {
          id: 'm1',
          name: 'm1',
          api: 'openai-completions',
          provider: 'stub',
          baseUrl,
          input: ['text'],
          reasoning: false,
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          contextWindow: 32_000,
          maxTokens: 4_096,
        } as never,
        {
          id: 'm2',
          name: 'm2',
          api: 'openai-completions',
          provider: 'stub',
          baseUrl,
          input: ['text'],
          reasoning: false,
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          contextWindow: 32_000,
          maxTokens: 4_096,
        } as never,
      ],
      api: { 'openai-completions': openaiCompletions } as never,
    }),
  )
  return { models, requests }
}

test('PiSessionPool enforces open guard, caches sessions, syncs models, inspects context, and evicts cleanly', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-pi-pool-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const { models } = await startStubLlm(t)

  const pool = new PiSessionPool<{ entityId: string; servers: string[] }>({
    dir,
    models,
    notOpenError: 'custom pool not open',
    getMcpServerIds: (entry) => entry.meta.servers,
  })
  t.after(() => pool.close())

  assert.equal(pool.isOpen, false)
  assert.throws(() => pool.assertOpen(), /custom pool not open/)
  await assert.rejects(
    pool.ensureSession({
      key: 'k1',
      create: () => ({
        meta: { entityId: 'e1', servers: [] },
        cwd: dir,
        model: { provider: 'stub', modelId: 'm1' },
        extension: defineExtension({ name: 'test-ext' }),
      }),
    }),
    /custom pool not open/,
  )

  await pool.open()
  assert.equal(pool.isOpen, true)

  let createCalls = 0
  const first = await pool.ensureSession({
    key: 'k1',
    cachedModel: { provider: 'stub', modelId: 'm1' },
    create: () => {
      createCalls += 1
      return {
        meta: { entityId: 'e1', servers: [] },
        cwd: dir,
        model: { provider: 'stub', modelId: 'm1' },
        extension: defineExtension({ name: 'test-ext' }),
      }
    },
  })
  assert.equal(createCalls, 1)
  assert.equal(existsSync(join(dir, 'k1', 'session.sqlite')), true)

  // Cached hit syncs model config without re-creating the session.
  const cached = await pool.ensureSession({
    key: 'k1',
    cachedModel: { provider: 'stub', modelId: 'm2' },
    create: () => {
      createCalls += 1
      throw new Error('should not recreate cached session')
    },
  })
  assert.equal(cached, first)
  assert.equal(createCalls, 1)
  const agentAfterCachedSync = await first.root.agent(PI_BACKGROUND_CTX)
  assert.equal(agentAfterCachedSync.model?.modelId, 'm2')

  // syncAllModels reconfigures active sessions.
  pool.syncAllModels(() => ({ provider: 'stub', modelId: 'm1' }))
  await new Promise((resolve) => setTimeout(resolve, 25))
  const agentAfterBroadcast = await first.root.agent(PI_BACKGROUND_CTX)
  assert.equal(agentAfterBroadcast.model?.modelId, 'm1')

  // inspectContext supports both direct key and predicate lookup.
  const byKey = await pool.inspectContext('k1')
  assert.ok(byKey)
  const byPredicate = await pool.inspectContext((entry) => entry.meta.entityId === 'e1')
  assert.ok(byPredicate)
  assert.equal(await pool.inspectContext('missing'), undefined)
  assert.equal(await pool.inspectContext((entry) => entry.meta.entityId === 'missing'), undefined)

  // evictMatching removes matching entries, invokes onEvict, and closes harness.
  const evictedMeta: string[] = []
  const evictedKeys = await pool.evictMatching((entry) => entry.key === 'k1', {
    onEvict: (entry) => evictedMeta.push(entry.meta.entityId),
  })
  assert.deepEqual(evictedKeys, ['k1'])
  assert.deepEqual(evictedMeta, ['e1'])
  assert.equal(await pool.inspectContext('k1'), undefined)
  assert.deepEqual([...pool.keys()], [])
})

test('PiSessionPool wires MCP bridge refresh, submits turns with watcher callbacks, and unsubscribes on close', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-pi-pool-turn-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const { models, requests } = await startStubLlm(t)

  let changeListener: (() => void) | undefined
  let unsubscribed = false
  const toolsCalls: string[][] = []
  const bridge: McpSessionBridge = {
    servers: () => [],
    toolsForServers: async (serverIds) => {
      toolsCalls.push([...serverIds])
      return [
        {
          serverId: 'srv1',
          serverName: 'Server One',
          accessMode: 'read_only',
          tools: [{ name: 'ping', description: 'Ping', inputSchema: { type: 'object' } }],
        },
      ]
    },
    callTool: async () => ({
      isError: false,
      rawText: 'pong',
      content: [{ type: 'text', text: 'pong' }],
      truncated: false,
    }),
    subscribeChanged: (fn) => {
      changeListener = fn
      return () => {
        unsubscribed = true
      }
    },
  }

  const pool = new PiSessionPool<{ id: string }>({
    dir,
    models,
    getMcpServerIds: () => ['srv1'],
  })
  t.after(() => pool.close())

  pool.bindMcpBridge(() => bridge)
  await pool.open()

  const entry = await pool.ensureSession({
    key: 'sess-1',
    create: () => ({
      meta: { id: 'sess-1' },
      cwd: dir,
      model: { provider: 'stub', modelId: 'm1' },
      extension: defineExtension({ name: 'test-ext' }),
      mcp: { serverIds: ['srv1'], isReadOnly: () => true },
    }),
  })
  assert.ok(entry.mcpBundle)
  assert.deepEqual(toolsCalls, [['srv1']])

  // Triggering bridge change refreshes MCP tools for active sessions.
  changeListener?.()
  await new Promise((resolve) => setTimeout(resolve, 25))
  assert.equal(toolsCalls.length, 2)

  // submitTurn delivers input and fires onStart + onIdle watcher callbacks.
  let started = 0
  let resolveIdle: (() => void) | undefined
  const idlePromise = new Promise<void>((resolve) => {
    resolveIdle = resolve
  })
  const sub = await pool.submitTurn(entry, {
    content: 'hello pool',
    requestId: 'req-1',
    entry: { kind: 'sa.test', data: { ok: true } },
    readConfirmedMemories: () => '- fact A',
    watch: {
      onStart: () => {
        started += 1
      },
      onIdle: () => {
        resolveIdle?.()
      },
    },
  })
  assert.ok(sub.id)
  await idlePromise
  assert.equal(started, 1)
  assert.equal(requests.length, 1)

  await pool.close()
  assert.equal(pool.isOpen, false)
  assert.equal(unsubscribed, true)
})

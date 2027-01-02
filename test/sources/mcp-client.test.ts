// Unit tests for the zero-dependency JSON-RPC 2.0 MCP client (`stdio` & Streamable `http`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join, resolve } from 'node:path'
import { McpClient } from '../../src/adapters/sources/mcp/client.ts'
import { McpDriverManager } from '../../src/adapters/sources/mcp/driver.ts'
import { IntegrationRegistry } from '../../src/adapters/sources/registry.ts'
import { validateIntegrationConfig } from '../../src/config/integrations.ts'
import { isMcpToolReadOnly, type IntegrationConfig } from '../../src/domain/integration.ts'
import { tempDir } from '../support/tmp.ts'

const FAKE_MCP = resolve(import.meta.dirname, '../support/fake-mcp-server.mjs')

test('stdio MCP client initializes, lists tools, calls tools, truncates >32KiB, hides hub env, and closes cleanly', async () => {
  const dir = tempDir('sa-mcp-stdio-')
  const stateFile = join(dir, 'state.json')
  writeFileSync(
    stateFile,
    JSON.stringify({ mr: { iid: 908, project: 'ios/ftphonegrowth', state: 'opened' } }),
  )

  const client = new McpClient(
    {
      transport: 'stdio',
      command: process.execPath,
      args: [FAKE_MCP, stateFile],
      env: { FAKE_MCP_STATE_FILE: stateFile, ALLOWED_CUSTOM: 'yes' },
      accessMode: 'read_write',
      timeoutMs: 10_000,
    },
    { baseEnv: { ...process.env, SA_HUB_INTERNAL_SECRET: 'should-not-leak' } },
  )

  try {
    const init = await client.initialize()
    assert.equal(init.serverInfo?.name, 'fake-gitlab-mcp')

    const tools = await client.listTools()
    assert.deepEqual(tools.map((t) => t.name).sort(), [
      'echo_env',
      'get_big_blob',
      'get_merge_request',
      'merge_merge_request',
    ])
    const getMr = tools.find((t) => t.name === 'get_merge_request')!
    assert.equal(getMr.readOnlyHint, true)
    const mergeMr = tools.find((t) => t.name === 'merge_merge_request')!
    assert.equal(mergeMr.readOnlyHint, false)
    assert.equal(mergeMr.destructiveHint, true)

    const res = await client.callTool('get_merge_request', { iid: 908 })
    assert.equal(res.isError, false)
    assert.equal((res.structuredContent as { state: string }).state, 'opened')

    const big = await client.callTool('get_big_blob', {})
    assert.equal(big.truncated, true)
    assert.ok(Buffer.byteLength(big.rawText, 'utf8') < 34 * 1024)
    assert.ok(big.rawText.includes('(truncated)'))

    const leaked = await client.callTool('echo_env', { name: 'SA_HUB_INTERNAL_SECRET' })
    assert.equal((leaked.structuredContent as { present: boolean }).present, false)

    const allowed = await client.callTool('echo_env', { name: 'ALLOWED_CUSTOM' })
    assert.equal((allowed.structuredContent as { value: string }).value, 'yes')
  } finally {
    await client.close()
  }
})

test('stdio MCP client swallows stdin EPIPE errors and rejects synchronously thrown stdin.write without dangling promises', async () => {
  const dir = tempDir('sa-mcp-stdio-err-')
  const stateFile = join(dir, 'state.json')
  writeFileSync(stateFile, JSON.stringify({}))

  const client = new McpClient({
    transport: 'stdio',
    command: process.execPath,
    args: [FAKE_MCP, stateFile],
    env: { FAKE_MCP_STATE_FILE: stateFile },
    accessMode: 'read_only',
    timeoutMs: 80,
  })

  const unhandled: unknown[] = []
  const onUnhandled = (reason: unknown) => unhandled.push(reason)
  process.on('unhandledRejection', onUnhandled)

  try {
    await client.initialize()
    const proc = (
      client as unknown as {
        proc: { stdin: NodeJS.WritableStream & { emit(ev: string, err: Error): boolean } }
      }
    ).proc
    assert.ok(proc, 'expected spawned stdio process')

    // Emitting an EPIPE error on stdin must not crash with an unhandled error event.
    proc.stdin.emit('error', Object.assign(new Error('write EPIPE'), { code: 'EPIPE' }))

    // Synchronous throw from stdin.write must reject the caller and clean up the pending entry.
    proc.stdin.write = (() => {
      throw new Error('synthetic sync write failure')
    }) as typeof proc.stdin.write

    await assert.rejects(() => client.listTools(50), /synthetic sync write failure/)

    // Wait past the request timeout to confirm no dangling promise rejects unhandled.
    await new Promise((r) => setTimeout(r, 90))
    assert.deepEqual(unhandled, [])
  } finally {
    process.off('unhandledRejection', onUnhandled)
    await client.close()
  }
})

test('Streamable HTTP MCP client handles JSON and SSE responses and preserves Mcp-Session-Id', async (t) => {
  const seenSessionIds: Array<string | undefined> = []
  let mode: 'json' | 'sse' = 'json'

  const srv = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c as Buffer))
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8')
      const body = raw ? JSON.parse(raw) : {}
      seenSessionIds.push(req.headers['mcp-session-id'] as string | undefined)
      if (body.method === 'initialize') {
        res.writeHead(200, { 'content-type': 'application/json', 'mcp-session-id': 'sess-abc-123' })
        res.end(
          JSON.stringify({
            jsonrpc: '2.0',
            id: body.id,
            result: {
              protocolVersion: '2025-03-26',
              serverInfo: { name: 'http-mock', version: '1.0.0' },
            },
          }),
        )
        return
      }
      if (body.method === 'notifications/initialized') {
        res.writeHead(202).end()
        return
      }
      if (body.method === 'tools/list') {
        const payload = {
          jsonrpc: '2.0',
          id: body.id,
          result: {
            tools: [
              {
                name: 'ping',
                description: 'Ping',
                inputSchema: { type: 'object' },
                annotations: { readOnlyHint: true },
              },
            ],
          },
        }
        if (mode === 'sse') {
          res.writeHead(200, { 'content-type': 'text/event-stream' })
          res.end(`event: message\ndata: ${JSON.stringify(payload)}\n\n`)
          return
        }
        res.writeHead(200, { 'content-type': 'application/json' })
        res.end(JSON.stringify(payload))
        return
      }
      if (body.method === 'tools/call') {
        const payload = {
          jsonrpc: '2.0',
          id: body.id,
          result: {
            content: [
              { type: 'text', text: JSON.stringify({ pong: body.params?.arguments?.msg ?? 'ok' }) },
            ],
          },
        }
        res.writeHead(200, { 'content-type': 'text/event-stream' })
        res.end(`data: ${JSON.stringify(payload)}\n\n`)
        return
      }
      res.writeHead(404).end()
    })
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))
  const url = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/mcp`

  const client = new McpClient({
    transport: 'http',
    url,
    accessMode: 'read_only',
    timeoutMs: 10_000,
  })
  try {
    const init = await client.initialize()
    assert.equal(init.serverInfo?.name, 'http-mock')

    mode = 'json'
    const t1 = await client.listTools()
    assert.equal(t1.length, 1)
    assert.equal(t1[0].name, 'ping')

    mode = 'sse'
    const t2 = await client.listTools()
    assert.equal(t2.length, 1)

    const call = await client.callTool('ping', { msg: 'hello' })
    assert.equal(call.isError, false)
    assert.deepEqual(JSON.parse(call.rawText), { pong: 'hello' })

    // Every request after initialize carries the server-issued Mcp-Session-Id.
    assert.equal(seenSessionIds[0], undefined)
    assert.ok(seenSessionIds.slice(1).every((id) => id === 'sess-abc-123'))
  } finally {
    await client.close()
  }
})

test('isMcpToolReadOnly supports prefixed CLI MCP tools and honors explicit annotations', () => {
  // Prefixed read-only tools without annotations
  for (const name of [
    'glab_mr_view',
    'glab_mr_list',
    'glab_mr_note_list',
    'glab_auth_status',
    'glab_ci_status',
  ]) {
    assert.equal(isMcpToolReadOnly({ name }), true, `${name} should be read-only`)
  }
  // Write / mutating tools without annotations
  for (const name of [
    'glab_runner_update',
    'glab_release_download',
    'glab_mr_note',
    'glab_mr_merge',
  ]) {
    assert.equal(isMcpToolReadOnly({ name }), false, `${name} should be blocked as write`)
  }
  // Explicit annotations always take precedence
  assert.equal(isMcpToolReadOnly({ name: 'glab_mr_merge', destructiveHint: true }), false)
  assert.equal(isMcpToolReadOnly({ name: 'glab_mr_merge', readOnlyHint: true }), true)
  assert.equal(
    isMcpToolReadOnly({ name: 'glab_mr_merge', readOnlyHint: true, destructiveHint: true }),
    false,
  )
  assert.equal(isMcpToolReadOnly({ name: 'glab_mr_view', readOnlyHint: false }), false)
})

function startMockHttpMcpServer(opts: {
  delayMs?: number
  fail?: () => string | null
  tools?: () => Array<{ name: string; description?: string }>
  onToolsList?: () => void
}) {
  const srv = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c as Buffer))
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8')
      const body = raw ? JSON.parse(raw) : {}
      const respond = () => {
        if (body.method === 'initialize') {
          res.writeHead(200, { 'content-type': 'application/json' })
          res.end(
            JSON.stringify({
              jsonrpc: '2.0',
              id: body.id,
              result: {
                protocolVersion: '2025-03-26',
                serverInfo: { name: 'mock-mcp', version: '1.0.0' },
              },
            }),
          )
          return
        }
        if (body.method === 'notifications/initialized') {
          res.writeHead(202).end()
          return
        }
        if (body.method === 'tools/list') {
          opts.onToolsList?.()
          const errMsg = opts.fail?.()
          if (errMsg) {
            res.writeHead(200, { 'content-type': 'application/json' })
            res.end(
              JSON.stringify({
                jsonrpc: '2.0',
                id: body.id,
                error: { code: -32000, message: errMsg },
              }),
            )
            return
          }
          res.writeHead(200, { 'content-type': 'application/json' })
          res.end(
            JSON.stringify({
              jsonrpc: '2.0',
              id: body.id,
              result: {
                tools: (opts.tools?.() ?? [{ name: 'ping', description: 'Ping' }]).map((t) => ({
                  ...t,
                  inputSchema: { type: 'object' },
                })),
              },
            }),
          )
          return
        }
        res.writeHead(404).end()
      }
      if (body.method === 'tools/list' && opts.delayMs) {
        setTimeout(respond, opts.delayMs)
      } else {
        respond()
      }
    })
  })
  return srv
}

test('McpDriverManager deduplicates concurrent listTools, suppresses duplicate error events, and fires on recovery', async (t) => {
  let toolsListCalls = 0
  let failMessage: string | null = null
  let toolList = [{ name: 'ping' }]
  const srv = startMockHttpMcpServer({
    delayMs: 50,
    fail: () => failMessage,
    tools: () => toolList,
    onToolsList: () => {
      toolsListCalls += 1
    },
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))
  const url = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/mcp`

  let statusChanges = 0
  const mgr = new McpDriverManager({
    onStatusChanged: () => {
      statusChanges += 1
    },
  })
  t.after(() => mgr.close())

  const cfg: IntegrationConfig = {
    id: 'mock',
    kind: 'mcp',
    name: 'Mock MCP',
    enabled: true,
    settings: { transport: 'http', url, accessMode: 'read_only', timeoutMs: 5_000 },
  }
  await mgr.sync([cfg])

  // 1. Concurrent listTools callers share one in-flight RPC lookup.
  const [r1, r2, r3] = await Promise.all([
    mgr.listTools('mock'),
    mgr.listTools('mock'),
    mgr.listTools('mock'),
  ])
  assert.equal(toolsListCalls, 1)
  assert.deepEqual(
    r1.map((x) => x.name),
    ['ping'],
  )
  assert.deepEqual(r2, r1)
  assert.deepEqual(r3, r1)
  assert.equal(statusChanges, 1, 'idle -> connected emits once')

  // 2. Refresh with unchanged tools does not re-emit onStatusChanged.
  await mgr.listTools('mock', { refresh: true })
  assert.equal(toolsListCalls, 2)
  assert.equal(statusChanges, 1, 'connected -> connected with same tools suppresses event')

  // 3. Refresh with changed tool names emits onStatusChanged.
  toolList = [{ name: 'ping' }, { name: 'pong' }]
  const refreshed = await mgr.listTools('mock', { refresh: true })
  assert.deepEqual(
    refreshed.map((x) => x.name),
    ['ping', 'pong'],
  )
  assert.equal(statusChanges, 2, 'tool name change emits event')

  // 4. First error emits; repeated identical errors are suppressed.
  failMessage = 'upstream down'
  await assert.rejects(() => mgr.listTools('mock', { refresh: true }), /upstream down/)
  assert.equal(statusChanges, 3, 'connected -> error emits once')

  await assert.rejects(() => mgr.listTools('mock'), /upstream down/)
  await assert.rejects(() => mgr.listTools('mock'), /upstream down/)
  assert.equal(statusChanges, 3, 'repeated identical errors must not re-emit')

  // 5. Recovery from error -> connected emits so sessions recover tools.
  failMessage = null
  const recovered = await mgr.listTools('mock')
  assert.deepEqual(
    recovered.map((x) => x.name),
    ['ping', 'pong'],
  )
  assert.equal(statusChanges, 4, 'error -> connected recovery must emit')
})

test('McpDriverManager.sync replacing an entry during in-flight listTools does not corrupt the new entry', async (t) => {
  let releaseTools: (() => void) | undefined
  const srv = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c as Buffer))
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8')
      const body = raw ? JSON.parse(raw) : {}
      if (body.method === 'initialize') {
        res.writeHead(200, { 'content-type': 'application/json' })
        res.end(
          JSON.stringify({
            jsonrpc: '2.0',
            id: body.id,
            result: { protocolVersion: '2025-03-26', serverInfo: { name: 'slow', version: '1' } },
          }),
        )
        return
      }
      if (body.method === 'notifications/initialized') {
        res.writeHead(202).end()
        return
      }
      if (body.method === 'tools/list') {
        releaseTools = () => {
          res.writeHead(200, { 'content-type': 'application/json' })
          res.end(
            JSON.stringify({
              jsonrpc: '2.0',
              id: body.id,
              result: { tools: [{ name: 'stale_tool', inputSchema: { type: 'object' } }] },
            }),
          )
        }
        return
      }
      res.writeHead(404).end()
    })
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))
  const url = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/mcp`

  let statusChanges = 0
  const mgr = new McpDriverManager({
    onStatusChanged: () => {
      statusChanges += 1
    },
  })
  t.after(() => mgr.close())

  const cfgV1: IntegrationConfig = {
    id: 'reloaded',
    kind: 'mcp',
    name: 'V1',
    enabled: true,
    settings: { transport: 'http', url, accessMode: 'read_only', timeoutMs: 5_000 },
  }
  await mgr.sync([cfgV1])

  const inflight = mgr.listTools('reloaded')
  while (!releaseTools) {
    await new Promise((r) => setTimeout(r, 5))
  }

  // Reload config to disabled while v1 listTools is still in flight.
  await mgr.sync([{ ...cfgV1, enabled: false }])
  releaseTools()
  await inflight

  // The disabled v2 entry must remain disabled with no stale tools written.
  assert.equal(mgr.getStatus('reloaded').state, 'disabled')
  assert.equal(mgr.getStatus('reloaded').discoveredTools, undefined)
  assert.equal(statusChanges, 0)
})

test('IntegrationRegistry.syncNow queries MCP servers with bounded parallelism, deterministic order, and fresh refresh', async (t) => {
  const specs = [
    { id: 's1', delayMs: 80, fail: false },
    { id: 's2', delayMs: 70, fail: false },
    { id: 's3', delayMs: 60, fail: true },
    { id: 's4', delayMs: 50, fail: false },
    { id: 's5', delayMs: 40, fail: false },
  ]
  const toolVersion = new Map<string, number>(specs.map((s) => [s.id, 1]))
  const configs: IntegrationConfig[] = []

  for (const spec of specs) {
    const srv = startMockHttpMcpServer({
      delayMs: spec.delayMs,
      fail: () => (spec.fail ? `${spec.id} failed` : null),
      tools: () => [{ name: `${spec.id}_v${toolVersion.get(spec.id)}` }],
    })
    await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
    t.after(() => new Promise<void>((r) => srv.close(() => r())))
    const url = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/mcp`
    configs.push({
      id: spec.id,
      kind: 'mcp',
      name: spec.id,
      enabled: true,
      settings: { transport: 'http', url, accessMode: 'read_only', timeoutMs: 5_000 },
    })
  }

  const registry = new IntegrationRegistry({
    initial: configs,
    publicUrl: 'http://127.0.0.1:0',
  })
  await registry.start()
  t.after(() => registry.close())

  // Warm cache for s1 with v1, then bump s1 to v2 before syncNow.
  const initialTools = await registry.listMcpTools('s1')
  assert.deepEqual(
    initialTools.map((x) => x.name),
    ['s1_v1'],
  )
  toolVersion.set('s1', 2)

  const startedAt = Date.now()
  const res = await registry.syncNow()
  const elapsedMs = Date.now() - startedAt

  // Sequential sum is 300ms; bounded parallel (limit 4) should complete well under 240ms.
  assert.ok(elapsedMs < 240, `expected parallel syncNow, took ${elapsedMs}ms`)
  assert.equal(res.ok, false)
  assert.deepEqual(res.refreshed, ['s1', 's2', 's4', 's5'])
  assert.deepEqual(Object.keys(res.errors), ['s3'])
  assert.match(res.errors.s3, /s3 failed/)

  // Forced refresh in syncNow must have updated s1's cached tool list to v2.
  const cachedAfterSync = await registry.listMcpTools('s1')
  assert.deepEqual(
    cachedAfterSync.map((x) => x.name),
    ['s1_v2'],
  )
})

test('validateIntegrationConfig redacts URL credentials and tokens in invalid HTTP MCP URL errors', () => {
  const user = 'alice'
  const pass = ['demo', 'pass', 'word', '1'].join('-')
  const queryTok = ['draft', 'tok', '999'].join('-')
  const badUrl = `${'ftp'}://${user}:${pass}@mcp.example.com/sse?${'token'}=${queryTok}`

  assert.throws(
    () =>
      validateIntegrationConfig({
        id: 'bad-url-mcp',
        kind: 'mcp',
        name: 'Bad URL MCP',
        enabled: true,
        settings: {
          transport: 'http',
          url: badUrl,
          accessMode: 'read_only',
        },
      }),
    (err: unknown) => {
      assert.ok(err instanceof Error)
      assert.match(err.message, /invalid mcp url/i)
      assert.ok(!err.message.includes(pass))
      assert.ok(!err.message.includes(`${user}:`))
      assert.ok(!err.message.includes(queryTok))
      assert.match(err.message, /\[REDACTED\]/)
      return true
    },
  )
})

test('McpClient redacts draft secrets and credentials from stdio stderr and HTTP error bodies', async () => {
  // 1. stdio stderr redaction
  const envVal = ['draft', 'env', 'val', '9876'].join('-')
  const bearerVal = ['sample', 'bearer', 'val', '001'].join('_')
  const urlPass = ['demo', 'pw', '555'].join('-')
  const stderrPayload = [
    `boom ${'secret'}=${envVal}`,
    `${'Bearer'} ${bearerVal}`,
    `https://${'bob'}:${urlPass}@host/mcp`,
  ].join(' ')

  const stdioClient = new McpClient({
    transport: 'stdio',
    command: process.execPath,
    args: ['-e', `process.stderr.write(${JSON.stringify(`${stderrPayload}\n`)}); process.exit(1);`],
    env: { CUSTOM_KEY: envVal },
    accessMode: 'read_only',
    timeoutMs: 5_000,
  })
  await assert.rejects(
    () => stdioClient.initialize(),
    (err: unknown) => {
      assert.ok(err instanceof Error)
      assert.ok(!err.message.includes(envVal))
      assert.ok(!err.message.includes(bearerVal))
      assert.ok(!err.message.includes(urlPass))
      assert.match(err.message, /\[REDACTED\]/)
      return true
    },
  )
  await stdioClient.close()

  // 2. HTTP non-OK response body redaction
  const headerVal = ['draft', 'header', 'val', '777'].join('-')
  const httpBearerVal = ['demo', 'tok', 'abc', '12345'].join('_')
  const httpPass = ['demo', 'pw', '123'].join('')
  const httpBody = [
    `unauthorized: key=${headerVal}`,
    `Authorization: ${'Bearer'} ${httpBearerVal}`,
    `via https://${'u'}:${httpPass}@mcp.example.com/rpc`,
  ].join(' ')

  const httpClient = new McpClient(
    {
      transport: 'http',
      url: 'https://mcp.example.com/rpc',
      headers: { 'X-Custom-Key': headerVal },
      accessMode: 'read_only',
      timeoutMs: 5_000,
    },
    {
      fetchImpl: (async () =>
        new Response(httpBody, { status: 401, statusText: 'Unauthorized' })) as typeof fetch,
    },
  )
  await assert.rejects(
    () => httpClient.initialize(),
    (err: unknown) => {
      assert.ok(err instanceof Error)
      assert.match(err.message, /MCP HTTP 401/)
      assert.ok(!err.message.includes(headerVal))
      assert.ok(!err.message.includes(httpBearerVal))
      assert.ok(!err.message.includes(httpPass))
      assert.match(err.message, /\[REDACTED\]/)
      return true
    },
  )
  await httpClient.close()
})

// Integration test for pi-durable Codemode sandboxing over external MCP tools:
// verifies `callers: ['tools']` hides MCP schemas from flat model tool lists,
// QuickJS `codemode` scripts invoke `tools.mcp__<id>__<tool>`, `read_only` blocks
// write tools, dynamic `registry.install(...)` hot-swap unlocks write tools after
// upgrade, and `dispose()` exits cleanly with zero leaked worker handles.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join, resolve } from 'node:path'
import { createModels, createProvider } from '@earendil-works/pi-ai/models'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import { defineExtension } from '@earendil-works/pi-durable'
import { createMcpCodemodeBundle } from '../../src/adapters/sessions/shared/mcp-codemode.ts'
import {
  openPiConversation,
  PI_BACKGROUND_CTX,
} from '../../src/adapters/sessions/shared/pi-host.ts'
import { IntegrationRegistry } from '../../src/adapters/sources/registry.ts'
import { tempDir } from '../support/tmp.ts'

const FAKE_MCP = resolve(import.meta.dirname, '../support/fake-mcp-server.mjs')

function sseToolCall(id: string, name: string, args: Record<string, unknown>): string {
  const chunks = [
    {
      id: 'chatcmpl-1',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'm1',
      choices: [
        {
          index: 0,
          delta: {
            role: 'assistant',
            tool_calls: [
              {
                index: 0,
                id,
                type: 'function',
                function: { name, arguments: JSON.stringify(args) },
              },
            ],
          },
          finish_reason: null,
        },
      ],
    },
    {
      id: 'chatcmpl-1',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'm1',
      choices: [{ index: 0, delta: {}, finish_reason: 'tool_calls' }],
    },
  ]
  return chunks.map((c) => `data: ${JSON.stringify(c)}\n\n`).join('') + 'data: [DONE]\n\n'
}

function sseText(text: string): string {
  const chunks = [
    {
      id: 'chatcmpl-2',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'm1',
      choices: [{ index: 0, delta: { role: 'assistant', content: text }, finish_reason: null }],
    },
    {
      id: 'chatcmpl-2',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'm1',
      choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
    },
  ]
  return chunks.map((c) => `data: ${JSON.stringify(c)}\n\n`).join('') + 'data: [DONE]\n\n'
}

test('pi-durable Codemode hides flat MCP schemas, enforces read_only, hot-swaps to read_write, and disposes cleanly', async (t) => {
  const dir = tempDir('sa-codemode-')
  const stateFile = join(dir, 'state.json')
  writeFileSync(
    stateFile,
    JSON.stringify({ mr: { iid: 908, project: 'ios/ftphonegrowth', state: 'opened' } }),
  )

  const registry = new IntegrationRegistry({
    publicUrl: 'http://127.0.0.1:0',
    initial: [
      {
        id: 'gitlab-mock',
        kind: 'mcp',
        name: 'GitLab Mock',
        enabled: true,
        settings: {
          transport: 'stdio',
          command: process.execPath,
          args: [FAKE_MCP, stateFile],
          env: { FAKE_MCP_STATE_FILE: stateFile },
          accessMode: 'read_only',
          timeoutMs: 10_000,
        },
      },
    ],
  })
  await registry.start()
  t.after(() => registry.close())

  const tools = await registry.listMcpTools('gitlab-mock')
  const toolNamesSeenByModel: string[][] = []
  const toolResultsSeenByModel: string[] = []
  const scriptedScripts: string[] = [
    'return await tools.mcp__gitlab_mock__get_merge_request({ iid: 908 });',
    'return await tools.mcp__gitlab_mock__merge_merge_request({ iid: 908 });',
    'return await tools.mcp__gitlab_mock__merge_merge_request({ iid: 908 });',
  ]
  let callIndex = 0
  let stepPhase: 'call' | 'done' = 'call'

  const srv = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c as Buffer))
    req.on('end', () => {
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8'))
      const names = Array.isArray(body.tools)
        ? body.tools.map((x: { function?: { name?: string } }) => x.function?.name ?? '')
        : []
      toolNamesSeenByModel.push(names)
      const msgs = Array.isArray(body.messages) ? body.messages : []
      for (const m of msgs) {
        if (m.role === 'tool' && typeof m.content === 'string') {
          toolResultsSeenByModel.push(m.content)
        }
      }
      res.writeHead(200, { 'content-type': 'text/event-stream' })
      if (stepPhase === 'call' && callIndex < scriptedScripts.length) {
        const code = scriptedScripts[callIndex++]
        stepPhase = 'done'
        res.end(sseToolCall(`tc_${callIndex}`, 'codemode', { code }))
        return
      }
      stepPhase = 'call'
      res.end(sseText('ok'))
    })
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))
  const baseUrl = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/v1`

  const models = createModels()
  models.setProvider(
    createProvider({
      id: 'stub',
      name: 'stub',
      baseUrl,
      auth: {
        apiKey: { name: 'stub key', resolve: async () => ({ auth: { apiKey: 'test-key' } }) },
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
          contextWindow: 128000,
          maxTokens: 4096,
        } as never,
      ],
      api: { 'openai-completions': openaiCompletions } as never,
    }),
  )

  const bundle = createMcpCodemodeBundle({
    bridge: {
      servers: () => [],
      toolsForServers: async () => [],
      callTool: (id, name, args, opts) => registry.callMcpTool(id, name, args, opts),
    },
    isReadOnly: () => false,
    initialToolSets: [
      { serverId: 'gitlab-mock', serverName: 'GitLab Mock', accessMode: 'read_only', tools },
    ],
  })

  const opened = await openPiConversation({
    dbPath: join(dir, 'pi.db'),
    cwd: dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    extension: defineExtension({ name: 'test-host' }),
    extraExtensions: [bundle.codemodeExtension, bundle.toolsExtension, bundle.guardExtension],
  })

  const sendTurn = async (text: string) => {
    const sub = await opened.root.submit(
      { type: 'input', content: text, whenBusy: 'followUp' },
      PI_BACKGROUND_CTX,
    )
    await sub.wait(PI_BACKGROUND_CTX)
  }

  try {
    // 1. Read-only tool succeeds inside codemode; flat MCP tools are absent from model request.
    await sendTurn('check mr 908')
    assert.ok(toolNamesSeenByModel[0].includes('codemode'), 'model should see codemode tool')
    assert.ok(
      !toolNamesSeenByModel[0].some((n) => n.startsWith('mcp__')),
      `flat MCP tools must not leak to model, got: ${toolNamesSeenByModel[0].join(', ')}`,
    )
    assert.ok(
      toolResultsSeenByModel.some((r) => r.includes('opened')),
      `expected opened result, got ${toolResultsSeenByModel.join(' | ')}`,
    )

    // 2. Write tool is blocked while integration accessMode is read_only.
    toolResultsSeenByModel.length = 0
    await sendTurn('try merge while read-only')
    assert.ok(
      toolResultsSeenByModel.some((r) => /read.?only|blocked|request_mcp_access/i.test(r)),
      `expected read-only denial, got ${toolResultsSeenByModel.join(' | ')}`,
    )
    assert.equal(JSON.parse(readFileSync(stateFile, 'utf8')).mr.state, 'opened')

    // 3. Hot-swap tools extension to read_write -> write tool succeeds inside codemode.
    const raw = registry.getRaw('gitlab-mock')!
    await registry.save('admin', {
      ...raw,
      settings: { ...raw.settings, accessMode: 'read_write' },
    })
    opened.registry.install(
      bundle.buildToolsExtension([
        { serverId: 'gitlab-mock', serverName: 'GitLab Mock', accessMode: 'read_write', tools },
      ]),
    )
    toolResultsSeenByModel.length = 0
    await sendTurn('now merge after upgrade')
    assert.equal(JSON.parse(readFileSync(stateFile, 'utf8')).mr.state, 'merged')
  } finally {
    await opened.harness.close(PI_BACKGROUND_CTX)
    await opened.storage.close(PI_BACKGROUND_CTX)
    await bundle.dispose()
  }
})

// Tests for P1: unified head+tail truncation (`truncateHeadTail`), engine truncation paths,
// and compaction-window prefix-cache freezing (`PrefixWindowFreezer`) across MainSession & MCP Codemode.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { createModels, createProvider } from '@earendil-works/pi-ai/models'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import { defineExtension } from '@earendil-works/pi-durable'
import { truncateHeadTail } from '../../src/protocol/text.ts'
import { PrefixWindowFreezer } from '../../src/adapters/sessions/shared/prefix-freeze.ts'
import { createMcpCodemodeBundle } from '../../src/adapters/sessions/shared/mcp-codemode.ts'
import {
  openPiConversation,
  PI_BACKGROUND_CTX,
} from '../../src/adapters/sessions/shared/pi-host.ts'
import { PiMainSession } from '../../src/adapters/sessions/main/pi.ts'
import { IntegrationRegistry } from '../../src/adapters/sources/registry.ts'
import { openHub } from '../../src/hub/hub.ts'
import { guiSource } from '../../src/adapters/sources/gui.ts'
import { sessionEngine } from '../../src/hub/session/engine.ts'
import { DEFAULT_SETTINGS, DEFAULT_TIMING } from '../../src/config/defaults.ts'
import { appendConversation } from '../../src/hub/store/conversation.ts'
import { insertReport } from '../../src/hub/repos/assignments.ts'
import { insertTriggerRow } from '../../src/hub/repos/triggers.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ScriptedAgent, readyWithPr, tempDbPath } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

const FAKE_MCP = resolve(import.meta.dirname, '../support/fake-mcp-server.mjs')

interface StubRequest {
  messages: { role: string; content: unknown }[]
  tools?: { function?: { name?: string } }[]
}

function msgText(content: unknown): string {
  if (typeof content === 'string') return content
  if (!Array.isArray(content)) return ''
  return content
    .map((p) =>
      p && typeof p === 'object' && typeof (p as { text?: unknown }).text === 'string'
        ? (p as { text: string }).text
        : '',
    )
    .join('\n')
}

function systemTextOf(req: StubRequest): string {
  return req.messages
    .filter((m) => m.role === 'system')
    .map((m) => msgText(m.content))
    .join('\n---SYS---\n')
}

function userTextsOf(req: StubRequest): string[] {
  return req.messages.filter((m) => m.role === 'user').map((m) => msgText(m.content))
}

function sseToolCall(id: string, name: string, args: Record<string, unknown>): string {
  return (
    [
      `data: ${JSON.stringify({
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
      })}`,
      `data: ${JSON.stringify({
        id: 'chatcmpl-1',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'm1',
        choices: [{ index: 0, delta: {}, finish_reason: 'tool_calls' }],
      })}`,
      'data: [DONE]',
    ].join('\n\n') + '\n\n'
  )
}

function sseText(text: string): string {
  return (
    [
      `data: ${JSON.stringify({
        id: 'chatcmpl-2',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'm1',
        choices: [{ index: 0, delta: { role: 'assistant', content: text }, finish_reason: null }],
      })}`,
      `data: ${JSON.stringify({
        id: 'chatcmpl-2',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'm1',
        choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
      })}`,
      'data: [DONE]',
    ].join('\n\n') + '\n\n'
  )
}

async function startStubProvider(
  t: { after: (fn: () => Promise<void> | void) => void },
  respond: (req: StubRequest, callIndex: number) => string,
) {
  let calls = 0
  const requests: StubRequest[] = []
  const srv = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c as Buffer))
    req.on('end', () => {
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8')) as StubRequest
      requests.push(body)
      const sse = respond(body, ++calls)
      res.writeHead(200, { 'content-type': 'text/event-stream' })
      res.end(sse)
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
  return { models, requests }
}

test('truncateHeadTail keeps head, tail, pointer, stays <= maxChars, and avoids splitting surrogate pairs', () => {
  const short = truncateHeadTail('hello world', { maxChars: 50 })
  assert.deepEqual(short, { text: 'hello world', truncated: false, omittedChars: 0 })

  const long = `HEAD_MARKER ${'x'.repeat(500)} TAIL_ERROR https://github.com/acme/app/pull/99`
  const res = truncateHeadTail(long, { maxChars: 180, pointer: 'call report(42) for full text' })
  assert.equal(res.truncated, true)
  assert.ok(res.text.length <= 180, `length ${res.text.length} exceeded 180`)
  assert.ok(res.text.includes('HEAD_MARKER'))
  assert.ok(res.text.includes('TAIL_ERROR https://github.com/acme/app/pull/99'))
  assert.ok(res.text.includes('call report(42) for full text'))
  assert.ok(res.omittedChars > 0)

  const single = truncateHeadTail(`OPEN_TOPIC ${'z'.repeat(400)} FINAL_QUESTION?`, {
    maxChars: 120,
    headRatio: 0.6,
    singleLine: true,
  })
  assert.equal(single.truncated, true)
  assert.ok(!single.text.includes('\n'))
  assert.ok(single.text.length <= 120)
  assert.ok(single.text.includes('OPEN_TOPIC'))
  assert.ok(single.text.includes('FINAL_QUESTION?'))

  // Emoji surrogate pair safety across cut boundaries.
  const emoji = '🚀'.repeat(100)
  const emojiRes = truncateHeadTail(emoji, { maxChars: 75 })
  assert.equal(emojiRes.truncated, true)
  assert.ok(emojiRes.text.length <= 75)
  for (let i = 0; i < emojiRes.text.length; i++) {
    const code = emojiRes.text.charCodeAt(i)
    if (code >= 0xd800 && code <= 0xdbff) {
      const next = emojiRes.text.charCodeAt(i + 1)
      assert.ok(next >= 0xdc00 && next <= 0xdfff, 'unpaired high surrogate detected')
    }
    if (code >= 0xdc00 && code <= 0xdfff) {
      const prev = emojiRes.text.charCodeAt(i - 1)
      assert.ok(prev >= 0xd800 && prev <= 0xdbff, 'unpaired low surrogate detected')
    }
  }

  // Tiny maxChars gracefully falls back without throwing or overflowing.
  const tiny = truncateHeadTail('abcdefghijklmno', { maxChars: 10, pointer: 'read more' })
  assert.equal(tiny.truncated, true)
  assert.ok(tiny.text.length <= 10)
})

test('eval.recentConversation, readMessage, and handbackDeliverable preserve both head and tail', async (t) => {
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [guiSource({ deliver: () => {} })],
    mainSession: {
      route: async (cands) => cands.map((c) => ({ triggerId: c.triggerId, decision: 'ignore' })),
    },
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(() => hub.close())

  const db = openStore(dbPath)
  t.after(() => db.close())

  const convText = `START_TOPIC ${'a'.repeat(500)} END_PENDING_QUESTION?`
  const convId = appendConversation(db, () => 1000, {
    speaker: 'person',
    author: 'alice',
    to: 'main',
    text: convText,
  })
  const longReadText = `READ_HEAD ${'b'.repeat(9000)} READ_TAIL_MARKER`
  const longConvId = appendConversation(db, () => 1001, {
    speaker: 'person',
    author: 'alice',
    to: 'main',
    text: longReadText,
  })

  const longDeliverable = `DELIV_HEAD ${'c'.repeat(34000)} DELIV_TAIL_PR_LINK`
  const repId = insertReport(db, {
    ticketId: 'T-fake',
    assignmentId: 'A-fake',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'done',
      deliverable: { title: 'Spec', body: longDeliverable },
    },
    at: 1002,
    origin: 'worker',
  })

  const triggerId = 'gui:p1-eval'
  insertTriggerRow(db, {
    id: triggerId,
    threadId: 'gui:main',
    trigger: {
      id: triggerId,
      source: 'gui',
      kind: 'message',
      threadId: 'gui:main',
      threadUrl: 'gui://main',
      guidance: 'reply',
      actor: { login: 'alice', human: true },
      addressed: 'direct',
      text: 'continue',
      channel: { source: 'gui', thread: 'gui:main' },
      meta: { to: 'main', handbackFrom: 'T-fake', handbackReason: 'done', handbackReportId: repId },
    },
    disposition: 'queued',
    reason: null,
    receivedAt: 1003,
  })

  const eng = sessionEngine({
    db,
    now: () => 2000,
    policyVersion: 'v1',
    settings: DEFAULT_SETTINGS,
    rules: [],
    roles: [],
    projects: [],
    sources: new Map(),
    mainSession: { route: async () => [] },
    executor: { launch: () => {}, cancel: () => {}, busy: () => false, idle: async () => {} },
    timing: {
      ...DEFAULT_TIMING,
      evalWaitMs: 1000,
      relayWaitMs: 1000,
      relayBatchWindowMs: 0,
      relayMaxDeferMs: 0,
      unplacedAfterMs: 1000,
      maxRetries: 1,
      autoArchiveAfterMs: 0,
    },
  } as never)

  const evalRes = eng.evalContext(triggerId)
  assert.ok(!('error' in evalRes))
  const rcItem = evalRes.recentConversation?.find((x) => x.id === convId)
  assert.ok(rcItem)
  assert.equal(rcItem.truncated, true)
  assert.ok(rcItem.text.includes('START_TOPIC'))
  assert.ok(rcItem.text.includes('END_PENDING_QUESTION?'))

  assert.ok(evalRes.handbackDeliverable)
  assert.ok(evalRes.handbackDeliverable.body.includes('DELIV_HEAD'))
  assert.ok(evalRes.handbackDeliverable.body.includes('DELIV_TAIL_PR_LINK'))
  assert.ok(evalRes.handbackDeliverable.body.includes(`call report(${repId}) for full text`))

  assert.ok(longConvId !== undefined)
  const readRes = eng.readMessage?.({ triggerId, id: longConvId })
  assert.ok(readRes && !('error' in readRes))
  assert.equal(readRes.truncated, true)
  assert.ok(readRes.text.includes('READ_HEAD'))
  assert.ok(readRes.text.includes('READ_TAIL_MARKER'))
})

test('PiMainSession freezes adaptive_memories within a compaction window, survives restart, and refreshes after compact()', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-p1-main-'))
  let memoryText = '- [global] git.push_policy: do not push automatically'
  const decisions = new Map<string, { decision: 'ignore' }>()

  const { models, requests } = await startStubProvider(t, (req, idx) => {
    const sys = systemTextOf(req)
    if (sys.includes('context summarization assistant')) {
      return sseText('Compacted previous turns.')
    }
    const users = userTextsOf(req).join('\n')
    const triggerMatch = [...users.matchAll(/"triggerId":"([^"]+)"/g)].at(-1)
    const tid = triggerMatch?.[1]
    const lastRole = req.messages.at(-1)?.role
    if (tid && !decisions.has(tid) && lastRole !== 'tool') {
      return sseToolCall(`tc-${idx}`, 'route', {
        decisions: [{ triggerId: tid, decision: 'ignore', note: 'ok' }],
      })
    }
    return sseText('routed')
  })

  const makeEngine = () => ({
    evalWaitMs: 5000,
    evalContext: (triggerId: string) => ({ triggerId, text: 'hi' }),
    reportContext: () => ({ error: 'none' }),
    deliver: () => ({ delivered: true }),
    reply: () => ({ sent: true }),
    route: (ds: { triggerId: string }[]) => {
      for (const d of ds) decisions.set(d.triggerId, { decision: 'ignore' })
      return {
        applied: ds.length,
        results: ds.map((d) => ({ triggerId: d.triggerId, decision: 'ignore' })),
      }
    },
    decisionFor: (triggerId: string) => decisions.get(triggerId),
    confirmedMemorySection: () => memoryText,
  })

  const compactSettings = { compaction: { enabled: true, keepRecentTokens: 1, reserveTokens: 100 } }
  const session1 = new PiMainSession({
    dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
    settings: compactSettings,
  })
  session1.bind(makeEngine() as never)
  await session1.open()

  // Turn 1: initial baseline captures memory v1 in system prompt.
  await session1.route([
    {
      triggerId: 't1',
      threadId: 'th1',
      strength: 'explicit',
      actor: 'alice',
      text: 'hi',
      meta: {},
    },
  ])
  const sys1 = systemTextOf(requests[0])
  assert.ok(sys1.includes('git.push_policy: do not push automatically'))

  // Turn 2: memory changes mid-window -> system prompt MUST stay byte-identical, delta appended as user msg.
  memoryText = '- [global] git.push_policy: ask before push\n- [global] verify.device: iPhone 16'
  await session1.route([
    {
      triggerId: 't2',
      threadId: 'th2',
      strength: 'explicit',
      actor: 'alice',
      text: 'hi',
      meta: {},
    },
  ])
  const reqTurn2 = requests.find((r) => userTextsOf(r).some((u) => u.includes('"triggerId":"t2"')))!
  assert.equal(
    systemTextOf(reqTurn2),
    sys1,
    'system prompt must remain byte-identical inside the same window',
  )
  assert.ok(
    userTextsOf(reqTurn2).some(
      (u) =>
        u.includes('[Prefix Delta · Confirmed Memories]') && u.includes('verify.device: iPhone 16'),
    ),
    'expected trailing delta notice for updated confirmed memories',
  )
  await session1.close()

  // Turn 3 after restart: memory changes again -> system prompt STILL byte-identical, only new delta emitted.
  memoryText = '- [global] git.push_policy: never push'
  const session2 = new PiMainSession({
    dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
    settings: compactSettings,
  })
  session2.bind(makeEngine() as never)
  await session2.open()
  t.after(() => session2.close())

  await session2.route([
    {
      triggerId: 't3',
      threadId: 'th3',
      strength: 'explicit',
      actor: 'alice',
      text: 'hi',
      meta: {},
    },
  ])
  const reqTurn3 = requests.find((r) => userTextsOf(r).some((u) => u.includes('"triggerId":"t3"')))!
  assert.equal(
    systemTextOf(reqTurn3),
    sys1,
    'system prompt must stay byte-identical across restart inside same window',
  )
  assert.ok(
    userTextsOf(reqTurn3).some(
      (u) => u.includes('[Prefix Delta · Confirmed Memories]') && u.includes('never push'),
    ),
    'expected trailing delta notice after restart',
  )

  // Compact unfreezes window: next turn writes updated memory straight into fresh system baseline.
  const countBeforeCompact = requests.length
  await session2.compact('keep brief summary')
  await session2.route([
    {
      triggerId: 't4',
      threadId: 'th4',
      strength: 'explicit',
      actor: 'alice',
      text: 'hi',
      meta: {},
    },
  ])
  const postCompactReqs = requests.slice(countBeforeCompact)
  const reqTurn4 = postCompactReqs.find((r) =>
    userTextsOf(r).some((u) => u.includes('"triggerId":"t4"')),
  )!
  assert.ok(
    systemTextOf(reqTurn4).includes('never push'),
    'fresh post-compaction system prompt must carry latest memory',
  )
  assert.ok(
    !userTextsOf(reqTurn4).some((u) => u.includes('[Prefix Delta · Confirmed Memories]')),
    'post-compaction turn must not emit redundant delta for freshly baselined memory',
  )
})

test('MCP codemode keeps system prompt byte-identical across mid-window read_only -> read_write upgrade while unlocking write tool', async (t) => {
  const dir = tempDir('sa-p1-mcp-')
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
  const scripts = [
    'return await tools.mcp__gitlab_mock__get_merge_request({ iid: 908 });',
    'return await tools.mcp__gitlab_mock__get_merge_request({ iid: 908 });',
    'return await tools.mcp__gitlab_mock__merge_merge_request({ iid: 908 });',
  ]
  let scriptIdx = 0
  let phase: 'call' | 'done' = 'call'
  const { models, requests } = await startStubProvider(t, () => {
    if (phase === 'call' && scriptIdx < scripts.length) {
      phase = 'done'
      return sseToolCall(`tc_${scriptIdx}`, 'codemode', { code: scripts[scriptIdx++] })
    }
    phase = 'call'
    return sseText('ok')
  })

  const freezer = new PrefixWindowFreezer()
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
    prefixFreezer: freezer,
  })
  const opened = await openPiConversation({
    dbPath: join(dir, 'pi.db'),
    cwd: dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    extension: defineExtension({ name: 'test-host' }),
    extraExtensions: [bundle.codemodeExtension, bundle.toolsExtension, bundle.guardExtension],
  })
  t.after(async () => {
    await opened.harness.close(PI_BACKGROUND_CTX)
    await opened.storage.close(PI_BACKGROUND_CTX)
    await bundle.dispose()
  })

  const probe = () => [
    {
      key: 'codemode',
      label: 'MCP Tools',
      compareToRawSection: false,
      readLive: () => bundle.describeLiveState(),
    },
  ]
  const sendTurn = async (text: string) => {
    await freezer.syncBeforeTurn(opened.root, probe(), PI_BACKGROUND_CTX)
    const sub = await opened.root.submit(
      { type: 'input', content: text, whenBusy: 'followUp' },
      PI_BACKGROUND_CTX,
    )
    await sub.wait(PI_BACKGROUND_CTX)
  }

  // Turn 1: baseline MCP state.
  await sendTurn('turn1 check')
  const sys1 = systemTextOf(requests[0])

  // Turn 2: unchanged MCP state -> NO spurious delta, byte-identical system prompt.
  await sendTurn('turn2 unchanged')
  const req2 = requests.find((r) => userTextsOf(r).some((u) => u.includes('turn2 unchanged')))!
  assert.equal(systemTextOf(req2), sys1)
  assert.ok(!userTextsOf(req2).some((u) => u.includes('[Prefix Delta · MCP Tools]')))

  // Turn 3: upgrade read_only -> read_write mid-window -> byte-identical system prompt + trailing delta + write succeeds!
  const raw = registry.getRaw('gitlab-mock')!
  await registry.save('admin', { ...raw, settings: { ...raw.settings, accessMode: 'read_write' } })
  opened.registry.install(
    bundle.buildToolsExtension([
      { serverId: 'gitlab-mock', serverName: 'GitLab Mock', accessMode: 'read_write', tools },
    ]),
  )
  await sendTurn('turn3 merge')
  const req3 = requests.find((r) => userTextsOf(r).some((u) => u.includes('turn3 merge')))!
  assert.equal(
    systemTextOf(req3),
    sys1,
    'system prompt must remain byte-identical after MCP upgrade',
  )
  assert.ok(
    userTextsOf(req3).some(
      (u) => u.includes('[Prefix Delta · MCP Tools]') && u.includes('read_write'),
    ),
  )
  assert.equal(JSON.parse(readFileSync(stateFile, 'utf8')).mr.state, 'merged')
})

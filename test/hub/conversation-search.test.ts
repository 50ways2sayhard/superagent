// Tests for P2: conversation_fts (CJK adjacent phrases, English/IDs, OR/relaxed, punctuation safety,
// time/speaker/scope filters, pagination, backfill), conversation_read (neighbors + UTF-16 chunking),
// strict actor RBAC & PlanSession scope lock, end-to-end post-compaction recall via PiMainSession,
// and catalog-driven low-watermark auto-compaction policy + hub.yaml validation.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { createModels, createProvider } from '@earendil-works/pi-ai/models'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import { openHub } from '../../src/hub/hub.ts'
import { guiSource } from '../../src/adapters/sources/gui.ts'
import { PiMainSession } from '../../src/adapters/sessions/main/pi.ts'
import {
  DEFAULT_COMPACTION_WATERMARK,
  buildLowWatermarkCompactionSettings,
  computeCompactionPolicyForContextWindow,
} from '../../src/adapters/sessions/shared/pi-host.ts'
import { loadHubConfig } from '../../src/config/hub.ts'
import { buildFtsMatchQuery, normalizeTextForFts, sliceSafeUtf16 } from '../../src/protocol/text.ts'
import {
  readMainConversation,
  readPlanConversation,
  searchMainConversation,
  searchPlanConversation,
} from '../../src/hub/inspect/conversation-search.ts'
import { appendConversation } from '../../src/hub/store/conversation.ts'
import { openStore, tx, type Db } from '../../src/hub/store/db.ts'
import { insertPlan } from '../../src/hub/repos/plans.ts'
import { insertUserQuestion } from '../../src/hub/repos/questions.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import { insertTriggerRow } from '../../src/hub/repos/triggers.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ScriptedAgent, readyWithPr, tempDbPath } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

interface StubRequest {
  messages: { role: string; content: unknown }[]
}

type StubAction =
  | { type: 'text'; text: string }
  | { type: 'tool'; name: string; args: Record<string, unknown> }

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

function lastRegex(text: string, re: RegExp): string | undefined {
  let out: string | undefined
  for (const m of text.matchAll(re)) out = m[1] ?? m[0]
  return out
}

async function startStubLlm(
  t: { after: (fn: () => Promise<void> | void) => void },
  handler: (req: StubRequest, callIndex: number) => StubAction,
) {
  let callIndex = 0
  const seenRequests: StubRequest[] = []
  const srv = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      try {
        const body = JSON.parse(Buffer.concat(chunks).toString('utf8')) as StubRequest
        seenRequests.push(body)
        const idx = ++callIndex
        const action = handler(body, idx)
        res.writeHead(200, { 'content-type': 'text/event-stream' })
        const sendDelta = (delta: Record<string, unknown>, finishReason: string | null = null) => {
          res.write(
            `data: ${JSON.stringify({
              id: `chatcmpl-${idx}`,
              object: 'chat.completion.chunk',
              created: 1,
              model: 'm1',
              choices: [{ index: 0, delta, finish_reason: finishReason }],
            })}\n\n`,
          )
        }
        if (action.type === 'tool') {
          sendDelta({
            role: 'assistant',
            tool_calls: [
              {
                index: 0,
                id: `tc-${idx}`,
                type: 'function',
                function: { name: action.name, arguments: JSON.stringify(action.args) },
              },
            ],
          })
          sendDelta({}, 'tool_calls')
        } else {
          sendDelta({ role: 'assistant', content: action.text })
          sendDelta({}, 'stop')
        }
        res.end('data: [DONE]\n\n')
      } catch (err) {
        res.writeHead(500, { 'content-type': 'application/json' })
        res.end(JSON.stringify({ error: String(err) }))
      }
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
  return { models, seenRequests }
}

function seedTrigger(db: ReturnType<typeof openStore>, id: string, login: string, to?: string) {
  insertTriggerRow(db, {
    id,
    threadId: `gui:${id}`,
    trigger: {
      id,
      source: 'gui',
      kind: 'message',
      threadId: `gui:${id}`,
      threadUrl: `superagent://gui/${id}`,
      guidance: 'reply',
      actor: { login, human: true },
      addressed: 'direct',
      text: 'search',
      channel: { source: 'gui', thread: 'gui:main' },
      meta: to ? { to } : {},
    },
    disposition: 'queued',
    reason: null,
    receivedAt: 1_700_000_000_000,
  })
}

test('P2: FTS text normalization, query escaping, and UTF-16 safe chunking', () => {
  assert.equal(normalizeTextForFts('修复认证auth_token'), '修 复 认 证 auth_token')
  assert.equal(buildFtsMatchQuery('认证 auth-token:v2'), '("认 证" AND "auth-token:v2")')
  // Validate exact safe wrapping without syntax errors on punctuation.
  const punct = buildFtsMatchQuery('foo:bar @proj #42 (test)*')
  assert.ok(
    punct && punct.includes('"foo:bar"') && punct.includes('"@proj"') && punct.includes('"#42"'),
  )
  assert.equal(buildFtsMatchQuery('A | B'), '"A" OR "B"')
  assert.equal(buildFtsMatchQuery('认证 未命中', { relaxed: true }), '("认 证" OR "未 命 中")')
  assert.equal(buildFtsMatchQuery('   |  '), null)

  // Surrogate-pair safety (😀 is 2 UTF-16 code units).
  const emoji = 'a😀b'
  const s1 = sliceSafeUtf16(emoji, 0, 2)
  assert.equal(s1.text, 'a')
  assert.equal(s1.end, 1)
  assert.equal(s1.hasMore, true)
  const s2 = sliceSafeUtf16(emoji, 2, 10)
  assert.equal(s2.text, 'b')
  assert.equal(s2.hasMore, false)
})

test('P2: conversation_fts supports CJK adjacent matching, OR/relaxed hints, filters, pagination, and startup backfill', () => {
  const dbPath = tempDbPath()
  let now = 1_700_000_000_000

  // Create DB and insert one row directly into `conversation` (bypassing FTS) to test startup backfill.
  const rawDb = new DatabaseSync(dbPath)
  rawDb.exec(
    'CREATE TABLE IF NOT EXISTS conversation (id INTEGER PRIMARY KEY AUTOINCREMENT, body TEXT NOT NULL, at INTEGER NOT NULL)',
  )
  rawDb
    .prepare('INSERT INTO conversation (body, at) VALUES (?, ?)')
    .run(
      JSON.stringify({ speaker: 'person', author: 'alice', text: '历史回填 认证令牌 LEGACY-99' }),
      now,
    )
  rawDb.close()

  const db = openStore(dbPath)
  try {
    seedTrigger(db, 'tr-alice', 'alice')
    now += 1000
    const id1 = appendConversation(db, () => now, {
      speaker: 'person',
      author: 'alice',
      text: '需要修复认证问题 auth_token 并检查 T-1001',
    })!
    now += 1000
    appendConversation(db, () => now, {
      speaker: 'router',
      author: 'router',
      triggerId: 'tr-alice',
      text: '确认这里承认的是证书不是认证书',
    })
    now += 1000
    const id3 = appendConversation(db, () => now, {
      speaker: 'role',
      author: 'coder',
      role: 'coder',
      ticketId: 'T-1001',
      text: '已完成修复认证 auth_token:v2 (MR!42) @core #verify',
    })!
    db.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES ('T-1001', 'auth', '{}', '{}', ?, ?)",
    ).run(JSON.stringify({ initiator: 'alice' }), now)

    // Backfilled row is immediately searchable.
    const bf = searchMainConversation({ db }, { triggerId: 'tr-alice', query: 'LEGACY-99' })
    assert.equal(bf.ok, true)
    assert.equal(bf.ok && bf.items.length, 1)

    // Exact 2-char CJK phrase "认证" matches id1, id3, and backfilled row, NOT non-adjacent "认…证".
    appendConversation(db, () => now + 500, {
      speaker: 'person',
      author: 'alice',
      text: '我承认这个证书有效',
    })
    const cjk = searchMainConversation({ db }, { triggerId: 'tr-alice', query: '认证' })
    assert.equal(cjk.ok, true)
    assert.equal(cjk.ok && cjk.items.some((i) => i.snippet.includes('我承认这个证书有效')), false)
    assert.ok(cjk.ok && cjk.items.some((i) => i.id === id1))
    assert.ok(cjk.ok && cjk.items.some((i) => i.id === id3))

    // Punctuation-heavy query succeeds without FTS5 syntax error.
    const punct = searchMainConversation(
      { db },
      { triggerId: 'tr-alice', query: 'auth_token:v2 (MR!42) @core #verify' },
    )
    assert.equal(punct.ok, true)
    assert.ok(punct.ok && punct.items.some((i) => i.id === id3))

    // OR query (`|` and `OR`).
    const orRes = searchMainConversation(
      { db },
      { triggerId: 'tr-alice', query: 'LEGACY-99 | MR!42' },
    )
    assert.equal(orRes.ok, true)
    assert.equal(orRes.ok && orRes.items.length, 2)

    // AND miss yields hint; relaxed: true recovers hits.
    const miss = searchMainConversation({ db }, { triggerId: 'tr-alice', query: 'LEGACY-99 MR!42' })
    assert.equal(miss.ok, true)
    assert.equal(miss.ok && miss.items.length, 0)
    assert.ok(miss.ok && miss.hint?.includes('relaxed: true'))
    const relaxed = searchMainConversation(
      { db },
      { triggerId: 'tr-alice', query: 'LEGACY-99 MR!42', relaxed: true },
    )
    assert.equal(relaxed.ok, true)
    assert.equal(relaxed.ok && relaxed.items.length, 2)

    // Speaker & time-window filters.
    const roleOnly = searchMainConversation(
      { db },
      { triggerId: 'tr-alice', query: '认证', speaker: 'role' },
    )
    assert.equal(roleOnly.ok, true)
    assert.ok(roleOnly.ok && roleOnly.items.length === 1 && roleOnly.items[0]!.id === id3)

    const sinceRes = searchMainConversation(
      { db },
      { triggerId: 'tr-alice', query: '认证', since: now },
    )
    assert.equal(sinceRes.ok, true)
    assert.ok(sinceRes.ok && sinceRes.items.every((i) => i.at >= now))

    // Pagination.
    const p1 = searchMainConversation(
      { db },
      { triggerId: 'tr-alice', query: '认证', limit: 2, offset: 0 },
    )
    assert.equal(p1.ok, true)
    assert.ok(p1.ok && p1.items.length === 2 && p1.hasMore === true)
    const p2 = searchMainConversation(
      { db },
      { triggerId: 'tr-alice', query: '认证', limit: 2, offset: 2 },
    )
    assert.equal(p2.ok, true)
    assert.ok(p2.ok && p2.items.length >= 1)
    if (p1.ok && p2.ok) {
      assert.equal(
        new Set([...p1.items, ...p2.items].map((i) => i.id)).size,
        p1.items.length + p2.items.length,
      )
    }
  } finally {
    db.close()
  }
})

test('P2: conversation_read supports around neighbors & chunking while enforcing strict actor RBAC and PlanSession scope lock', () => {
  const db = openStore(tempDbPath())
  try {
    let now = 1_700_000_000_000
    seedTrigger(db, 'tr-alice', 'alice')
    seedTrigger(db, 'tr-bob', 'bob')

    const a1 = appendConversation(db, () => (now += 10), {
      speaker: 'person',
      author: 'alice',
      text: 'Alice secret alpha',
    })!
    const b1 = appendConversation(db, () => (now += 10), {
      speaker: 'person',
      author: 'bob',
      text: 'Bob private beta',
    })!
    const a2 = appendConversation(db, () => (now += 10), {
      speaker: 'person',
      author: 'alice',
      text: `HEAD-${'X'.repeat(500)}-😀-TAIL`,
    })!
    const a3 = appendConversation(db, () => (now += 10), {
      speaker: 'person',
      author: 'alice',
      text: 'Alice follow-up gamma',
    })!

    // Bob cannot find Alice's secret or read it directly.
    const bobSearch = searchMainConversation({ db }, { triggerId: 'tr-bob', query: 'alpha' })
    assert.equal(bobSearch.ok, true)
    assert.equal(bobSearch.ok && bobSearch.items.length, 0)
    const bobRead = readMainConversation({ db }, { triggerId: 'tr-bob', id: a1, around: 2 })
    assert.equal(bobRead.ok, false)

    // Alice reads a2 with around: 2 -> sees a1 and a3, NEVER Bob's b1 neighbor!
    const aliceRead = readMainConversation(
      { db },
      { triggerId: 'tr-alice', id: a2, around: 2, offset: 0, maxChars: 250 },
    )
    assert.equal(aliceRead.ok, true)
    if (aliceRead.ok) {
      assert.equal(aliceRead.target.hasMore, true)
      assert.ok(aliceRead.target.text.startsWith('HEAD-'))
      assert.ok((aliceRead.before ?? []).some((n) => n.id === a1))
      assert.equal(
        (aliceRead.before ?? []).some((n) => n.id === b1),
        false,
        'must never leak Bob neighbor row',
      )
      assert.ok((aliceRead.after ?? []).some((n) => n.id === a3))
      const chunk2 = readMainConversation(
        { db },
        { triggerId: 'tr-alice', id: a2, offset: aliceRead.target.nextOffset, maxChars: 400 },
      )
      assert.equal(chunk2.ok, true)
      assert.ok(
        chunk2.ok && chunk2.target.text.endsWith('-TAIL') && chunk2.target.hasMore === false,
      )
    }

    // PlanSession scope lock: Plan 1 vs Plan 2 vs main.
    const plan1Id = insertPlan(db, {
      slug: 'plan-one',
      title: 'Plan One',
      summary: '',
      bodyMarkdown: '',
      status: 2,
      projectId: null,
      projectName: null,
      authorRole: null,
      orchestratorRoleId: null,
      orchestratorRole: null,
      planningTicketId: null,
      initiator: 'alice',
      syncToProjectFile: false,
      sessionId: 'ps-1',
      createdAt: now,
      updatedAt: now,
    })
    const plan2Id = insertPlan(db, {
      slug: 'plan-two',
      title: 'Plan Two',
      summary: '',
      bodyMarkdown: '',
      status: 2,
      projectId: null,
      projectName: null,
      authorRole: null,
      orchestratorRoleId: null,
      orchestratorRole: null,
      planningTicketId: null,
      initiator: 'bob',
      syncToProjectFile: false,
      sessionId: 'ps-2',
      createdAt: now,
      updatedAt: now,
    })
    const p1Msg = appendConversation(db, () => (now += 10), {
      speaker: 'person',
      author: 'alice',
      to: `plan:${plan1Id}`,
      planId: plan1Id,
      text: 'plan1 unique token TOK-P1',
    })!
    const p2Msg = appendConversation(db, () => (now += 10), {
      speaker: 'person',
      author: 'bob',
      to: `plan:${plan2Id}`,
      planId: plan2Id,
      text: 'plan2 unique token TOK-P2',
    })!

    // Alice cannot search or read Bob's plan:2 via main session either.
    assert.equal(
      searchMainConversation(
        { db },
        { triggerId: 'tr-alice', query: 'TOK-P2', scope: `plan:${plan2Id}` },
      ).ok,
      false,
    )
    assert.equal(readMainConversation({ db }, { triggerId: 'tr-alice', id: p2Msg }).ok, false)

    // PlanSession search/read locked strictly to its own planId.
    const ps1Hit = searchPlanConversation({ db }, plan1Id, { query: 'TOK-P1' })
    assert.equal(ps1Hit.ok, true)
    assert.ok(ps1Hit.ok && ps1Hit.items.length === 1 && ps1Hit.items[0]!.id === p1Msg)
    const ps1Cross = searchPlanConversation({ db }, plan1Id, { query: 'TOK-P2' })
    assert.equal(ps1Cross.ok, true)
    assert.equal(ps1Cross.ok && ps1Cross.items.length, 0)
    assert.equal(readPlanConversation({ db }, plan1Id, { id: p2Msg }).ok, false)
    assert.equal(readPlanConversation({ db }, plan1Id, { id: a1 }).ok, false)
    const ps1Read = readPlanConversation({ db }, plan1Id, { id: p1Msg })
    assert.equal(ps1Read.ok, true)
  } finally {
    db.close()
  }
})

test('P2: PiMainSession recovers compacted early conversation via conversation_search and conversation_read', async (t) => {
  const secretFact = '密钥轮换窗口为每周三凌晨两点 ROTATION-WIN-0200'
  const stepByReq = new Map<string, number>()
  let recoveredId: number | undefined
  let recoveredText = ''

  const { models } = await startStubLlm(t, (req) => {
    const sysText = req.messages
      .filter((m) => m.role === 'system')
      .map((m) => msgText(m.content))
      .join('\n')
    if (sysText.includes('context summarization assistant')) {
      return { type: 'text', text: 'Earlier discussion was compacted (details omitted).' }
    }
    const lastMsg = req.messages.at(-1)
    const userText = req.messages
      .filter((m) => m.role === 'user')
      .map((m) => msgText(m.content))
      .join('\n')
    const tid = lastRegex(userText, /"triggerId":"([^"]+)"/g) ?? ''
    const step = (stepByReq.get(tid) ?? 0) + 1
    stepByReq.set(tid, step)

    if (tid === 'gui:instruct:p2-1') {
      if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: tid } }
      if (step === 2)
        return { type: 'tool', name: 'reply', args: { threadId: 'gui:main', text: '记下了。' } }
      if (step === 3)
        return {
          type: 'tool',
          name: 'route',
          args: { decisions: [{ triggerId: tid, decision: 'direct', note: 'noted' }] },
        }
      return { type: 'text', text: 'done' }
    }
    if (tid === 'gui:instruct:p2-2') {
      if (lastMsg?.role === 'tool') {
        const toolText = msgText(lastMsg.content)
        if (toolText.includes('ROTATION-WIN-0200') && toolText.includes('"items"')) {
          const parsed = JSON.parse(toolText) as { items: { id: number }[] }
          recoveredId = parsed.items[0]?.id
        } else if (toolText.includes('"target"')) {
          const parsed = JSON.parse(toolText) as { target: { text: string } }
          recoveredText = parsed.target.text
        }
      }
      if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: tid } }
      if (step === 2)
        return {
          type: 'tool',
          name: 'conversation_search',
          args: { triggerId: tid, query: 'ROTATION-WIN-0200' },
        }
      if (step === 3 && recoveredId !== undefined) {
        return {
          type: 'tool',
          name: 'conversation_read',
          args: { triggerId: tid, id: recoveredId },
        }
      }
      if (step === 4)
        return {
          type: 'tool',
          name: 'reply',
          args: { threadId: 'gui:main', text: '已找回轮换窗口。' },
        }
      if (step === 5)
        return {
          type: 'tool',
          name: 'route',
          args: { decisions: [{ triggerId: tid, decision: 'direct', note: 'recalled' }] },
        }
      return { type: 'text', text: 'done' }
    }
    return { type: 'text', text: 'ok' }
  })

  const dir = mkdtempSync(join(tmpdir(), 'sa-p2-recall-'))
  const session = new PiMainSession({
    dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
    settings: { compaction: { enabled: true, keepRecentTokens: 1, reserveTokens: 100 } },
  })
  await session.open()
  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [guiSource({ deliver: () => {} })],
    mainSession: session,
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(() => hub.close())

  // Turn 1 stores the early secret fact in conversation + conversation_fts.
  hub.receive({
    source: 'gui',
    kind: 'instruct',
    requestId: 'p2-1',
    login: 'alice',
    text: secretFact,
  } as GuiEvent)
  await hub.drain()

  // Compact old context away so Turn 2 cannot read it from prompt history.
  await session.compact('drop old facts')

  // Turn 2 searches & reads back the exact early text from FTS5.
  hub.receive({
    source: 'gui',
    kind: 'instruct',
    requestId: 'p2-2',
    login: 'alice',
    text: '之前说的轮换窗口是什么？',
  } as GuiEvent)
  await hub.drain()

  assert.ok(
    recoveredId !== undefined,
    'expected conversation_search to find early message id after compaction',
  )
  assert.equal(recoveredText, secretFact)
})

test('P2: low-watermark compaction policy computes from catalog contextWindow and hub.yaml validates watermark', () => {
  assert.equal(computeCompactionPolicyForContextWindow(0), undefined)
  assert.equal(computeCompactionPolicyForContextWindow(Number.NaN), undefined)

  for (const ctxWin of [32_000, 128_000, 200_000, 1_000_000]) {
    const p = computeCompactionPolicyForContextWindow(ctxWin, DEFAULT_COMPACTION_WATERMARK)!
    const blocking = ctxWin - p.reserveTokens
    const bgTrigger = blocking - p.backgroundTokens
    assert.ok(
      bgTrigger >= Math.floor(ctxWin * 0.6) && bgTrigger <= Math.floor(ctxWin * 0.7),
      `ctxWin=${ctxWin}, bgTrigger=${bgTrigger}`,
    )
    assert.ok(p.keepRecentTokens >= 2_048 && p.keepRecentTokens <= 20_000)
    assert.ok(p.reserveTokens >= 2_048 && p.reserveTokens <= 16_384)
  }

  const models = createModels()
  models.setProvider(
    createProvider({
      id: 'stub',
      name: 'stub',
      baseUrl: 'http://127.0.0.1:0/v1',
      auth: { apiKey: { name: 'k', resolve: async () => ({ auth: { apiKey: 'k' } }) } },
      models: [
        {
          id: 'small',
          name: 'small',
          api: 'openai-completions',
          provider: 'stub',
          baseUrl: 'http://127.0.0.1:0/v1',
          input: ['text'],
          reasoning: false,
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          contextWindow: 128_000,
          maxTokens: 4096,
        } as never,
      ],
      api: { 'openai-completions': openaiCompletions } as never,
    }),
  )
  const settings = buildLowWatermarkCompactionSettings(models, 0.65)
  assert.equal(settings.enabled, true)
  assert.ok(settings.modelOverrides?.['stub/small'])
  assert.equal(settings.modelOverrides?.['stub/small']?.reserveTokens, 16_384)

  const dir = tempDir('sa-p2-cfg-')
  const writeCfg = (yaml: string) => {
    const p = join(dir, `hub-${Math.random().toString(36).slice(2)}.yaml`)
    writeFileSync(p, `admin:\n  login: alice\nmain_session:\n  model: stub/small\n${yaml}`)
    return p
  }
  assert.equal(
    loadHubConfig(writeCfg('  compaction_watermark: 0.62\n'), {}).mainSession?.compactionWatermark,
    0.62,
  )
  assert.throws(
    () => loadHubConfig(writeCfg('  compaction_watermark: 0.3\n'), {}),
    /compaction_watermark/,
  )
  assert.throws(
    () => loadHubConfig(writeCfg('  compaction_watermark: 0.99\n'), {}),
    /compaction_watermark/,
  )
})

test('searchMainConversation and readMainConversation batch owner lookups and check sqlite_master at most once', (t) => {
  const instrumentDb = (db: Db) => {
    const queries: string[] = []
    const origPrepare = db.prepare.bind(db)
    db.prepare = ((sql: string) => {
      queries.push(sql)
      return origPrepare(sql)
    }) as typeof db.prepare
    return {
      queries,
      reset() {
        queries.length = 0
      },
    }
  }

  const runMultiCardSearch = (hitCount: number) => {
    const db = openStore(tempDbPath())
    t.after(() => db.close())
    const now = 1_700_000_000_000
    seedTrigger(db, 'tr-search-alice', 'alice')
    seedTrigger(db, 'tr-search-charlie', 'charlie')

    const msgIds: number[] = []
    tx(db, () => {
      for (let i = 0; i < hitCount; i++) {
        // Every 5th item is owned by alice via a different visibility branch:
        // 0: ticketId, 1: taskCards, 2: router triggerId, 3: planNotice, 4: questionCard; others: bob-only
        const branch = i % 10
        const ticketId = `T-mc-${i}`
        const cardTicketId = `T-card-${i}`
        db.prepare(
          'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
        ).run(
          ticketId,
          `mc-${i}`,
          '{}',
          '{}',
          JSON.stringify({ initiator: branch === 0 ? 'alice' : 'bob' }),
          now + i,
        )
        db.prepare(
          'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
        ).run(
          cardTicketId,
          `card-${i}`,
          '{}',
          '{}',
          JSON.stringify({ initiator: branch === 1 ? 'alice' : 'bob' }),
          now + i,
        )
        const trigId = `tr-mc-${i}`
        seedTrigger(db, trigId, branch === 2 ? 'alice' : 'bob')
        const planId = insertPlan(db, {
          sessionId: `sess-mc-${i}`,
          slug: `mc-plan-${i}`,
          title: `Plan ${i}`,
          summary: 'sum',
          bodyMarkdown: 'body',
          status: 1,
          projectId: null,
          projectName: null,
          authorRole: null,
          orchestratorRoleId: null,
          orchestratorRole: null,
          planningTicketId: null,
          initiator: branch === 3 ? 'alice' : 'bob',
          syncToProjectFile: false,
          createdAt: now + i,
          updatedAt: now + i,
        })
        const questionId = `q-mc-${i}`
        insertUserQuestion(db, {
          id: questionId,
          callerKind: 'router',
          targetKind: 'human',
          channelTo: 'main',
          initiator: branch === 4 ? 'alice' : 'bob',
          title: `Q ${i}`,
          questions: [{ id: 'q1', prompt: `batchtoken question ${i}` }],
          createdAt: now + i,
        })
        const id = appendConversation(db, () => now + i, {
          speaker: 'router',
          author: 'router',
          triggerId: trigId,
          ticketId,
          taskCards: [
            {
              ticketId: cardTicketId,
              title: cardTicketId,
              phase: 'working',
              event: 'dispatched',
              summary: 'sum',
            },
          ],
          planNotice: {
            planId,
            slug: `mc-plan-${i}`,
            title: `Plan ${i}`,
            status: 'active',
            noticeKind: 'info',
            summary: `batchtoken plan ${i}`,
            completedTaskCount: 0,
            totalTaskCount: 1,
          },
          questionCard: {
            questionId,
            callerKind: 'router',
            targetKind: 'human',
            status: 'pending',
            title: `Q ${i}`,
            questions: [{ id: 'q1', prompt: `batchtoken question ${i}` }],
            createdAt: now + i,
          },
          text: `batchtoken multi-card hit ${i}`,
        })!
        msgIds.push(id)
      }
    })

    const spy = instrumentDb(db)
    spy.reset()
    const aliceRes = searchMainConversation(
      { db },
      { triggerId: 'tr-search-alice', query: 'batchtoken', limit: 30, offset: 30 },
    )
    const aliceQueries = [...spy.queries]

    // Denied actor sees 0 hits
    const charlieRes = searchMainConversation(
      { db },
      { triggerId: 'tr-search-charlie', query: 'batchtoken', limit: 30 },
    )
    assert.equal(charlieRes.ok, true)
    assert.equal(charlieRes.ok && charlieRes.items.length, 0)

    // Verify readMainConversation with around=5 batches neighbor visibility checks
    spy.reset()
    const readRes = readMainConversation(
      { db },
      { triggerId: 'tr-search-alice', id: msgIds[10]!, around: 5 },
    )
    const readQueries = [...spy.queries]

    return { aliceRes, aliceQueries, readRes, readQueries }
  }

  const h50 = runMultiCardSearch(50)
  const h200 = runMultiCardSearch(200)

  assert.equal(h50.aliceRes.ok, true)
  assert.equal(h200.aliceRes.ok, true)
  // At H=200, 100 hits are visible to alice (5 per 10), offset=30 limit=30 -> 30 returned, hasMore=true
  assert.equal(h200.aliceRes.ok && h200.aliceRes.items.length, 30)
  assert.equal(h200.aliceRes.ok && h200.aliceRes.hasMore, true)

  // Query count stays constant between H=50 and H=200 (200 * 2 = 400 ticket IDs fits in 1 chunk of 400)
  assert.equal(
    h200.aliceQueries.length,
    h50.aliceQueries.length,
    `expected constant query count from H=50 (${h50.aliceQueries.length}) to H=200 (${h200.aliceQueries.length})`,
  )

  const countMatching = (queries: string[], re: RegExp) => queries.filter((q) => re.test(q)).length
  assert.ok(
    countMatching(h200.aliceQueries, /sqlite_master/i) <= 1,
    `expected <= 1 sqlite_master query at H=200, got ${countMatching(h200.aliceQueries, /sqlite_master/i)}`,
  )
  assert.equal(
    countMatching(h200.aliceQueries, /FROM ticket WHERE id IN/i),
    1,
    'expected 1 batch ticket query at H=200 (400 distinct ticket IDs)',
  )
  assert.equal(
    countMatching(h200.aliceQueries, /FROM trigger WHERE id IN/i),
    1,
    'expected 1 batch trigger query at H=200',
  )
  assert.equal(
    countMatching(h200.aliceQueries, /FROM plan WHERE id IN/i),
    1,
    'expected 1 batch plan query at H=200',
  )
  assert.equal(
    countMatching(h200.aliceQueries, /FROM user_question WHERE id IN/i),
    1,
    'expected 1 batch user_question query at H=200',
  )

  // readMainConversation around=5 returns only alice-visible neighbors with batched queries
  assert.equal(h200.readRes.ok, true)
  assert.ok(h200.readRes.ok && (h200.readRes.before?.length ?? 0) === 0)
  assert.ok(h200.readRes.ok && (h200.readRes.after?.length ?? 0) === 4)
  assert.ok(
    countMatching(h200.readQueries, /sqlite_master/i) <= 1,
    'expected <= 1 sqlite_master query for readMainConversation with around=5',
  )
  assert.ok(
    countMatching(h200.readQueries, /FROM ticket WHERE id IN/i) <= 1,
    'expected <= 1 batch ticket query for readMainConversation neighbors',
  )
})

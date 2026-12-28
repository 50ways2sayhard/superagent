// Tests for Phase 3: L0 3KB deterministic warm-start brief (`buildL0Brief`),
// incremental ticket delta reader (`readTicketDelta`), `sa_brief` / `sa_delta`
// control tools, warm-start & post-compaction brief auto-reinjection, and
// admin-gated `POST /api/v1/main-session/compact`.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { mkdtempSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { createModels, createProvider } from '@earendil-works/pi-ai/models'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import { BACKGROUND_CONTEXT } from '@earendil-works/chord/context'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import { guiSource } from '../../src/adapters/sources/gui.ts'
import { BRIEF_MAX_BYTES, buildL0Brief, readTicketDelta } from '../../src/hub/inspect/brief.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { journal } from '../../src/hub/store/journal.ts'
import { PiMainSession } from '../../src/adapters/sessions/main/pi.ts'
import { orchestratorPromptSections } from '../../src/adapters/sessions/main/tools.ts'
import type { RoleConfig } from '../../src/config/defaults.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ScriptedAgent, readyWithPr, tempDbPath } from '../support/fakes.ts'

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

function guiInstruct(requestId: string, text: string, login = 'alice') {
  return { source: 'gui', kind: 'instruct', requestId, login, text }
}

test('buildL0Brief stays deterministically under 3072 UTF-8 bytes under heavy CJK load and leaks zero untrusted text', async (t) => {
  const now = 1_700_000_000_000
  const roles: RoleConfig[] = Array.from({ length: 15 }, (_, i) => ({
    name: `角色工程师_${i}_超长名字`,
    collaboration: 'solo' as const,
    prompt: 'You are a role.',
    model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
    workers: [],
  }))
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    now: () => now,
    allowlist: ['alice'],
    sources: [guiSource({ deliver: () => {} })],
    mainSession: {
      route: async (cands) => cands.map((c) => ({ triggerId: c.triggerId, decision: 'ignore' })),
    },
    roles,
    projects: Array.from({ length: 15 }, (_, i) => ({
      name: `项目仓库_${i}_名称很长`,
      kind: 'local' as const,
      path: tmpdir(),
    })),
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(() => hub.close())

  const db = new DatabaseSync(dbPath)
  const secretTriggerText = 'UNTRUSTED_BODY_SECRET_IGNORE_INSTRUCTIONS'
  const secretReportBody = 'RAW_REPORT_BODY_SECRET_DO_NOT_LEAK'

  // Seed 50 tickets (person/answer, working, ended) + untrusted text traps
  for (let i = 1; i <= 50; i++) {
    const tid = `T-20261216-${String(i).padStart(3, '0')}`
    const modePhase = i % 3
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, phase, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?, ?)',
    ).run(
      tid,
      `工单短名_${i}_处理超长标题`,
      JSON.stringify({ triggerId: `tr-${i}` }),
      JSON.stringify({ source: 'gui', thread: `gui:${i}` }),
      '[]',
      modePhase === 2 ? JSON.stringify({ reason: 'ready', at: now }) : null,
      null,
      JSON.stringify({
        initiator: 'alice',
        role: roles[i % roles.length]!.name,
        project: `项目仓库_${i % 15}_名称很长`,
      }),
      now + i,
    )
    db.prepare('INSERT INTO hub_state (key, value) VALUES (?, ?)').run(
      `ticket_title:${tid}`,
      secretTriggerText,
    )
    db.prepare(
      'INSERT INTO trigger (id, thread_id, data, disposition, received_at) VALUES (?, ?, ?, ?, ?)',
    ).run(`tr-${i}`, `gui:${i}`, JSON.stringify({ text: secretTriggerText }), 'accepted', now + i)
    db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
      tid,
      `tr-${i}`,
      JSON.stringify({ text: secretTriggerText }),
    )
    if (modePhase === 0) {
      db.prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES (?, ?, 'ended', 'work', '', '[]', ?)",
      ).run(`A-w-${i}`, tid, now + i)
      db.prepare(
        "INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, 'waiting', ?, ?)",
      ).run(
        tid,
        `A-w-${i}`,
        JSON.stringify({ status: 'waiting', summary: secretReportBody }),
        now + i,
      )
    } else if (modePhase === 1) {
      db.prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES (?, ?, 'running', 'work', '', '[]', ?)",
      ).run(`A-run-${i}`, tid, now + i)
    }
  }

  // Seed 20 plans (pending_review + executing) with secret body_markdown & title
  for (let i = 1; i <= 20; i++) {
    db.prepare(
      'INSERT INTO plan (slug, title, summary, body_markdown, status, project_name, initiator, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
    ).run(
      `plan-slug-${i}`,
      `Plan Title ${secretTriggerText}`,
      secretReportBody,
      secretReportBody,
      i % 2 === 0 ? 1 : 2,
      `项目仓库_${i % 15}_名称很长`,
      'alice',
      now + i,
      now + i,
    )
  }

  // Seed 20 pending human questions with secret question prompt text
  for (let i = 1; i <= 20; i++) {
    db.prepare(
      "INSERT INTO user_question (id, caller_kind, ticket_id, channel_to, initiator, title, questions_json, status, created_at, target_kind) VALUES (?, 'role', ?, 'main', 'alice', ?, ?, 'pending', ?, 'human')",
    ).run(
      `Q-${i}`,
      `T-20261216-${String(i).padStart(3, '0')}`,
      secretTriggerText,
      JSON.stringify([{ id: 'q1', prompt: secretTriggerText }]),
      now + i,
    )
  }

  const c = {
    db,
    now: () => now,
    roles,
    projects: Array.from({ length: 15 }, (_, i) => ({
      name: `项目仓库_${i}_名称很长`,
      kind: 'local' as const,
      path: tmpdir(),
    })),
  }
  const b1 = buildL0Brief(c)
  const b2 = buildL0Brief(c)
  assert.equal(b1, b2, 'buildL0Brief must be deterministic for same state and clock')
  assert.ok(
    Buffer.byteLength(b1, 'utf8') <= BRIEF_MAX_BYTES,
    `expected <= ${BRIEF_MAX_BYTES} bytes, got ${Buffer.byteLength(b1, 'utf8')}`,
  )
  assert.equal(
    b1.includes(secretTriggerText),
    false,
    'must never leak untrusted trigger/title text',
  )
  assert.equal(b1.includes(secretReportBody), false, 'must never leak raw report/plan body')
  assert.match(b1, /^SYS paused=no/)
  assert.match(b1, /PERSON \(/)
  db.close()
})

test('readTicketDelta paginates journal events by cursor and caps report summaries at 160 chars', async (t) => {
  let now = 1_700_000_000_000
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    now: () => now,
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

  const db = new DatabaseSync(dbPath)
  const c = { db, now: () => now }

  assert.deepEqual(readTicketDelta(c, { ticketId: 'T-MISSING' }), {
    ok: false,
    error: 'ticket_not_found: T-MISSING',
  })

  db.prepare(
    "INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES ('T-DELTA-1', 'delta-1', '{}', '{}', ?, ?)",
  ).run(JSON.stringify({ initiator: 'alice' }), now)

  const longReport1 = 'R1: ' + 'A'.repeat(240)
  const shortReport2 = 'R2: short ok'
  db.prepare(
    "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-d1', 'T-DELTA-1', 'ended', 'work', '', '[]', ?)",
  ).run(now)
  const r1Id = Number(
    db
      .prepare(
        "INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES ('T-DELTA-1', 'A-d1', 'ready', ?, ?)",
      )
      .run(JSON.stringify({ status: 'ready', summary: longReport1 }), now + 10).lastInsertRowid,
  )
  const r2Id = Number(
    db
      .prepare(
        "INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES ('T-DELTA-1', 'A-d1', 'ready', ?, ?)",
      )
      .run(JSON.stringify({ status: 'ready', summary: shortReport2 }), now + 20).lastInsertRowid,
  )

  journal(c, 'ticket.created', { ticketId: 'T-DELTA-1' }, { step: 1 })
  now += 5
  journal(c, 'assignment.started', { ticketId: 'T-DELTA-1', assignmentId: 'A-d1' }, { step: 2 })
  now += 5
  journal(c, 'report.received', { ticketId: 'T-DELTA-1', assignmentId: 'A-d1' }, { reportId: r1Id })
  now += 10
  journal(c, 'report.received', { ticketId: 'T-DELTA-1', assignmentId: 'A-d1' }, { reportId: r2Id })

  const page1 = readTicketDelta(c, { ticketId: 'T-DELTA-1', sinceSeq: 0, limit: 3 })
  assert.equal(page1.ok, true)
  if (!page1.ok) return
  assert.equal(page1.events.length, 3)
  assert.equal(page1.hasMore, true)
  assert.equal(page1.reports.length, 1)
  assert.equal(page1.reports[0]!.reportId, r1Id)
  assert.equal(page1.reports[0]!.summary.length, 160)
  assert.equal(page1.reports[0]!.chars, longReport1.length)
  assert.equal(page1.reports[0]!.truncated, true)

  const page2 = readTicketDelta(c, { ticketId: 'T-DELTA-1', sinceSeq: page1.nextCursor, limit: 3 })
  assert.equal(page2.ok, true)
  if (!page2.ok) return
  assert.equal(page2.events.length, 1)
  assert.equal(page2.hasMore, false)
  assert.equal(page2.reports.length, 1)
  assert.equal(page2.reports[0]!.reportId, r2Id)
  assert.equal(page2.reports[0]!.summary, shortReport2)
  assert.equal(page2.reports[0]!.truncated, false)

  // Empty delta when caught up
  const page3 = readTicketDelta(c, { ticketId: 'T-DELTA-1', sinceSeq: page2.nextCursor, limit: 3 })
  assert.equal(page3.ok, true)
  if (!page3.ok) return
  assert.equal(page3.events.length, 0)
  assert.equal(page3.reports.length, 0)
  assert.equal(page3.hasMore, false)
  db.close()
})

test('PiMainSession warm-start injects sa.brief once, preserves stable sections, and compact() advances head & reinjects brief', async (t) => {
  const stepByReq = new Map<string, number>()
  const { models, seenRequests } = await startStubLlm(t, (req) => {
    const sysText = req.messages
      .filter((m) => m.role === 'system')
      .map((m) => msgText(m.content))
      .join('\n')
    if (sysText.includes('context summarization assistant')) {
      return { type: 'text', text: 'Compacted previous router turns.' }
    }
    const userText = req.messages
      .filter((m) => m.role === 'user')
      .map((m) => msgText(m.content))
      .join('\n')
    const tid = lastRegex(userText, /"triggerId":"([^"]+)"/g) ?? ''
    const step = (stepByReq.get(tid) ?? 0) + 1
    stepByReq.set(tid, step)
    if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: tid } }
    if (step === 2)
      return {
        type: 'tool',
        name: 'reply',
        args: { threadId: tid.replace('gui:instruct:', 'gui:'), text: 'ok' },
      }
    if (step === 3)
      return {
        type: 'tool',
        name: 'route',
        args: { decisions: [{ triggerId: tid, decision: 'direct', note: 'ok' }] },
      }
    return { type: 'text', text: 'done' }
  })

  const dir = mkdtempSync(join(tmpdir(), 'sa-brief-compact-'))
  const session = new PiMainSession({
    dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
    settings: { compaction: { enabled: true, keepRecentTokens: 1, reserveTokens: 100 } },
  })
  await session.open()
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice', 'bob'],
    sources: [guiSource({ deliver: () => {} })],
    mainSession: session,
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  const aliceToken = hub.users.add('alice', { admin: true })
  const bobToken = hub.users.add('bob', { admin: false })
  t.after(() => hub.close())

  // Start HTTP API to test admin auth on POST /api/v1/main-session/compact
  const api = createClientApi(hub.apiDeps)
  const apiSrv = createServer((req, res) => api.clientApi(req, res))
  await new Promise<void>((r) => apiSrv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => apiSrv.close(() => r())))
  const apiUrl = `http://127.0.0.1:${(apiSrv.address() as AddressInfo).port}/api/v1`

  const expectedStableText = orchestratorPromptSections().stable.map((s) => s.text)

  // Turn 1: triggers warm-start sa.brief injection
  hub.receive(guiInstruct('r1', 'hello'))
  await hub.drain()

  const turn1Req = seenRequests[0]!
  const turn1Sys = turn1Req.messages
    .filter((m) => m.role === 'system')
    .map((m) => msgText(m.content))
    .join('\n')
  for (const s of expectedStableText)
    assert.ok(turn1Sys.includes(s), 'stable section must stay intact')
  const turn1BriefCount = turn1Req.messages.filter(
    (m) => m.role === 'user' && msgText(m.content).includes('[Hub L0 State Brief]'),
  ).length
  assert.equal(turn1BriefCount, 1, 'warm-start injects sa.brief once before first turn')

  // Turn 2: does NOT duplicate warm-start sa.brief
  hub.receive(guiInstruct('r2', 'turn 2'))
  await hub.drain()
  const root = (
    session as unknown as {
      root: {
        context: (
          c: typeof BACKGROUND_CONTEXT,
        ) => Promise<{ head?: { id: number }; entries: { kind: string }[] }>
      }
    }
  ).root
  const viewBeforeCompact = await root.context(BACKGROUND_CONTEXT)
  assert.equal(viewBeforeCompact.entries.filter((e) => e.kind === 'sa.brief').length, 1)

  // Non-admin HTTP POST /api/v1/main-session/compact -> 403
  const forbiddenRes = await fetch(`${apiUrl}/main-session/compact`, {
    method: 'POST',
    headers: { authorization: `Bearer ${bobToken}`, 'content-type': 'application/json' },
    body: '{}',
  })
  assert.equal(forbiddenRes.status, 403)

  // Admin HTTP POST /api/v1/main-session/compact -> 200 & reinjects sa.brief after head advance
  const compactRes = await fetch(`${apiUrl}/main-session/compact`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({ instructions: 'keep decisions' }),
  })
  assert.equal(compactRes.status, 200)
  const compactBody = (await compactRes.json()) as { ok: boolean; context?: { target: string } }
  assert.equal(compactBody.ok, true)
  assert.equal(compactBody.context?.target, 'main')

  const viewAfterCompact = await root.context(BACKGROUND_CONTEXT)
  assert.ok(viewAfterCompact.head, 'compaction must create a head marker')
  assert.notEqual(viewAfterCompact.head?.id, viewBeforeCompact.head?.id)
  assert.equal(
    viewAfterCompact.entries.some((e) => e.kind === 'sa.brief'),
    true,
    'post-compaction context must include a newly reinjected sa.brief',
  )

  const db = new DatabaseSync(dbPath)
  const compactedJournal = db
    .prepare(
      "SELECT data FROM journal WHERE kind = 'main_session.compacted' ORDER BY seq DESC LIMIT 1",
    )
    .get() as { data: string } | undefined
  assert.ok(compactedJournal)
  assert.deepEqual(JSON.parse(compactedJournal.data), { by: 'alice', hasInstructions: true })
  db.close()

  // Turn 3 after compaction sees the fresh L0 brief without duplicating stable sections
  const reqCountBeforeTurn3 = seenRequests.length
  hub.receive(guiInstruct('r3', 'after compact'))
  await hub.drain()
  const turn3Req = seenRequests[reqCountBeforeTurn3]!
  assert.ok(
    turn3Req.messages.some(
      (m) => m.role === 'user' && msgText(m.content).includes('[Hub L0 State Brief]'),
    ),
    'next turn after compaction sees reinjected L0 brief',
  )
})

test('buildL0Brief preserves exact RECENT count and applies initiator filter before ended-ticket LIMIT', () => {
  const now = 1_700_000_000_000
  const db = openStore(':memory:')
  try {
    const insTicket = db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, ended, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
    )
    const endedJson = JSON.stringify({ reason: 'ready' })
    // Seed 12 older ended tickets for alice.
    for (let i = 1; i <= 12; i++) {
      insTicket.run(
        `T-ALICE-${String(i).padStart(2, '0')}`,
        `alice-${i}`,
        '{}',
        '{}',
        endedJson,
        JSON.stringify({ initiator: 'alice' }),
        now + i,
      )
    }
    // Seed 20 newer ended tickets for bob (would crowd out alice if LIMIT ran before initiator filter).
    for (let i = 1; i <= 20; i++) {
      insTicket.run(
        `T-BOB-${String(i).padStart(2, '0')}`,
        `bob-${i}`,
        '{}',
        '{}',
        endedJson,
        JSON.stringify({ initiator: 'bob' }),
        now + 100 + i,
      )
    }

    const c = { db, now: () => now + 500, roles: [], projects: [] }

    const allBrief = buildL0Brief(c)
    assert.match(allBrief, /RECENT \(32\):/)
    assert.match(allBrief, /\(\+24 more\)/)
    assert.match(allBrief, /T-BOB-20/)

    const aliceBrief = buildL0Brief(c, { initiator: 'alice' })
    assert.match(aliceBrief, /RECENT \(12\):/)
    assert.match(aliceBrief, /\(\+4 more\)/)
    assert.match(aliceBrief, /T-ALICE-12/)
    assert.match(aliceBrief, /T-ALICE-05/)
    assert.equal(aliceBrief.includes('T-ALICE-04'), false)
    assert.equal(aliceBrief.includes('T-BOB-'), false)
  } finally {
    db.close()
  }
})

test('buildL0Brief stays bounded and fast under 2,000 ended tickets with journal and assignment history', () => {
  const now = 1_700_000_000_000
  const db = openStore(':memory:')
  try {
    db.exec('BEGIN')
    const insTicket = db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, ended, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
    )
    const insAssign = db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES (?, ?, 'ended', 'work', '', '[]', ?)",
    )
    const insJournal = db.prepare(
      "INSERT INTO journal (at, kind, ticket_id, data) VALUES (?, 'ticket.ended', ?, '{}')",
    )
    const endedJson = JSON.stringify({ reason: 'ready' })
    const placementJson = JSON.stringify({ initiator: 'alice', project: 'alpha' })
    for (let i = 1; i <= 2000; i++) {
      const tid = `T-END-${String(i).padStart(4, '0')}`
      insTicket.run(tid, `ended-${i}`, '{}', '{}', endedJson, placementJson, now + i)
      insAssign.run(`A-END-${i}`, tid, now + i)
      insJournal.run(now + i, tid)
      insJournal.run(now + i + 1, tid)
    }
    for (let i = 1; i <= 3; i++) {
      const tid = `T-LIVE-${i}`
      db.prepare(
        'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
      ).run(tid, `live-${i}`, '{}', '{}', placementJson, now + 3000 + i)
      db.prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES (?, ?, 'running', 'work', '', '[]', ?)",
      ).run(`A-LIVE-${i}`, tid, now + 3000 + i)
    }
    db.exec('COMMIT')

    const c = { db, now: () => now + 4000, roles: [], projects: [] }
    const start = performance.now()
    const brief = buildL0Brief(c)
    const elapsedMs = performance.now() - start

    assert.ok(Buffer.byteLength(brief, 'utf8') <= BRIEF_MAX_BYTES)
    assert.match(brief, /ACTIVE \(3\):/)
    assert.match(brief, /RECENT \(2000\):/)
    assert.match(brief, /\(\+1992 more\)/)
    assert.match(brief, /T-END-2000/)
    assert.ok(
      elapsedMs < 150,
      `expected buildL0Brief < 150ms with 2000 ended tickets, got ${elapsedMs.toFixed(2)}ms`,
    )
  } finally {
    db.close()
  }
})

// Tests for P3: persistent `session_delivery_baseline` state-delta sync,
// priority-ordered overflow cap with `PENDING` footer, submit-failure safety,
// `updated_at <= preparedAt` stale-overwrite guard, Router self-write `absorb`
// anti-echo, restart persistence, and post-compaction reset & full re-sync.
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
import { guiSource } from '../../src/adapters/sources/gui.ts'
import { PiMainSession } from '../../src/adapters/sessions/main/pi.ts'
import {
  MAIN_SESSION_BASELINE_KEY,
  absorbDeliveryBaseline,
  advanceDeliveryBaseline,
  commitBriefBaseline,
  prepareBriefSnapshot,
  prepareStateDelta,
} from '../../src/hub/inspect/brief.ts'
import { listDeliveryBaseline } from '../../src/hub/repos/delivery-baseline.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'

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

test('P3: baseline tracks add/change/remove across reopen without untrusted leaks or spurious age deltas', () => {
  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  const db1 = openStore(dbPath)
  const makeCtx = (db: typeof db1) => ({ db, now: () => now, roles: [], projects: [] })
  const secretText = 'UNTRUSTED_BODY_MUST_NOT_APPEAR_IN_DELTA'

  // Seed baseline with empty world -> sys entry exists.
  const snap = prepareBriefSnapshot(makeCtx(db1), MAIN_SESSION_BASELINE_KEY)
  commitBriefBaseline(makeCtx(db1), MAIN_SESSION_BASELINE_KEY, snap)

  // Advancing wall-clock time without state changes produces no delta.
  now += 3_600_000
  assert.equal(prepareStateDelta(makeCtx(db1), MAIN_SESSION_BASELINE_KEY), null)

  // Add a working ticket with untrusted trigger text.
  db1
    .prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    )
    .run(
      'T-P3-1',
      'sync-task',
      JSON.stringify({ triggerId: 'tr-1' }),
      '{}',
      JSON.stringify({ initiator: 'alice' }),
      now,
    )
  db1
    .prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-1', 'T-P3-1', 'running', 'work', '', '[]', ?)",
    )
    .run(now)
  db1
    .prepare('INSERT INTO hub_state (key, value) VALUES (?, ?)')
    .run('ticket_title:T-P3-1', secretText)
  db1.close()

  // Reopen DB: baseline persists and detects added working ticket.
  const db2 = openStore(dbPath)
  try {
    const dAdd = prepareStateDelta(makeCtx(db2), MAIN_SESSION_BASELINE_KEY)
    assert.ok(dAdd && !dAdd.needsFullBrief)
    assert.match(dAdd.text, /^\[Hub State Delta\]/)
    assert.match(dAdd.text, /\+ T-P3-1 \[working\] \(sync-task\)/)
    assert.equal(dAdd.text.includes(secretText), false)
    advanceDeliveryBaseline(makeCtx(db2), dAdd)
    assert.equal(prepareStateDelta(makeCtx(db2), MAIN_SESSION_BASELINE_KEY), null)

    // Phase change: running assignment ends with waiting report -> person/answer.
    db2.prepare("UPDATE assignment SET status = 'ended' WHERE id = 'A-1'").run()
    db2
      .prepare(
        "INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES ('T-P3-1', 'A-1', 'waiting', ?, ?)",
      )
      .run(JSON.stringify({ status: 'waiting', summary: secretText }), now + 10)
    const dChange = prepareStateDelta(makeCtx(db2), MAIN_SESSION_BASELINE_KEY)
    assert.ok(dChange && !dChange.needsFullBrief)
    assert.match(dChange.text, /~ T-P3-1 \[person\/answer\] \(sync-task\)/)
    assert.equal(dChange.text.includes(secretText), false)
    advanceDeliveryBaseline(makeCtx(db2), dChange)

    // Archive ticket -> removed from brief -> '-' delta.
    db2
      .prepare('UPDATE ticket SET ended = ?, archived = ? WHERE id = ?')
      .run(
        JSON.stringify({ reason: 'closed', at: now + 20 }),
        JSON.stringify({ by: 'alice', at: now + 20 }),
        'T-P3-1',
      )
    const dRemove = prepareStateDelta(makeCtx(db2), MAIN_SESSION_BASELINE_KEY)
    assert.ok(dRemove && !dRemove.needsFullBrief)
    assert.match(dRemove.text, /- ticket:T-P3-1 \(resolved\/removed\)/)
    advanceDeliveryBaseline(makeCtx(db2), dRemove)
    assert.equal(prepareStateDelta(makeCtx(db2), MAIN_SESSION_BASELINE_KEY), null)
  } finally {
    db2.close()
  }
})

test('P3: overflow cap prioritizes person/question > working > ended > removals and leaves omitted entries pending', () => {
  const db = openStore(tempDbPath())
  const now = 1_700_000_000_000
  const c = { db, now: () => now, roles: [], projects: [] }
  try {
    // Seed a ticket that will be removed (priority 3).
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run('T-REM', 'old-removed', '{}', '{}', JSON.stringify({ initiator: 'alice' }), now)
    commitBriefBaseline(
      c,
      MAIN_SESSION_BASELINE_KEY,
      prepareBriefSnapshot(c, MAIN_SESSION_BASELINE_KEY),
    )

    // Archive T-REM so it becomes a removal (priority 3).
    db.prepare('UPDATE ticket SET ended = ?, archived = ? WHERE id = ?').run(
      JSON.stringify({ reason: 'closed', at: now }),
      JSON.stringify({ by: 'alice', at: now }),
      'T-REM',
    )
    // Ended ticket (priority 2).
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, ended, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
    ).run(
      'T-END',
      'ended-task',
      '{}',
      '{}',
      JSON.stringify({ reason: 'ready', at: now }),
      JSON.stringify({ initiator: 'alice' }),
      now + 1,
    )
    // Working ticket (priority 1).
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run('T-WRK', 'work-task', '{}', '{}', JSON.stringify({ initiator: 'alice' }), now + 2)
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-w', 'T-WRK', 'running', 'work', '', '[]', ?)",
    ).run(now + 2)
    // Pending human question (priority 0).
    db.prepare(
      "INSERT INTO user_question (id, caller_kind, ticket_id, channel_to, initiator, title, questions_json, status, created_at, target_kind) VALUES ('Q-HI', 'router', NULL, 'main', 'alice', 'q', '[]', 'pending', ?, 'human')",
    ).run(now + 3)

    // Pass 1: cap at 2 -> only Q-HI (p0) and T-WRK (p1); 2 remain pending.
    const d1 = prepareStateDelta(c, MAIN_SESSION_BASELINE_KEY, { maxItems: 2 })
    assert.ok(d1 && !d1.needsFullBrief)
    assert.equal(d1.pendingCount, 2)
    assert.match(d1.text, /\+ Q#Q-HI/)
    assert.match(d1.text, /\+ T-WRK \[working\]/)
    assert.match(
      d1.text,
      /PENDING \(\+2 more changes not yet synced; call sa_brief for full snapshot\)/,
    )
    assert.equal(d1.text.includes('T-END'), false)
    assert.equal(d1.text.includes('T-REM'), false)
    advanceDeliveryBaseline(c, d1)

    // Pass 2: cap at 1 -> T-END (p2) precedes removal T-REM (p3).
    const d2 = prepareStateDelta(c, MAIN_SESSION_BASELINE_KEY, { maxItems: 1 })
    assert.ok(d2 && !d2.needsFullBrief)
    assert.equal(d2.pendingCount, 1)
    assert.match(d2.text, /\+ T-END \[ended\]/)
    assert.match(
      d2.text,
      /PENDING \(\+1 more changes not yet synced; call sa_brief for full snapshot\)/,
    )
    advanceDeliveryBaseline(c, d2)

    // Pass 3: remaining removal T-REM (p3) clears out the delta queue.
    const d3 = prepareStateDelta(c, MAIN_SESSION_BASELINE_KEY, { maxItems: 2 })
    assert.ok(d3 && !d3.needsFullBrief)
    assert.equal(d3.pendingCount, 0)
    assert.match(d3.text, /- ticket:T-REM \(resolved\/removed\)/)
    advanceDeliveryBaseline(c, d3)

    assert.equal(prepareStateDelta(c, MAIN_SESSION_BASELINE_KEY), null)
  } finally {
    db.close()
  }
})

test('P3: skipping advance preserves delta on submit failure and updated_at <= preparedAt guards against stale overwrite', () => {
  const db = openStore(tempDbPath())
  const frozenNow = 1_700_000_000_000
  const c = { db, now: () => frozenNow, roles: [], projects: [] }
  try {
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run('T-GUARD', 'guard-task', '{}', '{}', JSON.stringify({ initiator: 'alice' }), frozenNow)
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-g', 'T-GUARD', 'running', 'work', '', '[]', ?)",
    ).run(frozenNow)
    commitBriefBaseline(
      c,
      MAIN_SESSION_BASELINE_KEY,
      prepareBriefSnapshot(c, MAIN_SESSION_BASELINE_KEY),
    )

    // Ticket becomes person/answer; prepare delta without advancing (simulates failed root.submit).
    db.prepare("UPDATE assignment SET status = 'ended' WHERE id = 'A-g'").run()
    db.prepare(
      "INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES ('T-GUARD', 'A-g', 'waiting', '{}', ?)",
    ).run(frozenNow)
    const staleDelta = prepareStateDelta(c, MAIN_SESSION_BASELINE_KEY)
    assert.ok(staleDelta && !staleDelta.needsFullBrief)
    assert.match(staleDelta.text, /~ T-GUARD \[person\/answer\]/)

    // Retry before advancing sees the exact same delta.
    const retryDelta = prepareStateDelta(c, MAIN_SESSION_BASELINE_KEY)
    assert.equal(retryDelta?.hash, staleDelta.hash)

    // Meanwhile, under the exact same frozen clock, ticket ends and self-write absorb records fresher state.
    db.prepare('UPDATE ticket SET ended = ? WHERE id = ?').run(
      JSON.stringify({ reason: 'ready', at: frozenNow }),
      'T-GUARD',
    )
    absorbDeliveryBaseline(c, MAIN_SESSION_BASELINE_KEY, ['ticket:T-GUARD'])
    const afterAbsorb = listDeliveryBaseline(db, MAIN_SESSION_BASELINE_KEY).get('ticket:T-GUARD')!
    assert.match(afterAbsorb.fingerprint, /^phase=ended\|/)
    assert.ok(afterAbsorb.updatedAt > staleDelta.preparedAt)

    // Now the stale earlier advance completes; updated_at <= preparedAt MUST protect the fresher absorbed row.
    advanceDeliveryBaseline(c, staleDelta)
    const afterStaleAdvance = listDeliveryBaseline(db, MAIN_SESSION_BASELINE_KEY).get(
      'ticket:T-GUARD',
    )!
    assert.equal(afterStaleAdvance.fingerprint, afterAbsorb.fingerprint)
    assert.equal(afterStaleAdvance.updatedAt, afterAbsorb.updatedAt)
  } finally {
    db.close()
  }
})

test('P3: PiMainSession anti-echo absorb, background delta injection, and compact() reset & re-sync', async (t) => {
  const stepByReq = new Map<string, number>()
  const { models, seenRequests } = await startStubLlm(t, (req) => {
    const sysText = req.messages
      .filter((m) => m.role === 'system')
      .map((m) => msgText(m.content))
      .join('\n')
    if (sysText.includes('context summarization assistant')) {
      return { type: 'text', text: 'Compacted turns.' }
    }
    const userText = req.messages
      .filter((m) => m.role === 'user')
      .map((m) => msgText(m.content))
      .join('\n')
    const tid = lastRegex(userText, /"triggerId":"([^"]+)"/g) ?? ''
    const step = (stepByReq.get(tid) ?? 0) + 1
    stepByReq.set(tid, step)
    if (tid === 'gui:instruct:p3-1') {
      if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: tid } }
      if (step === 2)
        return {
          type: 'tool',
          name: 'reply',
          args: { threadId: 'gui:main', text: 'Opening a ticket now.' },
        }
      if (step === 3) {
        return {
          type: 'tool',
          name: 'route',
          args: {
            decisions: [
              { triggerId: tid, decision: 'accept', shortName: 'p3-work', note: 'handle p3' },
            ],
          },
        }
      }
      return { type: 'text', text: 'accepted' }
    }
    if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: tid } }
    if (step === 2)
      return { type: 'tool', name: 'reply', args: { threadId: 'gui:main', text: 'ok' } }
    if (step === 3)
      return {
        type: 'tool',
        name: 'route',
        args: { decisions: [{ triggerId: tid, decision: 'direct', note: 'ok' }] },
      }
    return { type: 'text', text: 'done' }
  })

  let releaseWorker!: () => void
  const workerGate = new Promise<void>((r) => {
    releaseWorker = r
  })
  const gatedAgent = new ScriptedAgent(() => [])
  gatedAgent.events = async function* () {
    yield { type: 'text', text: 'working...' }
    await workerGate
    yield { type: 'report', status: 'waiting', summary: 'Need human answer' }
  }

  const dir = mkdtempSync(join(tmpdir(), 'sa-p3-e2e-'))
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
    allowlist: ['alice'],
    sources: [guiSource({ deliver: () => {} })],
    mainSession: session,
    executor: new Runner({
      agent: gatedAgent,
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(async () => {
    releaseWorker()
    await hub.close()
  })

  const root = (
    session as unknown as {
      root: {
        context: (
          c: typeof BACKGROUND_CONTEXT,
        ) => Promise<{ head?: { id: number }; entries: { kind: string; data?: unknown }[] }>
      }
    }
  ).root

  // Turn 1: warm-start seeds baseline, Router accepts p3-1 (creates ticket & absorbs it).
  // Use drain({ untilRunning: true })? No, wait for ticket creation while keeping worker from transitioning before Turn 2.
  hub.receive(guiInstruct('p3-1', 'create ticket please'))
  await hub.drain({ untilRunning: true })
  const createdTicket = hub.tickets()[0]
  assert.ok(createdTicket, 'expected Turn 1 route(accept) to create a ticket')

  // Immediately run Turn 2 before background ticket finishes -> MUST NOT echo the self-created ticket.
  hub.receive(guiInstruct('p3-2', 'quick question'))
  await hub.drain({ untilRunning: true })
  const viewTurn2 = await root.context(BACKGROUND_CONTEXT)
  const deltasAfterTurn2 = viewTurn2.entries.filter((e) => e.kind === 'sa.state_delta')
  assert.equal(
    deltasAfterTurn2.length,
    0,
    'self-accepted ticket must be absorbed and not echoed on Turn 2',
  )

  // Now let the background worker finish and move the ticket to person/answer.
  releaseWorker()
  await hub.drain()
  const dbCheck = new DatabaseSync(dbPath, { readOnly: true })
  try {
    const tRow = dbCheck.prepare('SELECT phase FROM ticket WHERE id = ?').get(createdTicket.id) as {
      phase: string
    }
    assert.equal(tRow.phase, 'person/answer')
  } finally {
    dbCheck.close()
  }

  // Turn 3: background transition MUST be delivered as [Hub State Delta].
  const reqCountBeforeTurn3 = seenRequests.length
  hub.receive(guiInstruct('p3-3', 'status?'))
  await hub.drain()
  const turn3Reqs = seenRequests.slice(reqCountBeforeTurn3)
  assert.ok(
    turn3Reqs.some((r) =>
      r.messages.some(
        (m) =>
          m.role === 'user' &&
          msgText(m.content).includes('[Hub State Delta]') &&
          msgText(m.content).includes(createdTicket.id),
      ),
    ),
    'Turn 3 must receive [Hub State Delta] for background ticket transition',
  )

  // Compact advances head -> resets & re-seeds baseline alongside fresh sa.brief.
  await session.compact('preserve summary')
  const viewAfterCompact = await root.context(BACKGROUND_CONTEXT)
  assert.ok(viewAfterCompact.entries.some((e) => e.kind === 'sa.brief'))
  assert.equal(viewAfterCompact.entries.filter((e) => e.kind === 'sa.state_delta').length, 0)

  // Turn 4 immediately after compact emits ZERO redundant sa.state_delta.
  const reqCountBeforeTurn4 = seenRequests.length
  hub.receive(guiInstruct('p3-4', 'after compact'))
  await hub.drain()
  const turn4Reqs = seenRequests.slice(reqCountBeforeTurn4)
  assert.equal(
    turn4Reqs.some((r) =>
      r.messages.some((m) => m.role === 'user' && msgText(m.content).includes('[Hub State Delta]')),
    ),
    false,
    'turn immediately after compact must not emit redundant state delta',
  )
})

test('P3: targeted absorbDeliveryBaseline matches prepareBriefSnapshot fingerprints across tickets, plans, questions, and sys', () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const c = {
    db,
    now: () => now,
    roles: [{ name: 'engineer' }, { name: 'reviewer' }] as never[],
    projects: [{ name: 'alpha' }, { name: 'beta' }] as never[],
  }
  try {
    // Seed empty baseline first so hasDeliveryBaseline is true.
    commitBriefBaseline(
      c,
      MAIN_SESSION_BASELINE_KEY,
      prepareBriefSnapshot(c, MAIN_SESSION_BASELINE_KEY),
    )

    // 1. person/answer ticket with stalled reason
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run(
      'T-PERSON',
      'person-task',
      '{}',
      '{}',
      JSON.stringify({ initiator: 'alice', project: 'alpha', role: 'engineer' }),
      now + 1,
    )
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-p', 'T-PERSON', 'ended', 'work', '', '[]', ?)",
    ).run(now + 1)
    db.prepare(
      "INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES ('T-PERSON', 'A-p', 'waiting', '{}', ?)",
    ).run(now + 1)
    db.prepare('INSERT INTO hub_state (key, value) VALUES (?, ?)').run(
      'ticket_stalled:T-PERSON',
      JSON.stringify({ reason: 'worker_timeout' }),
    )

    // 2. working ticket
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run(
      'T-WORK',
      'work-task',
      '{}',
      '{}',
      JSON.stringify({ initiator: 'alice', project: 'alpha', role: 'engineer' }),
      now + 2,
    )
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-w', 'T-WORK', 'running', 'work', '', '[]', ?)",
    ).run(now + 2)

    // 3. working/queued ticket (collapses to phase=working in fingerprint)
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run(
      'T-QUEUED',
      'queued-task',
      '{}',
      '{}',
      JSON.stringify({ initiator: 'alice', project: 'beta' }),
      now + 3,
    )
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-q', 'T-QUEUED', 'pending', 'work', '', '[]', ?)",
    ).run(now + 3)

    // 4. idle + stalled ticket
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run(
      'T-IDLE-STALL',
      'stalled-idle',
      '{}',
      '{}',
      JSON.stringify({ initiator: 'alice' }),
      now + 4,
    )
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-is', 'T-IDLE-STALL', 'ended', 'work', '', '[]', ?)",
    ).run(now + 4)
    db.prepare('INSERT INTO hub_state (key, value) VALUES (?, ?)').run(
      'ticket_stalled:T-IDLE-STALL',
      JSON.stringify({ reason: 'no_progress' }),
    )

    // 5. ended ticket (ignores ticket_stalled)
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, ended, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
    ).run(
      'T-ENDED',
      'ended-task',
      '{}',
      '{}',
      JSON.stringify({ reason: 'ready' }),
      JSON.stringify({ initiator: 'alice', project: 'alpha' }),
      now + 5,
    )
    db.prepare('INSERT INTO hub_state (key, value) VALUES (?, ?)').run(
      'ticket_stalled:T-ENDED',
      JSON.stringify({ reason: 'stale_flag' }),
    )

    // 6. Plans: pending_review (1), executing (2) with 1/2 progress + 1 archived ticket, drafting (0)
    const p1 = Number(
      db
        .prepare(
          "INSERT INTO plan (slug, title, summary, body_markdown, status, project_name, initiator, created_at, updated_at) VALUES ('plan-review', 'Review', '', '', 1, 'alpha', 'alice', ?, ?)",
        )
        .run(now + 10, now + 10).lastInsertRowid,
    )
    const p2 = Number(
      db
        .prepare(
          "INSERT INTO plan (slug, title, summary, body_markdown, status, project_name, initiator, created_at, updated_at) VALUES ('plan-exec', 'Exec', '', '', 2, 'beta', 'alice', ?, ?)",
        )
        .run(now + 11, now + 11).lastInsertRowid,
    )
    const p3 = Number(
      db
        .prepare(
          "INSERT INTO plan (slug, title, summary, body_markdown, status, project_name, initiator, created_at, updated_at) VALUES ('plan-draft', 'Draft', '', '', 0, NULL, 'alice', ?, ?)",
        )
        .run(now + 12, now + 12).lastInsertRowid,
    )
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, ended, plan_id, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    ).run(
      'T-P2-DONE',
      'p2-done',
      '{}',
      '{}',
      JSON.stringify({ reason: 'ready' }),
      p2,
      JSON.stringify({ initiator: 'alice' }),
      now + 13,
    )
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, plan_id, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
    ).run('T-P2-OPEN', 'p2-open', '{}', '{}', p2, JSON.stringify({ initiator: 'alice' }), now + 14)
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, ended, archived, plan_id, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
    ).run(
      'T-P2-ARCH',
      'p2-arch',
      '{}',
      '{}',
      JSON.stringify({ reason: 'ready' }),
      JSON.stringify({ by: 'alice', at: now }),
      p2,
      JSON.stringify({ initiator: 'alice' }),
      now + 15,
    )

    // 7. Pending human questions: ticket scope, plan scope, main scope
    db.prepare(
      "INSERT INTO user_question (id, caller_kind, ticket_id, plan_id, channel_to, initiator, title, questions_json, status, created_at, target_kind) VALUES ('Q-T', 'role', 'T-WORK', NULL, 'main', 'alice', 'q', '[]', 'pending', ?, 'human')",
    ).run(now + 20)
    db.prepare(
      "INSERT INTO user_question (id, caller_kind, ticket_id, plan_id, channel_to, initiator, title, questions_json, status, created_at, target_kind) VALUES ('Q-P', 'plan', NULL, ?, 'main', 'alice', 'q', '[]', 'pending', ?, 'human')",
    ).run(p1, now + 21)
    db.prepare(
      "INSERT INTO user_question (id, caller_kind, ticket_id, plan_id, channel_to, initiator, title, questions_json, status, created_at, target_kind) VALUES ('Q-M', 'router', NULL, NULL, 'main', 'alice', 'q', '[]', 'pending', ?, 'human')",
    ).run(now + 22)

    // 8. Pause hub so sys fingerprint changes too.
    db.prepare('INSERT INTO hub_state (key, value) VALUES (?, ?)').run(
      'paused',
      JSON.stringify({ by: 'alice', at: now }),
    )

    const allKeys = [
      'ticket:T-PERSON',
      'ticket:T-WORK',
      'ticket:T-QUEUED',
      'ticket:T-IDLE-STALL',
      'ticket:T-ENDED',
      'ticket:T-P2-DONE',
      'ticket:T-P2-OPEN',
      `plan:${p1}`,
      `plan:${p2}`,
      `plan:${p3}`,
      'question:Q-T',
      'question:Q-P',
      'question:Q-M',
      'sys',
    ]
    absorbDeliveryBaseline(c, MAIN_SESSION_BASELINE_KEY, allKeys)

    const fullSnapshot = prepareBriefSnapshot(c, MAIN_SESSION_BASELINE_KEY)
    const absorbed = listDeliveryBaseline(db, MAIN_SESSION_BASELINE_KEY)
    const expectedMap = new Map(fullSnapshot.entries.map((e) => [e.entryKey, e.fingerprint]))

    assert.equal(absorbed.size, expectedMap.size)
    for (const [k, fp] of expectedMap) {
      assert.equal(absorbed.get(k)?.fingerprint, fp, `fingerprint mismatch for ${k}`)
    }
    assert.equal(prepareStateDelta(c, MAIN_SESSION_BASELINE_KEY), null)
  } finally {
    db.close()
  }
})

test('P3: targeted absorbDeliveryBaseline deletes missing, archived, non-tracked, snoozed, initiator-filtered, and unknown keys', () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const c = { db, now: () => now, roles: [], projects: [] }
  try {
    // Seed entities that will later be deleted from baseline.
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run('T-KEEP', 'keep-alice', '{}', '{}', JSON.stringify({ initiator: 'alice' }), now)
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-keep', 'T-KEEP', 'running', 'work', '', '[]', ?)",
    ).run(now)

    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, ended, archived, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    ).run(
      'T-ARCH',
      'archived',
      '{}',
      '{}',
      JSON.stringify({ reason: 'closed' }),
      JSON.stringify({ by: 'alice', at: now }),
      JSON.stringify({ initiator: 'alice' }),
      now,
    )

    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run('T-IDLE', 'idle-plain', '{}', '{}', JSON.stringify({ initiator: 'alice' }), now)
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-idle', 'T-IDLE', 'ended', 'work', '', '[]', ?)",
    ).run(now)

    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run('T-SNOOZE', 'snoozed-person', '{}', '{}', JSON.stringify({ initiator: 'alice' }), now)
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-sn', 'T-SNOOZE', 'ended', 'work', '', '[]', ?)",
    ).run(now)
    db.prepare(
      "INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES ('T-SNOOZE', 'A-sn', 'waiting', '{}', ?)",
    ).run(now)

    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run('T-BOB', 'bob-work', '{}', '{}', JSON.stringify({ initiator: 'bob' }), now)
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-bob', 'T-BOB', 'running', 'work', '', '[]', ?)",
    ).run(now)

    const pCompleted = Number(
      db
        .prepare(
          "INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, created_at, updated_at) VALUES ('p-done', 'Done', '', '', 4, 'alice', ?, ?)",
        )
        .run(now, now).lastInsertRowid,
    )
    const pArchived = Number(
      db
        .prepare(
          "INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, created_at, updated_at) VALUES ('p-arch', 'Arch', '', '', 6, 'alice', ?, ?)",
        )
        .run(now, now).lastInsertRowid,
    )
    const pSnoozed = Number(
      db
        .prepare(
          "INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, created_at, updated_at) VALUES ('p-snooze', 'Snooze', '', '', 1, 'alice', ?, ?)",
        )
        .run(now, now).lastInsertRowid,
    )
    const pBob = Number(
      db
        .prepare(
          "INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, created_at, updated_at) VALUES ('p-bob', 'Bob', '', '', 2, 'bob', ?, ?)",
        )
        .run(now, now).lastInsertRowid,
    )

    db.prepare(
      "INSERT INTO user_question (id, caller_kind, channel_to, initiator, title, questions_json, status, created_at, target_kind) VALUES ('Q-ANS', 'router', 'main', 'alice', 'q', '[]', 'answered', ?, 'human')",
    ).run(now)
    db.prepare(
      "INSERT INTO user_question (id, caller_kind, channel_to, initiator, title, questions_json, status, created_at, target_kind) VALUES ('Q-ROUTER', 'plan', 'main', 'alice', 'q', '[]', 'pending', ?, 'router')",
    ).run(now)
    db.prepare(
      "INSERT INTO user_question (id, caller_kind, channel_to, initiator, title, questions_json, status, created_at, target_kind) VALUES ('Q-SNOOZE', 'router', 'main', 'alice', 'q', '[]', 'pending', ?, 'human')",
    ).run(now)
    db.prepare(
      "INSERT INTO user_question (id, caller_kind, channel_to, initiator, title, questions_json, status, created_at, target_kind) VALUES ('Q-BOB', 'router', 'main', 'bob', 'q', '[]', 'pending', ?, 'human')",
    ).run(now)

    const keysToDelete = [
      'ticket:T-ARCH',
      'ticket:T-IDLE',
      'ticket:T-SNOOZE',
      'ticket:T-BOB',
      'ticket:T-MISSING',
      `plan:${pCompleted}`,
      `plan:${pArchived}`,
      `plan:${pSnoozed}`,
      `plan:${pBob}`,
      'plan:not-a-number',
      'plan:01',
      'question:Q-ANS',
      'question:Q-ROUTER',
      'question:Q-SNOOZE',
      'question:Q-BOB',
      'unknown:foo',
    ]

    // Seed baseline with T-KEEP plus stale rows for every key that should be deleted.
    const snap = prepareBriefSnapshot(c, MAIN_SESSION_BASELINE_KEY, { initiator: 'alice' })
    commitBriefBaseline(c, MAIN_SESSION_BASELINE_KEY, {
      ...snap,
      entries: [
        ...snap.entries,
        ...keysToDelete.map((entryKey) => ({ entryKey, fingerprint: 'stale-fp' })),
      ],
    })

    const activeSnoozes = new Map<string, number>([
      ['ticket:T-SNOOZE', now + 60_000],
      [`plan:${pSnoozed}`, now + 60_000],
      ['question:Q-SNOOZE', now + 60_000],
    ])
    absorbDeliveryBaseline(c, MAIN_SESSION_BASELINE_KEY, keysToDelete, {
      initiator: 'alice',
      activeSnoozes,
    })

    const after = listDeliveryBaseline(db, MAIN_SESSION_BASELINE_KEY)
    assert.ok(after.has('ticket:T-KEEP'), 'unrequested live ticket must remain in baseline')
    for (const k of keysToDelete) {
      assert.equal(after.has(k), false, `expected ${k} to be deleted from baseline`)
    }

    // Also verify tableExists guards when plan and user_question tables are absent.
    db.exec('DROP TABLE plan; DROP TABLE user_question;')
    assert.doesNotThrow(() => {
      absorbDeliveryBaseline(c, MAIN_SESSION_BASELINE_KEY, [
        `plan:${pSnoozed}`,
        'question:Q-SNOOZE',
      ])
    })
  } finally {
    db.close()
  }
})

test('P3: targeted absorbDeliveryBaseline stays fast with 2,000 ended tickets and history', () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const c = { db, now: () => now, roles: [], projects: [] }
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
      const tid = `T-HIST-${String(i).padStart(4, '0')}`
      insTicket.run(tid, `hist-${i}`, '{}', '{}', endedJson, placementJson, now + i)
      insAssign.run(`A-HIST-${i}`, tid, now + i)
      insJournal.run(now + i, tid)
      insJournal.run(now + i + 1, tid)
    }
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run('T-HOT-1', 'hot-1', '{}', '{}', placementJson, now + 5000)
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-HOT-1', 'T-HOT-1', 'running', 'work', '', '[]', ?)",
    ).run(now + 5000)
    db.exec('COMMIT')

    commitBriefBaseline(
      c,
      MAIN_SESSION_BASELINE_KEY,
      prepareBriefSnapshot(c, MAIN_SESSION_BASELINE_KEY),
    )

    // Mutate T-HOT-1 and absorb only its key repeatedly.
    db.prepare("UPDATE assignment SET status = 'ended' WHERE id = 'A-HOT-1'").run()
    db.prepare(
      "INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES ('T-HOT-1', 'A-HOT-1', 'waiting', '{}', ?)",
    ).run(now + 5010)

    const iterations = 20
    const start = performance.now()
    for (let i = 0; i < iterations; i++) {
      absorbDeliveryBaseline(c, MAIN_SESSION_BASELINE_KEY, ['ticket:T-HOT-1'])
    }
    const elapsedMs = performance.now() - start
    const avgMs = elapsedMs / iterations

    const row = listDeliveryBaseline(db, MAIN_SESSION_BASELINE_KEY).get('ticket:T-HOT-1')
    assert.ok(row)
    assert.match(row.fingerprint, /^phase=person\/answer\|/)
    assert.equal(prepareStateDelta(c, MAIN_SESSION_BASELINE_KEY), null)
    assert.ok(
      avgMs < 25,
      `expected targeted absorbDeliveryBaseline avg < 25ms with 2000 tickets, got ${avgMs.toFixed(2)}ms`,
    )
  } finally {
    db.close()
  }
})

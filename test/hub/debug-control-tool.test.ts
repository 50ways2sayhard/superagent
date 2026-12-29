// Phase 4A tests: Main Session `sa_debug` control tool & `ControlEngine.debug`.
// Covers:
// - `sa_debug` registration in `CONTROL_TOOL_NAMES` / `createControlTools` & prompt guidance
// - All 9 read-only actions (`doctor`, `journal`, `triggers`, `queues`, `ticket`, `assignment`, `archive`, `state`, `bundle`)
// - RBAC: admin vs non-admin (global actions 403, other user's ticket 403, own ticket allowed)
// - Audit trail (`debug.queried` with `via: 'sa_debug'`)
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import test from 'node:test'
import {
  CONTROL_PROMPT_TEXT,
  CONTROL_TOOL_NAMES,
  createControlTools,
} from '../../src/adapters/sessions/main/control-tools.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import { openHub } from '../../src/hub/hub.ts'
import type { MainSession } from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import type { Executor, ProfileInfo } from '../../src/protocol/assignment.ts'
import { defaultClientSources } from '../support/fakes.ts'

function makeExecutor(profiles: ProfileInfo[]): Executor {
  return {
    get profiles() {
      return profiles
    },
    listSkills() {
      return []
    },
    async readSkillFile() {
      return null
    },
    attach() {},
    launch() {},
    cancel() {},
    busy() {
      return false
    },
    async idle() {},
    async close() {},
  }
}

function makeSession(): MainSession & { engine: SessionEngine } {
  let bound!: SessionEngine
  return {
    get engine() {
      return bound
    },
    bind(e) {
      bound = e
    },
    async route() {
      return []
    },
  }
}

function guiDirect(login: string, text: string, reqId: string): GuiEvent {
  return {
    source: 'gui',
    kind: 'instruct',
    requestId: reqId,
    login,
    text,
    clientSessionId: `win-${login}`,
  }
}

test('sa_debug tool is registered in CONTROL_TOOL_NAMES and prompt forbids hub.db access', () => {
  assert.ok(CONTROL_TOOL_NAMES.has('sa_debug'))
  assert.match(CONTROL_PROMPT_TEXT, /sa_debug/)
  assert.match(CONTROL_PROMPT_TEXT, /hub\.db/)
  const tools = createControlTools({} as SessionEngine)
  const debugTool = tools.find((t) => t.name === 'sa_debug')
  assert.ok(debugTool, 'createControlTools must include sa_debug')
})

test('ControlEngine.debug supports all 9 actions, enforces admin/ticket-owner RBAC, and audits via sa_debug', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-debug-ctrl-'))
  const dbPath = join(dir, 'hub.db')
  const archiveDir = join(dir, 'runs', 'A-alice-1')
  mkdirSync(archiveDir, { recursive: true })
  writeFileSync(join(archiveDir, 'stderr.log'), 'line 1\nerror: simulated failure\n', 'utf8')
  writeFileSync(
    join(archiveDir, 'summary.json'),
    JSON.stringify({ status: 'failed', reason: 'timeout' }),
    'utf8',
  )

  const session = makeSession()
  const exec = makeExecutor([
    {
      id: 'claude-default',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      capabilities: ['tools:write'],
      model: 'claude-sonnet-4-5',
      satisfies: ['coder.high'],
    },
  ])

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice', 'bob'],
    sources: [],
    mainSession: session,
    executor: exec,
    roles: [
      {
        name: 'coder',
        prompt: 'Write code.',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-sonnet-4-5',
        },
        workers: ['claude-default'],
        collaboration: 'solo',
      },
    ],
  })
  hub.users.add('alice', { admin: true })
  hub.users.add('bob', { admin: false })

  const db = new DatabaseSync(dbPath)
  try {
    // Seed two tickets (one owned by alice, one owned by bob) and two assignments.
    const now = Date.now()
    db.prepare(
      `INSERT INTO ticket (id, short_name, mandate, channel, phase, placement, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    ).run(
      'T-alice',
      't-alice',
      JSON.stringify({ title: 'Alice task' }),
      'gui:alice',
      'working',
      JSON.stringify({ initiator: 'alice', role: 'coder' }),
      now,
    )
    db.prepare(
      `INSERT INTO ticket (id, short_name, mandate, channel, phase, placement, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    ).run(
      'T-bob',
      't-bob',
      JSON.stringify({ title: 'Bob task' }),
      'gui:bob',
      'working',
      JSON.stringify({ initiator: 'bob', role: 'coder' }),
      now,
    )

    db.prepare(
      `INSERT INTO assignment (id, ticket_id, status, role, prompt, context, attempt, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
    ).run('A-alice-1', 'T-alice', 'failed', 'coder', 'run task', '[]', 1, now)
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, status, role, prompt, context, attempt, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
    ).run('A-bob-1', 'T-bob', 'running', 'coder', 'run task', '[]', 1, now)

    db.prepare(
      `INSERT INTO journal (at, kind, ticket_id, assignment_id, data)
       VALUES (?, ?, ?, ?, ?)`,
    ).run(
      now,
      'assignment.ended',
      'T-alice',
      'A-alice-1',
      JSON.stringify({ archive: archiveDir, durationMs: 1200 }),
    )

    // Create active GUI triggers for alice (admin) and bob (non-admin).
    hub.receive(guiDirect('alice', '排查一下系统状态', 'req-alice-1'))
    const aliceTrig = (
      db
        .prepare("SELECT id FROM trigger WHERE disposition = 'queued' ORDER BY rowid DESC LIMIT 1")
        .get() as {
        id: string
      }
    ).id

    hub.receive(guiDirect('bob', '排查一下我的工单', 'req-bob-1'))
    const bobTrig = (
      db
        .prepare("SELECT id FROM trigger WHERE disposition = 'queued' ORDER BY rowid DESC LIMIT 1")
        .get() as {
        id: string
      }
    ).id
    assert.notEqual(aliceTrig, bobTrig)

    const ctrl = session.engine.control!

    // --- Admin: all 9 actions succeed ---
    const docRes = await ctrl.debug(aliceTrig, { action: 'doctor' })
    assert.equal(docRes.ok, true)
    assert.ok(Array.isArray(docRes.checks))

    const journalRes = await ctrl.debug(aliceTrig, { action: 'journal', limit: 20 })
    assert.equal(journalRes.ok, true)
    assert.ok(Array.isArray(journalRes.entries))

    const trigRes = await ctrl.debug(aliceTrig, { action: 'triggers', limit: 20 })
    assert.equal(trigRes.ok, true)
    assert.ok(Array.isArray(trigRes.items))

    const queueRes = await ctrl.debug(aliceTrig, { action: 'queues', queue: 'all', state: 'all' })
    assert.equal(queueRes.ok, true)
    assert.ok(queueRes.counts)

    const ticketRes = await ctrl.debug(aliceTrig, { action: 'ticket', ticketId: 'T-alice' })
    assert.equal(ticketRes.ok, true)
    assert.equal((ticketRes.ticket as { id: string }).id, 'T-alice')

    const assignRes = await ctrl.debug(aliceTrig, {
      action: 'assignment',
      assignmentId: 'A-alice-1',
    })
    assert.equal(assignRes.ok, true)
    assert.equal((assignRes.assignment as { id: string }).id, 'A-alice-1')

    const archiveRes = await ctrl.debug(aliceTrig, {
      action: 'archive',
      assignmentId: 'A-alice-1',
      file: 'stderr.log',
      tailLines: 10,
    })
    assert.equal(archiveRes.ok, true)
    assert.match(String(archiveRes.content ?? ''), /simulated failure/)

    const stateRes = await ctrl.debug(aliceTrig, { action: 'state', section: 'kv' })
    assert.equal(stateRes.ok, true)
    assert.equal(stateRes.section, 'kv')

    const hubBundle = await ctrl.debug(aliceTrig, {
      action: 'bundle',
      scope: 'hub',
      format: 'json',
    })
    assert.equal(hubBundle.ok, true)
    assert.equal(hubBundle.format, 'json')
    assert.equal((hubBundle.bundle as { scope: string }).scope, 'hub')

    const ticketBundleMd = await ctrl.debug(aliceTrig, {
      action: 'bundle',
      scope: 'ticket',
      ref: 'T-alice',
      format: 'markdown',
    })
    assert.equal(ticketBundleMd.ok, true)
    assert.equal(ticketBundleMd.format, 'markdown')
    assert.match(String(ticketBundleMd.markdown ?? ''), /T-alice/)

    // --- Non-admin (bob): global actions & other users' tickets blocked with 403 ---
    for (const globalCall of [
      { action: 'doctor' as const },
      { action: 'journal' as const },
      { action: 'triggers' as const },
      { action: 'queues' as const },
      { action: 'state' as const, section: 'kv' as const },
      { action: 'bundle' as const, scope: 'hub' as const },
    ]) {
      const denied = await ctrl.debug(bobTrig, globalCall)
      assert.equal(denied.ok, false, `bob must be blocked on ${globalCall.action}`)
      assert.equal(denied.status, 403)
    }

    // Bob cannot inspect Alice's ticket/assignment/archive/bundle
    assert.equal((await ctrl.debug(bobTrig, { action: 'ticket', ticketId: 'T-alice' })).status, 403)
    assert.equal(
      (await ctrl.debug(bobTrig, { action: 'assignment', assignmentId: 'A-alice-1' })).status,
      403,
    )
    assert.equal(
      (
        await ctrl.debug(bobTrig, {
          action: 'archive',
          assignmentId: 'A-alice-1',
          file: 'stderr.log',
        })
      ).status,
      403,
    )
    assert.equal(
      (await ctrl.debug(bobTrig, { action: 'bundle', scope: 'ticket', ref: 'T-alice' })).status,
      403,
    )

    // Bob CAN inspect his own ticket/assignment/bundle
    const bobTicket = await ctrl.debug(bobTrig, { action: 'ticket', ticketId: 'T-bob' })
    assert.equal(bobTicket.ok, true)
    assert.equal((bobTicket.ticket as { id: string }).id, 'T-bob')

    const bobAssign = await ctrl.debug(bobTrig, { action: 'assignment', assignmentId: 'A-bob-1' })
    assert.equal(bobAssign.ok, true)

    const bobBundle = await ctrl.debug(bobTrig, {
      action: 'bundle',
      scope: 'ticket',
      ref: 'T-bob',
      format: 'markdown',
    })
    assert.equal(bobBundle.ok, true)

    // --- End-to-end tool wrapper invocation via createControlTools ---
    const tools = createControlTools(session.engine)
    const saDebugTool = tools.find((t) => t.name === 'sa_debug')!
    const toolResult = await saDebugTool.execute(
      { triggerId: aliceTrig, action: 'doctor' } as never,
      undefined as never,
      undefined as never,
    )
    const firstBlock = toolResult.output![0] as { type: string; text: string }
    assert.equal(firstBlock.type, 'text')
    const parsed = JSON.parse(firstBlock.text) as { ok: boolean; checks: unknown[] }
    assert.equal(parsed.ok, true)
    assert.ok(Array.isArray(parsed.checks))

    // --- Audit log recorded with via: 'sa_debug' ---
    const auditRows = db.prepare("SELECT data FROM journal WHERE kind = 'debug.queried'").all() as {
      data: string
    }[]
    assert.ok(auditRows.length >= 10, `expected >= 10 audit rows, got ${auditRows.length}`)
    const parsedAudits = auditRows.map(
      (r) => JSON.parse(r.data) as { via?: string; endpoint?: string; by?: string },
    )
    assert.ok(parsedAudits.every((a) => a.via === 'sa_debug'))
    assert.ok(parsedAudits.some((a) => a.endpoint === 'debug/doctor' && a.by === 'alice'))
    assert.ok(parsedAudits.some((a) => a.endpoint === 'debug/ticket' && a.by === 'bob'))
  } finally {
    db.close()
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

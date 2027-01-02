// Role layer (§8, §10): Router → Role Session → Worker → (Reviewer Role → Review Worker) → Role Session → Router.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { execFileSync } from 'node:child_process'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { monitorEventLoopDelay } from 'node:perf_hooks'
import { DatabaseSync } from 'node:sqlite'
import { createModels, createProvider } from '@earendil-works/pi-ai/models'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import { openHub, validateRoles } from '../../src/hub/hub.ts'
import { readConversationPage } from '../../src/hub/store/conversation.ts'
import { createClientApi } from '../../src/api/http.ts'
import { reopenTicket } from '../../src/hub/engine/assignments.ts'
import type { Ctx } from '../../src/hub/engine/context.ts'
import {
  isPoisonedRoleSessionError,
  reportFileLinks,
  reportFileLinksAsync,
  type RoleCard,
  type RoleEngine,
  type RoleSessions,
} from '../../src/hub/orchestration/roles.ts'
import {
  ScriptedPlanSessions,
  type PlanSessions,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import { PiRoleSessions } from '../../src/adapters/sessions/role/role-pi.ts'
import {
  roleExtension,
  rolePrompt,
  rolePromptSections,
} from '../../src/adapters/sessions/role/role-tools.ts'
import { orchestratorPromptSections } from '../../src/adapters/sessions/main/tools.ts'
import {
  DEFAULT_SETTINGS,
  type ProjectConfig,
  type RoleConfig,
  type Settings,
} from '../../src/config/defaults.ts'
import type {
  Candidate,
  MainSession,
  RelayCard,
  Route,
} from '../../src/hub/session/main-session.ts'
import type { ReportContext, SessionEngine } from '../../src/hub/session/types.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import type { AgentEvent, AssignmentContext } from '../../src/adapters/runner/agents/adapter.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { discoverLocalSkills } from '../../src/adapters/runner/runtime.ts'
import { loadRoles, saveRoles } from '../../src/config/hub-files.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import { FakeGitHub, ScriptedAgent, issueComment, tempDbPath } from '../support/fakes.ts'

class ScriptedMainSession implements MainSession {
  engine!: SessionEngine
  seen: Candidate[] = []
  relays: { card: RelayCard; ctx: ReportContext | { error: string } }[] = []
  routeRole?: string
  attachTicket?: string
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    this.seen.push(...candidates)
    return candidates.map((c) =>
      this.attachTicket
        ? { triggerId: c.triggerId, decision: 'attach' as const, ticketId: this.attachTicket }
        : {
            triggerId: c.triggerId,
            decision: 'accept' as const,
            ...(this.routeRole ? { role: this.routeRole } : {}),
          },
    )
  }
  async relay(card: RelayCard): Promise<void> {
    const ctx = this.engine.reportContext(card.reportId)
    this.relays.push({ card, ctx })
    if (!('error' in ctx))
      this.engine.deliver(card.reportId, `Router: ${ctx.summary ?? ctx.status}`)
  }
}

class ScriptedRoleSessions implements RoleSessions {
  engine!: RoleEngine
  cards: RoleCard[] = []
  handler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>
  constructor(handler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>) {
    this.handler = handler
  }
  bind(e: RoleEngine) {
    this.engine = e
  }
  async send(card: RoleCard): Promise<void> {
    this.cards.push(card)
    await this.handler(this.engine, card)
  }
}

const PROFILES: ProfileInfo[] = [
  {
    id: 'w-coder',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    capabilities: ['tools:write'],
  },
  {
    id: 'w-rev',
    agent: 'codex',
    provider: { name: 'openai', kind: 'approved_saas' },
    satisfies: ['reviewer.readonly'],
    capabilities: ['tools:readonly'],
  },
  {
    id: 'w-res',
    agent: 'pi',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    capabilities: ['tools:write'],
  },
]

const ROLES: RoleConfig[] = [
  {
    name: 'coder',
    prompt: 'You are coder.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
    workers: ['w-coder'],
    collaboration: 'review',
    maxRework: 1,
  },
  {
    name: 'reviewer',
    prompt: 'You are reviewer.',
    model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5.5' },
    workers: ['w-rev'],
    collaboration: 'solo',
  },
  {
    name: 'researcher',
    prompt: 'You are researcher.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-5-5' },
    workers: ['w-res'],
    collaboration: 'solo',
  },
]

const SETTINGS: Settings = {
  ...DEFAULT_SETTINGS,
  defaultRole: 'coder',
  placement: {
    ...DEFAULT_SETTINGS.placement,
    classes: {
      'coder.high': { needs: ['tools:write'] },
      'reviewer.readonly': { needs: ['tools:readonly'], forbid: ['tools:write'] },
    },
  },
  review: { role: 'reviewer', capability: 'reviewer.readonly', maxRounds: 2 },
}

function setup(
  roleSessions: RoleSessions,
  agents: Record<string, ScriptedAgent>,
  opts: {
    mainSession?: MainSession
    roles?: RoleConfig[]
    settings?: Settings
    projects?: ProjectConfig[]
    planSessions?: PlanSessions
  } = {},
) {
  const github = new FakeGitHub()
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: opts.mainSession ?? new ScriptedMainSession(),
    roleSessions,
    ...(opts.planSessions ? { planSessions: opts.planSessions } : {}),
    executor: new Runner({ agents, profiles: PROFILES, workRoot: tempDbPath() + '.work' }),
    settings: opts.settings ?? SETTINGS,
    roles: opts.roles ?? ROLES,
    ...(opts.projects ? { projects: opts.projects } : {}),
    timing: { relayWaitMs: 0 },
  })
  return { hub, github, dbPath }
}

test('solo role enforces one spawn per ticket and relays its report through Router', async () => {
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let secondSpawnError = ''
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      const ctx = engine.ticketContext(card.ticketId)
      assert.ok(!('error' in ctx))
      const first = engine.spawn(card.ticketId, card.role, { prompt: 'Research topic X' })
      assert.equal(first.ok, true)
      const second = engine.spawn(card.ticketId, card.role, { prompt: 'Second spawn must fail' })
      assert.equal(second.ok, false)
      if (!second.ok) secondSpawnError = second.error
    } else if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      assert.ok(!('error' in rep))
      if (!('error' in rep)) {
        assert.equal(rep.summary, 'Worker findings')
        const reported = await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: `Verified: ${rep.summary}`,
        })
        assert.equal(reported.ok, true)
      }
    }
  })
  const wRes = new ScriptedAgent(() => [
    { type: 'text', text: 'reading' },
    { type: 'report', status: 'ready', summary: 'Worker findings' },
    { type: 'turn_end' },
  ])
  const { hub, github } = setup(
    roleSessions,
    { 'w-coder': wRes, 'w-rev': wRes, 'w-res': wRes },
    { mainSession: main },
  )

  hub.receive(issueComment({ body: '@superagent research topic X' }))
  await hub.drain()

  assert.match(secondSpawnError, /solo/)
  assert.equal(wRes.starts.length, 1)
  assert.equal(main.relays.length, 1)
  assert.ok(github.comments.some((c) => c.body === 'Router: Verified: Worker findings'))
  assert.equal(hub.tickets()[0].phase, 'ended')
  await hub.close()
})

test('spawn rejects a worker/profile name passed as capability and lists the valid classes', async () => {
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let badError = ''
  let goodSpawned = false
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      // The production failure mode: the role passes the only identifier it knows — a worker
      // profile id — as the capability class.
      const bad = engine.spawn(card.ticketId, card.role, { prompt: 'Do X', capability: 'w-coder' })
      assert.equal(bad.ok, false)
      if (!bad.ok) badError = bad.error
      // A rejected spawn must not consume the solo worker slot: a valid retry still goes through.
      const good = engine.spawn(card.ticketId, card.role, {
        prompt: 'Do X',
        capability: 'coder.high',
      })
      goodSpawned = good.ok === true
      // The engine exposes the valid classes for tool descriptions.
      assert.deepEqual(engine.capabilityClasses?.(), ['coder.high', 'reviewer.readonly'])
    }
  })
  const wRes = new ScriptedAgent(() => [
    { type: 'text', text: 'working' },
    { type: 'report', status: 'ready', summary: 'done' },
    { type: 'turn_end' },
  ])
  const { hub } = setup(
    roleSessions,
    { 'w-coder': wRes, 'w-rev': wRes, 'w-res': wRes },
    { mainSession: main },
  )

  hub.receive(issueComment({ body: '@superagent do X' }))
  await hub.drain()

  assert.match(badError, /unknown capability class "w-coder"/)
  assert.match(badError, /not a worker\/profile name/)
  assert.match(badError, /coder\.high/)
  assert.match(badError, /reviewer\.readonly/)
  assert.equal(goodSpawned, true)
  await hub.close()
})

test('handback is visible in the origin ticket conversation and its accept closes the loop there', async () => {
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let reportOk = false
  let handbackOk = false
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'followup') {
      // The contract: in-scope answers go out via report; handback carries only the out-of-scope
      // routing. Both in one turn must compose.
      const rep = await engine.report(card.ticketId, card.role, {
        status: 'waiting',
        summary: 'Answers to the in-scope questions',
      })
      reportOk = rep.ok === true
      const hb = engine.handback(card.ticketId, card.role, {
        reason: 'Please create a new execution ticket for the out-of-scope ask',
      })
      handbackOk = hb.ok === true
    }
  })
  const wRes = new ScriptedAgent(() => [
    { type: 'text', text: 'working' },
    { type: 'report', status: 'ready', summary: 'done' },
    { type: 'turn_end' },
  ])
  const { hub, dbPath } = setup(
    roleSessions,
    { 'w-coder': wRes, 'w-rev': wRes, 'w-res': wRes },
    { mainSession: main },
  )

  hub.receive(issueComment({ body: '@superagent investigate X', commentId: 1 }))
  await hub.drain()
  const originTicket = hub.tickets()[0].id

  // Follow-up on the same thread fans out to the ticket; the role answers + hands back.
  hub.receive(issueComment({ body: '@superagent q1 and also create ticket for Y', commentId: 2 }))
  await hub.drain()

  assert.equal(reportOk, true)
  assert.equal(handbackOk, true)
  assert.equal(hub.tickets().length, 2)
  const newTicket = hub.tickets().find((t) => t.id !== originTicket)!.id

  const db = new DatabaseSync(dbPath)
  const rows = db
    .prepare("SELECT body FROM conversation WHERE json_extract(body, '$.ticketId') = ? ORDER BY id")
    .all(originTicket) as { body: string }[]
  db.close()
  const entries = rows.map((r) => JSON.parse(r.body) as { speaker: string; text: string })

  // A1: the handoff itself is part of the ticket conversation — the person asked here.
  const hbBubble = entries.find((e) => e.speaker === 'role' && e.text.includes('移交 Router'))
  assert.ok(hbBubble, 'handback bubble missing in origin ticket conversation')
  assert.match(hbBubble!.text, /out-of-scope ask/)

  // A2: the accept outcome closes the loop where the question was asked.
  const ack = entries.find((e) => e.speaker === 'router' && e.text.includes(newTicket))
  assert.ok(ack, 'router outcome bubble missing in origin ticket conversation')
  assert.match(ack!.text, /移交事项已创建为新工单/)
  await hub.close()
})

test('role ask_user_question lands as a questionCard and settles in-place without adding a person bubble', async (t) => {
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let originTicketId = ''
  let askRes: ReturnType<NonNullable<RoleEngine['askUserQuestion']>> | undefined
  let followupSeen = false
  let followupText = ''
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' && !originTicketId) {
      originTicketId = card.ticketId
      askRes = engine.askUserQuestion!(card.ticketId, card.role, {
        title: 'G8 回收确认',
        questions: [
          {
            id: 'reclaim',
            prompt: 'G8 回收被拦住，需要你拍板。',
            options: [
              { key: ' A ', label: ' 两槽都回收（默认） ' },
              { key: 'B', label: '   ' },
              { key: 'A', label: '重复项' },
              { key: '   ' },
              { key: 'C' },
            ],
          },
        ],
      })
      return
    }
    if (card.kind === 'followup') {
      followupSeen = true
      const ctx = engine.ticketContext(card.ticketId)
      if (!('error' in ctx)) {
        followupText = ctx.inputs.at(-1)?.text ?? ''
      }
    }
  })
  const wRes = new ScriptedAgent(() => [])
  const { hub } = setup(
    roleSessions,
    { 'w-coder': wRes, 'w-rev': wRes, 'w-res': wRes },
    { mainSession: main },
  )
  t.after(() => hub.close())
  const token = hub.users.add('alice', { admin: true })
  const api = createClientApi(hub.apiDeps)
  const srv = createServer((req, res) => api.clientApi(req, res))
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => srv.close())
  const baseUrl = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/api/v1`
  const get = async (op: string, query: Record<string, string>) => {
    const res = await fetch(`${baseUrl}/${op}?${new URLSearchParams(query)}`, {
      headers: { authorization: `Bearer ${token}` },
    })
    return { status: res.status, data: (await res.json()) as any }
  }
  const post = async (op: string, body: unknown) => {
    const res = await fetch(`${baseUrl}/${op}`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify(body),
    })
    return { status: res.status, data: (await res.json()) as any }
  }

  hub.receive(issueComment({ body: '@superagent reclaim G8', commentId: 1 }))
  await hub.drain()

  assert.equal(askRes?.ok, true)
  const questionId = askRes && askRes.ok ? askRes.questionId : ''
  assert.ok(questionId)
  assert.equal(hub.ticket(originTicketId)?.phase, 'person/answer')

  const before = await get('conversation', { to: 'main' })
  assert.equal(before.status, 200)
  const cardRow = before.data.items.find((i: any) => i.questionCard?.questionId === questionId)
  assert.ok(cardRow, 'the questionCard must be in the main conversation')
  assert.equal(cardRow.questionCard.ticketId, originTicketId)
  assert.equal(cardRow.questionCard.status, 'pending')
  assert.deepEqual(cardRow.questionCard.questions[0].options, [
    { key: 'A', label: '两槽都回收（默认）' },
    { key: 'B' },
    { key: 'C' },
  ])

  const personCountBefore = before.data.items.filter((i: any) => i.speaker === 'person').length

  const answered = await post('questions/answer', {
    questionId,
    answers: [{ questionId: 'reclaim', selectedKeys: ['A'], text: '顺便清理日志' }],
  })
  assert.equal(answered.status, 200)
  assert.equal(answered.data.question.status, 'answered')
  await hub.drain()

  assert.equal(followupSeen, true, 'answering must wake the owning Role session with a followup')
  assert.match(followupText, /A \(两槽都回收（默认）\)/)
  assert.match(followupText, /顺便清理日志/)

  const after = await get('conversation', { to: 'main' })
  const settledRow = after.data.items.find((i: any) => i.questionCard?.questionId === questionId)
  assert.equal(settledRow.questionCard.status, 'answered')
  assert.deepEqual(settledRow.questionCard.answers, [
    { questionId: 'reclaim', selectedKeys: ['A'], text: '顺便清理日志' },
  ])
  assert.equal(
    after.data.items.filter((i: any) => i.speaker === 'person').length,
    personCountBefore,
    'answering a questionCard must not append a duplicate quoted person bubble',
  )
})

test('delegate role can spawn multiple tasks, enforces max_rework on steer, handles followups, and hands back out-of-scope asks', async () => {
  const main = new ScriptedMainSession()
  let reworkRejected = ''
  let spawnedCount = 0
  let firstAssignmentId = ''
  let steered = false
  let reportsSeen = 0
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      const s1 = engine.spawn(card.ticketId, card.role, { prompt: 'Part 1' })
      const s2 = engine.spawn(card.ticketId, card.role, { prompt: 'Part 2' })
      assert.equal(s1.ok, true)
      assert.equal(s2.ok, true)
      if (s1.ok) firstAssignmentId = s1.assignmentId!
      spawnedCount = 2
    } else if (card.kind === 'worker_report') {
      reportsSeen++
      if (!steered && card.assignmentId === firstAssignmentId) {
        steered = true
        const r1 = engine.steer(card.ticketId, card.role, {
          assignmentId: firstAssignmentId,
          text: 'Fix edge case',
        })
        assert.equal(r1.ok, true)
        const r2 = engine.steer(card.ticketId, card.role, {
          assignmentId: firstAssignmentId,
          text: 'Too many reworks',
        })
        assert.equal(r2.ok, false)
        if (!r2.ok) reworkRejected = r2.error
      } else if (steered && reportsSeen >= 3) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          needsDecision: true,
          summary: 'Both parts finished',
        })
      }
    } else if (card.kind === 'followup') {
      engine.handback(card.ticketId, card.role, {
        reason: 'Issue #789 is unrelated to this ticket',
      })
    }
  })
  const delegateRoles = ROLES.map((r) =>
    r.name === 'coder' ? { ...r, collaboration: 'delegate' as const } : r,
  )
  const wCoder = new ScriptedAgent(() => [
    { type: 'text', text: 'coding' },
    { type: 'report', status: 'ready', summary: 'Sub-task done' },
    { type: 'turn_end' },
  ])
  const { hub } = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wCoder, 'w-res': wCoder },
    { mainSession: main, roles: delegateRoles },
  )

  hub.receive(issueComment({ body: '@superagent build feature', commentId: 1 }))
  await hub.drain()

  assert.equal(spawnedCount, 2)
  assert.match(reworkRejected, /max_rework/)
  // Follow-up triggers handback -> Router receives a second candidate with handback metadata.
  hub.receive(issueComment({ body: '@superagent also fix #789', commentId: 2 }))
  await hub.drain()

  assert.equal(main.seen.length, 2)
  assert.equal(main.seen[1].meta.handbackFrom, hub.tickets()[0].id)
  assert.equal(main.seen[1].meta.handbackReason, 'Issue #789 is unrelated to this ticket')
  assert.equal(hub.tickets()[0].phase, 'person/review')
  assert.equal(hub.tickets().length, 2)
  await hub.close()
})

test('review role hosts §10 cross-review loop through reviewer role, enforces verdict guard, and delivers final result via coder', async () => {
  const main = new ScriptedMainSession()
  const PR = 'https://github.com/acme/app/pull/456'
  let prematureVerdictError = ''
  const roleCards: string[] = []
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    roleCards.push(`${card.kind}:${card.role}`)
    if (card.kind === 'dispatch') {
      assert.equal(engine.spawn(card.ticketId, card.role, { prompt: 'Implement the fix' }).ok, true)
    } else if (card.kind === 'review_request') {
      // Host guard: reviewer cannot report a verdict before spawning and getting a review worker ready report.
      const bad = await engine.report(card.ticketId, card.role, {
        status: 'ready',
        verdict: 'approve',
        summary: 'rubber stamp',
      })
      assert.equal(bad.ok, false)
      if (!bad.ok) prematureVerdictError = bad.error

      const authorRep = engine.readReport(card.authorReportId)
      assert.ok(!('error' in authorRep))
      assert.equal(
        engine.spawn(card.ticketId, card.role, { prompt: `Check PR for round ${card.round}` }).ok,
        true,
      )
    } else if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      assert.ok(!('error' in rep))
      if ('error' in rep) return
      if (card.role === 'reviewer') {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          verdict: rep.verdict ?? 'approve',
          summary: rep.summary,
        })
      } else {
        // Coder receives final worker_report only after §10 review loop finishes.
        assert.equal(card.review?.status, 'approved')
        assert.equal(card.review?.rounds, 2)
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          pr: rep.pr,
          summary: `Reviewed & shipped: ${rep.summary}`,
        })
      }
    }
  })

  const wCoder = new ScriptedAgent((ctx: AssignmentContext): AgentEvent[] => [
    { type: 'text', text: 'coding' },
    {
      type: 'report',
      status: 'ready',
      pr: PR,
      summary: ctx.resumeRef ? 'Fixed edge case' : 'Initial PR',
    },
    { type: 'turn_end' },
  ])
  let revRound = 0
  const wRev = new ScriptedAgent((): AgentEvent[] => {
    revRound++
    return [
      { type: 'text', text: 'reviewing' },
      {
        type: 'report',
        status: 'ready',
        verdict: revRound === 1 ? 'changes' : 'approve',
        summary: revRound === 1 ? 'Missing null check' : 'Looks good',
      },
      { type: 'turn_end' },
    ]
  })
  const { hub, github } = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wRev, 'w-res': wCoder },
    { mainSession: main },
  )

  hub.receive(issueComment({ body: '@superagent fix the parser' }))
  await hub.drain()

  assert.match(prematureVerdictError, /review worker/)
  assert.equal(wCoder.starts.length, 2)
  assert.equal(wCoder.starts[1].resumeRef, wCoder.starts[0] ? 'sess-1' : undefined)
  assert.match(readFileSync(wCoder.starts[1].contextFile, 'utf8'), /Missing null check/)
  assert.equal(wRev.starts.length, 2)
  // Author report was auto-attached to review worker context.json without going through reviewer prompt.
  assert.match(readFileSync(wRev.starts[0].contextFile, 'utf8'), /Initial PR/)
  assert.deepEqual(roleCards, [
    'dispatch:coder',
    'review_request:reviewer',
    'worker_report:reviewer',
    'review_request:reviewer',
    'worker_report:reviewer',
    'worker_report:coder',
  ])
  assert.ok(github.comments.some((c) => c.body === 'Router: Reviewed & shipped: Fixed edge case'))
  assert.equal(hub.tickets()[0].phase, 'person/review')
  await hub.close()
})

test('a ticket echoes the worker that actually ran its latest run, work and review alike', async () => {
  const PR = 'https://github.com/acme/app/pull/456'
  const main = new ScriptedMainSession()
  let hub: ReturnType<typeof setup>['hub'] | undefined
  const seen: unknown[] = []
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    seen.push(hub?.tickets().find((t) => t.id === card.ticketId)?.worker)
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Implement the fix' })
    } else if (card.kind === 'review_request') {
      engine.spawn(card.ticketId, card.role, { prompt: `Check PR for round ${card.round}` })
    } else if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      if ('error' in rep) return
      if (card.role === 'reviewer')
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          verdict: rep.verdict ?? 'approve',
          summary: rep.summary,
        })
      else
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          pr: rep.pr,
          summary: rep.summary,
        })
    }
  })
  const wCoder = new ScriptedAgent((): AgentEvent[] => [
    { type: 'text', text: 'coding' },
    { type: 'report', status: 'ready', pr: PR, summary: 'Initial PR' },
    { type: 'turn_end' },
  ])
  const wRev = new ScriptedAgent((): AgentEvent[] => [
    { type: 'text', text: 'reviewing' },
    { type: 'report', status: 'ready', verdict: 'approve', summary: 'Looks good' },
    { type: 'turn_end' },
  ])
  // The coder role may run on either worker; the ticket says which one actually did.
  const roles = ROLES.map((r) => (r.name === 'coder' ? { ...r, workers: ['w-coder', 'w-res'] } : r))
  hub = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wRev, 'w-res': new ScriptedAgent(() => []) },
    { mainSession: main, roles },
  ).hub

  hub.receive(issueComment({ body: '@superagent fix the parser' }))
  await hub.drain()

  assert.deepEqual(seen, [
    undefined, // dispatched: nothing has run yet
    { profile: 'w-coder', agent: 'fake', kind: 'work' }, // review asked for: the author worker ran
    { profile: 'w-rev', agent: 'fake', kind: 'review' }, // the review worker reported
    { profile: 'w-rev', agent: 'fake', kind: 'review' }, // handback to the coder role: no new run
  ])
  assert.deepEqual(hub.tickets()[0].worker, { profile: 'w-rev', agent: 'fake', kind: 'review' })
  assert.deepEqual([wCoder.starts.length, wRev.starts.length], [1, 1])
  await hub.close()
})

test('PiRoleSessions isolates per-(role, ticket) durable storage, dedupes cards by requestId across reopen, and combines system + user role prompts', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-role-pi-'))
  const noopEngine: RoleEngine = {
    ticketContext: () => ({ error: 'unused' }),
    readReport: () => ({ error: 'unused' }),
    spawn: () => ({ ok: true }),
    steer: () => ({ ok: true }),
    report: async () => ({ ok: true }),
    handback: () => ({ ok: true }),
  }

  const prompt = rolePrompt(ROLES[0])
  assert.match(prompt, /You never talk directly to the person/)
  assert.match(prompt, /You are coder\./)

  const beforeOpen = new PiRoleSessions({ dir, roles: ROLES, models: createModels(), cwd: dir })
  beforeOpen.bind(noopEngine)
  await assert.rejects(
    () => beforeOpen.send({ kind: 'dispatch', ticketId: 'T-1', role: 'coder' }),
    /not open/,
  )

  const first = new PiRoleSessions({
    dir,
    roles: ROLES,
    models: createModels(),
    cwd: dir,
    onReport: () => {},
  })
  first.bind(noopEngine)
  await first.open()
  const sub1 = await first.submitCard({ kind: 'dispatch', ticketId: 'T-1', role: 'coder' })
  const sub1Dup = await first.submitCard({ kind: 'dispatch', ticketId: 'T-1', role: 'coder' })
  const subFollowup = await first.submitCard({
    kind: 'followup',
    ticketId: 'T-1',
    role: 'coder',
    inputIds: [1],
  })
  await first.submitCard({
    kind: 'review_request',
    ticketId: 'T-1',
    role: 'reviewer',
    round: 1,
    maxRounds: 2,
    authorReportId: 1,
  })
  await first.submitCard({ kind: 'dispatch', ticketId: 'T-2', role: 'coder' })
  assert.equal(sub1, sub1Dup)
  assert.notEqual(sub1, subFollowup)
  assert.ok(existsSync(join(dir, 'coder-T-1', 'session.sqlite')))
  assert.ok(existsSync(join(dir, 'reviewer-T-1', 'session.sqlite')))
  assert.ok(existsSync(join(dir, 'coder-T-2', 'session.sqlite')))
  await first.close()

  const second = new PiRoleSessions({
    dir,
    roles: ROLES,
    models: createModels(),
    cwd: dir,
    onReport: () => {},
  })
  second.bind(noopEngine)
  await second.open()
  const sub1AfterReopen = await second.submitCard({
    kind: 'dispatch',
    ticketId: 'T-1',
    role: 'coder',
  })
  assert.equal(sub1AfterReopen, sub1)
  await second.close()

  // Non-ASCII and capitalized role names (e.g. "日常助理", "Coder") must not break section keys.
  const unicodeRoles: RoleConfig[] = [
    { ...ROLES[0], name: '日常助理' },
    { ...ROLES[0], name: 'Coder' },
  ]
  const third = new PiRoleSessions({
    dir: join(dir, 'unicode'),
    roles: unicodeRoles,
    models: createModels(),
    cwd: dir,
    onReport: () => {},
  })
  third.bind(noopEngine)
  await third.open()
  await third.submitCard({ kind: 'dispatch', ticketId: 'T-3', role: '日常助理' })
  await third.submitCard({ kind: 'dispatch', ticketId: 'T-4', role: 'Coder' })
  assert.ok(existsSync(join(dir, 'unicode', '日常助理-T-3', 'session.sqlite')))
  assert.ok(existsSync(join(dir, 'unicode', 'Coder-T-4', 'session.sqlite')))
  await third.close()
})

test('role.report rejects premature waiting while a worker is still pending/running, and allows waiting once worker finishes', async () => {
  let capturedEngine!: RoleEngine
  const roleSessions: RoleSessions = {
    bind(e) {
      capturedEngine = e
    },
    async send() {},
  }
  const wWork = new ScriptedAgent(() => [
    { type: 'text', text: 'need clarification' },
    { type: 'report', status: 'waiting', summary: 'Which environment should I target?' },
    { type: 'turn_end' },
  ])
  const { hub } = setup(roleSessions, { 'w-coder': wWork })
  hub.receive(issueComment({ body: '@superagent deploy service' }))
  await hub.drain({ untilRunning: true })
  const ticketId = hub.tickets()[0].id

  const spawned = capturedEngine.spawn(ticketId, 'coder', { prompt: 'deploy service' })
  assert.equal(spawned.ok, true)

  // Worker assignment is pending/running before drain(): premature waiting must be rejected.
  const premature = await capturedEngine.report(ticketId, 'coder', {
    status: 'waiting',
    summary: 'Spawned worker, waiting for report.',
  })
  assert.equal(premature.ok, false)
  if (!premature.ok) assert.match(premature.error, /pending or running/)

  // Run the worker to completion.
  await hub.drain()

  // After worker ends needing clarification, role may genuinely report waiting to the person.
  const validWaiting = await capturedEngine.report(ticketId, 'coder', {
    status: 'waiting',
    summary: 'Which environment should I target?',
  })
  assert.equal(validWaiting.ok, true)
  await hub.close()
})

test('role.report transitions ordinary ready to ended, needsDecision=true to person/review, and dropped to archived', async () => {
  let capturedEngine!: RoleEngine
  const roleSessions: RoleSessions = {
    bind(e) {
      capturedEngine = e
    },
    async send(card) {
      if (card.kind === 'dispatch') {
        capturedEngine.spawn(card.ticketId, card.role, { prompt: 'do it' })
      }
    },
  }
  let mode: 'ordinary' | 'decision' | 'drop' = 'ordinary'
  const wRes = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'worker done' },
  ])
  const { hub } = setup(roleSessions, { 'w-coder': wRes, 'w-rev': wRes, 'w-res': wRes })
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  // Re-open with researcher default via separate setup or direct receive with @researcher mention:
  await hub.close()

  const s2 = setup(roleSessions, { 'w-coder': wRes, 'w-rev': wRes, 'w-res': wRes })
  s2.hub.receive(issueComment({ commentId: 10, body: '@superagent @researcher summarize A' }))
  await s2.hub.drain()
  const t1 = s2.hub.tickets().at(-1)!.id
  assert.equal(
    (await capturedEngine.report(t1, 'researcher', { status: 'ready', summary: 'plain summary' }))
      .ok,
    true,
  )
  assert.equal(s2.hub.tickets().find((x) => x.id === t1)?.phase, 'ended')

  mode = 'decision'
  s2.hub.receive(issueComment({ commentId: 11, body: '@superagent @researcher choose B' }))
  await s2.hub.drain()
  const t2 = s2.hub.tickets().at(-1)!.id
  assert.equal(
    (
      await capturedEngine.report(t2, 'researcher', {
        status: 'ready',
        needsDecision: true,
        summary: 'pick option 1 or 2',
      })
    ).ok,
    true,
  )
  assert.equal(s2.hub.tickets().find((x) => x.id === t2)?.phase, 'person/review')

  mode = 'drop'
  s2.hub.receive(issueComment({ commentId: 12, body: '@superagent @researcher check C' }))
  await s2.hub.drain()
  const t3 = s2.hub.tickets().at(-1)!.id
  assert.equal(
    (await capturedEngine.report(t3, 'researcher', { status: 'dropped', summary: 'no-op' })).ok,
    true,
  )
  const droppedTicket = s2.hub.tickets({ includeArchived: true }).find((x) => x.id === t3)!
  assert.equal(droppedTicket.phase, 'archived')
  assert.deepEqual(droppedTicket.ended, { reason: 'dropped' })
  assert.equal(droppedTicket.archived?.reason, 'dropped')
  void mode
  await s2.hub.close()
})

test('PiRoleSessions surfaces unanswered session failure to person/failed, trace, and channel, and clears on follow-up', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-role-pi-fail-'))
  const roleSessions = new PiRoleSessions({
    dir,
    roles: ROLES,
    models: createModels(),
    cwd: dir,
    onReport: () => {},
  })
  await roleSessions.open()

  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const wWork = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const { hub, github } = setup(
    roleSessions,
    { 'w-coder': wWork, 'w-rev': wWork },
    { mainSession: main },
  )
  t.after(async () => {
    await hub.close()
  })

  hub.receive(issueComment({ commentId: 501, body: '@superagent fix picker' }))
  await hub.drain()

  const ticketId = hub.tickets()[0].id
  const deadline = Date.now() + 5000
  while (Date.now() < deadline && hub.tickets()[0].phase !== 'person/failed') {
    await new Promise((r) => setTimeout(r, 25))
  }
  assert.equal(hub.tickets()[0].phase, 'person/failed')

  await hub.drain()
  const traceKinds = hub.trace(ticketId).entries.map((e) => e.kind)
  assert.ok(traceKinds.includes('role.failed'), traceKinds.join(', '))
  assert.ok(
    github.comments.some((c) => /Role coder failed \(no_model\)/.test(c.body)),
    github.comments.map((c) => c.body).join('\n'),
  )

  // A follow-up human message clears the failure state and re-queues the role card.
  hub.receive(issueComment({ commentId: 502, body: '@superagent try again' }))
  assert.equal(hub.tickets()[0].phase, 'working')
})

test('PiRoleSessions keeps phase as working while active and streams tool/text activity to the ticket', async (t) => {
  let reqCount = 0
  let releaseTurn1!: () => void
  const turn1Gate = new Promise<void>((r) => {
    releaseTurn1 = r
  })
  let markTurn1Entered!: () => void
  const turn1Entered = new Promise<void>((r) => {
    markTurn1Entered = r
  })

  const srv = createServer(async (_req, res) => {
    reqCount++
    if (reqCount === 1) {
      markTurn1Entered()
      await turn1Gate
      res.writeHead(200, { 'content-type': 'text/event-stream', connection: 'close' })
      res.write(
        `data: ${JSON.stringify({
          id: 'c1',
          object: 'chat.completion.chunk',
          created: 1,
          model: 'm1',
          choices: [
            {
              index: 0,
              delta: { role: 'assistant', content: 'Inspecting ticket context' },
              finish_reason: null,
            },
          ],
        })}\n\n`,
      )
      res.write(
        `data: ${JSON.stringify({
          id: 'c1',
          object: 'chat.completion.chunk',
          created: 1,
          model: 'm1',
          choices: [
            {
              index: 0,
              delta: {
                tool_calls: [
                  {
                    index: 0,
                    id: 'call_1',
                    type: 'function',
                    function: { name: 'ticket_context', arguments: '{}' },
                  },
                ],
              },
              finish_reason: null,
            },
          ],
        })}\n\n`,
      )
      res.write(
        `data: ${JSON.stringify({
          id: 'c1',
          object: 'chat.completion.chunk',
          created: 1,
          model: 'm1',
          choices: [{ index: 0, delta: {}, finish_reason: 'tool_calls' }],
        })}\n\n`,
      )
      res.end('data: [DONE]\n\n')
      return
    }
    if (reqCount === 2) {
      res.writeHead(200, { 'content-type': 'text/event-stream', connection: 'close' })
      res.write(
        `data: ${JSON.stringify({
          id: 'c2',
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
                    id: 'call_2',
                    type: 'function',
                    function: {
                      name: 'spawn',
                      arguments: JSON.stringify({ prompt: 'implement fix' }),
                    },
                  },
                ],
              },
              finish_reason: null,
            },
          ],
        })}\n\n`,
      )
      res.write(
        `data: ${JSON.stringify({
          id: 'c2',
          object: 'chat.completion.chunk',
          created: 1,
          model: 'm1',
          choices: [{ index: 0, delta: {}, finish_reason: 'tool_calls' }],
        })}\n\n`,
      )
      res.end('data: [DONE]\n\n')
      return
    }
    res.writeHead(200, { 'content-type': 'text/event-stream', connection: 'close' })
    res.write(
      `data: ${JSON.stringify({
        id: 'c3',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'm1',
        choices: [
          {
            index: 0,
            delta: { role: 'assistant', content: 'Worker spawned.' },
            finish_reason: null,
          },
        ],
      })}\n\n`,
    )
    res.write(
      `data: ${JSON.stringify({
        id: 'c3',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'm1',
        choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
      })}\n\n`,
    )
    res.end('data: [DONE]\n\n')
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => {
    srv.closeAllConnections?.()
    return new Promise<void>((r) => srv.close(() => r()))
  })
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

  const roles: RoleConfig[] = [
    {
      ...ROLES[0],
      collaboration: 'solo',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
    },
    ROLES[1],
    ROLES[2],
  ]
  const dir = mkdtempSync(join(tmpdir(), 'sa-role-pi-activity-'))
  const roleSessions = new PiRoleSessions({
    dir,
    roles,
    models,
    cwd: dir,
    settings: { retry: { enabled: false } },
    onReport: () => {},
  })
  await roleSessions.open()

  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const wWork = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': wWork, 'w-rev': wWork },
      profiles: PROFILES,
      workRoot: tempDbPath() + '.work',
    }),
    settings: SETTINGS,
    roles,
    timing: { relayWaitMs: 0 },
  })
  t.after(async () => {
    await hub.close()
  })

  hub.receive(issueComment({ commentId: 601, body: '@superagent stream role activity' }))
  await hub.drain({ untilRunning: true })
  await turn1Entered

  const ticketId = hub.tickets()[0].id
  // While role session is actively running tools before spawning any worker, phase stays 'working', not 'working/queued'.
  assert.equal(hub.tickets()[0].phase, 'working')

  releaseTurn1()
  const db = new DatabaseSync(dbPath)
  const deadline = Date.now() + 5000
  while (Date.now() < deadline) {
    const active = db
      .prepare('SELECT 1 FROM hub_state WHERE key = ?')
      .get(`role_session_active:${ticketId}`)
    const spawned = db.prepare('SELECT 1 FROM assignment WHERE ticket_id = ?').get(ticketId)
    if (!active && spawned) break
    await new Promise((r) => setTimeout(r, 25))
  }
  await hub.drain()
  const endDeadline = Date.now() + 5000
  while (
    Date.now() < endDeadline &&
    db.prepare('SELECT 1 FROM hub_state WHERE key = ?').get(`role_session_active:${ticketId}`)
  ) {
    await new Promise((r) => setTimeout(r, 25))
  }

  assert.equal(
    db.prepare('SELECT 1 FROM hub_state WHERE key = ?').get(`role_session_active:${ticketId}`),
    undefined,
  )
  const rows = db
    .prepare('SELECT assignment_id, kind, text, meta FROM activity WHERE ticket_id = ? ORDER BY id')
    .all(ticketId) as { assignment_id: string; kind: string; text: string; meta: string | null }[]
  const metaOf = (r: { meta: string | null }) =>
    r.meta ? (JSON.parse(r.meta) as Record<string, unknown>) : {}
  assert.ok(
    rows.some(
      (r) =>
        r.assignment_id === 'role:coder' &&
        r.kind === 'text' &&
        r.text === 'Inspecting ticket context' &&
        metaOf(r).actor === 'role' &&
        metaOf(r).role === 'coder',
    ),
    JSON.stringify(rows),
  )
  assert.ok(
    rows.some(
      (r) =>
        r.assignment_id === 'role:coder' &&
        r.kind === 'tool' &&
        r.text === 'ticket_context' &&
        metaOf(r).actor === 'role' &&
        metaOf(r).role === 'coder',
    ),
    JSON.stringify(rows),
  )
  assert.ok(
    rows.some(
      (r) =>
        r.assignment_id === 'role:coder' &&
        r.kind === 'tool' &&
        r.text === 'spawn' &&
        metaOf(r).actor === 'role' &&
        metaOf(r).role === 'coder',
    ),
    JSON.stringify(rows),
  )
})

test('stopTicket and closeTicket invoke roleSessions.cancel and roleUnplaced surfaces in conversation', async (t) => {
  const cancelled: string[] = []
  let capturedEngine!: RoleEngine
  const roleSessions: RoleSessions = {
    bind(e) {
      capturedEngine = e
    },
    async send(card) {
      if (card.kind === 'dispatch') {
        capturedEngine.sessionStarted?.(card.ticketId, card.role, card)
      }
    },
    async cancel(ticketId) {
      cancelled.push(ticketId)
    },
  }
  const wWork = new ScriptedAgent(() => [
    { type: 'text', text: 'working' },
    { type: 'report', status: 'ready', summary: 'done' },
    { type: 'turn_end' },
  ])
  const main = new ScriptedMainSession()
  const { hub } = setup(roleSessions, { 'w-coder': wWork, 'w-rev': wWork }, { mainSession: main })
  t.after(async () => {
    await hub.close()
  })

  hub.receive(issueComment({ commentId: 701, body: '@superagent long running role task' }))
  await hub.drain({ untilRunning: true })
  const t1 = hub.tickets()[0].id
  assert.equal(hub.stopTicket(t1, { login: 'alice', admin: true }, 'pause'), 'stopped')
  assert.deepEqual(cancelled, [t1])
  assert.equal(hub.ticket(t1)?.phase, 'person/answer')
  assert.equal(hub.ticket(t1)?.statusReason, 'stopped')

  // Next ticket on a separate issue closed while role session active also calls cancel().
  hub.receive(issueComment({ issue: 702, commentId: 702, body: '@superagent another role task' }))
  await hub.drain({ untilRunning: true })
  const t2 = hub.tickets().find((x) => x.id !== t1)!.id
  assert.equal(hub.closeTicket(t2, { login: 'alice', admin: true }), 'closed')
  assert.deepEqual(cancelled, [t1, t2])
})

test('PiRoleSessions reconfigures cached ticket session model and prompt after updateRoles', async (t) => {
  const seen: { model: string; system: string }[] = []
  const srv = createServer(async (req, res) => {
    const chunks: Buffer[] = []
    for await (const ch of req) chunks.push(ch as Buffer)
    const body = JSON.parse(Buffer.concat(chunks).toString()) as {
      model?: string
      messages?: { role?: string; content?: unknown }[]
    }
    const system = (body.messages ?? [])
      .filter((m) => m.role === 'system')
      .map((m) => (typeof m.content === 'string' ? m.content : JSON.stringify(m.content)))
      .join('\n')
    seen.push({ model: body.model ?? '', system })
    if (body.model === 'model-a') {
      res.writeHead(429, { 'content-type': 'application/json' })
      res.end(
        JSON.stringify({ error: { message: '429 usage limit reached', type: 'rate_limit_error' } }),
      )
      return
    }
    const bCalls = seen.filter((s) => s.model === 'model-b').length
    res.writeHead(200, { 'content-type': 'text/event-stream', connection: 'close' })
    if (bCalls === 1) {
      res.write(
        `data: ${JSON.stringify({
          id: 'c1',
          object: 'chat.completion.chunk',
          created: 1,
          model: 'model-b',
          choices: [
            {
              index: 0,
              delta: {
                role: 'assistant',
                tool_calls: [
                  {
                    index: 0,
                    id: 'call_s1',
                    type: 'function',
                    function: {
                      name: 'spawn',
                      arguments: JSON.stringify({ prompt: 'implement fix' }),
                    },
                  },
                ],
              },
              finish_reason: null,
            },
          ],
        })}\n\n`,
      )
      res.write(
        `data: ${JSON.stringify({
          id: 'c1',
          object: 'chat.completion.chunk',
          created: 1,
          model: 'model-b',
          choices: [{ index: 0, delta: {}, finish_reason: 'tool_calls' }],
        })}\n\n`,
      )
      res.end('data: [DONE]\n\n')
      return
    }
    if (bCalls === 2) {
      res.write(
        `data: ${JSON.stringify({
          id: 'c2',
          object: 'chat.completion.chunk',
          created: 1,
          model: 'model-b',
          choices: [
            {
              index: 0,
              delta: { role: 'assistant', content: 'Worker spawned.' },
              finish_reason: null,
            },
          ],
        })}\n\n`,
      )
      res.write(
        `data: ${JSON.stringify({
          id: 'c2',
          object: 'chat.completion.chunk',
          created: 1,
          model: 'model-b',
          choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
        })}\n\n`,
      )
      res.end('data: [DONE]\n\n')
      return
    }
    if (bCalls === 3) {
      res.write(
        `data: ${JSON.stringify({
          id: 'c3',
          object: 'chat.completion.chunk',
          created: 1,
          model: 'model-b',
          choices: [
            {
              index: 0,
              delta: {
                role: 'assistant',
                tool_calls: [
                  {
                    index: 0,
                    id: 'call_r1',
                    type: 'function',
                    function: {
                      name: 'report',
                      arguments: JSON.stringify({
                        status: 'ready',
                        summary: 'recovered with model-b',
                      }),
                    },
                  },
                ],
              },
              finish_reason: null,
            },
          ],
        })}\n\n`,
      )
      res.write(
        `data: ${JSON.stringify({
          id: 'c3',
          object: 'chat.completion.chunk',
          created: 1,
          model: 'model-b',
          choices: [{ index: 0, delta: {}, finish_reason: 'tool_calls' }],
        })}\n\n`,
      )
      res.end('data: [DONE]\n\n')
      return
    }
    res.write(
      `data: ${JSON.stringify({
        id: 'c4',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'model-b',
        choices: [
          { index: 0, delta: { role: 'assistant', content: 'Done.' }, finish_reason: null },
        ],
      })}\n\n`,
    )
    res.write(
      `data: ${JSON.stringify({
        id: 'c4',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'model-b',
        choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
      })}\n\n`,
    )
    res.end('data: [DONE]\n\n')
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => {
    srv.closeAllConnections?.()
    return new Promise<void>((r) => srv.close(() => r()))
  })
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
      models: ['model-a', 'model-b'].map(
        (id) =>
          ({
            id,
            name: id,
            api: 'openai-completions',
            provider: 'stub',
            baseUrl,
            input: ['text'],
            reasoning: false,
            cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
            contextWindow: 128000,
            maxTokens: 4096,
          }) as never,
      ),
      api: { 'openai-completions': openaiCompletions } as never,
    }),
  )

  const roles: RoleConfig[] = [
    {
      ...ROLES[0],
      collaboration: 'solo',
      prompt: 'Initial prompt instructions.',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'model-a' },
    },
    ROLES[1],
    ROLES[2],
  ]
  const dir = mkdtempSync(join(tmpdir(), 'sa-role-pi-reconfig-'))
  const roleSessions = new PiRoleSessions({
    dir,
    roles,
    models,
    cwd: dir,
    settings: { retry: { enabled: false } },
    onReport: () => {},
  })
  await roleSessions.open()

  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const wWork = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const { hub, github } = setup(
    roleSessions,
    { 'w-coder': wWork, 'w-rev': wWork },
    { mainSession: main, roles },
  )
  t.after(async () => {
    await hub.close()
  })

  hub.receive(issueComment({ commentId: 801, body: '@superagent fix picker' }))
  await hub.drain()
  const deadline1 = Date.now() + 5000
  while (Date.now() < deadline1 && hub.tickets()[0].phase !== 'person/failed') {
    await new Promise((r) => setTimeout(r, 25))
  }
  assert.equal(hub.tickets()[0].phase, 'person/failed')
  assert.equal(seen[0]?.model, 'model-a')
  assert.match(seen[0]?.system ?? '', /Initial prompt instructions\./)

  // Update the role's model and prompt without restarting or closing PiRoleSessions.
  hub.setRoles('alice', [
    {
      ...roles[0],
      prompt: 'Updated prompt instructions.',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'model-b' },
    },
    roles[1],
    roles[2],
  ])

  // A follow-up message on the same ticket uses the newly configured model and prompt.
  hub.receive(issueComment({ commentId: 802, body: '@superagent continue' }))
  const deadline2 = Date.now() + 5000
  while (Date.now() < deadline2 && hub.tickets()[0].phase !== 'ended') {
    await hub.drain()
    await new Promise((r) => setTimeout(r, 25))
  }
  await hub.drain()
  assert.equal(hub.tickets()[0].phase, 'ended')
  const updatedReq = seen.find((s) => s.model === 'model-b')
  assert.ok(updatedReq, `expected model-b request, saw: ${JSON.stringify(seen)}`)
  assert.match(updatedReq.system, /Updated prompt instructions\./)
  assert.ok(
    github.comments.some((c) => /recovered with model-b/.test(c.body)),
    github.comments.map((c) => c.body).join('\n'),
  )
})

test('environment worker errors skip retry backoff, echo worker_report failed to the owning role, and surface person/failed', async () => {
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const roleCards: string[] = []
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    roleCards.push(`${card.kind}:${card.role}`)
    if (card.kind === 'dispatch') {
      const res = engine.spawn(card.ticketId, card.role, { prompt: 'Adjust shimmer duration' })
      assert.equal(res.ok, true)
    } else if (card.kind === 'worker_report') {
      assert.equal(card.status, 'failed')
      const rep = engine.readReport(card.reportId)
      assert.ok(!('error' in rep))
      if (!('error' in rep)) {
        assert.match(rep.summary ?? '', /no longer available/)
        const reported = await engine.report(card.ticketId, card.role, {
          status: 'failed',
          summary: `Worker failed: ${rep.summary}`,
        })
        assert.equal(reported.ok, true)
      }
    }
  })

  const envErrorMsg =
    'API Error: 502 Devin: This model is no longer available for your account. Please switch to a different model.'
  const wCoder = new ScriptedAgent(() => [
    { type: 'error', message: envErrorMsg, kind: 'environment' },
  ])
  const { hub, github } = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wCoder, 'w-res': wCoder },
    { mainSession: main },
  )

  hub.receive(issueComment({ body: '@superagent adjust shimmer duration' }))
  await hub.drain()

  assert.equal(wCoder.starts.length, 1)
  assert.deepEqual(roleCards, ['dispatch:coder', 'worker_report:coder'])
  const ticket = hub.tickets()[0]
  assert.equal(ticket.phase, 'person/failed')
  assert.equal(ticket.retryAt, undefined)
  assert.ok(github.comments.some((c) => c.body.includes('Worker failed: API Error: 502 Devin')))
  await hub.close()
})

test('solo role can respawn after an unaccepted worker failure on follow-up, while still rejecting double-spawn after acceptance', async () => {
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let secondSpawnError = ''
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' || card.kind === 'followup') {
      const res = engine.spawn(card.ticketId, card.role, { prompt: 'Run task' })
      assert.equal(res.ok, true)
    } else if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      assert.ok(!('error' in rep))
      if (!('error' in rep)) {
        if (rep.status === 'failed') {
          await engine.report(card.ticketId, card.role, { status: 'failed', summary: rep.summary })
        } else {
          const extra = engine.spawn(card.ticketId, card.role, {
            prompt: 'Second spawn should fail',
          })
          if (!extra.ok) secondSpawnError = extra.error
          await engine.report(card.ticketId, card.role, { status: 'ready', summary: rep.summary })
        }
      }
    }
  })

  let attempt = 0
  const wRes = new ScriptedAgent(() => {
    attempt++
    if (attempt === 1) {
      return [
        { type: 'session', ref: 'dead-sess' },
        {
          type: 'error',
          message: 'API Error: 502 Devin: This model is no longer available',
          kind: 'environment',
        },
      ]
    }
    return [
      { type: 'report', status: 'ready', summary: 'Recovered on fresh spawn' },
      { type: 'turn_end' },
    ]
  })
  const { hub, github } = setup(
    roleSessions,
    { 'w-coder': wRes, 'w-rev': wRes, 'w-res': wRes },
    { mainSession: main },
  )

  hub.receive(issueComment({ commentId: 901, body: '@superagent run task' }))
  await hub.drain()
  assert.equal(hub.tickets()[0].phase, 'person/failed')
  assert.equal(wRes.starts.length, 1)

  hub.receive(issueComment({ commentId: 902, body: '@superagent try again' }))
  await hub.drain()
  assert.equal(wRes.starts.length, 2)
  assert.equal(wRes.starts[1].resumeRef, undefined)
  assert.match(secondSpawnError, /solo/)
  assert.equal(hub.tickets()[0].phase, 'ended')
  assert.ok(github.comments.some((c) => c.body === 'Router: Recovered on fresh spawn'))
  await hub.close()
})

test('sessionEnded falls back to person/failed and notifies user when role drops a failed worker_report without reporting', async () => {
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  let capturedEngine!: RoleEngine
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    capturedEngine = engine
    if (card.kind === 'dispatch') {
      assert.equal(engine.spawn(card.ticketId, card.role, { prompt: 'Do work' }).ok, true)
    }
    // Intentionally do nothing on worker_report(failed) and end the session turn silently.
  })

  const envErrorMsg = 'API Error: 502 Devin: This model is no longer available for your account.'
  const wCoder = new ScriptedAgent(() => [
    { type: 'error', message: envErrorMsg, kind: 'environment' },
  ])
  const { hub, github } = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wCoder, 'w-res': wCoder },
    { mainSession: main },
  )

  hub.receive(issueComment({ commentId: 951, body: '@superagent do work' }))
  await hub.drain()

  const failedCard = roleSessions.cards.find(
    (c) => c.kind === 'worker_report' && c.status === 'failed',
  )
  assert.ok(failedCard)
  assert.equal(hub.tickets()[0].phase, 'idle')

  capturedEngine.sessionStarted?.(failedCard.ticketId, failedCard.role, failedCard)
  capturedEngine.sessionEnded?.(failedCard.ticketId, failedCard.role, failedCard)
  await hub.drain()

  assert.equal(hub.tickets()[0].phase, 'person/failed')
  assert.ok(github.comments.some((c) => c.body.includes('This model is no longer available')))
  await hub.close()
})

test('validateRoles allows empty workers for solo work role but rejects empty workers for delegate and review.role', () => {
  const soloOnly: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'Code directly.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: [],
      collaboration: 'solo',
    },
  ]
  const validated = validateRoles(soloOnly, { ...DEFAULT_SETTINGS, defaultRole: 'coder' }, PROFILES)
  assert.deepEqual(validated[0].workers, [])

  assert.throws(
    () =>
      validateRoles(
        [{ ...soloOnly[0], collaboration: 'delegate' }],
        { ...DEFAULT_SETTINGS, defaultRole: 'coder' },
        PROFILES,
      ),
    /workers must not be empty/,
  )

  assert.throws(
    () =>
      validateRoles(
        [
          {
            name: 'coder',
            prompt: 'Code',
            model: {
              provider: { name: 'anthropic', kind: 'approved_saas' },
              modelId: 'claude-opus-5-5',
            },
            workers: ['w-coder'],
            collaboration: 'review',
          },
          {
            name: 'reviewer',
            prompt: 'Review',
            model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5.5' },
            workers: [],
            collaboration: 'solo',
          },
        ],
        {
          ...DEFAULT_SETTINGS,
          defaultRole: 'coder',
          review: { role: 'reviewer', capability: 'reviewer.readonly', maxRounds: 2 },
        },
        PROFILES,
      ),
    /review\.role reviewer: workers must not be empty/,
  )
})

test('solo work role with workers: [] executes directly without spawning, exposes workspaceDir, reports ready/followup, and relays via Router', async (t) => {
  const projectDir = mkdtempSync(join(tmpdir(), 'sa-solo-direct-proj-'))
  const projects: ProjectConfig[] = [
    { name: 'app', kind: 'local', path: projectDir, ownerRole: 'coder' },
  ]
  const roles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'Work directly in the repo.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: [],
      collaboration: 'solo',
    },
  ]
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  let seenWorkspaceDir: string | undefined
  let spawnErr = ''
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      const ctx = engine.ticketContext(card.ticketId)
      assert.ok(!('error' in ctx))
      if (!('error' in ctx)) seenWorkspaceDir = ctx.workspaceDir
      const sp = engine.spawn(card.ticketId, card.role, { prompt: 'No workers configured' })
      assert.equal(sp.ok, false)
      if (!sp.ok) spawnErr = sp.error
      const rep = await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'Direct solo change applied',
      })
      assert.equal(rep.ok, true)
    } else if (card.kind === 'followup') {
      const rep = await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'Direct solo follow-up applied',
      })
      assert.equal(rep.ok, true)
    }
  })

  const unusedAgent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'unused' },
  ])
  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': unusedAgent },
      profiles: PROFILES,
      workRoot: tempDbPath() + '.work',
    }),
    settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' },
    roles,
    projects,
  })
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 1001, body: '@superagent tweak @app directly' }))
  await hub.drain()

  assert.equal(seenWorkspaceDir, projectDir)
  assert.match(spawnErr, /no configured workers/)
  assert.equal(unusedAgent.starts.length, 0)
  assert.equal(hub.tickets()[0].phase, 'ended')
  assert.ok(github.comments.some((c) => c.body === 'Router: Direct solo change applied'))

  main.attachTicket = hub.tickets()[0].id
  hub.receive(issueComment({ commentId: 1002, body: '@superagent also adjust spacing' }))
  await hub.drain()

  assert.equal(unusedAgent.starts.length, 0)
  assert.equal(hub.tickets().length, 1)
  assert.equal(hub.tickets()[0].phase, 'ended')
  assert.ok(github.comments.some((c) => c.body === 'Router: Direct solo follow-up applied'))

  const db = new DatabaseSync(dbPath)
  const pendingCount = (
    db.prepare('SELECT COUNT(*) n FROM input WHERE assignment_id IS NULL').get() as { n: number }
  ).n
  assert.equal(pendingCount, 0)
  const soloReported = hub
    .trace(hub.tickets()[0].id)
    .entries.filter((e) => e.kind === 'role.reported' && e.data?.direct === true)
  assert.equal(soloReported.length, 2)
  assert.match(soloReported[0].assignmentId ?? '', /^A-solo-/)
})

test('solo work role can fall back to direct report(ready) after a spawned worker fails, while delegate and reviewer keep worker ready guards', async (t) => {
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      const sp = engine.spawn(card.ticketId, card.role, { prompt: 'Try worker first' })
      assert.equal(sp.ok, true)
    } else if (card.kind === 'worker_report') {
      const rep = await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'Solo role took over directly after worker 502',
      })
      assert.equal(rep.ok, true)
    }
  })
  const failingWorker = new ScriptedAgent(() => [
    { type: 'error', message: 'API Error: 502 Devin: unavailable', kind: 'environment' },
  ])
  const { hub, github } = setup(
    roleSessions,
    { 'w-coder': failingWorker, 'w-rev': failingWorker, 'w-res': failingWorker },
    { mainSession: main },
  )
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 1101, body: '@superagent fix shimmer params' }))
  await hub.drain()

  assert.equal(failingWorker.starts.length, 1)
  assert.equal(hub.tickets()[0].phase, 'ended')
  assert.ok(
    github.comments.some((c) => c.body === 'Router: Solo role took over directly after worker 502'),
  )

  // Delegate role must still be rejected if it tries to report ready before a worker succeeds.
  const main2 = new ScriptedMainSession()
  main2.routeRole = 'coder'
  let delegateErr = ''
  const delRoles: RoleConfig[] = [{ ...ROLES[0], collaboration: 'delegate' }, ROLES[1], ROLES[2]]
  const delSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      assert.equal(engine.spawn(card.ticketId, card.role, { prompt: 'Delegate task' }).ok, true)
    } else if (card.kind === 'worker_report') {
      const res = await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'Should be blocked',
      })
      assert.equal(res.ok, false)
      if (!res.ok) delegateErr = res.error
      await engine.report(card.ticketId, card.role, { status: 'failed', summary: 'Worker failed' })
    }
  })
  const { hub: hub2 } = setup(
    delSessions,
    { 'w-coder': failingWorker, 'w-rev': failingWorker, 'w-res': failingWorker },
    { mainSession: main2, roles: delRoles },
  )
  t.after(() => hub2.close())

  hub2.receive(issueComment({ commentId: 1102, body: '@superagent delegate task' }))
  await hub2.drain()
  assert.match(delegateErr, /before a worker reports ready/)
})

test('PiRoleSessions binds solo role cwd to local project workspace, runs write/edit/bash tools, and blocks write/edit for delegate or reviewer roles', async (t) => {
  const projectDir = mkdtempSync(join(tmpdir(), 'sa-pi-solo-cwd-'))
  writeFileSync(join(projectDir, 'target.txt'), 'before\n')

  const toolCallsSeen: string[] = []
  let callIdx = 0
  const srv = createServer(async (req, res) => {
    let raw = ''
    for await (const chunk of req) raw += chunk
    const body = JSON.parse(raw || '{}')
    const idx = ++callIdx
    res.writeHead(200, { 'content-type': 'text/event-stream', connection: 'close' })
    const emitTool = (id: string, name: string, args: unknown) => {
      res.write(
        `data: ${JSON.stringify({
          id: `c-${idx}`,
          object: 'chat.completion.chunk',
          created: 1,
          model: body.model,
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
        })}\n\n`,
      )
      res.write(
        `data: ${JSON.stringify({
          id: `c-${idx}`,
          object: 'chat.completion.chunk',
          created: 1,
          model: body.model,
          choices: [{ index: 0, delta: {}, finish_reason: 'tool_calls' }],
        })}\n\n`,
      )
      res.end('data: [DONE]\n\n')
    }
    const emitStop = (content: string) => {
      res.write(
        `data: ${JSON.stringify({
          id: `c-${idx}`,
          object: 'chat.completion.chunk',
          created: 1,
          model: body.model,
          choices: [{ index: 0, delta: { role: 'assistant', content }, finish_reason: null }],
        })}\n\n`,
      )
      res.write(
        `data: ${JSON.stringify({
          id: `c-${idx}`,
          object: 'chat.completion.chunk',
          created: 1,
          model: body.model,
          choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
        })}\n\n`,
      )
      res.end('data: [DONE]\n\n')
    }

    const lastMsg = body.messages?.[body.messages.length - 1]
    if (lastMsg?.role === 'tool')
      toolCallsSeen.push(`${lastMsg.name}:${String(lastMsg.content).slice(0, 120)}`)

    if (idx === 1) {
      emitTool('call_edit', 'edit', {
        path: 'target.txt',
        edits: [{ oldText: 'before', newText: 'after' }],
      })
      return
    }
    if (idx === 2) {
      emitTool('call_rep', 'report', {
        status: 'ready',
        summary: 'Solo edited target.txt directly',
      })
      return
    }
    if (idx === 3) {
      emitStop('Solo finished.')
      return
    }
    if (idx === 4) {
      emitTool('call_rev_write', 'write', { path: 'should-block.txt', content: 'nope' })
      return
    }
    emitStop('Blocked as expected.')
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => {
    srv.closeAllConnections?.()
    return new Promise<void>((r) => srv.close(() => r()))
  })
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

  const roles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'Solo coder.',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
      workers: [],
      collaboration: 'solo',
    },
    {
      name: 'reviewer',
      prompt: 'Read-only reviewer.',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
      workers: ['w-rev'],
      collaboration: 'solo',
    },
  ]
  const projects: ProjectConfig[] = [
    { name: 'app', kind: 'local', path: projectDir, ownerRole: 'coder' },
  ]
  const dir = mkdtempSync(join(tmpdir(), 'sa-pi-solo-session-'))
  const roleSessions = new PiRoleSessions({
    dir,
    roles,
    models,
    cwd: dir,
    workRoot: dir,
    reviewRole: 'reviewer',
    settings: { retry: { enabled: false } },
  })
  await roleSessions.open()

  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const unused = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'unused' }])
  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: main,
    roleSessions,
    executor: new Runner({ agents: { 'w-rev': unused }, profiles: PROFILES, workRoot: dir }),
    settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' },
    roles,
    projects,
  })
  t.after(() => hub.close())

  // 1) Solo coder edits target.txt directly inside projectDir and reports ready.
  hub.receive(issueComment({ commentId: 1201, body: '@superagent edit target.txt in @app' }))
  const deadline = Date.now() + 5000
  while (Date.now() < deadline && hub.tickets()[0]?.phase !== 'ended') {
    await hub.drain()
    await new Promise((r) => setTimeout(r, 25))
  }
  await hub.drain()
  assert.equal(hub.tickets()[0].phase, 'ended')
  assert.equal(readFileSync(join(projectDir, 'target.txt'), 'utf8'), 'after\n')
  assert.ok(github.comments.some((c) => c.body === 'Router: Solo edited target.txt directly'))

  // 2) Reviewer role (even though collaboration === 'solo') is still blocked from direct write/edit tools.
  main.routeRole = 'reviewer'
  hub.receive(issueComment({ commentId: 1202, body: '@superagent @role:reviewer review @app' }))
  const deadline2 = Date.now() + 5000
  while (
    Date.now() < deadline2 &&
    !toolCallsSeen.some((s) => s.includes('Only solo work roles may edit files directly'))
  ) {
    await hub.drain()
    await new Promise((r) => setTimeout(r, 25))
  }
  assert.ok(
    toolCallsSeen.some((s) => s.includes('Only solo work roles may edit files directly')),
    `expected reviewer write block, saw: ${JSON.stringify(toolCallsSeen)}`,
  )
  assert.equal(existsSync(join(dir, 'should-block.txt')), false)
  assert.equal(existsSync(join(projectDir, 'should-block.txt')), false)
  assert.match(rolePrompt(roles[0]), /work directly in the ticket workspace/)
  assert.match(rolePrompt(roles[1], { isReviewer: true }), /You have no workspace of your own/)
})

test('E4 Lead-First: role answers worker waiting via steer, enforces maxLeadAnswers, supports leadFirstAnswer=false, and falls back on role silence', async () => {
  // 1) Lead-First enabled (default on delegate): role steers worker on waiting without interrupting the person.
  let workerTurn = 0
  const wCoder1 = new ScriptedAgent(() => {
    workerTurn++
    if (workerTurn === 1) {
      return [
        { type: 'session', ref: 'sess-lead-1' },
        { type: 'report', status: 'waiting', summary: 'Should I use ESM imports?' },
        { type: 'turn_end' },
      ]
    }
    return [
      { type: 'session', ref: 'sess-lead-1' },
      { type: 'report', status: 'ready', summary: 'Implemented with ESM imports.' },
      { type: 'turn_end' },
    ]
  })
  const delegateRoles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'You are coder.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'delegate',
      maxRework: 0, // Prove lead-answer does NOT consume rework budget
    },
  ]
  const seenWaitingCards: RoleCard[] = []
  const sessions1 = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'implement feature' })
    } else if (card.kind === 'worker_report' && card.status === 'waiting') {
      seenWaitingCards.push(card)
      const res = engine.steer(card.ticketId, card.role, {
        assignmentId: card.assignmentId,
        text: 'Yes, use ESM.',
      })
      assert.equal(res.ok, true)
    } else if (card.kind === 'worker_report' && card.status === 'ready') {
      await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'All done.' })
    }
  })
  const { hub: hub1, github: gh1 } = setup(
    sessions1,
    { 'w-coder': wCoder1 },
    { roles: delegateRoles, settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' } },
  )
  hub1.receive(issueComment({ commentId: 4001, body: '@superagent build feature' }))
  await hub1.drain()
  const t1 = hub1.tickets()[0]
  assert.equal(t1.phase, 'ended')
  assert.equal(seenWaitingCards.length, 1)
  assert.deepEqual(
    seenWaitingCards[0].kind === 'worker_report' ? seenWaitingCards[0].workerWaiting : undefined,
    { attempt: 1, maxAttempts: 2 },
  )
  assert.ok(hub1.trace(t1.id).entries.some((e) => e.kind === 'role.lead_answered'))
  assert.ok(!gh1.comments.some((c) => c.body.includes('Should I use ESM')))
  await hub1.close()

  // 2) Budget exhausted (maxLeadAnswers: 1): 1st waiting steered, 2nd waiting directly escalates to person/answer.
  let turn2 = 0
  const wCoder2 = new ScriptedAgent(() => {
    turn2++
    return [
      { type: 'session', ref: 'sess-lead-2' },
      { type: 'report', status: 'waiting', summary: `Question #${turn2}` },
      { type: 'turn_end' },
    ]
  })
  const cappedRoles: RoleConfig[] = [{ ...delegateRoles[0], maxLeadAnswers: 1 }]
  let waitingCardsSeen2 = 0
  const sessions2 = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'implement feature' })
    } else if (card.kind === 'worker_report' && card.status === 'waiting') {
      waitingCardsSeen2++
      engine.steer(card.ticketId, card.role, { assignmentId: card.assignmentId, text: 'Answer #1' })
    }
  })
  const { hub: hub2, github: gh2 } = setup(
    sessions2,
    { 'w-coder': wCoder2 },
    { roles: cappedRoles, settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' } },
  )
  hub2.receive(issueComment({ commentId: 4002, body: '@superagent build capped feature' }))
  await hub2.drain()
  const t2 = hub2.tickets()[0]
  assert.equal(waitingCardsSeen2, 1)
  assert.equal(t2.phase, 'person/answer')
  assert.ok(
    hub2
      .trace(t2.id)
      .entries.some(
        (e) => e.kind === 'role.waiting_escalated' && e.data?.reason === 'max_lead_answers',
      ),
  )
  assert.ok(gh2.comments.some((c) => c.body.includes('Question #2')))
  await hub2.close()

  // 3) leadFirstAnswer: false bypasses role and goes straight to person/answer.
  const wCoder3 = new ScriptedAgent(() => [
    { type: 'session', ref: 'sess-lead-3' },
    { type: 'report', status: 'waiting', summary: 'Need product decision' },
    { type: 'turn_end' },
  ])
  const disabledRoles: RoleConfig[] = [{ ...delegateRoles[0], leadFirstAnswer: false }]
  let waitingCardsSeen3 = 0
  const sessions3 = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'implement feature' })
    } else if (card.kind === 'worker_report' && card.status === 'waiting') {
      waitingCardsSeen3++
    }
  })
  const { hub: hub3, github: gh3 } = setup(
    sessions3,
    { 'w-coder': wCoder3 },
    { roles: disabledRoles, settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' } },
  )
  hub3.receive(issueComment({ commentId: 4003, body: '@superagent build disabled lead-first' }))
  await hub3.drain()
  const t3 = hub3.tickets()[0]
  assert.equal(waitingCardsSeen3, 0)
  assert.equal(t3.phase, 'person/answer')
  assert.ok(
    hub3
      .trace(t3.id)
      .entries.some(
        (e) => e.kind === 'role.waiting_escalated' && e.data?.reason === 'lead_first_disabled',
      ),
  )
  assert.ok(gh3.comments.some((c) => c.body.includes('Need product decision')))
  await hub3.close()

  // 4) Role silence on worker_report(waiting) triggers Rule #46 sessionEnded fallback to person/answer.
  const wCoder4 = new ScriptedAgent(() => [
    { type: 'session', ref: 'sess-lead-4' },
    { type: 'report', status: 'waiting', summary: 'Silent role question' },
    { type: 'turn_end' },
  ])
  let pendingSilentCard: RoleCard | undefined
  let capturedEngine4!: RoleEngine
  const sessions4 = new ScriptedRoleSessions(async (engine, card) => {
    capturedEngine4 = engine
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'implement feature' })
    } else if (card.kind === 'worker_report' && card.status === 'waiting') {
      engine.sessionStarted?.(card.ticketId, card.role, card)
      pendingSilentCard = card
    }
  })
  const { hub: hub4, github: gh4 } = setup(
    sessions4,
    { 'w-coder': wCoder4 },
    { roles: delegateRoles, settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' } },
  )
  hub4.receive(issueComment({ commentId: 4004, body: '@superagent silent waiting role' }))
  await hub4.drain()
  assert.ok(pendingSilentCard)
  // Role stays silent (neither steers nor reports) and ends turn after role_card effect completes.
  capturedEngine4.sessionEnded?.(
    pendingSilentCard.ticketId,
    pendingSilentCard.role,
    pendingSilentCard,
  )
  await hub4.drain()
  const t4 = hub4.tickets()[0]
  assert.equal(t4.phase, 'person/answer')
  assert.ok(
    hub4
      .trace(t4.id)
      .entries.some((e) => e.kind === 'role.waiting_escalated' && e.data?.reason === 'no_report'),
  )
  assert.ok(gh4.comments.some((c) => c.body.includes('Silent role question')))
  await hub4.close()

  // 5) validateRoles rejects invalid leadFirstAnswer / maxLeadAnswers.
  assert.throws(
    () =>
      validateRoles(
        [{ ...delegateRoles[0], leadFirstAnswer: 'yes' as unknown as boolean }],
        DEFAULT_SETTINGS,
        PROFILES,
      ),
    /leadFirstAnswer must be a boolean/,
  )
  assert.throws(
    () => validateRoles([{ ...delegateRoles[0], maxLeadAnswers: -1 }], DEFAULT_SETTINGS, PROFILES),
    /maxLeadAnswers must be a non-negative integer/,
  )
  assert.match(rolePrompt(delegateRoles[0]), /workerWaiting/)
})

test('E5 Prompt Cache: orchestratorPromptSections and rolePromptSections keep stable prefix order and bytes invariant across dynamic state', () => {
  const orchA = orchestratorPromptSections({
    activeSummary: 'Open tickets: 1',
    decisionsSummary: '- [decided] auth: use oauth',
  })
  const orchB = orchestratorPromptSections({
    activeSummary: 'Open tickets: 99',
    decisionsSummary: '- [wont_do] legacy: drop it',
  })
  assert.deepEqual(
    orchA.stable.map((s) => s.id),
    ['base', 'persona', 'platform'],
  )
  assert.deepEqual(orchA.stable, orchB.stable)
  assert.notDeepEqual(orchA.adaptive, orchB.adaptive)

  const role = ROLES[0]
  const roleA = rolePromptSections(role, {
    stepsSummary: 'Phase: working',
    decisionsSummary: '- [decided] ts: strict',
  })
  const roleB = rolePromptSections(role, {
    stepsSummary: 'Phase: ended',
    decisionsSummary: '- [decided] ts: strict\n- [decided] test: node',
  })
  assert.deepEqual(
    roleA.stable.map((s) => s.id),
    ['base', 'persona', 'skills', 'platform'],
  )
  assert.deepEqual(roleA.stable, roleB.stable)
  assert.notDeepEqual(roleA.adaptive, roleB.adaptive)
})

test('reopened ended role ticket stays working during async followup and does not swallow sessionFailed', async (t) => {
  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const main = new ScriptedMainSession()
  const delegateRoles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'You are coder.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'delegate',
      maxRework: 1,
    },
  ]
  let capturedEngine!: RoleEngine
  let followupCard: RoleCard | undefined
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    capturedEngine = engine
    if (card.kind === 'dispatch') {
      engine.sessionStarted?.(card.ticketId, card.role, card)
      engine.spawn(card.ticketId, card.role, { prompt: 'initial task' })
      engine.sessionEnded?.(card.ticketId, card.role, card)
    } else if (card.kind === 'worker_report') {
      engine.sessionStarted?.(card.ticketId, card.role, card)
      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'Initial work done',
      })
      engine.sessionEnded?.(card.ticketId, card.role, card)
    } else if (card.kind === 'followup') {
      // Simulate PiRoleSessions.submitCard: mark session active and return before LLM calls spawn/steer.
      followupCard = card
      engine.sessionStarted?.(card.ticketId, card.role, card)
    }
  })
  const wCoder = new ScriptedAgent(() => [
    { type: 'session', ref: 'sess-reopen-1' },
    { type: 'report', status: 'ready', summary: 'done' },
    { type: 'turn_end' },
  ])
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': wCoder },
      profiles: PROFILES,
      workRoot: dbPath + '.work',
    }),
    settings: { ...SETTINGS, review: undefined },
    roles: delegateRoles,
    timing: { relayWaitMs: 0 },
  })
  t.after(async () => {
    await hub.close()
  })

  // 1) Initial ticket completes and ends, leaving role_final_report:<id> in hub_state.
  hub.receive(
    issueComment({ issue: 5001, commentId: 5001, body: '@superagent parameterize shimmer' }),
  )
  await hub.drain()
  const ticketId = hub.tickets()[0].id
  assert.equal(hub.ticket(ticketId)?.phase, 'ended')

  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  assert.ok(
    db.prepare('SELECT value FROM hub_state WHERE key = ?').get(`role_final_report:${ticketId}`),
  )

  // 2) Attach a follow-up message to the ended ticket; role_card effect completes while role session is still reasoning.
  main.attachTicket = ticketId
  hub.receive(
    issueComment({
      issue: 5002,
      commentId: 5002,
      body: '@superagent slow down main session shimmer',
    }),
  )
  await hub.drain()

  assert.ok(followupCard)
  const followupEff = db
    .prepare(
      "SELECT done FROM effect WHERE kind = 'role_card' AND json_extract(payload, '$.ticketId') = ? AND json_extract(payload, '$.kind') = 'followup' ORDER BY id DESC LIMIT 1",
    )
    .get(ticketId) as { done: number } | undefined
  assert.equal(followupEff?.done, 1)
  assert.equal(
    db.prepare('SELECT value FROM hub_state WHERE key = ?').get(`role_final_report:${ticketId}`),
    undefined,
  )
  assert.equal(hub.ticket(ticketId)?.phase, 'working')

  // 3) If the reopened role session fails before spawning a worker, stale role_final_report must not swallow the failure.
  capturedEngine.sessionFailed?.(ticketId, 'coder', {
    card: followupCard!,
    reason: 'timeout',
    detail: 'llm timeout',
  })
  await hub.drain()
  assert.equal(hub.ticket(ticketId)?.phase, 'person/failed')
})

test('role report clears role_session_active immediately, followup/reopen clear role_final_report, and active session beats stale report in phaseOf', async (t) => {
  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const main = new ScriptedMainSession()
  const soloRoles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'You are coder.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'solo',
      maxRework: 1,
    },
  ]
  let capturedEngine!: RoleEngine
  let followupCount = 0
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    capturedEngine = engine
    if (card.kind === 'dispatch') {
      engine.sessionStarted?.(card.ticketId, card.role, card)
      // Report waiting without calling sessionEnded yet — phase must immediately become person/answer.
      const rep = await engine.report(card.ticketId, card.role, {
        status: 'waiting',
        summary: 'Need clarification',
      })
      assert.equal(rep.ok, true)
    } else if (card.kind === 'followup') {
      followupCount++
      engine.sessionStarted?.(card.ticketId, card.role, card)
      if (followupCount === 2) {
        const rep = await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Finished',
        })
        assert.equal(rep.ok, true)
        engine.sessionEnded?.(card.ticketId, card.role, card)
      }
    }
  })
  const wCoder = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'done' },
    { type: 'turn_end' },
  ])
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': wCoder },
      profiles: PROFILES,
      workRoot: dbPath + '.work',
    }),
    settings: { ...SETTINGS, review: undefined },
    roles: soloRoles,
    timing: { relayWaitMs: 0 },
  })
  t.after(async () => {
    await hub.close()
  })

  // 1) Report waiting transitions immediately to person/answer even before sessionEnded.
  hub.receive(
    issueComment({ issue: 5010, commentId: 5010, body: '@superagent clarify requirement' }),
  )
  await hub.drain()
  const ticketId = hub.tickets()[0].id
  assert.equal(hub.ticket(ticketId)?.phase, 'person/answer')

  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const waitingReportRow = db
    .prepare('SELECT value FROM hub_state WHERE key = ?')
    .get(`role_final_report:${ticketId}`) as { value: string } | undefined
  assert.ok(waitingReportRow)

  // 2) Follow-up on person/answer preserves role_final_report (for handback) while active role session keeps phase at working.
  hub.receive(issueComment({ issue: 5010, commentId: 5011, body: 'Use default option A' }))
  await hub.drain()
  assert.ok(
    db.prepare('SELECT value FROM hub_state WHERE key = ?').get(`role_final_report:${ticketId}`),
  )
  assert.equal(hub.ticket(ticketId)?.phase, 'working')

  // 3) Finish the ticket (ended), then direct reopenTicket clears role_final_report so phase is idle (not person/review).
  capturedEngine.sessionEnded?.(ticketId, 'coder', {
    kind: 'followup',
    ticketId,
    role: 'coder',
    inputIds: [],
  })
  hub.receive(issueComment({ issue: 5010, commentId: 5012, body: 'Proceed and finish' }))
  await hub.drain()
  assert.equal(hub.ticket(ticketId)?.phase, 'ended')
  const soloReported = hub
    .trace(ticketId)
    .entries.filter((e) => e.kind === 'role.reported' && e.data?.direct === true)
  assert.ok(soloReported.length >= 1)
  assert.match(soloReported[0].assignmentId ?? '', /^A-solo-/)
  assert.ok(
    db.prepare('SELECT value FROM hub_state WHERE key = ?').get(`role_final_report:${ticketId}`),
  )

  assert.equal(
    reopenTicket(
      { db, now: () => Date.now() } as Ctx,
      ticketId,
      { login: 'alice', admin: true },
      'github:acme/app#5010',
    ),
    'reopened',
  )
  assert.equal(
    db.prepare('SELECT value FROM hub_state WHERE key = ?').get(`role_final_report:${ticketId}`),
    undefined,
  )
  assert.equal(hub.ticket(ticketId)?.phase, 'idle')
})

test('automated retry of a crashed worker clears a stale blocked final report instead of freezing person/blocked', async (t) => {
  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      const res = engine.spawn(card.ticketId, card.role, { prompt: 'Do the work' })
      assert.equal(res.ok, true)
    } else if (card.kind === 'worker_report') {
      assert.equal(card.status, 'blocked')
      await engine.report(card.ticketId, card.role, {
        status: 'blocked',
        summary: 'Cannot proceed without input',
      })
    }
  })
  // First start crashes transiently (auto-retry scheduled); the retried run reports blocked.
  const wCoder = new ScriptedAgent((_ctx, n) =>
    n === 1
      ? [{ type: 'error', message: 'socket hangup', kind: 'transient' }]
      : [
          { type: 'report', status: 'blocked', summary: 'Cannot proceed without input' },
          { type: 'turn_end' },
        ],
  )
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': wCoder, 'w-rev': wCoder },
      profiles: PROFILES,
      workRoot: dbPath + '.work',
    }),
    settings: { ...SETTINGS, review: undefined },
    roles: ROLES,
    timing: { relayWaitMs: 0, retryBaseMs: 0, retryMaxMs: 0 },
  })
  t.after(async () => {
    await hub.close()
  })

  hub.receive(issueComment({ body: '@superagent fix the thing' }))
  // Let the automatic retry effect fire (next_at is already due with retryBaseMs 0).
  const deadline = Date.now() + 5000
  while (Date.now() < deadline && hub.tickets()[0]?.phase !== 'person/blocked') {
    await hub.drain()
    await new Promise((r) => setTimeout(r, 25))
  }
  await hub.drain()

  const ticketId = hub.tickets()[0].id
  assert.equal(wCoder.starts.length, 2)
  assert.equal(hub.ticket(ticketId)?.phase, 'person/blocked')

  // The retry assignment is created by automation (runRetry), never through the role's spawn/steer:
  // its creation must already have dropped the stale final report, so the ticket only ever showed
  // working/queued while the retried run was in flight rather than the old blocked flag.
  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const finalReport = db
    .prepare('SELECT value FROM hub_state WHERE key = ?')
    .get(`role_final_report:${ticketId}`) as { value: string } | undefined
  const finalStatus = finalReport
    ? (
        db
          .prepare('SELECT status FROM report WHERE id = ?')
          .get(Number(JSON.parse(finalReport.value))) as { status: string } | undefined
      )?.status
    : undefined
  assert.equal(finalStatus, 'blocked', 'final report is the new blocked report, not a leftover one')
  const reportIds = db
    .prepare('SELECT id, status FROM report WHERE ticket_id = ? ORDER BY id')
    .all(ticketId) as { id: number; status: string }[]
  assert.deepEqual(
    reportIds.map((r) => r.status),
    ['blocked', 'blocked'],
  )
})

test('Role-bound local skills: validateRoles, saveRoles/loadRoles, Worker injection, and Solo prompt stable_skills', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-role-skills-'))
  const rolesPath = join(root, 'roles.yaml')
  const skillsDir = join(root, 'local')
  const tddDir = join(skillsDir, 'tdd')
  writeFileSync(join(root, 'placeholder'), '')
  const { mkdirSync } = await import('node:fs')
  mkdirSync(tddDir, { recursive: true })
  writeFileSync(
    join(tddDir, 'SKILL.md'),
    '---\nname: tdd\ndescription: Red-Green-Refactor\n---\n# TDD\nAlways write a failing test first.\n',
  )

  // 1) validateRoles trims & dedupes skills, and rejects invalid entries.
  const validated = validateRoles(
    [
      {
        name: 'coder',
        prompt: 'Code carefully.',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-opus-5-5',
        },
        workers: ['w-coder'],
        skills: [' local/tdd ', 'local/tdd'],
        collaboration: 'solo',
      },
    ],
    { ...DEFAULT_SETTINGS, defaultRole: 'coder' },
    PROFILES,
  )
  assert.deepEqual(validated[0].skills, ['local/tdd'])
  assert.throws(
    () =>
      validateRoles(
        [{ ...validated[0], skills: [''] }],
        { ...DEFAULT_SETTINGS, defaultRole: 'coder' },
        PROFILES,
      ),
    /skills must be a list of non-empty skill names/,
  )

  // 2) saveRoles / loadRoles YAML round-trip preserves skills.
  saveRoles(rolesPath, validated)
  const loaded = loadRoles(rolesPath)
  assert.deepEqual(loaded[0].skills, ['local/tdd'])

  // 3) rolePromptSections emits a budgeted on-demand catalog in stable_skills (never inlining SKILL.md body).
  const soloSections = rolePromptSections(validated[0], {
    boundSkills: [
      {
        name: 'local/tdd',
        description: 'Red-Green-Refactor',
        content: '# TDD\nAlways write a failing test first.',
      },
    ],
  })
  assert.match(soloSections.stable[2].text, /Bound skills: local\/tdd/)
  assert.match(soloSections.stable[2].text, /Red-Green-Refactor/)
  assert.match(soloSections.stable[2].text, /read_skills/)
  assert.doesNotMatch(soloSections.stable[2].text, /Always write a failing test first\./)

  // 4) Delegated worker receives role-bound local skill via AssignmentSpec.localSkillNames even when match capability differs.
  const discovered = await discoverLocalSkills([
    { path: skillsDir, bind: 'match', when: { capability: 'reviewer.readonly' } },
  ])
  const wCoder = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Implemented with TDD' },
    { type: 'turn_end' },
  ])
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      const bound = await engine.readBoundSkill?.('local/tdd')
      assert.ok(bound)
      assert.match(bound.content, /Always write a failing test first/)
      assert.equal(engine.spawn(card.ticketId, card.role, { prompt: 'Do work' }).ok, true)
    } else if (card.kind === 'worker_report') {
      await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Done' })
    }
  })

  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': wCoder },
      profiles: PROFILES,
      workRoot: dbPath + '.work',
      localSkills: discovered,
    }),
    settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' },
    roles: validated,
    promptSections: { orchestrator: orchestratorPromptSections, role: rolePromptSections },
  })
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 6001, body: '@superagent build parser' }))
  await hub.drain()

  assert.equal(wCoder.starts.length, 1)
  assert.deepEqual(
    (wCoder.starts[0].skills ?? []).map((s) => s.name),
    ['local/tdd'],
  )
  const snapshot = await hub.inspectContext(hub.tickets()[0].id)
  assert.ok(snapshot)
  const skillsSection = snapshot.stable.sections.find((s) => s.id === 'skills')
  assert.ok(skillsSection)
  assert.match(skillsSection.text, /Bound skills: local\/tdd/)
  assert.match(skillsSection.text, /Red-Green-Refactor/)
  assert.match(skillsSection.text, /read_skills/)
  assert.doesNotMatch(skillsSection.text, /Always write a failing test first\./)
})

test('role report rejects all statuses while an active work assignment has not yet reported, including after reopen, then allows reporting once worker reports', async (t) => {
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const rejectedInitial: string[] = []
  const rejectedReopened: string[] = []
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      assert.equal(engine.spawn(card.ticketId, card.role, { prompt: 'First pass' }).ok, true)
      for (const status of ['blocked', 'failed', 'waiting', 'ready', 'dropped'] as const) {
        const res = await engine.report(card.ticketId, card.role, { status, summary: '占位' })
        assert.equal(res.ok, false)
        if (!res.ok) rejectedInitial.push(`${status}:${res.error}`)
      }
    } else if (card.kind === 'followup') {
      assert.equal(engine.spawn(card.ticketId, card.role, { prompt: 'Follow-up pass' }).ok, true)
      // Even though an earlier ended assignment already reported ready, the new pending work assignment blocks reporting.
      for (const status of ['blocked', 'failed', 'waiting', 'ready', 'dropped'] as const) {
        const res = await engine.report(card.ticketId, card.role, { status, summary: '占位' })
        assert.equal(res.ok, false)
        if (!res.ok) rejectedReopened.push(`${status}:${res.error}`)
      }
    } else if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      assert.ok(!('error' in rep))
      if (!('error' in rep)) {
        const res = await engine.report(card.ticketId, card.role, {
          status: rep.status === 'blocked' ? 'blocked' : 'ready',
          summary: rep.summary ?? 'Done',
        })
        assert.equal(res.ok, true)
      }
    }
  })

  let run = 0
  const wCoder = new ScriptedAgent(() => {
    run++
    if (run === 1)
      return [{ type: 'report', status: 'ready', summary: 'First pass done' }, { type: 'turn_end' }]
    return [
      { type: 'report', status: 'blocked', summary: 'Need clarification on follow-up' },
      { type: 'turn_end' },
    ]
  })
  const { hub } = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wCoder, 'w-res': wCoder },
    { mainSession: main, settings: { ...SETTINGS, review: undefined } },
  )
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 7101, body: '@superagent initial task' }))
  await hub.drain()
  assert.equal(rejectedInitial.length, 5)
  assert.ok(rejectedInitial.every((x) => /while a worker assignment is pending or running/.test(x)))
  const ticketId = hub.tickets()[0].id
  assert.equal(hub.ticket(ticketId)?.phase, 'ended')

  // Reopen via follow-up and verify the new pending assignment still rejects all statuses (including ready/blocked).
  main.attachTicket = ticketId
  hub.receive(issueComment({ commentId: 7102, body: '@superagent follow up task' }))
  await hub.drain()
  assert.equal(rejectedReopened.length, 5)
  assert.ok(
    rejectedReopened.every((x) => /while a worker assignment is pending or running/.test(x)),
  )
  assert.equal(hub.ticket(ticketId)?.phase, 'person/blocked')
})

test('work-mode rolePromptSections exposes plan mutation tools and adopt-plan guidance', () => {
  const sections = rolePromptSections(ROLES[0], { mode: 'work' })
  const persona = sections.stable.find((s) => s.id === 'persona')?.text ?? ''
  const platform = sections.stable.find((s) => s.id === 'platform')?.text ?? ''
  const combined = rolePrompt(ROLES[0])

  for (const tool of [
    'create_plan',
    'update_plan',
    'set_plan_steps',
    'patch_plan_step',
    'submit_plan',
  ]) {
    assert.match(
      platform,
      new RegExp(`\\b${tool}\\b`),
      `work-mode platform section must list ${tool}`,
    )
  }
  assert.match(persona, /PLAN LIBRARY \(ADOPTING PLANS IN WORK MODE\)/)
  assert.match(persona, /cannot execute a plan/)
  assert.match(persona, /cannot create or save a plan/)
  assert.match(combined, /drafting/)

  // Plan mode retains its own strict read-only guidance without duplicating work-mode adoption copy.
  const planSections = rolePromptSections(ROLES[0], { mode: 'plan' })
  const planPersona = planSections.stable.find((s) => s.id === 'persona')?.text ?? ''
  assert.match(planPersona, /PLAN MODE \(STRICT READ-ONLY\)/)
  assert.doesNotMatch(planPersona, /ADOPTING PLANS IN WORK MODE/)
})

test('work-mode role create_plan/update_plan/submit_plan: binds planningTicketId without ticket.plan_id, resolves single drafting plan, blocks non-drafting mutations, and promotes submitted plan to live planCard once', async (t) => {
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let workTicketId = ''
  let createdPlanId = 0
  let createdSlug = ''
  let nonDraftingUpdateErr = ''
  let nonDraftingStepsErr = ''
  let nonDraftingPatchErr = ''
  let nonDraftingSubmitErr = ''

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      workTicketId = card.ticketId
      const created = engine.createPlan!(card.ticketId, card.role, {
        title: 'Work Adopted Plan',
        slug: 'work-adopted-plan',
        summary: 'Drafted during work ticket',
        bodyMarkdown: '# Initial body',
      })
      assert.equal(created.ok, true)
      if (created.ok) {
        createdPlanId = created.planId
        createdSlug = created.slug
      }
      // Standalone work ticket omitting planRef resolves its single drafting plan cleanly.
      const updated = engine.updatePlan!(card.ticketId, card.role, {
        bodyMarkdown: '# Updated body',
      })
      assert.equal(updated.ok, true)
      const steps = engine.setPlanSteps!(card.ticketId, card.role, {
        steps: [{ stepKey: 'S1', title: 'Implement fix', role: 'coder' }],
      })
      assert.equal(steps.ok, true)
      const submitted = engine.submitPlan!(card.ticketId, card.role)
      assert.equal(submitted.ok, true)

      // Once pending_review, all 4 mutation tools must be rejected by the drafting status gate.
      const u2 = engine.updatePlan!(card.ticketId, card.role, {
        planRef: createdSlug,
        bodyMarkdown: '# Tamper',
      })
      assert.equal(u2.ok, false)
      if (!u2.ok) nonDraftingUpdateErr = u2.error
      const s2 = engine.setPlanSteps!(card.ticketId, card.role, { planRef: createdSlug, steps: [] })
      assert.equal(s2.ok, false)
      if (!s2.ok) nonDraftingStepsErr = s2.error
      const p2 = engine.patchPlanStep!(card.ticketId, card.role, {
        planRef: createdSlug,
        action: 'remove',
        stepKey: 'S1',
      })
      assert.equal(p2.ok, false)
      if (!p2.ok) nonDraftingPatchErr = p2.error
      const sub2 = engine.submitPlan!(card.ticketId, card.role, { planRef: createdSlug })
      assert.equal(sub2.ok, false)
      if (!sub2.ok) nonDraftingSubmitErr = sub2.error

      assert.equal(
        (
          await engine.report(card.ticketId, card.role, {
            status: 'ready',
            summary: 'Saved plan for review',
          })
        ).ok,
        true,
      )
    } else if (card.kind === 'followup') {
      assert.equal(
        (
          await engine.report(card.ticketId, card.role, {
            status: 'ready',
            summary: 'Follow-up without new plan',
          })
        ).ok,
        true,
      )
    }
  })

  const wCoder = new ScriptedAgent(() => [])
  const { hub, dbPath } = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wCoder, 'w-res': wCoder },
    { mainSession: main, settings: { ...SETTINGS, review: undefined } },
  )
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 7201, body: '@superagent investigate and save plan' }))
  await hub.drain()

  assert.ok(workTicketId)
  assert.ok(createdPlanId > 0)
  assert.match(nonDraftingUpdateErr, /only drafting plans can be mutated/)
  assert.match(nonDraftingStepsErr, /only drafting plans can be mutated/)
  assert.match(nonDraftingPatchErr, /only drafting plans can be mutated/)
  assert.match(nonDraftingSubmitErr, /only drafting plans can be mutated/)

  const plan = hub.getPlan(createdPlanId)
  assert.ok(plan)
  assert.equal(plan.status, 'pending_review')
  assert.equal(plan.planningTicketId, workTicketId)
  assert.equal(plan.authorRole, 'researcher')
  assert.equal(plan.initiator, 'alice')
  assert.equal(plan.bodyMarkdown, '# Updated body')
  assert.equal(
    hub.ticket(workTicketId)?.planId,
    undefined,
    'work ticket must not write back ticket.plan_id',
  )

  const readRoleConv = () => {
    const db = new DatabaseSync(dbPath)
    try {
      return (
        db
          .prepare(
            "SELECT body FROM conversation WHERE json_extract(body, '$.ticketId') = ? ORDER BY id",
          )
          .all(workTicketId) as { body: string }[]
      )
        .map(
          (r) =>
            JSON.parse(r.body) as {
              speaker: string
              ticketId?: string
              to?: string
              taskCard?: unknown
              planCard?: { planId: number; slug: string; status: string }
              uiLinks?: Array<{ kind: string; label: string; payload: Record<string, unknown> }>
            },
        )
        .filter((i) => i.speaker === 'role')
    } finally {
      db.close()
    }
  }

  const conv1 = readRoleConv()
  const mainConv1 = conv1.filter((i) => !i.to || i.to === 'main')
  const planConv1 = conv1.filter((i) => i.to === `plan:${createdPlanId}`)
  assert.equal(mainConv1.length, 1)
  assert.equal(mainConv1[0].taskCard, undefined)
  assert.equal(mainConv1[0].planCard?.planId, createdPlanId)
  assert.equal(mainConv1[0].planCard?.slug, createdSlug)
  assert.equal(mainConv1[0].planCard?.status, 'pending_review')
  assert.equal(mainConv1[0].uiLinks, undefined)
  assert.equal(planConv1.length, 1)

  // Follow-up report without a new submit_plan must NOT repeat the consumed submitted-plan state.
  main.attachTicket = workTicketId
  hub.receive(issueComment({ commentId: 7202, body: '@superagent quick question' }))
  await hub.drain()

  const conv2 = readRoleConv()
  const mainConv2 = conv2.filter((i) => !i.to || i.to === 'main')
  assert.equal(mainConv2.length, 2)
  assert.equal(
    mainConv2[1].planCard,
    undefined,
    'consumed submitted-plan planCard must not repeat on later reports',
  )
  assert.equal(
    mainConv2[1].uiLinks,
    undefined,
    'consumed submitted-plan uiLinks must not repeat on later reports',
  )
})

test('work-mode submit_plan hands the plan to its PlanSession and ends the ticket once the role turn finishes', async (t) => {
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let workTicketId = ''
  let createdPlanId = 0
  const planCards: { kind: string; planId: number; ticketId?: string; version?: number }[] = []

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    workTicketId = card.ticketId
    const created = engine.createPlan!(card.ticketId, card.role, {
      title: 'Handed Over Plan',
      slug: 'handed-over-plan',
      summary: 'Drafted during work ticket',
      bodyMarkdown: '# Body',
    })
    assert.equal(created.ok, true)
    if (created.ok) createdPlanId = created.planId
    assert.equal(engine.submitPlan!(card.ticketId, card.role).ok, true)
    // The role may still report on this turn: `report` requires a live ticket.
    assert.equal(
      (
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Saved plan for review',
        })
      ).ok,
      true,
    )
    // The real RoleSession calls this when the turn goes idle.
    engine.sessionEnded?.(card.ticketId, card.role, card)
    assert.equal(engine.canAskStructuredQuestion?.(card.ticketId)?.allowed, true)
  })

  const planSessions = new ScriptedPlanSessions((_engine, card) => {
    planCards.push(
      card as unknown as { kind: string; planId: number; ticketId?: string; version?: number },
    )
  })

  const wCoder = new ScriptedAgent(() => [])
  const { hub } = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wCoder, 'w-res': wCoder },
    {
      mainSession: main,
      settings: { ...SETTINGS, review: undefined },
      planSessions,
    },
  )
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 7301, body: '@superagent draft and submit a plan' }))
  await hub.drain()

  assert.ok(workTicketId)
  assert.ok(createdPlanId > 0)

  // The PlanSession owns the plan's follow-ups from here on.
  const submitted = planCards.filter((c) => c.kind === 'plan_submitted')
  assert.equal(submitted.length, 1)
  assert.equal(submitted[0].planId, createdPlanId)
  assert.equal(submitted[0].ticketId, workTicketId)

  // The ticket no longer lingers in a person/* phase waiting on the Router.
  assert.equal(hub.ticket(workTicketId)?.phase, 'ended')
  assert.equal(hub.getPlan(createdPlanId)?.status, 'pending_review')
})

test('work-mode submit_plan with PlanSession rejects subsequent ask_user_question and still ends the planning ticket on sessionEnded', async (t) => {
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let workTicketId = ''
  let createdPlanId = 0

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    workTicketId = card.ticketId
    const created = engine.createPlan!(card.ticketId, card.role, {
      title: 'Handed Over Plan Guard',
      slug: 'handed-over-plan-guard',
      summary: 'Drafted during work ticket',
      bodyMarkdown: '# Body',
    })
    assert.equal(created.ok, true)
    if (created.ok) createdPlanId = created.planId
    const submitRes = engine.submitPlan!(card.ticketId, card.role)
    assert.equal(submitRes.ok, true)
    if (submitRes.ok) {
      assert.equal(submitRes.handedOverToPlanSession, true)
      assert.equal(typeof submitRes.hint, 'string')
    }
    assert.equal(engine.canAskStructuredQuestion?.(card.ticketId)?.allowed, false)
    const qRes = engine.askUserQuestion!(card.ticketId, card.role, {
      title: 'Approve?',
      context: 'x'.repeat(80),
      questions: [{ prompt: 'Go?', options: [{ key: 'y', label: 'Yes' }] }],
    })
    assert.equal(qRes.ok, false)
    if (!qRes.ok) {
      assert.match(qRes.error, /PlanSession|submit_plan|handed over/i)
    }
    assert.equal(
      (
        await engine.report(card.ticketId, card.role, {
          status: 'waiting',
          summary: 'Submitted plan for approval',
        })
      ).ok,
      true,
    )
    engine.sessionEnded?.(card.ticketId, card.role, card)
  })

  const planSessions = new ScriptedPlanSessions(() => {})
  const wCoder = new ScriptedAgent(() => [])
  const { hub } = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wCoder, 'w-res': wCoder },
    {
      mainSession: main,
      settings: { ...SETTINGS, review: undefined },
      planSessions,
    },
  )
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 7302, body: '@superagent draft plan and try asking' }))
  await hub.drain()

  assert.ok(workTicketId)
  assert.ok(createdPlanId > 0)
  assert.equal(hub.ticket(workTicketId)?.phase, 'ended')
  assert.deepEqual(hub.ticket(workTicketId)?.ended, { reason: 'plan_handed_over' })
})

test('Role read-only governance tools (read_roles, read_executors, read_projects, read_skills) and prompt guidance', async (t) => {
  // 1. Extension tool registration & prompt check in both work and plan modes
  const dummyEngine = {
    ticketContext: () => ({ error: 'unused' }),
    readReport: () => ({ error: 'unused' }),
    spawn: () => ({ ok: false, error: 'unused' }),
    steer: () => ({ ok: false, error: 'unused' }),
    report: () => ({ ok: true }),
    handback: () => ({ ok: true }),
  } as unknown as RoleEngine
  for (const mode of ['work', 'plan'] as const) {
    const ext = roleExtension(ROLES[0], `T-${mode}`, dummyEngine, { mode })
    const toolNames = (ext.tools ?? []).map((x) => x.name)
    for (const name of ['read_roles', 'read_executors', 'read_projects', 'read_skills']) {
      assert.equal(toolNames.includes(name), true, `${mode} mode must register ${name}`)
    }
    const sections = rolePromptSections(ROLES[0], { mode })
    const base = sections.stable.find((s) => s.id === 'base')?.text ?? ''
    const platform = sections.stable.find((s) => s.id === 'platform')?.text ?? ''
    assert.match(base, /Governance read-only & control-plane handoff/)
    assert.match(base, /handback\(\{ reason, deliverable/)
    for (const name of ['read_roles', 'read_executors', 'read_projects', 'read_skills']) {
      assert.match(platform, new RegExp(`\\b${name}\\b`))
    }
    assert.match(platform, /Tool Preferences \(Mandatory\)/)
    assert.match(platform, /Do not directly call `grep`\/`find`/)
  }

  // 2. Engine-level read-only queries return sanitized metadata
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let observedRoles: unknown
  let observedRoleSingle: unknown
  let observedRoleMissing: unknown
  let observedExecutors: unknown
  let observedProjects: unknown
  let observedProjectSingle: unknown
  let observedSkills: unknown

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    observedRoles = engine.readRoles?.()
    observedRoleSingle = engine.readRoles?.({ name: '@coder' })
    observedRoleMissing = engine.readRoles?.({ name: 'nonexistent' })
    observedExecutors = engine.readExecutors?.()
    observedProjects = engine.readProjects?.()
    observedProjectSingle = engine.readProjects?.({ name: '@demo' })
    observedSkills = await engine.readSkills?.()
    await engine.report(card.ticketId, card.role, {
      status: 'ready',
      summary: 'inspected governance configs',
    })
  })

  const skillDir = mkdtempSync(join(tmpdir(), 'sa-role-read-skills-'))
  const tddDir = join(skillDir, 'tdd')
  const { mkdirSync } = await import('node:fs')
  mkdirSync(tddDir, { recursive: true })
  writeFileSync(
    join(tddDir, 'SKILL.md'),
    '---\nname: tdd\ndescription: Red-green-refactor workflow\n---\nBody\n',
    'utf8',
  )
  const discovered = await discoverLocalSkills([{ path: skillDir }])

  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const projects: ProjectConfig[] = [
    {
      id: 'prj_demo',
      name: 'demo',
      kind: 'local',
      path: skillDir,
      ownerRole: 'coder',
      description: 'Demo project',
    },
  ]
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: {
        'w-coder': new ScriptedAgent(() => []),
        'w-rev': new ScriptedAgent(() => []),
        'w-res': new ScriptedAgent(() => []),
      },
      profiles: PROFILES.map((p) =>
        p.id === 'w-res'
          ? {
              ...p,
              model: 'cursor/gemini-4-neon@1m',
              effort: 'high',
              maxConcurrent: 3,
              maxCostUsd: 6.5,
              maxTurns: 30,
              env: { Z_SECRET: 'sk-never-leak-to-role', A_BASE: 'https://gw.internal' },
            }
          : p,
      ),
      workRoot: dbPath + '.work',
      localSkills: discovered,
    }),
    settings: { ...SETTINGS, review: undefined },
    roles: ROLES,
    projects,
  })
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 7301, body: '@superagent inspect governance configs' }))
  await hub.drain()

  assert.equal((observedRoles as { roles: Array<{ name: string }> }).roles.length, 3)
  const singleRole = (
    observedRoleSingle as { role: { name: string; prompt: string; workers: string[] } }
  ).role
  assert.equal(singleRole.name, 'coder')
  assert.equal(singleRole.prompt, 'You are coder.')
  assert.deepEqual(singleRole.workers, ['w-coder'])
  assert.match((observedRoleMissing as { error: string }).error, /no such role/)

  const execRes = observedExecutors as {
    profiles: Array<{
      id: string
      model?: string
      effort?: string
      maxConcurrent?: number
      maxCostUsd?: number
      maxTurns?: number
      envKeys?: string[]
    }>
    capabilityClasses: string[]
  }
  assert.deepEqual(
    execRes.profiles.map((p) => p.id),
    ['w-coder', 'w-rev', 'w-res'],
  )
  assert.deepEqual(execRes.capabilityClasses, ['coder.high', 'reviewer.readonly'])
  // A Role must be able to tell which profile runs which model/limits without reading workers.yaml.
  const resProf = execRes.profiles.find((p) => p.id === 'w-res')
  assert.equal(resProf?.model, 'cursor/gemini-4-neon@1m')
  assert.equal(resProf?.effort, 'high')
  assert.equal(resProf?.maxConcurrent, 3)
  assert.equal(resProf?.maxCostUsd, 6.5)
  assert.equal(resProf?.maxTurns, 30)
  assert.deepEqual(resProf?.envKeys, ['A_BASE', 'Z_SECRET'])
  assert.equal('env' in (resProf ?? {}), false)
  assert.ok(!JSON.stringify(execRes).includes('sk-never-leak-to-role'))
  assert.equal('model' in execRes.profiles[0], false)

  assert.equal((observedProjects as { projects: Array<{ name: string }> }).projects.length, 1)
  assert.equal(
    (observedProjectSingle as { project: { name: string; ownerRole?: string } }).project.name,
    'demo',
  )
  assert.equal(
    (observedProjectSingle as { project: { name: string; ownerRole?: string } }).project.ownerRole,
    'coder',
  )

  const skillsRes = observedSkills as {
    skills: Array<{ name: string; description?: string; path?: string }>
  }
  assert.equal(skillsRes.skills.length, 1)
  assert.ok(
    skillsRes.skills[0].name.endsWith('/tdd'),
    `expected skill name ending in /tdd, got ${skillsRes.skills[0].name}`,
  )
  assert.equal(skillsRes.skills[0].description, 'Red-green-refactor workflow')
  assert.equal(
    'path' in skillsRes.skills[0],
    false,
    'readSkills must not leak host filesystem paths',
  )
})

test('handback with deliverable keeps origin ticket live (working/handback_routing -> person/review), surfaces handbackDeliverable in evalContext, and keeps deliverable body out of trigger.text and journal', async (t) => {
  const SECRET_WORKFLOW = 'SUPER_FINALIZED_WORKFLOW_BODY_LINE_1\nSTEP_2_ALWAYS_VERIFY'
  let capturedEvalCtx: ReturnType<SessionEngine['evalContext']> | undefined
  let capturedReportCtx: ReturnType<SessionEngine['reportContext']> | undefined
  let originTicketId = ''
  let handbackReportId: number | undefined
  let ticketDuringRouting: ReturnType<ReturnType<typeof setup>['hub']['ticket']>

  const main: MainSession & { engine?: SessionEngine } = {
    bind(e) {
      this.engine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        const ctx = this.engine!.evalContext(c.triggerId)
        assert.ok(!('error' in ctx))
        if (!('error' in ctx) && ctx.handbackFrom) {
          capturedEvalCtx = ctx
          ticketDuringRouting = hub.ticket(ctx.handbackFrom)
          if (ctx.handbackReportId !== undefined) {
            capturedReportCtx = this.engine!.reportContext(ctx.handbackReportId)
          }
          this.engine!.route([
            { triggerId: c.triggerId, decision: 'ignore', note: 'handled_handoff' },
          ])
          continue
        }
        this.engine!.route([{ triggerId: c.triggerId, decision: 'accept', role: 'researcher' }])
      }
      return []
    },
    async relay() {},
  }

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    originTicketId = card.ticketId
    // Even if a role passes endTicket: true alongside a deliverable, host refuses premature close.
    const res = engine.handback(card.ticketId, card.role, {
      reason: 'Update @coder workflow to finalized spec',
      deliverable: { title: 'Coder Workflow v2', body: SECRET_WORKFLOW },
      endTicket: true,
    })
    assert.equal(res.ok, true)
    if (res.ok) handbackReportId = res.reportId
  })

  const wCoder = new ScriptedAgent(() => [])
  const { hub, dbPath } = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wCoder, 'w-res': wCoder },
    { mainSession: main, settings: { ...SETTINGS, review: undefined } },
  )
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 7302, body: '@superagent refine coder workflow' }))
  await hub.drain()

  assert.ok(originTicketId)
  assert.ok(handbackReportId && handbackReportId > 0)
  assert.equal(
    ticketDuringRouting?.phase,
    'working',
    'origin ticket must stay working while handback trigger is queued',
  )
  assert.equal(ticketDuringRouting?.statusReason, 'handback_routing')
  assert.equal(
    hub.ticket(originTicketId)?.phase,
    'person/review',
    'deliverable handback must not prematurely end the origin ticket and must fall back to person/review (never idle)',
  )

  assert.ok(capturedEvalCtx && !('error' in capturedEvalCtx))
  if (capturedEvalCtx && !('error' in capturedEvalCtx)) {
    assert.equal(capturedEvalCtx.handbackFrom, originTicketId)
    assert.equal(capturedEvalCtx.handbackReason, 'Update @coder workflow to finalized spec')
    assert.equal(capturedEvalCtx.handbackReportId, handbackReportId)
    assert.equal(capturedEvalCtx.handbackDeliverable?.title, 'Coder Workflow v2')
    assert.equal(capturedEvalCtx.handbackDeliverable?.body, SECRET_WORKFLOW)
    assert.equal(
      capturedEvalCtx.text.includes(SECRET_WORKFLOW),
      false,
      'deliverable body must never be spliced into trigger.text',
    )
  }

  assert.ok(capturedReportCtx && !('error' in capturedReportCtx))
  if (capturedReportCtx && !('error' in capturedReportCtx)) {
    assert.equal(capturedReportCtx.ticketId, originTicketId)
    assert.equal(capturedReportCtx.deliverable?.title, 'Coder Workflow v2')
    assert.equal(capturedReportCtx.deliverable?.body, SECRET_WORKFLOW)
  }

  const db = new DatabaseSync(dbPath)
  try {
    const journalRows = db
      .prepare("SELECT data FROM journal WHERE kind = 'role.handback'")
      .all() as { data: string }[]
    assert.equal(journalRows.length, 1)
    assert.equal(
      journalRows[0].data.includes(SECRET_WORKFLOW),
      false,
      'deliverable body must never be written into journal',
    )
  } finally {
    db.close()
  }
})

test('a role report that names an existing workspace file attaches open_file chips to the forwarded card', async (t) => {
  const projectRoot = mkdtempSync(join(tmpdir(), 'sa-report-file-'))
  mkdirSync(join(projectRoot, 'plans'), { recursive: true })
  writeFileSync(join(projectRoot, 'plans', 'T-1-diag.md'), '# diag\n')

  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let ticketId = ''
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    ticketId = card.ticketId
    const res = await engine.report(card.ticketId, card.role, {
      status: 'ready',
      summary: '完整诊断已落 `plans/T-1-diag.md`；另见 `plans/absent.md` 与 `nope/x.md`。',
    })
    assert.equal(res.ok, true)
  })
  const agent = new ScriptedAgent(() => [])
  const { hub, dbPath } = setup(
    roleSessions,
    { 'w-coder': agent, 'w-rev': agent, 'w-res': agent },
    {
      mainSession: main,
      settings: { ...SETTINGS, review: undefined },
      projects: [{ name: 'acme', kind: 'local', path: projectRoot }],
    },
  )
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 7301, body: '@superagent @acme 排查灵动岛展示模式' }))
  await hub.drain()
  assert.ok(ticketId)

  const db = new DatabaseSync(dbPath)
  try {
    const rows = db
      .prepare(
        "SELECT body FROM conversation WHERE json_extract(body, '$.ticketId') = ? AND json_extract(body, '$.to') = 'main' ORDER BY id",
      )
      .all(ticketId) as { body: string }[]
    const items = rows.map(
      (r) =>
        JSON.parse(r.body) as {
          speaker: string
          uiLinks?: { kind: string; label: string; payload: Record<string, unknown> }[]
        },
    )
    const roleItem = items.find((i) => i.speaker === 'role')
    assert.ok(roleItem, 'the forwarded role card must exist')
    // Only the file that actually exists under the project root becomes a chip.
    assert.equal(roleItem!.uiLinks?.length, 1)
    assert.equal(roleItem!.uiLinks![0].kind, 'open_file')
    assert.equal(roleItem!.uiLinks![0].label, 'plans/T-1-diag.md')
    assert.equal(roleItem!.uiLinks![0].payload.path, join(projectRoot, 'plans', 'T-1-diag.md'))
    assert.equal(roleItem!.uiLinks![0].payload.project, 'acme')
  } finally {
    db.close()
  }
})

test('a forwarded role reply records the person message it answers, even when two tickets interleave', async (t) => {
  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' || card.kind === 'followup') {
      await engine.report(card.ticketId, card.role, {
        status: 'waiting',
        summary: `Answered ${card.ticketId}`,
      })
    }
  })
  const wRes = new ScriptedAgent(() => [])
  const { hub, dbPath } = setup(
    roleSessions,
    { 'w-coder': wRes, 'w-rev': wRes, 'w-res': wRes },
    { mainSession: main },
  )
  t.after(() => hub.close())

  // Ticket A gets its own person message, then ticket B opens while A is waiting.
  hub.receive(issueComment({ body: '@superagent question for A', commentId: 1 }))
  await hub.drain()
  const ticketA = hub.tickets()[0].id
  // A different issue opens ticket B, so the two tickets interleave in the conversation.
  hub.receive(issueComment({ body: '@superagent question for B', commentId: 2, issue: 456 }))
  await hub.drain()
  const ticketB = hub.tickets().find((x) => x.id !== ticketA)!.id

  // A follow-up lands on ticket A after B's rows: a client scanning backwards for the nearest
  // person message lands on B's ask.
  hub.receive(issueComment({ body: '@superagent follow-up for A', commentId: 3, issue: 123 }))
  await hub.drain()

  const db = new DatabaseSync(dbPath)
  try {
    const rows = db.prepare('SELECT id, body FROM conversation ORDER BY id').all() as {
      id: number
      body: string
    }[]
    const items = rows.map((r) => ({
      id: r.id,
      ...(JSON.parse(r.body) as {
        speaker: string
        text: string
        ticketId?: string
        originMeta?: { answersTo?: { id: number; author: string; preview: string } }
      }),
    }))
    const personByText = (needle: string) =>
      items.find((i) => i.speaker === 'person' && i.text.includes(needle))!
    const askA = personByText('question for A')
    const askB = personByText('question for B')
    const followA = personByText('follow-up for A')

    const replies = items.filter(
      (i) => i.speaker === 'role' && i.ticketId === ticketA && i.text.includes('Answered'),
    )
    assert.ok(replies.length >= 2, 'ticket A must have its dispatch reply and its follow-up reply')

    // The reply to A's follow-up must point at that follow-up, never at B's ask — a client
    // scanning backwards for the nearest person message would land on B.
    const followReply = replies.at(-1)!
    assert.ok(followReply.originMeta?.answersTo, 'the forwarded reply must record what it answers')
    assert.equal(followReply.originMeta!.answersTo!.id, followA.id)
    assert.match(followReply.originMeta!.answersTo!.preview, /follow-up for A/)

    // The dispatch reply answers A's original ask, not B's.
    const dispatchReply = replies[0]
    assert.equal(dispatchReply.originMeta?.answersTo?.id, askA.id)

    // B's reply answers B's ask.
    const replyB = items.find(
      (i) => i.speaker === 'role' && i.ticketId === ticketB && i.text.includes('Answered'),
    )!
    assert.equal(replyB.originMeta?.answersTo?.id, askB.id)

    // A reply never quotes a person message that only arrives after it.
    for (const item of items.filter((i) => i.speaker === 'role' && i.originMeta?.answersTo)) {
      assert.ok(
        item.originMeta!.answersTo!.id < item.id,
        `reply ${item.id} must not quote a later message ${item.originMeta!.answersTo!.id}`,
      )
    }
  } finally {
    db.close()
  }
})

test('roleExtension ToolTask hooks record target, inputSummary, workspace stripping, unmatched afterTool fallback, and read line count', async () => {
  const workDir = '/Users/alice/work/demo-repo'
  const recorded: Array<{
    kind: 'text' | 'tool' | 'thinking'
    text: string
    meta?: Record<string, unknown>
  }> = []
  const engine = {
    ticketContext: () => ({ error: 'unused' }),
    ticketWorkspace: () => ({ localPath: workDir, shortName: 'demo-repo' }),
    readReport: () => ({ error: 'unused' }),
    spawn: () => ({ ok: false, error: 'unused' }),
    steer: () => ({ ok: false, error: 'unused' }),
    report: () => ({ ok: true }),
    handback: () => ({ ok: true }),
    activity: (
      _ticketId: string,
      _role: string,
      item: { kind: 'text' | 'tool' | 'thinking'; text: string; meta?: Record<string, unknown> },
    ) => {
      recorded.push(item)
    },
  } as unknown as RoleEngine

  const ext = roleExtension(ROLES[0], 'T-hooks', engine, { mode: 'work' })
  const toolHook = (ext.hooks ?? []).find((h) => h.task === 'pi.tool')
  assert.ok(toolHook, 'expected ToolTask hook registration')
  const handlers = toolHook.handlers as {
    beforeTool: (call: { id: string; name: string; arguments: Record<string, unknown> }) => unknown
    afterTool: (
      call: { id: string; name: string; arguments: Record<string, unknown> },
      result: {
        isError?: boolean
        output?: unknown
        diagnostics?: Array<{ severity?: string; code?: string; message?: string }>
      },
    ) => unknown
  }

  const bashCmd = `cat ${workDir}/package.json\necho start\n${'npm run check && '.repeat(12)}echo done`
  handlers.beforeTool({ id: 'c-bash-1', name: 'bash', arguments: { command: bashCmd } })
  assert.equal(recorded.length, 1)
  assert.equal(recorded[0].meta?.status, 'running')
  assert.equal(String(recorded[0].meta?.target).includes(`${workDir}/`), false)
  assert.match(String(recorded[0].meta?.inputSummary), /^cat package\.json\necho start/)
  assert.equal(String(recorded[0].meta?.inputSummary).includes(`${workDir}/`), false)

  // Post-restart unmatched afterTool (no prior beforeTool for c-bash-2) still retains target & inputSummary + multiline error output.
  const errCmd = `cat ${workDir}/src/app.ts\nexit 1`
  handlers.afterTool(
    { id: 'c-bash-2', name: 'bash', arguments: { command: errCmd } },
    { isError: true, output: `line 1 in ${workDir}/src/app.ts\nline 2 failed\nline 3 exit 1` },
  )
  assert.equal(recorded.length, 2)
  assert.equal(recorded[1].meta?.status, 'error')
  assert.equal(recorded[1].meta?.target, 'cat src/app.ts exit 1')
  assert.equal(recorded[1].meta?.inputSummary, 'cat src/app.ts\nexit 1')
  assert.equal(recorded[1].meta?.output, 'line 1 in src/app.ts\nline 2 failed\nline 3 exit 1')
  assert.match(String(recorded[1].meta?.detail), /line 1 in src\/app\.ts/)

  // Read preview collapses content to a line count.
  handlers.afterTool(
    {
      id: 'c-read-1',
      name: 'read',
      arguments: { path: `${workDir}/README.md`, offset: 5, limit: 20 },
    },
    { isError: false, output: 'a\nb\nc\nd' },
  )
  assert.equal(recorded.length, 3)
  assert.equal(recorded[2].meta?.target, 'README.md (L5+20)')
  assert.equal(recorded[2].meta?.output, '已读取 4 行')

  // Empty output array falls back to diagnostics (as returned by pi-durable harnessError).
  handlers.afterTool(
    { id: 'c-codemode-1', name: 'codemode', arguments: {} },
    {
      isError: true,
      output: [],
      diagnostics: [
        {
          severity: 'error',
          code: 'invalid_arguments',
          message: 'Validation failed for tool "codemode": code must be string',
        },
      ],
    },
  )
  assert.equal(recorded.length, 4)
  assert.equal(recorded[3].meta?.status, 'error')
  assert.match(String(recorded[3].meta?.detail), /Validation failed for tool "codemode"/)
})

test('isPoisonedRoleSessionError matches history corruption errors and ignores transient model errors', () => {
  assert.equal(
    isPoisonedRoleSessionError(
      'model_error',
      'Grammar tool call "codemode" requires argument "code" to be a string.',
    ),
    true,
  )
  assert.equal(
    isPoisonedRoleSessionError(
      'model_error',
      'grammar tool input for property "code" changed after it was closed',
    ),
    true,
  )
  assert.equal(
    isPoisonedRoleSessionError(
      'model_error',
      "An assistant message with 'tool_calls' must be followed by tool messages",
    ),
    true,
  )
  assert.equal(
    isPoisonedRoleSessionError('model_error', 'unexpected tool_use_id found in tool_result blocks'),
    true,
  )
  assert.equal(
    isPoisonedRoleSessionError('model_error', 'function_call_output missing for call_id fc_123'),
    true,
  )
  assert.equal(
    isPoisonedRoleSessionError('model_error', 'custom_tool_call_output mismatch for call_id ctc_1'),
    true,
  )

  assert.equal(isPoisonedRoleSessionError('model_error', '429 rate limit exceeded'), false)
  assert.equal(isPoisonedRoleSessionError('model_error', '503 Service Unavailable'), false)
  assert.equal(isPoisonedRoleSessionError('model_error', 'request timed out after 30s'), false)
  assert.equal(
    isPoisonedRoleSessionError(
      'timeout',
      'Grammar tool call "codemode" requires argument "code" to be a string.',
    ),
    false,
  )
  assert.equal(isPoisonedRoleSessionError('model_error', undefined), false)
})

test('runRoleCard auto-resets poisoned role sessions immediately, resets on 2nd consecutive transient model_error, and clears count on clean turn', async (t) => {
  const events: string[] = []
  let capturedEngine!: RoleEngine
  const roleSessions: RoleSessions = {
    bind(e) {
      capturedEngine = e
    },
    async reset(ticketId, roleName) {
      events.push(`reset:${roleName ?? '*'}:${ticketId}`)
    },
    async send(card) {
      events.push(`send:${card.kind}:${card.role}:${card.ticketId}`)
    },
  }
  const dbPath = tempDbPath()
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': new ScriptedAgent(() => []) },
      profiles: PROFILES,
      workRoot: tempDbPath() + '.work',
    }),
    settings: SETTINGS,
    roles: ROLES,
    timing: { relayWaitMs: 0 },
  })
  const db = new DatabaseSync(dbPath)
  t.after(async () => {
    db.close()
    await hub.close()
  })

  // Case 1: Poisoned history model_error triggers reset BEFORE next send + journals role.session_reset.
  hub.receive(
    issueComment({ issue: 901, commentId: 901, body: '@superagent fix poisoned history' }),
  )
  await hub.drain()
  const t1 = hub.tickets()[0].id
  events.length = 0
  capturedEngine.sessionFailed?.(t1, 'coder', {
    card: { kind: 'dispatch', ticketId: t1, role: 'coder' },
    reason: 'model_error',
    detail: 'Grammar tool call "codemode" requires argument "code" to be a string.',
  })
  assert.equal(hub.retryTicket(t1, { login: 'alice', admin: true }), 'retried')
  await hub.drain()
  assert.deepEqual(events, [`reset:coder:${t1}`, `send:followup:coder:${t1}`])
  const resetJournal = db
    .prepare("SELECT data FROM journal WHERE ticket_id = ? AND kind = 'role.session_reset'")
    .get(t1) as { data: string } | undefined
  assert.ok(resetJournal)
  assert.deepEqual(JSON.parse(resetJournal.data), {
    role: 'coder',
    reason: 'model_error',
    trigger: 'poisoned_history',
  })

  // Case 2: First transient 429 does NOT reset; second consecutive 429 DOES reset.
  hub.receive(
    issueComment({ issue: 902, commentId: 902, body: '@superagent transient then reset' }),
  )
  await hub.drain()
  const t2 = hub.tickets().find((x) => x.id !== t1)!.id
  events.length = 0
  capturedEngine.sessionFailed?.(t2, 'coder', {
    card: { kind: 'dispatch', ticketId: t2, role: 'coder' },
    reason: 'model_error',
    detail: '429 rate limit exceeded',
  })
  assert.equal(hub.retryTicket(t2, { login: 'alice', admin: true }), 'retried')
  await hub.drain()
  assert.deepEqual(events, [`send:followup:coder:${t2}`])

  events.length = 0
  capturedEngine.sessionFailed?.(t2, 'coder', {
    card: { kind: 'followup', ticketId: t2, role: 'coder', inputIds: [] },
    reason: 'model_error',
    detail: '429 rate limit exceeded',
  })
  assert.equal(hub.retryTicket(t2, { login: 'alice', admin: true }), 'retried')
  await hub.drain()
  assert.deepEqual(events, [`reset:coder:${t2}`, `send:followup:coder:${t2}`])
  const resetJournal2 = db
    .prepare("SELECT data FROM journal WHERE ticket_id = ? AND kind = 'role.session_reset'")
    .get(t2) as { data: string } | undefined
  assert.ok(resetJournal2)
  assert.deepEqual(JSON.parse(resetJournal2.data), {
    role: 'coder',
    reason: 'model_error',
    trigger: 'consecutive_model_errors',
  })

  // Case 3: Clean sessionEnded clears the error counter so a later single transient 429 does not reset.
  hub.receive(
    issueComment({ issue: 903, commentId: 903, body: '@superagent clean turn resets counter' }),
  )
  await hub.drain()
  const t3 = hub.tickets().find((x) => x.id !== t1 && x.id !== t2)!.id
  events.length = 0
  capturedEngine.sessionFailed?.(t3, 'coder', {
    card: { kind: 'dispatch', ticketId: t3, role: 'coder' },
    reason: 'model_error',
    detail: '429 rate limit exceeded',
  })
  capturedEngine.sessionEnded?.(t3, 'coder', { kind: 'dispatch', ticketId: t3, role: 'coder' })
  assert.equal(hub.retryTicket(t3, { login: 'alice', admin: true }), 'retried')
  await hub.drain()
  assert.deepEqual(events, [`send:followup:coder:${t3}`])
  events.length = 0
  capturedEngine.sessionFailed?.(t3, 'coder', {
    card: { kind: 'followup', ticketId: t3, role: 'coder', inputIds: [] },
    reason: 'model_error',
    detail: '429 rate limit exceeded',
  })
  assert.equal(hub.retryTicket(t3, { login: 'alice', admin: true }), 'retried')
  await hub.drain()
  assert.deepEqual(events, [`send:followup:coder:${t3}`])
})

test('PiRoleSessions.reset deletes the session.sqlite dir and opens a fresh session on the next card', async (t) => {
  const seenBodies: string[] = []
  let reqCount = 0
  const srv = createServer(async (req, res) => {
    const chunks: Buffer[] = []
    for await (const ch of req) chunks.push(ch as Buffer)
    const body = Buffer.concat(chunks).toString('utf8')
    seenBodies.push(body)
    reqCount += 1
    res.writeHead(200, { 'content-type': 'text/event-stream', connection: 'close' })
    res.write(
      `data: ${JSON.stringify({
        id: `c${reqCount}`,
        object: 'chat.completion.chunk',
        created: 1,
        model: 'm1',
        choices: [
          {
            index: 0,
            delta: { role: 'assistant', content: `reply-${reqCount}` },
            finish_reason: null,
          },
        ],
      })}\n\n`,
    )
    res.write(
      `data: ${JSON.stringify({
        id: `c${reqCount}`,
        object: 'chat.completion.chunk',
        created: 1,
        model: 'm1',
        choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
      })}\n\n`,
    )
    res.end('data: [DONE]\n\n')
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => {
    srv.closeAllConnections?.()
    return new Promise<void>((r) => srv.close(() => r()))
  })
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

  const dir = mkdtempSync(join(tmpdir(), 'sa-role-pi-reset-'))
  const roles: RoleConfig[] = [
    {
      ...ROLES[0],
      collaboration: 'solo',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
    },
  ]
  const idlePromises: Array<{ resolve: () => void; reject: (err: Error) => void }> = []
  let endedCount = 0
  const roleSessions = new PiRoleSessions({
    dir,
    roles,
    models,
    cwd: dir,
    settings: { retry: { enabled: false } },
  })
  roleSessions.bind({
    ticketContext: () => ({ error: 'unused' }),
    readReport: () => ({ error: 'unused' }),
    spawn: () => ({ ok: false, error: 'unused' }),
    steer: () => ({ ok: false, error: 'unused' }),
    report: () => ({ ok: true }),
    handback: () => ({ ok: true }),
    sessionFailed: (_tid: string, _role: string, args: { reason: string; detail?: string }) => {
      idlePromises
        .shift()
        ?.reject(new Error(`unexpected sessionFailed: ${args.reason}: ${args.detail ?? ''}`))
    },
    sessionEnded: () => {
      endedCount += 1
      idlePromises.shift()?.resolve()
    },
  } as unknown as RoleEngine)
  await roleSessions.open()
  t.after(async () => {
    await roleSessions.close()
  })

  const waitEnded = () =>
    new Promise<void>((resolve, reject) => idlePromises.push({ resolve, reject }))
  const sessionDir = join(dir, 'coder-T-reset')

  const done1 = waitEnded()
  await roleSessions.send({ kind: 'dispatch', ticketId: 'T-reset', role: 'coder' })
  await done1
  assert.equal(endedCount, 1)
  assert.equal(existsSync(join(sessionDir, 'session.sqlite')), true)

  await roleSessions.reset('T-reset', 'coder')
  assert.equal(existsSync(sessionDir), false)

  const done2 = waitEnded()
  await roleSessions.send({ kind: 'followup', ticketId: 'T-reset', role: 'coder', inputIds: [1] })
  await done2
  assert.equal(endedCount, 2)
  assert.equal(existsSync(join(sessionDir, 'session.sqlite')), true)
  // Fresh session does not replay reply-1 from the deleted session history.
  assert.equal(seenBodies[1].includes('reply-1'), false)
})

test('role-owned quota wait emits taskCard conversation notice with retryAt and fresh retry resets role session', async (t) => {
  const now = 1_750_100_000_000
  const retryAt = now + 30 * 60_000
  const retryAtIso = new Date(retryAt).toISOString()
  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const resetCalls: { ticketId: string; role: string }[] = []
  let spawnedCount = 0
  const roleSessions: RoleSessions = Object.assign(
    new ScriptedRoleSessions(async (engine, card) => {
      if (card.kind === 'dispatch' && spawnedCount === 0) {
        spawnedCount++
        const res = engine.spawn(card.ticketId, card.role, { prompt: 'Build feature' })
        assert.equal(res.ok, true)
      } else if (card.kind === 'followup') {
        spawnedCount++
        const res = engine.spawn(card.ticketId, card.role, { prompt: 'Build feature (retry)' })
        assert.equal(res.ok, true)
      } else if (card.kind === 'worker_report' && card.status === 'ready') {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Retried cleanly',
        })
      }
    }),
    {
      reset: async (ticketId: string, role: string) => {
        resetCalls.push({ ticketId, role })
      },
    },
  )
  const wCoder = new ScriptedAgent(() => [
    { type: 'text', text: 'working' },
    { type: 'error', message: 'rate limit reached', kind: 'quota', retryAt },
  ])
  const wRes = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Completed on fallback worker' },
    { type: 'turn_end' },
  ])
  const hub = openHub({
    dbPath,
    now: () => now,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': wCoder, 'w-rev': wCoder, 'w-res': wRes },
      profiles: PROFILES,
      workRoot: dbPath + '.work',
    }),
    settings: { ...SETTINGS, review: undefined },
    roles: ROLES,
    timing: { relayWaitMs: 0 },
  })
  t.after(async () => {
    await hub.close()
  })

  hub.receive(issueComment({ issue: 6101, commentId: 6101, body: '@superagent build feature' }))
  await hub.drain()
  const ticketId = hub.tickets()[0].id

  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const conv = readConversationPage(db, { limit: 50 }).items
  const quotaCard = conv.find(
    (item) =>
      item.ticketId === ticketId &&
      item.taskCard?.event === 'waiting' &&
      item.text.includes(retryAtIso),
  )
  assert.ok(quotaCard, `expected waiting taskCard with ${retryAtIso} in conversation`)
  const scheduled = hub
    .trace(ticketId)
    .entries.find((e) => e.kind === 'retry.scheduled' && e.data?.failure === 'quota')
  assert.equal(scheduled?.data?.notified, true)

  // Manual fresh retry with profile override resets the role session and runs spawned worker on w-res.
  assert.equal(
    hub.retryTicket(ticketId, { login: 'alice', admin: true }, { fresh: true, profile: 'w-res' }),
    'retried',
  )
  await hub.drain()
  assert.deepEqual(resetCalls, [{ ticketId, role: 'coder' }])
  assert.equal(wRes.starts.length, 1)
  assert.equal(hub.ticket(ticketId)?.phase, 'ended')
})

test('role-owned ticket --profile switch resets role session without --fresh and clears stale override if no worker launches', async (t) => {
  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  const resetCalls: { ticketId: string; role: string }[] = []
  const roleSessions: RoleSessions = Object.assign(
    new ScriptedRoleSessions(async (engine, card) => {
      if (card.role !== 'coder') return
      if (card.kind === 'dispatch') {
        const res = engine.spawn(card.ticketId, card.role, { prompt: 'Run first attempt' })
        assert.equal(res.ok, true)
        return
      }
      // Manual retry followup resolves directly without spawning a worker.
      if (card.kind === 'followup') {
        await engine.report(card.ticketId, card.role, {
          status: 'waiting',
          summary: 'Need clarification before relaunching',
        })
      }
    }),
    {
      reset: async (ticketId: string, role: string) => {
        resetCalls.push({ ticketId, role })
      },
    },
  )
  const wCoder = new ScriptedAgent(() => [
    { type: 'error', message: 'env error', kind: 'environment' },
  ])
  const wRes = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Fallback worker completed' },
    { type: 'turn_end' },
  ])
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': wCoder, 'w-rev': wCoder, 'w-res': wRes },
      profiles: PROFILES,
      workRoot: dbPath + '.work',
    }),
    settings: { ...SETTINGS, review: undefined },
    roles: ROLES,
    timing: { relayWaitMs: 0 },
  })
  t.after(async () => {
    await hub.close()
  })

  hub.receive(issueComment({ issue: 6102, commentId: 6102, body: '@superagent check profile' }))
  await hub.drain()
  const ticketId = hub.tickets()[0].id

  // Switching --profile without --fresh must still reset the role session.
  assert.equal(
    hub.retryTicket(ticketId, { login: 'alice', admin: true }, { profile: 'w-res' }),
    'retried',
  )
  await hub.drain()
  assert.deepEqual(resetCalls, [{ ticketId, role: 'coder' }])
  assert.equal(wRes.starts.length, 0)

  // Because the role turn finished without launching a worker, ticket_profile_override must be cleared.
  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const stale = db
    .prepare('SELECT value FROM hub_state WHERE key = ?')
    .get(`ticket_profile_override:${ticketId}`)
  assert.equal(stale, undefined)
})

test('role report persists multi-repo diffTargets onto DeliverableView, emits open_diff uiLink, and rejects all-invalid diffTargets', async (t) => {
  const repoA = mkdtempSync(join(tmpdir(), 'sa-role-diff-a-'))
  const repoB = mkdtempSync(join(tmpdir(), 'sa-role-diff-b-'))
  const nonGit = mkdtempSync(join(tmpdir(), 'sa-role-diff-nongit-'))
  t.after(() => {
    rmSync(repoA, { recursive: true, force: true })
    rmSync(repoB, { recursive: true, force: true })
    rmSync(nonGit, { recursive: true, force: true })
  })
  const gitEnv = {
    ...process.env,
    GIT_AUTHOR_NAME: 'Test',
    GIT_AUTHOR_EMAIL: 'test@example.com',
    GIT_COMMITTER_NAME: 'Test',
    GIT_COMMITTER_EMAIL: 'test@example.com',
  }
  for (const dir of [repoA, repoB]) {
    execFileSync('git', ['init', '-b', 'main'], { cwd: dir, stdio: 'pipe', env: gitEnv })
    writeFileSync(join(dir, 'file.ts'), 'export const v = 1\n')
    execFileSync('git', ['add', '.'], { cwd: dir, stdio: 'pipe', env: gitEnv })
    execFileSync('git', ['commit', '-m', 'init'], { cwd: dir, stdio: 'pipe', env: gitEnv })
  }
  const realA = realpathSync(repoA)
  const realB = realpathSync(repoB)

  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  let invalidReportRes: { ok: boolean; error?: string } | undefined
  let validReportRes: { ok: boolean; error?: string } | undefined
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.role !== 'coder') return
    if (card.kind === 'dispatch') {
      const res = engine.spawn(card.ticketId, card.role, { prompt: 'Run multi-repo change' })
      assert.equal(res.ok, true)
      return
    }
    if (card.kind === 'worker_report') {
      invalidReportRes = await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'bad diff',
        diffTargets: [{ repoPath: nonGit, scope: 'compare', sourceRef: 'feat', targetRef: 'main' }],
      })
      validReportRes = await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'Multi-repo changes ready',
        deliverable: {
          kind: 'handoff',
          title: 'Multi-repo handoff',
          body: 'Updated both repos.',
        },
        diffTargets: [
          {
            label: 'Repo A',
            repoPath: repoA,
            scope: 'compare',
            sourceRef: 'feat/a',
            targetRef: 'main',
          },
          {
            label: 'Repo B',
            repoPath: repoB,
            scope: 'compare',
            sourceRef: 'feat/b',
            targetRef: 'main',
          },
        ],
      })
    }
  })
  const dummyAgent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': dummyAgent, 'w-rev': dummyAgent, 'w-res': dummyAgent },
      profiles: PROFILES,
      workRoot: dbPath + '.work',
    }),
    settings: { ...SETTINGS, review: undefined },
    roles: ROLES,
    timing: { relayWaitMs: 0 },
  })
  t.after(async () => {
    await hub.close()
  })

  hub.receive(issueComment({ issue: 6201, commentId: 6201, body: '@superagent multi repo' }))
  await hub.drain()
  const ticketId = hub.tickets()[0].id

  assert.equal(invalidReportRes?.ok, false)
  assert.match(invalidReportRes?.error ?? '', /invalid diffTargets/)
  assert.equal(validReportRes?.ok, true)

  const deliverables = hub.deliverables({ ticketId })
  assert.equal(deliverables.length, 1)
  assert.equal(deliverables[0].diffTargets?.length, 2)
  assert.deepEqual(
    deliverables[0].diffTargets?.map((d) => d.repoPath),
    [realA, realB],
  )

  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const conv = readConversationPage(db)
  const linkMsg = conv.items.find((m) => m.uiLinks?.some((l) => l.kind === 'open_diff'))
  assert.ok(linkMsg, 'expected conversation item with aggregated open_diff uiLink')
  const openDiffLink = linkMsg.uiLinks!.find((l) => l.kind === 'open_diff')!
  assert.equal((openDiffLink.payload.targets as unknown[]).length, 2)
  assert.equal(openDiffLink.payload.rootPath, realA)
})

test('reportFileLinksAsync rejects symlink escapes, ignores missing/dir paths, deduplicates, and caps at 3 links', async (t) => {
  const projectRoot = mkdtempSync(join(tmpdir(), 'sa-report-links-proj-'))
  const outsideRoot = mkdtempSync(join(tmpdir(), 'sa-report-links-out-'))
  t.after(() => {
    rmSync(projectRoot, { recursive: true, force: true })
    rmSync(outsideRoot, { recursive: true, force: true })
  })

  mkdirSync(join(projectRoot, 'docs'), { recursive: true })
  mkdirSync(join(projectRoot, 'docs', 'subdir.md'), { recursive: true })
  writeFileSync(join(projectRoot, 'docs', 'a.md'), '# a\n')
  writeFileSync(join(projectRoot, 'docs', 'b.md'), '# b\n')
  writeFileSync(join(projectRoot, 'docs', 'c.md'), '# c\n')
  writeFileSync(join(projectRoot, 'docs', 'd.md'), '# d\n')
  writeFileSync(join(outsideRoot, 'secret.txt'), 'top-secret\n')
  symlinkSync(join(outsideRoot, 'secret.txt'), join(projectRoot, 'docs', 'escape.txt'))

  const absA = join(projectRoot, 'docs', 'a.md')
  const reportText = [
    'See `docs/escape.txt` (symlink escape), `docs/missing.md`, `docs/subdir.md` (directory),',
    `valid \`docs/a.md\` and duplicate \`${absA}\`, plus \`docs/b.md\`, \`docs/c.md\`, and \`docs/d.md\`.`,
  ].join(' ')

  const ctx = { projects: [{ name: 'acme', kind: 'local' as const, path: projectRoot }] }
  const placement = {
    project: 'acme',
    role: 'researcher',
    capability: 'coder.high',
    dataClass: 'public' as const,
    initiator: 'alice',
    source: 'gui',
  }

  const syncLinks = reportFileLinks(ctx, placement, reportText)
  const asyncLinks = await reportFileLinksAsync(ctx, placement, reportText)

  assert.deepEqual(asyncLinks, syncLinks)
  assert.equal(asyncLinks.length, 3)
  assert.deepEqual(
    asyncLinks.map((l) => l.label),
    ['docs/a.md', 'docs/b.md', 'docs/c.md'],
  )
})

test('engine.report precomputes file links once without duplicating open_file chips or admitting symlink escapes', async (t) => {
  const projectRoot = mkdtempSync(join(tmpdir(), 'sa-report-single-scan-'))
  const outsideRoot = mkdtempSync(join(tmpdir(), 'sa-report-outside-'))
  t.after(() => {
    rmSync(projectRoot, { recursive: true, force: true })
    rmSync(outsideRoot, { recursive: true, force: true })
  })

  mkdirSync(join(projectRoot, 'plans'), { recursive: true })
  writeFileSync(join(projectRoot, 'plans', 'design.md'), '# design\n')
  writeFileSync(join(outsideRoot, 'leak.txt'), 'nope\n')
  symlinkSync(join(outsideRoot, 'leak.txt'), join(projectRoot, 'plans', 'leak.txt'))

  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let ticketId = ''
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    ticketId = card.ticketId
    const res = await engine.report(card.ticketId, card.role, {
      status: 'ready',
      summary:
        'Output in `plans/design.md`, repeated `plans/design.md`, symlink `plans/leak.txt`, missing `plans/nope.md`.',
    })
    assert.equal(res.ok, true)
  })
  const agent = new ScriptedAgent(() => [])
  const { hub, dbPath } = setup(
    roleSessions,
    { 'w-coder': agent, 'w-rev': agent, 'w-res': agent },
    {
      mainSession: main,
      settings: { ...SETTINGS, review: undefined },
      projects: [{ name: 'acme', kind: 'local', path: projectRoot }],
    },
  )
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 7309, body: '@superagent @acme check single scan' }))
  await hub.drain()
  assert.ok(ticketId)

  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const rows = db
    .prepare(
      "SELECT body FROM conversation WHERE json_extract(body, '$.ticketId') = ? AND json_extract(body, '$.to') = 'main' ORDER BY id",
    )
    .all(ticketId) as { body: string }[]
  const roleItem = rows
    .map(
      (r) =>
        JSON.parse(r.body) as {
          speaker: string
          uiLinks?: { kind: string; label: string; payload: Record<string, unknown> }[]
        },
    )
    .find((i) => i.speaker === 'role')
  assert.ok(roleItem)
  const fileLinks = (roleItem.uiLinks ?? []).filter((l) => l.kind === 'open_file')
  assert.equal(fileLinks.length, 1)
  assert.equal(fileLinks[0].label, 'plans/design.md')
})

test('reportFileLinksAsync avoids blocking the event loop on large reports with many missing path tokens', async (t) => {
  const projectRoot = mkdtempSync(join(tmpdir(), 'sa-report-eld-'))
  t.after(() => rmSync(projectRoot, { recursive: true, force: true }))
  mkdirSync(join(projectRoot, 'docs'), { recursive: true })
  writeFileSync(join(projectRoot, 'docs', 'final.md'), '# ok\n')

  const missingTokens = Array.from({ length: 400 }, (_, i) => `missing/dir_${i}/file_${i}.md`).join(
    ' ',
  )
  const largeReport = `${missingTokens} docs/final.md`
  const ctx = { projects: [{ name: 'acme', kind: 'local' as const, path: projectRoot }] }
  const placement = {
    project: 'acme',
    role: 'researcher',
    capability: 'coder.high',
    dataClass: 'public' as const,
    initiator: 'alice',
    source: 'gui',
  }

  const syncLinks = reportFileLinks(ctx, placement, largeReport)

  let yieldCount = 0
  let running = true
  const scheduleProbe = () => {
    if (!running) return
    setImmediate(() => {
      if (!running) return
      yieldCount += 1
      scheduleProbe()
    })
  }
  const asyncH = monitorEventLoopDelay({ resolution: 1 })
  asyncH.enable()
  scheduleProbe()
  let asyncLinks: Awaited<ReturnType<typeof reportFileLinksAsync>>
  try {
    asyncLinks = await reportFileLinksAsync(ctx, placement, largeReport)
    await new Promise((r) => setTimeout(r, 2))
  } finally {
    running = false
    asyncH.disable()
  }

  assert.deepEqual(asyncLinks, syncLinks)
  assert.equal(asyncLinks.length, 1)
  assert.equal(asyncLinks[0].label, 'docs/final.md')
  assert.ok(yieldCount >= 2, `expected multiple event-loop yields, got ${yieldCount}`)
  const asyncP95Ms = asyncH.percentile(95) / 1e6
  assert.ok(
    Number.isFinite(asyncP95Ms) && asyncP95Ms < 100,
    `expected async p95 event-loop lag < 100 ms, got ${asyncP95Ms.toFixed(2)} ms`,
  )
})

test('roleEngine.report recomputes file links when placement project/workspace changes during async I/O', async (t) => {
  const projectA = mkdtempSync(join(tmpdir(), 'sa-toctou-a-'))
  const projectB = mkdtempSync(join(tmpdir(), 'sa-toctou-b-'))
  t.after(() => {
    rmSync(projectA, { recursive: true, force: true })
    rmSync(projectB, { recursive: true, force: true })
  })
  mkdirSync(join(projectA, 'plans'), { recursive: true })
  mkdirSync(join(projectB, 'plans'), { recursive: true })
  writeFileSync(join(projectA, 'plans', 'out.md'), '# from A\n')
  writeFileSync(join(projectB, 'plans', 'out.md'), '# from B\n')

  const main = new ScriptedMainSession()
  main.routeRole = 'researcher'
  let ticketId = ''
  let dbPathRef = ''
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    ticketId = card.ticketId
    // Kick off report() without awaiting so it suspends at the first async fs call.
    const reportPromise = engine.report(card.ticketId, card.role, {
      status: 'ready',
      summary: 'See `plans/out.md` for details.',
    })
    // Mutate ticket placement in SQLite while reportFileLinksAsync is in-flight.
    const mutDb = new DatabaseSync(dbPathRef)
    try {
      const row = mutDb.prepare('SELECT placement FROM ticket WHERE id = ?').get(card.ticketId) as {
        placement: string
      }
      const current = JSON.parse(row.placement) as Record<string, unknown>
      mutDb.prepare('UPDATE ticket SET placement = ? WHERE id = ?').run(
        JSON.stringify({
          ...current,
          project: 'beta',
          workspace: { name: 'beta', kind: 'local', path: projectB },
        }),
        card.ticketId,
      )
    } finally {
      mutDb.close()
    }
    const res = await reportPromise
    assert.equal(res.ok, true)
  })

  const agent = new ScriptedAgent(() => [])
  const { hub, dbPath } = setup(
    roleSessions,
    { 'w-coder': agent, 'w-rev': agent, 'w-res': agent },
    {
      mainSession: main,
      settings: { ...SETTINGS, review: undefined },
      projects: [
        { name: 'alpha', kind: 'local', path: projectA },
        { name: 'beta', kind: 'local', path: projectB },
      ],
    },
  )
  dbPathRef = dbPath
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 7310, body: '@superagent @alpha test placement drift' }))
  await hub.drain()
  assert.ok(ticketId)

  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const rows = db
    .prepare(
      "SELECT body FROM conversation WHERE json_extract(body, '$.ticketId') = ? AND json_extract(body, '$.to') = 'main' ORDER BY id",
    )
    .all(ticketId) as { body: string }[]
  const roleItem = rows
    .map(
      (r) =>
        JSON.parse(r.body) as {
          speaker: string
          uiLinks?: { kind: string; label: string; payload: Record<string, unknown> }[]
        },
    )
    .find((i) => i.speaker === 'role')
  assert.ok(roleItem)
  const fileLinks = (roleItem.uiLinks ?? []).filter((l) => l.kind === 'open_file')
  assert.equal(fileLinks.length, 1)
  assert.equal(fileLinks[0].payload.project, 'beta')
  assert.equal(fileLinks[0].payload.path, join(projectB, 'plans', 'out.md'))
})

test('roleEngine.report retries on owner path when reviewer is reassigned to own ticket during async I/O', async (t) => {
  const repoDir = mkdtempSync(join(tmpdir(), 'sa-toctou-role-'))
  t.after(() => rmSync(repoDir, { recursive: true, force: true }))
  execFileSync('git', ['init', '-b', 'main'], { cwd: repoDir, stdio: 'pipe' })
  mkdirSync(join(repoDir, 'docs'), { recursive: true })
  writeFileSync(join(repoDir, 'docs', 'summary.md'), '# summary\n')
  execFileSync('git', ['add', '.'], { cwd: repoDir, stdio: 'pipe' })
  execFileSync('git', ['commit', '-m', 'init'], {
    cwd: repoDir,
    stdio: 'pipe',
    env: {
      ...process.env,
      GIT_AUTHOR_NAME: 'Test',
      GIT_AUTHOR_EMAIL: 'test@example.com',
      GIT_COMMITTER_NAME: 'Test',
      GIT_COMMITTER_EMAIL: 'test@example.com',
    },
  })

  const main = new ScriptedMainSession()
  main.routeRole = 'coder'
  let ticketId = ''
  let dbPathRef = ''
  let reviewerReportRes: { ok: boolean; error?: string } | undefined
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' && card.role === 'coder') {
      ticketId = card.ticketId
      const spawned = engine.spawn(card.ticketId, card.role, {
        capability: 'coder.high',
        prompt: 'do work',
      })
      assert.equal(spawned.ok, true)
    } else if (card.kind === 'review_request' && card.role === 'reviewer') {
      const spawned = engine.spawn(card.ticketId, card.role, {
        prompt: 'review work',
      })
      assert.equal(spawned.ok, true)
    } else if (card.kind === 'worker_report' && card.role === 'reviewer') {
      // Reviewer starts report() while coder still owns the ticket.
      const reportPromise = engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'Verified `docs/summary.md` after ownership transfer.',
        diffTargets: [{ repoPath: repoDir, scope: 'working' }],
      })
      // While reportFileLinksAsync is awaiting on the reviewer path, reassign ownership to reviewer
      // and clear the active review cycle so the owner path can commit cleanly.
      const mutDb = new DatabaseSync(dbPathRef)
      try {
        const row = mutDb
          .prepare('SELECT placement FROM ticket WHERE id = ?')
          .get(card.ticketId) as { placement: string }
        const current = JSON.parse(row.placement) as Record<string, unknown>
        mutDb
          .prepare('UPDATE ticket SET placement = ? WHERE id = ?')
          .run(JSON.stringify({ ...current, role: 'reviewer' }), card.ticketId)
        mutDb.prepare('DELETE FROM hub_state WHERE key = ?').run(`review_cycle:${card.ticketId}`)
      } finally {
        mutDb.close()
      }
      reviewerReportRes = await reportPromise
    }
  })

  const wCoder = new ScriptedAgent((): AgentEvent[] => [
    {
      type: 'report',
      status: 'ready',
      pr: 'https://github.com/acme/app/pull/999',
      summary: 'worker done',
    },
    { type: 'turn_end' },
  ])
  const wRev = new ScriptedAgent((): AgentEvent[] => [
    { type: 'report', status: 'ready', verdict: 'approve', summary: 'looks good' },
    { type: 'turn_end' },
  ])
  const { hub, dbPath } = setup(
    roleSessions,
    { 'w-coder': wCoder, 'w-rev': wRev, 'w-res': wCoder },
    {
      mainSession: main,
      projects: [{ name: 'acme', kind: 'local', path: repoDir }],
    },
  )
  dbPathRef = dbPath
  t.after(() => hub.close())

  hub.receive(issueComment({ commentId: 7311, body: '@superagent @acme test role reassignment' }))
  await hub.drain()
  assert.ok(ticketId)
  assert.deepEqual(
    reviewerReportRes?.ok,
    true,
    `expected report to retry on owner path and succeed, got: ${JSON.stringify(reviewerReportRes)}, cards: ${JSON.stringify(roleSessions.cards)}`,
  )

  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const reportRows = db
    .prepare("SELECT data FROM report WHERE ticket_id = ? AND origin = 'role' ORDER BY id DESC")
    .all(ticketId) as { data: string }[]
  assert.ok(reportRows.length >= 1)
  const reportData = JSON.parse(reportRows[0].data) as {
    files?: string[]
    diffTargets?: { repoPath: string }[]
  }
  assert.deepEqual(reportData.files, [join(repoDir, 'docs', 'summary.md')])
  assert.equal(reportData.diffTargets?.length, 1)
  assert.equal(reportData.diffTargets?.[0].repoPath, realpathSync(repoDir))
})

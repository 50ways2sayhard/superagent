// Tests for Phase 2 protocol-level prose human-question guards across
// detectProseHumanQuestion, Router (PiMainSession), Role (PiRoleSessions),
// and PlanSession (PiPlanSessions).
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
import { openHub } from '../../src/hub/hub.ts'
import { guiSource } from '../../src/adapters/sources/gui.ts'
import type { RoleConfig } from '../../src/config/defaults.ts'
import { PiMainSession } from '../../src/adapters/sessions/main/pi.ts'
import { PiRoleSessions } from '../../src/adapters/sessions/role/role-pi.ts'
import { PiPlanSessions } from '../../src/adapters/sessions/plan/plan-pi.ts'
import {
  detectDanglingQuestionContextReference,
  detectProseHumanQuestion,
  PROSE_QUESTION_GUARD_MARKER,
} from '../../src/adapters/sessions/shared/prose-question-guard.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import {
  FakeGitHub,
  ScriptedAgent,
  issueComment,
  readyWithPr,
  tempDbPath,
} from '../support/fakes.ts'

interface StubRequest {
  messages: { role: string; content: unknown; tool_calls?: unknown[] }[]
}

type StubAction =
  | { type: 'text'; text: string }
  | { type: 'tool'; id?: string; name: string; args: Record<string, unknown> }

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
                id: action.id ?? `tc-${idx}`,
                type: 'function',
                function: {
                  name: action.name,
                  arguments: JSON.stringify(action.args),
                },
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
  return {
    source: 'gui',
    kind: 'instruct',
    requestId,
    login,
    text,
  }
}

function messageText(content: unknown): string {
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

function lastRegexMatch(text: string, re: RegExp): string | undefined {
  let last: string | undefined
  for (const m of text.matchAll(re)) {
    last = m[1] ?? m[0]
  }
  return last
}

async function waitRoleIdle(
  dbPath: string,
  ticketId: string,
  seenSteps: Map<string, number>,
  key: string,
) {
  for (let i = 0; i < 120; i++) {
    if ((seenSteps.get(key) ?? 0) > 0) {
      const dbCheck = new DatabaseSync(dbPath)
      const active = dbCheck
        .prepare('SELECT value FROM hub_state WHERE key = ?')
        .get(`role_session_active:${ticketId}`)
      dbCheck.close()
      if (!active) return
    }
    await new Promise((r) => setTimeout(r, 25))
  }
  throw new Error(`timed out waiting for role session ${key} on ${ticketId}`)
}

test('detectProseHumanQuestion catches option lists and decision prompts while ignoring code and polite closings', () => {
  // Positive: option lists (CN + EN)
  assert.deepEqual(detectProseHumanQuestion('请选择一种方式：\nA. 本机部署\nB. 远程容器'), {
    reason: 'option_list',
  })
  assert.deepEqual(detectProseHumanQuestion('方案 1：直接重跑\n方案 2：先清理缓存\n你倾向哪个？'), {
    reason: 'option_list',
  })
  assert.deepEqual(
    detectProseHumanQuestion('Option A: Redis\nOption B: SQLite\nWhich do you prefer?'),
    {
      reason: 'option_list',
    },
  )
  assert.deepEqual(detectProseHumanQuestion('1. 只改前端\n2. 前后端一起改\n选哪个？'), {
    reason: 'option_list',
  })

  // Positive: decision prompts
  assert.deepEqual(detectProseHumanQuestion('请确认你要操作哪张工单。'), {
    reason: 'decision_prompt',
  })
  assert.deepEqual(detectProseHumanQuestion('你想先修复登录 bug 还是先发布构建？'), {
    reason: 'decision_prompt',
  })
  assert.deepEqual(
    detectProseHumanQuestion('Please confirm before I reset the staging database.'),
    {
      reason: 'decision_prompt',
    },
  )
  assert.deepEqual(detectProseHumanQuestion('Which approach should we use for caching?'), {
    reason: 'decision_prompt',
  })

  // Negative: code fences & inline code
  assert.equal(
    detectProseHumanQuestion('示例代码：\n```\nconst msg = "请选择 A. 是 B. 否";\n```'),
    null,
  )
  assert.equal(
    detectProseHumanQuestion('检查到字符串 `please confirm A. x B. y` 已替换完成。'),
    null,
  )

  // Negative: polite closings & declarative statements
  assert.equal(detectProseHumanQuestion('已修复并跑通测试。如有需要请告诉我。'), null)
  assert.equal(detectProseHumanQuestion('已完成部署。有什么问题随时问我。'), null)
  assert.equal(detectProseHumanQuestion('Done! Let me know if you need anything else.'), null)
  assert.equal(detectProseHumanQuestion('Anything else I can help with?'), null)
  assert.equal(detectProseHumanQuestion('已确认修改完成。'), null)
  assert.equal(detectProseHumanQuestion('Confirmed the fix works cleanly.'), null)
  assert.equal(detectProseHumanQuestion('是否需要重试由系统配置决定。'), null)
  assert.equal(detectProseHumanQuestion('本次完成了：\n1. 修复了路由边界\n2. 补充了单元测试'), null)
})

test('Router beforeTool blocks 1st prose question in reply on direct GUI trigger and bypasses on 2nd attempt', async (t) => {
  const stepByReq = new Map<string, number>()
  const blockedReplyResults: string[] = []
  const { models } = await startStubLlm(t, (req) => {
    const last = req.messages[req.messages.length - 1]!
    const lastText = messageText(last.content)
    const userText = req.messages
      .filter((m) => m.role === 'user')
      .map((m) => messageText(m.content))
      .join('\n')

    // Identify current trigger from the LAST candidate card in user history.
    const latestTid = lastRegexMatch(userText, /"triggerId":"([^"]+)"/g) ?? ''
    const latestThread = lastRegexMatch(userText, /"threadId":"([^"]+)"/g) ?? ''

    if (latestTid === 'github:comment:7001') {
      const step = (stepByReq.get(latestTid) ?? 0) + 1
      stepByReq.set(latestTid, step)
      if (step === 1) {
        return {
          type: 'tool',
          name: 'reply',
          args: { threadId: latestThread, text: '请选择 A. 是 B. 否？' },
        }
      }
      if (step === 2) {
        return {
          type: 'tool',
          name: 'route',
          args: { decisions: [{ triggerId: latestTid, decision: 'ignore', note: 'gh' }] },
        }
      }
      return { type: 'text', text: 'done' }
    }

    const step = (stepByReq.get(latestTid) ?? 0) + 1
    stepByReq.set(latestTid, step)

    if (latestTid === 'gui:instruct:req-block1') {
      if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: latestTid } }
      if (step === 2) {
        return {
          type: 'tool',
          name: 'reply',
          args: { threadId: latestThread, text: '请问你想选哪个？\nA. 方案一\nB. 方案二' },
        }
      }
      if (step === 3) {
        blockedReplyResults.push(lastText)
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            triggerId: latestTid,
            whyBlocked: '需要用户决定采用哪个重构方案',
            questions: [
              {
                prompt: '请问你想选哪个方案？',
                options: [
                  { key: 'A', label: '方案一' },
                  { key: 'B', label: '方案二' },
                ],
              },
            ],
          },
        }
      }
      if (step === 4) {
        return {
          type: 'tool',
          name: 'route',
          args: {
            decisions: [{ triggerId: latestTid, decision: 'direct', note: 'asked_question' }],
          },
        }
      }
      return { type: 'text', text: 'done' }
    }

    if (latestTid === 'gui:instruct:req-bypass2') {
      if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: latestTid } }
      if (step === 2 || step === 3) {
        return {
          type: 'tool',
          name: 'reply',
          args: { threadId: latestThread, text: '请确认选 A 还是 B？\nA. 方案一\nB. 方案二' },
        }
      }
      if (step === 4) {
        return {
          type: 'tool',
          name: 'route',
          args: { decisions: [{ triggerId: latestTid, decision: 'ignore', note: 'clarify' }] },
        }
      }
      return { type: 'text', text: 'done' }
    }

    return { type: 'text', text: 'done' }
  })

  const dir = mkdtempSync(join(tmpdir(), 'sa-prose-router-bt-'))
  const session = new PiMainSession({
    dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
  })
  await session.open()
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [
      guiSource({ deliver: () => {} }),
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: session,
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  hub.users.add('alice', { admin: true })
  t.after(() => hub.close())

  // 1) Block -> ask_user_question
  hub.receive(guiInstruct('req-block1', '帮我重做登录'))
  await hub.drain()
  assert.match(blockedReplyResults[0] ?? '', /ask_user_question/)
  const db = new DatabaseSync(dbPath)
  const qCount = (
    db
      .prepare(
        "SELECT COUNT(*) n FROM user_question WHERE trigger_id = 'gui:instruct:req-block1' AND status = 'pending'",
      )
      .get() as { n: number }
  ).n
  assert.equal(qCount, 1)
  const blockedEvents = db
    .prepare(
      "SELECT kind, data FROM journal WHERE trigger_id = 'gui:instruct:req-block1' AND kind LIKE 'guard.%'",
    )
    .all() as { kind: string; data: string }[]
  assert.ok(blockedEvents.some((e) => e.kind === 'guard.prose_question_blocked'))

  // 2) Stubborn 2nd reply bypasses
  hub.receive(guiInstruct('req-bypass2', '再选一次'))
  await hub.drain()
  const bypassEvents = db
    .prepare(
      "SELECT kind, data FROM journal WHERE trigger_id = 'gui:instruct:req-bypass2' AND kind LIKE 'guard.%'",
    )
    .all() as { kind: string; data: string }[]
  assert.ok(bypassEvents.some((e) => e.kind === 'guard.prose_question_blocked'))
  assert.ok(bypassEvents.some((e) => e.kind === 'guard.prose_question_bypassed'))

  // 3) GitHub trigger reply is NOT blocked by human-question guard
  hub.receive(issueComment({ issue: 10, body: '@superagent check', commentId: 7001 }))
  await hub.drain()
  const ghEvents = db
    .prepare(
      "SELECT kind FROM journal WHERE trigger_id = 'github:comment:7001' AND kind LIKE 'guard.%'",
    )
    .all() as { kind: string }[]
  assert.equal(ghEvents.length, 0)
  db.close()
})

test('Router onYield nudges plain-text prose question toward ask_user_question and caps retries at 1', async (t) => {
  const stepByReq = new Map<string, number>()
  const seenNudgeTexts: string[] = []
  const { models } = await startStubLlm(t, (req) => {
    const userText = req.messages
      .filter((m) => m.role === 'user')
      .map((m) => messageText(m.content))
      .join('\n')
    const tid = lastRegexMatch(userText, /"triggerId":"([^"]+)"/g) ?? ''
    const step = (stepByReq.get(tid) ?? 0) + 1
    stepByReq.set(tid, step)

    if (tid === 'gui:instruct:req-nudge1') {
      if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: tid } }
      if (step === 2)
        return { type: 'text', text: '请确认想选哪一个方案：\nA. 本地运行\nB. 云端运行' }
      if (step === 3) {
        seenNudgeTexts.push(messageText(req.messages[req.messages.length - 1]?.content))
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            triggerId: tid,
            whyBlocked: '需要用户选择运行环境',
            questions: [
              {
                prompt: '选择运行方式',
                options: [
                  { key: 'A', label: '本地' },
                  { key: 'B', label: '云端' },
                ],
              },
            ],
          },
        }
      }
      if (step === 4) {
        return {
          type: 'tool',
          name: 'route',
          args: { decisions: [{ triggerId: tid, decision: 'direct', note: 'asked_question' }] },
        }
      }
      return { type: 'text', text: 'done' }
    }

    // req-stubborn2: emits prose question twice -> must nudge only once, then bypass.
    if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: tid } }
    return { type: 'text', text: '请确认先做哪一项：\nA. 修复\nB. 测试' }
  })

  const dir = mkdtempSync(join(tmpdir(), 'sa-prose-router-oy-'))
  const session = new PiMainSession({
    dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
  })
  await session.open()
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [guiSource({ deliver: () => {} })],
    mainSession: session,
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  hub.users.add('alice', { admin: true })
  t.after(() => hub.close())

  hub.receive(guiInstruct('req-nudge1', '部署一下'))
  await hub.drain()
  assert.equal(hub.why('gui:instruct:req-nudge1').outcome, 'handled_direct')
  assert.ok((seenNudgeTexts[0] ?? '').includes(PROSE_QUESTION_GUARD_MARKER))

  const db = new DatabaseSync(dbPath)
  const q1 = db
    .prepare("SELECT status FROM user_question WHERE trigger_id = 'gui:instruct:req-nudge1'")
    .get() as { status: string } | undefined
  assert.equal(q1?.status, 'pending')

  hub.receive(guiInstruct('req-stubborn2', '处理两个任务'))
  await hub.drain()
  assert.equal(hub.why('gui:instruct:req-stubborn2').outcome, 'handled_direct')
  const stubbornJournal = db
    .prepare(
      "SELECT kind FROM journal WHERE trigger_id = 'gui:instruct:req-stubborn2' AND kind LIKE 'guard.%' ORDER BY seq",
    )
    .all() as { kind: string }[]
  assert.deepEqual(
    stubbornJournal.map((x) => x.kind),
    ['guard.prose_question_nudged', 'guard.prose_question_bypassed'],
  )
  // Stubborn call count: 1 eval + 1 initial prose + 1 nudged prose = 3 LLM calls total for req-stubborn2
  assert.equal(stepByReq.get('gui:instruct:req-stubborn2'), 3)
  db.close()
})

test('Role onYield nudges ordinary tickets toward ask_user_question, Plan steps toward report(waiting), caps retries, and skips reviewers', async (t) => {
  const stepsByRoleTicket = new Map<string, number>()
  const seenNudgesByTicket = new Map<string, string>()
  let stubbornTicketId = ''

  const { models } = await startStubLlm(t, (req) => {
    const userText = req.messages
      .filter((m) => m.role === 'user')
      .map((m) => messageText(m.content))
      .join('\n')
    const sysText = messageText(req.messages.find((m) => m.role === 'system')?.content)
    const tid = lastRegexMatch(userText, /"ticketId":"([^"]+)"/g) ?? 'unknown'
    const isReviewer = sysText.includes('You are role "reviewer"')
    const key = `${isReviewer ? 'reviewer' : 'coder'}:${tid}`
    const step = (stepsByRoleTicket.get(key) ?? 0) + 1
    stepsByRoleTicket.set(key, step)

    if (isReviewer) {
      return { type: 'text', text: '请确认是否继续合并？' }
    }

    if (tid === stubbornTicketId) {
      // Stubborn ticket emits prose question repeatedly -> max 1 nudge, 2 LLM calls total.
      return { type: 'text', text: '请确认选哪个方案：\nA. 方案甲\nB. 方案乙' }
    }

    const lastMsg = req.messages[req.messages.length - 1]!
    const lastText = messageText(lastMsg.content)
    if (lastMsg.role === 'user' && lastText.includes(PROSE_QUESTION_GUARD_MARKER)) {
      seenNudgesByTicket.set(tid, lastText)
      if (lastText.includes('NEVER call `ask_user_question`')) {
        return {
          type: 'tool',
          name: 'report',
          args: { status: 'waiting', summary: '需要计划编排确认选方案一还是方案二' },
        }
      }
      return {
        type: 'tool',
        name: 'ask_user_question',
        args: {
          whyBlocked: '需要用户确认实现方案',
          context: '已排查模块结构，现有方案一改造成本低但扩展性弱，方案二需重构接口。',
          questions: [
            {
              prompt: '选择实现方案？',
              options: [
                { key: 'A', label: '一' },
                { key: 'B', label: '二' },
              ],
            },
          ],
        },
      }
    }

    if (step === 1) {
      return { type: 'text', text: '请确认使用哪个方案：\nA. 方案一\nB. 方案二' }
    }
    return { type: 'text', text: '已提交问题。' }
  })

  const roles: RoleConfig[] = [
    {
      name: 'coder',
      collaboration: 'solo',
      prompt: 'You are coder.',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
      workers: [],
    },
    {
      name: 'reviewer',
      collaboration: 'solo',
      prompt: 'You are reviewer.',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
      workers: [],
    },
  ]
  const roleDir = mkdtempSync(join(tmpdir(), 'sa-prose-role-'))
  const roleSessions = new PiRoleSessions({ dir: roleDir, roles, models, cwd: roleDir })
  await roleSessions.open()
  const dbPath = tempDbPath()
  let ticketCounter = 0
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [guiSource({ deliver: () => {} })],
    roles,
    roleSessions,
    mainSession: {
      route: async (cands) =>
        cands.map((c) => {
          ticketCounter++
          return {
            triggerId: c.triggerId,
            decision: 'accept',
            role: 'coder',
            shortName: `role-t${ticketCounter}`,
          }
        }),
    },
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(() => hub.close())

  // 1) Ordinary ticket nudges toward ask_user_question
  hub.receive(guiInstruct('req-role-1', '写个模块'))
  await hub.drain()
  const ordTicket = hub.tickets()[0]!.id
  await waitRoleIdle(dbPath, ordTicket, stepsByRoleTicket, `coder:${ordTicket}`)

  const db = new DatabaseSync(dbPath)
  const ordNudge = seenNudgesByTicket.get(ordTicket) ?? ''
  assert.match(ordNudge, /ask_user_question/)
  assert.match(ordNudge, /NOT delivered/)
  assert.match(ordNudge, /context/)
  const qRow = db.prepare('SELECT status FROM user_question WHERE ticket_id = ?').get(ordTicket) as
    | { status: string }
    | undefined
  assert.equal(qRow?.status, 'pending')

  // 2) Plan step ticket nudges toward report(status: "waiting") and NEVER ask_user_question
  const plan = hub.createPlan({
    title: 'Test Plan',
    initiator: 'alice',
    steps: [{ stepKey: 's1', title: 'Step 1', role: 'coder' }],
  })
  assert.equal(plan.ok, true)
  if (plan.ok) {
    const execRes = hub.executePlan(plan.plan.id, {
      mode: 'auto',
      by: { login: 'alice', admin: true },
    })
    assert.equal(execRes.ok, true)
    await hub.drain()
    const stepTicketId = execRes.ok ? execRes.result.startedTicketIds[0]! : ''
    await waitRoleIdle(dbPath, stepTicketId, stepsByRoleTicket, `coder:${stepTicketId}`)
    const stepNudge = seenNudgesByTicket.get(stepTicketId) ?? ''
    assert.match(stepNudge, /report\(status: "waiting"/)
    assert.match(stepNudge, /NEVER call `ask_user_question`/)
  }

  // 3) Stubborn Role ticket nudges at most once -> guard.prose_question_bypassed
  stubbornTicketId = 'pending-determine'
  hub.receive(guiInstruct('req-role-stubborn', '顽固提问'))
  await hub.drain()
  const createdStubborn = hub.tickets().find((x) => x.shortName === 'role-t2')?.id
  assert.ok(createdStubborn)
  // Re-dispatch directly as stubborn ticket id check: easier — set stubbornTicketId before accept or check on fresh sendCard:
  stubbornTicketId = createdStubborn
  await roleSessions.send({ kind: 'dispatch', ticketId: createdStubborn, role: 'coder' })
  // Wait for stubborn ticket to run twice (initial + 1 nudge -> bypass) and settle.
  for (let i = 0; i < 120; i++) {
    const active = db
      .prepare('SELECT value FROM hub_state WHERE key = ?')
      .get(`role_session_active:${createdStubborn}`)
    const bypass = db
      .prepare(
        "SELECT 1 FROM journal WHERE ticket_id = ? AND kind = 'guard.prose_question_bypassed'",
      )
      .get(createdStubborn)
    if (!active && bypass) break
    await new Promise((r) => setTimeout(r, 25))
  }
  const roleGuardKinds = (
    db
      .prepare("SELECT kind FROM journal WHERE ticket_id = ? AND kind LIKE 'guard.%' ORDER BY seq")
      .all(createdStubborn) as {
      kind: string
    }[]
  ).map((x) => x.kind)
  assert.deepEqual(roleGuardKinds, ['guard.prose_question_nudged', 'guard.prose_question_bypassed'])

  // 4) Reviewer role direct call is skipped cleanly (no nudge)
  await roleSessions.send({ kind: 'dispatch', ticketId: 'T-REV-ONLY', role: 'reviewer' })
  for (let i = 0; i < 40; i++) {
    if ((stepsByRoleTicket.get('reviewer:T-REV-ONLY') ?? 0) > 0) break
    await new Promise((r) => setTimeout(r, 25))
  }
  await new Promise((r) => setTimeout(r, 80))
  assert.equal(stepsByRoleTicket.get('reviewer:T-REV-ONLY'), 1)
  db.close()
})

test('PlanSession guards notify(beforeTool) once and onYield once when asking in prose', async (t) => {
  const modeForCall: string[] = []
  let callCounter = 0
  const { models } = await startStubLlm(t, (req) => {
    callCounter++
    const last = req.messages[req.messages.length - 1]!
    const lastText = messageText(last.content)
    const allText = req.messages.map((m) => messageText(m.content)).join('\n')

    if (allText.includes('Second question trigger') || modeForCall[0] === 'oy') {
      if (last.role === 'user' && lastText.includes(PROSE_QUESTION_GUARD_MARKER)) {
        return { type: 'text', text: '还是请确认：A. 继续 B. 暂停？' }
      }
      if (last.role === 'user') {
        return { type: 'text', text: '请选择计划走向：\nA. 继续\nB. 暂停' }
      }
      return { type: 'text', text: 'done' }
    }

    // First turn tests notify beforeTool block -> then 2nd notify bypasses.
    if (last.role === 'user') {
      return {
        type: 'tool',
        name: 'notify',
        args: {
          target: { kind: 'plan', planId: 1 },
          kind: 'reply',
          text: '请确认要选哪个方案：\nA. 方案一\nB. 方案二',
        },
      }
    }
    if (last.role === 'tool' && lastText.includes('ask_user_question')) {
      return {
        type: 'tool',
        name: 'notify',
        args: {
          target: { kind: 'plan', planId: 1 },
          kind: 'reply',
          text: '请确认要选哪个方案：\nA. 方案一\nB. 方案二',
        },
      }
    }
    return { type: 'text', text: '已通知方案选项。' }
  })

  const roles: RoleConfig[] = [
    {
      name: 'planner',
      collaboration: 'solo',
      prompt: 'You are planner.',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
      workers: [],
    },
  ]
  const planDir = mkdtempSync(join(tmpdir(), 'sa-prose-plan-'))
  const planSessions = new PiPlanSessions({
    dir: planDir,
    roles,
    models,
    defaultModel: { provider: 'stub', modelId: 'm1' },
    cwd: planDir,
  })
  await planSessions.open()
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [guiSource({ deliver: () => {} })],
    roles,
    planSessions,
    mainSession: {
      route: async (cands) => cands.map((c) => ({ triggerId: c.triggerId, decision: 'ignore' })),
    },
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(() => hub.close())

  const created = hub.createPlan({
    title: 'Plan Guard Test',
    orchestratorRole: 'planner',
    initiator: 'alice',
  })
  assert.equal(created.ok, true)
  if (!created.ok) return
  const planId = created.plan.id

  // 1) notify(beforeTool): blocked once, bypassed on 2nd attempt
  await planSessions.send({
    kind: 'start_draft',
    planId,
    triggerId: 'tr-plan-1',
    initiator: 'alice',
  })
  const waitIdlePlan = async (minCalls: number) => {
    for (let i = 0; i < 80; i++) {
      if (callCounter >= minCalls) {
        const dbCheck = new DatabaseSync(dbPath)
        const active = dbCheck
          .prepare('SELECT value FROM hub_state WHERE key = ?')
          .get(`plan_session_active:${planId}`)
        dbCheck.close()
        if (!active) return
      }
      await new Promise((r) => setTimeout(r, 25))
    }
  }
  await waitIdlePlan(3)

  const db = new DatabaseSync(dbPath)
  const journalKinds1 = (
    db.prepare("SELECT kind FROM journal WHERE kind LIKE 'guard.%' ORDER BY seq").all() as {
      kind: string
    }[]
  ).map((x) => x.kind)
  assert.deepEqual(journalKinds1, ['guard.prose_question_blocked', 'guard.prose_question_bypassed'])

  // 2) onYield plain-text prose question: nudged once, then bypassed on stubborn repeat
  modeForCall[0] = 'oy'
  const beforeCalls = callCounter
  await planSessions.send({
    kind: 'human_message',
    planId,
    messageId: 10,
    triggerId: 'Second question trigger',
    actor: 'alice',
    source: 'plan_channel',
  })
  await waitIdlePlan(beforeCalls + 2)

  const journalKinds2 = (
    db.prepare("SELECT kind FROM journal WHERE kind LIKE 'guard.%' ORDER BY seq").all() as {
      kind: string
    }[]
  ).map((x) => x.kind)
  assert.deepEqual(journalKinds2, [
    'guard.prose_question_blocked',
    'guard.prose_question_bypassed',
    'guard.prose_question_nudged',
    'guard.prose_question_bypassed',
  ])
  assert.equal(callCounter, beforeCalls + 2)
  db.close()
})

test('detectDanglingQuestionContextReference hits CN/EN backrefs without sufficient context and ignores code or detailed context', () => {
  assert.equal(
    detectDanglingQuestionContextReference({
      title: '是否按桥接层方案开工',
      context: '简短占位说明（不足四十字）',
      questions: [{ prompt: '是否按上面的方案开工？' }],
    })?.matched,
    '上面的方案',
  )
  assert.equal(
    detectDanglingQuestionContextReference({
      questions: [{ prompt: '如上所述，请确认是否继续？' }],
    })?.matched,
    '如上所述',
  )
  assert.equal(
    detectDanglingQuestionContextReference({
      questions: [{ prompt: 'Should we proceed with the proposal above?' }],
    })?.matched,
    'the proposal above',
  )
  assert.equal(
    detectDanglingQuestionContextReference({
      questions: [{ prompt: 'Proceed as outlined above?' }],
    })?.matched,
    'as outlined above',
  )
  // Substantial context satisfies back-reference
  assert.equal(
    detectDanglingQuestionContextReference({
      context:
        '本次改造会回退 MR!5 的 mergePolicy 改动，改为在 iOS 桥接层显式透传语义属性，并收紧装饰图兜底黑名单。',
      questions: [{ prompt: '是否按上面的方案开工？' }],
    }),
    null,
  )
  // Code spans are ignored
  assert.equal(
    detectDanglingQuestionContextReference({
      questions: [{ prompt: '请确认是否删除日志文本 `as outlined above`？' }],
    }),
    null,
  )
  // Self-contained short question without back-reference passes
  assert.equal(
    detectDanglingQuestionContextReference({
      questions: [{ prompt: '你希望把文件放到哪个目录？' }],
    }),
    null,
  )
})

test('ask_user_question guards dangling back-references across PlanSession (main vs plan channel), Role, and Router', async (t) => {
  const routerSteps = new Map<string, number>()
  const routerToolResults: string[] = []
  const roleToolResults: string[] = []
  const planToolResults: string[] = []
  let roleStep = 0
  let planStep = 0
  let routerSawDirect = false

  const fullContext =
    '## 拟执行方案\n\n1. 回退 MR!5 中 `mergePolicy` 的无效改动\n2. 在 iOS 桥接层显式透传无障碍属性\n3. 收紧装饰图兜底黑名单并补充单测验证'

  const { models } = await startStubLlm(t, (req) => {
    const sysText = messageText(req.messages.find((m) => m.role === 'system')?.content)
    const userText = req.messages
      .filter((m) => m.role === 'user')
      .map((m) => messageText(m.content))
      .join('\n')
    const last = req.messages[req.messages.length - 1]!
    const lastText = messageText(last.content)

    // PlanSession flow
    if (sysText.includes('dedicated Plan Orchestrator (PlanSession)')) {
      if (last.role === 'tool') planToolResults.push(lastText)
      planStep++
      if (planStep === 1) {
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            target: 'main',
            whyBlocked: '需要用户拍板方案',
            context: '                    ',
            questions: [{ prompt: '是否开工？', options: [{ key: 'A', label: '开工' }] }],
          },
        }
      }
      if (planStep === 2) {
        return {
          type: 'tool',
          name: 'notify',
          args: {
            target: { kind: 'plan', planId: 1 },
            kind: 'info',
            text: '这里在计划频道写了一段超过四十个字符的详细方案说明，但是目标问题会发到主会话，主会话看不到这段话。',
          },
        }
      }
      if (planStep === 3) {
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            target: 'main',
            whyBlocked: '需要用户拍板方案',
            context: '请确认是否按上面讨论的方案继续开工执行',
            questions: [
              { prompt: '是否按上面的方案开工？', options: [{ key: 'A', label: '开工' }] },
            ],
          },
        }
      }
      if (planStep === 4) {
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            target: 'main',
            whyBlocked: '需要用户拍板方案',
            context: fullContext,
            questions: [
              { prompt: '是否按上面的方案开工？', options: [{ key: 'A', label: '开工' }] },
            ],
          },
        }
      }
      return { type: 'text', text: 'plan done' }
    }

    // Role flow
    if (sysText.includes('You are role "coder"')) {
      if (last.role === 'tool') roleToolResults.push(lastText)
      roleStep++
      if (roleStep === 1) {
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            whyBlocked: '需要确认方案取舍',
            context: '请确认上述方案是否可以立即执行下去',
            questions: [
              { prompt: '请确认上述方案是否可行？', options: [{ key: 'A', label: '可行' }] },
            ],
          },
        }
      }
      if (roleStep === 2) {
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            whyBlocked: '需要确认方案取舍',
            context: fullContext,
            questions: [
              { prompt: '请确认上述方案是否可行？', options: [{ key: 'A', label: '可行' }] },
            ],
          },
        }
      }
      return { type: 'text', text: 'role done' }
    }

    // Router flow
    const tid = lastRegexMatch(userText, /"triggerId":"([^"]+)"/g) ?? ''
    const step = (routerSteps.get(tid) ?? 0) + 1
    routerSteps.set(tid, step)
    if (last.role === 'tool') routerToolResults.push(lastText)

    if (tid === 'gui:instruct:req-router-simple') {
      if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: tid } }
      if (step === 2) {
        routerSawDirect = true
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            triggerId: tid,
            whyBlocked: '用户没有说明目标项目',
            questions: [
              {
                prompt: '请问针对哪个项目？',
                options: [
                  { key: 'a', label: 'App' },
                  { key: 'b', label: 'Server' },
                ],
              },
            ],
          },
        }
      }
      if (step === 3) {
        return {
          type: 'tool',
          name: 'route',
          args: { decisions: [{ triggerId: tid, decision: 'direct', note: 'asked_question' }] },
        }
      }
      return { type: 'text', text: 'done' }
    }

    if (tid === 'gui:instruct:req-router-dangling') {
      if (step === 1) return { type: 'tool', name: 'eval', args: { triggerId: tid } }
      if (step === 2) {
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            triggerId: tid,
            whyBlocked: '需要用户拍板方案',
            questions: [
              { prompt: '是否按上面的方案执行？', options: [{ key: 'yes', label: '执行' }] },
            ],
          },
        }
      }
      if (step === 3) {
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            triggerId: tid,
            whyBlocked: '需要用户拍板方案',
            context: fullContext,
            questions: [
              { prompt: '是否按上面的方案执行？', options: [{ key: 'yes', label: '执行' }] },
            ],
          },
        }
      }
      if (step === 4) {
        return {
          type: 'tool',
          name: 'route',
          args: { decisions: [{ triggerId: tid, decision: 'direct', note: 'asked_question' }] },
        }
      }
      return { type: 'text', text: 'done' }
    }

    return { type: 'text', text: 'done' }
  })

  const roles: RoleConfig[] = [
    {
      name: 'coder',
      collaboration: 'solo',
      prompt: 'You are coder.',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
      workers: [],
    },
  ]
  const baseDir = mkdtempSync(join(tmpdir(), 'sa-q-ctx-guard-'))
  const router = new PiMainSession({
    dir: join(baseDir, 'main'),
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: baseDir,
  })
  const roleSessions = new PiRoleSessions({
    dir: join(baseDir, 'role'),
    roles,
    models,
    cwd: baseDir,
  })
  const planSessions = new PiPlanSessions({
    dir: join(baseDir, 'plan'),
    roles,
    models,
    defaultModel: { provider: 'stub', modelId: 'm1' },
    cwd: baseDir,
  })
  await router.open()
  await roleSessions.open()
  await planSessions.open()

  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [guiSource({ deliver: () => {} })],
    roles,
    mainSession: router,
    roleSessions,
    planSessions,
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: join(baseDir, 'work'),
    }),
  })
  t.after(() => hub.close())
  hub.users.add('alice', { admin: true })

  // 1) PlanSession: whitespace context rejected, then dangling main-targeted question rejected despite notify(plan), then succeeds with fullContext
  const created = hub.createPlan({
    title: 'Ctx Guard Plan',
    orchestratorRole: 'coder',
    initiator: 'alice',
  })
  assert.equal(created.ok, true)
  if (!created.ok) return
  const planId = created.plan.id
  await planSessions.send({
    kind: 'start_draft',
    planId,
    triggerId: 'tr-ctx-plan',
    initiator: 'alice',
  })
  for (let i = 0; i < 120; i++) {
    const dbCheck = new DatabaseSync(dbPath)
    const active = dbCheck
      .prepare('SELECT value FROM hub_state WHERE key = ?')
      .get(`plan_session_active:${planId}`)
    dbCheck.close()
    if (!active && planStep >= 5) break
    await new Promise((r) => setTimeout(r, 25))
  }
  assert.ok(
    planToolResults.some((t) => t.includes('non-whitespace characters')),
    'whitespace-only context must be rejected',
  )
  assert.ok(
    planToolResults.some((t) => t.includes('NOT attached to question cards')),
    'notify(plan) must not excuse dangling question targeting main',
  )
  assert.equal(hub.listQuestions({ planId, status: 'pending' })[0]?.context, fullContext)

  // 2) Role: dangling backref rejected once, then accepted with fullContext
  await roleSessions.send({ kind: 'dispatch', ticketId: 'T-role-guard', role: 'coder' })
  for (let i = 0; i < 120; i++) {
    const dbCheck = new DatabaseSync(dbPath)
    const active = dbCheck
      .prepare('SELECT value FROM hub_state WHERE key = ?')
      .get('role_session_active:T-role-guard')
    dbCheck.close()
    if (!active && roleStep >= 3) break
    await new Promise((r) => setTimeout(r, 25))
  }
  assert.ok(
    roleToolResults.some((t) => t.includes('NOT attached to question cards')),
    `expected role dangling rejection, got roleStep=${roleStep}, roleToolResults=${JSON.stringify(roleToolResults)}`,
  )

  // 3) Router: simple context-free clarification allowed; dangling question blocked once then succeeds
  hub.receive(guiInstruct('req-router-simple', '帮我修一下'))
  await hub.drain()
  assert.equal(routerSawDirect, true)

  hub.receive(guiInstruct('req-router-dangling', '按计划办'))
  await hub.drain()
  assert.ok(routerToolResults.some((t) => t.includes('NOT attached to question cards')))

  const db = new DatabaseSync(dbPath)
  try {
    const missingCtxEvents = db
      .prepare("SELECT kind, data FROM journal WHERE kind = 'guard.question_missing_context'")
      .all() as { kind: string; data: string }[]
    assert.ok(
      missingCtxEvents.length >= 2,
      'plan and router dangling questions must be journaled as guard.question_missing_context',
    )
    const routerQ = db
      .prepare(
        "SELECT context_markdown FROM user_question WHERE trigger_id = 'gui:instruct:req-router-dangling'",
      )
      .get() as { context_markdown: string | null } | undefined
    assert.equal(routerQ?.context_markdown, fullContext)
  } finally {
    db.close()
  }
})

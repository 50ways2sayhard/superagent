import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { mkdtempSync } from 'node:fs'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { DatabaseSync } from 'node:sqlite'
import { createModels, createProvider } from '@earendil-works/pi-ai/models'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import { obj } from '@earendil-works/pi-schema'
import {
  askUserQuestionFields,
  baseQuestionFields,
  contextualAskUserQuestionFields,
} from '../../src/adapters/sessions/shared/question-tool.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { openHub } from '../../src/hub/hub.ts'
import {
  buildWorkerMemoryContext,
  formatConfirmedMemoryAdaptiveText,
  MEMORY_ACTIVE_PER_SCOPE_CAP,
  normalizeMemoryKey,
  readVisibleMemory,
  resolveEffectiveMemories,
  saveMemory,
} from '../../src/hub/services/memory.ts'
import { insertMemoryRow, listMemoryRecords } from '../../src/hub/repos/memory.ts'
import { stripRedundantOptionPrefix } from '../../src/hub/orchestration/questions.ts'
import { preserveDecisionLogSection } from '../../src/hub/orchestration/plans/plans.ts'
import {
  ScriptedPlanSessions,
  type PlanCardEvent,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import { PiPlanSessions } from '../../src/adapters/sessions/plan/plan-pi.ts'
import { orchestratorExtension } from '../../src/adapters/sessions/main/tools.ts'
import { guiSource } from '../../src/adapters/sources/gui.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import type { RoleConfig } from '../../src/config/defaults.ts'
import { clientHub } from '../support/client-hub.ts'
import { ScriptedAgent, readyWithPr, tempDbPath } from '../support/fakes.ts'

const _PROFILES: ProfileInfo[] = [
  {
    id: 'w-coder',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    capabilities: ['tools:write'],
  },
]

const ROLES: RoleConfig[] = [
  {
    name: 'coder',
    collaboration: 'solo',
    prompt: 'You are coder.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-4-5' },
    workers: ['w-coder'],
  },
]

class IgnoreRouter implements MainSession {
  bind() {}
  async route(cands: Candidate[]): Promise<Route[]> {
    return cands.map((c) => ({ triggerId: c.triggerId, decision: 'ignore', note: 'unused' }))
  }
}

function makeMemCtx(dbPath = ':memory:') {
  const db = openStore(dbPath)
  let t = 1_700_000_000_000
  const events: any[] = []
  return {
    db,
    now: () => (t += 1000),
    notifyChange: (e: any) => events.push(e),
    events,
  }
}

async function startStubLlm(
  t: { after: (fn: () => Promise<void> | void) => void },
  handler: (
    req: { messages: { role: string; content: unknown }[]; tools?: any[] },
    callIndex: number,
  ) =>
    | { type: 'text'; text: string }
    | { type: 'tool'; id?: string; name: string; args: Record<string, unknown> },
) {
  let callIndex = 0
  const seenRequests: Array<{ messages: { role: string; content: unknown }[]; tools?: any[] }> = []
  const srv = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8'))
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

test('memory validation enforces dot-namespaced keys, abstract/content limits, 50-per-scope cap, and same-scope supersede', (t) => {
  const ctx = makeMemCtx()
  t.after(() => ctx.db.close())

  assert.equal(normalizeMemoryKey('git.push_policy').ok, true)
  assert.equal(normalizeMemoryKey('Git.Push').ok, false)
  assert.equal(normalizeMemoryKey('git push').ok, false)
  assert.equal(normalizeMemoryKey('pushpolicy').ok, false)
  assert.equal(normalizeMemoryKey(`a.${'x'.repeat(64)}`).ok, false)

  const longAbs = saveMemory(ctx, {
    scopeKind: 'global',
    trust: 'confirmed',
    key: 'git.push_policy',
    abstract: 'x'.repeat(101),
    sourceKind: 'human',
    createdBy: 'alice',
  })
  assert.equal(longAbs.ok, false)

  const longContent = saveMemory(ctx, {
    scopeKind: 'global',
    trust: 'confirmed',
    key: 'git.push_policy',
    abstract: 'hold push',
    content: 'c'.repeat(2001),
    sourceKind: 'human',
    createdBy: 'alice',
  })
  assert.equal(longContent.ok, false)

  // Fill 50 distinct keys in global scope, verify 51st fails, then verify superseding an existing key succeeds.
  for (let i = 1; i <= MEMORY_ACTIVE_PER_SCOPE_CAP; i++) {
    const r = saveMemory(ctx, {
      scopeKind: 'global',
      trust: 'confirmed',
      key: `env.k_${i}`,
      abstract: `Rule ${i}`,
      sourceKind: 'human',
      createdBy: 'alice',
    })
    assert.equal(r.ok, true, `key env.k_${i} should succeed`)
  }
  const overCap = saveMemory(ctx, {
    scopeKind: 'global',
    trust: 'confirmed',
    key: 'env.k_51',
    abstract: 'Rule 51',
    sourceKind: 'human',
    createdBy: 'alice',
  })
  assert.equal(overCap.ok, false)

  const superseded = saveMemory(ctx, {
    scopeKind: 'global',
    trust: 'confirmed',
    key: 'env.k_1',
    abstract: 'Rule 1 updated',
    sourceKind: 'human',
    createdBy: 'alice',
  })
  assert.equal(superseded.ok, true)
  const allRows = listMemoryRecords(ctx.db, { scopeKind: 'global', limit: 100 })
  const supersededRows = listMemoryRecords(ctx.db, {
    scopeKind: 'global',
    status: 'superseded',
    limit: 100,
  })
  assert.equal(allRows.filter((r) => r.key === 'env.k_1' && r.status === 'active').length, 1)
  assert.equal(
    supersededRows.filter((r) => r.key === 'env.k_1' && r.status === 'superseded').length,
    1,
  )
})

test('precedence enforces plan > project > role > worker > global AND confirmed > note always', (t) => {
  const ctx = makeMemCtx()
  t.after(() => ctx.db.close())

  // Same key across global/worker/role/project/plan (all confirmed) -> plan wins.
  saveMemory(ctx, {
    scopeKind: 'global',
    trust: 'confirmed',
    key: 'git.commit_style',
    abstract: 'Global Style A',
    sourceKind: 'human',
    createdBy: 'alice',
  })
  saveMemory(ctx, {
    scopeKind: 'worker',
    scopeId: 'w-coder',
    trust: 'confirmed',
    key: 'git.commit_style',
    abstract: 'Worker Style',
    sourceKind: 'human',
    createdBy: 'alice',
  })
  saveMemory(ctx, {
    scopeKind: 'role',
    scopeId: 'coder',
    trust: 'confirmed',
    key: 'git.commit_style',
    abstract: 'Role Style B',
    sourceKind: 'human',
    createdBy: 'alice',
  })
  saveMemory(ctx, {
    scopeKind: 'project',
    scopeId: 'acme/app',
    trust: 'confirmed',
    key: 'git.commit_style',
    abstract: 'Project Style C',
    sourceKind: 'human',
    createdBy: 'alice',
  })
  saveMemory(ctx, {
    scopeKind: 'plan',
    scopeId: '10',
    horizon: 'short',
    trust: 'confirmed',
    key: 'git.commit_style',
    abstract: 'Plan Style D',
    sourceKind: 'question',
    createdBy: 'alice',
  })

  const r1 = resolveEffectiveMemories(ctx.db, {
    worker: 'w-coder',
    role: 'coder',
    project: 'acme/app',
    planId: 10,
  })
  assert.equal(r1.confirmed.find((m) => m.key === 'git.commit_style')?.abstract, 'Plan Style D')
  assert.equal(r1.overridden.length, 4)

  const rNoPlan = resolveEffectiveMemories(ctx.db, {
    worker: 'w-coder',
    role: 'coder',
    project: 'acme/app',
  })
  assert.equal(
    rNoPlan.confirmed.find((m) => m.key === 'git.commit_style')?.abstract,
    'Project Style C',
  )

  const rRoleOnly = resolveEffectiveMemories(ctx.db, { worker: 'w-coder', role: 'coder' })
  assert.equal(
    rRoleOnly.confirmed.find((m) => m.key === 'git.commit_style')?.abstract,
    'Role Style B',
  )

  // Trust dominates scope: global `confirmed` MUST beat plan `note`.
  saveMemory(ctx, {
    scopeKind: 'global',
    trust: 'confirmed',
    key: 'git.push_policy',
    abstract: 'Never push without QA',
    sourceKind: 'human',
    createdBy: 'alice',
  })
  saveMemory(ctx, {
    scopeKind: 'plan',
    scopeId: '10',
    horizon: 'short',
    trust: 'note',
    key: 'git.push_policy',
    abstract: 'Agent suggests auto push',
    sourceKind: 'agent',
    createdBy: 'planner',
  })

  const rTrust = resolveEffectiveMemories(ctx.db, { planId: 10 })
  assert.equal(
    rTrust.confirmed.find((m) => m.key === 'git.push_policy')?.abstract,
    'Never push without QA',
  )
  assert.equal(
    rTrust.notes.find((m) => m.key === 'git.push_policy'),
    undefined,
  )

  // Low-trust agent note cannot overwrite same-scope confirmed memory (409).
  const blockedOverwrite = saveMemory(ctx, {
    scopeKind: 'global',
    trust: 'note',
    key: 'git.push_policy',
    abstract: 'Agent tries override',
    sourceKind: 'agent',
    createdBy: 'planner',
  })
  assert.equal(blockedOverwrite.ok, false)
  if (!blockedOverwrite.ok) assert.equal(blockedOverwrite.status, 409)
})

test('progressive disclosure injects key + abstract [+detail] only, and readVisibleMemory enforces scope visibility', (t) => {
  const ctx = makeMemCtx()
  t.after(() => ctx.db.close())

  const s1 = saveMemory(ctx, {
    scopeKind: 'project',
    scopeId: 'acme/app',
    trust: 'confirmed',
    key: 'verify.device',
    abstract: '优先使用真机 iPhone 16 Plus 验证',
    content: 'SECRET_DETAIL_UDID=00008140-XYZ; kill app cold start before screenshot',
    sourceKind: 'human',
    createdBy: 'alice',
  })
  assert.equal(s1.ok, true)

  const otherProj = saveMemory(ctx, {
    scopeKind: 'project',
    scopeId: 'acme/other',
    trust: 'confirmed',
    key: 'verify.other',
    abstract: 'Other repo device',
    content: 'CROSS_PROJECT_SECRET',
    sourceKind: 'human',
    createdBy: 'alice',
  })
  assert.equal(otherProj.ok, true)
  if (!otherProj.ok) return

  const resolved = resolveEffectiveMemories(ctx.db, { project: 'acme/app' })
  const adaptiveText = formatConfirmedMemoryAdaptiveText(resolved)
  assert.ok(adaptiveText.includes('verify.device'))
  assert.ok(adaptiveText.includes('[+detail]'))
  assert.equal(adaptiveText.includes('SECRET_DETAIL_UDID'), false)

  const readByKey = readVisibleMemory(ctx.db, { project: 'acme/app' }, { key: 'verify.device' })
  assert.equal(readByKey.ok, true)
  if (readByKey.ok) assert.match(readByKey.memory.content ?? '', /SECRET_DETAIL_UDID/)

  const crossScope = readVisibleMemory(ctx.db, { project: 'acme/app' }, { id: otherProj.memory.id })
  assert.equal(crossScope.ok, false)
})

test('Plan Q&A auto-writes plan memory + decision log, strips option prefixes, remembers long-term choice, and preserves ## 决策记录 on update_plan', async (t) => {
  assert.equal(stripRedundantOptionPrefix('A · 立刻真机复验'), '立刻真机复验')
  assert.equal(stripRedundantOptionPrefix('1. 先 hold'), '先 hold')
  assert.equal(stripRedundantOptionPrefix('① 只改本仓'), '只改本仓')

  const doc = '# 方案\n\n正文\n\n## 决策记录\n- [人工] 真机：确认真机核验\n'
  const merged = preserveDecisionLogSection(doc, '# 方案 V2\n\n新正文')
  assert.match(merged, /^# 方案 V2/)
  assert.match(merged, /## 决策记录/)
  assert.match(merged, /确认真机核验/)
  const mergedNoDup = preserveDecisionLogSection(doc, '# 方案 V2\n\n## 决策记录\n- 新决策')
  assert.equal(mergedNoDup.match(/## 决策记录/g)?.length, 1)

  let capturedQuestionId = ''
  let psEngine: any
  const ps = new ScriptedPlanSessions((engine, card: PlanCardEvent) => {
    psEngine = engine
    if (card.kind === 'human_message' && !capturedQuestionId) {
      const res = engine.askUserQuestion!(card.planId, {
        target: 'plan',
        whyBlocked: '需要确认复验真机与推送策略',
        title: '复验偏好确认',
        questions: [
          {
            id: 'device',
            prompt: '是否真机复验？',
            options: [
              { key: 'A', label: 'A · 立刻真机复验' },
              { key: 'B', label: 'B · 先不真机' },
            ],
          },
        ],
      })
      assert.equal(res.ok, true)
      if (res.ok) capturedQuestionId = res.questionId
    }
  })

  const workRoot = mkdtempSync(join(tmpdir(), 'sa-mem-planqa-'))
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    projects: [{ name: 'acme/ios', kind: 'local', path: workRoot }],
    sources: [],
    mainSession: new IgnoreRouter(),
    planSessions: ps,
    executor: new Runner({ agent: new ScriptedAgent(() => []), workRoot: dbPath + '.work' }),
    roles: ROLES,
  })
  t.after(() => hub.close())
  hub.users.add('alice', { admin: true })
  const p2 = hub.createPlan({
    title: 'Prefix & Remember Plan',
    project: 'acme/ios',
    bodyMarkdown: '# Plan\n\n步骤如下',
    status: 'pending_review',
    initiator: 'alice',
  })
  assert.equal(p2.ok, true)
  if (!p2.ok) return
  const execRes = hub.executePlan(p2.plan.id, { mode: 'auto', by: { login: 'alice', admin: true } })
  assert.equal(execRes.ok, true)
  hub.sendPlanMessage(p2.plan.id, { text: '请先确认', by: { login: 'alice', admin: true } })
  await hub.drain()
  assert.ok(capturedQuestionId)

  const qBefore = hub.listQuestions({ planId: p2.plan.id, status: 'pending' })
  assert.equal(qBefore.length, 1)
  // Redundant prefix stripped cleanly at question creation boundary!
  assert.equal(qBefore[0]!.questions[0]!.options![0]!.label, '立刻真机复验')
  assert.equal(qBefore[0]!.questions[0]!.options![1]!.label, '先不真机')

  const ans = hub.answerQuestion({
    questionId: capturedQuestionId,
    answers: [{ questionId: 'device', selectedKeys: ['A'] }],
    by: { login: 'alice', admin: true },
    remember: { scopeKind: 'project', key: 'verify.device' },
  })
  assert.equal(ans.ok, true)
  if (ans.ok) {
    assert.equal(ans.rememberedMemory?.scopeKind, 'project')
    assert.equal(ans.rememberedMemory?.scopeId, 'acme/ios')
    assert.equal(ans.rememberedMemory?.key, 'verify.device')
    assert.equal(ans.rememberedMemory?.horizon, 'long')
    assert.equal(ans.rememberedMemory?.trust, 'confirmed')
  }

  // Plan short-term confirmed memory uses a language-agnostic plan.q_* key (never hijacks verify.device),
  // while the explicit `remember` call persisted project:acme/ios verify.device!
  const planMems = hub.listMemories({ scopeKind: 'plan', scopeId: String(p2.plan.id) })
  assert.equal(
    planMems.some(
      (m) => m.key.startsWith('plan.q_device_') && m.horizon === 'short' && m.trust === 'confirmed',
    ),
    true,
  )
  assert.equal(
    planMems.some((m) => m.key === 'verify.device'),
    false,
  )

  const afterAns = hub.getPlan(p2.plan.id)!
  assert.match(afterAns.bodyMarkdown, /## 决策记录/)

  // Updating bodyMarkdown via PlanEngine.updatePlan (updatePlanInExecution) during execution must preserve ## 决策记录!
  assert.ok(psEngine)
  const upd = psEngine.updatePlan(p2.plan.id, {
    bodyMarkdown: '# Updated Plan Body\n\nNew instructions',
    changeKind: 'scope_change',
    changeSummary: 'update body',
  })
  assert.equal(upd.ok, true)
  const afterUpd = hub.getPlan(p2.plan.id)!
  assert.match(afterUpd.bodyMarkdown, /New instructions/)
  assert.match(afterUpd.bodyMarkdown, /## 决策记录/)
  assert.match(afterUpd.bodyMarkdown, /立刻真机复验/)
})

test('automatic Plan Q&A memory uses plan.q_* and never shadows global git.push_policy', async (t) => {
  let capturedQuestionId = ''
  const ps = new ScriptedPlanSessions((engine, card: PlanCardEvent) => {
    if (card.kind === 'human_message' && !capturedQuestionId) {
      const res = engine.askUserQuestion!(card.planId, {
        target: 'plan',
        whyBlocked: 'Confirm push timing for A1',
        title: 'Push A1 now?',
        questions: [
          {
            id: 'push_now',
            prompt: 'Should we push A1 now?',
            options: [
              { key: 'hold', label: 'Hold off for A1' },
              { key: 'push', label: 'Push now' },
            ],
          },
        ],
      })
      assert.equal(res.ok, true)
      if (res.ok) capturedQuestionId = res.questionId
    }
  })

  const workRoot = mkdtempSync(join(tmpdir(), 'sa-mem-planqa-push-'))
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    projects: [{ name: 'acme/ios', kind: 'local', path: workRoot }],
    sources: [],
    mainSession: new IgnoreRouter(),
    planSessions: ps,
    executor: new Runner({ agent: new ScriptedAgent(() => []), workRoot: dbPath + '.work' }),
    roles: ROLES,
  })
  t.after(() => hub.close())
  hub.users.add('alice', { admin: true })

  const globalPush = hub.saveMemory({
    scopeKind: 'global',
    trust: 'confirmed',
    key: 'git.push_policy',
    abstract: 'Always ask before pushing to remote',
    by: 'alice',
  })
  assert.equal(globalPush.ok, true)

  const planRes = hub.createPlan({
    title: 'One-off push decision plan',
    project: 'acme/ios',
    bodyMarkdown: '# Plan',
    status: 'pending_review',
    initiator: 'alice',
  })
  assert.equal(planRes.ok, true)
  if (!planRes.ok) return
  hub.executePlan(planRes.plan.id, { mode: 'auto', by: { login: 'alice', admin: true } })
  hub.sendPlanMessage(planRes.plan.id, { text: 'start', by: { login: 'alice', admin: true } })
  await hub.drain()
  assert.ok(capturedQuestionId)

  const ans = hub.answerQuestion({
    questionId: capturedQuestionId,
    answers: [{ questionId: 'push_now', selectedKeys: ['hold'] }],
    by: { login: 'alice', admin: true },
  })
  assert.equal(ans.ok, true)

  const planMems = hub.listMemories({ scopeKind: 'plan', scopeId: String(planRes.plan.id) })
  assert.equal(planMems.length, 1)
  assert.match(planMems[0]!.key, /^plan\.q_push_now_/)
  assert.equal(planMems[0]!.key === 'git.push_policy', false)

  const dbCheck = new DatabaseSync(dbPath, { readOnly: true })
  t.after(() => dbCheck.close())
  const resolved = resolveEffectiveMemories(dbCheck, {
    project: 'acme/ios',
    planId: planRes.plan.id,
  })
  assert.equal(
    resolved.confirmed.find((m) => m.key === 'git.push_policy')?.abstract,
    'Always ask before pushing to remote',
  )
  assert.equal(
    resolved.confirmed.find((m) => m.key === planMems[0]!.key)?.abstract,
    'Hold off for A1',
  )
})

test('anti-interruption: ask_user_question requires whyBlocked (ask_agent_question does not), notify blocked after ask_user_question, and auto-dismisses on supersede/message/close', async (t) => {
  const seenNotifyResults: string[] = []
  let mode: 'idle' | 'ask_and_notify' = 'idle'
  let askStep = 0
  let llmCalls = 0
  const { models } = await startStubLlm(t, (req) => {
    llmCalls++
    const last = req.messages[req.messages.length - 1]!
    const lastText = typeof last.content === 'string' ? last.content : JSON.stringify(last.content)
    if (mode === 'ask_and_notify') {
      if (askStep === 0) {
        askStep = 1
        return {
          type: 'tool',
          name: 'ask_user_question',
          args: {
            whyBlocked: '需要人工决定是否发布',
            title: '发布确认',
            context: '当前预发验证已全部通过，但生产发布窗口尚未确认，需要你决定是否立即发布。',
            questions: [
              {
                prompt: '是否发布？',
                options: [
                  { key: 'Y', label: '发布' },
                  { key: 'N', label: '暂不' },
                ],
              },
            ],
          },
        }
      }
      if (last.role === 'tool' && lastText.includes('questionId')) {
        return {
          type: 'tool',
          name: 'notify',
          args: {
            target: { kind: 'plan', planId: 1 },
            kind: 'reply',
            text: '我刚才发了问题：是否发布？',
          },
        }
      }
      if (last.role === 'tool' && lastText.includes('already posted an ask_user_question')) {
        seenNotifyResults.push(lastText)
        return { type: 'text', text: '已等待用户确认。' }
      }
    }
    return { type: 'text', text: 'done' }
  })

  const stubRoles: RoleConfig[] = [
    {
      name: 'planner',
      collaboration: 'solo',
      prompt: 'You are planner.',
      model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
      workers: [],
    },
  ]
  const planDir = mkdtempSync(join(tmpdir(), 'sa-mem-piplan-'))
  const planSessions = new PiPlanSessions({
    dir: planDir,
    roles: stubRoles,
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
    roles: stubRoles,
    planSessions,
    mainSession: new IgnoreRouter(),
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: planDir + '.work',
    }),
  })
  t.after(() => hub.close())
  hub.users.add('alice', { admin: true })

  const created = hub.createPlan({
    title: 'Anti-Interrupt Plan',
    orchestratorRole: 'planner',
    status: 'pending_review',
    initiator: 'alice',
  })
  assert.equal(created.ok, true)
  if (!created.ok) return
  const planId = created.plan.id

  const waitIdlePlan = async (minCalls: number) => {
    const db = new DatabaseSync(dbPath)
    try {
      for (let i = 0; i < 80; i++) {
        if (llmCalls >= minCalls) {
          const active = db
            .prepare('SELECT value FROM hub_state WHERE key = ?')
            .get(`plan_session_active:${planId}`)
          if (!active) return
        }
        await new Promise((r) => setTimeout(r, 25))
      }
    } finally {
      db.close()
    }
  }

  hub.executePlan(planId, { mode: 'auto', by: { login: 'alice', admin: true } })
  await hub.drain()
  await waitIdlePlan(1)

  mode = 'ask_and_notify'
  const beforeAskCalls = llmCalls
  hub.sendPlanMessage(planId, { text: '请推进下一步', by: { login: 'alice', admin: true } })
  await hub.drain()
  await waitIdlePlan(beforeAskCalls + 3)

  // Verify tool schemas directly: Router requires whyBlocked (context optional);
  // Role/PlanSession require both whyBlocked and context; ask_agent_question requires neither!
  const askUserSchema = obj(askUserQuestionFields) as { required?: string[] }
  const contextualAskUserSchema = obj(contextualAskUserQuestionFields) as { required?: string[] }
  const askAgentSchema = obj(baseQuestionFields) as { required?: string[] }
  assert.ok(askUserSchema.required?.includes('whyBlocked'))
  assert.equal(Boolean(askUserSchema.required?.includes('context')), false)
  assert.ok(contextualAskUserSchema.required?.includes('whyBlocked'))
  assert.ok(contextualAskUserSchema.required?.includes('context'))
  assert.equal(Boolean(askAgentSchema.required?.includes('whyBlocked')), false)
  assert.equal(Boolean(askAgentSchema.required?.includes('context')), false)

  // Verify notify in same turn after ask_user_question was blocked!
  assert.equal(seenNotifyResults.length, 1)
  assert.match(seenNotifyResults[0]!, /already posted an ask_user_question/)
  assert.equal(hub.listQuestions({ planId, status: 'pending' }).length, 1)

  // Sending a new human message auto-dismisses the older pending human question!
  mode = 'idle'
  const callsBefore = llmCalls
  hub.sendPlanMessage(planId, {
    text: '先直接继续跑真机，不要问了',
    by: { login: 'alice', admin: true },
  })
  await hub.drain()
  await waitIdlePlan(callsBefore + 1)
  assert.equal(hub.listQuestions({ planId, status: 'pending' }).length, 0)
  assert.equal(hub.listQuestions({ planId, status: 'dismissed' }).length, 1)
})

test('plan memory lifecycle: archive on accept/cancel/archive, propose + promote graduation, and worker context injection', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-mem-lifecycle-'))
  let scriptIdx = 0
  let engineRef: any
  const ps = new ScriptedPlanSessions((engine, card) => {
    engineRef = engine
    if (card.kind !== 'human_message') return
    scriptIdx++
    if (scriptIdx === 1) {
      const q1 = engine.askUserQuestion!(card.planId, {
        target: 'plan',
        whyBlocked: 'need choice 1',
        questions: [{ prompt: 'Q1?', options: [{ key: 'A', label: 'Opt A' }] }],
      })
      assert.equal(q1.ok, true)
      const q2 = engine.askUserQuestion!(card.planId, {
        target: 'plan',
        whyBlocked: 'need choice 2',
        questions: [{ prompt: 'Q2?', options: [{ key: 'A', label: 'Opt B' }] }],
      })
      assert.equal(q2.ok, true)
      // Save a plan note memory and propose its promotion!
      const saved = engine.saveMemory!(card.planId, {
        scopeKind: 'plan',
        key: 'env.simulator_udid',
        abstract: '使用已预装调试包的配置环境',
        content: 'Simulator iPhone 16 Pro UUID=ABC-123',
      })
      assert.equal(saved.ok, true)
      if (saved.ok) {
        const prop = engine.proposeMemoryPromotion!(card.planId, {
          sourceMemoryId: saved.memory.id,
          targetScopeKind: 'project',
          targetScopeId: 'acme/app',
          key: 'env.simulator_udid',
          abstract: '项目调试统一复用预装调试包配置',
          reason: '跨多个计划均可直接复用，减少重复构建时间',
        })
        assert.equal(prop.ok, true)
      }
    }
  })

  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    projects: [{ name: 'acme/app', kind: 'local', path: workRoot }],
    sources: [],
    mainSession: new IgnoreRouter(),
    planSessions: ps,
    executor: new Runner({ agent, workRoot: workRoot + '.run' }),
    roles: ROLES,
  })
  t.after(() => hub.close())
  hub.users.add('alice', { admin: true })

  // Save a confirmed project rule so worker context receives it alongside plan note.
  const projMem = hub.saveMemory({
    scopeKind: 'project',
    scopeId: 'acme/app',
    trust: 'confirmed',
    key: 'git.push_policy',
    abstract: '只落本地 commit，未复验禁止 push',
    by: 'alice',
  })
  assert.equal(projMem.ok, true)

  const plan = hub.createPlan({
    title: 'Lifecycle Plan',
    project: 'acme/app',
    status: 'pending_review',
    initiator: 'alice',
  })
  assert.equal(plan.ok, true)
  if (!plan.ok) return
  const planId = plan.plan.id
  hub.executePlan(planId, { mode: 'auto', by: { login: 'alice', admin: true } })

  hub.sendPlanMessage(planId, { text: '开始', by: { login: 'alice', admin: true } })
  await hub.drain()

  // Asking Q2 superseded Q1 -> Q1 auto-dismissed, only Q2 pending!
  assert.equal(hub.listQuestions({ planId, status: 'pending' }).length, 1)
  assert.equal(hub.listQuestions({ planId, status: 'dismissed' }).length, 1)

  // Worker memory context builder merges confirmed + note items cleanly.
  const dbPath = tempDbPath()
  const db2 = openStore(dbPath)
  t.after(() => db2.close())
  saveMemory(
    { db: db2, now: () => 1000 },
    {
      scopeKind: 'project',
      scopeId: 'acme/app',
      trust: 'confirmed',
      key: 'git.push_policy',
      abstract: '只落本地 commit',
      content: '等待真机核验通过再推送',
      sourceKind: 'human',
      createdBy: 'alice',
    },
  )
  saveMemory(
    { db: db2, now: () => 2000 },
    {
      scopeKind: 'plan',
      scopeId: '5',
      horizon: 'short',
      trust: 'note',
      key: 'env.port',
      abstract: '本地端口 8899',
      sourceKind: 'agent',
      createdBy: 'planner',
    },
  )
  const workerItems = buildWorkerMemoryContext(db2, { project: 'acme/app', planId: 5 })
  assert.equal(
    workerItems.some((i) => i.source === 'memory_confirmed' && /只落本地 commit/.test(i.text)),
    true,
  )
  assert.equal(
    workerItems.some((i) => i.source === 'memory_note' && /8899/.test(i.text)),
    true,
  )

  // Complete and accept plan -> Q2 auto-dismissed AND active plan memories become archived!
  assert.ok(engineRef)
  engineRef.completePlanForAcceptance(planId, { completionSummary: '全部完成' })
  const accepted = hub.acceptPlan(planId, { by: { login: 'alice', admin: true } })
  assert.equal(accepted.ok, true)
  assert.equal(hub.listQuestions({ planId, status: 'pending' }).length, 0)

  const planMemsAfterAccept = hub.listMemories({
    scopeKind: 'plan',
    scopeId: String(planId),
    includeArchived: true,
  })
  assert.equal(planMemsAfterAccept.length >= 1, true)
  assert.equal(
    planMemsAfterAccept.every((m) => m.status === 'archived'),
    true,
  )

  // Even after plan archived its active memories, pending promotion candidate can still be promoted to long + confirmed!
  const candidate = planMemsAfterAccept.find((m) => m.promotionProposal != null)!
  assert.ok(candidate)
  const promotedRes = hub.promoteMemory(candidate.id, {}, 'alice')
  assert.equal(promotedRes.ok, true)
  if (promotedRes.ok) {
    assert.equal(promotedRes.source.status, 'promoted')
    assert.equal(promotedRes.source.promotedToId, promotedRes.promoted.id)
    assert.equal(promotedRes.promoted.horizon, 'long')
    assert.equal(promotedRes.promoted.scopeKind, 'project')
    assert.equal(promotedRes.promoted.scopeId, 'acme/app')
    assert.equal(promotedRes.promoted.trust, 'confirmed')
  }
})

test('HTTP API, /api/v1/context?target=plan:<id>, WS hub.changed(memory), and control sa_memories work end to end', async (t) => {
  const h = await clientHub(t, {
    overrides: {
      projects: [
        { name: 'acme/app', kind: 'local', path: mkdtempSync(join(tmpdir(), 'sa-http-proj-')) },
      ],
    },
  })

  // Connect WebSocket to verify `hub.changed` events with `kind: 'memory'`.
  const ws = new WebSocket(
    `${h.url.replace(/^http/, 'ws')}/api/v1/ws?token=${encodeURIComponent(h.tokens.alice)}`,
  )
  await new Promise<void>((resolve, reject) => {
    ws.addEventListener('open', () => resolve(), { once: true })
    ws.addEventListener('error', (e) => reject(e), { once: true })
  })
  t.after(() => ws.close())
  const wsEvents: any[] = []
  ws.addEventListener('message', (ev) => {
    try {
      const msg = JSON.parse(String(ev.data))
      if (msg.event === 'hub.changed' && msg.kind === 'memory') wsEvents.push(msg)
    } catch {}
  })

  // Non-admin blocked from writing memory; allowed to read.
  const denied = await h.call(
    '/api/v1/memories/save',
    { scopeKind: 'global', key: 'git.push_policy', abstract: 'x' },
    h.tokens.bob,
  )
  assert.equal(denied.status, 403)

  const saved = await h.call('/api/v1/memories/save', {
    scopeKind: 'global',
    key: 'git.push_policy',
    abstract: '只提交到本地，等待复验再 push',
    content: '若用户未明确说出 push/发布，一律 hold',
  })
  assert.equal(saved.status, 200)
  assert.equal(saved.body.memory.trust, 'confirmed')
  const memId = saved.body.memory.id as number

  await new Promise((r) => setTimeout(r, 40))
  assert.ok(wsEvents.some((e) => e.kind === 'memory' && e.memoryId === memId))

  const listed = await h.call('/api/v1/memories', { query: 'push_policy' })
  assert.equal(listed.status, 200)
  assert.equal(listed.body.memories.length, 1)
  assert.ok(listed.body.standardKeys.some((k: any) => k.key === 'git.push_policy'))

  const detailRes = await h.call('/api/v1/memories/detail', { id: memId })
  assert.equal(detailRes.status, 200)
  assert.match(detailRes.body.memory.content, /hold/)

  // Verify /api/v1/context?target=plan:<id> exposes adaptive Confirmed Memories without leaking detail content!
  const p = await h.call('/api/v1/plans/create', {
    title: 'Inspect Plan Memory',
    project: 'acme/app',
    summary: 'summary',
    bodyMarkdown: '# Body',
  })
  assert.equal(p.status, 200)
  const planId = p.body.plan.id as number
  const ctxRes = await h.call('/api/v1/context', { target: `plan:${planId}` })
  assert.equal(ctxRes.status, 200)
  const adaptiveText = (ctxRes.body.context.adaptive.sections as any[])
    .map((s) => s.text)
    .join('\n')
  assert.match(adaptiveText, /git\.push_policy/)
  assert.equal(adaptiveText.includes('一律 hold'), false)

  // Save a note memory -> promote -> delete
  const noteRes = await h.call('/api/v1/memories/save', {
    scopeKind: 'plan',
    scopeId: String(planId),
    horizon: 'short',
    trust: 'note',
    key: 'verify.device',
    abstract: '用真机 A 验证',
  })
  assert.equal(noteRes.status, 200)
  const promRes = await h.call('/api/v1/memories/promote', {
    id: noteRes.body.memory.id,
    scopeKind: 'project',
    scopeId: 'acme/app',
    key: 'verify.device',
    abstract: '项目固定真机 A 验证',
  })
  assert.equal(promRes.status, 200)
  assert.equal(promRes.body.source.status, 'promoted')
  assert.equal(promRes.body.promoted.horizon, 'long')
  assert.equal(promRes.body.promoted.trust, 'confirmed')

  const delRes = await h.call('/api/v1/memories/delete', { id: memId })
  assert.equal(delRes.status, 200)
  assert.equal(delRes.body.deleted, true)

  // Test `sa_memories` control tool (direct low-risk plan/note save + L2 delete proposal confirm).
  let toolActionResult: any
  let confirmResult: any
  let h2PlanId = 0
  let h2TargetMemId = 0
  const mainWithControl: MainSession & { _engine?: SessionEngine } = {
    bind(engine: SessionEngine) {
      this._engine = engine
    },
    async route(cands) {
      const eng = this._engine!
      const c = cands[0]!
      if (eng.control) {
        const r = await eng.control.memories(c.triggerId, {
          action: 'save',
          scopeKind: 'plan',
          scopeId: String(h2PlanId),
          horizon: 'short',
          trust: 'note',
          key: 'plan.step_note',
          abstract: 'sa_memories note applied directly',
        })
        toolActionResult = r
        const delProp = await eng.control.memories(c.triggerId, {
          action: 'delete',
          id: h2TargetMemId,
        })
        confirmResult = delProp
      }
      eng.reply(c.threadId, '记忆已更新')
      return [{ triggerId: c.triggerId, decision: 'direct', note: 'control_direct' }]
    },
  }

  const h2 = await clientHub(t, { overrides: { mainSession: mainWithControl } })
  const p2Res = await h2.call('/api/v1/plans/create', {
    title: 'Control Mem Plan',
    summary: 's',
    bodyMarkdown: '# b',
  })
  assert.equal(p2Res.status, 200)
  h2PlanId = p2Res.body.plan.id as number
  const targetSaved = await h2.call('/api/v1/memories/save', {
    scopeKind: 'global',
    key: 'git.branch_policy',
    abstract: '禁止直接 force push',
  })
  assert.equal(targetSaved.status, 200)
  h2TargetMemId = targetSaved.body.memory.id as number

  const ask = await h2.call('/api/v1/ask', { text: '记一下计划笔记' })
  assert.equal(ask.status, 200)
  for (let i = 0; i < 40; i++) {
    const up = await h2.call('/api/v1/updates', { ref: ask.body.triggerId, after: 0, waitMs: 500 })
    if (up.body.settled) break
  }
  assert.equal(toolActionResult?.ok, true)
  assert.equal(toolActionResult?.status, 'applied')
  assert.equal(confirmResult?.ok, true)
  assert.equal(confirmResult?.status, 'proposal_created')
  const cRes = await h2.hub.confirmProposal(
    confirmResult.proposal.proposalId,
    { login: 'alice', admin: true },
    'gui',
  )
  assert.equal(cRes.ok, true)
  assert.equal(h2.hub.getMemory(h2TargetMemId)?.status, 'deleted')
  void orchestratorExtension
})

test('listMemoryRecords and /api/v1/memories support includeContent: false with SQL-derived hasContent, query matching, and slim payload size', async (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  const body4k = 'A'.repeat(4096)
  const now = 1_700_000_000_000
  for (let i = 0; i < 200; i++) {
    const content =
      i === 0 ? `secret-needle-udid-42 ${body4k}` : i === 1 ? '   ' : i === 2 ? undefined : body4k
    insertMemoryRow(db, {
      horizon: 'long',
      scopeKind: 'project',
      scopeId: `proj-${i % 10}`,
      trust: 'confirmed',
      key: `bench.key_${i}`,
      abstract: `Abstract summary ${i}`,
      content,
      status: i % 5 === 0 ? 'archived' : 'active',
      sourceKind: 'human',
      createdBy: 'alice',
      createdAt: now + i,
      updatedAt: now + i,
    })
  }

  // Default includeContent (true) preserves full content and does not add hasContent
  const fullRows = listMemoryRecords(db, { includeArchived: true, limit: 200 })
  assert.equal(fullRows.length, 200)
  const fullWithBody = fullRows.find((r) => r.key === 'bench.key_0')!
  assert.ok(fullWithBody.content?.includes('secret-needle-udid-42'))
  assert.equal(fullWithBody.hasContent, undefined)

  // includeContent: false omits content and computes hasContent in SQL
  const slimRows = listMemoryRecords(db, {
    includeArchived: true,
    includeContent: false,
    limit: 200,
  })
  assert.equal(slimRows.length, 200)
  for (const row of slimRows) {
    assert.equal(row.content, undefined, `expected content omitted for ${row.key}`)
    assert.equal(typeof row.hasContent, 'boolean')
  }
  assert.equal(slimRows.find((r) => r.key === 'bench.key_0')?.hasContent, true)
  assert.equal(slimRows.find((r) => r.key === 'bench.key_1')?.hasContent, false)
  assert.equal(slimRows.find((r) => r.key === 'bench.key_2')?.hasContent, false)
  assert.equal(slimRows.find((r) => r.key === 'bench.key_3')?.hasContent, true)

  // Query still searches inside content even when includeContent: false
  const queried = listMemoryRecords(db, {
    includeArchived: true,
    includeContent: false,
    query: 'secret-needle-udid-42',
  })
  assert.equal(queried.length, 1)
  assert.equal(queried[0].key, 'bench.key_0')
  assert.equal(queried[0].content, undefined)
  assert.equal(queried[0].hasContent, true)

  // Payload size benchmark: 200 memories with ~4 KB bodies drop dramatically
  const fullBytes = Buffer.byteLength(JSON.stringify({ memories: fullRows }), 'utf8')
  const slimBytes = Buffer.byteLength(JSON.stringify({ memories: slimRows }), 'utf8')
  assert.ok(fullBytes > 800_000, `expected full payload > 800 KB, got ${fullBytes} bytes`)
  assert.ok(slimBytes < 100_000, `expected slim payload < 100 KB, got ${slimBytes} bytes`)

  // HTTP /api/v1/memories route respects includeContent: false while defaulting to true
  const h = await clientHub(t)
  const savedWithBody = await h.call('/api/v1/memories/save', {
    scopeKind: 'global',
    key: 'verify.device',
    abstract: 'Use physical iPhone 16',
    content: 'UDID=00008140-XYZ detailed verification note',
  })
  assert.equal(savedWithBody.status, 200)
  const savedWithoutBody = await h.call('/api/v1/memories/save', {
    scopeKind: 'global',
    key: 'git.push_policy',
    abstract: 'No force push',
  })
  assert.equal(savedWithoutBody.status, 200)

  const defaultRes = await h.call('/api/v1/memories', {})
  assert.equal(defaultRes.status, 200)
  const defaultMems = defaultRes.body.memories as Array<Record<string, unknown>>
  assert.equal(
    defaultMems.find((m) => m.key === 'verify.device')?.content,
    'UDID=00008140-XYZ detailed verification note',
  )

  const slimRes = await h.call('/api/v1/memories', { includeContent: false })
  assert.equal(slimRes.status, 200)
  const slimMems = slimRes.body.memories as Array<Record<string, unknown>>
  const slimDevice = slimMems.find((m) => m.key === 'verify.device')!
  const slimPush = slimMems.find((m) => m.key === 'git.push_policy')!
  assert.equal('content' in slimDevice, false)
  assert.equal(slimDevice.hasContent, true)
  assert.equal('content' in slimPush, false)
  assert.equal(slimPush.hasContent, false)

  // Free-text query via HTTP matches content while keeping payload slim
  const searchRes = await h.call('/api/v1/memories', {
    query: '00008140-XYZ',
    includeContent: false,
  })
  assert.equal(searchRes.status, 200)
  const searchMems = searchRes.body.memories as Array<Record<string, unknown>>
  assert.equal(searchMems.length, 1)
  assert.equal(searchMems[0].key, 'verify.device')
  assert.equal('content' in searchMems[0], false)
  assert.equal(searchMems[0].hasContent, true)

  // /api/v1/memories/detail hydrates full content
  const detailRes = await h.call('/api/v1/memories/detail', { id: slimDevice.id })
  assert.equal(detailRes.status, 200)
  assert.equal(detailRes.body.memory.content, 'UDID=00008140-XYZ detailed verification note')
})

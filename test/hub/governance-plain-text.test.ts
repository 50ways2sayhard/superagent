import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  formatGovernancePlainText,
  formatProposalPlainText,
} from '../../src/hub/control/plain-text.ts'
import type {
  ControlActionReceipt,
  ControlProposalCardPayload,
} from '../../src/hub/control/proposals.ts'
import type { UiActionLink } from '../../src/hub/control/ui-actions.ts'
import type { ConversationItem } from '../../src/hub/store/conversation.ts'
import { formatQuestionPlainText } from '../../src/hub/orchestration/questions.ts'
import { openHub } from '../../src/hub/hub.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { RouteDecision, SessionEngine } from '../../src/hub/session/types.ts'
import type { RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { Source, SourceEvent } from '../../src/domain/source.ts'
import type { ChannelAddress, Translation, Trigger } from '../../src/domain/trigger.ts'
import { DEFAULT_SETTINGS, type RoleConfig } from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import type { IntegrationManagerPort, IntegrationConfig } from '../../src/domain/integration.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'

interface RecordingEvent extends SourceEvent {
  payload: {
    id: string
    threadId: string
    text: string
    actor?: string
  }
}

class RecordingSource implements Source<RecordingEvent> {
  readonly name: string
  readonly capabilities = { humanChannel: true }
  readonly sent: { address: ChannelAddress; body: string }[] = []

  constructor(name: string) {
    this.name = name
  }

  translate(event: RecordingEvent): Translation {
    const p = event.payload
    const trigger: Trigger = {
      id: p.id,
      source: this.name,
      kind: 'message',
      threadId: p.threadId,
      threadUrl: `${this.name}://${p.threadId}`,
      guidance: 'External channel thread.',
      actor: { login: p.actor ?? 'alice', human: true },
      addressed: 'direct',
      text: p.text,
      channel: { source: this.name, thread: p.threadId },
      meta: {},
    }
    return { kind: 'trigger', trigger }
  }

  async send(address: ChannelAddress, body: string): Promise<void> {
    this.sent.push({ address, body })
  }

  resolveArtifact(): null {
    return null
  }
}

class ToolCallingSession implements MainSession {
  engine!: SessionEngine
  onRoute?: (
    c: Candidate,
    engine: SessionEngine,
  ) => Promise<RouteDecision[] | void> | RouteDecision[] | void

  bind(e: SessionEngine) {
    this.engine = e
  }

  async route(candidates: Candidate[]): Promise<Route[]> {
    for (const c of candidates) {
      const decisions = (await this.onRoute?.(c, this.engine)) ?? [
        { triggerId: c.triggerId, decision: 'accept' as const },
      ]
      if (decisions.length) this.engine.route(decisions)
    }
    return candidates.map((c) => {
      const d = this.engine.decisionFor(c.triggerId)!
      return {
        triggerId: c.triggerId,
        decision: d.decision,
        ...(d.note ? { note: d.note } : {}),
      } as Route
    })
  }
}

const PROFILES: ProfileInfo[] = [
  {
    id: 'claude-default',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    capabilities: ['tools:write'],
    model: 'claude-sonnet-4-5',
    satisfies: ['coder.high'],
  },
]

const ROLES: RoleConfig[] = [
  {
    name: 'coder',
    prompt: 'Write clean code.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-4-5' },
    workers: ['claude-default'],
    collaboration: 'solo',
  },
]

test('formatProposalPlainText and formatGovernancePlainText format proposals, receipts, and UI links', () => {
  const pendingCard: ControlProposalCardPayload = {
    proposalId: 'prop-abc',
    domain: 'settings',
    action: 'update',
    riskLevel: 'L2',
    status: 'pending',
    summary: 'Switch default capability class to coder.high',
    diff: { items: [{ field: 'defaultClass', before: 'coder.fast', after: 'coder.high' }] },
    sourceTicketId: 'T-42',
    createdAt: 1_000,
    expiresAt: 61_000,
  }
  const appliedCard: ControlProposalCardPayload = {
    ...pendingCard,
    proposalId: 'prop-done',
    status: 'applied',
  }
  const receipt: ControlActionReceipt = {
    domain: 'projects',
    action: 'save',
    target: 'demo-repo',
    summary: 'Saved project demo-repo',
    proposalId: 'prop-done',
  }
  const link: UiActionLink = {
    kind: 'open_file',
    label: 'README.md',
    payload: { path: '/workspace/README.md' },
  }

  const single = formatProposalPlainText(pendingCard)
  assert.match(single, /\[Proposal prop-abc\] settings\.update \(risk: L2, status: pending\)/)
  assert.match(single, /Ticket: T-42/)
  assert.match(single, /Summary: Switch default capability class to coder\.high/)
  assert.match(single, /Approve: superagent proposal confirm prop-abc/)
  assert.match(single, /Cancel: superagent proposal cancel prop-abc/)

  const applied = formatProposalPlainText(appliedCard)
  assert.doesNotMatch(applied, /superagent proposal confirm/)

  const block = formatGovernancePlainText({
    proposalCards: [pendingCard],
    actionReceipts: [receipt],
    uiLinks: [link],
  })
  assert.ok(block.includes('[Proposal prop-abc]'))
  assert.ok(
    block.includes('[Receipt] projects.save (demo-repo) [prop-done]: Saved project demo-repo'),
  )
  assert.ok(block.includes('[Link] [open_file] README.md (/workspace/README.md)'))

  assert.equal(formatGovernancePlainText({}), '')
})

test('formatQuestionPlainText includes questionId, English labels, and answer command without Chinese punctuation', () => {
  const plain = formatQuestionPlainText({
    questionId: 'q-123',
    title: 'Deployment Options',
    context: 'Choose targets before rollout.',
    questions: [
      {
        id: 'env',
        prompt: 'Select target environments',
        multiSelect: true,
        options: [
          { key: 'a', label: 'Staging', description: 'Pre-production' },
          { key: 'b', label: 'Production' },
        ],
      },
    ],
  })

  assert.match(plain, /^\*\*Deployment Options\*\*\n\nChoose targets before rollout\./)
  assert.match(plain, /Select target environments \(multi-select\)/)
  assert.match(plain, /  - a: Staging — Pre-production/)
  assert.match(plain, /  - b: Production/)
  assert.match(plain, /Question ID: q-123/)
  assert.match(plain, /Answer via CLI: superagent question answer q-123/)
  assert.doesNotMatch(plain, /[（）：]/)
})

test('router reply appends plain-text governance block for non-GUI channels while preserving GUI conversation payload', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-gov-reply-'))
  t.after(() => rmSync(workRoot, { recursive: true, force: true }))

  const cli = new RecordingSource('cli')
  const gui = new RecordingSource('gui')
  const sources: Source[] = [cli as Source, gui as Source]

  const runner = new Runner({
    agents: { 'claude-default': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })

  let createdProposalId = ''
  const session = new ToolCallingSession()
  session.onRoute = async (cand, engine) => {
    const ctrl = engine.control!
    // L1 action -> records an actionReceipt
    const receiptRes = await ctrl.settings(cand.triggerId, {
      action: 'set_auto_archive',
      autoArchiveDays: 14,
    })
    assert.equal(receiptRes.ok, true)

    // L2/confirm action -> creates a pending proposalCard
    const propRes = await ctrl.settings(cand.triggerId, {
      action: 'pause',
      reason: 'Scheduled maintenance',
    })
    assert.equal(propRes.ok, true)
    assert.equal(propRes.status, 'proposal_created')
    const prop = propRes.proposal as ControlProposalCardPayload
    createdProposalId = prop.proposalId

    // UI action -> records a uiLink
    const uiRes = await ctrl.ui(cand.triggerId, {
      action: 'navigate',
      section: 'projects',
      label: 'Projects',
    })
    assert.equal(uiRes.ok, true)

    engine.reply(cand.threadId, 'Please review the proposed settings change.')
    return [{ triggerId: cand.triggerId, decision: 'direct' }]
  }

  const hub = openHub({
    dbPath: tempDbPath(),
    sources,
    mainSession: session,
    executor: runner,
    allowlist: ['alice'],
    roles: ROLES,
    settings: {
      ...DEFAULT_SETTINGS,
      defaultClass: 'coder.high',
    },
  })
  t.after(() => hub.close())

  // Make alice an admin so control actions are authorized.
  hub.users.add('alice', { admin: true })

  // 1) Non-GUI channel (cli)
  hub.receive({
    source: 'cli',
    payload: {
      id: 'cli-trig-1',
      threadId: 'cli-th-1',
      text: 'Update settings',
      actor: 'alice',
    },
  } as RecordingEvent)
  await hub.drain()

  assert.equal(cli.sent.length, 1)
  const sentBody = cli.sent[0]!.body
  assert.ok(sentBody.startsWith('Please review the proposed settings change.\n\n'))
  assert.ok(sentBody.includes(`[Proposal ${createdProposalId}]`))
  assert.ok(sentBody.includes(`superagent proposal confirm ${createdProposalId}`))
  assert.ok(sentBody.includes(`superagent proposal cancel ${createdProposalId}`))
  assert.ok(sentBody.includes('[Receipt] settings.set_auto_archive'))
  assert.ok(sentBody.includes('[Link] [navigate]') && sentBody.includes('(projects)'))

  // GUI conversation store keeps raw text + structured proposalCard/actionReceipts/uiLinks without duplication.
  const convAfterSlack: ConversationItem[] = hub.apiDeps.queries.readConversationPage({
    after: 0,
    to: 'main',
  }).items
  const routerItemsAfterSlack = convAfterSlack.filter((i) => i.speaker === 'router')
  assert.equal(routerItemsAfterSlack.length, 1)
  assert.equal(routerItemsAfterSlack[0]!.text, 'Please review the proposed settings change.')
  assert.equal(routerItemsAfterSlack[0]!.proposalCard?.proposalId, createdProposalId)
  assert.ok((routerItemsAfterSlack[0]!.actionReceipts?.length ?? 0) >= 1)
  assert.equal(routerItemsAfterSlack[0]!.uiLinks?.length, 1)

  // 2) GUI channel does not get plain-text governance block appended to outbox body.
  hub.receive({
    source: 'gui',
    payload: {
      id: 'gui-trig-1',
      threadId: 'gui-th-1',
      text: 'Update settings from GUI',
      actor: 'alice',
    },
  } as RecordingEvent)
  await hub.drain()

  assert.equal(gui.sent.length, 1)
  assert.equal(gui.sent[0]!.body, 'Please review the proposed settings change.')
})

test('worker-created proposal notifies originating non-GUI ticket channel via outbox without duplicating GUI conversation', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-gov-worker-prop-'))
  t.after(() => rmSync(workRoot, { recursive: true, force: true }))

  const slack = new RecordingSource('slack')
  const gui = new RecordingSource('gui')
  const sources: Source[] = [slack as Source, gui as Source]

  const runner = new Runner({
    agents: { 'claude-default': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })

  const fakeIntegration = {
    id: 'github-mcp',
    name: 'GitHub MCP',
    kind: 'mcp',
    enabled: false,
    settings: { accessMode: 'read_only' },
  } as unknown as IntegrationConfig
  const integrations = {
    list: () => [fakeIntegration],
    get: (id: string) => (id === 'github-mcp' ? fakeIntegration : undefined),
    subscribeChanged: () => () => {},
  } as unknown as IntegrationManagerPort

  const createdProposalIds: string[] = []
  let roleEngine!: RoleEngine
  const roleSessions: RoleSessions = {
    bind(e) {
      roleEngine = e
    },
    async send(card) {
      const res = roleEngine.requestMcpAccess!(card.ticketId, card.role, {
        integrationId: 'github-mcp',
        reason: 'Need GitHub access to inspect PR status',
        enableServer: true,
      })
      assert.equal(res.ok, true)
      if (res.ok) createdProposalIds.push(res.proposalId)
    },
  }

  const session = new ToolCallingSession()
  session.onRoute = (cand, engine) => {
    engine.reply(cand.threadId, `Opening ticket for ${cand.triggerId}`)
    return [{ triggerId: cand.triggerId, decision: 'accept', role: 'coder', note: 'Handle task' }]
  }

  const hub = openHub({
    dbPath: tempDbPath(),
    sources,
    mainSession: session,
    executor: runner,
    allowlist: ['alice'],
    roles: [{ ...ROLES[0]!, collaboration: 'delegate' }],
    roleSessions,
    integrations,
    settings: {
      ...DEFAULT_SETTINGS,
      defaultClass: 'coder.high',
    },
  })
  t.after(() => hub.close())

  // 1) Non-GUI ticket (slack) -> worker creates proposal -> slack receives plain-text notification
  hub.receive({
    source: 'slack',
    payload: { id: 'slack-worker-1', threadId: 'slack-th-w1', text: 'Check PR', actor: 'alice' },
  } as RecordingEvent)
  await hub.drain()

  assert.equal(createdProposalIds.length, 1)
  const slackPropId = createdProposalIds[0]!
  const proposalDeliveries = slack.sent.filter((m) => m.body.includes(`[Proposal ${slackPropId}]`))
  assert.equal(proposalDeliveries.length, 1)
  assert.match(proposalDeliveries[0]!.body, /risk: L2/)
  assert.match(proposalDeliveries[0]!.body, /Summary:/)
  assert.match(
    proposalDeliveries[0]!.body,
    new RegExp(`superagent proposal confirm ${slackPropId}`),
  )
  assert.match(proposalDeliveries[0]!.body, new RegExp(`superagent proposal cancel ${slackPropId}`))

  // Conversation store must have exactly 1 entry for this proposal (not duplicated by deliverOutboxRow).
  const convMain: ConversationItem[] = hub.apiDeps.queries.readConversationPage({
    after: 0,
    to: 'main',
  }).items
  const matchingConv = convMain.filter(
    (i) =>
      i.proposalCards?.some((p) => p.proposalId === slackPropId) ||
      i.text.includes(`[Proposal ${slackPropId}]`),
  )
  assert.equal(matchingConv.length, 1)

  // 2) GUI ticket -> worker creates proposal -> GUI source does NOT receive outbox proposal notification
  hub.receive({
    source: 'gui',
    payload: {
      id: 'gui-worker-1',
      threadId: 'gui-th-w1',
      text: 'Check PR from GUI',
      actor: 'alice',
    },
  } as RecordingEvent)
  await hub.drain()

  assert.equal(createdProposalIds.length, 2)
  const guiPropId = createdProposalIds[1]!
  const guiProposalDeliveries = gui.sent.filter((m) => m.body.includes(`[Proposal ${guiPropId}]`))
  assert.equal(guiProposalDeliveries.length, 0)
})

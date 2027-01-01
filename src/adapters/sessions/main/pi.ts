// PiMainSession: the main session on pi-durable. One long-lived root conversation on
// SQLite storage; candidates go in as input submissions (`whenBusy: "steer"`, requestId
// = triggerId makes redelivery idempotent). The session's tools apply decisions through
// the bound SessionEngine; route() steers the candidates and waits for them to land.
import { withCancel } from '@earendil-works/chord/context'
import type { Models } from '@earendil-works/pi-ai/models'
import type {
  Conversation,
  EntryId,
  Harness,
  HarnessSettings,
  Submission,
  SubmissionId,
} from '@earendil-works/pi-durable'
import type {
  Candidate,
  MainSession,
  MainSessionModel,
  RelayCard,
  Route,
} from '../../../hub/session/main-session.ts'
import type { SessionEngine } from '../../../hub/session/types.ts'
import type { LiveSessionContextMetrics } from '../../../protocol/context.ts'
import {
  PI_BACKGROUND_CTX,
  formatSubmissionDetail,
  inspectConversationContext,
  openPiConversation,
  type PiSqliteStorage,
} from '../shared/pi-host.ts'
import { orchestratorExtension } from './tools.ts'
import { PrefixWindowFreezer } from '../shared/prefix-freeze.ts'

const ctx = PI_BACKGROUND_CTX

export class PiMainSession implements MainSession {
  private dir: string
  private models: Models
  private model: MainSessionModel
  private cwd: string
  private settings: HarnessSettings
  private onReport: (report: unknown) => void
  private engine: SessionEngine | undefined
  private storage: PiSqliteStorage | undefined
  private harness: Harness | undefined
  private root: Conversation | undefined
  private evalCalledFor = new Set<string>()
  private repliedThreads = new Set<string>()
  private activeWaiters = new Set<() => void>()
  private activeCandidateTurns = 0
  private idleListeners = new Set<() => void>()
  private lastBriefHeadId: EntryId | null | undefined = undefined
  private prefixFreezer = new PrefixWindowFreezer()

  constructor(opts: {
    dir: string
    models: Models
    model: MainSessionModel
    cwd: string
    settings?: HarnessSettings
    onReport?: (report: unknown) => void
  }) {
    this.dir = opts.dir
    this.models = opts.models
    this.model = opts.model
    this.cwd = opts.cwd
    this.settings = opts.settings ?? {}
    this.onReport = opts.onReport ?? (() => {})
  }

  // The Hub binds its Engine facade right after building its Ctx; tools read it lazily
  // at call time, so bind may come before or after open().
  bind(engine: SessionEngine) {
    this.engine = engine
  }

  private requireEngine(): SessionEngine {
    if (!this.engine) throw new Error('main session is not bound to an engine')
    return this.engine
  }

  async open(): Promise<void> {
    const getEngine = () => this.engine
    const extension = orchestratorExtension(
      {
        route: (d) => this.requireEngine().route(d),
        evalContext: (t) => {
          this.evalCalledFor.add(t)
          return this.requireEngine().evalContext(t)
        },
        evalImages: async (t) => (await this.requireEngine().evalImages?.(t)) ?? [],
        reportContext: (r) => this.requireEngine().reportContext(r),
        deliver: (r, x) => this.requireEngine().deliver(r, x),
        deliverBatch: (args) =>
          this.requireEngine().deliverBatch?.(args) ?? {
            delivered: [],
            deduped: [],
            rejected: args.items.map((i) => ({
              reportId: i.reportId,
              why: 'deliver_batch unavailable',
            })),
          },
        reply: (t, x) => {
          this.repliedThreads.add(t)
          return this.requireEngine().reply(t, x)
        },
        askUserQuestion: (args) => {
          const res = this.requireEngine().askUserQuestion?.(args) ?? {
            ok: false as const,
            error: 'ask_user_question unavailable',
          }
          return res
        },
        answerAgentQuestion: (args) =>
          this.requireEngine().answerAgentQuestion?.(args) ?? {
            ok: false as const,
            error: 'answer_agent_question unavailable',
          },
        declineAgentQuestion: (args) =>
          this.requireEngine().declineAgentQuestion?.(args) ?? {
            ok: false as const,
            error: 'decline_agent_question unavailable',
          },
        readNotice: (noticeId) =>
          this.requireEngine().readNotice?.(noticeId) ?? {
            ok: false,
            error: 'read_notice unavailable',
          },
        settleNotice: (args) =>
          this.requireEngine().settleNotice?.(args) ?? {
            ok: false,
            error: 'settle_notice unavailable',
          },
        notifySession: (args) =>
          this.requireEngine().notifySession?.(args) ?? {
            ok: false,
            error: 'notify_session unavailable',
          },
        readMessage: (args) =>
          this.requireEngine().readMessage?.(args) ?? { error: 'read_message unavailable' },
        searchConversation: (args) =>
          this.requireEngine().searchConversation?.(args) ?? {
            ok: false,
            error: 'conversation_search unavailable',
          },
        readConversation: (args) =>
          this.requireEngine().readConversation?.(args) ?? {
            ok: false,
            error: 'conversation_read unavailable',
          },
        readPlan: (ref) => this.requireEngine().readPlan?.(ref) ?? { error: 'plans unavailable' },
        executePlan: (args) =>
          this.requireEngine().executePlan?.(args) ?? { ok: false, error: 'plans unavailable' },
        startPlanBacklog: (args) =>
          this.requireEngine().startPlanBacklog?.(args) ?? {
            ok: false,
            error: 'plans unavailable',
          },
        revisePlan: (args) =>
          this.requireEngine().revisePlan?.(args) ?? { ok: false, error: 'plans unavailable' },
        createPlanSession: (args) =>
          this.requireEngine().createPlanSession?.(args) ?? {
            ok: false,
            error: 'plan sessions unavailable',
          },
        forwardToPlan: (args) =>
          this.requireEngine().forwardToPlan?.(args) ?? {
            ok: false,
            error: 'plan sessions unavailable',
          },
        canAskStructuredQuestion: (triggerId) =>
          this.requireEngine().canAskStructuredQuestion?.(triggerId) ?? false,
        latestQueuedTriggerForThread: (threadId) =>
          this.requireEngine().latestQueuedTriggerForThread?.(threadId),
        recordGuardEvent: (kind, meta) => this.requireEngine().recordGuardEvent?.(kind, meta),
        confirmedMemorySection: () => this.requireEngine().confirmedMemorySection?.(),
        buildBrief: () => this.requireEngine().buildBrief?.() ?? '',
        get control() {
          return getEngine()?.control
        },
        decisionFor: () => undefined,
      },
      {
        onToolActivity: () => {
          for (const touch of this.activeWaiters) touch()
        },
        prefixFreezer: this.prefixFreezer,
      },
    )
    const opened = await openPiConversation({
      dbPath: `${this.dir}/session.sqlite`,
      cwd: this.cwd,
      models: this.models,
      model: this.model,
      extension,
      settings: this.settings,
      onReport: this.onReport,
    })
    this.storage = opened.storage
    this.harness = opened.harness
    this.root = opened.root
  }

  isBusy(): boolean {
    return this.activeCandidateTurns > 0
  }

  onIdle(fn: () => void): () => void {
    this.idleListeners.add(fn)
    return () => {
      this.idleListeners.delete(fn)
    }
  }

  private async ensureBriefAfterHeadChange(): Promise<void> {
    if (!this.root) return
    try {
      if (this.engine?.confirmedMemorySection) {
        await this.prefixFreezer.syncBeforeTurn(
          this.root,
          [
            {
              key: 'adaptive_memories',
              label: 'Confirmed Memories',
              readLive: () => this.engine?.confirmedMemorySection?.(),
            },
          ],
          ctx,
        )
      }
      if (!this.engine?.buildBrief && !this.engine?.prepareBriefSnapshot) return
      const view = await this.root.context(ctx)
      const headId = view.head?.id ?? null
      const needsWarmStart = view.entries.length === 0 && this.lastBriefHeadId === undefined
      const needsPostCompact =
        headId !== null &&
        headId !== this.lastBriefHeadId &&
        !view.entries.some(
          (e) =>
            e.kind === 'sa.brief' &&
            e.data &&
            typeof e.data === 'object' &&
            (e.data as { headId?: number | null }).headId === headId,
        )
      this.lastBriefHeadId = headId
      if (needsWarmStart || needsPostCompact) {
        if (this.engine.prepareBriefSnapshot) {
          const snapshot = this.engine.prepareBriefSnapshot()
          if (!snapshot.brief.trim()) return
          await this.root.submit(
            {
              type: 'write',
              requestId: `brief:${headId ?? 'init'}`,
              entry: {
                kind: 'sa.brief',
                data: { headId },
                model: [
                  {
                    role: 'user',
                    content: [{ type: 'text', text: `[Hub L0 State Brief]\n${snapshot.brief}` }],
                    timestamp: Date.now(),
                  },
                ],
              },
            },
            ctx,
          )
          this.engine.commitBriefBaseline?.(snapshot)
          return
        }
        const brief = this.engine.buildBrief?.().trim() ?? ''
        if (!brief) return
        await this.root.submit(
          {
            type: 'write',
            requestId: `brief:${headId ?? 'init'}`,
            entry: {
              kind: 'sa.brief',
              data: { headId },
              model: [
                {
                  role: 'user',
                  content: [{ type: 'text', text: `[Hub L0 State Brief]\n${brief}` }],
                  timestamp: Date.now(),
                },
              ],
            },
          },
          ctx,
        )
        return
      }
      const delta = this.engine.prepareStateDelta?.()
      if (!delta) return
      if (delta.needsFullBrief) {
        const snapshot = this.engine.prepareBriefSnapshot?.()
        if (!snapshot?.brief.trim()) return
        await this.root.submit(
          {
            type: 'write',
            requestId: `brief:${headId ?? 'init'}:resync:${delta.preparedAt}`,
            entry: {
              kind: 'sa.brief',
              data: { headId },
              model: [
                {
                  role: 'user',
                  content: [{ type: 'text', text: `[Hub L0 State Brief]\n${snapshot.brief}` }],
                  timestamp: Date.now(),
                },
              ],
            },
          },
          ctx,
        )
        this.engine.commitBriefBaseline?.(snapshot)
        return
      }
      if (!delta.text) return
      await this.root.submit(
        {
          type: 'write',
          requestId: `state_delta:${headId ?? 'init'}:${delta.preparedAt}:${delta.hash}`,
          entry: {
            kind: 'sa.state_delta',
            data: {
              headId,
              preparedAt: delta.preparedAt,
              pendingCount: delta.pendingCount,
              upserts: delta.deliveredUpserts.length,
              deletes: delta.deliveredDeletes.length,
            },
            model: [
              {
                role: 'user',
                content: [{ type: 'text', text: delta.text }],
                timestamp: Date.now(),
              },
            ],
          },
        },
        ctx,
      )
      this.engine.advanceStateBaseline?.(delta)
    } catch {
      // Brief/delta injection must never block candidate routing or relay delivery.
    }
  }

  async compact(instructions?: string): Promise<void> {
    if (!this.root || !this.harness) throw new Error('main session is not open')
    const headBefore = (await this.root.context(ctx)).head?.id ?? null
    const taskId = await this.root.compact(instructions?.trim() || undefined, ctx)
    const settled = await this.harness.waitForTask(taskId, ctx)
    if (settled.state.outcome.status === 'failed') {
      throw new Error(settled.state.outcome.error.message)
    }
    if (settled.state.outcome.status === 'completed') {
      const res = settled.state.outcome.result as { submissionId?: SubmissionId } | undefined
      if (res?.submissionId !== undefined) {
        const sub = await this.harness.submission(res.submissionId, ctx)
        await sub?.wait(ctx)
      }
    }
    const headAfter = (await this.root.context(ctx)).head?.id ?? null
    if (headAfter !== headBefore) {
      this.engine?.resetStateBaseline?.()
    }
    await this.ensureBriefAfterHeadChange()
  }

  async route(candidates: Candidate[]): Promise<Route[]> {
    if (!this.root) throw new Error('main session is not open')
    if (!candidates.length) return []
    const engine = this.requireEngine()
    await this.ensureBriefAfterHeadChange()
    this.activeCandidateTurns += 1
    try {
      const submitted: { triggerId: string; threadId: string; sub: Submission }[] = []
      for (const cand of candidates) {
        const card = {
          kind: 'candidate',
          triggerId: cand.triggerId,
          threadId: cand.threadId,
          strength: cand.strength,
          actor: cand.actor,
          rules: cand.rules ?? [],
        }
        const sub = await this.root.submit(
          {
            type: 'input',
            content: JSON.stringify(card),
            requestId: cand.triggerId,
            whenBusy: 'steer',
            entry: { kind: 'sa.candidate', data: card as never },
          },
          ctx,
        )
        submitted.push({ triggerId: cand.triggerId, threadId: cand.threadId, sub })
      }
      const waitMs = engine.evalWaitMs ?? 120_000
      const readAnswerText = async (answerId: EntryId): Promise<string> => {
        if (!this.storage) return ''
        try {
          const res = await this.storage.entry(answerId, ctx)
          return extractAssistantText(res?.entry ?? res)
        } catch {
          return ''
        }
      }
      return await Promise.all(
        submitted.map(async (item) => {
          try {
            return await waitForCandidate(
              engine,
              item.triggerId,
              item.threadId,
              item.sub,
              waitMs,
              {
                wasEvalCalled: () => this.evalCalledFor.has(item.triggerId),
                wasReplied: () => this.repliedThreads.has(item.threadId),
                readAnswerText,
              },
              (touch) => {
                this.activeWaiters.add(touch)
                return () => this.activeWaiters.delete(touch)
              },
            )
          } finally {
            this.evalCalledFor.delete(item.triggerId)
            this.repliedThreads.delete(item.threadId)
          }
        }),
      )
    } finally {
      this.activeCandidateTurns = Math.max(0, this.activeCandidateTurns - 1)
      if (this.activeCandidateTurns === 0) {
        for (const fn of [...this.idleListeners]) {
          try {
            fn()
          } catch {
            // idle listeners must not break route settlement
          }
        }
      }
    }
  }

  // A worker's message for the person (§7.3): queue a relay card behind any active turn
  // (`whenBusy: 'followUp'`) so background completions never interrupt a live human route.
  async relay(card: RelayCard): Promise<void> {
    if (!this.root) throw new Error('main session is not open')
    await this.ensureBriefAfterHeadChange()
    const msg = {
      kind: 'relay',
      reportId: card.reportId,
      ticketId: card.ticketId,
      status: card.status,
      role: card.role,
    }
    await this.root.submit(
      {
        type: 'input',
        content: JSON.stringify(msg),
        requestId: `report:${card.reportId}`,
        whenBusy: 'followUp',
        entry: { kind: 'sa.relay', data: msg as never },
      },
      ctx,
    )
  }

  async relayBatch(cards: RelayCard[]): Promise<void> {
    if (!this.root) throw new Error('main session is not open')
    if (cards.length === 0) return
    if (cards.length === 1) return this.relay(cards[0])
    await this.ensureBriefAfterHeadChange()
    const reports = cards.map((card) => ({
      reportId: card.reportId,
      ticketId: card.ticketId,
      status: card.status,
      role: card.role,
    }))
    const msg = { kind: 'relay_batch', reports }
    const ids = cards
      .map((c) => c.reportId)
      .sort((a, b) => a - b)
      .join(',')
    await this.root.submit(
      {
        type: 'input',
        content: JSON.stringify(msg),
        requestId: `reports:${ids}`,
        whenBusy: 'followUp',
        entry: { kind: 'sa.relay_batch', data: msg as never },
      },
      ctx,
    )
  }

  getModel(): MainSessionModel {
    return { ...this.model }
  }

  async setModel(model: MainSessionModel): Promise<void> {
    if (!this.root) throw new Error('main session is not open')
    await this.root.configure(
      {
        model: { provider: model.provider, modelId: model.modelId },
        thinkingLevel: model.thinkingLevel ?? null,
      },
      ctx,
    )
    this.model = {
      provider: model.provider,
      modelId: model.modelId,
      ...(model.thinkingLevel ? { thinkingLevel: model.thinkingLevel } : {}),
    }
  }

  async inspectContext(): Promise<LiveSessionContextMetrics | undefined> {
    return inspectConversationContext(this.root)
  }

  async close(): Promise<void> {
    await this.harness?.close(ctx)
  }
}

function toRoute(triggerId: string, d: { decision: Route['decision']; note?: string }): Route {
  return { triggerId, decision: d.decision, ...(d.note ? { note: d.note } : {}) } as Route
}

function sessionError(
  message: string,
  props: { transient?: boolean; status?: number; reason: string; detail?: string },
): Error {
  return Object.assign(new Error(message), props)
}

function extractAssistantText(entry: unknown): string {
  if (!entry || typeof entry !== 'object') return ''
  const model = (entry as { model?: unknown }).model
  if (!Array.isArray(model)) return ''
  const parts: string[] = []
  for (const msg of model) {
    if (!msg || typeof msg !== 'object' || (msg as { role?: unknown }).role !== 'assistant')
      continue
    const content = (msg as { content?: unknown }).content
    if (typeof content === 'string') {
      if (content.trim()) parts.push(content.trim())
    } else if (Array.isArray(content)) {
      for (const block of content) {
        if (block && typeof block === 'object' && (block as { type?: unknown }).type === 'text') {
          const text = (block as { text?: unknown }).text
          if (typeof text === 'string' && text.trim()) parts.push(text.trim())
        }
      }
    }
  }
  return parts.join('\n\n').trim()
}

async function waitForCandidate(
  engine: SessionEngine,
  triggerId: string,
  threadId: string,
  sub: Submission,
  waitMs: number,
  fallback: {
    wasEvalCalled: () => boolean
    wasReplied: () => boolean
    readAnswerText: (answerId: EntryId) => Promise<string>
  },
  registerActivity?: (touch: () => void) => () => void,
): Promise<Route> {
  const { context: waitCtx, cancel } = withCancel(ctx)
  let poll: ReturnType<typeof setInterval> | undefined
  let timer: ReturnType<typeof setTimeout> | undefined
  let unregisterActivity: (() => void) | undefined
  let unsubscribeDecision: (() => void) | undefined
  let settled = false
  const hardDeadline = Date.now() + waitMs * 3

  try {
    return await new Promise<Route>((resolve, reject) => {
      const finish = (fn: () => void) => {
        if (settled) return
        settled = true
        fn()
      }
      const checkDecision = () => {
        const d = engine.decisionFor(triggerId)
        if (!d) return false
        finish(() => resolve(toRoute(triggerId, d)))
        return true
      }

      if (engine.onDecision) {
        unsubscribeDecision = engine.onDecision(triggerId, (d) => {
          finish(() => resolve(toRoute(triggerId, d)))
        })
      }

      if (checkDecision()) return

      const armTimer = (delayMs: number) => {
        if (timer) clearTimeout(timer)
        timer = setTimeout(() => {
          if (checkDecision()) return
          finish(() =>
            reject(
              sessionError(`main session timed out waiting to route ${triggerId}`, {
                status: 408,
                reason: 'eval_timeout',
              }),
            ),
          )
        }, delayMs)
      }

      if (!engine.onDecision) {
        poll = setInterval(checkDecision, 50)
      }
      armTimer(waitMs)
      unregisterActivity = registerActivity?.(() => {
        if (settled) return
        const remaining = hardDeadline - Date.now()
        if (remaining <= 0) return
        armTimer(Math.min(waitMs, remaining))
      })

      sub.wait(waitCtx).then(
        async (rec) => {
          if (checkDecision()) return
          if (rec.status === 'unanswered') {
            const detail = formatSubmissionDetail(rec.detail)
            const msg = detail
              ? `main session failed (${rec.reason}): ${detail}`
              : `main session failed (${rec.reason})`
            finish(() =>
              reject(
                sessionError(msg, {
                  transient: false,
                  reason: rec.reason,
                  ...(detail ? { detail } : {}),
                }),
              ),
            )
            return
          }
          // Direct human GUI/CLI safety net: if the model already called reply() or called eval() and
          // produced a direct text answer without calling route(decision: "direct"), deliver & settle
          // as handled_direct instead of discarding the answer with no_decision.
          if (rec.status === 'done' && engine.control?.authorize(triggerId).ok) {
            if (fallback.wasReplied()) {
              engine.route([{ triggerId, decision: 'direct', note: 'auto_direct_reply' }])
              if (checkDecision()) return
            } else if (fallback.wasEvalCalled() && rec.answer !== undefined) {
              const text = await fallback.readAnswerText(rec.answer)
              if (text) {
                engine.reply(threadId, text)
                engine.route([{ triggerId, decision: 'direct', note: 'auto_direct_text' }])
                if (checkDecision()) return
              }
            }
          }
          finish(() =>
            reject(
              sessionError(`main session finished without routing ${triggerId}`, {
                transient: false,
                reason: 'no_decision',
              }),
            ),
          )
        },
        (err) => {
          if (settled || checkDecision()) return
          finish(() => reject(err))
        },
      )
    })
  } finally {
    settled = true
    unsubscribeDecision?.()
    unregisterActivity?.()
    if (poll) clearInterval(poll)
    if (timer) clearTimeout(timer)
    cancel()
  }
}

// The Engine side of the main session (bind): the session's tools apply decisions
// through the same code path as a returned Route, deduped by trigger; eval reads the
// candidate's real context; replies go through the Outbox with a content-keyed dedupe.
import { createHash } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import type { Trigger } from '../../domain/trigger.ts'
import type { Report } from '../../protocol/assignment.ts'
import { truncateHeadTail } from '../../protocol/text.ts'
import { tx } from '../store/db.ts'
import {
  getLatestNonProgressReport,
  getReportStatusAndData,
  getReportTicketSummary,
  getReportWithContext,
  hasActiveAssignment,
} from '../repos/assignments.ts'
import {
  hasPersonConversationForTrigger,
  listRecentConversationSummaries,
} from '../repos/conversations.ts'
import { deleteStates, getState, getStateJson, hasState, setState } from '../repos/kv.ts'
import {
  bindPlanPlanningTicket,
  getLatestPlanRef,
  getPlanById,
  getPlanOwner,
  updatePlanStatus,
} from '../repos/plans.ts'
import { getQuestionInitiator, hasPendingQuestionForTrigger } from '../repos/questions.ts'
import {
  addSubscription,
  getLatestHumanInputText,
  getTicketInitiator,
  insertTicketInput,
  isPlanModeTicket,
  listOpenSubscribedTickets,
  listRecentUnarchivedTicketsForInitiator,
  reopenTicketRow,
  ticketExists,
} from '../repos/tickets.ts'
import {
  getLatestDecisionForTrigger,
  getLatestThreadTrigger,
  getTriggerActorLogin,
  getTriggerDisposition,
  getTriggerRecord,
  listRecentQueuedTriggersForThread,
  listRecentThreadTriggers,
  updateTriggerDisposition,
} from '../repos/triggers.ts'
import { isUserAdmin } from '../repos/users.ts'
import {
  enqueueReply,
  loadTrigger,
  notePhase,
  recordTriggerDecision,
  resolveSource,
  ticketChannel,
  ticketFollows,
  type Ctx,
} from '../engine/context.ts'
import {
  contextItem,
  ensureTriggerPersonConversationInMain,
  incomingClass,
  triggerImages,
} from '../engine/intake.ts'
import { activeAssignment, deliverFollowUp } from '../engine/assignments.ts'
import { applyDecision, candidateFor } from '../engine/eval.ts'
import { emitMainTaskCardForReport, markDelivered, takeRelayMeta } from '../engine/reports.ts'
import { journal } from '../store/journal.ts'
import { matchingRules } from '../shared/policy.ts'
import type { AttachedFile } from '../shared/files.ts'
import {
  appendConversation,
  attachPersonTicketId,
  buildTaskCard,
  conversationImages,
  conversationItemById,
  conversationItemByIdForOwner,
  type ConversationEntry,
  type TaskCardPayload,
  planConversationScope,
} from '../store/conversation.ts'
import type { UiActionBroker, UiActionLink } from '../control/ui-actions.ts'
import { phaseOf } from '../inspect/views.ts'
import { readMainConversation, searchMainConversation } from '../inspect/conversation-search.ts'
import {
  MAIN_SESSION_BASELINE_KEY,
  absorbDeliveryBaseline,
  advanceDeliveryBaseline,
  buildL0Brief,
  commitBriefBaseline,
  prepareBriefSnapshot,
  prepareStateDelta,
  resetDeliveryBaseline,
} from '../inspect/brief.ts'
import { activeSnoozeMap } from '../services/snooze.ts'
import { extractPlanMentions, extractRoleMentions, parseSlashCommand } from '../shared/mentions.ts'
import {
  PLAN_STATUS_CODE,
  acceptPlan as runAcceptPlan,
  createPlanRecordInTx,
  executePlan as runExecutePlan,
  getPlanDetail,
  listPlans,
  notePlanStatus,
  resolvePlanId,
  startPlanBacklog as runStartPlanBacklog,
} from '../orchestration/plans/plans.ts'
import { enqueuePlanCard, exportSyncedPlanDoc } from '../orchestration/plans/plan-sessions.ts'
import {
  bindPlanExternalChannel,
  isExternalPlanChannel,
  resolveActiveBoundPlanIdForThread,
} from '../store/plan-state.ts'
import {
  deliverSessionNotice,
  getSessionNoticeById,
  settleNotice as settleSessionNotice,
} from '../orchestration/notices.ts'
import { extractProjectMentions, projectLocation } from '../shared/projects.ts'
import {
  formatConfirmedMemoryAdaptiveText,
  formatMemoryNotesPayload,
  resolveEffectiveMemories,
} from '../services/memory.ts'
import type { SessionTarget } from '../../domain/integration.ts'
import type { ControlEngine } from '../control/engine.ts'
import { authorizeControlTrigger } from '../control/guard.ts'
import { formatGovernancePlainText } from '../control/plain-text.ts'
import type { ControlProposalStore } from '../control/proposals.ts'
import {
  answerAgentQuestionInTx,
  createUserQuestionInTx,
  declineAgentQuestionInTx,
  dismissPendingHumanQuestionsForPlanInTx,
  formatQuestionPlainText,
  formatQuestionSummaryText,
  normalizeQuestionItems,
  readQuestionCard,
  type AskUserQuestionInput,
  type QuestionAnswerItem,
} from '../orchestration/questions.ts'
import type {
  EvalContext,
  MentionedPlanContext,
  MessageContext,
  RecentConversationItem,
  RecentTicketContext,
  ReportContext,
  RouteDecision,
  RouteResult,
  SessionEngine,
} from './types.ts'

// One `read_message` call returns at most this much of an entry; longer ones come back
// marked `truncated` instead of silently cut.
const READ_MESSAGE_MAX_CHARS = 8_000

function compactText(raw: string | null | undefined, maxLen: number): string | undefined {
  if (typeof raw !== 'string') return undefined
  const clean = raw.replace(/\s+/g, ' ').trim()
  if (!clean) return undefined
  return clean.length > maxLen ? `${clean.slice(0, maxLen - 1).trimEnd()}…` : clean
}

// The agent question a trigger was created for, if any. Only the PlanSession's own
// `ask_agent_question` writes this meta, on an internal trigger named after the question, so
// it is the one mark of a Router turn that exists to answer a question rather than to route work.
function sessionNoticeIdOfTrigger(c: Ctx, triggerId: string): string | undefined {
  const rec = getTriggerRecord(c.db, triggerId)
  const trigger = rec?.trigger
  if (!trigger || trigger.source !== 'internal') return undefined
  const id =
    typeof trigger.meta?.sessionNoticeId === 'string' ? trigger.meta.sessionNoticeId.trim() : ''
  return id && trigger.id === `session_notice:${id}` ? id : undefined
}

function supportsStructuredQuestion(
  c: Pick<Ctx, 'sources' | 'resolveDynamicSource'>,
  sourceName: string,
): boolean {
  return (
    sourceName === 'gui' ||
    sourceName === 'cli' ||
    Boolean(resolveSource(c, sourceName)?.capabilities?.supportsStructuredQuestion)
  )
}

function agentQuestionIdOfTrigger(c: Ctx, triggerId: string): string | undefined {
  const trigger = getTriggerRecord(c.db, triggerId)?.trigger
  if (!trigger) return undefined
  const id =
    typeof trigger.meta?.agentQuestionId === 'string' ? trigger.meta.agentQuestionId.trim() : ''
  return id && trigger.source === 'internal' && trigger.id === `agent_question:${id}`
    ? id
    : undefined
}

function emitMainPlanForwardReceipt(
  c: Ctx,
  trig: Trigger,
  plan: { id: number; slug: string; title: string },
  text: string,
): void {
  if (!hasPersonConversationForTrigger(c.db, trig.id, 'main')) return
  appendConversation(
    c.db,
    c.now,
    {
      speaker: 'router',
      author: 'router',
      origin: 'system',
      originMeta: { sourceKind: 'plan', planId: plan.id, planSlug: plan.slug },
      triggerId: trig.id,
      planId: plan.id,
      to: 'main',
      uiLinks: [
        {
          kind: 'open_plan',
          label: `查看计划 · ${plan.title}`,
          payload: { planId: plan.id, slug: plan.slug },
        },
      ],
      text,
    },
    c.notifyChange,
  )
}

function agentQuestionTurn(
  c: Ctx,
  triggerId: string,
  questionId: string,
): { planId: number } | { error: { ok: false; error: string } } {
  const disposition = getTriggerDisposition(c.db, triggerId)
  if (disposition === undefined)
    return { error: { ok: false, error: `unknown trigger ${triggerId}` } }
  if (agentQuestionIdOfTrigger(c, triggerId) !== questionId) {
    return { error: { ok: false, error: 'this question was not asked of this Router turn' } }
  }
  if (disposition !== 'queued')
    return { error: { ok: false, error: 'this Router turn has already settled' } }
  const card = readQuestionCard(c.db, questionId)
  if (!card || typeof card.planId !== 'number')
    return { error: { ok: false, error: `no such question ${questionId}` } }
  return { planId: card.planId }
}

export function sessionEngine(
  c: Ctx,
  control?: ControlEngine,
  uiActions?: UiActionBroker,
  proposals?: ControlProposalStore,
  kick?: () => void,
): SessionEngine {
  const absorbMainBaseline = (keys: string[]) => {
    if (keys.length === 0) return
    try {
      absorbDeliveryBaseline(c, MAIN_SESSION_BASELINE_KEY, keys, {
        activeSnoozes: activeSnoozeMap(c.db, c.now()),
      })
    } catch {
      // Baseline absorption must never fail a committed domain mutation.
    }
  }

  return {
    evalWaitMs: c.timing.evalWaitMs,
    ...(control ? { control } : {}),

    route(decisions: RouteDecision[]): RouteResult {
      const out: RouteResult = { applied: [], deduped: [], rejected: [] }
      const touchedTickets: string[] = []
      for (const d of decisions) {
        const disposition = getTriggerDisposition(c.db, d.triggerId)
        if (disposition === undefined) {
          out.rejected.push({ triggerId: d.triggerId, why: 'unknown trigger' })
          continue
        }
        if (disposition !== 'queued') {
          out.deduped.push(d.triggerId)
          continue
        }
        const agentQuestionId = agentQuestionIdOfTrigger(c, d.triggerId)
        const sessionNoticeId = sessionNoticeIdOfTrigger(c, d.triggerId)
        if (agentQuestionId && d.decision !== 'direct') {
          out.rejected.push({
            triggerId: d.triggerId,
            why: 'an agent question settles with decision "direct" only',
          })
          continue
        }
        if (sessionNoticeId && d.decision !== 'direct') {
          out.rejected.push({
            triggerId: d.triggerId,
            why: 'a session notice settles with decision "direct" only',
          })
          continue
        }
        if (d.decision === 'direct' && !agentQuestionId && !sessionNoticeId) {
          const auth = authorizeControlTrigger(c.db, d.triggerId)
          if (!auth.ok) {
            out.rejected.push({ triggerId: d.triggerId, why: auth.error })
            continue
          }
        }
        if (d.decision === 'attach') {
          if (!d.ticketId) {
            out.rejected.push({ triggerId: d.triggerId, why: 'attach needs ticketId' })
            continue
          }
          if (!ticketExists(c.db, d.ticketId)) {
            out.rejected.push({ triggerId: d.triggerId, why: 'no such ticket' })
            continue
          }
          const trig = loadTrigger(c, d.triggerId)
          if (typeof trig.meta.handbackFrom === 'string' && trig.meta.handbackFrom === d.ticketId) {
            out.rejected.push({
              triggerId: d.triggerId,
              why: 'cannot attach back to handback source ticket',
            })
            continue
          }
        }
        if (
          d.decision === 'accept' &&
          d.role &&
          c.roles.length > 0 &&
          !c.roles.some((r) => r.name === d.role)
        ) {
          out.rejected.push({ triggerId: d.triggerId, why: 'unknown role' })
          continue
        }
        if (d.decision === 'accept' && d.project && !c.projects.some((p) => p.name === d.project)) {
          out.rejected.push({ triggerId: d.triggerId, why: 'unknown project' })
          continue
        }
        if (d.decision === 'accept' && d.planId !== undefined && !resolvePlanId(c.db, d.planId)) {
          out.rejected.push({ triggerId: d.triggerId, why: 'unknown planId' })
          continue
        }
        if (d.decision === 'accept' && d.rules?.length) {
          const enabled = new Set(c.rules.filter((r) => r.mode !== 'off').map((r) => r.id))
          if (d.rules.some((r) => !enabled.has(r))) {
            out.rejected.push({ triggerId: d.triggerId, why: 'rule not enabled' })
            continue
          }
        }
        const trigger = loadTrigger(c, d.triggerId)
        const rules = trigger.actor.human ? [] : matchingRules(c.rules, trigger)
        // The session decides on its own authority; a rule hit is evidence, not a veto.
        applyDecision(
          c,
          trigger,
          candidateFor(trigger, rules),
          d,
          rules.find((x) => x.mode === 'auto'),
        )
        out.applied.push(d.triggerId)
        const tid = d.ticketId ?? getLatestDecisionForTrigger(c.db, d.triggerId)?.ticketId
        if (tid) touchedTickets.push(`ticket:${tid}`)
      }
      absorbMainBaseline(touchedTickets)
      if (out.applied.length > 0) kick?.()
      return out
    },

    evalContext(triggerId: string): EvalContext | { error: string } {
      const t = loadTrigger(c, triggerId)
      const thread = listRecentThreadTriggers(c.db, t.threadId, 10).map((x) => ({
        actor: x.actor.login,
        text: x.text,
        ...(imageCountOf(x.meta) ? { imageCount: imageCountOf(x.meta) } : {}),
      }))
      const tickets = listOpenSubscribedTickets(c.db, t.threadId)
      const mentioned = extractProjectMentions(t.text, c.projects)
      const mentionedRoles = extractRoleMentions(t.text, c.roles)
      const allPlans = listPlans(c, { includeArchived: true })
      const planById = new Map(allPlans.map((p) => [p.id, p]))
      const toPlanContext = (p: (typeof allPlans)[number]): MentionedPlanContext => ({
        id: p.id,
        slug: p.slug,
        title: p.title,
        status: p.status,
        ...(p.project ? { project: p.project } : {}),
        ...(p.authorRole ? { authorRole: p.authorRole } : {}),
        version: p.version,
        stepCount: p.stepCount,
        unexpandedStepCount: Math.max(0, p.stepCount - p.expandedStepCount),
        backlogCount: p.backlogTaskCount,
        completedTaskCount: p.completedTaskCount,
        totalTaskCount: p.totalTaskCount,
      })
      const rawReplyTo =
        t.meta.replyTo && typeof t.meta.replyTo === 'object'
          ? (t.meta.replyTo as { id?: number; author?: string; preview?: string })
          : undefined
      const targetTo =
        typeof t.meta.to === 'string' && t.meta.to.trim() ? t.meta.to.trim() : undefined
      const mentionedPlanMap = new Map<number, MentionedPlanContext>()
      const addMentionedPlan = (p: (typeof allPlans)[number] | undefined) => {
        if (p && !mentionedPlanMap.has(p.id)) mentionedPlanMap.set(p.id, toPlanContext(p))
      }
      for (const p of extractPlanMentions(t.text, allPlans)) addMentionedPlan(p)
      const replyToId =
        typeof t.meta.replyToId === 'number'
          ? t.meta.replyToId
          : typeof rawReplyTo?.id === 'number'
            ? rawReplyTo.id
            : undefined
      let replyTo = rawReplyTo
      if (replyToId !== undefined) {
        const actorIsAdmin = isUserAdmin(c.db, t.actor.login)
        const repliedItem = actorIsAdmin
          ? conversationItemById(c.db, replyToId)
          : conversationItemByIdForOwner(c.db, replyToId, t.actor.login)
        if (!actorIsAdmin && !repliedItem) {
          replyTo = undefined
        }
        const repliedPlanId =
          repliedItem?.planCard?.planId ??
          repliedItem?.planNotice?.planId ??
          repliedItem?.taskCard?.planId
        if (typeof repliedPlanId === 'number') addMentionedPlan(planById.get(repliedPlanId))
        if (repliedItem?.text) {
          for (const p of extractPlanMentions(repliedItem.text, allPlans)) addMentionedPlan(p)
        }
      }
      if (replyTo?.preview) {
        for (const p of extractPlanMentions(replyTo.preview, allPlans)) addMentionedPlan(p)
      }
      const planChannelMatch = targetTo?.match(/^plan:(\d+)$/)
      if (planChannelMatch) {
        addMentionedPlan(planById.get(Number(planChannelMatch[1])))
      }
      const ACTIVE_PLAN_STATUSES = new Set([
        'drafting',
        'pending_review',
        'executing',
        'pending_acceptance',
        'needs_attention',
      ])
      const boundPlanId = resolveActiveBoundPlanIdForThread(c, t.threadId)
      const boundPlanRow = boundPlanId !== undefined ? planById.get(boundPlanId) : undefined
      let boundPlan: MentionedPlanContext | undefined
      if (boundPlanRow) {
        boundPlan = toPlanContext(boundPlanRow)
        addMentionedPlan(boundPlanRow)
      }
      const mentionedPlans: MentionedPlanContext[] = [...mentionedPlanMap.values()]
      const planMode = t.meta.mode === 'plan' || parseSlashCommand(t.text)?.command === 'plan'
      const mentionedFiles = Array.isArray(t.meta.files)
        ? (t.meta.files as AttachedFile[]).map((f) => f.path).filter(Boolean)
        : []
      const handbackFrom =
        typeof t.meta.handbackFrom === 'string' && t.meta.handbackFrom.trim()
          ? t.meta.handbackFrom.trim()
          : undefined
      const handbackReason =
        typeof t.meta.handbackReason === 'string' && t.meta.handbackReason.trim()
          ? t.meta.handbackReason.trim()
          : undefined
      const handbackReportId =
        typeof t.meta.handbackReportId === 'number' &&
        Number.isFinite(t.meta.handbackReportId) &&
        t.meta.handbackReportId > 0
          ? Math.floor(t.meta.handbackReportId)
          : undefined
      let handbackDeliverable: { title?: string; body: string; links?: string[] } | undefined
      if (handbackReportId !== undefined) {
        const repRow = getReportStatusAndData(c.db, handbackReportId)
        if (repRow) {
          try {
            const parsedRep = JSON.parse(repRow.data) as Report
            if (parsedRep.deliverable?.body?.trim()) {
              const MAX_INLINE_BODY = 32_768
              const rawBody = parsedRep.deliverable.body
              const body = truncateHeadTail(rawBody, {
                maxChars: MAX_INLINE_BODY,
                pointer: `call report(${handbackReportId}) for full text`,
              }).text
              handbackDeliverable = {
                ...(parsedRep.deliverable.title ? { title: parsedRep.deliverable.title } : {}),
                body,
                ...(parsedRep.deliverable.links?.length
                  ? { links: parsedRep.deliverable.links }
                  : {}),
              }
            }
          } catch {
            // ignore malformed report json
          }
        }
      }

      const answeredQuestionId =
        typeof t.meta.answeredQuestionId === 'string' && t.meta.answeredQuestionId.trim()
          ? t.meta.answeredQuestionId.trim()
          : undefined
      const answeredQuestionCard = answeredQuestionId
        ? readQuestionCard(c.db, answeredQuestionId)
        : undefined
      const answeredQuestion =
        answeredQuestionCard && answeredQuestionCard.answers?.length
          ? {
              questionId: answeredQuestionCard.questionId,
              ...(answeredQuestionCard.title ? { title: answeredQuestionCard.title } : {}),
              questions: answeredQuestionCard.questions,
              answers: answeredQuestionCard.answers,
            }
          : undefined
      const sessionNoticeId = sessionNoticeIdOfTrigger(c, triggerId)
      const noticeRec = sessionNoticeId ? getSessionNoticeById(c.db, sessionNoticeId) : null
      const sessionNotice = noticeRec
        ? {
            noticeId: noticeRec.id,
            sourceKind: noticeRec.sourceKind,
            ...(noticeRec.sourceRef ? { sourceRef: noticeRec.sourceRef } : {}),
            sender: noticeRec.sender,
            topic: noticeRec.topic,
            title: noticeRec.title,
            body: noticeRec.body,
            depth: noticeRec.depth,
            status: noticeRec.status,
            meta: noticeRec.meta,
          }
        : undefined

      const agentQuestionId = agentQuestionIdOfTrigger(c, triggerId)
      const agentCard = agentQuestionId ? readQuestionCard(c.db, agentQuestionId) : undefined
      const agentQuestion =
        agentCard &&
        agentCard.targetKind === 'router' &&
        agentCard.status === 'pending' &&
        typeof agentCard.planId === 'number'
          ? {
              questionId: agentCard.questionId,
              planId: agentCard.planId,
              ...(agentCard.planSlug ? { planSlug: agentCard.planSlug } : {}),
              ...(agentCard.title ? { title: agentCard.title } : {}),
              ...(agentCard.context ? { context: agentCard.context } : {}),
              questions: agentCard.questions,
            }
          : undefined

      let recentTickets: RecentTicketContext[] | undefined
      let recentConversation: RecentConversationItem[] | undefined
      let activePlans: MentionedPlanContext[] | undefined
      if (t.actor.human && t.addressed === 'direct') {
        recentTickets = buildRecentTickets(c, t.actor.login, handbackFrom)
        recentConversation = buildRecentConversation(c, t.actor.login, triggerId, targetTo)
        activePlans = allPlans
          .filter((p) => ACTIVE_PLAN_STATUSES.has(p.status))
          .sort((a, b) => b.updatedAt - a.updatedAt || b.id - a.id)
          .slice(0, 6)
          .map(toPlanContext)
      }

      const memPlanId = agentQuestion?.planId ?? mentionedPlans[0]?.id
      const memPlan = memPlanId !== undefined ? planById.get(memPlanId) : undefined
      const memProject = mentioned[0]?.name ?? memPlan?.project
      const memRole = mentionedRoles[0]?.name ?? memPlan?.authorRole
      const resolvedScopedMem =
        memProject || memRole || typeof memPlanId === 'number'
          ? resolveEffectiveMemories(
              c.db,
              {
                ...(memProject ? { project: memProject } : {}),
                ...(memRole ? { role: memRole } : {}),
                ...(typeof memPlanId === 'number' ? { planId: memPlanId } : {}),
              },
              c.now(),
            )
          : undefined
      const scopedMemories = resolvedScopedMem
        ? resolvedScopedMem.confirmed
            .filter((m) => m.scopeKind !== 'global')
            .map((m) => ({
              id: m.id,
              scopeKind: m.scopeKind,
              scopeId: m.scopeId,
              key: m.key,
              abstract: m.abstract,
              hasDetail: m.hasDetail,
            }))
        : []
      const memoryNotes = resolvedScopedMem
        ? formatMemoryNotesPayload(resolvedScopedMem)
        : undefined

      return {
        triggerId: t.id,
        threadId: t.threadId,
        strength: t.actor.human ? 'explicit' : 'inferred',
        addressed: t.addressed,
        actor: t.actor.login,
        text: t.text,
        ...(planMode ? { planMode: true as const } : {}),
        ...(imageCountOf(t.meta) ? { imageCount: imageCountOf(t.meta) } : {}),
        dataClass: incomingClass(c, t),
        thread,
        tickets: tickets.map((x) => ({
          id: x.id,
          shortName: x.shortName,
          phase: x.phase ?? 'work',
        })),
        ...(recentTickets?.length ? { recentTickets } : {}),
        ...(recentConversation?.length ? { recentConversation } : {}),
        ...(t.meta.fork === true ? { fork: true } : {}),
        ...(handbackFrom ? { handbackFrom } : {}),
        ...(handbackReason ? { handbackReason } : {}),
        ...(handbackReportId !== undefined ? { handbackReportId } : {}),
        ...(handbackDeliverable ? { handbackDeliverable } : {}),
        ...(answeredQuestion ? { answeredQuestion } : {}),
        ...(agentQuestion ? { agentQuestion } : {}),
        ...(sessionNotice ? { sessionNotice } : {}),
        ...(replyTo ? { replyTo } : {}),
        rules: c.rules
          .filter((r) => r.mode !== 'off')
          .map((r) => ({ id: r.id, instruction: r.instruction, mode: r.mode })),
        ...(c.roles.length
          ? {
              roles: c.roles.map((r) => ({
                name: r.name,
                collaboration: r.collaboration,
                description: r.prompt.trim().replace(/\s+/g, ' ').slice(0, 240),
              })),
            }
          : {}),
        ...(c.projects.length
          ? {
              projects: c.projects.map((p) => ({
                name: p.name,
                kind: p.kind,
                location: projectLocation(p),
                ...(p.branch ? { branch: p.branch } : {}),
                ...(p.ownerRole ? { ownerRole: p.ownerRole } : {}),
                ...(p.description ? { description: p.description } : {}),
              })),
            }
          : {}),
        ...(mentioned.length ? { mentionedProjects: mentioned.map((p) => p.name) } : {}),
        ...(mentionedRoles.length ? { mentionedRoles: mentionedRoles.map((r) => r.name) } : {}),
        ...(mentionedFiles.length ? { mentionedFiles } : {}),
        ...(boundPlan ? { boundPlan } : {}),
        ...(mentionedPlans.length ? { mentionedPlans } : {}),
        ...(activePlans?.length ? { activePlans } : {}),
        ...(scopedMemories.length ? { scopedMemories } : {}),
        ...(memoryNotes && memoryNotes.count > 0 ? { memoryNotes } : {}),
        policyVersion: c.policyVersion,
      }
    },

    async evalImages(triggerId: string): Promise<{ data: string; mimeType: string }[]> {
      let t: Trigger
      try {
        t = loadTrigger(c, triggerId)
      } catch {
        return []
      }
      const loaded = await Promise.all(
        triggerImages(t).map(
          async (img): Promise<{ data: string; mimeType: string } | undefined> => {
            if (img.data) return { data: img.data, mimeType: img.mimeType }
            if (img.path) {
              try {
                const buf = await readFile(img.path)
                return { data: buf.toString('base64'), mimeType: img.mimeType }
              } catch {
                // Skip unreadable image file without dropping eval context.
              }
            }
            return undefined
          },
        ),
      )
      return loaded.filter((img): img is { data: string; mimeType: string } => img !== undefined)
    },

    reportContext(reportId: number): ReportContext | { error: string } {
      const r = getReportWithContext(c.db, reportId)
      if (!r) return { error: 'no such report' }
      const report = JSON.parse(r.data) as Report
      const triggerId = (JSON.parse(r.mandate) as { triggerId?: string }).triggerId
      const title = getState(c.db, `ticket_title:${r.ticketId}`)
      return {
        reportId,
        ticketId: r.ticketId,
        shortName: r.shortName,
        ...(title !== undefined ? { title } : {}),
        ...(triggerId ? { threadId: loadTrigger(c, triggerId).threadId } : {}),
        status: r.status,
        role: r.role,
        ended: r.ended !== null,
        ...(report.summary ? { summary: report.summary } : {}),
        ...(report.deliverable ? { deliverable: report.deliverable } : {}),
        ...(report.pr ? { pr: report.pr } : {}),
        ...(report.verdict ? { verdict: report.verdict } : {}),
        follows: ticketFollows(c, r.ticketId),
      }
    },

    deliver(
      reportId: number,
      text: string,
    ): { delivered: boolean; deduped?: boolean; error?: string } {
      const r = getReportTicketSummary(c.db, reportId)
      if (!r) return { delivered: false, error: 'no such report' }
      let out: { delivered: boolean; deduped?: boolean } = { delivered: false, deduped: true }
      tx(c.db, () => {
        if (!markDelivered(c, reportId)) return
        const meta = takeRelayMeta(c, reportId)
        if (text.trim()) {
          enqueueReply(c, r.ticketId, ticketChannel(c, r.ticketId), text, {
            skipConversation: !!meta,
          })
          if (meta?.emitMainCard) {
            emitMainTaskCardForReport(c, r.ticketId, { meta, summaryOverride: text })
          }
        }
        journal(
          c,
          'report.delivered',
          { ticketId: r.ticketId },
          { reportId, via: text.trim() ? 'router' : 'silent' },
        )
        out = { delivered: true }
      })
      if (out.delivered) absorbMainBaseline([`ticket:${r.ticketId}`])
      return out
    },

    deliverBatch(args: { summary: string; items: { reportId: number; summary?: string }[] }) {
      const delivered: number[] = []
      const deduped: number[] = []
      const rejected: { reportId: number; why: string }[] = []
      if (!Array.isArray(args.items) || args.items.length === 0) {
        return { delivered, deduped, rejected }
      }
      const touchedTickets: string[] = []
      tx(c.db, () => {
        const cards: TaskCardPayload[] = []
        const singleMetas: Array<{
          ticketId: string
          meta: NonNullable<ReturnType<typeof takeRelayMeta>>
          summaryOverride?: string
        }> = []
        const mergedUiLinks: UiActionLink[] = []
        const headline = String(args.summary ?? '').trim()
        for (const item of args.items) {
          const r = getReportTicketSummary(c.db, item.reportId)
          if (!r) {
            rejected.push({ reportId: item.reportId, why: 'no such report' })
            continue
          }
          if (!markDelivered(c, item.reportId)) {
            deduped.push(item.reportId)
            continue
          }
          const meta = takeRelayMeta(c, item.reportId)
          const itemSummary = item.summary?.trim()
          const replyText = itemSummary || headline
          if (replyText) {
            enqueueReply(c, r.ticketId, ticketChannel(c, r.ticketId), replyText, {
              skipConversation: true,
            })
          }
          if (meta?.emitMainCard ?? true) {
            let fallbackRaw = replyText
            if (!meta) {
              try {
                const parsed = JSON.parse(r.data) as Report
                fallbackRaw = parsed.deliverable
                  ? parsed.deliverable.body
                  : (parsed.summary ?? replyText)
              } catch {
                fallbackRaw = replyText
              }
            }
            const cardEvent: TaskCardPayload['event'] =
              meta?.event ??
              (r.status === 'waiting' || r.status === 'blocked' || r.status === 'failed'
                ? r.status
                : 'ready')
            const card = buildTaskCard(c.db, r.ticketId, {
              event: cardEvent,
              role: meta?.role,
              rawText: meta?.rawText ?? fallbackRaw,
              deliverableTitle: meta?.deliverableTitle,
              links: meta?.links,
              needsPerson: meta?.needsPerson,
              phaseHint: meta?.phaseHint,
              projects: c.projects,
              ...(itemSummary ? { summaryOverride: itemSummary } : {}),
            })
            cards.push(card)
            if (meta)
              singleMetas.push({
                ticketId: r.ticketId,
                meta,
                summaryOverride: itemSummary || headline || undefined,
              })
            if (meta?.uiLinks?.length) mergedUiLinks.push(...meta.uiLinks)
          }
          journal(
            c,
            'report.delivered',
            { ticketId: r.ticketId },
            { reportId: item.reportId, via: 'router_batch' },
          )
          delivered.push(item.reportId)
          touchedTickets.push(`ticket:${r.ticketId}`)
        }
        if (cards.length === 1) {
          const only = singleMetas[0]
          if (only) {
            emitMainTaskCardForReport(c, only.ticketId, {
              meta: only.meta,
              summaryOverride: only.summaryOverride,
            })
          } else {
            appendConversation(
              c.db,
              c.now,
              {
                speaker: 'router',
                author: 'router',
                ticketId: cards[0].ticketId,
                to: 'main',
                origin: 'forwarded',
                originMeta: {
                  sourceKind: 'router',
                  ticketId: cards[0].ticketId,
                  ...(cards[0].role ? { role: cards[0].role } : {}),
                },
                taskCard: cards[0],
                ...(mergedUiLinks.length ? { uiLinks: mergedUiLinks } : {}),
                text: cards[0].summary,
              },
              c.notifyChange,
            )
          }
        } else if (cards.length >= 2) {
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'router',
              author: 'router',
              to: 'main',
              origin: 'forwarded',
              originMeta: { sourceKind: 'router' },
              taskCards: cards,
              ...(mergedUiLinks.length ? { uiLinks: mergedUiLinks } : {}),
              text: headline || `近期完成了 ${cards.length} 项任务。`,
            },
            c.notifyChange,
          )
        }
      })
      absorbMainBaseline(touchedTickets)
      return { delivered, deduped, rejected }
    },

    reply(threadId: string, text: string): { id: string; deduped: boolean } {
      const id = `r-${createHash('sha1').update(`${threadId}|${text}`).digest('hex').slice(0, 10)}`
      // The thread's channel is the one its newest trigger came in on.
      const latest = getLatestThreadTrigger(c.db, threadId)
      if (!latest) throw new Error(`no trigger on thread ${threadId}`)
      const trig = latest.trigger
      // Speaking on a trigger settles "the Router told the person": a direct human accept is
      // refused until this marker exists, so a ticket never opens with nothing said.
      const markReplied = () => setState(c.db, `session_replied:${trig.id}`, '1')
      if (hasState(c.db, `session_reply:${id}`)) {
        markReplied()
        return { id, deduped: true }
      }
      tx(c.db, () => {
        markReplied()
        setState(c.db, `session_reply:${id}`, '1')
        const directConv = Boolean(text.trim())
        const uiLinks = directConv ? (uiActions?.takeLinks(trig.id) ?? []) : []
        const att = directConv ? proposals?.takeTriggerAttachments(trig.id) : undefined
        const proposalCards = att?.proposalCards ?? []
        const actionReceipts = att?.actionReceipts ?? []
        const governanceBlock =
          trig.channel.source !== 'gui'
            ? formatGovernancePlainText({ proposalCards, actionReceipts, uiLinks })
            : ''
        const outboundBody = governanceBlock
          ? text.trim()
            ? `${text}\n\n${governanceBlock}`
            : governanceBlock
          : text
        enqueueReply(c, null, trig.channel, outboundBody, { skipConversation: directConv })
        if (directConv) {
          ensureTriggerPersonConversationInMain(c, trig)
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'router',
              author: 'router',
              origin: 'direct',
              triggerId: trig.id,
              ...(typeof trig.meta?.to === 'string' && trig.meta.to.trim()
                ? { to: trig.meta.to.trim() }
                : {}),
              ...(proposalCards.length > 0 ? { proposalCard: proposalCards[0] } : {}),
              ...(proposalCards.length > 1 ? { proposalCards } : {}),
              ...(actionReceipts.length > 0 ? { actionReceipts } : {}),
              ...(uiLinks.length ? { uiLinks } : {}),
              text,
            },
            c.notifyChange,
          )
        }
      })
      return { id, deduped: false }
    },

    acceptGuard(triggerId: string, note?: string): string | undefined {
      const trig = getTriggerRecord(c.db, triggerId)?.trigger
      if (!trig) return undefined
      if (!trig.actor.human || trig.addressed !== 'direct') return undefined
      const missing: string[] = []
      if (!hasState(c.db, `session_replied:${triggerId}`)) {
        missing.push(
          'reply(threadId, text) first — say what ticket you are opening and what you are leaving out',
        )
      }
      if (!note?.trim()) missing.push('a `note` of a few words on what the ticket covers')
      return missing.length ? `accept refused: ${missing.join('; ')}. Then route again.` : undefined
    },

    canAskStructuredQuestion(triggerId: string): boolean {
      const rec = getTriggerRecord(c.db, triggerId)
      if (!rec || rec.disposition !== 'queued' || !rec.trigger) return false
      const trig = rec.trigger
      if (!trig.actor.human || trig.addressed !== 'direct') return false
      if (!supportsStructuredQuestion(c, trig.source)) return false
      if (agentQuestionIdOfTrigger(c, triggerId)) return false
      if (sessionNoticeIdOfTrigger(c, triggerId)) return false
      return !hasPendingQuestionForTrigger(c.db, triggerId)
    },

    latestQueuedTriggerForThread(threadId: string): string | undefined {
      const rows = listRecentQueuedTriggersForThread(c.db, threadId, 5)
      for (const r of rows) {
        try {
          const trig = JSON.parse(r.data) as Trigger
          if (
            trig.actor.human &&
            trig.addressed === 'direct' &&
            supportsStructuredQuestion(c, trig.source)
          ) {
            return r.id
          }
        } catch {
          // skip malformed trigger
        }
      }
      return undefined
    },

    recordGuardEvent(kind, meta) {
      journal(
        c,
        kind,
        {
          ...(meta.triggerId ? { triggerId: meta.triggerId } : {}),
          ...(meta.ticketId ? { ticketId: meta.ticketId } : {}),
        },
        {
          surface: meta.surface,
          reason: meta.reason,
          ...(meta.planId !== undefined ? { planId: meta.planId } : {}),
        },
      )
    },

    readMessage(args: { triggerId: string; id: number }): MessageContext | { error: string } {
      const trig = getTriggerRecord(c.db, args.triggerId)?.trigger
      if (!trig) return { error: `unknown trigger ${args.triggerId}` }
      const item = conversationItemById(c.db, args.id)
      if (!item) return { error: `no such message ${args.id}` }
      const scope =
        typeof trig.meta?.to === 'string' && trig.meta.to.trim() ? trig.meta.to.trim() : 'main'
      if (!conversationBelongsTo(c, item, trig.actor.login, scope)) {
        return { error: `message ${args.id} is not visible to ${trig.actor.login}` }
      }
      const full = conversationTextOf(item)
      const res = truncateHeadTail(full, { maxChars: READ_MESSAGE_MAX_CHARS })
      return {
        id: item.id,
        speaker: item.speaker,
        author: item.author,
        ...(item.role ? { role: item.role } : {}),
        ...(item.ticketId ? { ticketId: item.ticketId } : {}),
        ...(item.to ? { to: item.to } : {}),
        at: item.at,
        text: res.text,
        chars: full.length,
        ...(res.truncated ? { truncated: true } : {}),
      }
    },

    searchConversation(args) {
      return searchMainConversation(c, args)
    },

    readConversation(args) {
      return readMainConversation(c, args)
    },

    confirmedMemorySection(): string | undefined {
      const resolved = resolveEffectiveMemories(c.db, {}, c.now())
      return formatConfirmedMemoryAdaptiveText(resolved) || undefined
    },

    buildBrief(): string {
      return buildL0Brief(c, { activeSnoozes: activeSnoozeMap(c.db, c.now()) })
    },

    prepareBriefSnapshot() {
      return prepareBriefSnapshot(c, MAIN_SESSION_BASELINE_KEY, {
        activeSnoozes: activeSnoozeMap(c.db, c.now()),
      })
    },

    commitBriefBaseline(snapshot) {
      commitBriefBaseline(c, MAIN_SESSION_BASELINE_KEY, snapshot)
    },

    prepareStateDelta() {
      return prepareStateDelta(c, MAIN_SESSION_BASELINE_KEY, {
        activeSnoozes: activeSnoozeMap(c.db, c.now()),
      })
    },

    advanceStateBaseline(delta) {
      advanceDeliveryBaseline(c, delta)
    },

    resetStateBaseline() {
      resetDeliveryBaseline(c, MAIN_SESSION_BASELINE_KEY)
    },

    askUserQuestion(
      args: { triggerId: string } & AskUserQuestionInput,
    ): { ok: true; questionId: string; status: 'pending' } | { ok: false; error: string } {
      const res = tx(
        c.db,
        (): { ok: true; questionId: string; status: 'pending' } | { ok: false; error: string } => {
          const t = getTriggerRecord(c.db, args.triggerId)?.trigger
          if (!t) return { ok: false, error: `unknown trigger ${args.triggerId}` }
          if (!t.actor.human || t.addressed !== 'direct') {
            return {
              ok: false,
              error: 'ask_user_question is only available for direct human messages',
            }
          }
          const normalized = normalizeQuestionItems(args.questions)
          if (!normalized.ok) return { ok: false, error: normalized.error }
          const channelTo =
            typeof t.meta?.to === 'string' && t.meta.to.trim() ? t.meta.to.trim() : 'main'
          const card = createUserQuestionInTx(c, {
            callerKind: 'router',
            triggerId: t.id,
            threadId: t.threadId,
            channelTo,
            initiator: t.actor.login,
            title: args.title,
            context: args.context,
            relatedTicketIds: args.relatedTicketIds,
            whyBlocked: args.whyBlocked,
            questions: normalized.items,
          })
          const summaryText = formatQuestionSummaryText(card)
          if (channelTo === 'main') ensureTriggerPersonConversationInMain(c, t)
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'router',
              author: 'router',
              origin: 'direct',
              triggerId: t.id,
              to: channelTo,
              status: 'waiting',
              questionCard: card,
              text: summaryText,
            },
            c.notifyChange,
          )
          if (t.channel.source !== 'gui') {
            enqueueReply(c, null, t.channel, formatQuestionPlainText(card), {
              skipConversation: true,
            })
          }
          journal(
            c,
            'question.asked',
            { triggerId: t.id },
            {
              questionId: card.questionId,
              callerKind: 'router',
              count: card.questions.length,
              hasContext: Boolean(card.context),
            },
          )
          c.notifyChange?.({ kind: 'question', questionId: card.questionId, to: channelTo })
          return { ok: true, questionId: card.questionId, status: 'pending' }
        },
      )
      if (res.ok) absorbMainBaseline([`question:${res.questionId}`])
      return res
    },

    answerAgentQuestion(args: {
      triggerId: string
      questionId: string
      answers: QuestionAnswerItem[]
    }) {
      const turn = agentQuestionTurn(c, args.triggerId, args.questionId)
      if ('error' in turn) return turn.error
      const res = tx(c.db, () =>
        answerAgentQuestionInTx(c, {
          questionId: args.questionId,
          answers: args.answers,
          by: 'router',
        }),
      )
      if (!res.ok) return { ok: false, error: res.error }
      exportSyncedPlanDoc(c, turn.planId)
      return { ok: true, questionId: args.questionId, status: 'answered' }
    },

    declineAgentQuestion(args: { triggerId: string; questionId: string; reason: string }) {
      const turn = agentQuestionTurn(c, args.triggerId, args.questionId)
      if ('error' in turn) return turn.error
      const res = tx(c.db, () =>
        declineAgentQuestionInTx(c, {
          questionId: args.questionId,
          reason: args.reason,
          by: 'router',
        }),
      )
      if (!res.ok) return { ok: false, error: res.error }
      exportSyncedPlanDoc(c, turn.planId)
      return { ok: true, questionId: args.questionId, status: 'declined' }
    },

    readNotice(noticeId: string) {
      const rec = getSessionNoticeById(c.db, noticeId)
      return rec ? { ok: true, notice: rec } : { ok: false, error: `no such notice ${noticeId}` }
    },

    settleNotice(args: {
      triggerId: string
      noticeId: string
      action: 'ignore' | 'forward_to_plan' | 'attach_ticket' | 'escalate_to_human'
      planRef?: string
      ticketId?: string
      summary?: string
      reason?: string
    }) {
      if (sessionNoticeIdOfTrigger(c, args.triggerId) !== args.noticeId) {
        return {
          ok: false,
          error: `trigger ${args.triggerId} does not own notice ${args.noticeId}`,
        }
      }
      const notice = getSessionNoticeById(c.db, args.noticeId)
      if (!notice) return { ok: false, error: `no such notice ${args.noticeId}` }
      if (args.action === 'ignore') {
        const updated = settleSessionNotice(
          c,
          notice.id,
          'ignored',
          args.reason ?? args.summary ?? 'ignored by router',
        )
        return { ok: true, status: 'ignored', notice: updated }
      }
      if (args.action === 'forward_to_plan') {
        const planId = args.planRef ? resolvePlanId(c.db, args.planRef) : undefined
        if (!planId) return { ok: false, error: `plan not found: ${args.planRef ?? ''}` }
        const forwarded = deliverSessionNotice(c, {
          target: { kind: 'plan', planId },
          sourceKind: notice.sourceKind,
          sourceRef: notice.id,
          sender: 'router',
          senderTarget: { kind: 'main' },
          topic: notice.topic,
          title: notice.title,
          body: notice.body,
          meta: { ...notice.meta, forwardedFromNoticeId: notice.id },
          dedupeKey: `fwd:${notice.id}:plan:${planId}`,
          depth: notice.depth + 1,
        })
        if (!forwarded.ok) return { ok: false, error: forwarded.error }
        settleSessionNotice(c, notice.id, 'handled', `forwarded to plan #${planId}`)
        return { ok: true, status: 'handled', forwardedNoticeId: forwarded.notice.id, planId }
      }
      if (args.action === 'attach_ticket') {
        const tid = args.ticketId?.trim() ?? ''
        if (!tid || !ticketExists(c.db, tid))
          return { ok: false, error: `ticket not found: ${tid}` }
        const forwarded = deliverSessionNotice(c, {
          target: { kind: 'ticket', ticketId: tid },
          sourceKind: notice.sourceKind,
          sourceRef: notice.id,
          sender: 'router',
          senderTarget: { kind: 'main' },
          topic: notice.topic,
          title: notice.title,
          body: notice.body,
          meta: { ...notice.meta, forwardedFromNoticeId: notice.id },
          dedupeKey: `fwd:${notice.id}:ticket:${tid}`,
          depth: notice.depth + 1,
        })
        if (!forwarded.ok) return { ok: false, error: forwarded.error }
        settleSessionNotice(c, notice.id, 'handled', `attached to ticket ${tid}`)
        return {
          ok: true,
          status: 'handled',
          forwardedNoticeId: forwarded.notice.id,
          ticketId: tid,
        }
      }
      const summary = args.summary?.trim() || `${notice.title}\n\n${notice.body.slice(0, 600)}`
      appendConversation(
        c.db,
        c.now,
        {
          speaker: 'router',
          author: 'router',
          origin: 'system',
          originMeta: { sourceKind: 'system', noticeId: notice.id },
          to: 'main',
          status: 'waiting',
          text: summary,
        },
        c.notifyChange,
      )
      settleSessionNotice(c, notice.id, 'escalated', args.reason ?? 'escalated to human')
      return { ok: true, status: 'escalated', noticeId: notice.id }
    },

    notifySession(args: {
      target: SessionTarget
      topic: string
      title: string
      body: string
      dedupeKey?: string
      depth?: number
    }) {
      const res = deliverSessionNotice(c, {
        target: args.target,
        sourceKind: 'session',
        sender: 'router',
        senderTarget: { kind: 'main' },
        topic: args.topic,
        title: args.title,
        body: args.body,
        dedupeKey: args.dedupeKey,
        depth: args.depth ?? 1,
      })
      return res.ok
        ? { ok: true, noticeId: res.notice.id, deduped: res.deduped === true }
        : { ok: false, error: res.error }
    },

    readPlan(planRef: number | string) {
      const detail = getPlanDetail(c, planRef)
      return detail ?? { error: `no such plan ${planRef}` }
    },

    executePlan(args) {
      const disposition = getTriggerDisposition(c.db, args.triggerId)
      if (disposition === undefined)
        return { ok: false, error: `unknown trigger ${args.triggerId}` }
      if (disposition !== 'queued') {
        return {
          ok: true,
          deduped: true,
          createdTicketIds: [],
          startedTicketIds: [],
          backlogTicketIds: [],
        }
      }
      const trig = loadTrigger(c, args.triggerId)
      const res = runExecutePlan(c, args.planRef, {
        mode: args.mode === 'backlog' ? 'backlog' : 'auto',
        stepKeys: args.stepKeys,
        roleOverrides: args.roleOverrides,
        by: { login: trig.actor.login, admin: true },
      })
      if (!res.ok) return { ok: false, error: res.error }
      const { plan, createdTicketIds, startedTicketIds, backlogTicketIds } = res.result
      tx(c.db, () => {
        updateTriggerDisposition(c.db, args.triggerId, 'plan_executed')
        recordTriggerDecision(c, {
          triggerId: trig.id,
          threadId: trig.threadId,
          strength: trig.actor.human ? 'explicit' : 'inferred',
          basis: 'addressed',
          decision: 'accept',
          note: 'plan_executed',
          ticketId: createdTicketIds[0] ?? null,
          policyVersion: c.policyVersion,
          candidate: candidateFor(trig, []),
          at: c.now(),
        })
        const text =
          args.replyText?.trim() ||
          `已按计划 @plan:${plan.slug} 分配 ${createdTicketIds.length} 个任务（立即启动 ${startedTicketIds.length} 个${backlogTicketIds.length ? `，待启动 ${backlogTicketIds.length} 个` : ''}）。`
        enqueueReply(c, createdTicketIds[0] ?? null, trig.channel, text, { skipConversation: true })
        const trigTo =
          typeof trig.meta?.to === 'string' && trig.meta.to.trim() ? trig.meta.to.trim() : undefined
        ensureTriggerPersonConversationInMain(c, trig)
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'router',
            author: 'router',
            origin: 'direct',
            triggerId: trig.id,
            ...(trigTo ? { to: trigTo } : {}),
            ...(createdTicketIds[0] ? { ticketId: createdTicketIds[0] } : {}),
            text,
          },
          c.notifyChange,
        )
      })
      absorbMainBaseline([`plan:${plan.id}`, ...createdTicketIds.map((id) => `ticket:${id}`)])
      return { ok: true, createdTicketIds, startedTicketIds, backlogTicketIds }
    },

    startPlanBacklog(args) {
      const disposition = getTriggerDisposition(c.db, args.triggerId)
      if (disposition === undefined)
        return { ok: false, error: `unknown trigger ${args.triggerId}` }
      if (disposition !== 'queued') {
        return { ok: true, deduped: true, startedTicketIds: [] }
      }
      const trig = loadTrigger(c, args.triggerId)
      const res = runStartPlanBacklog(c, args.planRef, {
        ticketIds: args.ticketIds,
        by: { login: trig.actor.login, admin: true },
      })
      if (!res.ok) return { ok: false, error: res.error }
      tx(c.db, () => {
        updateTriggerDisposition(c.db, args.triggerId, 'plan_executed')
        recordTriggerDecision(c, {
          triggerId: trig.id,
          threadId: trig.threadId,
          strength: trig.actor.human ? 'explicit' : 'inferred',
          basis: 'addressed',
          decision: 'accept',
          note: 'plan_backlog_started',
          ticketId: res.startedTicketIds[0] ?? null,
          policyVersion: c.policyVersion,
          candidate: candidateFor(trig, []),
          at: c.now(),
        })
        const text =
          args.replyText?.trim() ||
          `已启动计划 @plan:${res.plan.slug} 中的 ${res.startedTicketIds.length} 个待执行任务。`
        enqueueReply(c, res.startedTicketIds[0] ?? null, trig.channel, text, {
          skipConversation: true,
        })
        const trigTo =
          typeof trig.meta?.to === 'string' && trig.meta.to.trim() ? trig.meta.to.trim() : undefined
        ensureTriggerPersonConversationInMain(c, trig)
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'router',
            author: 'router',
            origin: 'direct',
            triggerId: trig.id,
            ...(trigTo ? { to: trigTo } : {}),
            text,
          },
          c.notifyChange,
        )
      })
      absorbMainBaseline([
        `plan:${res.plan.id}`,
        ...res.startedTicketIds.map((id) => `ticket:${id}`),
      ])
      return { ok: true, startedTicketIds: res.startedTicketIds }
    },

    revisePlan(args) {
      const disposition = getTriggerDisposition(c.db, args.triggerId)
      if (disposition === undefined)
        return { ok: false, error: `unknown trigger ${args.triggerId}` }
      const planId = resolvePlanId(c.db, args.planRef)
      if (!planId) return { ok: false, error: `no such plan ${args.planRef}` }
      const planRow = getPlanById(c.db, planId)!
      if (disposition !== 'queued') {
        return { ok: true, deduped: true, ticketId: planRow.planningTicketId ?? '', planId }
      }
      const trig = loadTrigger(c, args.triggerId)
      if (planRow.planningTicketId && isPlanModeTicket(c.db, planRow.planningTicketId, planId)) {
        const tid = planRow.planningTicketId
        tx(c.db, () => {
          reopenTicketRow(c.db, tid)
          deleteStates(c.db, [
            `ticket_stopped:${tid}`,
            `role_final_report:${tid}`,
            `role_session_failed:${tid}`,
          ])
          updatePlanStatus(c.db, planId, PLAN_STATUS_CODE.drafting, c.now())
          addSubscription(c.db, tid, trig.threadId)
          bindPlanExternalChannel(c, planId, trig.channel, trig.threadId)
          insertTicketInput(c.db, tid, trig.id, contextItem(trig))
          updateTriggerDisposition(c.db, trig.id, 'plan_revised')
          recordTriggerDecision(c, {
            triggerId: trig.id,
            threadId: trig.threadId,
            strength: trig.actor.human ? 'explicit' : 'inferred',
            basis: 'addressed',
            decision: 'attach',
            note: 'plan_revised',
            ticketId: tid,
            policyVersion: c.policyVersion,
            candidate: candidateFor(trig, []),
            at: c.now(),
          })
          attachPersonTicketId(c.db, trig.id, tid, c.notifyChange)
          if (!activeAssignment(c, tid)) deliverFollowUp(c, tid)
          notePhase(c, tid)
          notePlanStatus(c, planId)
        })
        absorbMainBaseline([`plan:${planId}`, `ticket:${tid}`])
        return { ok: true, ticketId: tid, planId }
      }
      // Manual plan without a planning ticket yet: accept a new `mode: 'plan'` ticket bound to this planId.
      const rules = trig.actor.human ? [] : matchingRules(c.rules, trig)
      applyDecision(c, trig, candidateFor(trig, rules), {
        decision: 'accept',
        mode: 'plan',
        planId,
        note: 'plan_revised',
        ...(args.role || planRow.authorRole
          ? { role: args.role ?? planRow.authorRole ?? undefined }
          : {}),
      })
      const created = getLatestDecisionForTrigger(c.db, trig.id)
      if (created?.ticketId) {
        tx(c.db, () => {
          bindPlanPlanningTicket(
            c.db,
            planId,
            created.ticketId!,
            PLAN_STATUS_CODE.drafting,
            c.now(),
          )
          bindPlanExternalChannel(c, planId, trig.channel, trig.threadId)
          notePlanStatus(c, planId)
        })
      }
      absorbMainBaseline([
        `plan:${planId}`,
        ...(created?.ticketId ? [`ticket:${created.ticketId}`] : []),
      ])
      return { ok: true, ticketId: created?.ticketId ?? '', planId }
    },

    createPlanSession(args) {
      if (!c.planSessions) return { ok: false, error: 'plan sessions are not enabled on this hub' }
      const disposition = getTriggerDisposition(c.db, args.triggerId)
      if (disposition === undefined)
        return { ok: false, error: `unknown trigger ${args.triggerId}` }
      if (disposition !== 'queued') {
        const existingPlan = getLatestPlanRef(c.db)
        return {
          ok: true,
          deduped: true,
          planId: existingPlan?.id ?? 0,
          slug: existingPlan?.slug ?? '',
          sessionId: existingPlan?.sessionId ?? '',
        }
      }
      const trig = loadTrigger(c, args.triggerId)
      const slash = parseSlashCommand(trig.text)
      const title =
        args.title?.trim() ||
        (slash?.command === 'plan' ? slash.body.trim() : trig.text.trim())
          .split('\n')[0]
          .slice(0, 80) ||
        'Untitled Plan'
      const project = args.project
        ? c.projects.find((p) => p.name === args.project)
        : (extractProjectMentions(trig.text, c.projects)[0] ??
          (trig.scope ? c.projects.find((p) => p.name === trig.scope) : undefined))
      const mentionedRole = extractRoleMentions(trig.text, c.roles)[0]?.name
      const orchestratorRole = args.orchestratorRole?.trim() || mentionedRole || project?.ownerRole
      const res = tx(
        c.db,
        ():
          | { ok: true; planId: number; slug: string; sessionId: string }
          | { ok: false; error: string } => {
          const created = createPlanRecordInTx(c, {
            title,
            projectId: project?.id,
            project: project?.name,
            authorRole: orchestratorRole,
            orchestratorRole,
            initiator: trig.actor.login,
            status: 'drafting',
          })
          if (!created.ok) return { ok: false, error: created.error }
          bindPlanExternalChannel(c, created.planId, trig.channel, trig.threadId)
          updateTriggerDisposition(c.db, trig.id, 'accepted')
          recordTriggerDecision(c, {
            triggerId: trig.id,
            threadId: trig.threadId,
            strength: trig.actor.human ? 'explicit' : 'inferred',
            basis: 'plan_session',
            decision: 'accept',
            note: 'plan_session_created',
            ticketId: null,
            policyVersion: c.policyVersion,
            candidate: candidateFor(trig, []),
            at: c.now(),
          })
          const images = triggerImages(trig)
          const cardImages = images.flatMap((img) =>
            img.path ? [{ path: img.path, mimeType: img.mimeType, bytes: img.bytes }] : [],
          )
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'person',
              author: trig.actor.login,
              origin: 'direct',
              triggerId: trig.id,
              source: trig.source,
              planId: created.planId,
              to: planConversationScope(created.planId),
              text: trig.text,
              ...(images.length ? { images: conversationImages(images)! } : {}),
            },
            c.notifyChange,
          )
          enqueuePlanCard(c, {
            kind: 'start_draft',
            planId: created.planId,
            triggerId: trig.id,
            initiator: trig.actor.login,
            ...(cardImages.length ? { images: cardImages } : {}),
          })
          if (isExternalPlanChannel(trig.channel)) {
            enqueueReply(
              c,
              null,
              { ...trig.channel, planId: created.planId },
              `[Plan #${created.planId} · @plan:${created.slug}]\n已创建计划「${title}」，正在起草方案。后续直接回复本消息即可继续对话。`,
              { skipConversation: true },
            )
          }
          emitMainPlanForwardReceipt(
            c,
            trig,
            { id: created.planId, slug: created.slug, title },
            `已创建计划「${title}」（@plan:${created.slug}），正在 Plan 会话中起草方案。`,
          )
          return {
            ok: true,
            planId: created.planId,
            slug: created.slug,
            sessionId: created.sessionId,
          }
        },
      )
      if (res.ok) absorbMainBaseline([`plan:${res.planId}`])
      return res
    },

    forwardToPlan(args) {
      if (!c.planSessions) return { ok: false, error: 'plan sessions are not enabled on this hub' }
      const disposition = getTriggerDisposition(c.db, args.triggerId)
      if (disposition === undefined)
        return { ok: false, error: `unknown trigger ${args.triggerId}` }
      const planId = resolvePlanId(c.db, args.planRef)
      if (!planId) return { ok: false, error: `no such plan ${args.planRef}` }
      const planRow = getPlanById(c.db, planId)
      if (!planRow) return { ok: false, error: `no such plan ${args.planRef}` }
      const sessionId = planRow.sessionId ?? `plan_sess_${planRow.id}`
      if (disposition !== 'queued') {
        return { ok: true, deduped: true, planId, sessionId }
      }
      const trig = loadTrigger(c, args.triggerId)
      const by = { login: trig.actor.login, admin: c.allowlist.includes(trig.actor.login) }
      if (args.humanIntent === 'approve') {
        const execRes = runExecutePlan(c, planId, {
          mode: args.mode ?? 'auto',
          stepKeys: args.stepKeys,
          roleOverrides: args.roleOverrides,
          by,
        })
        if (!execRes.ok) return { ok: false, error: execRes.error }
        tx(c.db, () => {
          bindPlanExternalChannel(c, planId, trig.channel, trig.threadId)
          updateTriggerDisposition(c.db, trig.id, 'accepted')
          recordTriggerDecision(c, {
            triggerId: trig.id,
            threadId: trig.threadId,
            strength: trig.actor.human ? 'explicit' : 'inferred',
            basis: 'plan_session',
            decision: 'direct',
            note: 'plan_approved_forwarded',
            ticketId: null,
            policyVersion: c.policyVersion,
            candidate: candidateFor(trig, []),
            at: c.now(),
          })
          if (isExternalPlanChannel(trig.channel)) {
            enqueueReply(
              c,
              null,
              { ...trig.channel, planId },
              `[Plan #${planRow.id} · @plan:${planRow.slug}]\n已收到批准指令，正在启动执行（创建 ${execRes.result.createdTicketIds.length} 个任务，启动 ${execRes.result.startedTicketIds.length} 个）。`,
              { skipConversation: true },
            )
          }
          emitMainPlanForwardReceipt(
            c,
            trig,
            { id: planRow.id, slug: planRow.slug, title: planRow.title },
            `已批准计划「${planRow.title}」（@plan:${planRow.slug}），正在启动执行（创建 ${execRes.result.createdTicketIds.length} 个任务，启动 ${execRes.result.startedTicketIds.length} 个）。`,
          )
        })
        absorbMainBaseline([
          `plan:${planId}`,
          ...execRes.result.createdTicketIds.map((id) => `ticket:${id}`),
        ])
        return { ok: true, planId, sessionId }
      }
      if (args.humanIntent === 'accept') {
        const accRes = runAcceptPlan(c, planId, { by })
        if (!accRes.ok) return { ok: false, error: accRes.error }
        tx(c.db, () => {
          bindPlanExternalChannel(c, planId, trig.channel, trig.threadId)
          updateTriggerDisposition(c.db, trig.id, 'accepted')
          recordTriggerDecision(c, {
            triggerId: trig.id,
            threadId: trig.threadId,
            strength: trig.actor.human ? 'explicit' : 'inferred',
            basis: 'plan_session',
            decision: 'direct',
            note: 'plan_accepted_forwarded',
            ticketId: null,
            policyVersion: c.policyVersion,
            candidate: candidateFor(trig, []),
            at: c.now(),
          })
          if (isExternalPlanChannel(trig.channel)) {
            enqueueReply(
              c,
              null,
              { ...trig.channel, planId },
              `[Plan #${planRow.id} · @plan:${planRow.slug}]\n计划已验收通过并结项。`,
              { skipConversation: true },
            )
          }
          emitMainPlanForwardReceipt(
            c,
            trig,
            { id: planRow.id, slug: planRow.slug, title: planRow.title },
            `计划「${planRow.title}」（@plan:${planRow.slug}）已验收通过并结项。`,
          )
        })
        absorbMainBaseline([`plan:${planId}`])
        return { ok: true, planId, sessionId }
      }
      const res = tx(c.db, () => {
        bindPlanExternalChannel(c, planId, trig.channel, trig.threadId)
        updateTriggerDisposition(c.db, trig.id, 'accepted')
        recordTriggerDecision(c, {
          triggerId: trig.id,
          threadId: trig.threadId,
          strength: trig.actor.human ? 'explicit' : 'inferred',
          basis: 'plan_session',
          decision: 'direct',
          note: 'plan_forwarded',
          ticketId: null,
          policyVersion: c.policyVersion,
          candidate: candidateFor(trig, []),
          at: c.now(),
        })
        const images = triggerImages(trig)
        const cardImages = images.flatMap((img) =>
          img.path ? [{ path: img.path, mimeType: img.mimeType, bytes: img.bytes }] : [],
        )
        const messageId =
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'person',
              author: trig.actor.login,
              origin: 'direct',
              triggerId: trig.id,
              source: trig.source,
              planId,
              to: planConversationScope(planId),
              text: trig.text,
              ...(images.length ? { images: conversationImages(images)! } : {}),
            },
            c.notifyChange,
          ) ?? 0
        dismissPendingHumanQuestionsForPlanInTx(c, planId, 'human_reply')
        enqueuePlanCard(c, {
          kind: 'human_message',
          planId,
          messageId,
          triggerId: trig.id,
          actor: trig.actor.login,
          source: 'main_forward',
          ...(cardImages.length ? { images: cardImages } : {}),
        })
        emitMainPlanForwardReceipt(
          c,
          trig,
          { id: planRow.id, slug: planRow.slug, title: planRow.title },
          `已转交至计划「${planRow.title}」（@plan:${planRow.slug}）处理。`,
        )
        return { ok: true as const, planId, sessionId }
      })
      absorbMainBaseline([`plan:${planId}`])
      return res
    },

    decisionFor(triggerId: string) {
      const row = getLatestDecisionForTrigger(c.db, triggerId)
      return row
        ? {
            decision: row.decision as RouteDecision['decision'],
            ...(row.note ? { note: row.note } : {}),
          }
        : undefined
    },

    ...(c.subscribeDecision
      ? {
          onDecision(
            triggerId: string,
            listener: (decision: { decision: RouteDecision['decision']; note?: string }) => void,
          ) {
            return c.subscribeDecision!(triggerId, listener)
          },
        }
      : {}),
  }
}

function buildRecentTickets(
  c: Ctx,
  actorLogin: string,
  handbackFrom?: string,
): RecentTicketContext[] {
  const rows = listRecentUnarchivedTicketsForInitiator(c.db, actorLogin, 9)

  return rows
    .filter((row) => row.id !== handbackFrom)
    .slice(0, 8)
    .map((row) => {
      const phase = phaseOf({ db: c.db, now: c.now }, row.id, row.ended, row.archived)
      const title = getState(c.db, `ticket_title:${row.id}`) ?? row.shortName
      const placement = row.placement
        ? (JSON.parse(row.placement) as { role?: string; project?: string })
        : undefined
      const mandate = JSON.parse(row.mandate) as { triggerId?: string }
      const origTrig = mandate.triggerId
        ? getTriggerRecord(c.db, mandate.triggerId)?.trigger
        : undefined
      const originRequest = origTrig ? compactText(origTrig.text, 200) : undefined

      const rawLastUser = compactText(getLatestHumanInputText(c.db, row.id), 200)
      const lastUserMessage = rawLastUser && rawLastUser !== originRequest ? rawLastUser : undefined

      const hasActiveWorker = hasActiveAssignment(c.db, row.id)
      const isWorking = hasActiveWorker || phase === 'working' || phase === 'working/queued'

      let endedReason: string | undefined
      if (row.ended) {
        try {
          const parsed = JSON.parse(row.ended) as { reason?: unknown }
          if (typeof parsed?.reason === 'string' && parsed.reason) endedReason = parsed.reason
        } catch {
          // ignore malformed ended JSON
        }
      }

      let lastOutcome: string | undefined
      let lastFailedReason: string | undefined
      if (!isWorking) {
        const finalReportIdVal = getState(c.db, `role_final_report:${row.id}`)
        const finalReportId = finalReportIdVal !== undefined ? Number(finalReportIdVal) : undefined
        const reportRow =
          finalReportId !== undefined && Number.isFinite(finalReportId)
            ? getReportStatusAndData(c.db, finalReportId)
            : getLatestNonProgressReport(c.db, row.id)
        if (reportRow) {
          const rep = JSON.parse(reportRow.data) as Report
          const rawOutcome = rep.deliverable
            ? [rep.deliverable.title, rep.deliverable.body].filter(Boolean).join(': ')
            : rep.summary
          lastOutcome = compactText(rawOutcome, 280)
        }
        const fail = getStateJson<{ reason?: string; detail?: string }>(
          c.db,
          `role_session_failed:${row.id}`,
        )
        if (fail) {
          if (typeof fail.reason === 'string' && fail.reason) lastFailedReason = fail.reason
          if (!lastOutcome && fail.detail) {
            lastOutcome = compactText(fail.detail, 280)
          }
        }
      }

      return {
        id: row.id,
        title,
        shortName: row.shortName,
        phase,
        ...(endedReason ? { endedReason } : {}),
        ...(lastFailedReason ? { lastFailedReason } : {}),
        ...(placement?.role ? { role: placement.role } : {}),
        ...(placement?.project ? { project: placement.project } : {}),
        ...(typeof row.planId === 'number' ? { planId: row.planId } : {}),
        ...(hasActiveWorker ? { hasActiveWorker: true } : {}),
        lastActiveAgoSec: Math.max(0, Math.round((c.now() - row.lastActiveAt) / 1000)),
        ...(originRequest ? { originRequest } : {}),
        ...(lastUserMessage ? { lastUserMessage } : {}),
        ...(lastOutcome ? { lastOutcome } : {}),
      }
    })
}

function imageCountOf(meta: Record<string, unknown>): number {
  return Array.isArray(meta.images) && meta.images.length ? meta.images.length : 0
}

// A conversation entry's own words: what eval summarises and `read_message` returns in full.
function conversationTextOf(entry: ConversationEntry): string {
  const taskCardsSummary =
    Array.isArray(entry.taskCards) && entry.taskCards.length
      ? entry.taskCards.map((tc) => `${tc.title}: ${tc.summary}`).join('; ')
      : ''
  if (entry.questionCard) return formatQuestionSummaryText(entry.questionCard)
  return entry.taskCard?.summary || entry.planNotice?.summary || entry.text || taskCardsSummary
}

// Who may see a conversation entry. eval applies it when it summarises `recentConversation`,
// and `read_message` applies the same rule so reading a message in full never widens it.
function conversationBelongsTo(
  c: Ctx,
  entry: ConversationEntry,
  actorLogin: string,
  scope: string,
): boolean {
  const initiatorOf = (ticketId: string): string | undefined => getTicketInitiator(c.db, ticketId)
  const triggerActorOf = (triggerId: string): string | undefined =>
    getTriggerActorLogin(c.db, triggerId)
  const planInitiatorOf = (planId: number): string | undefined =>
    getPlanOwner(c.db, planId)?.initiator
  const questionInitiatorOf = (questionId: string): string | undefined =>
    getQuestionInitiator(c.db, questionId)
  return (
    (scope.startsWith('plan:') && entry.to === scope) ||
    (entry.speaker === 'person' && entry.author === actorLogin) ||
    (!!entry.ticketId && initiatorOf(entry.ticketId) === actorLogin) ||
    (Array.isArray(entry.taskCards) &&
      entry.taskCards.some((tc) => initiatorOf(tc.ticketId) === actorLogin)) ||
    (entry.speaker === 'router' &&
      !!entry.triggerId &&
      triggerActorOf(entry.triggerId) === actorLogin) ||
    (!!entry.planNotice?.planId && planInitiatorOf(entry.planNotice.planId) === actorLogin) ||
    (!!entry.questionCard?.questionId &&
      questionInitiatorOf(entry.questionCard.questionId) === actorLogin)
  )
}

function buildRecentConversation(
  c: Ctx,
  actorLogin: string,
  currentTriggerId: string,
  targetTo?: string,
): RecentConversationItem[] {
  const scope = targetTo?.trim() || 'main'
  const rows = listRecentConversationSummaries(c.db, scope, 20)
  const items: RecentConversationItem[] = []
  for (const r of rows) {
    const entry = JSON.parse(r.body) as ConversationEntry
    if (entry.triggerId === currentTriggerId) continue
    if (!conversationBelongsTo(c, entry, actorLogin, scope)) continue
    const imageCount = r.imageCount
    const full = conversationTextOf(entry)
    const cleanFull = full.replace(/\s+/g, ' ').trim()
    const truncatedRes = cleanFull
      ? truncateHeadTail(cleanFull, { maxChars: 240, headRatio: 0.6, singleLine: true })
      : { text: '', truncated: false, omittedChars: 0 }
    const text = truncatedRes.text || (imageCount ? `[${imageCount} image(s)]` : '')
    if (!text) continue
    items.push({
      id: r.id,
      speaker: entry.speaker,
      author: entry.author,
      ...(entry.origin ? { origin: entry.origin } : {}),
      ...(entry.role ? { role: entry.role } : {}),
      ...(entry.ticketId ? { ticketId: entry.ticketId } : {}),
      ...(entry.status ? { status: entry.status } : {}),
      agoSec: Math.max(0, Math.round((c.now() - r.at) / 1000)),
      text,
      chars: full.length,
      ...(truncatedRes.truncated ? { truncated: true } : {}),
      ...(imageCount ? { imageCount } : {}),
    })
    if (items.length >= 6) break
  }
  return items.reverse()
}

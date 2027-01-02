// Eval (§6): hand the candidate to the main session, record the Decision, and on accept
// create Ticket + Mandate + Subscription + first Assignment in one transaction.
// applyDecision is also the entry the main session's route tool calls (§6.1); it is
// idempotent per trigger, so a decision cannot land twice.
import { randomUUID } from 'node:crypto'
import type { Trigger } from '../../domain/trigger.ts'
import {
  isHighRiskPermissionOverride,
  isReadOnlyTicket,
  parsePermissionMode,
  parseSandboxPolicy,
  parseThinkingLevel,
  type ClaudePermissionMode,
  type CodexSandboxPolicy,
  type ThinkingLevel,
} from '../../protocol/assignment.ts'
import { parseExternalIssueRef } from '../../protocol/external-issues.ts'
import { appendConversation, attachPersonTicketId } from '../store/conversation.ts'
import type { Candidate } from '../session/main-session.ts'
import {
  extractPlanMentions,
  extractRoleMentions,
  parseSlashCommand,
  stripSkillAppendix,
} from '../shared/mentions.ts'
import { exportSyncedPlanDoc } from '../orchestration/plans/plan-sessions.ts'
import {
  createPlanRecordInTx,
  notePlanStatus,
  resolvePlanId,
} from '../orchestration/plans/plans.ts'
import { matchingRules, type Rule } from '../shared/policy.ts'
import {
  findProjectByRef,
  projectSummaryLine,
  projectWorkspaceOf,
  resolveProject,
} from '../shared/projects.ts'
import { declineAgentQuestionInTx, pendingRouterQuestion } from '../orchestration/questions.ts'
import { hasRouterConversationForTrigger } from '../repos/conversations.ts'
import { deleteStates, hasState, setState } from '../repos/kv.ts'
import { getPlanProjectRef, listPlanIdAndSlugs } from '../repos/plans.ts'
import {
  addSubscription,
  addTicketDependenciesIfExist,
  getTicketLifecycle,
  getTicketTitleContext,
  insertTicket,
  insertTicketInput,
  reopenTicketRow,
  ticketShortNameExists,
} from '../repos/tickets.ts'
import {
  getTriggerDisposition,
  getTriggerRecord,
  updateTriggerDisposition,
} from '../repos/triggers.ts'
import { isUserAdmin } from '../repos/users.ts'
import { enqueueRoleCard } from '../orchestration/roles.ts'
import { isPortable, type ProjectConfig } from '../../config/defaults.ts'
import { clearSnoozeInTx } from '../services/snooze.ts'
import { tx } from '../store/db.ts'
import { activeAssignment, createAssignment, deliverFollowUp } from './assignments.ts'
import {
  formatDeferredTrackingNotice,
  formatEvalFailureNotice,
  formatEvalFailureReason,
  formatRoleUnplacedNotice,
} from './copy.ts'
import {
  enqueueEffect,
  enqueueReply,
  loadTrigger,
  notePhase,
  recordTriggerDecision,
  ticketPlacement,
  type Ctx,
  type TicketPlacement,
} from './context.ts'
import { hasUnmetDependencies, saveDeferredStart, setTicketBacklog } from './dependencies.ts'
import {
  contextItem,
  contextItemsForTrigger,
  ensureTriggerPersonConversationInMain,
  incomingClass,
  intoLongLived,
  longLivedTicket,
  raiseDataClass,
} from './intake.ts'
import { journal } from '../store/journal.ts'
import { providerAllowed } from './placement.ts'
import { supersedePendingRelays } from './reports.ts'

export interface Decision {
  decision: 'accept' | 'attach' | 'ignore' | 'stop' | 'direct'
  note?: string
  shortName?: string
  role?: string
  project?: string
  ticketId?: string
  mode?: 'work' | 'plan'
  planId?: number
  rules?: string[]
  assessment?: { ruleId: string; hit: boolean; why: string }[]
}

export function candidateFor(trigger: Trigger, rules: Rule[]): Candidate {
  return {
    triggerId: trigger.id,
    threadId: trigger.threadId,
    strength: trigger.actor.human ? 'explicit' : 'inferred',
    ...(trigger.actor.human ? {} : { rules: rules.map((x) => x.id) }),
    actor: trigger.actor.login,
    text: trigger.text,
    meta: trigger.meta,
  }
}

// The question a trigger was created for, when the trigger is the one `ask_agent_question`
// wrote: an internal trigger named after its question. Any other trigger carrying the meta is
// not an agent question, so no source can forge one to reach the Router past the Policy rules.
function agentQuestionIdOf(trigger: Trigger): string | undefined {
  const id =
    typeof trigger.meta?.agentQuestionId === 'string' ? trigger.meta.agentQuestionId.trim() : ''
  return id && trigger.source === 'internal' && trigger.id === `agent_question:${id}`
    ? id
    : undefined
}

function sessionNoticeIdOf(trigger: Trigger): string | undefined {
  const id =
    typeof trigger.meta?.sessionNoticeId === 'string' ? trigger.meta.sessionNoticeId.trim() : ''
  return id && trigger.source === 'internal' && trigger.id === `session_notice:${id}`
    ? id
    : undefined
}

// `failEval` runs inside the give-up transaction; a mirrored Plan file is written after it commits.
function exportPlanDocAfterCommit(c: Ctx, planId: number): void {
  queueMicrotask(() => {
    try {
      exportSyncedPlanDoc(c, planId)
    } catch {
      // The DB stays the source of truth; a later export catches up.
    }
  })
}

export async function runEval(c: Ctx, payload: { triggerId: string }) {
  const trigger = loadTrigger(c, payload.triggerId)
  const agentQuestionId = agentQuestionIdOf(trigger)
  if (agentQuestionId) {
    await runAgentQuestionEval(c, trigger, agentQuestionId)
    return
  }
  const sessionNoticeId = sessionNoticeIdOf(trigger)
  if (sessionNoticeId) {
    await runSessionNoticeEval(c, trigger, sessionNoticeId)
    return
  }
  // Inferred work is decided by the rules it matches, in code (§14.3): auto accepts, observe
  // records that it would. Explicit requests go to the main session.
  const rules = trigger.actor.human ? [] : matchingRules(c.rules, trigger)
  const auto = rules.find((x) => x.mode === 'auto')
  const candidate = candidateFor(trigger, rules)
  const r: Decision | undefined = trigger.actor.human
    ? (await c.mainSession.route([candidate])).find((x) => x.triggerId === trigger.id)
    : auto
      ? { decision: 'accept' }
      : { decision: 'ignore', note: 'would_accept' }
  if (!r) return
  applyDecision(c, trigger, candidate, r, auto)
}

// A PlanSession's question for the Router: the main session answers or declines it, never
// routes it. Whatever it returns, the question is settled by the end of the turn — answered,
// declined by the Router, or declined for it — so the PlanSession is always woken.
async function runAgentQuestionEval(c: Ctx, trigger: Trigger, questionId: string): Promise<void> {
  if (!pendingRouterQuestion(c.db, questionId)) {
    // Already settled (answered, declined, or closed with its Plan): just retire the trigger.
    updateTriggerDisposition(c.db, trigger.id, 'handled_direct', { onlyIfQueued: true })
    return
  }
  const candidate = candidateFor(trigger, [])
  const decided = (await c.mainSession.route([candidate])).find((x) => x.triggerId === trigger.id)
  applyDecision(
    c,
    trigger,
    candidate,
    decided?.decision === 'direct'
      ? decided
      : { decision: 'direct', note: 'agent_question_unsettled' },
  )
  if (pendingRouterQuestion(c.db, questionId)) {
    const declined = tx(c.db, () =>
      declineAgentQuestionInTx(c, { questionId, reason: 'Router 未作答', by: 'router' }),
    )
    if (declined.ok && typeof declined.question.planId === 'number')
      exportSyncedPlanDoc(c, declined.question.planId)
  }
}

async function runSessionNoticeEval(c: Ctx, trigger: Trigger, noticeId: string): Promise<void> {
  const candidate = candidateFor(trigger, [])
  const decided = (await c.mainSession.route([candidate])).find((x) => x.triggerId === trigger.id)
  applyDecision(
    c,
    trigger,
    candidate,
    decided?.decision === 'direct'
      ? decided
      : { decision: 'direct', note: 'session_notice_unsettled' },
  )
  c.hooks?.settleNoticeFallback?.(c, noticeId, 'Router 未显式处置通知')
}

// Called inside the give-up transaction when an `eval` effect fails permanently.
export function failEval(c: Ctx, payload: { triggerId: string }, err: unknown) {
  const disposition = getTriggerDisposition(c.db, payload.triggerId)
  if (disposition !== 'queued') return
  const rawReason = (err as { reason?: unknown })?.reason
  const reason =
    typeof rawReason === 'string' && rawReason.trim() ? rawReason.trim() : 'eval_failed'
  const error = (err instanceof Error ? err.message : String(err)).slice(0, 500)
  updateTriggerDisposition(c.db, payload.triggerId, 'eval_failed', { reason })
  journal(c, 'eval.failed', { triggerId: payload.triggerId }, { reason, error })
  let to: string | undefined
  let handbackFrom: string | undefined
  let agentQuestionId: string | undefined
  const trigRec = getTriggerRecord(c.db, payload.triggerId)
  if (trigRec?.trigger) {
    const trig = trigRec.trigger
    if (typeof trig.meta?.to === 'string' && trig.meta.to.trim()) to = trig.meta.to.trim()
    if (typeof trig.meta?.handbackFrom === 'string' && trig.meta.handbackFrom.trim())
      handbackFrom = trig.meta.handbackFrom.trim()
    agentQuestionId = agentQuestionIdOf(trig)
  }
  if (agentQuestionId) {
    // The Router never got to answer: decline for it so the PlanSession is woken and can
    // decide with the person instead of waiting on a turn that will not come.
    const declined = declineAgentQuestionInTx(c, {
      questionId: agentQuestionId,
      reason: `主会话回合失败（${formatEvalFailureReason(reason)}）`,
      by: 'router',
    })
    if (declined.ok && typeof declined.question.planId === 'number')
      exportPlanDocAfterCommit(c, declined.question.planId)
  }
  if (handbackFrom) {
    notePhase(c, handbackFrom)
    c.notifyChange?.({ kind: 'ticket', ticketId: handbackFrom })
  }
  appendConversation(
    c.db,
    c.now,
    {
      speaker: 'router',
      author: 'router',
      origin: 'system',
      originMeta: { sourceKind: 'system' },
      triggerId: payload.triggerId,
      ...(to ? { to } : {}),
      status: 'failed',
      text: formatEvalFailureNotice(reason, error),
    },
    c.notifyChange,
  )
}

// Apply a routing decision in one transaction. Skips triggers already resolved: the
// route tool and a retried eval may both arrive at the same decision.
export function applyDecision(
  c: Ctx,
  trigger: Trigger,
  candidate: Candidate,
  r: Decision,
  auto?: Rule,
) {
  const handbackFrom =
    typeof trigger.meta.handbackFrom === 'string' ? trigger.meta.handbackFrom : undefined
  const hasExplicitDeps = Array.isArray(trigger.meta.dependsOn) && trigger.meta.dependsOn.length > 0
  const isExplicitBacklog = trigger.meta.startMode === 'backlog'
  if (
    r.decision === 'attach' &&
    (trigger.meta.fork === true ||
      isExplicitBacklog ||
      hasExplicitDeps ||
      (handbackFrom && r.ticketId === handbackFrom))
  ) {
    r = { ...r, decision: 'accept', ticketId: undefined }
  }
  tx(c.db, () => {
    if (getTriggerDisposition(c.db, trigger.id) !== 'queued') return
    // Another match may have opened the long-lived ticket while this one waited for Eval.
    const home = auto?.ticket === 'long_lived' ? longLivedTicket(c, trigger) : undefined
    if (home) {
      updateTriggerDisposition(c.db, trigger.id, 'fanned_out')
      intoLongLived(c, home, trigger)
      return
    }
    const ticketId =
      r.decision === 'accept'
        ? `T-${randomUUID().slice(0, 8)}`
        : r.decision === 'attach'
          ? r.ticketId!
          : null
    recordTriggerDecision(c, {
      triggerId: trigger.id,
      threadId: trigger.threadId,
      strength: candidate.strength,
      basis: trigger.actor.human ? 'addressed' : 'rule',
      decision: r.decision,
      note: r.note || null,
      ticketId,
      policyVersion: c.policyVersion,
      candidate: {
        ...candidate,
        ...(r.rules ? { rulesHit: r.rules } : {}),
        ...(r.assessment ? { assessment: r.assessment } : {}),
      },
      at: c.now(),
    })
    journal(
      c,
      'eval.decided',
      { triggerId: trigger.id, ticketId },
      {
        decision: r.decision,
        strength: candidate.strength,
        policy: c.policyVersion,
        ...(r.note ? { note: r.note } : {}),
        ...(r.rules?.length ? { rules: r.rules.join(',') } : {}),
      },
    )
    if (r.decision === 'attach' && r.ticketId) {
      updateTriggerDisposition(c.db, trigger.id, 'attached')
      const target = getTicketLifecycle(c.db, r.ticketId)
      if (target?.ended || target?.archived) {
        // Routing a message to an ended or archived ticket takes it up again, like `superagent reply` does.
        reopenTicketRow(c.db, r.ticketId)
        deleteStates(c.db, [
          `ticket_stopped:${r.ticketId}`,
          `role_final_report:${r.ticketId}`,
          `role_session_failed:${r.ticketId}`,
        ])
        journal(
          c,
          'ticket.reopened',
          { ticketId: r.ticketId },
          { by: trigger.actor.login, ...(target.archived ? { fromArchived: true } : {}) },
        )
      }
      if (target) {
        addSubscription(c.db, r.ticketId, trigger.threadId)
        insertTicketInput(c.db, r.ticketId, trigger.id, contextItem(trigger))
        if (trigger.actor.human) {
          supersedePendingRelays(c, r.ticketId)
          clearSnoozeInTx(c, 'ticket', r.ticketId, {
            by: trigger.actor.login,
            reason: 'human_message',
          })
        }
        ensureTriggerPersonConversationInMain(c, trigger, { ticketId: r.ticketId })
        attachPersonTicketId(c.db, trigger.id, r.ticketId, c.notifyChange)
        raiseDataClass(c, r.ticketId, trigger)
        enqueueReply(c, r.ticketId, trigger.channel, `Carrying that on as part of ${r.ticketId}.`)
        // An idle ticket has no run ending soon to pick the input up: deliver the follow-up now.
        if (!activeAssignment(c, r.ticketId)) deliverFollowUp(c, r.ticketId)
        notePhase(c, r.ticketId)
      }
      if (handbackFrom) {
        notePhase(c, handbackFrom)
        c.notifyChange?.({ kind: 'ticket', ticketId: handbackFrom })
      }
      return
    }
    const trigTo =
      typeof trigger.meta.to === 'string' && trigger.meta.to.trim()
        ? trigger.meta.to.trim()
        : undefined
    if (r.decision === 'stop') {
      updateTriggerDisposition(c.db, trigger.id, 'stopped')
      if (handbackFrom) {
        notePhase(c, handbackFrom)
        c.notifyChange?.({ kind: 'ticket', ticketId: handbackFrom })
      }
      if (trigger.actor.human) {
        ensureTriggerPersonConversationInMain(c, trigger)
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'router',
            author: 'router',
            origin: 'system',
            originMeta: { sourceKind: 'system' },
            triggerId: trigger.id,
            ...(trigTo ? { to: trigTo } : {}),
            status: 'dropped',
            text: r.note?.trim() ? `已停止处理：${r.note.trim()}` : '主会话已停止处理该请求。',
          },
          c.notifyChange,
        )
      }
      return
    }
    if (r.decision === 'direct') {
      updateTriggerDisposition(c.db, trigger.id, 'handled_direct')
      if (handbackFrom) {
        notePhase(c, handbackFrom)
        c.notifyChange?.({ kind: 'ticket', ticketId: handbackFrom })
      } else {
        c.notifyChange?.({ kind: 'trigger' })
      }
      return
    }
    if (!ticketId) {
      updateTriggerDisposition(c.db, trigger.id, r.decision)
      if (handbackFrom) {
        notePhase(c, handbackFrom)
        c.notifyChange?.({ kind: 'ticket', ticketId: handbackFrom })
      }
      if (trigger.actor.human) {
        if (
          !hasRouterConversationForTrigger(c.db, trigger.id) &&
          !hasState(c.db, `session_replied:${trigger.id}`)
        ) {
          ensureTriggerPersonConversationInMain(c, trigger)
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'router',
              author: 'router',
              origin: 'system',
              originMeta: { sourceKind: 'system' },
              triggerId: trigger.id,
              ...(trigTo ? { to: trigTo } : {}),
              status: 'dropped',
              text: r.note?.trim()
                ? `未创建工单：${r.note.trim()}`
                : '主会话判定该消息无需创建工单。',
            },
            c.notifyChange,
          )
        }
      }
      return
    }
    // Work an agent asked for is done for the person behind the chain, never for more (§6.3).
    const origin = trigger.origin ? ticketPlacement(c, trigger.origin.ticketId) : null
    const initiator = origin?.initiator ?? auto?.owner ?? trigger.actor.login
    const mandate = auto
      ? {
          strength: 'inferred',
          basis: 'rule',
          rules: rulesHit(r, rulesOf(c, trigger)),
          tell: auto.tell ?? 'always',
          ...(auto.ticket === 'long_lived' ? { longLived: auto.id } : {}),
          initiator,
          triggerId: trigger.id,
        }
      : { strength: 'explicit', basis: 'addressed', initiator, triggerId: trigger.id }
    let boundPlanId: number | undefined =
      typeof r.planId === 'number' ? resolvePlanId(c.db, r.planId) : undefined
    if (boundPlanId === undefined && stripSkillAppendix(trigger.text).includes('@plan:')) {
      const planRows = listPlanIdAndSlugs(c.db)
      const mentionedPlan = extractPlanMentions(trigger.text, planRows)[0]
      if (mentionedPlan) boundPlanId = mentionedPlan.id
    }
    let project = resolveProject(c.projects, {
      text: trigger.text,
      hintedProject: r.project,
      scope: trigger.scope,
    })
    if (!project && boundPlanId !== undefined) {
      const planProj = getPlanProjectRef(c.db, boundPlanId)
      if (planProj && (planProj.projectId || planProj.projectName)) {
        project = findProjectByRef(c.projects, {
          id: planProj.projectId,
          name: planProj.projectName,
        })
      }
    }
    const effectiveScope = trigger.scope ?? project?.name
    const mentionedRole = extractRoleMentions(trigger.text, c.roles)[0]?.name
    const explicitRole =
      typeof trigger.meta.role === 'string' && c.roles.some((x) => x.name === trigger.meta.role)
        ? trigger.meta.role
        : undefined
    const projectOwnerRole =
      project?.ownerRole && c.roles.some((x) => x.name === project.ownerRole)
        ? project.ownerRole
        : undefined
    const roleName =
      c.roles.length > 0
        ? (auto?.role ??
          mentionedRole ??
          explicitRole ??
          projectOwnerRole ??
          r.role ??
          c.settings.defaultRole ??
          c.roles.find((x) => x.name !== (c.settings.review?.role ?? 'reviewer'))?.name ??
          c.roles[0].name)
        : undefined
    const roleCfg = roleName ? c.roles.find((x) => x.name === roleName) : undefined
    const dataClass = incomingClass(
      c,
      effectiveScope && !trigger.scope ? { ...trigger, scope: effectiveScope } : trigger,
    )
    const roleUnplaced =
      roleCfg && !providerAllowed(roleCfg.model.provider, dataClass, c.settings.placement)
        ? 'provider_not_allowed'
        : undefined
    const isDirectReviewRole = roleName === (c.settings.review?.role ?? 'reviewer')
    const defaultCapability =
      isDirectReviewRole && c.settings.review?.capability
        ? c.settings.review.capability
        : c.settings.defaultClass
    const slashCmd = parseSlashCommand(trigger.text)
    const isPlanMode =
      trigger.meta.mode === 'plan' || r.mode === 'plan' || slashCmd?.command === 'plan'
    const rawTitleText =
      (typeof trigger.meta?.title === 'string' && trigger.meta.title.trim()) ||
      (slashCmd?.command === 'plan' ? slashCmd.body : trigger.text) ||
      ''
    const initialTitle = summarizeTicketTitle(
      rawTitleText,
      r.shortName || ticketId.toLowerCase(),
      ticketId,
      auto?.id,
    )

    if (isPlanMode && !boundPlanId) {
      const created = createPlanRecordInTx(c, {
        title: initialTitle,
        projectId: project?.id,
        project: project?.name,
        authorRole: roleName,
        planningTicketId: ticketId,
        initiator,
        status: 'drafting',
      })
      if (created.ok) boundPlanId = created.planId
    }

    const externalIssue = parseExternalIssueRef(trigger.meta.externalIssue)
    let permissionModeOverride: ClaudePermissionMode | undefined
    let sandboxPolicyOverride: CodexSandboxPolicy | undefined
    let effortOverride: ThinkingLevel | undefined
    try {
      permissionModeOverride = parsePermissionMode(trigger.meta.permissionMode, 'permissionMode')
    } catch {
      permissionModeOverride = undefined
    }
    try {
      sandboxPolicyOverride = parseSandboxPolicy(trigger.meta.sandboxPolicy, 'sandboxPolicy')
    } catch {
      sandboxPolicyOverride = undefined
    }
    try {
      effortOverride = parseThinkingLevel(trigger.meta.effort, 'effort')
    } catch {
      effortOverride = undefined
    }
    const readOnlyTicket = isReadOnlyTicket({
      mode: isPlanMode ? 'plan' : undefined,
      role: roleName,
      capability: auto?.capability ?? defaultCapability,
      review: c.settings.review,
    })
    if (readOnlyTicket) {
      if (permissionModeOverride && permissionModeOverride !== 'plan') {
        permissionModeOverride = undefined
      }
      if (sandboxPolicyOverride && sandboxPolicyOverride !== 'read-only') {
        sandboxPolicyOverride = undefined
      }
    }
    if (
      isHighRiskPermissionOverride({
        permissionMode: permissionModeOverride,
        sandboxPolicy: sandboxPolicyOverride,
      })
    ) {
      const isAdminActor = Boolean(trigger.actor.login) && isUserAdmin(c.db, trigger.actor.login)
      if (!isAdminActor) {
        if (isHighRiskPermissionOverride({ permissionMode: permissionModeOverride })) {
          permissionModeOverride = undefined
        }
        if (isHighRiskPermissionOverride({ sandboxPolicy: sandboxPolicyOverride })) {
          sandboxPolicyOverride = undefined
        }
      }
    }
    const placement: TicketPlacement = {
      capability: auto?.capability ?? defaultCapability,
      dataClass,
      initiator,
      source: trigger.source,
      ...(roleName ? { role: roleName } : {}),
      ...(roleUnplaced ? { roleUnplaced } : {}),
      ...(effectiveScope ? { scope: effectiveScope } : {}),
      ...(project
        ? {
            ...(project.id ? { projectId: project.id } : {}),
            project: project.name,
            workspace: projectWorkspaceOf(project),
          }
        : {}),
      ...(externalIssue ? { externalIssue } : {}),
      ...(isPlanMode ? { mode: 'plan' as const } : {}),
      ...(boundPlanId !== undefined ? { planId: boundPlanId } : {}),
      ...(permissionModeOverride ? { permissionMode: permissionModeOverride } : {}),
      ...(sandboxPolicyOverride ? { sandboxPolicy: sandboxPolicyOverride } : {}),
      ...(effortOverride ? { effort: effortOverride } : {}),
      portable:
        isPortable(c.settings, trigger.source, effectiveScope) &&
        origin?.portable !== false &&
        auto?.portable !== false,
      ...(trigger.inPlace ? { inPlace: true } : {}),
    }
    const shortName =
      r.shortName?.trim() ||
      buildReadableShortName(rawTitleText, ticketId, c.now(), (candidateName) =>
        ticketShortNameExists(c.db, candidateName),
      )
    insertTicket(c.db, {
      id: ticketId,
      shortName,
      mandate,
      channel: trigger.channel,
      placement,
      planId: boundPlanId,
      createdAt: c.now(),
    })
    journal(
      c,
      'ticket.created',
      { triggerId: trigger.id, ticketId },
      {
        initiator,
        ...(auto ? { rule: auto.id } : {}),
        ...(roleName ? { role: roleName } : {}),
        ...(project ? { project: project.name } : {}),
        ...(isPlanMode ? { mode: 'plan' } : {}),
        ...(boundPlanId !== undefined ? { planId: boundPlanId } : {}),
        capability: placement.capability,
        dataClass: placement.dataClass,
      },
    )
    setState(c.db, `ticket_title:${ticketId}`, initialTitle)
    addSubscription(c.db, ticketId, trigger.threadId)
    updateTriggerDisposition(c.db, trigger.id, 'accepted')
    if (handbackFrom) {
      // A handoff the person watched leaves no conversational trace on the accept path — Router
      // speech is a conversation with the person, but a handback reads as an internal routing
      // task, so the outcome must be mechanical: close the loop where the question was asked.
      appendConversation(
        c.db,
        c.now,
        {
          speaker: 'router',
          author: 'router',
          origin: 'system',
          originMeta: { sourceKind: 'system', ticketId: handbackFrom },
          ticketId: handbackFrom,
          text: `移交事项已创建为新工单 **${ticketId}**（${initialTitle}）并开始处理。`,
        },
        c.notifyChange,
      )
      notePhase(c, handbackFrom)
      c.notifyChange?.({ kind: 'ticket', ticketId: handbackFrom })
    }
    ensureTriggerPersonConversationInMain(c, trigger, { ticketId })
    attachPersonTicketId(c.db, trigger.id, ticketId, c.notifyChange)
    if (boundPlanId !== undefined && !isPlanMode) {
      notePlanStatus(c, boundPlanId)
    }
    const rawDeps = Array.isArray(trigger.meta.dependsOn)
      ? [
          ...new Set(
            (trigger.meta.dependsOn as unknown[])
              .map((d) => String(d).trim())
              .filter((d) => d.length > 0 && d !== ticketId),
          ),
        ]
      : []
    const isPrivilegedInitiator =
      !initiator || initiator === 'system' || isUserAdmin(c.db, initiator)
    const allowedDeps = isPrivilegedInitiator
      ? rawDeps
      : rawDeps.filter((depId) => ticketPlacement(c, depId)?.initiator === initiator)
    const validDeps = addTicketDependenciesIfExist(c.db, ticketId, allowedDeps, c.now())
    const isBacklog = trigger.meta.startMode === 'backlog'
    if (isBacklog) {
      setTicketBacklog(c.db, ticketId, true)
      journal(c, 'ticket.backlogged', { ticketId }, {})
    }
    const unmetDeps = validDeps.length > 0 && hasUnmetDependencies(c.db, ticketId)
    if (roleUnplaced) {
      journal(c, 'role.unplaced', { ticketId }, { role: roleName, reason: roleUnplaced })
      const msg = formatRoleUnplacedNotice(roleName!, ticketId, roleUnplaced)
      enqueueReply(c, ticketId, trigger.channel, msg, { skipConversation: true })
      appendConversation(
        c.db,
        c.now,
        {
          speaker: 'router',
          author: 'router',
          origin: 'system',
          originMeta: { sourceKind: 'system', ticketId },
          ticketId,
          ...(trigTo ? { to: trigTo } : {}),
          status: 'blocked',
          text: msg,
        },
        c.notifyChange,
      )
    } else if (isBacklog || unmetDeps) {
      saveDeferredStart(
        c.db,
        ticketId,
        roleName
          ? { mode: 'role', role: roleName }
          : {
              mode: 'assignment',
              prompt: promptFor(ticketId, trigger, auto, initiator, project),
              context: contextItemsForTrigger(trigger),
              depth: trigger.origin?.depth ?? 0,
            },
      )
      if (unmetDeps) {
        journal(c, 'ticket.waiting_deps', { ticketId }, { dependsOn: validDeps })
      }
      if (!auto) {
        enqueueReply(
          c,
          ticketId,
          trigger.channel,
          formatDeferredTrackingNotice(ticketId, isBacklog ? 'backlog' : 'deps'),
        )
      }
    } else if (roleName) {
      if (!auto) enqueueReply(c, ticketId, trigger.channel, `On it — tracking as ${ticketId}.`)
      enqueueRoleCard(c, { kind: 'dispatch', ticketId, role: roleName })
    } else {
      // Work nobody asked for in person speaks only through its result.
      if (!auto) enqueueReply(c, ticketId, trigger.channel, `On it — tracking as ${ticketId}.`)
      createAssignment(
        c,
        ticketId,
        promptFor(ticketId, trigger, auto, initiator, project),
        contextItemsForTrigger(trigger),
        { depth: trigger.origin?.depth ?? 0 },
      )
    }
    enqueueEffect(c, 'title', { ticketId })
    notePhase(c, ticketId)
    if (boundPlanId !== undefined) notePlanStatus(c, boundPlanId)
  })
}

// Naming worker effect: generates a concise, human-readable title for the ticket so UIs never show raw `T-xxxxxxxx` as the title.
export async function runTitle(c: Ctx, payload: { ticketId: string }) {
  const row = getTicketTitleContext(c.db, payload.ticketId)
  if (!row) return
  const mandate = row.mandate
  const placement = row.placement
  const trigger = mandate.triggerId ? loadTrigger(c, mandate.triggerId) : undefined
  const rawText =
    (typeof trigger?.meta?.title === 'string' && trigger.meta.title.trim()) || trigger?.text || ''
  let generated = await c.mainSession.title?.({
    ticketId: payload.ticketId,
    text: rawText,
    scope: placement?.scope,
  })
  if (!generated || !generated.trim()) {
    generated = summarizeTicketTitle(
      rawText,
      row.shortName,
      payload.ticketId,
      mandate.longLived ?? mandate.rules?.[0],
    )
  }
  const clean = generated.trim()
  tx(c.db, () => {
    setState(c.db, `ticket_title:${payload.ticketId}`, clean)
    journal(c, 'ticket.titled', { ticketId: payload.ticketId }, {})
  })
}

const LEADING_TITLE_TAG_RE =
  /^(?:\s*(?:\/plan\b|@(?:plan|file|role):(?:"[^"]+"|'[^']+'|\S+)|@[\w-]+))+\s*/i

export function summarizeTicketTitle(
  rawText: string,
  shortName: string,
  ticketId: string,
  ruleId?: string,
): string {
  const cleaned = stripSkillAppendix(rawText)
    .replace(/https?:\/\/\S+/g, ' ')
    .replace(/`{1,3}[\s\S]*?`{1,3}/g, ' ')
    .split(/\r?\n/)
    .map((l) =>
      l
        .replace(LEADING_TITLE_TAG_RE, '')
        .replace(
          /@(?:plan|file|role):(?:"([^"]+)"|'([^']+)'|(\S+))/gi,
          (_m, q1, q2, bare) => q1 ?? q2 ?? bare ?? '',
        )
        .replace(/[ \t]{2,}/g, ' ')
        .trim(),
    )
    .find((l) => l.length > 0)
  if (cleaned) {
    const firstClause = cleaned.replace(/^[#>*-\s]+/, '').trim()
    if (firstClause) {
      return firstClause.length > 48 ? `${firstClause.slice(0, 47).trimEnd()}…` : firstClause
    }
  }
  if (shortName && shortName.toLowerCase() !== ticketId.toLowerCase()) {
    const words = shortName.replace(/[-_]+/g, ' ').trim()
    return words ? words[0].toUpperCase() + words.slice(1) : shortName
  }
  if (ruleId) return `Rule: ${ruleId}`
  return ticketId
}

function rulesOf(c: Ctx, trigger: Trigger): Rule[] {
  return trigger.actor.human ? [] : matchingRules(c.rules, trigger)
}

function rulesHit(r: Decision, rules: Rule[]): string[] {
  if (r.rules?.length) return r.rules
  return rules.filter((x) => x.mode === 'auto').map((x) => x.id)
}

function promptFor(
  ticketId: string,
  trigger: Trigger,
  rule: Rule | undefined,
  initiator: string,
  project?: ProjectConfig,
): string {
  return [
    rule
      ? `You are working on ticket ${ticketId} for @${initiator}, started by rule ${rule.id}: ${rule.instruction}`
      : `You are working on ticket ${ticketId}, requested by @${trigger.actor.login}.`,
    project ? projectSummaryLine(project) : '',
    trigger.guidance,
    `If you make git commits, end each commit message (and any pull request description) with the trailer line "SuperAgent-Ticket: ${ticketId}".`,
  ]
    .filter(Boolean)
    .join('\n')
}

export function buildReadableShortName(
  rawText: string,
  fallbackId: string,
  nowMs: number,
  isTaken: (name: string) => boolean,
): string {
  const datePrefix = new Date(nowMs).toISOString().slice(0, 10)
  const cleaned = stripSkillAppendix(rawText)
    .replace(/^\/plan\b/i, '')
    .replace(/@(?:plan:|file:)?[\w./:-]+/g, ' ')
    .replace(/https?:\/\/\S+/g, ' ')
    .replace(/[^\p{L}\p{N}\s_-]+/gu, ' ')
    .trim()
    .toLowerCase()
    .replace(/[\s_]+/g, '-')
    .replace(/-+/g, '-')
    .replace(/^-|-$/g, '')
    .slice(0, 36)
    .replace(/-$/, '')

  const base = cleaned ? `${datePrefix}-${cleaned}` : `${datePrefix}-${fallbackId.toLowerCase()}`
  if (!isTaken(base)) return base
  for (let i = 2; i < 1000; i++) {
    const next = `${base}-${i}`
    if (!isTaken(next)) return next
  }
  return `${datePrefix}-${fallbackId.toLowerCase()}`
}

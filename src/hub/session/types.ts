import type { SessionTarget } from '../../domain/integration.ts'
import type { ControlEngine } from '../control/engine.ts'
import type {
  ConversationReadResult,
  ConversationSearchResult,
} from '../inspect/conversation-search.ts'
import type { PlanDetailView } from '../orchestration/plans/plans.ts'

export type { ConversationReadResult, ConversationSearchResult }
// Shared types between the main-session runtime (./pi.ts), its tools (./tools.ts), and
// the Engine facade they call back into (./engine.ts). Candidate cards carry only ids
// and code-built metadata — message text reaches the model through `eval` results.
import type { ProjectKind } from '../../config/defaults.ts'
import type { ConversationOrigin } from '../store/conversation.ts'
import type { MemoryScopeKind } from '../services/memory.ts'
import type {
  AskUserQuestionInput,
  QuestionAnswerItem,
  QuestionItemPayload,
} from '../orchestration/questions.ts'

export interface StateBaselineEntry {
  entryKey: string
  fingerprint: string
}

export interface PreparedBriefSnapshot {
  brief: string
  entries: StateBaselineEntry[]
  preparedAt: number
}

export interface PreparedStateDelta {
  sessionKey: string
  preparedAt: number
  hash: string
  text: string
  deliveredUpserts: StateBaselineEntry[]
  deliveredDeletes: string[]
  pendingCount: number
  needsFullBrief: boolean
}

export interface SessionCard {
  kind: 'candidate' | 'relay' | 'relay_batch' | 'notice' | 'directive'
  triggerId?: string
  threadId?: string
  strength?: 'explicit' | 'inferred'
  actor?: string
  rules?: string[]
  instruction?: string // directive only: a trusted host instruction
  note?: string
  ref?: string
  what?: string
  // relay only: a worker's report waiting to be told to the person.
  reportId?: number
  ticketId?: string
  status?: string
  role?: string
  // relay_batch only: multiple reports due within the same short window.
  reports?: { reportId: number; ticketId: string; status: string; role: string }[]
}

export interface RouteDecision {
  triggerId: string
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

export interface RouteResult {
  applied: string[]
  deduped: string[]
  rejected: { triggerId: string; why: string }[]
}

export interface RecentTicketContext {
  id: string
  title: string
  shortName: string
  phase: string
  endedReason?: string
  lastFailedReason?: string
  role?: string
  project?: string
  planId?: number
  hasActiveWorker?: boolean
  lastActiveAgoSec: number
  originRequest?: string
  lastUserMessage?: string
  lastOutcome?: string
}

export interface RecentConversationItem {
  /** conversation row id — `read_message` returns this entry's full text. */
  id: number
  speaker: 'person' | 'role' | 'router'
  author: string
  origin?: ConversationOrigin
  role?: string
  ticketId?: string
  status?: string
  agoSec?: number
  /** Summary only: the head of the entry's text. */
  text: string
  /** Length of the entry's full text. */
  chars: number
  /** The summary cut the text off — read the full message before relying on what it does not show. */
  truncated?: boolean
  imageCount?: number
}

// One conversation entry in full, for when a `recentConversation` summary cut off the part
// a follow-up refers to (progressive disclosure: eval stays small, the text is one call away).
export interface MessageContext {
  id: number
  speaker: 'person' | 'role' | 'router'
  author: string
  role?: string
  ticketId?: string
  to?: string
  at: number
  text: string
  chars: number
  truncated?: boolean
}

export interface MentionedPlanContext {
  id: number
  slug: string
  title: string
  status: string
  project?: string
  authorRole?: string
  version: number
  stepCount: number
  unexpandedStepCount: number
  backlogCount: number
  completedTaskCount: number
  totalTaskCount: number
}

export interface EvalContext {
  triggerId: string
  threadId: string
  strength: 'explicit' | 'inferred'
  addressed?: 'mention' | 'direct' | null
  actor: string
  text: string
  planMode?: true
  /** Pasted images attached to the message (count only — never the bytes). */
  imageCount?: number
  dataClass: string
  thread: { actor: string; text: string; imageCount?: number }[]
  tickets: { id: string; shortName: string; phase: string }[]
  recentTickets?: RecentTicketContext[]
  recentConversation?: RecentConversationItem[]
  fork?: boolean
  handbackFrom?: string
  handbackReason?: string
  handbackReportId?: number
  handbackDeliverable?: { title?: string; body: string; links?: string[] }
  answeredQuestion?: {
    questionId: string
    title?: string
    questions: QuestionItemPayload[]
    answers: QuestionAnswerItem[]
  }
  /** A question a PlanSession addressed to the Router; answer or decline it, never route it. */
  agentQuestion?: {
    questionId: string
    planId: number
    planSlug?: string
    title?: string
    context?: string
    questions: QuestionItemPayload[]
  }
  /** An external or cross-session notice delivered for Triage-First handling. */
  sessionNotice?: {
    noticeId: string
    sourceKind: string
    sourceRef?: string
    sender: string
    topic: string
    title: string
    body: string
    depth: number
    status: string
    meta: Record<string, unknown>
  }
  replyTo?: { id?: number; author?: string; preview?: string }
  rules: { id: string; instruction: string; mode: string }[]
  roles?: { name: string; collaboration: string; description: string }[]
  projects?: {
    name: string
    kind: ProjectKind
    location: string
    branch?: string
    ownerRole?: string
    description?: string
  }[]
  mentionedProjects?: string[]
  mentionedRoles?: string[]
  mentionedFiles?: string[]
  boundPlan?: MentionedPlanContext
  mentionedPlans?: MentionedPlanContext[]
  activePlans?: MentionedPlanContext[]
  scopedMemories?: Array<{
    id: number
    scopeKind: MemoryScopeKind
    scopeId: string
    key: string
    abstract: string
    hasDetail: boolean
  }>
  memoryNotes?: {
    revision: string
    count: number
    omittedCount?: number
    items: Array<{
      id: number
      key: string
      abstract: string
      hasDetail: boolean
      scopeKind: MemoryScopeKind
      scopeId: string
    }>
  }
  policyVersion: string
}

// What a relay card points at: the worker's report plus enough ticket context to compose
// what the person should hear.
export interface ReportContext {
  reportId: number
  ticketId: string
  shortName: string
  title?: string
  threadId?: string
  status: string
  role: string
  ended: boolean
  summary?: string
  deliverable?: { title?: string; body: string; links?: string[] }
  pr?: string
  verdict?: string
  follows: { url: string; closed: boolean }[]
}

// What the Engine hands a session implementation (bind). Tools call route/evalContext/
// report/deliver/reply; the session itself polls decisionFor after steering candidates.
export interface SessionEngine {
  route(decisions: RouteDecision[]): RouteResult
  evalContext(triggerId: string): EvalContext | { error: string }
  evalImages?(triggerId: string): { data: string; mimeType: string }[]
  reportContext(reportId: number): ReportContext | { error: string }
  // Deliver the worker's message in the session's own words; empty text says nothing.
  // Marks the report delivered so the verbatim fallback stays silent. Idempotent.
  deliver(reportId: number, text: string): { delivered: boolean; deduped?: boolean; error?: string }
  // Deliver multiple reports as a single aggregated digest in main while replying to each ticket channel.
  deliverBatch?(args: { summary: string; items: { reportId: number; summary?: string }[] }): {
    delivered: number[]
    deduped: number[]
    rejected: { reportId: number; why: string }[]
  }
  reply(threadId: string, text: string): { id: string; deduped: boolean }
  askUserQuestion?(
    args: { triggerId: string } & AskUserQuestionInput,
  ): { ok: true; questionId: string; status: 'pending' } | { ok: false; error: string }
  /** Answer the agent question this Router turn was woken by (its `triggerId`). */
  answerAgentQuestion?(args: {
    triggerId: string
    questionId: string
    answers: QuestionAnswerItem[]
  }): { ok: true; questionId: string; status: 'answered' } | { ok: false; error: string }
  /** Decline that question with a reason the asking PlanSession can act on. */
  declineAgentQuestion?(args: {
    triggerId: string
    questionId: string
    reason: string
  }): { ok: true; questionId: string; status: 'declined' } | { ok: false; error: string }
  readNotice?(noticeId: string): Record<string, unknown>
  settleNotice?(args: {
    triggerId: string
    noticeId: string
    action: 'ignore' | 'forward_to_plan' | 'attach_ticket' | 'escalate_to_human'
    planRef?: string
    ticketId?: string
    summary?: string
    reason?: string
  }): Record<string, unknown>
  notifySession?(args: {
    target: SessionTarget
    topic: string
    title: string
    body: string
    dedupeKey?: string
    depth?: number
  }): Record<string, unknown>
  // Why accepting this trigger would still be silent to the person (no reply yet on a direct
  // human message, or no note saying what the ticket covers), or undefined when it may proceed.
  acceptGuard?(triggerId: string, note?: string): string | undefined
  canAskStructuredQuestion?(triggerId: string): boolean
  latestQueuedTriggerForThread?(threadId: string): string | undefined
  recordGuardEvent?(
    kind:
      | 'guard.prose_question_blocked'
      | 'guard.prose_question_nudged'
      | 'guard.prose_question_bypassed'
      | 'guard.question_missing_context'
      | 'guard.router_first_lookup_blocked'
      | 'guard.router_first_lookup_bypassed'
      | 'guard.router_round_budget_warned',
    meta: {
      surface: 'router' | 'role' | 'plan'
      reason: string
      triggerId?: string
      ticketId?: string
      planId?: number
    },
  ): void
  // Full text of one conversation entry the candidate's actor may see.
  readMessage?(args: { triggerId: string; id: number }): MessageContext | { error: string }
  // Full-text search and windowed neighbor/chunk reader over conversation history.
  searchConversation?(args: {
    triggerId: string
    query: string
    scope?: string
    since?: string | number
    until?: string | number
    speaker?: 'person' | 'role' | 'router'
    limit?: number
    offset?: number
    relaxed?: boolean
  }): ConversationSearchResult
  readConversation?(args: {
    triggerId: string
    id: number
    around?: number
    offset?: number
    maxChars?: number
  }): ConversationReadResult
  confirmedMemorySection?(): string | undefined
  buildBrief?(): string
  prepareBriefSnapshot?(): PreparedBriefSnapshot
  commitBriefBaseline?(snapshot: PreparedBriefSnapshot): void
  prepareStateDelta?(): PreparedStateDelta | null
  advanceStateBaseline?(delta: PreparedStateDelta): void
  resetStateBaseline?(): void
  readPlan?(planRef: number | string): PlanDetailView | { error: string }
  executePlan?(args: {
    triggerId: string
    planRef: number | string
    mode?: 'auto' | 'backlog'
    stepKeys?: string[]
    roleOverrides?: Record<string, string>
    replyText?: string
  }):
    | {
        ok: true
        deduped?: boolean
        createdTicketIds: string[]
        startedTicketIds: string[]
        backlogTicketIds: string[]
      }
    | { ok: false; error: string }
  startPlanBacklog?(args: {
    triggerId: string
    planRef: number | string
    ticketIds?: string[]
    replyText?: string
  }): { ok: true; deduped?: boolean; startedTicketIds: string[] } | { ok: false; error: string }
  revisePlan?(args: {
    triggerId: string
    planRef: number | string
    role?: string
  }):
    | { ok: true; deduped?: boolean; ticketId: string; planId: number }
    | { ok: false; error: string }
  createPlanSession?(args: {
    triggerId: string
    title?: string
    orchestratorRole?: string
    project?: string
  }):
    | { ok: true; deduped?: boolean; planId: number; slug: string; sessionId: string }
    | { ok: false; error: string }
  forwardToPlan?(args: {
    triggerId: string
    planRef: number | string
    humanIntent?: 'approve' | 'accept' | 'message'
    mode?: 'auto' | 'backlog'
    stepKeys?: string[]
    roleOverrides?: Record<string, string>
  }):
    | { ok: true; deduped?: boolean; planId: number; sessionId: string }
    | { ok: false; error: string }
  control?: ControlEngine
  decisionFor(triggerId: string): { decision: RouteDecision['decision']; note?: string } | undefined
  evalWaitMs?: number
}

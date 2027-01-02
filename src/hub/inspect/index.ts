// Read-only queries for troubleshooting (§17.4). Shared by the Hub and the `superagent` CLI; never writes.
import { openStore, type Db } from '../store/db.ts'
import type { ProjectConfig, Timing } from '../../config/defaults.ts'
import type { Rule } from '../shared/policy.ts'
import {
  decisions,
  deliverables,
  externalIssueLinkedTickets,
  ticket,
  ticketPhaseCounts,
  ticketPollState,
  tickets,
  type DecisionView,
  type DeliverableFilter,
  type DeliverableSourceSession,
  type DeliverableView,
  type DeliverableViewKind,
  type ExternalIssueLinkedTicketSummary,
  type TicketFilter,
  type TicketPhaseCounts,
  type TicketPollState,
  type TicketsInspectOptions,
  type TicketView,
} from './views.ts'
import { why, type WhyView } from './why.ts'
import { runEnded, trace, type TraceEntry, type TraceView } from './trace.ts'
import { status, type StatusView } from './status.ts'
import { metrics, usage, type MetricsView, type UsageView } from './usage.ts'
import { replayDecisions, type ReplayView } from './replay.ts'
import { listDecisionLog, type DecisionLogEntry } from '../services/decision-log.ts'
import {
  debugArchive,
  debugAssignment,
  debugJournal,
  debugQueues,
  debugState,
  debugTicket,
  debugTriggers,
  type DebugArchiveOptions,
  type DebugJournalOptions,
  type DebugJournalResult,
  type DebugQueuesOptions,
  type DebugQueuesResult,
  type DebugStateOptions,
  type DebugTicketOptions,
  type DebugTriggersOptions,
  type DebugTriggersResult,
} from './debug.ts'
import {
  appendDoctorRuntimeChecks,
  debugDoctor,
  type DoctorRuntimeContext,
  type DoctorView,
} from './doctor.ts'
import { debugBundle, type DebugBundleOptions } from './bundle.ts'

export { appendDoctorRuntimeChecks }
export type {
  DebugArchiveOptions,
  DebugBundleOptions,
  DebugJournalOptions,
  DebugJournalResult,
  DebugQueuesOptions,
  DebugQueuesResult,
  DebugStateOptions,
  DebugTicketOptions,
  DebugTriggersOptions,
  DebugTriggersResult,
  DoctorRuntimeContext,
  DoctorView,
}

export interface InspectCtx {
  db: Db
  now: () => number
  dbPath?: string
  timing?: Pick<Timing, 'silentAfterMs'>
  rules?: Rule[]
  projects?: ProjectConfig[]
}

export type {
  DeliverableFilter,
  DeliverableSourceSession,
  DeliverableViewKind,
  ExternalIssueLinkedTicketSummary,
  TicketFilter,
  TicketPhaseCounts,
  TicketPollState,
  TicketsInspectOptions,
}

export interface Inspector {
  tickets(opts?: TicketFilter): TicketView[]
  ticket(id: string): TicketView | undefined
  ticketPollState(id: string): TicketPollState | undefined
  ticketPhaseCounts(opts?: { initiator?: string }): TicketPhaseCounts
  externalIssueLinkedTickets(opts?: { initiator?: string }): ExternalIssueLinkedTicketSummary[]
  deliverables(ticketIdOrFilter?: string | DeliverableFilter): DeliverableView[]
  decisions(): DecisionView[]
  decisionLog(filter?: { scope?: string; topic?: string }): DecisionLogEntry[]
  why(ref: string): WhyView
  trace(ref: string, opts?: { sinceSeq?: number }): TraceView
  run(assignmentId: string): TraceEntry | null
  status(): StatusView
  usage(ticketId?: string): UsageView
  metrics(): MetricsView
  replay(rules?: Rule[]): ReplayView
  debugDoctor(): DoctorView
  debugJournal(opts?: DebugJournalOptions): DebugJournalResult
  debugTriggers(opts?: DebugTriggersOptions): DebugTriggersResult
  debugQueues(opts?: DebugQueuesOptions): DebugQueuesResult
  debugTicket(ticketId: string, opts?: DebugTicketOptions): ReturnType<typeof debugTicket>
  debugAssignment(assignmentId: string): ReturnType<typeof debugAssignment>
  debugArchive(assignmentId: string, opts: DebugArchiveOptions): ReturnType<typeof debugArchive>
  debugState(opts: DebugStateOptions): ReturnType<typeof debugState>
  debugBundle(opts?: DebugBundleOptions): ReturnType<typeof debugBundle>
}

export function inspector(c: InspectCtx): Inspector {
  return {
    tickets: (opts) => tickets(c, opts),
    ticket: (id) => ticket(c, id),
    ticketPollState: (id) => ticketPollState(c, id),
    ticketPhaseCounts: (opts) => ticketPhaseCounts(c, opts),
    externalIssueLinkedTickets: (opts) => externalIssueLinkedTickets(c, opts),
    deliverables: (ticketIdOrFilter) => deliverables(c, ticketIdOrFilter),
    decisions: () => decisions(c),
    decisionLog: (filter) => listDecisionLog(c.db, filter),
    why: (ref) => why(c, ref),
    trace: (ref, opts) => trace(c, ref, opts),
    run: (assignmentId) => runEnded(c, assignmentId),
    status: () => status(c),
    usage: (ticketId) => usage(c, ticketId),
    metrics: () => metrics(c),
    replay: (rules) => replayDecisions(c, rules ?? c.rules ?? []),
    debugDoctor: () => debugDoctor(c),
    debugJournal: (opts) => debugJournal(c, opts),
    debugTriggers: (opts) => debugTriggers(c, opts),
    debugQueues: (opts) => debugQueues(c, opts),
    debugTicket: (ticketId, opts) => debugTicket(c, ticketId, opts),
    debugAssignment: (assignmentId) => debugAssignment(c, assignmentId),
    debugArchive: (assignmentId, opts) => debugArchive(c, assignmentId, opts),
    debugState: (opts) => debugState(c, opts),
    debugBundle: (opts) => debugBundle(c, opts),
  }
}

export function openInspector(
  dbPath: string,
  now: () => number = Date.now,
  opts?: { readOnly?: boolean },
): Inspector & { close(): void } {
  const db = openStore(dbPath, opts?.readOnly ? { readOnly: true } : undefined)
  return { ...inspector({ db, now, dbPath }), close: () => db.close() }
}

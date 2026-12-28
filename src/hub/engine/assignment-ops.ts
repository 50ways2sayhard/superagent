// Core Assignment primitives extracted from `assignments.ts` so `reports.ts` can create
// assignments and inspect depth/writer-session without forming an `assignments <-> reports` cycle.
import { randomUUID } from 'node:crypto'
import type { AssignmentRole, ContextItem } from '../../protocol/assignment.ts'
import { decisionLogContext } from '../services/decision-log.ts'
import {
  findActiveAssignmentId,
  getAssignmentDepth,
  getLatestAssignmentDepth,
  getLatestWriterSession,
  insertAssignmentWithDepth,
} from '../repos/assignments.ts'
import { deleteState } from '../repos/kv.ts'
import { enqueueEffect, ticketPlacement, type Ctx } from './context.ts'
import { journal } from '../store/journal.ts'

export type AssignmentCause = 'accept' | 'followup' | 'retry' | 'recovery' | 'review' | 'wrapup'

export function latestDepth(c: Ctx, ticketId: string): number {
  return getLatestAssignmentDepth(c.db, ticketId)
}

export function createAssignment(
  c: Ctx,
  ticketId: string,
  prompt: string,
  context: ContextItem[],
  opts: {
    resumeRef?: string
    attempt?: number
    cause?: AssignmentCause
    role?: AssignmentRole
    depth?: number
  } = {},
): string {
  const id = `A-${randomUUID().slice(0, 8)}`
  deleteState(c.db, `ticket_stopped:${ticketId}`)
  const depth = opts.depth ?? latestDepth(c, ticketId)
  const attempt = opts.attempt ?? 1
  const role = opts.role ?? 'work'
  if (role === 'work') {
    deleteState(c.db, `role_final_report:${ticketId}`)
  }
  const rulings =
    role === 'work' ? decisionLogContext(c.db, ticketPlacement(c, ticketId)?.scope ?? '') : []
  const fullContext = [...rulings, ...context.filter((i) => i.source !== 'decision_log')]
  insertAssignmentWithDepth(c.db, {
    id,
    ticketId,
    role,
    prompt,
    context: fullContext,
    resumeRef: opts.resumeRef ?? null,
    attempt,
    createdAt: c.now(),
    depth,
  })
  journal(
    c,
    'assignment.created',
    { ticketId, assignmentId: id },
    {
      cause: opts.cause ?? 'accept',
      ...(role !== 'work' ? { role } : {}),
      attempt,
      resume: !!opts.resumeRef,
      ...(opts.resumeRef ? { session: opts.resumeRef } : {}),
    },
  )
  enqueueEffect(c, 'launch', { assignmentId: id })
  return id
}

export function runDepth(c: Ctx, assignmentId: string): number {
  return getAssignmentDepth(c.db, assignmentId)
}

export function activeAssignment(c: Ctx, ticketId: string): { id: string } | undefined {
  return findActiveAssignmentId(c.db, ticketId)
}

export function writerSession(c: Ctx, ticketId: string): string | undefined {
  return getLatestWriterSession(c.db, ticketId)
}

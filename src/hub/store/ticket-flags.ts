// Typed helpers over `hub_state` KV flags via `repos/kv.ts` (zero direct SQL).
import type { Db } from './db.ts'
import { getStateJson } from '../repos/kv.ts'

export interface ReviewCycle {
  authorAssignmentId: string
  authorReportId: number
  round: number
  status:
    | 'reviewing'
    | 'verdict_given'
    | 'reworking'
    | 'wrapping_up'
    | 'approved'
    | 'changes_exhausted'
    | 'unplaced'
  reviewAssignmentId?: string
  reviewWorkerReportId?: number
  reviewReportId?: number
  reworkAssignmentId?: string
  verdict?: 'approve' | 'changes'
  verdictSummary?: string
  reasons?: string[]
  pr?: string
}

export function getReviewCycleState(db: Db, ticketId: string): ReviewCycle | undefined {
  return getStateJson<ReviewCycle>(db, `review_cycle:${ticketId}`)
}

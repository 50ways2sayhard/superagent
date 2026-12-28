// Protocol-level Plan specification update categories and PlanSession card contracts
// shared by hub and session adapters.
export const PLAN_UPDATE_CHANGE_KINDS = [
  'scope_change',
  'approach_change',
  'acceptance_change',
  'spec_correction',
] as const

export type PlanUpdateChangeKind = (typeof PLAN_UPDATE_CHANGE_KINDS)[number]

/** An image the person pasted in the plan channel, kept as its stored file for the session. */
export interface PlanCardImage {
  path: string
  mimeType: string
  bytes: number
}

export type PlanCardEvent =
  | {
      kind: 'start_draft'
      planId: number
      triggerId: string
      initiator: string
      bootstrap?: boolean
      images?: PlanCardImage[]
    }
  | {
      kind: 'human_message'
      planId: number
      messageId: number
      triggerId?: string
      actor: string
      source: 'plan_channel' | 'main_forward'
      bootstrap?: boolean
      images?: PlanCardImage[]
    }
  | {
      kind: 'approval_granted'
      planId: number
      actor: string
      approvalKind: 'execute' | 'reapprove' | 'accept'
      mode?: 'auto' | 'backlog'
      stepKeys?: string[]
      roleOverrides?: Record<string, string>
      triggerId?: string
      version?: number
      at?: number
    }
  | {
      kind: 'child_report'
      planId: number
      ticketId: string
      stepKey?: string
      reportId: number
      status: 'ready' | 'waiting' | 'blocked' | 'failed'
      needsPerson?: boolean
      waitingAttempt?: number
      maxWaitingAttempts?: number
      mustEscalate?: boolean
    }
  | { kind: 'question_answered'; planId: number; questionId: string; actor: string; at: number }
  /**
   * A Role submitted this Plan from its own ticket and handed the Plan's
   * follow-ups over to the PlanSession: the ticket ends here, and from now on
   * the person talks to the PlanSession in `plan:<id>`.
   */
  | { kind: 'plan_submitted'; planId: number; ticketId: string; role: string; version: number }
  | {
      kind: 'session_notice'
      planId: number
      noticeId: string
      sourceKind: string
      topic: string
      title: string
    }
  | { kind: 'recovery'; planId: number; recoveredAt: number }

export function planCardRequestId(card: PlanCardEvent): string {
  switch (card.kind) {
    case 'start_draft':
      return `start_draft:${card.planId}:${card.triggerId}`
    case 'human_message':
      return `human_message:${card.planId}:${card.messageId}`
    case 'approval_granted':
      return `approval:${card.planId}:${card.approvalKind}:${card.version ?? 0}:${card.triggerId ?? card.at ?? 0}`
    case 'child_report':
      return `child_report:${card.planId}:${card.reportId}`
    case 'question_answered':
      return `question_answered:${card.planId}:${card.questionId}`
    case 'plan_submitted':
      return `plan_submitted:${card.planId}:${card.version}`
    case 'session_notice':
      return `session_notice:${card.planId}:${card.noticeId}`
    case 'recovery':
      return `recovery:${card.planId}:${card.recoveredAt}`
  }
}

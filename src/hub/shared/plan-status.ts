// Pure Plan status enum & wire/DB code mapping (shared without pulling in plans.ts).
export const PLAN_STATUS_CODE = {
  drafting: 0,
  pending_review: 1,
  executing: 2,
  needs_attention: 3,
  completed: 4,
  cancelled: 5,
  archived: 6,
  pending_acceptance: 7,
} as const

export type PlanStatus = keyof typeof PLAN_STATUS_CODE
export type PlanStatusCode = (typeof PLAN_STATUS_CODE)[PlanStatus]

const CODE_TO_STATUS: Record<number, PlanStatus> = {
  0: 'drafting',
  1: 'pending_review',
  2: 'executing',
  3: 'needs_attention',
  4: 'completed',
  5: 'cancelled',
  6: 'archived',
  7: 'pending_acceptance',
}

export function planStatusToCode(status: PlanStatus): PlanStatusCode {
  return PLAN_STATUS_CODE[status]
}

export function planStatusFromCode(code: number): PlanStatus {
  return CODE_TO_STATUS[code] ?? 'drafting'
}

export function isPlanStatus(raw: string): raw is PlanStatus {
  return raw in PLAN_STATUS_CODE
}

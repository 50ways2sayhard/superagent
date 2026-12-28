// Protocol-level Plan specification update categories shared by hub and session adapters.
export const PLAN_UPDATE_CHANGE_KINDS = [
  'scope_change',
  'approach_change',
  'acceptance_change',
  'spec_correction',
] as const

export type PlanUpdateChangeKind = (typeof PLAN_UPDATE_CHANGE_KINDS)[number]

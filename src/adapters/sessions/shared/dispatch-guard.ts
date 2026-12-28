// Router dispatch & round-budget guard: soft-blocks the first ad-hoc `bash` lookup after `eval`
// (first-block, second-bypass matching `prose-question-guard.ts`) and warns once when a Router
// turn accumulates too many non-terminal tool calls without settling.

export const ROUTER_ROUND_BUDGET_WARN = 6
export const ROUTER_FIRST_LOOKUP_MARKER = '[sa-guard:first-lookup]'
export const ROUTER_ROUND_BUDGET_MARKER = '[sa-guard:round-budget]'

export const ROUTER_FIRST_LOOKUP_BLOCK_MESSAGE = `${ROUTER_FIRST_LOOKUP_MARKER} Route, never work: avoid ad-hoc bash lookups during routing. Delegate codebase inspection/work to a Role/Worker Ticket (or use built-in sa_* / read_message / conversation_search / conversation_read for Hub state & history). If a direct shell check is genuinely required for this turn, retry the command once to proceed.`

export type FirstLookupVerdict =
  | { verdict: 'allow' }
  | { verdict: 'block'; triggerId: string; message: string }
  | { verdict: 'bypass'; triggerId: string }

export interface RoundBudgetWarning {
  triggerId?: string
  roundCount: number
  message: string
}

export interface RouterDispatchGuard {
  noteEval(triggerId: string): void
  noteSettled(triggerId?: string): void
  checkBeforeBash(): FirstLookupVerdict
  noteAfterTool(isTerminal: boolean): RoundBudgetWarning | null
  resetTurn(): void
}

export function createRouterDispatchGuard(opts?: {
  roundBudgetWarn?: number
}): RouterDispatchGuard {
  const roundBudgetWarn =
    typeof opts?.roundBudgetWarn === 'number' &&
    Number.isFinite(opts.roundBudgetWarn) &&
    opts.roundBudgetWarn > 0
      ? Math.floor(opts.roundBudgetWarn)
      : ROUTER_ROUND_BUDGET_WARN
  let activeTriggerId: string | undefined
  const firstLookupBlocked = new Set<string>()
  let roundCount = 0
  let budgetWarned = false

  return {
    noteEval(triggerId: string) {
      activeTriggerId = triggerId
    },
    noteSettled(triggerId?: string) {
      if (triggerId) firstLookupBlocked.delete(triggerId)
      if (!triggerId || activeTriggerId === triggerId) {
        activeTriggerId = undefined
        roundCount = 0
        budgetWarned = false
      }
    },
    checkBeforeBash(): FirstLookupVerdict {
      if (!activeTriggerId) return { verdict: 'allow' }
      if (!firstLookupBlocked.has(activeTriggerId)) {
        firstLookupBlocked.add(activeTriggerId)
        return {
          verdict: 'block',
          triggerId: activeTriggerId,
          message: ROUTER_FIRST_LOOKUP_BLOCK_MESSAGE,
        }
      }
      return { verdict: 'bypass', triggerId: activeTriggerId }
    },
    noteAfterTool(isTerminal: boolean): RoundBudgetWarning | null {
      if (isTerminal) {
        roundCount = 0
        budgetWarned = false
        return null
      }
      roundCount += 1
      if (!budgetWarned && roundCount >= roundBudgetWarn) {
        budgetWarned = true
        return {
          ...(activeTriggerId ? { triggerId: activeTriggerId } : {}),
          roundCount,
          message: `${ROUTER_ROUND_BUDGET_MARKER} You have made ${roundCount} non-terminal tool calls in this Router turn without settling. Route, never work — finish routing via route / ask_user_question / create_plan_session / forward_to_plan (or reply + route(direct) for control queries).`,
        }
      }
      return null
    },
    resetTurn() {
      activeTriggerId = undefined
      firstLookupBlocked.clear()
      roundCount = 0
      budgetWarned = false
    },
  }
}

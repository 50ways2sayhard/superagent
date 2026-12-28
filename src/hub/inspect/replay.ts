// Decision labels & replay (§17.6): feedback labels (`correct`, `false_wake`, `missed_wake`,
// `bad_output`) attached to Decisions, and `replay` to re-evaluate past candidates against a
// rule set and spot decisions that change or regressions against labeled ground truth.
import type { Rule } from '../shared/policy.ts'
import { journal } from '../store/journal.ts'
import {
  FEEDBACK_LABELS,
  insertFeedback,
  listFeedbackLabels,
  type FeedbackLabel,
} from '../repos/journal.ts'
import { findLatestDecisionRef } from '../repos/triggers.ts'
import { tx, type Db } from '../store/db.ts'
import type { InspectCtx } from './index.ts'
import { decisions } from './views.ts'
import { why } from './why.ts'

export { FEEDBACK_LABELS, type FeedbackLabel }

export interface ReplayItem {
  triggerId: string
  actor: string
  meta: Record<string, unknown>
  before: { decision: string; note?: string; rules: string[] }
  after: { decision: string; note?: string; rules: string[] }
  changed: boolean
  labels: FeedbackLabel[]
  verdict?: 'fixed_false_wake' | 'fixed_missed_wake' | 'regressed'
}

export interface ReplayView {
  total: number
  changed: number
  regressions: number
  items: ReplayItem[]
}

export function addFeedback(
  c: { db: Db; now: () => number; log?: (e: Record<string, unknown>) => void },
  ref: string,
  label: FeedbackLabel,
  by: string,
  note?: string,
): { triggerId: string; ticketId?: string } | null {
  return tx(c.db, () => {
    // `ref` may be a triggerId, a ticketId, or a comment link.
    let triggerId: string | undefined
    let ticketId: string | undefined
    const matched = findLatestDecisionRef(c.db, ref)
    if (matched) {
      triggerId = matched.triggerId
      ticketId = matched.ticketId
    } else {
      const w = why({ db: c.db, now: c.now }, ref)
      if (w.triggerId) {
        triggerId = w.triggerId
        ticketId = w.ticketId
      }
    }
    if (!triggerId) return null
    insertFeedback(c.db, { triggerId, ticketId, label, by, note, at: c.now() })
    journal(c, 'feedback.recorded', { triggerId, ...(ticketId ? { ticketId } : {}) }, { label, by })
    return { triggerId, ...(ticketId ? { ticketId } : {}) }
  })
}

export function labelsFor(db: Db, triggerId: string): FeedbackLabel[] {
  return listFeedbackLabels(db, triggerId)
}

export function replayDecisions(c: InspectCtx, rules: Rule[]): ReplayView {
  const items: ReplayItem[] = []
  let changedCount = 0
  let regressions = 0

  for (const d of decisions(c)) {
    if (d.decision === 'direct') continue
    const cand = d.candidate
    const beforeRules = cand.rules ?? []
    const before = { decision: d.decision, ...(d.note ? { note: d.note } : {}), rules: beforeRules }

    let after: { decision: string; note?: string; rules: string[] }
    if (cand.strength === 'explicit') {
      after = { ...before }
    } else {
      const source = cand.triggerId.split(':')[0] ?? ''
      const matched = rules.filter(
        (r) =>
          r.mode !== 'off' &&
          Object.entries(r.match).every(
            ([k, v]) => (k === 'source' ? source : String(cand.meta?.[k] ?? '')) === v,
          ),
      )
      const auto = matched.find((r) => r.mode === 'auto')
      if (auto) {
        after = {
          decision: 'accept',
          rules: matched.filter((r) => r.mode === 'auto').map((r) => r.id),
        }
      } else if (matched.length > 0) {
        after = { decision: 'ignore', note: 'would_accept', rules: matched.map((r) => r.id) }
      } else {
        after = { decision: 'not_admitted', note: 'no_rule', rules: [] }
      }
    }

    const changed = before.decision !== after.decision || (before.note ?? '') !== (after.note ?? '')
    const labels = labelsFor(c.db, d.triggerId)
    let verdict: ReplayItem['verdict']
    if (labels.includes('false_wake')) {
      if (after.decision === 'accept') {
        verdict = 'regressed'
        regressions++
      } else {
        verdict = 'fixed_false_wake'
      }
    } else if (labels.includes('correct')) {
      if (before.decision !== after.decision) {
        verdict = 'regressed'
        regressions++
      }
    } else if (labels.includes('missed_wake')) {
      if (after.decision === 'accept') verdict = 'fixed_missed_wake'
      else {
        verdict = 'regressed'
        regressions++
      }
    }

    if (changed) changedCount++
    items.push({
      triggerId: d.triggerId,
      actor: cand.actor,
      meta: cand.meta ?? {},
      before,
      after,
      changed,
      labels,
      ...(verdict ? { verdict } : {}),
    })
  }

  return { total: items.length, changed: changedCount, regressions, items }
}

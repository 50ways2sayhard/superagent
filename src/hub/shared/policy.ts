// Policy rules (§6.2): kinds of work the Hub may take up without being asked. A rule matches a
// Trigger by `match` (deterministic for now; §14.3) and, once accepted, its instruction goes to
// the agent. Rules are operator config, so their text may go into prompts.
import type { Trigger } from '../../domain/trigger.ts'

export interface Rule {
  id: string
  instruction: string
  // Every key must equal the Trigger's source or a field of its meta (e.g. a cron job).
  match: Record<string, string>
  // Who the work is done for: the Ticket's initiator, so a personal Node of theirs may take it.
  owner: string
  role?: string
  capability?: string
  // always: a ready result is sent to the owner; needed: only when they must act (waiting,
  // blocked, failed). Default always.
  tell?: 'always' | 'needed'
  // per_run (default): every match is a new ticket. long_lived: the first accept makes the
  // ticket; later matches are input to it while it is open (same session, results, feedback).
  ticket?: 'per_run' | 'long_lived'
  // false: tickets created by this rule stay pinned to their Node instead of migrating (§8.5).
  portable?: boolean
  // off: never; observe: record that it would accept; auto: accept.
  mode: 'off' | 'observe' | 'auto'
}

export function matchingRules(rules: Rule[], trigger: Trigger): Rule[] {
  return rules.filter(
    (r) =>
      r.mode !== 'off' &&
      Object.entries(r.match).every(
        ([k, v]) => (k === 'source' ? trigger.source : String(trigger.meta[k] ?? '')) === v,
      ),
  )
}

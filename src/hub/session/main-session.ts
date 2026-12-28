import type { SessionEngine } from './types.ts'
import type { LiveSessionContextMetrics } from './context-inspect.ts'
// Main Session (Orchestrator) port. The runtime (pi-durable vs Claude Agent SDK) is a spike;
// the Engine only depends on this interface.

import type { ThinkingLevel } from '../../config/defaults.ts'
export { THINKING_LEVELS } from '../../config/defaults.ts'
export type { ThinkingLevel }

export interface Candidate {
  triggerId: string
  threadId: string
  strength: 'explicit' | 'inferred'
  // inferred: the Policy rules it matched (§6.1); only they can authorize it.
  rules?: string[]
  actor: string
  text: string
  meta: Record<string, unknown>
}

export type Route =
  | {
      triggerId: string
      decision: 'accept' | 'attach'
      shortName?: string
      role?: string
      project?: string
      ticketId?: string
      note?: string
    }
  | { triggerId: string; decision: 'ignore' | 'stop' | 'direct'; note?: string }

// A worker's message on its way to the person (§7.3). The card carries only code-built
// metadata; the session reads the report itself through the `report` tool and answers
// with `deliver`. Ids only — no report text (untrusted-text rule).
export interface RelayCard {
  kind: 'relay'
  reportId: number
  ticketId: string
  status: string
  role: string
}

export interface MainSessionModel {
  provider: string
  modelId: string
  thinkingLevel?: ThinkingLevel
}

export interface MainSession {
  route(candidates: Candidate[]): Promise<Route[]>
  // Offer a worker's report for delivery. The session composes what the person hears;
  // when it never delivers (or relay is absent), the verbatim report text goes out.
  relay?(card: RelayCard): Promise<void>
  // Optional batch variant when multiple reports become due in the same short window.
  relayBatch?(cards: RelayCard[]): Promise<void>
  // Optional naming worker: produces a concise human-readable title for a newly created Ticket.
  title?(input: { ticketId: string; text: string; scope?: string }): Promise<string | undefined>
  // Sessions whose tools call back into the Engine get its facade here (§6.1, session/).
  bind?(engine: SessionEngine): void
  isBusy?(): boolean
  onIdle?(fn: () => void): () => void
  compact?(instructions?: string): Promise<void>
  getModel?(): MainSessionModel | undefined
  setModel?(model: MainSessionModel): Promise<void>
  inspectContext?(): Promise<LiveSessionContextMetrics | undefined>
  open?(): Promise<void>
  close?(): Promise<void>
}

// M1 default until the runtime spike (§16.4) picks pi-durable or the Claude Agent SDK:
// explicit candidates may be routed without assessment (§6.1), so accept them all.
export class ExplicitAcceptSession implements MainSession {
  async route(candidates: Candidate[]): Promise<Route[]> {
    return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
  }
}

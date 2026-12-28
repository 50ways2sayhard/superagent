// Source-neutral intake types. Sources translate their native events into these; the Engine
// never sees source-specific shapes.

// Where a reply goes. Opaque to the Engine: only the owning Source reads the other fields.
export interface ChannelAddress {
  source: string
  [field: string]: unknown
}

export interface Trigger {
  id: string
  source: string
  // `thread_closed`: the thread itself ended (e.g. a PR merged or closed).
  kind: 'message' | 'thread_closed'
  threadId: string
  // A link we can put into prompts: built by the Source, not taken from message text.
  threadUrl: string
  // How work from this Source is done and delivered (e.g. a PR, or files in place). Written by
  // the Source, never taken from message text, so it may go into the agent's prompt.
  guidance: string
  // The work stays in the Node's workspace instead of going out as a PR: a cross review reads
  // that workspace, and approved work gets a turn to wrap up (commit, clean up). Set by the Source.
  inPlace?: boolean
  // Where inside the Source it happened (e.g. a GitHub repo); drives data class (§8.7).
  scope?: string
  // Asked for by an agent's ticket: how deep in a chain of such requests this is (§6.3).
  origin?: { ticketId: string; depth: number }
  // A reminder a ticket set for itself: fanned out to it as input, never evaluated.
  followUpOf?: string
  actor: { login: string; human: boolean }
  // mention: @-ed in a shared place; direct: sent to the agent itself (DM, CLI).
  addressed: 'mention' | 'direct' | null
  text: string
  channel: ChannelAddress
  meta: Record<string, unknown>
}

export type FilterReason = 'out_of_scope' | 'self' | 'unhandled'

// Filtered events never become Triggers, but are recorded so `why` can explain them; the id
// and url are given whenever the Source can tell which event it was.
export type Translation =
  | { kind: 'trigger'; trigger: Trigger }
  | { kind: 'filtered'; reason: FilterReason; detail?: string; triggerId?: string; url?: string }

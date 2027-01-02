// Hub settings (capabilities.yaml, §8.3 / §8.5): Capability Classes, data classes and how each
// Source's scopes map to a data class.

export interface PlacementConfig {
  // Capability Class → what a Profile must (needs) and must not (forbid) be able to do.
  classes: Record<string, { needs?: string[]; forbid?: string[] }>
  // §8.5: levels from low to high, and the provider kinds each level may be sent to.
  dataClasses: { levels: string[]; providers: Record<string, string[]> }
  // Provider names that count as approved_saas.
  approvedSaas?: string[]
}

import type { ProjectIsolation, ThinkingLevel } from '../protocol/assignment.ts'
export { THINKING_LEVELS } from '../protocol/assignment.ts'
export type { ProjectIsolation, ThinkingLevel } from '../protocol/assignment.ts'

export type CollaborationMode = 'solo' | 'delegate' | 'review'

export interface RoleConfig {
  id?: string
  name: string
  avatar?: string
  prompt: string
  model: { provider: { name: string; kind: string }; modelId: string }
  thinkingLevel?: ThinkingLevel
  workers: string[]
  skills?: string[]
  collaboration: CollaborationMode
  maxRework?: number
  leadFirstAnswer?: boolean
  maxLeadAnswers?: number
  // Explicitly opt this role's workers into read-only SuperAgent diagnostic MCP tools
  // (only mounted on tickets originating from direct human GUI/CLI sessions).
  debugTools?: boolean
  // Optional integration IDs of enabled MCP servers granted to this role (and its authorized workers).
  mcpServers?: string[]
}

export const DEFAULT_MAX_LEAD_ANSWERS = 2

export function findRoleByRef(
  roles: readonly RoleConfig[],
  ref: { id?: string | null; name?: string | null },
): RoleConfig | undefined {
  const id = typeof ref.id === 'string' ? ref.id.trim() : ''
  if (id) {
    const byId = roles.find((r) => r.id === id)
    if (byId) return byId
  }
  const name = typeof ref.name === 'string' ? ref.name.trim() : ''
  if (name) {
    return roles.find((r) => r.name === name)
  }
  return undefined
}

export function roleLeadFirstEnabled(
  role: Pick<RoleConfig, 'collaboration' | 'leadFirstAnswer'>,
): boolean {
  return role.leadFirstAnswer ?? role.collaboration !== 'solo'
}

export function roleMaxLeadAnswers(role: Pick<RoleConfig, 'maxLeadAnswers'>): number {
  return role.maxLeadAnswers ?? DEFAULT_MAX_LEAD_ANSWERS
}

export type ProjectKind = 'local' | 'git'

export interface ProjectConfig {
  id?: string
  name: string
  kind: ProjectKind
  path?: string
  gitUrl?: string
  branch?: string
  isolation?: ProjectIsolation
  baseBranch?: string
  ownerRole?: string
  description?: string
  githubRepo?: string
  linearTeamKey?: string
  env?: Record<string, string>
}

export interface Settings {
  // Class for Tickets no rule or hint places (§8.5 "按 Ticket 类型取默认 Class").
  defaultClass: string
  // Role for Tickets no rule or hint places when roles.yaml is configured (§8.4).
  defaultRole?: string
  placement: PlacementConfig
  // source → default data class and per-scope overrides (glob `owner/*`).
  // Cross review (§10): a ready PR is reviewed by an agent of this class before a person is
  // asked; after maxRounds of requested changes, a person decides.
  review?: { role?: string; capability: string; maxRounds: number }
  // `pinned`: scopes whose Tickets depend on the machine they first ran on (§8.5) and never
  // migrate — a stand-in until Policy rules can say `portable: false`.
  sources: Record<string, { default?: string; scopes?: Record<string, string>; pinned?: string[] }>
}

export const DEFAULT_SETTINGS: Settings = {
  defaultClass: 'coder.high',
  placement: {
    classes: { 'coder.high': { needs: ['tools:write'] } },
    dataClasses: {
      levels: ['personal', 'company'],
      providers: { personal: ['any'], company: ['private', 'approved_saas'] },
    },
    approvedSaas: ['anthropic', 'openai'],
  },
  sources: {},
}

// §8.7: the Source default, raised by any matching scope rule; never below the lowest level.
export function dataClassOf(settings: Settings, source: string, scope: string | undefined): string {
  const levels = settings.placement.dataClasses.levels
  const conf = settings.sources[source] ?? {}
  let level = conf.default ?? levels[0]
  for (const [pattern, cls] of Object.entries(conf.scopes ?? {})) {
    if (matchScope(pattern, scope)) level = higher(levels, level, cls)
  }
  return level
}

export function isPortable(settings: Settings, source: string, scope: string | undefined): boolean {
  return !(settings.sources[source]?.pinned ?? []).some((p) => matchScope(p, scope))
}

function matchScope(pattern: string, scope: string | undefined): boolean {
  return pattern.endsWith('/*') ? !!scope?.startsWith(pattern.slice(0, -1)) : pattern === scope
}

export function higher(levels: string[], a: string, b: string): string {
  return levels.indexOf(b) > levels.indexOf(a) ? b : a
}

// How long the Hub waits for things (§12). The defaults are the design's; operators tune them to
// their machines and network (hub.yaml `timing`), and end-to-end tests shrink them to seconds.
export interface Timing {
  // Agent run retries: first wait, doubling up to max (§12 L1/L2).
  retryBaseMs: number
  retryMaxMs: number
  // Wait after a quota failure whose reset time is unknown.
  quotaWaitMs: number
  // `status` flags a running Assignment with no events this long.
  silentAfterMs: number
  // A review that has not started by then is given up and the asker decides (§10).
  unplacedAfterMs: number
  // How long runEval waits for the main session to decide a candidate (§6.1).
  evalWaitMs: number
  // How long the main session has to compose a worker's message before the verbatim
  // report text goes out instead (§7.3).
  relayWaitMs: number
  // Optional short window (ms) to coalesce multiple normal completion relays into a
  // single Router batch digest (0 disables the delay window).
  relayBatchWindowMs: number
  // Rolling rate-limit window (ms) for non-urgent completion relays (0 disables).
  relayRateLimitWindowMs: number
  // Max non-urgent completion relays delivered per rolling window (0 disables).
  relayRateLimitMax: number
  // Max duration (ms) to defer non-urgent relays while Router is busy mid-turn (0 disables deferral).
  relayMaxDeferMs: number
  // Claim lease duration (ms) preventing concurrent workers from executing the same effect twice.
  effectLeaseMs: number
  // Max concurrently executing slow I/O-bound effects in the effect lane (>= 1).
  effectConcurrency: number
  // Max concurrently polled MCP watches per pollDueWatches pass (>= 1).
  watchConcurrency: number
  // Max concurrently sending outbox messages across distinct destinations (>= 1).
  outboxConcurrency: number
  // Per-watch MCP tool call timeout (ms) in pollDueWatches.
  watchTimeoutMs: number
  // Low-frequency backstop sweep interval (ms) reconciling orphaned relay_meta records (0 disables).
  backstopIntervalMs: number
  // Global max concurrently executing workers (0 = unlimited).
  maxConcurrentWorkers: number
  // Consecutive identical failure count before silently tagging a ticket [stalled] (0 disables).
  stallRepeatErrorCount: number
  // Idle duration (ms) before running daily self-consolidation over memories (0 disables).
  memoryConsolidationIdleMs: number
  // Age threshold (ms) after which stale short-term memories are auto-archived during lint (0 disables).
  memoryShortStaleMs: number
  // Automatically archive ended tickets after this many ms (0 disables).
  autoArchiveAfterMs: number
  // Effects/outbox retries: how many times to retry a transient failure before giving up
  // (§12 L1). Delays between retries follow a Fibonacci sequence (see `backoff` in effects.ts).
  maxRetries: number
}

export const DEFAULT_TIMING: Timing = {
  retryBaseMs: 5 * 60_000,
  retryMaxMs: 60 * 60_000,
  quotaWaitMs: 60 * 60_000,
  silentAfterMs: 30 * 60_000,
  unplacedAfterMs: 30 * 60_000,
  evalWaitMs: 120_000,
  relayWaitMs: 120_000,
  relayBatchWindowMs: 0,
  relayRateLimitWindowMs: 60_000,
  relayRateLimitMax: 0,
  relayMaxDeferMs: 60_000,
  effectLeaseMs: 5 * 60_000,
  effectConcurrency: 4,
  watchConcurrency: 4,
  outboxConcurrency: 4,
  watchTimeoutMs: 15_000,
  backstopIntervalMs: 5 * 60_000,
  maxConcurrentWorkers: 0,
  stallRepeatErrorCount: 3,
  memoryConsolidationIdleMs: 30 * 60_000,
  memoryShortStaleMs: 14 * 24 * 60 * 60_000,
  autoArchiveAfterMs: 7 * 24 * 60 * 60_000,
  maxRetries: 3,
}

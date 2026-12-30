// Pure lifecycle Hook contracts shared across config, hub, adapters, API, and CLI.
// Zero internal imports; erasableSyntaxOnly compliant (no enums or namespaces).

export const HOOK_EVENTS = ['plan.completed', 'plan.cancelled'] as const
export type HookEvent = (typeof HOOK_EVENTS)[number]

export const HOOK_SCOPES = ['global', 'project'] as const
export type HookScope = (typeof HOOK_SCOPES)[number]

export const HOOK_VISIBILITIES = ['silent', 'summary', 'on_failure'] as const
export type HookVisibility = (typeof HOOK_VISIBILITIES)[number]

export const HOOK_RUN_STATUSES = [
  'pending',
  'running',
  'succeeded',
  'failed',
  'timed_out',
  'skipped',
] as const
export type HookRunStatus = (typeof HOOK_RUN_STATUSES)[number]

export const PLAN_TARGET_KINDS = ['workspace', 'temp', 'output'] as const
export type PlanTargetKind = (typeof PLAN_TARGET_KINDS)[number]

export const DEFAULT_HOOK_TIMEOUT_MS = 60_000
export const MIN_HOOK_TIMEOUT_MS = 1_000
export const MAX_HOOK_TIMEOUT_MS = 600_000
export const MAX_HOOK_DRY_RUN_TIMEOUT_MS = 30_000
export const DEFAULT_HOOK_PRIORITY = 100

export interface HookCommandAction {
  type: 'command'
  command: string
  /** Special values: 'project' (default), 'hub_dir', or an absolute/tilde path. */
  cwd?: string
  timeoutMs?: number
}

export interface HookConfig {
  id: string
  name: string
  enabled: boolean
  scope: HookScope
  projectId?: string
  project?: string
  on: HookEvent[]
  priority: number
  action: HookCommandAction
  visibility: HookVisibility
  vars?: Record<string, string>
}

export interface PlanHookEntry {
  id: string
  planId: number
  kind: 'override' | 'custom'
  baseHookId?: string
  name?: string
  enabled?: boolean
  on?: HookEvent[]
  priority?: number
  command?: string
  cwd?: string
  timeoutMs?: number
  visibility?: HookVisibility
  vars?: Record<string, string>
  source: 'user' | 'agent'
  approved: boolean
  createdAt: number
  updatedAt: number
}

export interface PlanTargetBaseline {
  method: string
  ref?: string
  capturedAt: number
  meta?: Record<string, unknown>
}

export interface PlanTargetRecord {
  id: number
  planId: number
  key: string
  path: string
  kind: PlanTargetKind
  note?: string
  baseline?: PlanTargetBaseline
  createdBy: string
  createdAt: number
  updatedAt: number
}

export interface ResolvedPlanHookView {
  id: string
  name: string
  sourceScope: 'global' | 'project' | 'plan'
  overridden: boolean
  enabled: boolean
  on: HookEvent[]
  priority: number
  command: string
  cwd: string
  timeoutMs: number
  visibility: HookVisibility
  vars: Record<string, string>
  origin: 'user' | 'agent'
  approved: boolean
  requiresApproval: boolean
  projectId?: string
  project?: string
}

export interface HookContextPayload {
  hookId: string
  hookName: string
  runId: string
  event: HookEvent
  triggeredAt: number
  triggeredBy: string
  plan: {
    id: number
    slug: string
    title: string
    status: string
    initiator: string
  }
  project: {
    id?: string
    name: string
    kind: string
    dir?: string
  } | null
  tickets: Array<{
    id: string
    stepKey?: string
    phase: string
    title?: string
  }>
  targets: Array<{
    key: string
    path: string
    kind: PlanTargetKind
    note?: string
    baseline?: PlanTargetBaseline
  }>
  vars: Record<string, string>
}

export interface HookRunView {
  id: string
  hookId: string
  hookName: string
  sourceScope: 'global' | 'project' | 'plan'
  event: HookEvent
  entityType: 'plan'
  entityId: string
  planId?: number
  planSlug?: string
  projectId?: string
  project?: string
  command: string
  cwd?: string
  timeoutMs: number
  visibility: HookVisibility
  status: HookRunStatus
  exitCode?: number
  durationMs?: number
  summary?: string
  error?: string
  logPath?: string
  contextPath?: string
  artifacts?: unknown[]
  triggeredBy: string
  retryOfRunId?: string
  createdAt: number
  startedAt?: number
  finishedAt?: number
}

export interface HookExecutionRequest {
  runId: string
  hookId: string
  event: HookEvent
  command: string
  cwd: string
  timeoutMs: number
  context: HookContextPayload
  dryRun?: boolean
}

export interface HookExecutionResult {
  status: 'succeeded' | 'failed' | 'timed_out'
  exitCode?: number
  durationMs: number
  summary?: string
  error?: string
  stdout?: string
  stderr?: string
  timedOut?: boolean
  logPath: string
  contextPath: string
}

export interface HookTestResult {
  ok: boolean
  hookId: string
  hookName: string
  event: HookEvent
  cwd: string
  status: 'succeeded' | 'failed' | 'timed_out'
  exitCode?: number
  durationMs: number
  timedOut: boolean
  stdout: string
  stderr: string
  summary?: string
  error?: string
}

export interface HookRunnerPort {
  run(req: HookExecutionRequest): Promise<HookExecutionResult>
  readLog(
    logPath: string,
    opts?: { tailBytes?: number },
  ): Promise<{ ok: true; content: string; truncated: boolean } | { ok: false; error: string }>
  close?(): Promise<void>
}

export function isHookEvent(v: unknown): v is HookEvent {
  return typeof v === 'string' && (HOOK_EVENTS as readonly string[]).includes(v)
}

export function isHookScope(v: unknown): v is HookScope {
  return typeof v === 'string' && (HOOK_SCOPES as readonly string[]).includes(v)
}

export function isHookVisibility(v: unknown): v is HookVisibility {
  return typeof v === 'string' && (HOOK_VISIBILITIES as readonly string[]).includes(v)
}

export function isPlanTargetKind(v: unknown): v is PlanTargetKind {
  return typeof v === 'string' && (PLAN_TARGET_KINDS as readonly string[]).includes(v)
}

export function sanitizeHookVars(raw: unknown): Record<string, string> {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return {}
  const out: Record<string, string> = {}
  for (const [k, v] of Object.entries(raw as Record<string, unknown>)) {
    const key = k.trim()
    if (!key || key.length > 64) continue
    if (v === undefined || v === null) continue
    out[key] = typeof v === 'string' ? v.slice(0, 2000) : String(v).slice(0, 2000)
  }
  return out
}

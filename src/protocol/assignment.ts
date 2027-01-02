import type { GitDiffTarget } from './git-diff.ts'
import type { SkillRef } from './skills.ts'

// Hub ↔ Runner contract (§8.2 Executor port). In-process only — neither side imports the other,
// only this file.

// A message from the outside world, handed to the agent as data, never spliced into the prompt.
export interface ContextItem {
  source: string
  author: string
  url: string
  title?: string
  text: string
}

export type ProjectIsolation = 'worktree' | 'direct'

// Where a project-scoped Assignment runs: either an existing local directory or a cloned git repo.
export type ProjectWorkspace =
  | {
      kind: 'local'
      name: string
      path: string
      isolation?: ProjectIsolation
      baseBranch?: string
      env?: Record<string, string>
    }
  | {
      kind: 'git'
      name: string
      gitUrl: string
      branch?: string
      isolation?: ProjectIsolation
      baseBranch?: string
      env?: Record<string, string>
    }

// Controlled read-only diagnostic MCP mount passed by the Hub only for roles with
// `debugTools: true` on direct human-originated tickets (never GitHub/Cron/inferred).
export interface DebugMcpConfig {
  hubUrl: string
  token: string
  cliEntry?: string
}

// External MCP server spec passed structurally from IntegrationRegistry to workers
// (kept self-contained in protocol/ so protocol/ maintains zero internal imports).
export interface WorkerMcpServerSpec {
  id: string
  name: string
  transport: 'stdio' | 'http'
  command?: string
  args?: string[]
  env?: Record<string, string>
  url?: string
  headers?: Record<string, string>
  accessMode: 'read_only' | 'read_write'
  allowedTools?: string[]
  blockedTools?: string[]
}

// Hub → Runner: one unit of work.
export interface AssignmentSpec {
  assignmentId: string
  ticketId: string
  shortName: string
  prompt: string
  context: ContextItem[]
  resumeRef?: string
  // Fork a new session from `resumeRef` (e.g. Claude Code `--resume <ref> --fork-session`).
  forkSession?: boolean
  // Prior persisted cumulative session cost for `resumeRef`, used after Runner/Hub restart
  // to compute per-run cost delta for cumulative adapters (e.g. Claude Code).
  priorSessionCostUsd?: number
  // Which of the Executor's Profiles Placement chose (workers.yaml `profiles:`, §8.4).
  profileId?: string
  // Capability class for this run (e.g. coder.high, reviewer.readonly).
  capability?: string
  // Skills to install for this run, pinned to versions (§9.3).
  skills?: SkillRef[]
  // Local skill names explicitly bound to the role (merged with Runner's always/match local skills).
  localSkillNames?: string[]
  // review: a cross-review round on the Ticket's PR (§10), run in its own session.
  role?: AssignmentRole
  // Enforce read-only worker tools/sandbox (used by review rounds and plan-mode research).
  readOnly?: boolean
  // Per-session permission mode override (Claude Code). Ignored when readOnly/review is active.
  permissionMode?: ClaudePermissionMode
  // Per-session sandbox policy override (Codex). Ignored when readOnly/review is active.
  sandboxPolicy?: CodexSandboxPolicy
  // Per-session reasoning effort / thinking level override.
  effort?: ThinkingLevel
  // Omit verbose thinking text, tool outputs, and input diffs from streamed progress (e.g. `secret` data class).
  redactVerbose?: boolean
  // Project workspace to run inside instead of an empty scratch directory.
  workspace?: ProjectWorkspace
  // Optional read-only SuperAgent debug MCP server configuration (role-gated).
  debugMcp?: DebugMcpConfig
  // Optional external MCP servers granted to this ticket's role (only on authorized direct tickets).
  externalMcps?: WorkerMcpServerSpec[]
}

export type AssignmentRole = 'work' | 'review'

export function isReadOnlyAssignment(spec: Pick<AssignmentSpec, 'role' | 'readOnly'>): boolean {
  return spec.readOnly === true || spec.role === 'review'
}

export type ReportStatus = 'progress' | 'waiting' | 'ready' | 'blocked' | 'failed' | 'dropped'

export interface Report {
  status: ReportStatus
  summary?: string
  pr?: string
  // Follow-on work for other agents (§6.3): each becomes an `internal` Trigger that must pass the
  // Policy rules on its own. `key` makes a retried report emit the same Trigger again.
  emit?: Emit[]
  // Wake this ticket again later in the same session (waiting on CI, a release...).
  later?: Later
  // ready only: what the person gets to read (a digest, a report, links), delivered as is.
  deliverable?: Deliverable
  // Hub-verified workspace/project file paths referenced by this report (never populated from untrusted agent JSON).
  files?: string[]
  // Optional multi-repo Git diff targets declared by the agent and verified by the Hub.
  diffTargets?: GitDiffTarget[]
  // ready only: true when the work is done but still requires a person's decision/sign-off.
  needsDecision?: boolean
  // Review rounds only: approve, or send the findings in `summary` back to the author.
  verdict?: 'approve' | 'changes'
}

export interface Emit {
  key: string
  topic: string
  text: string
}

export interface Later {
  key: string
  // When: an ISO 8601 time, or seconds from the report.
  at?: string
  after_seconds?: number
  about: string
}

export type DeliverableKind = 'document' | 'report' | 'handoff'

export interface Deliverable {
  kind?: DeliverableKind
  title?: string
  body: string
  links?: string[]
}

export type FailureKind = 'quota' | 'transient' | 'environment'

export function isSecretDataClass(dataClass?: string): boolean {
  return typeof dataClass === 'string' && dataClass.trim().toLowerCase() === 'secret'
}

const SAFE_SECRET_ENDED_REASONS = new Set([
  'turn_end',
  'stopped',
  'cancelled',
  'timeout',
  'aborted',
  'superseded',
  'reaped',
  'error',
])

export function sanitizeSecretEndedReason(reason?: string): string | undefined {
  if (!reason) return undefined
  if (SAFE_SECRET_ENDED_REASONS.has(reason)) return reason
  if (reason.startsWith('error:')) return 'error'
  return 'redacted'
}

export type CheckpointKind = 'turn' | 'pre_rewind'

export interface CheckpointCaptured {
  id: string
  ref: string
  commitSha: string
  treeSha: string
  workspaceDir: string
  createdAt: number
  kind: CheckpointKind
}

export interface CheckpointView {
  id: string
  ticketId: string
  assignmentId?: string
  ref: string
  kind: CheckpointKind
  filesChanged?: boolean
  changedFileCount?: number
  promptSnippet?: string
  createdAt: number
}

export type CheckpointFileStatus = 'added' | 'modified' | 'deleted'

export interface CheckpointDiffFile {
  path: string
  status: CheckpointFileStatus
  additions: number
  deletions: number
  binary: boolean
  diff: string
  truncated: boolean
}

export interface CheckpointDiffResult {
  ticketId: string
  checkpointId: string
  files: CheckpointDiffFile[]
  totalAdditions: number
  totalDeletions: number
  truncated: boolean
}

// What the Runner kept about one Assignment (§17.3). Times are the Runner's clock (ms epoch).
export interface RunSummary {
  // Directory holding invocation.json, stream.jsonl, stderr.log, context.json, summary.json.
  archive: string
  outcome: 'turn_end' | 'error'
  failure?: FailureKind
  startedAt: number
  firstEventAt?: number
  endedAt: number
  // One per agent process: the work turn, then any report rewrites.
  exitCodes: (number | null)[]
  repairs: number
  // Pre-turn checkpoint captured before this run, and whether files changed by turn end.
  checkpointId?: string
  filesChanged?: boolean
  changedFileCount?: number
  // cumulative: session totals as of this run's end (the CLI reports no per-run figure).
  usage?: { inputTokens: number; outputTokens: number; costUsd?: number; cumulative?: boolean }
}

export type Outcome = (
  | { reason: 'turn_end' }
  | { reason: 'error'; message: string; kind: FailureKind; retryAt?: number }
) & { run?: RunSummary }

// Who is doing the work: which agent and Profile.
export interface Assignee {
  agent: string
  profile?: string
}

// One visible step of a running Assignment: an interim assistant message (`text`), a tool
// call (`tool`, `text` is the tool's name), a `thinking` indicator (with optional detail-only
// `meta.thinkingText`), or a structured `todo` progress checklist snapshot.
// Progress display only — never a reply channel or wakeup trigger.
export type ActivityKind = 'text' | 'tool' | 'thinking' | 'todo'
export type ActivityStatus = 'running' | 'ok' | 'error'
export type ActivityActor = 'worker' | 'role'

export interface TodoProgressItem {
  content: string
  status: 'pending' | 'in_progress' | 'completed'
  activeForm?: string
}

export type TicketTodoStatus = 'pending' | 'in_progress' | 'completed'
export type TicketTodoSource = 'user' | 'agent'

export interface TicketTodoItem {
  id: string
  ticketId: string
  content: string
  status: TicketTodoStatus
  source: TicketTodoSource
  activeForm?: string
  sortOrder: number
  createdAt: number
  updatedAt: number
}

export interface ActivityMeta {
  callId?: string
  tool?: string
  target?: string
  status?: ActivityStatus
  durationMs?: number
  detail?: string
  output?: string
  inputSummary?: string
  thinkingText?: string
  todos?: TodoProgressItem[]
  actor?: ActivityActor
  role?: string
}

export interface ActivityItem {
  kind: ActivityKind
  text: string
  meta?: ActivityMeta
}

export interface ActivityView {
  id: number
  assignmentId: string
  kind: ActivityKind
  text: string
  meta?: ActivityMeta
  at: number
}

// Runner → Hub: what happened to an Assignment.
export interface ExecutorEvents {
  started(
    assignmentId: string,
    sessionRef: string,
    assignee?: Assignee,
    meta?: { archive?: string; checkpoint?: CheckpointCaptured },
  ): void
  // The agent has taken the prompt (first event seen): from here on, retries resume its session.
  accepted(assignmentId: string): void
  report(assignmentId: string, report: Report): void
  // Live progress for clients watching the ticket. Optional: an Executor that has nothing to
  // show simply leaves it out.
  activity?(assignmentId: string, item: ActivityItem): void
  ended(assignmentId: string, outcome: Outcome): void
}

// One way this machine can run an agent (workers.yaml `profiles:`, §8.3): what Placement needs
// to match it to a Capability Class and a Data Class.
export const THINKING_LEVELS = ['off', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'] as const
export type ThinkingLevel = (typeof THINKING_LEVELS)[number]
export const CLAUDE_EFFORT_LEVELS = ['low', 'medium', 'high', 'xhigh', 'max'] as const

export function allowedEffortsForAgent(agent: string): readonly ThinkingLevel[] {
  return agent === 'claude_code' ? CLAUDE_EFFORT_LEVELS : THINKING_LEVELS
}

export function parseThinkingLevel(
  raw: unknown,
  label: string,
  allowed: readonly string[] = THINKING_LEVELS,
): ThinkingLevel | undefined {
  if (raw === undefined || raw === null) return undefined
  if (typeof raw !== 'string') throw new Error(`${label} must be one of: ${allowed.join(', ')}`)
  const v = raw.trim().toLowerCase()
  if (!v) return undefined
  if (!allowed.includes(v)) throw new Error(`${label} must be one of: ${allowed.join(', ')}`)
  return v as ThinkingLevel
}

export const CLAUDE_PERMISSION_MODES = [
  'default',
  'acceptEdits',
  'plan',
  'auto',
  'dontAsk',
  'bypassPermissions',
] as const
export type ClaudePermissionMode = (typeof CLAUDE_PERMISSION_MODES)[number]

export const CODEX_SANDBOX_POLICIES = [
  'read-only',
  'workspace-write',
  'danger-full-access',
] as const
export type CodexSandboxPolicy = (typeof CODEX_SANDBOX_POLICIES)[number]

const CLAUDE_PERMISSION_MODE_RANK: Record<ClaudePermissionMode, number> = {
  plan: 0,
  default: 1,
  acceptEdits: 2,
  dontAsk: 3,
  auto: 3,
  bypassPermissions: 4,
}

const CODEX_SANDBOX_POLICY_RANK: Record<CodexSandboxPolicy, number> = {
  'read-only': 0,
  'workspace-write': 1,
  'danger-full-access': 2,
}

export const DEFAULT_CLAUDE_PERMISSION_CEILING: ClaudePermissionMode = 'default'
export const DEFAULT_CODEX_SANDBOX_CEILING: CodexSandboxPolicy = 'workspace-write'

export function claudePermissionModeRank(mode: ClaudePermissionMode): number {
  return CLAUDE_PERMISSION_MODE_RANK[mode]
}

export function codexSandboxPolicyRank(policy: CodexSandboxPolicy): number {
  return CODEX_SANDBOX_POLICY_RANK[policy]
}

export function effectiveClaudePermissionCeiling(
  profile: Pick<ProfileInfo, 'permissionMode' | 'args'>,
): ClaudePermissionMode {
  if (profile.permissionMode) return profile.permissionMode
  const argMode = extractClaudePermissionModeArg(profile.args)
  if (argMode && (CLAUDE_PERMISSION_MODES as readonly string[]).includes(argMode)) {
    return argMode as ClaudePermissionMode
  }
  return DEFAULT_CLAUDE_PERMISSION_CEILING
}

export function effectiveCodexSandboxCeiling(
  profile: Pick<ProfileInfo, 'sandboxPolicy' | 'args'>,
): CodexSandboxPolicy {
  if (profile.sandboxPolicy) return profile.sandboxPolicy
  const argSandbox = extractCodexSandboxArg(profile.args)
  if (argSandbox && (CODEX_SANDBOX_POLICIES as readonly string[]).includes(argSandbox)) {
    return argSandbox as CodexSandboxPolicy
  }
  return DEFAULT_CODEX_SANDBOX_CEILING
}

export function isPermissionModeWithinCeiling(
  requested: ClaudePermissionMode,
  ceiling?: ClaudePermissionMode,
): boolean {
  const effectiveCeiling = ceiling ?? DEFAULT_CLAUDE_PERMISSION_CEILING
  return claudePermissionModeRank(requested) <= claudePermissionModeRank(effectiveCeiling)
}

export function isSandboxPolicyWithinCeiling(
  requested: CodexSandboxPolicy,
  ceiling?: CodexSandboxPolicy,
): boolean {
  const effectiveCeiling = ceiling ?? DEFAULT_CODEX_SANDBOX_CEILING
  return codexSandboxPolicyRank(requested) <= codexSandboxPolicyRank(effectiveCeiling)
}

export function isHighRiskPermissionOverride(opts: {
  permissionMode?: ClaudePermissionMode | null
  sandboxPolicy?: CodexSandboxPolicy | null
}): boolean {
  return opts.permissionMode === 'bypassPermissions' || opts.sandboxPolicy === 'danger-full-access'
}

export function isReadOnlyOverride(opts: {
  permissionMode?: ClaudePermissionMode
  sandboxPolicy?: CodexSandboxPolicy
}): boolean {
  return opts.permissionMode === 'plan' || opts.sandboxPolicy === 'read-only'
}

export interface ReadOnlyTicketCheckInput {
  mode?: string
  role?: string
  capability?: string
  assignmentRole?: AssignmentRole
  placement?: {
    mode?: string
    role?: string
    capability?: string
  }
  review?: {
    role?: string
    capability?: string
  }
}

export function isReadOnlyTicket(input: ReadOnlyTicketCheckInput): boolean {
  if (input.assignmentRole === 'review') return true
  if (input.mode === 'plan' || input.placement?.mode === 'plan') return true
  const reviewRole = input.review?.role ?? 'reviewer'
  const reviewCapability = input.review?.capability ?? 'reviewer.readonly'
  if (input.placement?.role === reviewRole || input.role === reviewRole) return true
  if (input.placement?.capability === reviewCapability || input.capability === reviewCapability) {
    return true
  }
  return false
}

export function parsePermissionMode(
  raw: unknown,
  label: string,
  agent?: string,
): ClaudePermissionMode | undefined {
  if (raw === undefined || raw === null) return undefined
  if (typeof raw !== 'string') {
    throw new Error(`${label} must be one of: ${CLAUDE_PERMISSION_MODES.join(', ')}`)
  }
  const v = raw.trim()
  if (!v) return undefined
  if (agent && agent !== 'claude_code') {
    throw new Error(`${label} is only supported for claude_code profiles`)
  }
  if (!(CLAUDE_PERMISSION_MODES as readonly string[]).includes(v)) {
    throw new Error(`${label} must be one of: ${CLAUDE_PERMISSION_MODES.join(', ')}`)
  }
  return v as ClaudePermissionMode
}

export function parseSandboxPolicy(
  raw: unknown,
  label: string,
  agent?: string,
): CodexSandboxPolicy | undefined {
  if (raw === undefined || raw === null) return undefined
  if (typeof raw !== 'string') {
    throw new Error(`${label} must be one of: ${CODEX_SANDBOX_POLICIES.join(', ')}`)
  }
  const v = raw.trim()
  if (!v) return undefined
  if (agent && agent !== 'codex') {
    throw new Error(`${label} is only supported for codex profiles`)
  }
  if (!(CODEX_SANDBOX_POLICIES as readonly string[]).includes(v)) {
    throw new Error(`${label} must be one of: ${CODEX_SANDBOX_POLICIES.join(', ')}`)
  }
  return v as CodexSandboxPolicy
}

export function extractClaudePermissionModeArg(args?: readonly string[]): string | undefined {
  if (!args?.length) return undefined
  for (let i = 0; i < args.length; i++) {
    const token = args[i]
    if (token === '--permission-mode') {
      return args[i + 1] ?? ''
    }
    if (token.startsWith('--permission-mode=')) {
      return token.slice('--permission-mode='.length)
    }
  }
  return undefined
}

export function extractCodexSandboxArg(args?: readonly string[]): string | undefined {
  if (!args?.length) return undefined
  for (let i = 0; i < args.length; i++) {
    const token = args[i]
    if (token === '-s' || token === '--sandbox') {
      return args[i + 1] ?? ''
    }
    if (token.startsWith('--sandbox=')) {
      return token.slice('--sandbox='.length)
    }
    if (token.startsWith('-s=')) {
      return token.slice('-s='.length)
    }
  }
  return undefined
}

export function hasClaudeDangerousSkipPermissionsArg(args?: readonly string[]): boolean {
  if (!args?.length) return false
  return args.some((token) => token === '--dangerously-skip-permissions')
}

export function assertNoPermissionArgConflicts(opts: {
  label: string
  agent: string
  permissionMode?: ClaudePermissionMode
  sandboxPolicy?: CodexSandboxPolicy
  args?: readonly string[]
}): void {
  if (opts.agent === 'claude_code') {
    if (hasClaudeDangerousSkipPermissionsArg(opts.args)) {
      throw new Error(
        opts.permissionMode
          ? `${opts.label}: permission_mode (${opts.permissionMode}) conflicts with --dangerously-skip-permissions in args; remove --dangerously-skip-permissions`
          : `${opts.label}: --dangerously-skip-permissions in args is not allowed; use permission_mode instead`,
      )
    }
    if (opts.permissionMode) {
      const argMode = extractClaudePermissionModeArg(opts.args)
      if (argMode !== undefined && argMode !== opts.permissionMode) {
        throw new Error(
          `${opts.label}: permission_mode (${opts.permissionMode}) conflicts with --permission-mode${argMode ? ` ${argMode}` : ''} in args`,
        )
      }
    }
  }
  if (opts.agent === 'codex' && opts.sandboxPolicy) {
    const argSandbox = extractCodexSandboxArg(opts.args)
    if (argSandbox !== undefined && argSandbox !== opts.sandboxPolicy) {
      throw new Error(
        `${opts.label}: sandbox_policy (${opts.sandboxPolicy}) conflicts with sandbox flag${argSandbox ? ` (${argSandbox})` : ''} in args`,
      )
    }
  }
}

export const PROFILE_ENV_MASK = '••••••••'
export const PROFILE_ENV_KEY_RE = /^[A-Za-z_][A-Za-z0-9_]*$/

// Variables that would tie a child agent process to a parent agent session or leak Hub-internal
// secrets/config. Shared with CliAgent.cleanEnv() and blocked in per-profile env.
export const INHERITED_SESSION_VARS = [
  'CLAUDECODE',
  'CLAUDE_CODE_ENTRYPOINT',
  'CLAUDE_CODE_SSE_PORT',
  'CODEX_THREAD_ID',
  'PI_SESSION_ID',
  'SUPERAGENT_CONFIG',
  'GITHUB_WEBHOOK_SECRET',
] as const

const BLOCKED_PROFILE_ENV_VARS = new Set<string>([
  ...INHERITED_SESSION_VARS,
  'PATH',
  'HOME',
  'ELECTRON_RUN_AS_NODE',
  'LD_PRELOAD',
  'NODE_OPTIONS',
  'NODE_PATH',
  'NPM_CONFIG_SCRIPT_SHELL',
  'BASH_ENV',
  'ENV',
  'IFS',
  'CDPATH',
  'ZDOTDIR',
  'SHELLOPTS',
  'BASHOPTS',
  'GIT_SSH_COMMAND',
  'GIT_EXEC_PATH',
  'GIT_ASKPASS',
  'SSH_ASKPASS',
  'GIT_EXTERNAL_DIFF',
  'GIT_PAGER',
  'GIT_CONFIG_GLOBAL',
  'GIT_CONFIG_SYSTEM',
  'GIT_CONFIG_COUNT',
  'PYTHONSTARTUP',
  'PYTHONPATH',
  'RUBYOPT',
  'PERL5OPT',
])

export function isBlockedProfileEnvKey(key: string): boolean {
  const upper = key.toUpperCase()
  if (upper.startsWith('SA_')) return true
  if (upper.startsWith('DYLD_')) return true
  if (upper.startsWith('LD_')) return true
  if (upper.startsWith('GIT_CONFIG_KEY_')) return true
  return BLOCKED_PROFILE_ENV_VARS.has(upper)
}

export function parseMaxConcurrent(raw: unknown, label: string): number | undefined {
  if (raw === undefined || raw === null || raw === '') return undefined
  if (typeof raw !== 'number' || !Number.isInteger(raw) || raw < 1) {
    throw new Error(`${label} must be a positive integer`)
  }
  return raw
}

export function parseMaxCostUsd(raw: unknown, label: string): number | undefined {
  if (raw === undefined || raw === null || raw === '') return undefined
  if (typeof raw !== 'number' || !Number.isFinite(raw) || raw <= 0) {
    throw new Error(`${label} must be a positive number`)
  }
  return raw
}

export function parseMaxTurns(raw: unknown, label: string): number | undefined {
  if (raw === undefined || raw === null || raw === '') return undefined
  if (typeof raw !== 'number' || !Number.isInteger(raw) || raw < 1) {
    throw new Error(`${label} must be a positive integer`)
  }
  return raw
}

export function parseProfileEnv(raw: unknown, label: string): Record<string, string> | undefined {
  if (raw === undefined || raw === null) return undefined
  if (typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error(`${label} must be a key-value map of strings`)
  }
  const out: Record<string, string> = {}
  for (const [rawKey, rawVal] of Object.entries(raw as Record<string, unknown>)) {
    if (rawKey !== rawKey.trim() || !PROFILE_ENV_KEY_RE.test(rawKey)) {
      throw new Error(
        `${label}: invalid environment variable name "${rawKey}" (must match ^[A-Za-z_][A-Za-z0-9_]*$ without leading/trailing whitespace)`,
      )
    }
    if (isBlockedProfileEnvKey(rawKey)) {
      throw new Error(
        rawKey.toUpperCase().startsWith('SA_')
          ? `${label}: environment variable "${rawKey}" uses reserved prefix SA_`
          : `${label}: environment variable "${rawKey}" is restricted and cannot be configured in profile env`,
      )
    }
    if (typeof rawVal !== 'string') {
      throw new Error(`${label}.${rawKey} must be a string`)
    }
    out[rawKey] = rawVal
  }
  return Object.keys(out).length > 0 ? out : undefined
}

export function maskProfileEnv(env?: Record<string, string>): Record<string, string> | undefined {
  if (!env) return undefined
  const keys = Object.keys(env)
  if (keys.length === 0) return undefined
  const masked: Record<string, string> = {}
  for (const k of keys) {
    masked[k] = PROFILE_ENV_MASK
  }
  return masked
}

export function mergeMaskedProfileEnv(
  incoming: Record<string, string> | undefined,
  existing: Record<string, string> | undefined,
  label: string,
): Record<string, string> | undefined {
  if (!incoming) return undefined
  const out: Record<string, string> = {}
  for (const [key, val] of Object.entries(incoming)) {
    if (val === PROFILE_ENV_MASK) {
      if (existing && Object.prototype.hasOwnProperty.call(existing, key)) {
        out[key] = existing[key]
      } else {
        throw new Error(
          `${label}: environment variable "${key}" cannot use the masked placeholder without an existing saved value`,
        )
      }
    } else {
      out[key] = val
    }
  }
  return Object.keys(out).length > 0 ? out : undefined
}

export function extractAllClaudeMaxBudgetUsdArgs(args?: readonly string[]): string[] {
  if (!args?.length) return []
  const values: string[] = []
  for (let i = 0; i < args.length; i++) {
    const token = args[i]
    if (token === '--max-budget-usd') {
      values.push(args[i + 1] ?? '')
      i++
    } else if (token.startsWith('--max-budget-usd=')) {
      values.push(token.slice('--max-budget-usd='.length))
    }
  }
  return values
}

export function extractAllClaudeMaxTurnsArgs(args?: readonly string[]): string[] {
  if (!args?.length) return []
  const values: string[] = []
  for (let i = 0; i < args.length; i++) {
    const token = args[i]
    if (token === '--max-turns') {
      values.push(args[i + 1] ?? '')
      i++
    } else if (token.startsWith('--max-turns=')) {
      values.push(token.slice('--max-turns='.length))
    }
  }
  return values
}

export function extractClaudeMaxBudgetUsdArg(args?: readonly string[]): string | undefined {
  const all = extractAllClaudeMaxBudgetUsdArgs(args)
  return all.length > 0 ? all[all.length - 1] : undefined
}

export function extractClaudeMaxTurnsArg(args?: readonly string[]): string | undefined {
  const all = extractAllClaudeMaxTurnsArgs(args)
  return all.length > 0 ? all[all.length - 1] : undefined
}

export function assertNoBudgetArgConflicts(opts: {
  label: string
  agent: string
  maxCostUsd?: number
  maxTurns?: number
  args?: readonly string[]
}): void {
  if (opts.agent !== 'claude_code') return
  if (opts.maxCostUsd !== undefined) {
    for (const argBudget of extractAllClaudeMaxBudgetUsdArgs(opts.args)) {
      const parsed = Number(argBudget)
      if (!argBudget.trim() || !Number.isFinite(parsed) || parsed !== opts.maxCostUsd) {
        throw new Error(
          `${opts.label}: max_cost_usd (${opts.maxCostUsd}) conflicts with --max-budget-usd${argBudget ? ` ${argBudget}` : ''} in args`,
        )
      }
    }
  }
  if (opts.maxTurns !== undefined) {
    for (const argTurns of extractAllClaudeMaxTurnsArgs(opts.args)) {
      const parsed = Number(argTurns)
      if (!argTurns.trim() || !Number.isInteger(parsed) || parsed !== opts.maxTurns) {
        throw new Error(
          `${opts.label}: max_turns (${opts.maxTurns}) conflicts with --max-turns${argTurns ? ` ${argTurns}` : ''} in args`,
        )
      }
    }
  }
}

export interface ProfileInfo {
  id: string
  agent: string
  provider: { name: string; kind: string }
  satisfies: string[]
  capabilities?: string[]
  model?: string
  effort?: ThinkingLevel | string
  permissionMode?: ClaudePermissionMode
  sandboxPolicy?: CodexSandboxPolicy
  bin?: string
  args?: string[]
  piProvider?: string
  // Optional per-profile concurrency cap (>= 1; unset = unlimited).
  maxConcurrent?: number
  // Optional per-run dollar spend cap (> 0; unset = unlimited).
  maxCostUsd?: number
  // Optional per-run turn cap (>= 1 integer; unset = unlimited).
  maxTurns?: number
  // Optional per-profile environment variables passed to spawned agent processes.
  env?: Record<string, string>
}

export interface LocalSkillSummary {
  name: string
  version: string
  bind: 'always' | 'match'
  when?: { capability?: string }
  report: 'name_and_hash' | 'none'
  description?: string
  frontmatter?: Record<string, string>
  files: string[]
}

export interface SkillFileContent {
  name: string
  path: string
  content: string
}

export type RuntimeAuthStatus = 'authenticated' | 'unauthenticated' | 'unknown'

export interface RuntimeProbeResult {
  agent: 'claude_code' | 'codex' | 'pi' | string
  bin: string
  available: boolean
  version?: string
  authStatus?: RuntimeAuthStatus
  authDetail?: string
  error?: string
}

// The Hub's view of whatever runs Assignments.
export interface Executor {
  // Profiles to place work on (§8.4). Without them, every Assignment runs on the one agent there is.
  readonly profiles?: ProfileInfo[]
  // Directory where unaffiliated (no-project) tickets create human-readable temp workspaces.
  readonly scratchRoot?: string
  updateProfiles?(profiles: ProfileInfo[]): void
  listSkills?(): LocalSkillSummary[]
  getSkillSummary?(name: string): LocalSkillSummary | undefined
  readSkillFile?(name: string, relPath: string): Promise<SkillFileContent | null>
  reloadSkills?(): Promise<LocalSkillSummary[]>
  probeRuntimes?(): Promise<RuntimeProbeResult[]>
  attach(events: ExecutorEvents): void
  launch(spec: AssignmentSpec): void
  // Stop one Assignment without reporting anything back: the Hub has already ended it.
  cancel(assignmentId: string): void | Promise<void>
  busy(): boolean
  // Resolves once nothing is running (tests and graceful shutdown).
  idle(): Promise<void>
  // Stop without reporting anything back, as if the host went away.
  close(): Promise<void>
  // Periodic housekeeping. Returns whether anything changed.
  sweep?(): boolean
  // Clean up Runner-managed workspace/worktree for a finished or archived ticket without deleting unmerged branches.
  cleanupWorkspace?(ticket: {
    ticketId: string
    shortName: string
    workspace?: ProjectWorkspace
  }): void | Promise<void>
  // Capture a private Git ref checkpoint for a ticket workspace (returns null for non-Git dirs).
  captureCheckpoint?(args: {
    ticketId: string
    shortName: string
    workspace?: ProjectWorkspace
    workspaceDir?: string
    kind: CheckpointKind
  }): Promise<CheckpointCaptured | null>
  // Restore a Git workspace working tree to a previously captured private ref checkpoint.
  rewindCheckpoint?(args: {
    workspaceDir: string
    ref: string
  }): Promise<{ ok: true } | { ok: false; error: string }>
  // Compare a captured private Git ref checkpoint against the current working tree.
  diffCheckpoint?(args: { workspaceDir: string; ref: string; maxBytes?: number }): Promise<
    | {
        ok: true
        files: CheckpointDiffFile[]
        totalAdditions: number
        totalDeletions: number
        truncated: boolean
      }
    | { ok: false; error: string }
  >
  // Delete pruned private Git checkpoint refs.
  deleteCheckpointRefs?(args: { workspaceDir: string; refs: string[] }): Promise<void>
  // Inspect whether a ticket workspace is a Git repo and whether uncommitted changes exist.
  inspectWorkspaceGit?(args: {
    shortName: string
    workspace?: ProjectWorkspace
    workspaceDir?: string
  }): Promise<{ isGitWorkspace: boolean; workspaceDir?: string; hasUncommittedChanges: boolean }>
  // Provision an isolated workspace/worktree for a branched child ticket seeded from a
  // checkpoint ref or a read-only snapshot of the parent workspace.
  branchWorkspace?(args: {
    parentShortName: string
    parentWorkspaceDir?: string
    childShortName: string
    workspace?: ProjectWorkspace
    checkpointRef?: string
  }): Promise<{ ok: true; workspaceDir?: string; isolated: boolean } | { ok: false; error: string }>
}

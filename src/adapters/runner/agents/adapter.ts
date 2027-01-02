// Agent Adapter port (implemented inside the Runner; the Hub never sees a concrete Agent).
import type {
  AssignmentRole,
  ClaudePermissionMode,
  CodexSandboxPolicy,
  DebugMcpConfig,
  FailureKind,
  Report,
  RuntimeAuthStatus,
  ThinkingLevel,
  TodoProgressItem,
  WorkerMcpServerSpec,
} from '../../../protocol/assignment.ts'

export type { RuntimeAuthStatus }

export interface AssignmentContext {
  ticketId: string
  assignmentId: string
  shortName: string
  dir: string
  prompt: string
  // JSON file holding the verbatim messages (untrusted data) for this turn.
  contextFile: string
  // Verified host directories outside `dir` for attached `@file` references.
  extraDirs?: string[]
  resumeRef?: string
  // Fork a new session from `resumeRef` (e.g. Claude Code `--resume <ref> --fork-session`).
  forkSession?: boolean
  // review: the agent reads the work and must not change it; adapters take away write tools.
  role?: AssignmentRole
  // Enforce read-only mode (plan research, reviews, etc.); adapters disable write/edit tools.
  readOnly?: boolean
  // Per-session permission mode override (Claude Code). Ignored when read-only/review is active.
  permissionMode?: ClaudePermissionMode
  // Per-session sandbox policy override (Codex). Ignored when read-only/review is active.
  sandboxPolicy?: CodexSandboxPolicy
  // Per-session reasoning effort / thinking level override.
  effort?: ThinkingLevel
  // Omit verbose thinking text, tool outputs, and input diffs (e.g. `secret` data class).
  redactVerbose?: boolean
  // Where the adapter records what it ran and what came back (§17.3).
  archive?: RunArchive
  // Verified local copies; each adapter exposes them where its agent looks (§9.3).
  skills?: InstalledSkill[]
  // Controlled read-only SuperAgent diagnostic MCP server (only mounted for debugTools roles).
  debugMcp?: DebugMcpConfig
  // Role-granted external MCP servers (from integrations.yaml).
  externalMcps?: WorkerMcpServerSpec[]
  // Optional per-project environment variables overriding global worker profile env.
  env?: Record<string, string>
}

export function isReadOnlyContext(ctx: Pick<AssignmentContext, 'role' | 'readOnly'>): boolean {
  return ctx.readOnly === true || ctx.role === 'review'
}

export interface InstalledSkill {
  name: string
  version: string
  // Directory holding SKILL.md and the rest of the bundle. Read-only: shared across runs.
  dir: string
}

export interface RunArchive {
  dir?: string
  // Called once per agent process. Env values are never passed, only names.
  process(info: {
    purpose: 'work' | 'repair'
    argv: string[]
    cwd: string
    envNames: string[]
  }): void
  stdout(line: string): void
  stderr(chunk: string): void
  exit(code: number | null): void
}

export interface SessionHandle {
  ref: string
  [k: string]: unknown
}

export type AgentEvent =
  | { type: 'session'; ref: string }
  | { type: 'thinking'; text?: string }
  | { type: 'text'; text: string }
  | {
      type: 'tool'
      name: string
      callId?: string
      target?: string
      todos?: TodoProgressItem[]
      inputSummary?: string
    }
  | {
      type: 'tool_result'
      callId: string
      name?: string
      target?: string
      inputSummary?: string
      ok: boolean
      detail?: string
      output?: string
      durationMs?: number
    }
  | { type: 'todo'; todos: TodoProgressItem[] }
  // cumulative: totals for the whole session so far, not just this process (Claude Code
  // `modelUsage`, Codex `turn.completed`). Absent means per-call figures that add up across runs.
  // repair: true when emitted during a formatting-only REPAIR_PROMPT turn (excluded from maxTurns).
  // turns: optional adapter-reported turn count for this process (e.g. Claude `num_turns`).
  | {
      type: 'usage'
      inputTokens: number
      outputTokens: number
      costUsd?: number
      cumulative?: boolean
      repair?: boolean
      turns?: number
    }
  | ({ type: 'report' } & Report)
  | { type: 'turn_end' }
  // kind 'quota': the subscription or rate limit ran out; retry at retryAt (ms epoch) if known.
  | { type: 'error'; message: string; kind?: FailureKind; retryAt?: number }

export interface ProbeResult {
  ok: boolean
  version?: string
  authStatus?: RuntimeAuthStatus
  authDetail?: string
  error?: string
}

export interface AgentAdapter {
  kind: string
  // Checked at start; a failing probe keeps the Profile out of Placement (§8.3).
  probe?(env?: NodeJS.ProcessEnv): Promise<ProbeResult>
  start(ctx: AssignmentContext): Promise<SessionHandle>
  events(h: SessionHandle): AsyncIterable<AgentEvent>
  cancel(h: SessionHandle): Promise<void>
}

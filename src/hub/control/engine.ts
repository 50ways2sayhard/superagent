// Conversational control-plane backend (C1 read-only + C2 files/UI + C3 governed writes &
// L1/L2 proposal lifecycle). Every entrypoint enforces host-level guard checks via
// `authorizeControlTrigger`.
import type { IntegrationConfig, McpAccessMode } from '../../domain/integration.ts'
import { validateIntegrationConfig } from '../../config/integrations.ts'
import { expandHome } from '../../config/path.ts'
import { existsSync } from 'node:fs'
import { realpath } from 'node:fs/promises'
import { basename, isAbsolute, join, relative, resolve } from 'node:path'
import { maskProfileEnv, parseThinkingLevel, type ProfileInfo } from '../../protocol/assignment.ts'
import { validateHooks } from '../../config/hooks.ts'
import { validateLaunchConfig } from '../../config/launch.ts'
import {
  isLoopbackUrl,
  previewCommandSignature,
  type LaunchConfigFile,
  type PreviewInteractAction,
} from '../../protocol/preview.ts'
import {
  DEFAULT_HOOK_PRIORITY,
  DEFAULT_HOOK_TIMEOUT_MS,
  HOOK_RUN_STATUSES,
  sanitizeHookVars,
  type HookConfig,
  type HookEvent,
  type HookRunStatus,
  type HookScope,
  type HookVisibility,
} from '../../protocol/hooks.ts'
import { listFsEntries, readFilePreview, searchFiles } from '../shared/fs-browse.ts'
import { detectRepoRoot, isValidGitRef } from '../shared/git-diff.ts'
import {
  cleanGitDiffTargets,
  diffTargetDedupeKey,
  type GitCompareMode,
  type GitDiffScope,
  type GitDiffTarget,
} from '../../protocol/git-diff.ts'
import { listPlanArtifacts } from '../repos/plans.ts'
import { validateCronJob, type CronJob } from '../services/cron.ts'
import type { Ctx } from '../engine/context.ts'
import { journal } from '../store/journal.ts'
import {
  DEBUG_ARCHIVE_FILES,
  DEBUG_STATE_SECTIONS,
  type DebugArchiveFileName,
  type DebugStateSection,
} from '../inspect/debug.ts'
import { FEEDBACK_LABELS, type FeedbackLabel } from '../inspect/replay.ts'
import { analyzeRunArchive } from '../inspect/run-analysis.ts'
import { buildL0Brief, readTicketDelta } from '../inspect/brief.ts'
import { activeSnoozeMap } from '../services/snooze.ts'
import type { TicketFilter, TicketView } from '../inspect/views.ts'
import type { MainSessionModel } from '../session/main-session.ts'
import { paused } from '../services/pause.ts'
import {
  getPlanDetail,
  isPlanStatus,
  listPlans,
  type CreatePlanInput,
  type PlanStepInput,
  type UpdatePlanPatch,
} from '../orchestration/plans/plans.ts'
import { findProjectByRef, projectLocation, validateProjects } from '../shared/projects.ts'
import { deliverSessionNotice } from '../orchestration/notices.ts'
import {
  deleteMemory,
  dismissMemoryPromotion,
  formatMemoryScopeTag,
  listAllMemories,
  MEMORY_LONG_TARGET_SCOPES,
  MEMORY_STANDARD_KEYS,
  normalizeMemoryKey,
  promoteMemory,
  saveMemory,
  type MemoryHorizon,
  type MemoryScopeKind,
  type MemoryTrust,
} from '../services/memory.ts'
import { getMemoryById } from '../repos/memory.ts'
import { getHookRunById, listPlanTargets } from '../repos/hooks.ts'
import type { ProjectConfig, RoleConfig } from '../../config/defaults.ts'
import type { ModelCatalog } from '../../config/models.ts'
import { listRecentAssignmentsForTicket } from '../repos/assignments.ts'
import { getDeadEffectById, getDeadOutboxById, listSentOutboxForTicket } from '../repos/effects.ts'
import { maxJournalAtByTicket } from '../repos/journal.ts'
import {
  getTicketPlacementRaw,
  listClientSubscribedThreads,
  listRecentTicketInputs,
  listTicketsWithPlacement,
} from '../repos/tickets.ts'
import {
  authorizeControlTrigger,
  canAccessTicket,
  checkAllowedFilePath,
  isPathInside,
  isSensitiveFilePath,
  type ControlAuthResult,
  type ControlCaller,
} from './guard.ts'
import {
  buildPromptDiffSnippet,
  computeBaseHash,
  toProposalCard,
  type ControlActionReceipt,
  type ControlConfirmMode,
  type ControlProposalDiff,
  type ControlProposalDiffItem,
  type ControlProposalRecord,
  type ControlProposalStatus,
  type ControlProposalStore,
  type ControlRiskLevel,
  type ProposalCancelResult,
  type ProposalConfirmResult,
  type ProposalExecOutcome,
} from './proposals.ts'
import type { UiActionBroker, UiActionKind } from './ui-actions.ts'
import type { SharedHubDeps } from './hub-deps.ts'

const MAX_LIST_LIMIT = 50
const MAX_SKILL_BYTES = 16 * 1024
const MAX_PROMPT_CHARS = 4000
const MAX_SNIPPET_LINES = 200
const MAX_SNIPPET_BYTES = 16 * 1024
const VALID_NAV_SECTIONS = new Set([
  'workbench',
  'board',
  'plans',
  'projects',
  'mainSession',
  'fleet',
  'executors',
  'integrations',
  'skills',
  'cron',
  'hooks',
  'decisions',
  'observability',
  'appearance',
  'general',
])

type RequiredControlSharedKey =
  | 'getAutoArchiveDays'
  | 'listCronJobs'
  | 'listSkills'
  | 'readSkillFile'

export interface ControlDeps
  extends
    Omit<SharedHubDeps, RequiredControlSharedKey>,
    Required<Pick<SharedHubDeps, RequiredControlSharedKey>> {
  getMainSessionModel(): MainSessionModel | null
  uiActions?: UiActionBroker
  proposals?: ControlProposalStore
}

export interface ControlEngine {
  authorize(
    triggerId: string | undefined,
    opts?: { requireAdmin?: boolean; allowSettled?: boolean },
  ): ControlAuthResult
  listProposals(opts?: {
    status?: ControlProposalStatus
    actor?: string
    limit?: number
  }): ControlProposalRecord[]
  confirmProposal(
    proposalId: string,
    by: { login: string; admin: boolean },
    via?: 'gui' | 'conversational_control',
  ): Promise<ProposalConfirmResult>
  cancelProposal(
    proposalId: string,
    by: { login: string; admin: boolean },
    via?: 'gui' | 'conversational_control',
  ): ProposalCancelResult
  proposals(
    triggerId: string,
    args: { action: 'list_pending' | 'confirm' | 'cancel'; proposalId?: string },
  ): Promise<Record<string, unknown>>
  projects(
    triggerId: string,
    args: {
      action: 'list' | 'get' | 'upsert' | 'rename' | 'delete'
      name?: string
      from?: string
      to?: string
      kind?: 'local' | 'git'
      path?: string
      gitUrl?: string
      branch?: string
      isolation?: 'worktree' | 'direct'
      baseBranch?: string
      ownerRole?: string
      description?: string
    },
  ): Record<string, unknown>
  roles(
    triggerId: string,
    args: {
      action: 'list' | 'get' | 'upsert' | 'rename' | 'delete'
      name?: string
      from?: string
      to?: string
      avatar?: string
      prompt?: string
      model?: string
      provider?: string
      modelId?: string
      thinkingLevel?: string
      workers?: string[]
      skills?: string[]
      collaboration?: 'solo' | 'delegate' | 'review'
      maxRework?: number
      leadFirstAnswer?: boolean
      maxLeadAnswers?: number
      debugTools?: boolean
      force?: boolean
    },
  ): Record<string, unknown>
  executors(
    triggerId: string,
    args: {
      action: 'list' | 'probe' | 'upsert' | 'delete'
      id?: string
      agent?: string
      providerName?: string
      providerKind?: string
      satisfies?: string[]
      capabilities?: string[]
      model?: string
      effort?: string
      bin?: string
      args?: string[]
      piProvider?: string
    },
  ): Promise<Record<string, unknown>>
  settings(
    triggerId: string,
    args: {
      action:
        | 'get'
        | 'list_models'
        | 'list_skills'
        | 'read_skill'
        | 'set_main_model'
        | 'set_auto_archive'
        | 'pause'
        | 'resume'
        | 'reload_skills'
        | 'set_confirm_mode'
      skillName?: string
      relPath?: string
      model?: string
      provider?: string
      modelId?: string
      thinkingLevel?: string
      autoArchiveDays?: number
      reason?: string
      mode?: ControlConfirmMode
    },
  ): Promise<Record<string, unknown>>
  cron(
    triggerId: string,
    args: {
      action: 'list' | 'upsert' | 'delete' | 'run_now'
      job?: string
      renameFrom?: string
      enabled?: boolean
      prompt?: string
      role?: string
      project?: string
      ticketMode?: 'per_run' | 'long_lived'
      at?: string[]
      everyMs?: number
      weekdays?: number[]
      timezone?: string
      cron?: string
    },
  ): Record<string, unknown>
  hooks(
    triggerId: string,
    args: {
      action: 'list' | 'upsert' | 'delete' | 'runs' | 'run_log' | 'retry'
      id?: string
      renameFrom?: string
      name?: string
      enabled?: boolean
      scope?: HookScope
      project?: string
      projectId?: string
      on?: HookEvent[]
      priority?: number
      command?: string
      cwd?: string
      timeoutMs?: number
      visibility?: HookVisibility
      vars?: Record<string, string>
      runId?: string
      planId?: number
      hookId?: string
      status?: HookRunStatus
      tailBytes?: number
      limit?: number
    },
  ): Promise<Record<string, unknown>>
  integrations(
    triggerId: string,
    args: {
      action: 'list' | 'get' | 'test' | 'upsert' | 'delete' | 'grant_access'
      id?: string
      kind?: 'mcp' | 'plugin'
      name?: string
      enabled?: boolean
      accessMode?: McpAccessMode
      grantToRole?: string
      reason?: string
      transport?: 'stdio' | 'http'
      command?: string
      args?: string[]
      url?: string
      allowedTools?: string[]
      blockedTools?: string[]
    },
  ): Promise<Record<string, unknown>>
  tickets(
    triggerId: string,
    args: {
      action: 'search' | 'get' | 'diagnostics' | 'control' | 'feedback'
      ticketId?: string
      ref?: string
      op?: 'stop' | 'retry' | 'close' | 'reopen' | 'archive' | 'unarchive' | 'start' | 'set_deps'
      reason?: string
      dependsOn?: string[]
      label?: FeedbackLabel
      note?: string
      query?: string
      phaseGroup?: 'needs_person' | 'working' | 'ended' | 'archived' | 'all'
      project?: string
      role?: string
      planId?: number
      sinceMs?: number
      untilMs?: number
      limit?: number
    },
  ): Promise<Record<string, unknown>>
  status(
    triggerId: string,
    args: {
      action: 'overview' | 'usage' | 'context' | 'resolve_health'
      ticketId?: string
      target?: string
      project?: string
      healthKind?: 'effect' | 'outbox'
      itemId?: number
      resolution?: 'retry' | 'dismiss'
    },
  ): Promise<Record<string, unknown>>
  brief(triggerId: string): Record<string, unknown>
  delta(
    triggerId: string,
    args: { ticketId: string; sinceSeq?: number; limit?: number },
  ): Record<string, unknown>
  plans(
    triggerId: string,
    args: {
      action: 'list' | 'get' | 'create' | 'update' | 'transition' | 'export'
      planRef?: string
      title?: string
      slug?: string
      summary?: string
      bodyMarkdown?: string
      project?: string
      steps?: PlanStepInput[]
      syncToProjectFile?: boolean
      op?: 'accept' | 'cancel' | 'archive' | 'unarchive' | 'delete'
      stopRunningTickets?: boolean
      reason?: string
      writeToProject?: boolean
      status?: string
      query?: string
      includeArchived?: boolean
      limit?: number
    },
  ): Record<string, unknown>
  files(
    triggerId: string,
    args: {
      action: 'search' | 'list_dir' | 'read_snippet'
      query?: string
      project?: string
      path?: string
      showHidden?: boolean
      startLine?: number
      endLine?: number
      limit?: number
    },
  ): Promise<Record<string, unknown>>
  ui(
    triggerId: string,
    args: {
      action:
        | 'open_file'
        | 'open_directory'
        | 'open_diff'
        | 'open_terminal'
        | 'open_preview'
        | 'open_ticket'
        | 'open_plan'
        | 'navigate'
        | 'update_prefs'
      path?: string
      project?: string
      startLine?: number
      endLine?: number
      cwd?: string
      runCommand?: string
      url?: string
      server?: string
      scope?: GitDiffScope
      sourceRef?: string
      targetRef?: string
      compareMode?: GitCompareMode
      label?: string
      prUrl?: string
      targets?: GitDiffTarget[]
      ticketId?: string
      openInspector?: boolean
      inspectorTab?: 'tasks' | 'artifacts' | 'roles' | 'context'
      planRef?: string
      section?: string
      projectScope?: string
      prefs?: Record<string, unknown>
    },
  ): Promise<Record<string, unknown>>
  preview(
    triggerId: string,
    args: {
      action:
        | 'status'
        | 'detect'
        | 'save_config'
        | 'start'
        | 'stop'
        | 'restart'
        | 'logs'
        | 'set_auto_verify'
        | 'screenshot'
        | 'console_logs'
        | 'interact'
      project?: string
      workspaceRoot?: string
      server?: string
      url?: string
      config?: LaunchConfigFile
      autoVerify?: boolean
      afterSeq?: number
      limit?: number
      viewportWidth?: number
      viewportHeight?: number
      interactAction?: PreviewInteractAction
      selector?: string
      value?: string
      expression?: string
    },
  ): Promise<Record<string, unknown>>
  memories(
    triggerId: string,
    args: {
      action: 'list' | 'read' | 'save' | 'delete' | 'promote' | 'dismiss_promotion'
      id?: number
      horizon?: MemoryHorizon
      scopeKind?: MemoryScopeKind
      scopeId?: string
      trust?: MemoryTrust
      key?: string
      abstract?: string
      content?: string
      keyPrefix?: string
      query?: string
      includeArchived?: boolean
      pendingPromotionOnly?: boolean
      limit?: number
    },
  ): Record<string, unknown>
  debug(
    triggerId: string,
    args: {
      action:
        | 'doctor'
        | 'journal'
        | 'triggers'
        | 'queues'
        | 'ticket'
        | 'assignment'
        | 'archive'
        | 'state'
        | 'bundle'
      kind?: string
      kindPrefix?: string
      ticketId?: string
      triggerId?: string
      assignmentId?: string
      disposition?: string
      source?: string
      threadId?: string
      queue?: 'effect' | 'outbox' | 'all'
      state?: 'pending' | 'retrying' | 'dead' | 'all'
      file?: DebugArchiveFileName
      tailLines?: number
      offset?: number
      limitBytes?: number
      section?: DebugStateSection
      status?: string
      scope?: 'hub' | 'ticket' | 'plan'
      ref?: string
      format?: 'json' | 'markdown'
      sinceMs?: number
      untilMs?: number
      afterSeq?: number
      limit?: number
      activityLimit?: number
      reportLimit?: number
      inputLimit?: number
    },
  ): Promise<Record<string, unknown>>
}

function stripAt(raw?: string): string | undefined {
  const s = raw?.trim()
  if (!s) return undefined
  return s.startsWith('@') ? s.slice(1).trim() || undefined : s
}

function stripPlanRef(raw?: string): string | undefined {
  const s = raw?.trim()
  if (!s) return undefined
  if (s.toLowerCase().startsWith('@plan:')) return s.slice(6).trim() || undefined
  return s.startsWith('@') ? s.slice(1).trim() || undefined : s
}

function clamp(n: number | undefined, fallback: number, min: number, max: number): number {
  if (typeof n !== 'number' || !Number.isFinite(n)) return fallback
  return Math.max(min, Math.min(max, Math.round(n)))
}

function allowedFileRootsFor(
  c: Ctx,
  caller: Pick<ControlCaller, 'login' | 'admin'>,
  visibleTickets: TicketView[],
): string[] {
  const roots = new Set<string>()
  for (const p of c.projects) {
    if (p.kind === 'local' && p.path?.trim()) {
      roots.add(resolve(expandHome(p.path.trim())))
    }
  }
  const scratchRoot = c.executor.scratchRoot?.trim()
    ? resolve(expandHome(c.executor.scratchRoot.trim()))
    : undefined
  if (scratchRoot) {
    if (caller.admin) {
      roots.add(scratchRoot)
    } else {
      for (const t of visibleTickets) {
        if (!t.project) {
          roots.add(join(scratchRoot, t.shortName))
        }
      }
    }
  }
  return [...roots]
}

async function resolveAllowedRealRoots(roots: string[]): Promise<string[]> {
  const out: string[] = []
  for (const root of roots) {
    if (!root?.trim()) continue
    const resolved = resolve(root)
    try {
      out.push(await realpath(resolved))
    } catch {
      out.push(resolved)
    }
  }
  return out
}

function matchRootForPath(candidate: string, roots: string[]): string | undefined {
  let best: string | undefined
  for (const root of roots) {
    if (isPathInside(candidate, root) && (!best || root.length > best.length)) {
      best = root
    }
  }
  return best
}

function resolveProjectNameForPath(c: Ctx, realPath: string): string | undefined {
  let bestName: string | undefined
  let bestLen = -1
  for (const p of c.projects) {
    if (p.kind !== 'local' || !p.path?.trim()) continue
    const root = resolve(expandHome(p.path.trim()))
    if (isPathInside(realPath, root) && root.length > bestLen) {
      bestName = p.name
      bestLen = root.length
    }
  }
  return bestName
}

function resolveCandidateFilePath(c: Ctx, rawPath: string, projectHint?: string): string {
  const cleaned = rawPath.trim().replace(/^@file:/i, '')
  const expanded = expandHome(cleaned.trim())
  if (isAbsolute(expanded)) return resolve(expanded)
  const projName = stripAt(projectHint)
  if (projName) {
    const proj = findProjectByRef(c.projects, { id: projName, name: projName })
    if (proj?.kind === 'local' && proj.path?.trim()) {
      return resolve(expandHome(proj.path.trim()), expanded)
    }
  }
  for (const p of c.projects) {
    if (p.kind !== 'local' || !p.path?.trim()) continue
    const candidate = resolve(expandHome(p.path.trim()), expanded)
    if (existsSync(candidate)) return candidate
  }
  return resolve(expanded)
}

function compactText(raw: string | null | undefined, maxLen: number): string | undefined {
  if (typeof raw !== 'string') return undefined
  const clean = raw.replace(/\s+/g, ' ').trim()
  if (!clean) return undefined
  return clean.length > maxLen ? `${clean.slice(0, maxLen - 1).trimEnd()}…` : clean
}

const LIVE_PHASES_FILTER =
  'working,working/queued,idle,person/review,person/blocked,person/failed,person/answer'
const WORKING_PHASES_FILTER = 'working,working/queued'
const NEEDS_PERSON_PHASES_FILTER = 'person/review,person/blocked,person/failed,person/answer'

function phaseFilterForGroup(
  group: 'needs_person' | 'working' | 'ended' | 'archived' | 'all',
): string | undefined {
  if (group === 'needs_person') return NEEDS_PERSON_PHASES_FILTER
  if (group === 'working') return 'working,working/queued,idle'
  if (group === 'ended') return 'ended'
  if (group === 'archived') return 'archived'
  return undefined
}

function isTicketActive(t: TicketView): boolean {
  return t.phase !== 'ended' && t.phase !== 'archived'
}

function matchesPhaseGroup(
  t: TicketView,
  group: 'needs_person' | 'working' | 'ended' | 'archived' | 'all',
): boolean {
  if (group === 'all') return true
  if (group === 'needs_person') return t.phase.startsWith('person/')
  if (group === 'working')
    return t.phase === 'working' || t.phase === 'working/queued' || t.phase === 'idle'
  if (group === 'ended') return t.phase === 'ended'
  if (group === 'archived') return t.phase === 'archived'
  return true
}

function ticketLastActiveMap(c: Ctx, tickets: readonly TicketView[]): Map<string, number> {
  const maxJournalAt = maxJournalAtByTicket(
    c.db,
    tickets.map((t) => t.id),
  )
  const out = new Map<string, number>()
  for (const t of tickets) {
    out.set(t.id, maxJournalAt.get(t.id) ?? t.createdAt ?? 0)
  }
  return out
}

function summarizeTicket(t: TicketView, lastActiveAt?: number) {
  return {
    id: t.id,
    title: t.title ?? t.shortName,
    shortName: t.shortName,
    phase: t.phase,
    ...(t.project ? { project: t.project } : {}),
    ...(t.scope && t.scope !== t.project ? { scope: t.scope } : {}),
    ...(t.role ? { role: t.role } : {}),
    ...(t.planId !== undefined ? { planId: t.planId } : {}),
    ...(t.statusReason ? { statusReason: t.statusReason } : {}),
    ...(t.statusDetail ? { statusDetail: compactText(t.statusDetail, 200) } : {}),
    ...(t.usageSummary ? { usageSummary: t.usageSummary } : {}),
    ...(t.follows.length ? { follows: t.follows } : {}),
    ...(t.ended ? { ended: t.ended } : {}),
    ...(t.archived ? { archived: t.archived } : {}),
    ...(lastActiveAt ? { lastActiveAt } : {}),
  }
}

function resolveModelRef(
  catalog: ModelCatalog | undefined,
  raw: { model?: string; provider?: string; modelId?: string },
): { ok: true; provider: string; modelId: string } | { ok: false; error: string } {
  let provider = raw.provider?.trim() ?? ''
  let modelId = raw.modelId?.trim() ?? ''
  const combined = raw.model?.trim() ?? ''
  if (combined) {
    const slash = combined.indexOf('/')
    if (slash > 0 && slash < combined.length - 1) {
      provider = combined.slice(0, slash).trim()
      modelId = combined.slice(slash + 1).trim()
    } else if (!modelId) {
      modelId = combined
    }
  }
  if (!provider && modelId && catalog?.providers.length) {
    const exactMatches: { provider: string; modelId: string }[] = []
    const fuzzyMatches: { provider: string; modelId: string }[] = []
    const needle = modelId.toLowerCase()
    for (const p of catalog.providers) {
      for (const m of p.models) {
        if (m.id === modelId || m.id.toLowerCase() === needle) {
          exactMatches.push({ provider: p.id, modelId: m.id })
        } else if (m.id.toLowerCase().includes(needle) || m.name.toLowerCase().includes(needle)) {
          fuzzyMatches.push({ provider: p.id, modelId: m.id })
        }
      }
    }
    if (exactMatches.length === 1) {
      return { ok: true, provider: exactMatches[0].provider, modelId: exactMatches[0].modelId }
    }
    if (exactMatches.length > 1) {
      return {
        ok: false,
        error: `ambiguous model "${modelId}"; specify provider/modelId (${exactMatches.map((m) => `${m.provider}/${m.modelId}`).join(', ')})`,
      }
    }
    if (fuzzyMatches.length === 1) {
      return { ok: true, provider: fuzzyMatches[0].provider, modelId: fuzzyMatches[0].modelId }
    }
    if (fuzzyMatches.length > 1) {
      return {
        ok: false,
        error: `multiple models match "${modelId}": ${fuzzyMatches
          .slice(0, 6)
          .map((m) => `${m.provider}/${m.modelId}`)
          .join(', ')}`,
      }
    }
  }
  if (!provider || !modelId) {
    return {
      ok: false,
      error: 'model must specify provider and modelId (e.g. "anthropic/claude-sonnet-4-5")',
    }
  }
  if (catalog?.providers.length) {
    const prov = catalog.providers.find((p) => p.id === provider)
    if (!prov || !prov.models.some((m) => m.id === modelId)) {
      return {
        ok: false,
        error: `unknown model ${provider}/${modelId}; call sa_settings(list_models) to view available models`,
      }
    }
  }
  return { ok: true, provider, modelId }
}

function inferProviderKind(
  providerName: string,
  catalog: ModelCatalog | undefined,
  profiles: ProfileInfo[] | undefined,
): string {
  const catProv = catalog?.providers.find((p) => p.id === providerName)
  if (catProv) return catProv.local ? 'local' : 'approved_saas'
  const profMatch = profiles?.find((p) => p.provider.name === providerName)
  return profMatch?.provider.kind ?? 'approved_saas'
}

export function createControlEngine(c: Ctx, deps: ControlDeps): ControlEngine {
  const authorize: ControlEngine['authorize'] = (triggerId, opts) =>
    authorizeControlTrigger(c.db, triggerId, opts)

  const listVisibleTickets = (
    caller: Pick<ControlCaller, 'login' | 'admin'>,
    opts?: Omit<TicketFilter, 'initiator'>,
  ): TicketView[] => {
    if (caller.admin) {
      return deps.inspect.tickets(opts)
    }
    const login = caller.login.trim()
    if (!login) return []
    return deps.inspect.tickets({ ...opts, initiator: login })
  }

  const currentDomainHash = (domain: string, payload?: Record<string, unknown>): string | null => {
    if (domain === 'projects') return computeBaseHash(c.projects)
    if (domain === 'roles') return computeBaseHash(c.roles)
    if (domain === 'executors') return computeBaseHash(c.executor.profiles ?? [])
    if (domain === 'cron') {
      return computeBaseHash(
        deps
          .listCronJobs()
          .map(
            ({ nextRuns: _n, lastRunAt: _l, lastTicketId: _lt, lastTicketPhase: _lp, ...rest }) =>
              rest,
          ),
      )
    }
    if (domain === 'hooks') {
      return computeBaseHash(deps.listHooks ? deps.listHooks() : (c.lifecycleHooks ?? []))
    }
    if (domain === 'integrations') {
      return computeBaseHash(
        (c.integrations?.list() ?? []).map((i) => ({
          id: i.id,
          enabled: i.enabled,
          settings: i.settings,
        })),
      )
    }
    if (domain === 'plans' && payload?.planRef !== undefined) {
      const detail = getPlanDetail(c, payload.planRef as number | string)
      return detail
        ? computeBaseHash({ id: detail.id, status: detail.status, version: detail.version })
        : 'missing'
    }
    if (domain === 'settings') {
      return computeBaseHash({
        mainSessionModel: deps.getMainSessionModel(),
        autoArchiveDays: deps.getAutoArchiveDays(),
        paused: Boolean(paused(c.db)),
        confirmMode: deps.proposals?.getConfirmMode() ?? 'tiered',
      })
    }
    return null
  }

  const recordDirectAudit = (
    triggerId: string,
    by: string,
    receipt: ControlActionReceipt,
    extra?: Record<string, unknown>,
  ) => {
    journal(
      c,
      'control.action_applied',
      { triggerId },
      {
        by,
        via: 'conversational_control',
        domain: receipt.domain,
        action: receipt.action,
        ...(receipt.target ? { target: receipt.target } : {}),
        ...(extra ?? {}),
      },
    )
    deps.proposals?.recordReceipt(triggerId, receipt)
  }

  type TicketControlOp =
    | 'stop'
    | 'retry'
    | 'close'
    | 'reopen'
    | 'archive'
    | 'unarchive'
    | 'start'
    | 'set_deps'

  const unsupportedTicketOp = (op: TicketControlOp): ProposalExecOutcome => ({
    ok: false,
    status: 501,
    code: 'UNSUPPORTED',
    error: `${op} is not supported`,
  })

  const ticketReceipt = (
    action: TicketControlOp,
    ticketId: string,
    summary: string,
    proposalId?: string,
  ): ControlActionReceipt => ({
    domain: 'tickets',
    action,
    target: ticketId,
    summary,
    ...(proposalId ? { proposalId } : {}),
  })

  const mapTicketStatusOutcome = <S extends string>(
    ticketId: string,
    op: 'stop' | 'retry' | 'close' | 'reopen' | 'archive' | 'unarchive',
    status: S,
    conflicts: Partial<Record<S, string>>,
    summary: string,
    proposalId?: string,
  ): ProposalExecOutcome => {
    if (status === 'not_found')
      return { ok: false, status: 404, code: 'NOT_FOUND', error: `ticket not found: ${ticketId}` }
    if (status === 'forbidden')
      return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
    const conflictError = Object.hasOwn(conflicts, status) ? conflicts[status] : undefined
    if (conflictError) return { ok: false, status: 409, code: 'CONFLICT', error: conflictError }
    return {
      ok: true,
      result: { ticketId, op, status },
      receipt: ticketReceipt(op, ticketId, summary, proposalId),
    }
  }

  const executeTicketControl = (
    ticketId: string,
    op: TicketControlOp,
    by: { login: string; admin: boolean },
    opts: { reason?: string; dependsOn?: string[]; triggerId: string; proposalId?: string },
  ): ProposalExecOutcome => {
    if (op === 'stop') {
      if (!deps.stopTicket) return unsupportedTicketOp(op)
      return mapTicketStatusOutcome(
        ticketId,
        op,
        deps.stopTicket(ticketId, by, opts.reason),
        { ended: 'ticket has already ended' },
        `已停止工单 ${ticketId}`,
        opts.proposalId,
      )
    }
    if (op === 'retry') {
      if (!deps.retryTicket) return unsupportedTicketOp(op)
      return mapTicketStatusOutcome(
        ticketId,
        op,
        deps.retryTicket(ticketId, by),
        { ended: 'ticket has already ended', busy: 'ticket is already running' },
        `已重试工单 ${ticketId}`,
        opts.proposalId,
      )
    }
    if (op === 'close') {
      if (!deps.closeTicket) return unsupportedTicketOp(op)
      return mapTicketStatusOutcome(
        ticketId,
        op,
        deps.closeTicket(ticketId, by, opts.reason),
        { ended: 'ticket has already ended' },
        `已关闭工单 ${ticketId}`,
        opts.proposalId,
      )
    }
    if (op === 'reopen') {
      if (!deps.reopenTicket) return unsupportedTicketOp(op)
      const thread = listClientSubscribedThreads(c.db, ticketId)[0] ?? `gui:${opts.triggerId}`
      return mapTicketStatusOutcome(
        ticketId,
        op,
        deps.reopenTicket(ticketId, by, thread),
        { open: 'ticket is already open' },
        `已重开工单 ${ticketId}`,
        opts.proposalId,
      )
    }
    if (op === 'archive') {
      if (!deps.archiveTicket) return unsupportedTicketOp(op)
      return mapTicketStatusOutcome(
        ticketId,
        op,
        deps.archiveTicket(ticketId, by, opts.reason),
        {
          already_archived: 'ticket is already archived',
          in_progress: 'cannot archive an in-progress ticket',
        },
        `已归档工单 ${ticketId}`,
        opts.proposalId,
      )
    }
    if (op === 'unarchive') {
      if (!deps.unarchiveTicket) return unsupportedTicketOp(op)
      return mapTicketStatusOutcome(
        ticketId,
        op,
        deps.unarchiveTicket(ticketId, by),
        { not_archived: 'ticket is not archived' },
        `已取消归档工单 ${ticketId}`,
        opts.proposalId,
      )
    }
    if (op === 'start') {
      if (!deps.startTicket) return unsupportedTicketOp(op)
      const r = deps.startTicket(ticketId, by)
      if (!r.ok)
        return {
          ok: false,
          status: r.status,
          code: r.status === 403 ? 'FORBIDDEN' : 'CONFLICT',
          error: r.error,
        }
      return {
        ok: true,
        result: { ticketId, op, started: r.started },
        receipt: ticketReceipt(op, ticketId, `已启动 Backlog 工单 ${ticketId}`, opts.proposalId),
      }
    }
    // set_deps
    if (!deps.setTicketDeps) return unsupportedTicketOp(op)
    const dependsOn = opts.dependsOn ?? []
    const r = deps.setTicketDeps(ticketId, dependsOn, by)
    if (!r.ok)
      return {
        ok: false,
        status: r.status,
        code: r.status === 403 ? 'FORBIDDEN' : 'INVALID_INPUT',
        error: r.error,
      }
    return {
      ok: true,
      result: { ticketId, op, unlocked: r.unlocked, dependsOn },
      receipt: ticketReceipt(op, ticketId, `已更新工单 ${ticketId} 依赖关系`, opts.proposalId),
    }
  }

  const executeProposalRecord = async (
    prop: ControlProposalRecord,
    actor: { login: string; admin: boolean },
  ): Promise<ProposalExecOutcome> => {
    const by = actor.login
    const p = prop.payload
    try {
      if (prop.domain === 'projects') {
        if (!deps.setProjects)
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'project editing is not enabled',
          }
        if (prop.action === 'upsert') {
          const { env: _ignoredEnv, ...rawEntry } = p.project as ProjectConfig
          const current = c.projects
          const idx = rawEntry.id
            ? current.findIndex((x) => x.id === rawEntry.id)
            : current.findIndex((x) => x.name === rawEntry.name)
          const existing = idx >= 0 ? current[idx] : undefined
          const entry: ProjectConfig =
            existing?.env && Object.keys(existing.env).length > 0
              ? { ...rawEntry, env: { ...existing.env } }
              : rawEntry
          const next =
            idx >= 0 ? current.map((x, i) => (i === idx ? entry : x)) : [...current, entry]
          const updated = deps.setProjects(by, next)
          const saved = updated.find((x) => x.name === entry.name) ?? entry
          const receipt: ControlActionReceipt = {
            domain: 'projects',
            action: 'upsert',
            target: saved.name,
            summary: idx >= 0 ? `已更新项目 ${saved.name}` : `已新增项目 ${saved.name}`,
            proposalId: prop.id,
            navSection: 'projects',
          }
          const maskedSaved = saved.env ? { ...saved, env: maskProfileEnv(saved.env) } : saved
          return { ok: true, result: { project: maskedSaved }, receipt }
        }
        if (prop.action === 'rename') {
          const from = String(p.from ?? '')
          const to = String(p.to ?? '')
          const idx = c.projects.findIndex((x) => x.name === from)
          if (idx < 0)
            return {
              ok: false,
              status: 404,
              code: 'NOT_FOUND',
              error: `project not found: ${from}`,
            }
          const next = c.projects.map((x, i) => (i === idx ? { ...x, name: to } : x))
          const updated = deps.setProjects(by, next, { renamed: { from, to } })
          const receipt: ControlActionReceipt = {
            domain: 'projects',
            action: 'rename',
            target: to,
            summary: `已重命名项目 ${from} → ${to}`,
            proposalId: prop.id,
            navSection: 'projects',
          }
          const maskedUpdated = updated.map((x) =>
            x.env ? { ...x, env: maskProfileEnv(x.env) } : x,
          )
          return { ok: true, result: { projects: maskedUpdated }, receipt }
        }
        if (prop.action === 'delete') {
          const name = String(p.name ?? '')
          if (!c.projects.some((x) => x.name === name)) {
            return {
              ok: false,
              status: 404,
              code: 'NOT_FOUND',
              error: `project not found: ${name}`,
            }
          }
          const next = c.projects.filter((x) => x.name !== name)
          deps.setProjects(by, next)
          const receipt: ControlActionReceipt = {
            domain: 'projects',
            action: 'delete',
            target: name,
            summary: `已删除项目 ${name}`,
            proposalId: prop.id,
            navSection: 'projects',
          }
          return { ok: true, result: { deleted: name }, receipt }
        }
      }

      if (prop.domain === 'roles') {
        if (!deps.setRoles)
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'role editing is not enabled',
          }
        if (prop.action === 'upsert') {
          const entry = p.role as RoleConfig
          const idx = c.roles.findIndex((r) => r.name === entry.name)
          const next =
            idx >= 0 ? c.roles.map((r, i) => (i === idx ? entry : r)) : [...c.roles, entry]
          const updated = deps.setRoles(by, next)
          const saved = updated.find((r) => r.name === entry.name) ?? entry
          const receipt: ControlActionReceipt = {
            domain: 'roles',
            action: 'upsert',
            target: saved.name,
            summary: idx >= 0 ? `已更新角色 @${saved.name}` : `已新增角色 @${saved.name}`,
            proposalId: prop.id,
            navSection: 'fleet',
          }
          return { ok: true, result: { role: saved }, receipt }
        }
        if (prop.action === 'rename') {
          const from = String(p.from ?? '')
          const to = String(p.to ?? '')
          const idx = c.roles.findIndex((r) => r.name === from)
          if (idx < 0)
            return { ok: false, status: 404, code: 'NOT_FOUND', error: `role not found: ${from}` }
          const next = c.roles.map((r, i) => (i === idx ? { ...r, name: to } : r))
          deps.setRoles(by, next, { renamed: { from, to } })
          const receipt: ControlActionReceipt = {
            domain: 'roles',
            action: 'rename',
            target: to,
            summary: `已重命名角色 @${from} → @${to}`,
            proposalId: prop.id,
            navSection: 'fleet',
          }
          return { ok: true, result: { from, to }, receipt }
        }
        if (prop.action === 'delete') {
          const name = String(p.name ?? '')
          if (!c.roles.some((r) => r.name === name)) {
            return { ok: false, status: 404, code: 'NOT_FOUND', error: `role not found: ${name}` }
          }
          const next = c.roles.filter((r) => r.name !== name)
          let clearedOwners: string[] = []
          deps.setRoles(by, next, {
            force: p.force === true,
            onClearedProjectOwners: (names) => {
              clearedOwners = names
            },
          })
          const receipt: ControlActionReceipt = {
            domain: 'roles',
            action: 'delete',
            target: name,
            summary: `已删除角色 @${name}`,
            proposalId: prop.id,
            navSection: 'fleet',
          }
          return {
            ok: true,
            result: {
              deleted: name,
              ...(clearedOwners.length ? { clearedProjectOwners: clearedOwners } : {}),
            },
            receipt,
          }
        }
      }

      if (prop.domain === 'executors') {
        if (!deps.setProfiles)
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'profile editing is not enabled',
          }
        const current = c.executor.profiles ?? []
        if (prop.action === 'upsert') {
          const entry = p.profile as ProfileInfo
          const idx = current.findIndex((x) => x.id === entry.id)
          const existing = idx >= 0 ? current[idx] : undefined
          const mergedEntry: ProfileInfo =
            entry.env === undefined && existing?.env
              ? { ...entry, env: { ...existing.env } }
              : entry
          const next =
            idx >= 0
              ? current.map((x, i) => (i === idx ? mergedEntry : x))
              : [...current, mergedEntry]
          const updated = deps.setProfiles(by, next)
          const saved = updated.find((x) => x.id === mergedEntry.id) ?? mergedEntry
          const maskedSaved = saved.env ? { ...saved, env: maskProfileEnv(saved.env) } : saved
          const receipt: ControlActionReceipt = {
            domain: 'executors',
            action: 'upsert',
            target: saved.id,
            summary: idx >= 0 ? `已更新执行器 ${saved.id}` : `已新增执行器 ${saved.id}`,
            proposalId: prop.id,
            navSection: 'executors',
          }
          return { ok: true, result: { profile: maskedSaved }, receipt }
        }
        if (prop.action === 'delete') {
          const id = String(p.id ?? '')
          if (!current.some((x) => x.id === id)) {
            return { ok: false, status: 404, code: 'NOT_FOUND', error: `profile not found: ${id}` }
          }
          const next = current.filter((x) => x.id !== id)
          deps.setProfiles(by, next)
          const receipt: ControlActionReceipt = {
            domain: 'executors',
            action: 'delete',
            target: id,
            summary: `已删除执行器 ${id}`,
            proposalId: prop.id,
            navSection: 'executors',
          }
          return { ok: true, result: { deleted: id }, receipt }
        }
      }

      if (prop.domain === 'settings') {
        if (prop.action === 'set_main_model') {
          if (!deps.setMainSessionModel) {
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'main session model switching is not enabled',
            }
          }
          const model = p.model as MainSessionModel
          const updated = await deps.setMainSessionModel(by, model)
          const receipt: ControlActionReceipt = {
            domain: 'settings',
            action: 'set_main_model',
            target: `${updated.provider}/${updated.modelId}`,
            summary: `已切换主会话模型为 ${updated.provider}/${updated.modelId}`,
            proposalId: prop.id,
            navSection: 'mainSession',
          }
          return { ok: true, result: { mainSessionModel: updated }, receipt }
        }
        if (prop.action === 'set_auto_archive') {
          if (!deps.setAutoArchiveDays) {
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'settings editing is not enabled',
            }
          }
          const days = deps.setAutoArchiveDays(by, Number(p.autoArchiveDays))
          const receipt: ControlActionReceipt = {
            domain: 'settings',
            action: 'set_auto_archive',
            summary: days === 0 ? '已关闭自动归档' : `已设置自动归档周期为 ${days} 天`,
            proposalId: prop.id,
            navSection: 'general',
          }
          return { ok: true, result: { autoArchiveDays: days }, receipt }
        }
        if (prop.action === 'pause' || prop.action === 'resume') {
          if (!deps.setPaused) {
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'pause control is not enabled',
            }
          }
          const on = prop.action === 'pause'
          const reason =
            typeof p.reason === 'string' && p.reason.trim() ? p.reason.trim() : undefined
          deps.setPaused(by, on, reason)
          const receipt: ControlActionReceipt = {
            domain: 'settings',
            action: prop.action,
            summary: on ? `已暂停 Hub 派发${reason ? `（${reason}）` : ''}` : '已恢复 Hub 派发',
            proposalId: prop.id,
            navSection: 'observability',
          }
          return { ok: true, result: { paused: on, ...(reason ? { reason } : {}) }, receipt }
        }
        if (prop.action === 'reload_skills') {
          if (!deps.reloadSkills) {
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'skill reloading is not enabled',
            }
          }
          const skills = await deps.reloadSkills(by)
          const receipt: ControlActionReceipt = {
            domain: 'settings',
            action: 'reload_skills',
            summary: `已热重载本地技能（共 ${skills.length} 项）`,
            proposalId: prop.id,
            navSection: 'skills',
          }
          return { ok: true, result: { count: skills.length }, receipt }
        }
        if (prop.action === 'set_confirm_mode') {
          if (!deps.proposals)
            return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'proposals unavailable' }
          const mode: ControlConfirmMode = p.mode === 'strict' ? 'strict' : 'tiered'
          const saved = deps.proposals.setConfirmMode(by, mode, {
            triggerId: prop.triggerId,
            proposalId: prop.id,
            via: 'conversational_control',
          })
          const receipt: ControlActionReceipt = {
            domain: 'settings',
            action: 'set_confirm_mode',
            summary: saved === 'strict' ? '已开启严格确认模式' : '已切换为分级确认模式',
            proposalId: prop.id,
            navSection: 'general',
          }
          return { ok: true, result: { controlConfirmMode: saved }, receipt }
        }
      }

      if (prop.domain === 'terminal' && prop.action === 'run_command') {
        const cwd = String(p.cwd ?? '')
        const runCommand = String(p.runCommand ?? '')
        const project =
          typeof p.project === 'string' && p.project.trim() ? p.project.trim() : undefined
        const payload: Record<string, unknown> = {
          cwd,
          ...(project ? { project } : {}),
          runCommand,
          proposalId: prop.id,
        }
        const dispatched = deps.uiActions?.dispatch({
          login: prop.actor,
          ...(prop.clientSessionId ? { clientSessionId: prop.clientSessionId } : {}),
          kind: 'open_terminal',
          label: `终端执行: ${runCommand.slice(0, 40)}`,
          payload,
        })
        const receipt: ControlActionReceipt = {
          domain: 'terminal',
          action: 'run_command',
          target: project ?? basename(cwd),
          summary: `已在终端执行命令：${runCommand.slice(0, 60)}`,
          proposalId: prop.id,
        }
        return {
          ok: true,
          result: {
            delivered: dispatched?.delivered ?? 0,
            ...(dispatched?.action.actionId ? { actionId: dispatched.action.actionId } : {}),
            cwd,
            runCommand,
          },
          receipt,
        }
      }

      if (prop.domain === 'preview') {
        if (!deps.preview) {
          return {
            ok: false,
            status: 501,
            code: 'UNAVAILABLE',
            error: 'preview service unavailable',
          }
        }
        const workspaceRoot = String(p.workspaceRoot ?? '')
        const project =
          typeof p.project === 'string' && p.project.trim() ? p.project.trim() : undefined
        if (prop.action === 'save_config') {
          const validated = await validateLaunchConfig(p.config, workspaceRoot)
          if (!validated.ok) {
            return { ok: false, status: 400, code: 'INVALID_CONFIG', error: validated.error }
          }
          let snapshot: Awaited<ReturnType<typeof deps.preview.saveConfig>>
          try {
            snapshot = await deps.preview.saveConfig(workspaceRoot, validated.config, {
              approveCommands: true,
            })
          } catch (err) {
            return {
              ok: false,
              status: 400,
              code: 'INVALID_CONFIG',
              error: err instanceof Error ? err.message : String(err),
            }
          }
          const firstServer = snapshot.servers[0]
          if (firstServer) {
            deps.uiActions?.dispatch({
              login: prop.actor,
              ...(prop.clientSessionId ? { clientSessionId: prop.clientSessionId } : {}),
              kind: 'open_preview',
              label: `打开预览 ${firstServer.name}`,
              payload: {
                workspaceRoot,
                ...(project ? { project } : {}),
                url: firstServer.url,
                server: firstServer.name,
              },
            })
          }
          const receipt: ControlActionReceipt = {
            domain: 'preview',
            action: 'save_config',
            target: project ?? basename(workspaceRoot),
            summary: `已生成 .superagent/launch.json（${snapshot.servers.length} 个服务）`,
            proposalId: prop.id,
          }
          return { ok: true, result: { snapshot }, receipt }
        }
        if (prop.action === 'start') {
          const serverName = String(p.server ?? '')
          const expectedSignature =
            typeof p.expectedSignature === 'string' && p.expectedSignature
              ? p.expectedSignature
              : undefined
          const started = await deps.preview.startServer(workspaceRoot, serverName, {
            approve: true,
            ...(expectedSignature ? { expectedSignature } : {}),
          })
          if (!started.ok) {
            return {
              ok: false,
              status: started.status,
              code: started.code,
              error: started.error,
            }
          }
          deps.uiActions?.dispatch({
            login: prop.actor,
            ...(prop.clientSessionId ? { clientSessionId: prop.clientSessionId } : {}),
            kind: 'open_preview',
            label: `打开预览 ${started.server.name}`,
            payload: {
              workspaceRoot,
              ...(project ? { project } : {}),
              url: started.server.url,
              server: started.server.name,
            },
          })
          const receipt: ControlActionReceipt = {
            domain: 'preview',
            action: 'start',
            target: `${project ?? basename(workspaceRoot)} · ${started.server.name}`,
            summary: `已启动开发服务 ${started.server.name} (${started.server.url})`,
            proposalId: prop.id,
          }
          return {
            ok: true,
            result: { server: started.server, snapshot: started.snapshot },
            receipt,
          }
        }
        if (prop.action === 'restart') {
          const serverName = String(p.server ?? '')
          const expectedSignature =
            typeof p.expectedSignature === 'string' && p.expectedSignature
              ? p.expectedSignature
              : undefined
          const restarted = await deps.preview.restartServer(workspaceRoot, serverName, {
            approve: true,
            ...(expectedSignature ? { expectedSignature } : {}),
          })
          if (!restarted.ok) {
            return {
              ok: false,
              status: restarted.status,
              code: restarted.code,
              error: restarted.error,
            }
          }
          deps.uiActions?.dispatch({
            login: prop.actor,
            ...(prop.clientSessionId ? { clientSessionId: prop.clientSessionId } : {}),
            kind: 'open_preview',
            label: `打开预览 ${restarted.server.name}`,
            payload: {
              workspaceRoot,
              ...(project ? { project } : {}),
              url: restarted.server.url,
              server: restarted.server.name,
            },
          })
          const receipt: ControlActionReceipt = {
            domain: 'preview',
            action: 'restart',
            target: `${project ?? basename(workspaceRoot)} · ${restarted.server.name}`,
            summary: `已重启开发服务 ${restarted.server.name} (${restarted.server.url})`,
            proposalId: prop.id,
          }
          return {
            ok: true,
            result: { server: restarted.server, snapshot: restarted.snapshot },
            receipt,
          }
        }
      }

      if (prop.domain === 'integrations') {
        if (prop.action === 'grant_access') {
          const id = String(p.integrationId ?? p.id ?? '')
            .trim()
            .toLowerCase()
          const rawExisting = c.integrations?.getRaw?.(id)
          if (!rawExisting) {
            return {
              ok: false,
              status: 404,
              code: 'NOT_FOUND',
              error: `integration not found: ${id}`,
            }
          }
          const changes: string[] = []
          if (p.enableServer === true || p.accessMode !== undefined) {
            const nextSettings = { ...rawExisting.settings }
            if (
              rawExisting.kind === 'mcp' &&
              (p.accessMode === 'read_only' || p.accessMode === 'read_write')
            ) {
              nextSettings.accessMode = p.accessMode
              changes.push(`accessMode=${p.accessMode}`)
            }
            const nextCfg: IntegrationConfig = {
              ...rawExisting,
              enabled: p.enableServer === true ? true : rawExisting.enabled,
              settings: nextSettings,
            }
            if (p.enableServer === true) changes.push('enabled=true')
            if (deps.saveIntegration) {
              await deps.saveIntegration(by, nextCfg)
            } else if (c.integrations) {
              await c.integrations.save(by, nextCfg)
            }
          }
          const roleName = typeof p.grantToRole === 'string' ? p.grantToRole.trim() : ''
          if (roleName && deps.setRoles) {
            const idx = c.roles.findIndex((r) => r.name === roleName)
            if (idx >= 0) {
              const targetRole = c.roles[idx]
              const prevList = targetRole.mcpServers ?? []
              if (!prevList.includes(id)) {
                const updatedRoles = c.roles.map((r, i) =>
                  i === idx ? { ...r, mcpServers: [...prevList, id] } : r,
                )
                deps.setRoles(by, updatedRoles)
              }
              changes.push(`role=@${roleName}`)
            }
          }
          const receipt: ControlActionReceipt = {
            domain: 'integrations',
            action: 'grant_access',
            target: id,
            summary: `已批准外部接入权限 ${id}${changes.length ? `（${changes.join(', ')}）` : ''}`,
            proposalId: prop.id,
            navSection: 'integrations',
          }
          const target =
            typeof p.planId === 'number' && Number.isInteger(p.planId) && p.planId > 0
              ? { kind: 'plan' as const, planId: p.planId }
              : typeof p.ticketId === 'string' && p.ticketId.trim()
                ? { kind: 'ticket' as const, ticketId: p.ticketId.trim() }
                : null
          if (target) {
            deliverSessionNotice(
              c,
              {
                target,
                sourceKind: 'proposal_confirmed',
                sourceRef: prop.id,
                sender: by,
                topic: 'proposal_confirmed',
                title: receipt.summary,
                body: receipt.summary,
                dedupeKey: `prop_applied:${prop.id}`,
              },
              deps.kick,
            )
          }
          return { ok: true, result: { integrationId: id, changes }, receipt }
        }
        if (prop.action === 'upsert') {
          if (!c.integrations && !deps.saveIntegration) {
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'integrations editing is not enabled',
            }
          }
          const cfg = validateIntegrationConfig(p.config)
          const saved = deps.saveIntegration
            ? await deps.saveIntegration(by, cfg)
            : await c.integrations!.save(by, cfg)
          const receipt: ControlActionReceipt = {
            domain: 'integrations',
            action: 'upsert',
            target: cfg.id,
            summary: `已保存外部接入 ${cfg.name} (${cfg.id})`,
            proposalId: prop.id,
            navSection: 'integrations',
          }
          return { ok: true, result: { integration: saved }, receipt }
        }
        if (prop.action === 'delete') {
          if (!c.integrations && !deps.deleteIntegration) {
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'integrations editing is not enabled',
            }
          }
          const id = String(p.id ?? '')
          const deleted = deps.deleteIntegration
            ? (await deps.deleteIntegration(by, id, { force: true })).ok
            : await c.integrations!.delete(by, id)
          if (!deleted)
            return {
              ok: false,
              status: 404,
              code: 'NOT_FOUND',
              error: `integration not found: ${id}`,
            }
          const receipt: ControlActionReceipt = {
            domain: 'integrations',
            action: 'delete',
            target: id,
            summary: `已删除外部接入 ${id}`,
            proposalId: prop.id,
            navSection: 'integrations',
          }
          return { ok: true, result: { deleted: id }, receipt }
        }
      }

      if (prop.domain === 'cron') {
        if (prop.action === 'upsert') {
          if (!deps.saveCronJob)
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'cron editing is not enabled',
            }
          const job = p.job as CronJob
          const renameFrom =
            typeof p.renameFrom === 'string' && p.renameFrom.trim()
              ? p.renameFrom.trim()
              : undefined
          const jobs = deps.saveCronJob(by, job, renameFrom ? { renameFrom } : undefined)
          const receipt: ControlActionReceipt = {
            domain: 'cron',
            action: 'upsert',
            target: job.job,
            summary: `已保存定时任务 ${job.job}`,
            proposalId: prop.id,
            navSection: 'cron',
          }
          const target =
            typeof p.planId === 'number' && Number.isInteger(p.planId) && p.planId > 0
              ? { kind: 'plan' as const, planId: p.planId }
              : typeof p.ticketId === 'string' && p.ticketId.trim()
                ? { kind: 'ticket' as const, ticketId: p.ticketId.trim() }
                : null
          if (target) {
            deliverSessionNotice(
              c,
              {
                target,
                sourceKind: 'proposal_confirmed',
                sourceRef: prop.id,
                sender: by,
                topic: 'proposal_confirmed',
                title: receipt.summary,
                body: receipt.summary,
                dedupeKey: `prop_applied:${prop.id}`,
              },
              deps.kick,
            )
          }
          return { ok: true, result: { job: job.job, total: jobs.length }, receipt }
        }
        if (prop.action === 'delete') {
          if (!deps.deleteCronJob)
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'cron editing is not enabled',
            }
          const jobName = String(p.job ?? '')
          const jobs = deps.deleteCronJob(by, jobName)
          const receipt: ControlActionReceipt = {
            domain: 'cron',
            action: 'delete',
            target: jobName,
            summary: `已删除定时任务 ${jobName}`,
            proposalId: prop.id,
            navSection: 'cron',
          }
          return { ok: true, result: { deleted: jobName, total: jobs.length }, receipt }
        }
        if (prop.action === 'run_now') {
          if (!deps.runCronJobNow)
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'cron execution is not enabled',
            }
          const jobName = String(p.job ?? '')
          const triggered = deps.runCronJobNow(by, jobName)
          const receipt: ControlActionReceipt = {
            domain: 'cron',
            action: 'run_now',
            target: jobName,
            summary: `已立即触发定时任务 ${jobName}`,
            proposalId: prop.id,
            navSection: 'cron',
          }
          return { ok: true, result: triggered, receipt }
        }
      }

      if (prop.domain === 'hooks') {
        if (prop.action === 'upsert') {
          if (!deps.saveHook || deps.hooksConfigurable === false) {
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'hooks editing is not enabled',
            }
          }
          const hook = p.hook as HookConfig
          const renameFrom =
            typeof p.renameFrom === 'string' && p.renameFrom.trim()
              ? p.renameFrom.trim()
              : undefined
          try {
            const hooks = deps.saveHook(by, hook, renameFrom ? { renameFrom } : undefined)
            const receipt: ControlActionReceipt = {
              domain: 'hooks',
              action: 'upsert',
              target: hook.id,
              summary: `已保存生命周期钩子 ${hook.id}`,
              proposalId: prop.id,
              navSection: 'hooks',
            }
            return { ok: true, result: { hook: hook.id, total: hooks.length }, receipt }
          } catch (e) {
            const status =
              typeof (e as { status?: unknown })?.status === 'number'
                ? (e as { status: number }).status
                : 400
            return {
              ok: false,
              status,
              code: status === 404 ? 'NOT_FOUND' : 'INVALID',
              error: e instanceof Error ? e.message : String(e),
            }
          }
        }
        if (prop.action === 'delete') {
          if (!deps.deleteHook || deps.hooksConfigurable === false) {
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'hooks editing is not enabled',
            }
          }
          const id = String(p.id ?? '')
          try {
            const hooks = deps.deleteHook(by, id)
            const receipt: ControlActionReceipt = {
              domain: 'hooks',
              action: 'delete',
              target: id,
              summary: `已删除生命周期钩子 ${id}`,
              proposalId: prop.id,
              navSection: 'hooks',
            }
            return { ok: true, result: { deleted: id, total: hooks.length }, receipt }
          } catch (e) {
            const status =
              typeof (e as { status?: unknown })?.status === 'number'
                ? (e as { status: number }).status
                : 400
            return {
              ok: false,
              status,
              code: status === 404 ? 'NOT_FOUND' : 'CONFLICT',
              error: e instanceof Error ? e.message : String(e),
            }
          }
        }
        if (prop.action === 'retry') {
          if (!deps.retryHookRun) {
            return {
              ok: false,
              status: 501,
              code: 'UNSUPPORTED',
              error: 'hook retry is not enabled',
            }
          }
          const runId = String(p.runId ?? '')
          const res = deps.retryHookRun(runId, { login: by, admin: true })
          if (!res.ok) {
            return {
              ok: false,
              status: res.status,
              code:
                res.status === 404 ? 'NOT_FOUND' : res.status === 403 ? 'FORBIDDEN' : 'CONFLICT',
              error: res.error,
            }
          }
          const receipt: ControlActionReceipt = {
            domain: 'hooks',
            action: 'retry',
            target: res.run.id,
            summary: `已重试生命周期钩子 ${res.run.hookId}（新运行 ${res.run.id}）`,
            proposalId: prop.id,
            navSection: 'hooks',
          }
          return { ok: true, result: { run: res.run }, receipt }
        }
      }

      if (prop.domain === 'tickets') {
        if (prop.action === 'control') {
          const ticketId = String(p.ticketId ?? '')
          const op = p.op as
            | 'stop'
            | 'retry'
            | 'close'
            | 'reopen'
            | 'archive'
            | 'unarchive'
            | 'start'
            | 'set_deps'
          return executeTicketControl(ticketId, op, actor, {
            reason: typeof p.reason === 'string' ? p.reason : undefined,
            dependsOn: Array.isArray(p.dependsOn) ? p.dependsOn.map(String) : undefined,
            triggerId: prop.triggerId,
            proposalId: prop.id,
          })
        }
        if (prop.action === 'feedback') {
          if (!deps.addFeedback)
            return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'feedback is not enabled' }
          const ref = String(p.ref ?? '')
          const label = p.label as FeedbackLabel
          const note = typeof p.note === 'string' ? p.note : undefined
          const out = deps.addFeedback(ref, label, by, note)
          if (!out)
            return {
              ok: false,
              status: 404,
              code: 'NOT_FOUND',
              error: `decision/ticket not found: ${ref}`,
            }
          return {
            ok: true,
            result: out,
            receipt: {
              domain: 'tickets',
              action: 'feedback',
              target: out.ticketId ?? out.triggerId,
              summary: `已提交反馈（${label}）`,
              proposalId: prop.id,
            },
          }
        }
      }

      if (prop.domain === 'plans') {
        if (prop.action === 'create') {
          if (!deps.createPlan)
            return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plans are not enabled' }
          const res = deps.createPlan(p.input as CreatePlanInput)
          if (!res.ok)
            return { ok: false, status: res.status, code: 'INVALID_INPUT', error: res.error }
          return {
            ok: true,
            result: { plan: res.plan },
            receipt: {
              domain: 'plans',
              action: 'create',
              target: res.plan.slug,
              summary: `已创建计划 @plan:${res.plan.slug}`,
              proposalId: prop.id,
              navSection: 'plans',
            },
          }
        }
        if (prop.action === 'update') {
          if (!deps.updatePlan)
            return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plans are not enabled' }
          const res = deps.updatePlan(
            p.planRef as number | string,
            p.patch as UpdatePlanPatch,
            actor,
          )
          if (!res.ok)
            return {
              ok: false,
              status: res.status,
              code: res.status === 403 ? 'FORBIDDEN' : 'INVALID_INPUT',
              error: res.error,
            }
          return {
            ok: true,
            result: { plan: res.plan },
            receipt: {
              domain: 'plans',
              action: 'update',
              target: res.plan.slug,
              summary: `已更新计划 @plan:${res.plan.slug}`,
              proposalId: prop.id,
              navSection: 'plans',
            },
          }
        }
        if (prop.action === 'transition') {
          const planRef = p.planRef as number | string
          const op = p.op as 'accept' | 'cancel' | 'archive' | 'unarchive' | 'delete'
          if (op === 'accept') {
            if (!deps.acceptPlan)
              return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plans are not enabled' }
            const res = deps.acceptPlan(planRef, { by: actor })
            if (!res.ok)
              return {
                ok: false,
                status: res.status,
                code: res.status === 403 ? 'FORBIDDEN' : 'CONFLICT',
                error: res.error,
              }
            return {
              ok: true,
              result: { plan: res.plan },
              receipt: {
                domain: 'plans',
                action: 'accept',
                target: res.plan.slug,
                summary: `已验收完成计划 @plan:${res.plan.slug}`,
                proposalId: prop.id,
                navSection: 'plans',
              },
            }
          }
          if (op === 'cancel') {
            if (!deps.cancelPlan)
              return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plans are not enabled' }
            const res = deps.cancelPlan(planRef, {
              stopRunningTickets: p.stopRunningTickets === true,
              ...(typeof p.reason === 'string' ? { reason: p.reason } : {}),
              by: actor,
            })
            if (!res.ok)
              return {
                ok: false,
                status: res.status,
                code: res.status === 403 ? 'FORBIDDEN' : 'CONFLICT',
                error: res.error,
              }
            return {
              ok: true,
              result: { plan: res.plan },
              receipt: {
                domain: 'plans',
                action: 'cancel',
                target: res.plan.slug,
                summary: `已取消计划 @plan:${res.plan.slug}`,
                proposalId: prop.id,
                navSection: 'plans',
              },
            }
          }
          if (op === 'archive') {
            if (!deps.archivePlan)
              return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plans are not enabled' }
            const res = deps.archivePlan(planRef, actor)
            if (!res.ok)
              return {
                ok: false,
                status: res.status,
                code: res.status === 403 ? 'FORBIDDEN' : 'CONFLICT',
                error: res.error,
              }
            return {
              ok: true,
              result: { plan: res.plan },
              receipt: {
                domain: 'plans',
                action: 'archive',
                target: res.plan.slug,
                summary: `已归档计划 @plan:${res.plan.slug}`,
                proposalId: prop.id,
                navSection: 'plans',
              },
            }
          }
          if (op === 'unarchive') {
            if (!deps.unarchivePlan)
              return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plans are not enabled' }
            const res = deps.unarchivePlan(planRef, actor)
            if (!res.ok)
              return {
                ok: false,
                status: res.status,
                code: res.status === 403 ? 'FORBIDDEN' : 'CONFLICT',
                error: res.error,
              }
            return {
              ok: true,
              result: { plan: res.plan },
              receipt: {
                domain: 'plans',
                action: 'unarchive',
                target: res.plan.slug,
                summary: `已恢复计划 @plan:${res.plan.slug}`,
                proposalId: prop.id,
                navSection: 'plans',
              },
            }
          }
          // delete
          if (!deps.deletePlan)
            return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plans are not enabled' }
          const res = deps.deletePlan(planRef, { by: actor })
          if (!res.ok)
            return {
              ok: false,
              status: res.status,
              code: res.status === 403 ? 'FORBIDDEN' : 'CONFLICT',
              error: res.error,
            }
          return {
            ok: true,
            result: { deletedPlanId: res.deletedPlanId, slug: res.slug },
            receipt: {
              domain: 'plans',
              action: 'delete',
              target: res.slug,
              summary: `已删除计划 @plan:${res.slug}`,
              proposalId: prop.id,
              navSection: 'plans',
            },
          }
        }
        if (prop.action === 'export') {
          if (!deps.exportPlan)
            return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plans are not enabled' }
          const res = deps.exportPlan(p.planRef as number | string, actor, {
            writeToProject: p.writeToProject !== false,
          })
          if (!res.ok)
            return {
              ok: false,
              status: res.status,
              code: res.status === 403 ? 'FORBIDDEN' : 'INVALID_INPUT',
              error: res.error,
            }
          return {
            ok: true,
            result: { export: res.result },
            receipt: {
              domain: 'plans',
              action: 'export',
              target: String(p.planRef),
              summary: `已导出计划 ${res.result.writtenPath ?? p.planRef}`,
              proposalId: prop.id,
              navSection: 'plans',
            },
          }
        }
      }

      if (prop.domain === 'memories') {
        if (prop.action === 'save') {
          const res = saveMemory(c, {
            horizon: p.horizon as MemoryHorizon | undefined,
            scopeKind: p.scopeKind as MemoryScopeKind,
            scopeId: typeof p.scopeId === 'string' ? p.scopeId : undefined,
            trust: (p.trust as MemoryTrust | undefined) ?? 'confirmed',
            key: String(p.key ?? ''),
            abstract: String(p.abstract ?? ''),
            content: typeof p.content === 'string' ? p.content : undefined,
            sourceKind: 'human',
            createdBy: by,
          })
          if (!res.ok)
            return { ok: false, status: res.status, code: 'INVALID_INPUT', error: res.error }
          return {
            ok: true,
            result: { memory: res.memory },
            receipt: {
              domain: 'memories',
              action: 'save',
              target: `${formatMemoryScopeTag(res.memory.scopeKind, res.memory.scopeId)}:${res.memory.key}`,
              summary: `已记录记忆 ${res.memory.key} (${formatMemoryScopeTag(res.memory.scopeKind, res.memory.scopeId)})`,
              proposalId: prop.id,
              navSection: 'decisions',
            },
          }
        }
        if (prop.action === 'delete') {
          const id = Number(p.id)
          const res = deleteMemory(c, id, by)
          if (!res.ok)
            return {
              ok: false,
              status: res.status,
              code: res.status === 404 ? 'NOT_FOUND' : 'INVALID_INPUT',
              error: res.error,
            }
          return {
            ok: true,
            result: { deleted: true, id },
            receipt: {
              domain: 'memories',
              action: 'delete',
              target: `#${id}`,
              summary: `已删除记忆 #${id}`,
              proposalId: prop.id,
              navSection: 'decisions',
            },
          }
        }
        if (prop.action === 'promote') {
          const id = Number(p.id)
          const res = promoteMemory(
            c,
            id,
            {
              ...(p.scopeKind
                ? { scopeKind: p.scopeKind as Exclude<MemoryScopeKind, 'plan'> }
                : {}),
              ...(p.scopeId !== undefined ? { scopeId: String(p.scopeId) } : {}),
              ...(p.key ? { key: String(p.key) } : {}),
              ...(p.abstract ? { abstract: String(p.abstract) } : {}),
              ...(p.content !== undefined ? { content: String(p.content) } : {}),
            },
            by,
          )
          if (!res.ok)
            return { ok: false, status: res.status, code: 'INVALID_INPUT', error: res.error }
          return {
            ok: true,
            result: { source: res.source, promoted: res.promoted },
            receipt: {
              domain: 'memories',
              action: 'promote',
              target: res.promoted.key,
              summary: `已将记忆 #${id} 提炼为长期规则 ${res.promoted.key}`,
              proposalId: prop.id,
              navSection: 'decisions',
            },
          }
        }
        if (prop.action === 'dismiss_promotion') {
          const id = Number(p.id)
          const res = dismissMemoryPromotion(c, id, by)
          if (!res.ok) return { ok: false, status: res.status, code: 'NOT_FOUND', error: res.error }
          return {
            ok: true,
            result: { memory: res.memory },
            receipt: {
              domain: 'memories',
              action: 'dismiss_promotion',
              target: `#${id}`,
              summary: `已忽略记忆 #${id} 的提炼建议`,
              proposalId: prop.id,
              navSection: 'decisions',
            },
          }
        }
      }

      if (prop.domain === 'status' && prop.action === 'resolve_health') {
        const healthKind = p.healthKind as 'effect' | 'outbox'
        const itemId = Number(p.itemId)
        const resolution = p.resolution as 'retry' | 'dismiss'
        const ok =
          resolution === 'retry'
            ? deps.retryHealthItem?.(healthKind, itemId, by)
            : deps.dismissHealthItem?.(healthKind, itemId, by)
        if (!ok)
          return {
            ok: false,
            status: 404,
            code: 'NOT_FOUND',
            error: `health item not found or already resolved: ${healthKind}#${itemId}`,
          }
        return {
          ok: true,
          result: { healthKind, itemId, resolution },
          receipt: {
            domain: 'status',
            action: 'resolve_health',
            target: `${healthKind}#${itemId}`,
            summary:
              resolution === 'retry'
                ? `已重试异常项 ${healthKind}#${itemId}`
                : `已忽略异常项 ${healthKind}#${itemId}`,
            proposalId: prop.id,
            navSection: 'observability',
          },
        }
      }

      return {
        ok: false,
        status: 400,
        code: 'UNSUPPORTED_PROPOSAL',
        error: `unsupported proposal ${prop.domain}.${prop.action}`,
      }
    } catch (e) {
      const status = (e as { status?: number })?.status
      return {
        ok: false,
        status: status === 409 ? 409 : 400,
        code: status === 409 ? 'CONFLICT' : 'INVALID_INPUT',
        error: e instanceof Error ? e.message : String(e),
      }
    }
  }

  const requiresProposal = (caller: ControlCaller, riskLevel: ControlRiskLevel): boolean =>
    Boolean(caller.handedBackFrom) || Boolean(deps.proposals?.shouldRequireProposal(riskLevel))

  const createProposalResponse = (
    caller: ControlCaller,
    triggerId: string,
    input: {
      domain: string
      action: string
      riskLevel: ControlRiskLevel
      summary: string
      diff: ControlProposalDiff
      payload: Record<string, unknown>
      baseHash?: string
    },
  ): Record<string, unknown> => {
    if (!deps.proposals) {
      return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'proposal store is not enabled' }
    }
    const sourceTicketId = caller.handedBackFrom
    const provenanceWarning = sourceTicketId
      ? `来源工单：${sourceTicketId}（由工单移交发起，需人工确认后生效）`
      : undefined
    const existingWarnings = input.diff.warnings ?? []
    const mergedWarnings = provenanceWarning
      ? [provenanceWarning, ...existingWarnings.filter((w) => w !== provenanceWarning)]
      : input.diff.warnings
    const diff: ControlProposalDiff = sourceTicketId
      ? {
          ...input.diff,
          sourceTicketId,
          ...(mergedWarnings ? { warnings: mergedWarnings } : {}),
        }
      : input.diff
    const effectiveRiskLevel: ControlRiskLevel = sourceTicketId ? 'L2' : input.riskLevel
    const rec = deps.proposals.createProposal({
      triggerId,
      actor: caller.login,
      ...(caller.clientSessionId ? { clientSessionId: caller.clientSessionId } : {}),
      ...input,
      riskLevel: effectiveRiskLevel,
      diff,
    })
    return {
      ok: true,
      status: 'proposal_created',
      proposalId: rec.id,
      riskLevel: rec.riskLevel,
      summary: rec.summary,
      diff: rec.diff,
      ...(rec.sourceTicketId ? { sourceTicketId: rec.sourceTicketId } : {}),
      expiresAt: rec.expiresAt,
      proposal: toProposalCard(rec),
    }
  }

  const listProposals: ControlEngine['listProposals'] = (opts) =>
    deps.proposals?.listProposals(opts) ?? []

  const confirmProposal: ControlEngine['confirmProposal'] = async (
    proposalId,
    by,
    via = 'conversational_control',
  ) => {
    if (!deps.proposals) {
      return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'proposal store is not enabled' }
    }
    return deps.proposals.confirmProposal(
      proposalId,
      by,
      (prop) => executeProposalRecord(prop, by),
      (prop) => currentDomainHash(prop.domain, prop.payload),
      via,
    )
  }

  const cancelProposal: ControlEngine['cancelProposal'] = (
    proposalId,
    by,
    via = 'conversational_control',
  ) => {
    if (!deps.proposals) {
      return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'proposal store is not enabled' }
    }
    return deps.proposals.cancelProposal(proposalId, by, via)
  }

  return {
    authorize,
    listProposals,
    confirmProposal,
    cancelProposal,

    async proposals(triggerId, args) {
      const auth = authorize(triggerId)
      if (!auth.ok) return { ...auth }
      if (args.action === 'list_pending') {
        const items = listProposals({
          status: 'pending',
          ...(auth.caller.admin ? {} : { actor: auth.caller.login }),
          limit: 20,
        })
        return {
          ok: true,
          total: items.length,
          proposals: items.map(toProposalCard),
        }
      }
      const proposalId = args.proposalId?.trim()
      if (!proposalId) return { ok: false, error: 'proposalId is required' }
      if (args.action === 'confirm') {
        const res = await confirmProposal(proposalId, auth.caller, 'conversational_control')
        if (!res.ok) return { ...res }
        if (res.receipt) deps.proposals?.recordReceipt(triggerId, res.receipt)
        return {
          ok: true,
          status: 'applied',
          proposal: toProposalCard(res.proposal),
          ...(res.result ? { result: res.result } : {}),
          ...(res.receipt ? { receipt: res.receipt } : {}),
        }
      }
      const res = cancelProposal(proposalId, auth.caller, 'conversational_control')
      if (!res.ok) return { ...res }
      return {
        ok: true,
        status: 'rejected',
        proposal: toProposalCard(res.proposal),
      }
    },

    projects(triggerId, args) {
      const isWrite =
        args.action === 'upsert' || args.action === 'rename' || args.action === 'delete'
      const auth = authorize(triggerId, { requireAdmin: isWrite })
      if (!auth.ok) return { ...auth }

      if (isWrite) {
        if (!deps.setProjects)
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'project editing is not enabled',
          }

        if (args.action === 'upsert') {
          const name = stripAt(args.name)
          if (!name) return { ok: false, error: 'project name is required' }
          const existing = findProjectByRef(c.projects, { id: name, name })
          const rawPath = args.path?.trim()
          const rawGitUrl = args.gitUrl?.trim()
          const kind = (args.kind ??
            existing?.kind ??
            (rawGitUrl ? 'git' : rawPath ? 'local' : undefined)) as
            | ProjectConfig['kind']
            | undefined
          if (!kind)
            return { ok: false, error: 'project kind (local or git) and path/gitUrl are required' }
          const ownerRole =
            args.ownerRole !== undefined ? stripAt(args.ownerRole) : existing?.ownerRole
          const description =
            args.description !== undefined
              ? args.description.trim() || undefined
              : existing?.description
          const branch =
            args.branch !== undefined ? args.branch.trim() || undefined : existing?.branch
          const isolation = args.isolation !== undefined ? args.isolation : existing?.isolation
          const baseBranch =
            args.baseBranch !== undefined
              ? args.baseBranch.trim() || undefined
              : existing?.baseBranch
          const candidate: ProjectConfig = {
            ...(existing?.id ? { id: existing.id } : {}),
            name: existing?.name ?? name,
            kind,
            ...(kind === 'local'
              ? { path: rawPath ?? existing?.path ?? '' }
              : { gitUrl: rawGitUrl ?? existing?.gitUrl ?? '', ...(branch ? { branch } : {}) }),
            ...(isolation ? { isolation } : {}),
            ...(baseBranch ? { baseBranch } : {}),
            ...(ownerRole ? { ownerRole } : {}),
            ...(description ? { description } : {}),
            ...(existing?.githubRepo ? { githubRepo: existing.githubRepo } : {}),
            ...(existing?.linearTeamKey ? { linearTeamKey: existing.linearTeamKey } : {}),
            ...(existing?.env ? { env: { ...existing.env } } : {}),
          }
          const idx = existing
            ? c.projects.findIndex((p) =>
                existing.id ? p.id === existing.id : p.name === existing.name,
              )
            : -1
          const next =
            idx >= 0
              ? c.projects.map((p, i) => (i === idx ? candidate : p))
              : [...c.projects, candidate]
          let validated: ProjectConfig[]
          try {
            validated = validateProjects(next, c.roles)
          } catch (e) {
            return { ok: false, error: e instanceof Error ? e.message : String(e) }
          }
          const savedEntry = validated[idx >= 0 ? idx : validated.length - 1]
          const warnings: string[] = []
          if (savedEntry.kind === 'local' && savedEntry.path) {
            const expanded = resolve(expandHome(savedEntry.path.trim()))
            if (!existsSync(expanded)) {
              warnings.push(`本地目录尚未存在：${savedEntry.path}`)
            }
          }
          const diffItems: ControlProposalDiffItem[] = []
          if (!existing) {
            diffItems.push({ field: 'name', after: savedEntry.name })
            diffItems.push({ field: 'location', after: projectLocation(savedEntry) })
            if (savedEntry.ownerRole)
              diffItems.push({ field: 'ownerRole', after: `@${savedEntry.ownerRole}` })
          } else {
            if (projectLocation(existing) !== projectLocation(savedEntry)) {
              diffItems.push({
                field: 'location',
                before: projectLocation(existing),
                after: projectLocation(savedEntry),
              })
            }
            if ((existing.ownerRole ?? '') !== (savedEntry.ownerRole ?? '')) {
              diffItems.push({
                field: 'ownerRole',
                before: existing.ownerRole ? `@${existing.ownerRole}` : '无',
                after: savedEntry.ownerRole ? `@${savedEntry.ownerRole}` : '无',
              })
            }
            if ((existing.branch ?? '') !== (savedEntry.branch ?? '')) {
              diffItems.push({
                field: 'branch',
                before: existing.branch ?? '默认',
                after: savedEntry.branch ?? '默认',
              })
            }
            if ((existing.description ?? '') !== (savedEntry.description ?? '')) {
              diffItems.push({
                field: 'description',
                before: existing.description ?? '无',
                after: savedEntry.description ?? '无',
              })
            }
          }
          if (requiresProposal(auth.caller, 'L1')) {
            const maskedBefore = existing?.env
              ? { ...existing, env: maskProfileEnv(existing.env) }
              : (existing ?? null)
            const maskedAfter = savedEntry.env
              ? { ...savedEntry, env: maskProfileEnv(savedEntry.env) }
              : savedEntry
            const { env: _strippedEnv, ...payloadProject } = savedEntry
            return createProposalResponse(auth.caller, triggerId, {
              domain: 'projects',
              action: 'upsert',
              riskLevel: 'L1',
              summary: existing ? `更新项目 ${savedEntry.name}` : `新增项目 ${savedEntry.name}`,
              diff: {
                items: diffItems,
                ...(warnings.length ? { warnings } : {}),
                before: maskedBefore,
                after: maskedAfter,
              },
              payload: { project: payloadProject },
              baseHash: currentDomainHash('projects') ?? undefined,
            })
          }
          const updated = deps.setProjects(auth.caller.login, next)
          const saved = updated.find((p) => p.name === savedEntry.name) ?? savedEntry
          const receipt: ControlActionReceipt = {
            domain: 'projects',
            action: 'upsert',
            target: saved.name,
            summary: existing
              ? `已更新项目 ${saved.name}（${projectLocation(saved)}）`
              : `已新增项目 ${saved.name}（${projectLocation(saved)}）`,
            navSection: 'projects',
          }
          recordDirectAudit(triggerId, auth.caller.login, receipt)
          deps.uiActions?.recordLink(triggerId, {
            kind: 'navigate',
            label: '查看项目管理',
            payload: { section: 'projects' },
          })
          if (saved.kind === 'local' && saved.path) {
            deps.uiActions?.recordLink(triggerId, {
              kind: 'open_directory',
              label: `打开目录 ${saved.name}`,
              payload: { path: resolve(expandHome(saved.path.trim())), project: saved.name },
            })
          }
          const maskedSaved = saved.env ? { ...saved, env: maskProfileEnv(saved.env) } : saved
          return {
            ok: true,
            status: 'applied',
            project: maskedSaved,
            receipt,
            ...(warnings.length ? { warnings } : {}),
          }
        }

        if (args.action === 'rename') {
          const from = stripAt(args.from ?? args.name)
          const to = stripAt(args.to)
          if (!from || !to) return { ok: false, error: 'from and to project names are required' }
          if (from === to) return { ok: false, error: 'from and to must be different' }
          const existing = findProjectByRef(c.projects, { id: from, name: from })
          if (!existing) return { ok: false, error: `project not found: ${from}` }
          if (c.projects.some((p) => p.name === to && p.id !== existing.id)) {
            return { ok: false, error: `project already exists: ${to}` }
          }
          const ticketRows = listTicketsWithPlacement(c.db)
          let ticketCount = 0
          for (const tr of ticketRows) {
            try {
              const pl = JSON.parse(tr.placement) as { projectId?: string; project?: string }
              if ((existing.id && pl.projectId === existing.id) || pl.project === existing.name)
                ticketCount++
            } catch {}
          }
          const planCount = listPlans(c, { includeArchived: true }).filter(
            (pl) => (existing.id && pl.projectId === existing.id) || pl.project === existing.name,
          ).length
          const cronCount = deps
            .listCronJobs()
            .filter(
              (j) => (existing.id && j.projectId === existing.id) || j.project === existing.name,
            ).length
          const warnings = [
            `将同步级联更新关联的 ${ticketCount} 个工单、${planCount} 个计划与 ${cronCount} 个定时任务`,
          ]
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'projects',
            action: 'rename',
            riskLevel: 'L2',
            summary: `重命名项目 ${existing.name} → ${to}`,
            diff: {
              items: [{ field: 'name', before: existing.name, after: to }],
              warnings,
              before: existing.env ? { ...existing, env: maskProfileEnv(existing.env) } : existing,
              after: existing.env
                ? { ...existing, name: to, env: maskProfileEnv(existing.env) }
                : { ...existing, name: to },
            },
            payload: { from: existing.name, to },
            baseHash: currentDomainHash('projects') ?? undefined,
          })
        }

        // delete
        const target = stripAt(args.name)
        if (!target) return { ok: false, error: 'project name is required' }
        const existing = findProjectByRef(c.projects, { id: target, name: target })
        if (!existing) return { ok: false, error: `project not found: ${target}` }
        const activeTickets = deps.inspect
          .tickets()
          .filter(
            (t) =>
              isTicketActive(t) &&
              (t.project === existing.name || (existing.id && t.projectId === existing.id)),
          )
        const activePlans = listPlans(c, { includeArchived: false }).filter(
          (pl) =>
            pl.status !== 'completed' &&
            pl.status !== 'cancelled' &&
            pl.status !== 'archived' &&
            (pl.project === existing.name || (existing.id && pl.projectId === existing.id)),
        )
        const warnings: string[] = []
        if (activeTickets.length > 0)
          warnings.push(`该项目仍有 ${activeTickets.length} 个未结束工单`)
        if (activePlans.length > 0) warnings.push(`该项目仍有 ${activePlans.length} 个活跃计划`)
        const maskedExisting = existing.env
          ? { ...existing, env: maskProfileEnv(existing.env) }
          : existing
        return createProposalResponse(auth.caller, triggerId, {
          domain: 'projects',
          action: 'delete',
          riskLevel: 'L2',
          summary: `删除项目 ${existing.name}`,
          diff: {
            items: [
              { field: 'name', before: existing.name, after: '(删除)' },
              { field: 'location', before: projectLocation(existing) },
            ],
            ...(warnings.length ? { warnings } : {}),
            before: maskedExisting,
            after: null,
          },
          payload: { name: existing.name },
          baseHash: currentDomainHash('projects') ?? undefined,
        })
      }

      const allPlans = listPlans(c, { includeArchived: false })

      if (args.action === 'list') {
        const liveTickets = listVisibleTickets(auth.caller, { phase: LIVE_PHASES_FILTER })
        const projects = c.projects.map((p) => {
          const activeTicketCount = liveTickets.filter(
            (t) => t.project === p.name || (p.id && t.projectId === p.id),
          ).length
          const activePlanCount = allPlans.filter(
            (pl) =>
              pl.status !== 'completed' &&
              pl.status !== 'cancelled' &&
              pl.status !== 'archived' &&
              (pl.project === p.name || (p.id && pl.projectId === p.id)),
          ).length
          return {
            ...(p.id ? { id: p.id } : {}),
            name: p.name,
            kind: p.kind,
            location: projectLocation(p),
            ...(p.branch ? { branch: p.branch } : {}),
            ...(p.ownerRole ? { ownerRole: p.ownerRole } : {}),
            ...(p.description ? { description: p.description } : {}),
            activeTicketCount,
            activePlanCount,
          }
        })
        return { ok: true, total: projects.length, projects }
      }

      const targetName = stripAt(args.name)
      if (!targetName) return { ok: false, error: 'project name is required' }
      const proj = findProjectByRef(c.projects, { id: targetName, name: targetName })
      if (!proj) return { ok: false, error: `project not found: ${targetName}` }

      const matchingTickets = listVisibleTickets(auth.caller, {
        includeArchived: true,
        project: proj.name,
      }).filter((t) => t.project === proj.name || (proj.id && t.projectId === proj.id))
      const lastActiveById = ticketLastActiveMap(c, matchingTickets)
      matchingTickets.sort(
        (a, b) => (lastActiveById.get(b.id) ?? 0) - (lastActiveById.get(a.id) ?? 0),
      )
      const matchingPlans = allPlans.filter(
        (pl) => pl.project === proj.name || (proj.id && pl.projectId === proj.id),
      )

      return {
        ok: true,
        project: {
          ...(proj.id ? { id: proj.id } : {}),
          name: proj.name,
          kind: proj.kind,
          location: projectLocation(proj),
          ...(proj.branch ? { branch: proj.branch } : {}),
          ...(proj.ownerRole ? { ownerRole: proj.ownerRole } : {}),
          ...(proj.description ? { description: proj.description } : {}),
          activeTicketCount: matchingTickets.filter(isTicketActive).length,
          recentTickets: matchingTickets.slice(0, 10).map((t) => summarizeTicket(t)),
          plans: matchingPlans.slice(0, 10).map((pl) => ({
            id: pl.id,
            slug: pl.slug,
            title: pl.title,
            status: pl.status,
            stepCount: pl.stepCount,
            completedTaskCount: pl.completedTaskCount,
            totalTaskCount: pl.totalTaskCount,
          })),
        },
      }
    },

    roles(triggerId, args) {
      const isWrite =
        args.action === 'upsert' || args.action === 'rename' || args.action === 'delete'
      const auth = authorize(triggerId, { requireAdmin: isWrite })
      if (!auth.ok) return { ...auth }

      if (isWrite) {
        if (!deps.setRoles)
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'role editing is not enabled',
          }

        if (args.action === 'upsert') {
          const name = stripAt(args.name)
          if (!name) return { ok: false, error: 'role name is required' }
          const existing = c.roles.find((r) => r.name === name)

          let model: RoleConfig['model']
          if (
            args.model !== undefined ||
            args.provider !== undefined ||
            args.modelId !== undefined
          ) {
            const resolved = resolveModelRef(deps.modelCatalog, {
              model: args.model,
              provider: args.provider,
              modelId: args.modelId,
            })
            if (!resolved.ok) return { ok: false, error: resolved.error }
            model = {
              provider: {
                name: resolved.provider,
                kind: inferProviderKind(resolved.provider, deps.modelCatalog, c.executor.profiles),
              },
              modelId: resolved.modelId,
            }
          } else if (existing) {
            model = existing.model
          } else if (deps.modelCatalog?.defaultModel) {
            const dm = deps.modelCatalog.defaultModel
            model = {
              provider: {
                name: dm.provider,
                kind: inferProviderKind(dm.provider, deps.modelCatalog, c.executor.profiles),
              },
              modelId: dm.modelId,
            }
          } else {
            return { ok: false, error: 'model is required when creating a new role' }
          }

          let thinkingLevel = existing?.thinkingLevel
          if (args.thinkingLevel !== undefined) {
            try {
              thinkingLevel = parseThinkingLevel(args.thinkingLevel, 'thinkingLevel')
            } catch (e) {
              return { ok: false, error: e instanceof Error ? e.message : String(e) }
            }
          }

          const workers =
            args.workers !== undefined
              ? args.workers.map((w) => w.trim()).filter(Boolean)
              : existing
                ? existing.workers
                : (c.executor.profiles ?? []).map((p) => p.id)
          if (c.executor.profiles?.length) {
            const knownIds = new Set(c.executor.profiles.map((p) => p.id))
            const unknownWorkers = workers.filter((w) => !knownIds.has(w))
            if (unknownWorkers.length > 0) {
              return { ok: false, error: `unknown worker profile(s): ${unknownWorkers.join(', ')}` }
            }
          }
          const skills =
            args.skills !== undefined
              ? [...new Set(args.skills.map((s) => s.trim()).filter(Boolean))]
              : existing?.skills
          const prompt = args.prompt !== undefined ? args.prompt : (existing?.prompt ?? '')
          if (!prompt.trim()) return { ok: false, error: 'prompt is required for a role' }
          const collaboration = args.collaboration ?? existing?.collaboration ?? 'solo'
          const avatar =
            args.avatar !== undefined ? args.avatar.trim() || undefined : existing?.avatar
          const maxRework = args.maxRework !== undefined ? args.maxRework : existing?.maxRework
          const leadFirstAnswer =
            args.leadFirstAnswer !== undefined ? args.leadFirstAnswer : existing?.leadFirstAnswer
          const maxLeadAnswers =
            args.maxLeadAnswers !== undefined ? args.maxLeadAnswers : existing?.maxLeadAnswers
          const debugTools = args.debugTools !== undefined ? args.debugTools : existing?.debugTools

          const candidate: RoleConfig = {
            name: existing?.name ?? name,
            ...(avatar ? { avatar } : {}),
            prompt,
            model,
            ...(thinkingLevel ? { thinkingLevel } : {}),
            workers,
            ...(skills?.length ? { skills } : {}),
            collaboration,
            ...(maxRework !== undefined ? { maxRework } : {}),
            ...(leadFirstAnswer !== undefined ? { leadFirstAnswer } : {}),
            ...(maxLeadAnswers !== undefined ? { maxLeadAnswers } : {}),
            ...(debugTools === true ? { debugTools: true } : {}),
          }

          const diffItems: ControlProposalDiffItem[] = []
          let riskLevel: ControlRiskLevel = 'L1'
          if (!existing) {
            diffItems.push({ field: 'name', after: `@${candidate.name}` })
            diffItems.push({
              field: 'model',
              after: `${candidate.model.provider.name}/${candidate.model.modelId}`,
            })
            diffItems.push({ field: 'collaboration', after: candidate.collaboration })
            diffItems.push({ field: 'workers', after: candidate.workers.join(', ') || '无' })
            if (candidate.debugTools === true) {
              riskLevel = 'L2'
              diffItems.push({ field: 'debugTools', after: 'true' })
            }
          } else {
            const prevModel = `${existing.model.provider.name}/${existing.model.modelId}`
            const nextModel = `${candidate.model.provider.name}/${candidate.model.modelId}`
            if (prevModel !== nextModel) {
              riskLevel = 'L2'
              diffItems.push({ field: 'model', before: prevModel, after: nextModel })
            }
            if (existing.prompt !== candidate.prompt) {
              riskLevel = 'L2'
              diffItems.push({
                field: 'prompt',
                snippet: buildPromptDiffSnippet(existing.prompt, candidate.prompt),
              })
            }
            const removedWorkers = existing.workers.filter((w) => !candidate.workers.includes(w))
            if (removedWorkers.length > 0) {
              riskLevel = 'L2'
            }
            if (existing.workers.join(',') !== candidate.workers.join(',')) {
              diffItems.push({
                field: 'workers',
                before: existing.workers.join(', ') || '无',
                after: candidate.workers.join(', ') || '无',
              })
            }
            if ((existing.thinkingLevel ?? '') !== (candidate.thinkingLevel ?? '')) {
              diffItems.push({
                field: 'thinkingLevel',
                before: existing.thinkingLevel ?? '默认',
                after: candidate.thinkingLevel ?? '默认',
              })
            }
            if (existing.collaboration !== candidate.collaboration) {
              diffItems.push({
                field: 'collaboration',
                before: existing.collaboration,
                after: candidate.collaboration,
              })
            }
            if ((existing.avatar ?? '') !== (candidate.avatar ?? '')) {
              diffItems.push({
                field: 'avatar',
                before: existing.avatar ?? '默认',
                after: candidate.avatar ?? '默认',
              })
            }
            if (Boolean(existing.debugTools) !== Boolean(candidate.debugTools)) {
              if (candidate.debugTools === true) riskLevel = 'L2'
              diffItems.push({
                field: 'debugTools',
                before: String(Boolean(existing.debugTools)),
                after: String(Boolean(candidate.debugTools)),
              })
            }
          }

          if (requiresProposal(auth.caller, riskLevel)) {
            return createProposalResponse(auth.caller, triggerId, {
              domain: 'roles',
              action: 'upsert',
              riskLevel,
              summary: existing ? `更新角色 @${candidate.name}` : `新增角色 @${candidate.name}`,
              diff: {
                items: diffItems,
                warnings: existing
                  ? ['后续派发给该角色的新工单将使用新配置（不影响运行中会话）']
                  : undefined,
                before: existing ?? null,
                after: candidate,
              },
              payload: { role: candidate },
              baseHash: currentDomainHash('roles') ?? undefined,
            })
          }

          const idx = existing ? c.roles.findIndex((r) => r.name === existing.name) : -1
          const next =
            idx >= 0 ? c.roles.map((r, i) => (i === idx ? candidate : r)) : [...c.roles, candidate]
          try {
            const updated = deps.setRoles(auth.caller.login, next)
            const saved = updated.find((r) => r.name === candidate.name) ?? candidate
            const receipt: ControlActionReceipt = {
              domain: 'roles',
              action: 'upsert',
              target: saved.name,
              summary: existing ? `已更新角色 @${saved.name}` : `已新增角色 @${saved.name}`,
              navSection: 'fleet',
            }
            recordDirectAudit(triggerId, auth.caller.login, receipt)
            return { ok: true, status: 'applied', role: saved, receipt }
          } catch (e) {
            return { ok: false, error: e instanceof Error ? e.message : String(e) }
          }
        }

        if (args.action === 'rename') {
          const from = stripAt(args.from ?? args.name)
          const to = stripAt(args.to)
          if (!from || !to) return { ok: false, error: 'from and to role names are required' }
          if (from === to) return { ok: false, error: 'from and to must be different' }
          const existing = c.roles.find((r) => r.name === from)
          if (!existing) return { ok: false, error: `role not found: ${from}` }
          if (c.roles.some((r) => r.name === to))
            return { ok: false, error: `role already exists: ${to}` }
          const ownedProjects = c.projects.filter((p) => p.ownerRole === from).map((p) => p.name)
          const warnings = ownedProjects.length
            ? [`将同步更新以下项目的 ownerRole：${ownedProjects.join('、')}`]
            : undefined
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'roles',
            action: 'rename',
            riskLevel: 'L2',
            summary: `重命名角色 @${from} → @${to}`,
            diff: {
              items: [{ field: 'name', before: `@${from}`, after: `@${to}` }],
              ...(warnings ? { warnings } : {}),
              before: existing,
              after: { ...existing, name: to },
            },
            payload: { from, to },
            baseHash: currentDomainHash('roles') ?? undefined,
          })
        }

        // delete
        const target = stripAt(args.name)
        if (!target) return { ok: false, error: 'role name is required' }
        const existing = c.roles.find((r) => r.name === target)
        if (!existing) return { ok: false, error: `role not found: ${target}` }
        const ownedProjects = c.projects.filter((p) => p.ownerRole === target).map((p) => p.name)
        const activeTickets = deps.inspect
          .tickets()
          .filter((t) => isTicketActive(t) && t.role === target)
          .map((t) => t.id)
        const warnings: string[] = []
        if (ownedProjects.length > 0) {
          warnings.push(`将清空以下项目的负责角色：${ownedProjects.join('、')}`)
        }
        if (activeTickets.length > 0) {
          warnings.push(
            `该角色仍有 ${activeTickets.length} 个进行中工单（${activeTickets.slice(0, 5).join(', ')}），确认后将强制删除`,
          )
        }
        return createProposalResponse(auth.caller, triggerId, {
          domain: 'roles',
          action: 'delete',
          riskLevel: 'L2',
          summary: `删除角色 @${target}`,
          diff: {
            items: [{ field: 'name', before: `@${target}`, after: '(删除)' }],
            ...(warnings.length ? { warnings } : {}),
            before: existing,
            after: null,
          },
          payload: { name: target, force: args.force === true || activeTickets.length > 0 },
          baseHash: currentDomainHash('roles') ?? undefined,
        })
      }

      const activeTickets = listVisibleTickets(auth.caller, { phase: LIVE_PHASES_FILTER })

      if (args.action === 'list') {
        const roles = c.roles.map((r) => ({
          name: r.name,
          ...(r.avatar ? { avatar: r.avatar } : {}),
          collaboration: r.collaboration,
          model: r.model,
          ...(r.thinkingLevel ? { thinkingLevel: r.thinkingLevel } : {}),
          workers: r.workers,
          ...(r.skills?.length ? { skills: r.skills } : {}),
          ...(r.maxRework !== undefined ? { maxRework: r.maxRework } : {}),
          ...(r.leadFirstAnswer !== undefined ? { leadFirstAnswer: r.leadFirstAnswer } : {}),
          ...(r.maxLeadAnswers !== undefined ? { maxLeadAnswers: r.maxLeadAnswers } : {}),
          ...(r.debugTools === true ? { debugTools: true } : {}),
          promptSummary: compactText(r.prompt, 240) ?? '',
          activeTicketCount: activeTickets.filter((t) => t.role === r.name).length,
        }))
        return {
          ok: true,
          ...(c.settings.defaultRole ? { defaultRole: c.settings.defaultRole } : {}),
          total: roles.length,
          roles,
        }
      }

      const targetName = stripAt(args.name)
      if (!targetName) return { ok: false, error: 'role name is required' }
      const role = c.roles.find(
        (r) => r.name === targetName || r.name.toLowerCase() === targetName.toLowerCase(),
      )
      if (!role) return { ok: false, error: `role not found: ${targetName}` }

      const ownedProjects = c.projects.filter((p) => p.ownerRole === role.name).map((p) => p.name)
      const roleActiveTickets = activeTickets.filter((t) => t.role === role.name)
      const promptTruncated = role.prompt.length > MAX_PROMPT_CHARS
      const prompt = promptTruncated
        ? `${role.prompt.slice(0, MAX_PROMPT_CHARS)}\n… (truncated)`
        : role.prompt

      return {
        ok: true,
        role: {
          name: role.name,
          ...(role.avatar ? { avatar: role.avatar } : {}),
          collaboration: role.collaboration,
          model: role.model,
          ...(role.thinkingLevel ? { thinkingLevel: role.thinkingLevel } : {}),
          workers: role.workers,
          ...(role.skills?.length ? { skills: role.skills } : {}),
          ...(role.maxRework !== undefined ? { maxRework: role.maxRework } : {}),
          ...(role.leadFirstAnswer !== undefined ? { leadFirstAnswer: role.leadFirstAnswer } : {}),
          ...(role.maxLeadAnswers !== undefined ? { maxLeadAnswers: role.maxLeadAnswers } : {}),
          ...(role.debugTools === true ? { debugTools: true } : {}),
          prompt,
          ...(promptTruncated ? { promptTruncated: true } : {}),
          ownedProjects,
          activeTicketCount: roleActiveTickets.length,
          activeTickets: roleActiveTickets.slice(0, 10).map((t) => summarizeTicket(t)),
        },
      }
    },

    async executors(triggerId, args) {
      const isWrite = args.action === 'upsert' || args.action === 'delete'
      const auth = authorize(triggerId, { requireAdmin: isWrite })
      if (!auth.ok) return { ...auth }

      if (isWrite) {
        if (!deps.setProfiles) {
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'profile editing is not enabled',
          }
        }
        const current = c.executor.profiles ?? []

        if (args.action === 'delete') {
          const id = args.id?.trim()
          if (!id) return { ok: false, error: 'profile id is required' }
          const existing = current.find((p) => p.id === id)
          if (!existing) return { ok: false, error: `profile not found: ${id}` }
          const referencingRoles = c.roles.filter((r) => r.workers.includes(id)).map((r) => r.name)
          if (referencingRoles.length > 0) {
            return {
              ok: false,
              status: 409,
              code: 'PROFILE_REFERENCED',
              error: `cannot delete profile ${id}: referenced by role(s) ${referencingRoles.join(', ')}`,
            }
          }
          const maskedExisting = existing.env
            ? { ...existing, env: maskProfileEnv(existing.env) }
            : existing
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'executors',
            action: 'delete',
            riskLevel: 'L2',
            summary: `删除执行器 Profile ${id}`,
            diff: {
              items: [{ field: 'id', before: id, after: '(删除)' }],
              before: maskedExisting,
              after: null,
            },
            payload: { id },
            baseHash: currentDomainHash('executors') ?? undefined,
          })
        }

        // upsert
        const id = args.id?.trim()
        if (!id) return { ok: false, error: 'profile id is required' }
        const existing = current.find((p) => p.id === id)
        const agent = args.agent?.trim() ?? existing?.agent ?? ''
        const providerName = args.providerName?.trim() ?? existing?.provider.name ?? ''
        const providerKind = args.providerKind?.trim() ?? existing?.provider.kind ?? 'approved_saas'
        const satisfies =
          args.satisfies !== undefined
            ? args.satisfies.map((s) => s.trim()).filter(Boolean)
            : (existing?.satisfies ?? [])
        if (!agent || !providerName || satisfies.length === 0) {
          return { ok: false, error: 'agent, providerName, and non-empty satisfies are required' }
        }
        let effort = existing?.effort
        if (args.effort !== undefined) {
          try {
            effort = parseThinkingLevel(args.effort, 'effort')
          } catch (e) {
            return { ok: false, error: e instanceof Error ? e.message : String(e) }
          }
        }
        const capabilities =
          args.capabilities !== undefined
            ? args.capabilities.map((x) => x.trim()).filter(Boolean)
            : existing?.capabilities
        const model = args.model !== undefined ? args.model.trim() || undefined : existing?.model
        const bin = args.bin !== undefined ? args.bin.trim() || undefined : existing?.bin
        const profileArgs =
          args.args !== undefined ? args.args.filter((a) => a.length > 0) : existing?.args
        const piProvider =
          args.piProvider !== undefined
            ? args.piProvider.trim() || undefined
            : agent === 'pi'
              ? existing?.piProvider
              : undefined

        const candidateBase: ProfileInfo = {
          id,
          agent,
          provider: { name: providerName, kind: providerKind },
          satisfies,
          ...(capabilities?.length ? { capabilities } : {}),
          ...(model ? { model } : {}),
          ...(effort ? { effort } : {}),
          ...(agent === 'claude_code' && existing?.permissionMode
            ? { permissionMode: existing.permissionMode }
            : {}),
          ...(agent === 'codex' && existing?.sandboxPolicy
            ? { sandboxPolicy: existing.sandboxPolicy }
            : {}),
          ...(bin ? { bin } : {}),
          ...(profileArgs?.length ? { args: profileArgs } : {}),
          ...(piProvider ? { piProvider } : {}),
          ...(existing?.maxConcurrent !== undefined
            ? { maxConcurrent: existing.maxConcurrent }
            : {}),
          ...(existing?.maxCostUsd !== undefined ? { maxCostUsd: existing.maxCostUsd } : {}),
          ...(existing?.maxTurns !== undefined ? { maxTurns: existing.maxTurns } : {}),
        }

        let riskLevel: ControlRiskLevel = 'L1'
        const diffItems: ControlProposalDiffItem[] = []
        if (!existing) {
          diffItems.push({ field: 'id', after: candidateBase.id })
          diffItems.push({ field: 'agent', after: candidateBase.agent })
          diffItems.push({ field: 'satisfies', after: candidateBase.satisfies.join(', ') })
        } else {
          const removedSatisfies = existing.satisfies.filter(
            (s) => !candidateBase.satisfies.includes(s),
          )
          if (
            existing.agent !== candidateBase.agent ||
            existing.provider.name !== candidateBase.provider.name ||
            existing.provider.kind !== candidateBase.provider.kind ||
            existing.model !== candidateBase.model ||
            existing.bin !== candidateBase.bin ||
            JSON.stringify(existing.args ?? []) !== JSON.stringify(candidateBase.args ?? []) ||
            removedSatisfies.length > 0
          ) {
            riskLevel = 'L2'
          }
          if (existing.agent !== candidateBase.agent)
            diffItems.push({ field: 'agent', before: existing.agent, after: candidateBase.agent })
          if ((existing.model ?? '') !== (candidateBase.model ?? '')) {
            diffItems.push({
              field: 'model',
              before: existing.model ?? '默认',
              after: candidateBase.model ?? '默认',
            })
          }
          if (existing.satisfies.join(',') !== candidateBase.satisfies.join(',')) {
            diffItems.push({
              field: 'satisfies',
              before: existing.satisfies.join(', '),
              after: candidateBase.satisfies.join(', '),
            })
          }
        }

        if (requiresProposal(auth.caller, riskLevel)) {
          const maskedBefore = existing
            ? existing.env
              ? { ...existing, env: maskProfileEnv(existing.env) }
              : existing
            : null
          const maskedAfter = existing?.env
            ? { ...candidateBase, env: maskProfileEnv(existing.env) }
            : candidateBase
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'executors',
            action: 'upsert',
            riskLevel,
            summary: existing
              ? `更新执行器 Profile ${candidateBase.id}`
              : `新增执行器 Profile ${candidateBase.id}`,
            diff: { items: diffItems, before: maskedBefore, after: maskedAfter },
            // Never store plaintext `env` in proposal payloads; existing.env is merged on apply.
            payload: { profile: candidateBase },
            baseHash: currentDomainHash('executors') ?? undefined,
          })
        }

        const toApply: ProfileInfo = existing?.env
          ? { ...candidateBase, env: { ...existing.env } }
          : candidateBase
        const idx = current.findIndex((p) => p.id === id)
        const next =
          idx >= 0 ? current.map((p, i) => (i === idx ? toApply : p)) : [...current, toApply]
        try {
          const updated = deps.setProfiles(auth.caller.login, next)
          const saved = updated.find((p) => p.id === id) ?? toApply
          const maskedSaved = saved.env ? { ...saved, env: maskProfileEnv(saved.env) } : saved
          const receipt: ControlActionReceipt = {
            domain: 'executors',
            action: 'upsert',
            target: saved.id,
            summary: existing ? `已更新执行器 ${saved.id}` : `已新增执行器 ${saved.id}`,
            navSection: 'executors',
          }
          recordDirectAudit(triggerId, auth.caller.login, receipt)
          return { ok: true, status: 'applied', profile: maskedSaved, receipt }
        } catch (e) {
          return { ok: false, error: e instanceof Error ? e.message : String(e) }
        }
      }

      if (args.action === 'probe') {
        if (!deps.probeRuntimes) return { ok: true, supported: false, runtimes: [] }
        const runtimes = await deps.probeRuntimes()
        return { ok: true, supported: true, runtimes }
      }

      const profiles = (c.executor.profiles ?? []).map((p) => ({
        ...p,
        ...(p.env ? { env: maskProfileEnv(p.env) } : {}),
        referencedByRoles: c.roles.filter((r) => r.workers.includes(p.id)).map((r) => r.name),
      }))
      return {
        ok: true,
        total: profiles.length,
        capabilityClasses: Object.keys(c.settings.placement.classes),
        profiles,
      }
    },

    async settings(triggerId, args) {
      const isWrite =
        args.action === 'set_main_model' ||
        args.action === 'set_auto_archive' ||
        args.action === 'pause' ||
        args.action === 'resume' ||
        args.action === 'reload_skills' ||
        args.action === 'set_confirm_mode'
      const auth = authorize(triggerId, { requireAdmin: isWrite })
      if (!auth.ok) return { ...auth }

      if (args.action === 'get') {
        const p = paused(c.db)
        return {
          ok: true,
          mainSessionModel: deps.getMainSessionModel(),
          ...(c.settings.defaultRole ? { defaultRole: c.settings.defaultRole } : {}),
          defaultClass: c.settings.defaultClass,
          autoArchiveDays: deps.getAutoArchiveDays(),
          controlConfirmMode: deps.proposals?.getConfirmMode() ?? 'tiered',
          paused: p
            ? { paused: true, by: p.by, ...(p.reason ? { reason: p.reason } : {}) }
            : { paused: false },
          capabilityClasses: Object.keys(c.settings.placement.classes),
        }
      }

      if (args.action === 'set_main_model') {
        if (!deps.setMainSessionModel) {
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'main session model switching is not enabled',
          }
        }
        const resolved = resolveModelRef(deps.modelCatalog, {
          model: args.model,
          provider: args.provider,
          modelId: args.modelId,
        })
        if (!resolved.ok) return { ok: false, error: resolved.error }
        let thinkingLevel: MainSessionModel['thinkingLevel']
        if (args.thinkingLevel !== undefined) {
          try {
            thinkingLevel = parseThinkingLevel(args.thinkingLevel, 'thinkingLevel')
          } catch (e) {
            return { ok: false, error: e instanceof Error ? e.message : String(e) }
          }
        }
        const current = deps.getMainSessionModel()
        const next: MainSessionModel = {
          provider: resolved.provider,
          modelId: resolved.modelId,
          ...(thinkingLevel ? { thinkingLevel } : {}),
        }
        const diffItems: ControlProposalDiffItem[] = [
          {
            field: 'mainSessionModel',
            before: current ? `${current.provider}/${current.modelId}` : '未配置',
            after: `${next.provider}/${next.modelId}`,
          },
        ]
        if ((current?.thinkingLevel ?? '') !== (next.thinkingLevel ?? '')) {
          diffItems.push({
            field: 'thinkingLevel',
            before: current?.thinkingLevel ?? '默认',
            after: next.thinkingLevel ?? '默认',
          })
        }
        return createProposalResponse(auth.caller, triggerId, {
          domain: 'settings',
          action: 'set_main_model',
          riskLevel: 'L2',
          summary: `切换主会话模型为 ${next.provider}/${next.modelId}`,
          diff: {
            items: diffItems,
            warnings: ['确认后将热切换主会话调度模型并写入配置'],
            before: current,
            after: next,
          },
          payload: { model: next },
          baseHash: currentDomainHash('settings') ?? undefined,
        })
      }

      if (args.action === 'set_auto_archive') {
        if (!deps.setAutoArchiveDays) {
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'settings editing is not enabled',
          }
        }
        const rawDays = args.autoArchiveDays
        if (
          typeof rawDays !== 'number' ||
          !Number.isFinite(rawDays) ||
          rawDays < 0 ||
          rawDays > 3650
        ) {
          return { ok: false, error: 'autoArchiveDays must be a finite number between 0 and 3650' }
        }
        const days = Math.round(rawDays)
        const prevDays = deps.getAutoArchiveDays()
        if (requiresProposal(auth.caller, 'L1')) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'settings',
            action: 'set_auto_archive',
            riskLevel: 'L1',
            summary: days === 0 ? '关闭已结束工单自动归档' : `设置自动归档周期为 ${days} 天`,
            diff: {
              items: [{ field: 'autoArchiveDays', before: `${prevDays} 天`, after: `${days} 天` }],
              before: { autoArchiveDays: prevDays },
              after: { autoArchiveDays: days },
            },
            payload: { autoArchiveDays: days },
            baseHash: currentDomainHash('settings') ?? undefined,
          })
        }
        const saved = deps.setAutoArchiveDays(auth.caller.login, days)
        const receipt: ControlActionReceipt = {
          domain: 'settings',
          action: 'set_auto_archive',
          summary: saved === 0 ? '已关闭自动归档' : `已设置自动归档周期为 ${saved} 天`,
          navSection: 'general',
        }
        recordDirectAudit(triggerId, auth.caller.login, receipt)
        return { ok: true, status: 'applied', autoArchiveDays: saved, receipt }
      }

      if (args.action === 'pause' || args.action === 'resume') {
        if (!deps.setPaused) {
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'pause control is not enabled',
          }
        }
        const on = args.action === 'pause'
        const reason = args.reason?.trim() || undefined
        const curPaused = paused(c.db)
        return createProposalResponse(auth.caller, triggerId, {
          domain: 'settings',
          action: args.action,
          riskLevel: 'L2',
          summary: on ? `全局暂停 Hub 派发${reason ? `（${reason}）` : ''}` : '恢复 Hub 全局派发',
          diff: {
            items: [
              {
                field: 'paused',
                before: curPaused ? '已暂停' : '运行中',
                after: on ? '已暂停' : '运行中',
              },
              ...(reason ? [{ field: 'reason', after: reason }] : []),
            ],
            warnings: [
              on ? '暂停后将不再自动派发新任务，直到手动恢复' : '恢复后排队中的任务将立即恢复派发',
            ],
            before: { paused: Boolean(curPaused) },
            after: { paused: on, ...(reason ? { reason } : {}) },
          },
          payload: { ...(reason ? { reason } : {}) },
          baseHash: currentDomainHash('settings') ?? undefined,
        })
      }

      if (args.action === 'reload_skills') {
        if (!deps.reloadSkills) {
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'skill reloading is not enabled',
          }
        }
        if (requiresProposal(auth.caller, 'L1')) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'settings',
            action: 'reload_skills',
            riskLevel: 'L1',
            summary: '热重载本机技能目录',
            diff: { items: [{ field: 'skills', after: '重新扫描并加载本机 skills 目录' }] },
            payload: {},
            baseHash: currentDomainHash('settings') ?? undefined,
          })
        }
        const skills = await deps.reloadSkills(auth.caller.login)
        const receipt: ControlActionReceipt = {
          domain: 'settings',
          action: 'reload_skills',
          summary: `已热重载本地技能（共 ${skills.length} 项）`,
          navSection: 'skills',
        }
        recordDirectAudit(triggerId, auth.caller.login, receipt)
        return { ok: true, status: 'applied', total: skills.length, skills, receipt }
      }

      if (args.action === 'set_confirm_mode') {
        if (!deps.proposals)
          return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'proposals unavailable' }
        const mode = args.mode
        if (mode !== 'tiered' && mode !== 'strict') {
          return { ok: false, error: 'mode must be "tiered" or "strict"' }
        }
        const prevMode = deps.proposals.getConfirmMode()
        // Downgrading from strict -> tiered requires L2 confirmation to prevent silent security weakening.
        const riskLevel: ControlRiskLevel = prevMode === 'strict' && mode === 'tiered' ? 'L2' : 'L1'
        if (requiresProposal(auth.caller, riskLevel)) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'settings',
            action: 'set_confirm_mode',
            riskLevel,
            summary: mode === 'strict' ? '开启严格确认模式' : '切换为分级确认模式',
            diff: {
              items: [{ field: 'controlConfirmMode', before: prevMode, after: mode }],
              ...(riskLevel === 'L2'
                ? { warnings: ['切换后，常规低风险配置变更将直接生效并附回执，不再逐项弹出确认'] }
                : {}),
              before: { controlConfirmMode: prevMode },
              after: { controlConfirmMode: mode },
            },
            payload: { mode },
            baseHash: currentDomainHash('settings') ?? undefined,
          })
        }
        const saved = deps.proposals.setConfirmMode(auth.caller.login, mode, {
          triggerId,
          via: 'conversational_control',
        })
        const receipt: ControlActionReceipt = {
          domain: 'settings',
          action: 'set_confirm_mode',
          summary: saved === 'strict' ? '已开启严格确认模式' : '已切换为分级确认模式',
          navSection: 'general',
        }
        deps.proposals.recordReceipt(triggerId, receipt)
        return { ok: true, status: 'applied', controlConfirmMode: saved, receipt }
      }

      if (args.action === 'list_models') {
        const catalog = deps.modelCatalog
        if (!catalog) return { ok: true, defaultModel: null, providers: [] }
        return {
          ok: true,
          defaultModel: catalog.defaultModel ?? null,
          providers: catalog.providers.map((prov) => ({
            id: prov.id,
            name: prov.name,
            models: prov.models.slice(0, 50).map((m) => ({
              id: m.id,
              name: m.name,
              ...(m.contextWindow !== undefined ? { contextWindow: m.contextWindow } : {}),
            })),
            ...(prov.models.length > 50
              ? { truncated: true, totalModels: prov.models.length }
              : {}),
          })),
        }
      }

      if (args.action === 'list_skills') {
        const skills = deps.listSkills()
        return { ok: true, total: skills.length, skills }
      }

      const skillName = args.skillName?.trim()
      if (!skillName) return { ok: false, error: 'skillName is required' }
      const relPath = args.relPath?.trim() || 'SKILL.md'
      const file = await deps.readSkillFile(skillName, relPath)
      if (!file) return { ok: false, error: `skill file not found: ${skillName}/${relPath}` }
      const bytes = Buffer.byteLength(file.content, 'utf8')
      const truncated = bytes > MAX_SKILL_BYTES
      const content = truncated
        ? `${file.content.slice(0, MAX_SKILL_BYTES)}\n… (truncated)`
        : file.content
      return {
        ok: true,
        skill: {
          name: file.name,
          relPath: file.path,
          bytes,
          truncated,
          content,
        },
      }
    },

    cron(triggerId, args) {
      const isWrite =
        args.action === 'upsert' || args.action === 'delete' || args.action === 'run_now'
      const auth = authorize(triggerId, { requireAdmin: isWrite })
      if (!auth.ok) return { ...auth }

      if (args.action === 'list') {
        const jobs = deps.listCronJobs()
        return { ok: true, total: jobs.length, jobs }
      }

      if (args.action === 'upsert') {
        if (!deps.saveCronJob)
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'cron editing is not enabled',
          }
        const jobName = args.job?.trim()
        if (!jobName) return { ok: false, error: 'job name is required' }
        const renameFrom = args.renameFrom?.trim() || undefined
        const existing = deps.listCronJobs().find((j) => j.job === (renameFrom ?? jobName))
        const role = args.role !== undefined ? stripAt(args.role) : existing?.role
        const project = args.project !== undefined ? stripAt(args.project) : existing?.project
        const candidate: CronJob = {
          job: jobName,
          enabled: args.enabled !== undefined ? args.enabled : (existing?.enabled ?? true),
          ...(args.prompt !== undefined
            ? { prompt: args.prompt }
            : existing?.prompt
              ? { prompt: existing.prompt }
              : {}),
          ...(role ? { role } : {}),
          ...(project ? { project } : {}),
          ...(args.ticketMode !== undefined
            ? { ticketMode: args.ticketMode }
            : existing?.ticketMode
              ? { ticketMode: existing.ticketMode }
              : {}),
          ...(args.at !== undefined ? { at: args.at } : existing?.at ? { at: existing.at } : {}),
          ...(args.everyMs !== undefined
            ? { every_ms: args.everyMs }
            : existing?.every_ms !== undefined
              ? { every_ms: existing.every_ms }
              : {}),
          ...(args.weekdays !== undefined
            ? { weekdays: args.weekdays }
            : existing?.weekdays
              ? { weekdays: existing.weekdays }
              : {}),
          ...(args.timezone !== undefined
            ? { timezone: args.timezone }
            : existing?.timezone
              ? { timezone: existing.timezone }
              : {}),
          ...(args.cron !== undefined
            ? { cron: args.cron }
            : existing?.cron
              ? { cron: existing.cron }
              : {}),
        }
        try {
          validateCronJob(candidate, 'cron')
        } catch (e) {
          return { ok: false, error: e instanceof Error ? e.message : String(e) }
        }
        if (
          candidate.role &&
          c.roles.length > 0 &&
          !c.roles.some((r) => r.name === candidate.role)
        ) {
          return { ok: false, error: `unknown role "${candidate.role}"` }
        }
        if (
          candidate.project &&
          !findProjectByRef(c.projects, { id: candidate.project, name: candidate.project })
        ) {
          return { ok: false, error: `unknown project "${candidate.project}"` }
        }
        const diffItems: ControlProposalDiffItem[] = [
          { field: 'job', ...(existing ? { before: existing.job } : {}), after: candidate.job },
          {
            field: 'enabled',
            ...(existing ? { before: String(existing.enabled !== false) } : {}),
            after: String(candidate.enabled !== false),
          },
        ]
        if (requiresProposal(auth.caller, 'L1')) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'cron',
            action: 'upsert',
            riskLevel: 'L1',
            summary: existing ? `更新定时任务 ${candidate.job}` : `新增定时任务 ${candidate.job}`,
            diff: { items: diffItems, before: existing ?? null, after: candidate },
            payload: { job: candidate, ...(renameFrom ? { renameFrom } : {}) },
            baseHash: currentDomainHash('cron') ?? undefined,
          })
        }
        try {
          const jobs = deps.saveCronJob(
            auth.caller.login,
            candidate,
            renameFrom ? { renameFrom } : undefined,
          )
          const receipt: ControlActionReceipt = {
            domain: 'cron',
            action: 'upsert',
            target: candidate.job,
            summary: existing
              ? `已更新定时任务 ${candidate.job}`
              : `已新增定时任务 ${candidate.job}`,
            navSection: 'cron',
          }
          recordDirectAudit(triggerId, auth.caller.login, receipt)
          return {
            ok: true,
            status: 'applied',
            job: jobs.find((j) => j.job === candidate.job) ?? candidate,
            receipt,
          }
        } catch (e) {
          return { ok: false, error: e instanceof Error ? e.message : String(e) }
        }
      }

      const jobName = args.job?.trim()
      if (!jobName) return { ok: false, error: 'job name is required' }
      const existing = deps.listCronJobs().find((j) => j.job === jobName)
      if (!existing) return { ok: false, error: `cron job not found: ${jobName}` }

      if (args.action === 'delete') {
        if (!deps.deleteCronJob)
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'cron editing is not enabled',
          }
        return createProposalResponse(auth.caller, triggerId, {
          domain: 'cron',
          action: 'delete',
          riskLevel: 'L2',
          summary: `删除定时任务 ${jobName}`,
          diff: {
            items: [{ field: 'job', before: jobName, after: '(删除)' }],
            before: existing,
            after: null,
          },
          payload: { job: jobName },
          baseHash: currentDomainHash('cron') ?? undefined,
        })
      }

      // run_now
      if (!deps.runCronJobNow)
        return {
          ok: false,
          status: 501,
          code: 'UNSUPPORTED',
          error: 'cron execution is not enabled',
        }
      return createProposalResponse(auth.caller, triggerId, {
        domain: 'cron',
        action: 'run_now',
        riskLevel: 'L2',
        summary: `立即触发定时任务 ${jobName}`,
        diff: {
          items: [
            { field: 'job', after: jobName },
            ...(existing.role ? [{ field: 'role', after: `@${existing.role}` }] : []),
            ...(existing.project ? [{ field: 'project', after: `@${existing.project}` }] : []),
          ],
          warnings: ['确认后将立即产生一次定时任务触发并派发执行'],
        },
        payload: { job: jobName },
      })
    },

    async hooks(triggerId, args) {
      const isWrite =
        args.action === 'upsert' || args.action === 'delete' || args.action === 'retry'
      const auth = authorize(triggerId, { requireAdmin: isWrite })
      if (!auth.ok) return { ...auth }

      if (args.action === 'list') {
        const projectName = stripAt(args.project)
        const projectId = args.projectId?.trim() || undefined
        const list = deps.listHooks
          ? deps.listHooks({
              ...(projectId ? { projectId } : {}),
              ...(projectName ? { project: projectName } : {}),
              by: { login: auth.caller.login, admin: auth.caller.admin },
            })
          : [...(c.lifecycleHooks ?? [])]
        const hooks = args.scope ? list.filter((h) => h.scope === args.scope) : list
        return {
          ok: true,
          configurable: Boolean(deps.hooksConfigurable),
          total: hooks.length,
          hooks,
        }
      }

      if (args.action === 'runs') {
        if (!deps.listHookRuns) {
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'hook run history is not enabled on this hub',
          }
        }
        if (
          args.status !== undefined &&
          !(HOOK_RUN_STATUSES as readonly string[]).includes(args.status)
        ) {
          return {
            ok: false,
            error: `invalid status; expected one of: ${HOOK_RUN_STATUSES.join(', ')}`,
          }
        }
        let projectId = args.projectId?.trim() || undefined
        const projectName = stripAt(args.project)
        if (!projectId && projectName) {
          const matched = findProjectByRef(c.projects, { id: projectName, name: projectName })
          if (!matched?.id) return { ok: true, total: 0, runs: [] }
          projectId = matched.id
        }
        const limit = clamp(args.limit, 20, 1, MAX_LIST_LIMIT)
        const runs = deps.listHookRuns({
          ...(args.planId !== undefined ? { planId: args.planId } : {}),
          ...(args.hookId?.trim() ? { hookId: args.hookId.trim() } : {}),
          ...(projectId ? { projectId } : {}),
          ...(args.status ? { status: args.status } : {}),
          by: { login: auth.caller.login, admin: auth.caller.admin },
          limit,
        })
        return { ok: true, total: runs.length, runs }
      }

      if (args.action === 'run_log') {
        if (!deps.readHookRunLog) {
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'hook log reading is not enabled on this hub',
          }
        }
        const runId = (args.runId ?? args.id)?.trim()
        if (!runId) return { ok: false, error: 'runId is required' }
        const tailBytes = clamp(args.tailBytes, 8192, 256, 16_384)
        const out = await deps.readHookRunLog(runId, {
          tailBytes,
          by: { login: auth.caller.login, admin: auth.caller.admin },
        })
        if (!out.ok) {
          return {
            ok: false,
            status: out.status,
            code:
              out.status === 403 ? 'FORBIDDEN' : out.status === 404 ? 'NOT_FOUND' : 'UNSUPPORTED',
            error: out.error,
          }
        }
        return { ...out }
      }

      if (args.action === 'upsert') {
        if (!deps.saveHook || deps.hooksConfigurable === false) {
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'hooks editing is not enabled on this hub',
          }
        }
        const id = args.id?.trim()
        if (!id) return { ok: false, error: 'hook id is required' }
        const renameFrom = args.renameFrom?.trim() || undefined
        const cur = deps.listHooks ? deps.listHooks() : [...(c.lifecycleHooks ?? [])]
        const targetId = renameFrom ?? id
        const idx = cur.findIndex((h) => h.id === targetId)
        const existing = idx >= 0 ? cur[idx] : undefined
        const scope: HookScope = args.scope ?? existing?.scope ?? 'project'
        const hasProjectInput = args.project !== undefined || args.projectId !== undefined
        const projectName = hasProjectInput ? stripAt(args.project) : existing?.project
        const projectId = hasProjectInput
          ? args.projectId?.trim() || undefined
          : existing?.projectId
        const rawVars = args.vars !== undefined ? sanitizeHookVars(args.vars) : existing?.vars
        const rawCandidate: HookConfig = {
          id,
          name: args.name !== undefined ? args.name : (existing?.name ?? ''),
          enabled: args.enabled !== undefined ? args.enabled : (existing?.enabled ?? true),
          scope,
          ...(scope === 'project' && projectId ? { projectId } : {}),
          ...(scope === 'project' && projectName ? { project: projectName } : {}),
          on: args.on !== undefined ? args.on : (existing?.on ?? []),
          priority:
            args.priority !== undefined
              ? args.priority
              : (existing?.priority ?? DEFAULT_HOOK_PRIORITY),
          action: {
            type: 'command',
            command: args.command !== undefined ? args.command : (existing?.action.command ?? ''),
            cwd: args.cwd !== undefined ? args.cwd : (existing?.action.cwd ?? 'project'),
            timeoutMs:
              args.timeoutMs !== undefined
                ? args.timeoutMs
                : (existing?.action.timeoutMs ?? DEFAULT_HOOK_TIMEOUT_MS),
          },
          visibility: args.visibility ?? existing?.visibility ?? 'summary',
          ...(rawVars && Object.keys(rawVars).length > 0 ? { vars: rawVars } : {}),
        }
        const nextRaw =
          idx >= 0 ? cur.map((h, i) => (i === idx ? rawCandidate : h)) : [...cur, rawCandidate]
        let candidate: HookConfig
        try {
          const validated = validateHooks(nextRaw, c.projects, 'hooks')
          candidate = validated.find((h) => h.id === id)!
        } catch (e) {
          return { ok: false, error: e instanceof Error ? e.message : String(e) }
        }
        const diffItems: ControlProposalDiffItem[] = [
          { field: 'id', ...(existing ? { before: existing.id } : {}), after: candidate.id },
          {
            field: 'name',
            ...(existing ? { before: existing.name } : {}),
            after: candidate.name,
          },
          {
            field: 'scope',
            ...(existing ? { before: existing.scope } : {}),
            after: candidate.scope,
          },
          ...(existing?.project || existing?.projectId || candidate.project || candidate.projectId
            ? [
                {
                  field: 'project',
                  ...(existing?.project || existing?.projectId
                    ? { before: existing.project ?? existing.projectId }
                    : {}),
                  ...(candidate.project || candidate.projectId
                    ? { after: candidate.project ?? candidate.projectId }
                    : {}),
                },
              ]
            : []),
          {
            field: 'on',
            ...(existing ? { before: existing.on.join(', ') } : {}),
            after: candidate.on.join(', '),
          },
          {
            field: 'command',
            ...(existing ? { before: existing.action.command } : {}),
            after: candidate.action.command,
          },
          {
            field: 'cwd',
            ...(existing?.action.cwd ? { before: existing.action.cwd } : {}),
            after: candidate.action.cwd ?? 'project',
          },
          {
            field: 'timeoutMs',
            ...(existing?.action.timeoutMs !== undefined
              ? { before: String(existing.action.timeoutMs) }
              : {}),
            after: String(candidate.action.timeoutMs ?? DEFAULT_HOOK_TIMEOUT_MS),
          },
          {
            field: 'visibility',
            ...(existing ? { before: existing.visibility } : {}),
            after: candidate.visibility,
          },
          {
            field: 'enabled',
            ...(existing ? { before: String(existing.enabled) } : {}),
            after: String(candidate.enabled),
          },
          {
            field: 'priority',
            ...(existing ? { before: String(existing.priority) } : {}),
            after: String(candidate.priority),
          },
          ...(existing?.vars || candidate.vars
            ? [
                {
                  field: 'vars',
                  ...(existing?.vars ? { before: JSON.stringify(existing.vars) } : {}),
                  ...(candidate.vars ? { after: JSON.stringify(candidate.vars) } : {}),
                },
              ]
            : []),
        ]
        // Always require explicit L2 human confirmation for shell hooks.
        return createProposalResponse(auth.caller, triggerId, {
          domain: 'hooks',
          action: 'upsert',
          riskLevel: 'L2',
          summary: existing
            ? `更新生命周期钩子 ${candidate.id}`
            : `新增生命周期钩子 ${candidate.id}`,
          diff: {
            items: diffItems,
            before: existing ?? null,
            after: candidate,
            warnings: ['确认后该 Shell 命令将在匹配的计划生命周期事件自动执行'],
          },
          payload: { hook: candidate, ...(renameFrom ? { renameFrom } : {}) },
          baseHash: currentDomainHash('hooks') ?? undefined,
        })
      }

      if (args.action === 'delete') {
        if (!deps.deleteHook || deps.hooksConfigurable === false) {
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'hooks editing is not enabled on this hub',
          }
        }
        const id = args.id?.trim()
        if (!id) return { ok: false, error: 'hook id is required' }
        const cur = deps.listHooks ? deps.listHooks() : [...(c.lifecycleHooks ?? [])]
        const existing = cur.find((h) => h.id === id)
        if (!existing)
          return { ok: false, status: 404, code: 'NOT_FOUND', error: `hook not found: ${id}` }
        return createProposalResponse(auth.caller, triggerId, {
          domain: 'hooks',
          action: 'delete',
          riskLevel: 'L2',
          summary: `删除生命周期钩子 ${id}`,
          diff: {
            items: [
              { field: 'id', before: existing.id, after: '(删除)' },
              { field: 'name', before: existing.name, after: '(删除)' },
            ],
            before: existing,
            after: null,
          },
          payload: { id },
          baseHash: currentDomainHash('hooks') ?? undefined,
        })
      }

      // retry
      if (!deps.retryHookRun) {
        return {
          ok: false,
          status: 501,
          code: 'UNSUPPORTED',
          error: 'hook retry is not enabled on this hub',
        }
      }
      const runId = (args.runId ?? args.id)?.trim()
      if (!runId) return { ok: false, error: 'runId is required' }
      const orig = getHookRunById(c.db, runId)
      if (!orig) {
        return { ok: false, status: 404, code: 'NOT_FOUND', error: `no such hook run ${runId}` }
      }
      if (orig.status === 'pending' || orig.status === 'running') {
        return {
          ok: false,
          status: 409,
          code: 'CONFLICT',
          error: `hook run ${runId} is still ${orig.status}`,
        }
      }
      return createProposalResponse(auth.caller, triggerId, {
        domain: 'hooks',
        action: 'retry',
        riskLevel: 'L2',
        summary: `重试生命周期钩子 ${orig.hookId}（${runId}）`,
        diff: {
          items: [
            { field: 'runId', after: runId },
            { field: 'hookId', after: orig.hookId },
            { field: 'command', after: orig.command },
            { field: 'cwd', after: orig.cwd },
          ],
          warnings: ['确认后该 Shell 命令将在匹配的计划生命周期事件自动执行'],
        },
        payload: { runId },
      })
    },

    async integrations(triggerId, args) {
      const isWrite =
        args.action === 'upsert' || args.action === 'delete' || args.action === 'grant_access'
      const auth = authorize(triggerId, { requireAdmin: isWrite })
      if (!auth.ok) return { ...auth }
      if (!c.integrations) {
        return {
          ok: false,
          status: 501,
          code: 'UNSUPPORTED',
          error: 'integrations are not configured on this hub',
        }
      }
      if (args.action === 'list') {
        return { ok: true, integrations: c.integrations.list(), drivers: c.integrations.drivers() }
      }
      const id = args.id?.trim().toLowerCase() ?? ''
      if (args.action === 'get') {
        if (!id) return { ok: false, error: 'id is required' }
        const found = c.integrations.get(id)
        return found
          ? { ok: true, integration: found }
          : { ok: false, error: `integration not found: ${id}` }
      }
      if (args.action === 'test') {
        if (!id) return { ok: false, error: 'id is required' }
        const res = await c.integrations.testConnection({ id })
        return { ...res }
      }
      if (args.action === 'grant_access') {
        if (!id) return { ok: false, error: 'id is required' }
        const existing = c.integrations.get(id)
        if (!existing) return { ok: false, error: `integration not found: ${id}` }
        const roleName = stripAt(args.grantToRole)
        const items: ControlProposalDiffItem[] = [{ field: 'integration', after: id }]
        if (args.enabled === true)
          items.push({ field: 'enabled', before: String(existing.enabled), after: 'true' })
        if (args.accessMode)
          items.push({
            field: 'accessMode',
            before: String(existing.settings.accessMode ?? 'read_only'),
            after: args.accessMode,
          })
        if (roleName) items.push({ field: 'grantToRole', after: `@${roleName}` })
        return createProposalResponse(auth.caller, triggerId, {
          domain: 'integrations',
          action: 'grant_access',
          riskLevel: 'L2',
          summary: `批准外部接入权限：${existing.name} (${id})`,
          diff: {
            items,
            ...(args.reason ? { warnings: [args.reason] } : {}),
          },
          payload: {
            integrationId: id,
            ...(args.enabled === true ? { enableServer: true } : {}),
            ...(args.accessMode ? { accessMode: args.accessMode } : {}),
            ...(roleName ? { grantToRole: roleName } : {}),
          },
        })
      }
      if (args.action === 'delete') {
        if (!id) return { ok: false, error: 'id is required' }
        const existing = c.integrations.get(id)
        if (!existing) return { ok: false, error: `integration not found: ${id}` }
        return createProposalResponse(auth.caller, triggerId, {
          domain: 'integrations',
          action: 'delete',
          riskLevel: 'L2',
          summary: `删除外部接入 ${existing.name} (${id})`,
          diff: { items: [{ field: 'id', before: id, after: '(删除)' }] },
          payload: { id },
        })
      }
      // upsert
      const kind = args.kind ?? 'mcp'
      const rawCfg = {
        id,
        kind,
        name: args.name?.trim() || id,
        enabled: args.enabled ?? true,
        settings:
          kind === 'mcp'
            ? {
                transport: args.transport ?? 'stdio',
                ...(args.command ? { command: args.command } : {}),
                ...(args.args?.length ? { args: args.args } : {}),
                ...(args.url ? { url: args.url } : {}),
                accessMode: args.accessMode ?? 'read_only',
                ...(args.allowedTools?.length ? { allowedTools: args.allowedTools } : {}),
                ...(args.blockedTools?.length ? { blockedTools: args.blockedTools } : {}),
              }
            : {
                ...(args.command ? { command: args.command } : {}),
                ...(args.args?.length ? { args: args.args } : {}),
              },
      }
      let validated: IntegrationConfig
      try {
        validated = validateIntegrationConfig(rawCfg)
      } catch (e) {
        return { ok: false, error: e instanceof Error ? e.message : String(e) }
      }
      return createProposalResponse(auth.caller, triggerId, {
        domain: 'integrations',
        action: 'upsert',
        riskLevel: 'L2',
        summary: `保存外部接入 ${validated.name} (${validated.id})`,
        diff: {
          items: [
            { field: 'id', after: validated.id },
            { field: 'kind', after: validated.kind },
          ],
        },
        payload: { config: validated },
      })
    },

    async tickets(triggerId, args) {
      const auth = authorize(triggerId)
      if (!auth.ok) return { ...auth }

      if (args.action === 'search') {
        const group = args.phaseGroup ?? 'all'
        const projectFilter = stripAt(args.project)?.toLowerCase()
        const roleFilter = stripAt(args.role)?.toLowerCase()
        const query = args.query?.trim().toLowerCase()
        const limit = clamp(args.limit, 15, 1, MAX_LIST_LIMIT)

        const includeArchived = group === 'all' || group === 'archived'
        const phaseFilter = phaseFilterForGroup(group)
        const candidates = listVisibleTickets(auth.caller, {
          ...(includeArchived ? { includeArchived: true } : {}),
          ...(phaseFilter ? { phase: phaseFilter } : {}),
          ...(projectFilter ? { project: projectFilter } : {}),
        })
          .filter((t) => matchesPhaseGroup(t, group))
          .filter((t) => {
            if (!projectFilter) return true
            return (
              t.project?.toLowerCase() === projectFilter || t.scope?.toLowerCase() === projectFilter
            )
          })
          .filter((t) => (!roleFilter ? true : t.role?.toLowerCase() === roleFilter))
          .filter((t) => (args.planId !== undefined ? t.planId === args.planId : true))
          .filter((t) => {
            if (!query) return true
            const hay = [
              t.id,
              t.title ?? '',
              t.shortName,
              t.statusDetail ?? '',
              t.project ?? '',
              t.role ?? '',
            ]
              .join(' ')
              .toLowerCase()
            return hay.includes(query)
          })
        const lastActiveById = ticketLastActiveMap(c, candidates)
        const matched = candidates
          .map((t) => ({ ticket: t, lastActiveAt: lastActiveById.get(t.id) ?? 0 }))
          .filter(({ lastActiveAt }) => {
            if (args.sinceMs !== undefined && lastActiveAt < args.sinceMs) return false
            if (args.untilMs !== undefined && lastActiveAt > args.untilMs) return false
            return true
          })
          .sort((a, b) => b.lastActiveAt - a.lastActiveAt || b.ticket.id.localeCompare(a.ticket.id))

        const page = matched.slice(0, limit)
        return {
          ok: true,
          total: matched.length,
          hasMore: matched.length > limit,
          items: page.map(({ ticket, lastActiveAt }) => summarizeTicket(ticket, lastActiveAt)),
        }
      }

      if (args.action === 'feedback') {
        if (!deps.addFeedback)
          return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'feedback is not enabled' }
        const ref = (args.ref ?? args.ticketId)?.trim()
        if (!ref) return { ok: false, error: 'ticketId or ref is required' }
        const label = args.label
        if (!label || !FEEDBACK_LABELS.includes(label)) {
          return { ok: false, error: `label must be one of: ${FEEDBACK_LABELS.join(', ')}` }
        }
        const maybeTicket = deps.inspect.ticket(ref)
        if (maybeTicket && !canAccessTicket(c.db, maybeTicket.id, auth.caller)) {
          return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
        }
        if (!maybeTicket && !auth.caller.admin) {
          return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
        }
        const note = args.note?.trim() || undefined
        if (requiresProposal(auth.caller, 'L1')) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'tickets',
            action: 'feedback',
            riskLevel: 'L1',
            summary: `为 ${ref} 提交决策反馈（${label}）`,
            diff: {
              items: [
                { field: 'label', after: label },
                ...(note ? [{ field: 'note', after: note }] : []),
              ],
            },
            payload: { ref, label, ...(note ? { note } : {}) },
          })
        }
        const out = deps.addFeedback(ref, label, auth.caller.login, note)
        if (!out)
          return {
            ok: false,
            status: 404,
            code: 'NOT_FOUND',
            error: `decision/ticket not found: ${ref}`,
          }
        const receipt: ControlActionReceipt = {
          domain: 'tickets',
          action: 'feedback',
          target: out.ticketId ?? out.triggerId,
          summary: `已提交决策反馈（${label}）`,
        }
        recordDirectAudit(triggerId, auth.caller.login, receipt)
        return { ok: true, status: 'applied', ...out, receipt }
      }

      const ticketId = args.ticketId?.trim()
      if (!ticketId) return { ok: false, error: 'ticketId is required' }
      const ticket = deps.inspect.ticket(ticketId)
      if (!ticket) return { ok: false, error: `ticket not found: ${ticketId}` }
      if (!canAccessTicket(c.db, ticket.id, auth.caller)) {
        return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
      }

      if (args.action === 'control') {
        const op = args.op
        if (!op)
          return {
            ok: false,
            error: 'op is required (stop|retry|close|reopen|archive|unarchive|start|set_deps)',
          }
        const reason = args.reason?.trim() || undefined
        const dependsOn = args.dependsOn?.map((s) => s.trim()).filter(Boolean)
        const isWorking = ticket.phase === 'working' || ticket.phase === 'working/queued'
        const riskLevel: ControlRiskLevel =
          op === 'stop' || (op === 'retry' && isWorking) ? 'L2' : 'L1'
        if (requiresProposal(auth.caller, riskLevel)) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'tickets',
            action: 'control',
            riskLevel,
            summary: `${op === 'stop' ? '停止运行中工单' : `对工单执行 ${op}`} ${ticket.id}`,
            diff: {
              items: [
                { field: 'ticket', after: `${ticket.id} (${ticket.title ?? ticket.shortName})` },
                { field: 'op', before: ticket.phase, after: op },
                ...(reason ? [{ field: 'reason', after: reason }] : []),
                ...(dependsOn ? [{ field: 'dependsOn', after: dependsOn.join(', ') || '无' }] : []),
              ],
              ...(op === 'stop'
                ? { warnings: ['将中止当前运行中的 Agent 会话并将工单转入待补充状态'] }
                : {}),
            },
            payload: {
              ticketId: ticket.id,
              op,
              ...(reason ? { reason } : {}),
              ...(dependsOn ? { dependsOn } : {}),
            },
          })
        }
        const outcome = executeTicketControl(ticket.id, op, auth.caller, {
          reason,
          dependsOn,
          triggerId,
        })
        if (!outcome.ok) return { ...outcome }
        if (outcome.receipt) recordDirectAudit(triggerId, auth.caller.login, outcome.receipt)
        deps.uiActions?.recordLink(triggerId, {
          kind: 'open_ticket',
          label: `${ticket.id} ${ticket.title ?? ticket.shortName}`.slice(0, 48),
          payload: { ticketId: ticket.id },
        })
        return {
          ok: true,
          status: 'applied',
          ...(outcome.result ?? {}),
          ...(outcome.receipt ? { receipt: outcome.receipt } : {}),
        }
      }

      if (args.action === 'get') {
        const placement =
          getTicketPlacementRaw<{ workspace?: { path?: string }; initiator?: string }>(
            c.db,
            ticket.id,
          ) ?? undefined
        const workspaceDir =
          placement?.workspace?.path ??
          (!ticket.project && c.executor.scratchRoot
            ? join(expandHome(c.executor.scratchRoot.trim()), ticket.shortName)
            : undefined)
        const deliverables = deps.inspect.deliverables(ticket.id)

        const inputRows = listRecentTicketInputs(c.db, ticket.id, 10)
        const inputs = inputRows.map((r) => {
          const parsed = JSON.parse(r.item) as { author?: string; source?: string; text?: string }
          return {
            id: r.id,
            ...(parsed.author ? { author: parsed.author } : {}),
            ...(parsed.source ? { source: parsed.source } : {}),
            text: compactText(parsed.text, 300) ?? '',
          }
        })

        const replyRows = listSentOutboxForTicket(c.db, ticket.id, { limitDesc: 10 })
        const messages = replyRows.map((r) => ({
          id: r.id,
          at: r.at,
          text: compactText(r.body, 400) ?? '',
        }))

        return {
          ok: true,
          ticket: {
            ...ticket,
            ...(workspaceDir ? { workspaceDir } : {}),
            ...(placement?.initiator ? { initiator: placement.initiator } : {}),
          },
          deliverables: deliverables.slice(0, 10),
          inputs,
          messages,
        }
      }

      // diagnostics
      const whyView = deps.inspect.why(ticket.id)
      const traceView = deps.inspect.trace(ticket.id)
      const usageView = deps.inspect.usage(ticket.id)
      const assignRows = listRecentAssignmentsForTicket(c.db, ticket.id, 10)

      const runs = await Promise.all(
        assignRows.map(async (a) => {
          const runEntry = deps.inspect.run(a.id)
          const durationMs =
            typeof runEntry?.data?.durationMs === 'number' && runEntry.data.durationMs > 0
              ? Math.round(runEntry.data.durationMs)
              : undefined
          const archive =
            typeof runEntry?.data?.archive === 'string' ? runEntry.data.archive : undefined
          const analyzed = archive ? await analyzeRunArchive(archive, durationMs) : undefined
          return {
            assignmentId: a.id,
            status: a.status,
            role: a.role,
            ...(a.endedReason ? { endedReason: a.endedReason } : {}),
            ...(a.failure ? { failure: a.failure } : {}),
            createdAt: a.createdAt,
            ...(durationMs !== undefined ? { durationMs } : {}),
            ...(analyzed
              ? {
                  stepCount: analyzed.stepCount,
                  timingBreakdown: analyzed.timingBreakdown,
                  effects: analyzed.effects.slice(0, 10),
                }
              : {}),
          }
        }),
      )

      const recentTrace = traceView.entries.slice(-30).map((e) => ({
        seq: e.seq,
        at: e.at,
        kind: e.kind,
        ...(e.assignmentId ? { assignmentId: e.assignmentId } : {}),
        data: e.data,
      }))

      const lastActiveAt = ticketLastActiveMap(c, [ticket]).get(ticket.id) ?? 0

      return {
        ok: true,
        ticket: summarizeTicket(ticket, lastActiveAt),
        why: whyView,
        usage: usageView,
        traceTotal: traceView.entries.length,
        traceSummary: recentTrace,
        runs,
      }
    },

    async status(triggerId, args) {
      const auth = authorize(triggerId)
      if (!auth.ok) return { ...auth }

      if (args.action === 'overview') {
        const st = deps.inspect.status()
        const p = paused(c.db)
        const initiator = auth.caller.admin ? undefined : auth.caller.login
        const phaseCounts = deps.inspect.ticketPhaseCounts(
          initiator !== undefined ? { initiator } : undefined,
        )
        const workingSlice = listVisibleTickets(auth.caller, {
          phase: WORKING_PHASES_FILTER,
          limit: 15,
        })
        const needsPersonSlice = listVisibleTickets(auth.caller, {
          phase: NEEDS_PERSON_PHASES_FILTER,
          limit: 15,
        })
        const overviewLastActive = ticketLastActiveMap(c, [...workingSlice, ...needsPersonSlice])
        const working = workingSlice.map((t) =>
          summarizeTicket(t, overviewLastActive.get(t.id) ?? 0),
        )
        const needsPerson = needsPersonSlice.map((t) =>
          summarizeTicket(t, overviewLastActive.get(t.id) ?? 0),
        )
        const healthTicketIds = auth.caller.admin
          ? []
          : [...new Set(st.items.map((item) => item.ticketId).filter((id): id is string => !!id))]
        const visibleTicketIds =
          auth.caller.admin || healthTicketIds.length === 0
            ? undefined
            : new Set(
                listVisibleTickets(auth.caller, { ticketIds: healthTicketIds }).map((t) => t.id),
              )
        const healthItems = st.items.filter((item) => {
          if (!item.ticketId || auth.caller.admin) return true
          return visibleTicketIds?.has(item.ticketId) ?? false
        })
        const cronJobs = deps.listCronJobs()

        return {
          ok: true,
          code: st.code,
          paused: p
            ? { paused: true, by: p.by, ...(p.reason ? { reason: p.reason } : {}) }
            : { paused: false },
          counts: {
            working: phaseCounts.working,
            needsPerson: phaseCounts.needsPerson,
            ended: phaseCounts.ended,
            archived: phaseCounts.archived,
            healthItems: healthItems.length,
            cronTotal: cronJobs.length,
            cronEnabled: cronJobs.filter((j) => j.enabled !== false).length,
          },
          working,
          needsPerson,
          healthItems: healthItems.slice(0, 20),
        }
      }

      if (args.action === 'usage') {
        const tid = args.ticketId?.trim()
        if (tid) {
          if (!canAccessTicket(c.db, tid, auth.caller)) {
            return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
          }
          return { ok: true, usage: deps.inspect.usage(tid), metrics: deps.inspect.metrics() }
        }

        const rawUsage = deps.inspect.usage()
        const projectFilter = stripAt(args.project)?.toLowerCase()
        const usageTicketIds = rawUsage.tickets.map((tu) => tu.ticketId)
        const visibleIds = new Set(
          usageTicketIds.length === 0
            ? []
            : listVisibleTickets(auth.caller, {
                ticketIds: usageTicketIds,
                ...(projectFilter ? { project: projectFilter } : {}),
              })
                .filter((t) =>
                  !projectFilter
                    ? true
                    : t.project?.toLowerCase() === projectFilter ||
                      t.scope?.toLowerCase() === projectFilter,
                )
                .map((t) => t.id),
        )
        const filteredTickets = rawUsage.tickets.filter((tu) => visibleIds.has(tu.ticketId))
        const aggregated = {
          runs: filteredTickets.reduce((s, x) => s + x.runs, 0),
          durationMs: filteredTickets.reduce((s, x) => s + x.durationMs, 0),
          inputTokens: filteredTickets.reduce((s, x) => s + x.inputTokens, 0),
          outputTokens: filteredTickets.reduce((s, x) => s + x.outputTokens, 0),
          costUsd: filteredTickets.reduce((s, x) => s + x.costUsd, 0),
          tickets: filteredTickets.slice(0, 25),
        }
        return {
          ok: true,
          ...(projectFilter ? { project: projectFilter } : {}),
          usage: aggregated,
          metrics: deps.inspect.metrics(),
        }
      }

      if (args.action === 'resolve_health') {
        const adminAuth = authorize(triggerId, { requireAdmin: true })
        if (!adminAuth.ok) return { ...adminAuth }
        const healthKind = args.healthKind
        if (healthKind !== 'effect' && healthKind !== 'outbox') {
          return { ok: false, error: 'healthKind must be "effect" or "outbox"' }
        }
        const itemId = args.itemId
        if (typeof itemId !== 'number' || !Number.isInteger(itemId) || itemId <= 0) {
          return { ok: false, error: 'itemId must be a positive integer' }
        }
        const resolution = args.resolution
        if (resolution !== 'retry' && resolution !== 'dismiss') {
          return { ok: false, error: 'resolution must be "retry" or "dismiss"' }
        }
        const row =
          healthKind === 'effect'
            ? getDeadEffectById(c.db, itemId)
            : getDeadOutboxById(c.db, itemId)
        if (!row) {
          return {
            ok: false,
            status: 404,
            code: 'NOT_FOUND',
            error: `dead ${healthKind} item not found: #${itemId}`,
          }
        }
        return createProposalResponse(adminAuth.caller, triggerId, {
          domain: 'status',
          action: 'resolve_health',
          riskLevel: 'L2',
          summary: `${resolution === 'retry' ? '重试' : '忽略'} Health Board 异常项 ${healthKind}#${itemId}`,
          diff: {
            items: [
              { field: 'item', after: `${healthKind}#${itemId}` },
              { field: 'resolution', after: resolution },
              ...(row.lastError
                ? [{ field: 'lastError', before: compactText(row.lastError, 160) }]
                : []),
            ],
            warnings: [
              resolution === 'dismiss'
                ? '忽略后该失败记录将标记为已完成且不再自动重试'
                : '重试后将立即重新投递该失败记录',
            ],
          },
          payload: { healthKind, itemId, resolution },
        })
      }

      // context
      if (!deps.inspectContext) return { ok: false, error: 'context inspection unavailable' }
      const target = args.target?.trim() || args.ticketId?.trim() || 'main'
      if (target !== 'main' && !canAccessTicket(c.db, target, auth.caller)) {
        return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
      }
      const snapshot = await deps.inspectContext(target)
      if (!snapshot) return { ok: false, error: `context target not found: ${target}` }
      return { ok: true, context: snapshot }
    },

    brief(triggerId) {
      const auth = authorize(triggerId)
      if (!auth.ok) return { ...auth }
      const briefText = buildL0Brief(c, {
        activeSnoozes: activeSnoozeMap(c.db, c.now()),
        ...(auth.caller.admin ? {} : { initiator: auth.caller.login }),
      })
      return {
        ok: true,
        brief: briefText,
        bytes: Buffer.byteLength(briefText, 'utf8'),
      }
    },

    delta(triggerId, args) {
      const auth = authorize(triggerId)
      if (!auth.ok) return { ...auth }
      const ticketId = args.ticketId?.trim()
      if (!ticketId) return { ok: false, error: 'ticketId is required' }
      if (!canAccessTicket(c.db, ticketId, auth.caller)) {
        return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
      }
      return readTicketDelta(c, {
        ticketId,
        sinceSeq: args.sinceSeq,
        limit: args.limit,
      })
    },

    plans(triggerId, args) {
      const auth = authorize(triggerId)
      if (!auth.ok) return { ...auth }

      if (args.action === 'list') {
        const project = stripAt(args.project)
        const status = args.status && isPlanStatus(args.status) ? args.status : undefined
        const query = args.query?.trim().toLowerCase()
        const limit = clamp(args.limit, 20, 1, MAX_LIST_LIMIT)
        const all = listPlans(c, {
          ...(project ? { project } : {}),
          ...(status ? { status } : {}),
          includeArchived: args.includeArchived === true,
        })
        const matched = query
          ? all.filter((p) => `${p.slug} ${p.title} ${p.summary}`.toLowerCase().includes(query))
          : all
        return {
          ok: true,
          total: matched.length,
          hasMore: matched.length > limit,
          items: matched.slice(0, limit),
        }
      }

      if (args.action === 'create') {
        if (!deps.createPlan)
          return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plans are not enabled' }
        const title = args.title?.trim()
        if (!title) return { ok: false, error: 'title is required' }
        const project = stripAt(args.project)
        const input: CreatePlanInput = {
          title,
          ...(args.slug?.trim() ? { slug: args.slug.trim() } : {}),
          ...(args.summary !== undefined ? { summary: args.summary } : {}),
          ...(args.bodyMarkdown !== undefined ? { bodyMarkdown: args.bodyMarkdown } : {}),
          ...(project ? { project } : {}),
          ...(args.syncToProjectFile === true ? { syncToProjectFile: true } : {}),
          ...(Array.isArray(args.steps) ? { steps: args.steps } : {}),
          initiator: auth.caller.login,
          status: 'pending_review',
        }
        if (requiresProposal(auth.caller, 'L1')) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'plans',
            action: 'create',
            riskLevel: 'L1',
            summary: `创建计划「${title}」`,
            diff: {
              items: [
                { field: 'title', after: title },
                ...(project ? [{ field: 'project', after: `@${project}` }] : []),
                ...(args.steps?.length
                  ? [{ field: 'steps', after: `${args.steps.length} 个步骤` }]
                  : []),
              ],
            },
            payload: { input },
          })
        }
        const res = deps.createPlan(input)
        if (!res.ok) return { ok: false, status: res.status, error: res.error }
        const receipt: ControlActionReceipt = {
          domain: 'plans',
          action: 'create',
          target: res.plan.slug,
          summary: `已创建计划 @plan:${res.plan.slug}`,
          navSection: 'plans',
        }
        recordDirectAudit(triggerId, auth.caller.login, receipt)
        deps.uiActions?.recordLink(triggerId, {
          kind: 'open_plan',
          label: `@plan:${res.plan.slug}`,
          payload: { planId: res.plan.id, slug: res.plan.slug, title: res.plan.title },
        })
        return { ok: true, status: 'applied', plan: res.plan, receipt }
      }

      const ref = stripPlanRef(args.planRef)
      if (!ref) return { ok: false, error: 'planRef is required' }
      const detail = getPlanDetail(c, ref)
      if (!detail)
        return { ok: false, status: 404, code: 'NOT_FOUND', error: `plan not found: ${ref}` }

      if (args.action === 'get') {
        return { ok: true, plan: detail }
      }

      if (args.action === 'update') {
        if (!deps.updatePlan)
          return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plans are not enabled' }
        if (!auth.caller.admin && detail.initiator !== auth.caller.login) {
          return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
        }
        const project = args.project !== undefined ? (stripAt(args.project) ?? null) : undefined
        const patch: UpdatePlanPatch = {
          ...(args.title !== undefined ? { title: args.title } : {}),
          ...(args.slug !== undefined ? { slug: args.slug } : {}),
          ...(args.summary !== undefined ? { summary: args.summary } : {}),
          ...(args.bodyMarkdown !== undefined ? { bodyMarkdown: args.bodyMarkdown } : {}),
          ...(project !== undefined ? { project } : {}),
          ...(args.syncToProjectFile !== undefined
            ? { syncToProjectFile: args.syncToProjectFile }
            : {}),
          ...(Array.isArray(args.steps) ? { steps: args.steps } : {}),
        }
        if (requiresProposal(auth.caller, 'L1')) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'plans',
            action: 'update',
            riskLevel: 'L1',
            summary: `更新计划 @plan:${detail.slug}`,
            diff: {
              items: [
                ...(args.title !== undefined
                  ? [{ field: 'title', before: detail.title, after: args.title }]
                  : []),
                ...(args.summary !== undefined
                  ? [{ field: 'summary', before: detail.summary, after: args.summary }]
                  : []),
              ],
              before: detail,
              after: { ...detail, ...patch },
            },
            payload: { planRef: detail.id, patch },
            baseHash: currentDomainHash('plans', { planRef: detail.id }) ?? undefined,
          })
        }
        const res = deps.updatePlan(detail.id, patch, auth.caller)
        if (!res.ok) return { ok: false, status: res.status, error: res.error }
        const receipt: ControlActionReceipt = {
          domain: 'plans',
          action: 'update',
          target: res.plan.slug,
          summary: `已更新计划 @plan:${res.plan.slug}`,
          navSection: 'plans',
        }
        recordDirectAudit(triggerId, auth.caller.login, receipt)
        return { ok: true, status: 'applied', plan: res.plan, receipt }
      }

      if (args.action === 'transition') {
        const op = args.op
        if (!op)
          return { ok: false, error: 'op is required (accept|cancel|archive|unarchive|delete)' }
        if (!auth.caller.admin && detail.initiator !== auth.caller.login) {
          return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
        }
        const riskLevel: ControlRiskLevel = op === 'cancel' || op === 'delete' ? 'L2' : 'L1'
        const activeSteps = detail.steps.filter(
          (s) =>
            s.ticketId &&
            s.ticketPhase &&
            s.ticketPhase !== 'ended' &&
            s.ticketPhase !== 'archived',
        ).length
        const warnings: string[] = []
        if (op === 'cancel' && activeSteps > 0) {
          warnings.push(
            `该计划有 ${activeSteps} 个活跃步骤工单${args.stopRunningTickets ? '（将同步停止）' : ''}`,
          )
        }
        if (op === 'delete') {
          warnings.push('删除计划后无法恢复')
        }
        if (requiresProposal(auth.caller, riskLevel)) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'plans',
            action: 'transition',
            riskLevel,
            summary: `${op === 'cancel' ? '取消' : op === 'delete' ? '删除' : op}计划 @plan:${detail.slug}`,
            diff: {
              items: [
                { field: 'plan', after: `@plan:${detail.slug} (${detail.title})` },
                { field: 'status', before: detail.status, after: op },
              ],
              ...(warnings.length ? { warnings } : {}),
              before: { id: detail.id, slug: detail.slug, status: detail.status },
              after: { op },
            },
            payload: {
              planRef: detail.id,
              op,
              ...(args.stopRunningTickets === true ? { stopRunningTickets: true } : {}),
              ...(args.reason?.trim() ? { reason: args.reason.trim() } : {}),
            },
            baseHash: currentDomainHash('plans', { planRef: detail.id }) ?? undefined,
          })
        }
        const res =
          op === 'accept'
            ? deps.acceptPlan?.(detail.id, { by: auth.caller })
            : op === 'archive'
              ? deps.archivePlan?.(detail.id, auth.caller)
              : op === 'unarchive'
                ? deps.unarchivePlan?.(detail.id, auth.caller)
                : undefined
        if (!res)
          return {
            ok: false,
            status: 501,
            code: 'UNSUPPORTED',
            error: 'plan transition not enabled',
          }
        if (!res.ok) return { ok: false, status: res.status, error: res.error }
        const receipt: ControlActionReceipt = {
          domain: 'plans',
          action: op,
          target: res.plan.slug,
          summary: `已更新计划 @plan:${res.plan.slug} 状态为 ${res.plan.status}`,
          navSection: 'plans',
        }
        recordDirectAudit(triggerId, auth.caller.login, receipt)
        return { ok: true, status: 'applied', plan: res.plan, receipt }
      }

      // export
      if (!deps.exportPlan)
        return { ok: false, status: 501, code: 'UNSUPPORTED', error: 'plan export is not enabled' }
      if (!auth.caller.admin && detail.initiator !== auth.caller.login) {
        return {
          ok: false,
          status: 403,
          code: 'FORBIDDEN',
          error: 'only the plan initiator or an admin can export this plan',
        }
      }
      const writeToProject = args.writeToProject !== false
      if (requiresProposal(auth.caller, 'L1')) {
        return createProposalResponse(auth.caller, triggerId, {
          domain: 'plans',
          action: 'export',
          riskLevel: 'L1',
          summary: `导出计划 @plan:${detail.slug} 为 Markdown`,
          diff: { items: [{ field: 'plan', after: `@plan:${detail.slug}` }] },
          payload: { planRef: detail.id, writeToProject },
        })
      }
      const expRes = deps.exportPlan(detail.id, auth.caller, { writeToProject })
      if (!expRes.ok)
        return {
          ok: false,
          status: expRes.status,
          ...(expRes.status === 403 ? { code: 'FORBIDDEN' as const } : {}),
          error: expRes.error,
        }
      const receipt: ControlActionReceipt = {
        domain: 'plans',
        action: 'export',
        target: detail.slug,
        summary: `已导出计划 @plan:${detail.slug}${expRes.result.writtenPath ? ` (${expRes.result.writtenPath})` : ''}`,
        navSection: 'plans',
      }
      recordDirectAudit(triggerId, auth.caller.login, receipt)
      deps.uiActions?.recordLink(triggerId, {
        kind: 'open_plan',
        label: `@plan:${detail.slug}`,
        payload: { planId: detail.id, slug: detail.slug, title: detail.title },
      })
      if (expRes.result.writtenPath) {
        deps.uiActions?.recordLink(triggerId, {
          kind: 'open_file',
          label: basename(expRes.result.writtenPath),
          payload: {
            path: expRes.result.writtenPath,
            ...(detail.project ? { project: detail.project } : {}),
          },
        })
      }
      return { ok: true, status: 'applied', export: expRes.result, receipt }
    },

    async files(triggerId, args) {
      const auth = authorize(triggerId)
      if (!auth.ok) return { ...auth }

      const visibleTickets =
        !auth.caller.admin && Boolean(c.executor.scratchRoot?.trim())
          ? listVisibleTickets(auth.caller, { includeArchived: true })
          : []
      const allowedRoots = allowedFileRootsFor(c, auth.caller, visibleTickets)

      if (args.action === 'search') {
        const limit = clamp(args.limit, 20, 1, MAX_LIST_LIMIT)
        const projectName = stripAt(args.project)
        let searchPath: string | undefined
        if (args.path?.trim()) {
          const resolved = resolveCandidateFilePath(c, args.path, projectName)
          const check = await checkAllowedFilePath(resolved, allowedRoots)
          if (!check.ok) return { ...check }
          searchPath = check.realPath
        }
        const res = await searchFiles({
          projects: c.projects,
          ...(projectName ? { project: projectName } : {}),
          ...(searchPath ? { path: searchPath } : {}),
          ...(args.query ? { query: args.query } : {}),
          limit,
          allowHostPaths: Boolean(searchPath),
        })
        if ('error' in res) return { ok: false, status: res.status, error: res.error }
        const realRoots = await resolveAllowedRealRoots(allowedRoots)
        const filtered = res.matches
          .filter((m) => !isSensitiveFilePath(m.path, matchRootForPath(m.path, realRoots)))
          .slice(0, limit)
        return {
          ok: true,
          total: filtered.length,
          truncated: res.truncated,
          matches: filtered,
        }
      }

      if (args.action === 'list_dir') {
        const projectName = stripAt(args.project)
        let targetDir: string | undefined
        if (args.path?.trim()) {
          targetDir = resolveCandidateFilePath(c, args.path, projectName)
        } else if (projectName) {
          const proj = findProjectByRef(c.projects, { id: projectName, name: projectName })
          if (!proj || proj.kind !== 'local' || !proj.path?.trim()) {
            return { ok: false, error: `local project not found: ${projectName}` }
          }
          targetDir = resolve(expandHome(proj.path.trim()))
        } else if (allowedRoots.length > 0) {
          targetDir = allowedRoots[0]
        }
        if (!targetDir) return { ok: false, error: 'path or project is required' }
        const check = await checkAllowedFilePath(targetDir, allowedRoots)
        if (!check.ok) return { ...check }
        const listing = await listFsEntries({
          path: check.realPath,
          showHidden: args.showHidden === true,
          projects: c.projects,
          allowHostPaths: true,
        })
        if ('error' in listing) return { ok: false, status: listing.status, error: listing.error }
        return {
          ok: true,
          path: listing.path,
          isGit: listing.isGit,
          truncated: listing.truncated,
          entries: listing.entries.filter(
            (e) =>
              !isSensitiveFilePath(e.kind === 'dir' ? `${e.path}/` : e.path, check.matchedRoot),
          ),
        }
      }

      // read_snippet
      const rawPath = args.path?.trim()
      if (!rawPath) return { ok: false, error: 'path is required' }
      const candidate = resolveCandidateFilePath(c, rawPath, args.project)
      const check = await checkAllowedFilePath(candidate, allowedRoots)
      if (!check.ok) return { ...check }

      const preview = await readFilePreview({
        path: check.realPath,
        projects: c.projects,
        allowHostPaths: true,
      })
      if ('error' in preview) return { ok: false, status: preview.status, error: preview.error }
      if (preview.kind !== 'text' || typeof preview.content !== 'string') {
        return { ok: false, error: `cannot read non-text file (${preview.kind})` }
      }

      const allLines = preview.content.split('\n')
      const totalLines = allLines.length
      const startLine = clamp(args.startLine, 1, 1, Math.max(1, totalLines))
      const requestedEnd =
        args.endLine !== undefined
          ? clamp(args.endLine, startLine + 119, startLine, totalLines)
          : Math.min(totalLines, startLine + 119)
      const cappedEnd = Math.min(requestedEnd, startLine + MAX_SNIPPET_LINES - 1, totalLines)
      let sliceText = allLines.slice(startLine - 1, cappedEnd).join('\n')
      let truncated = cappedEnd < totalLines || preview.truncated
      if (Buffer.byteLength(sliceText, 'utf8') > MAX_SNIPPET_BYTES) {
        sliceText = sliceText.slice(0, MAX_SNIPPET_BYTES)
        truncated = true
      }

      const project = resolveProjectNameForPath(c, check.realPath)
      return {
        ok: true,
        path: check.realPath,
        ...(project ? { project } : {}),
        totalLines,
        startLine,
        endLine: cappedEnd,
        truncated,
        content: sliceText,
      }
    },

    async ui(triggerId, args) {
      const auth = authorize(triggerId)
      if (!auth.ok) return { ...auth }

      const visibleTickets =
        !auth.caller.admin && Boolean(c.executor.scratchRoot?.trim())
          ? listVisibleTickets(auth.caller, { includeArchived: true })
          : []
      const allowedRoots = allowedFileRootsFor(c, auth.caller, visibleTickets)

      const emit = (
        kind: UiActionKind,
        label: string,
        payload: Record<string, unknown>,
        recordLink = true,
      ) => {
        const res = deps.uiActions?.dispatch({
          login: auth.caller.login,
          ...(auth.caller.clientSessionId ? { clientSessionId: auth.caller.clientSessionId } : {}),
          kind,
          label,
          payload,
        })
        if (recordLink) deps.uiActions?.recordLink(triggerId, { kind, label, payload })
        return { delivered: res?.delivered ?? 0, actionId: res?.action.actionId }
      }

      if (args.action === 'open_file') {
        const rawPath = args.path?.trim()
        if (!rawPath) return { ok: false, error: 'path is required' }
        const projectHint = stripAt(args.project)
        const directCandidate = resolveCandidateFilePath(c, rawPath, projectHint)
        let targetPath: string | undefined

        if (existsSync(directCandidate)) {
          targetPath = directCandidate
        } else {
          const searchRes = await searchFiles({
            projects: c.projects,
            ...(projectHint ? { project: projectHint } : {}),
            query: rawPath.replace(/^@file:/i, ''),
            limit: 6,
            allowHostPaths: false,
          })
          if (!('error' in searchRes)) {
            const realRoots = await resolveAllowedRealRoots(allowedRoots)
            const safeMatches = searchRes.matches.filter(
              (m) => !isSensitiveFilePath(m.path, matchRootForPath(m.path, realRoots)),
            )
            if (safeMatches.length === 1) {
              targetPath = safeMatches[0].path
            } else if (safeMatches.length > 1) {
              const candidates = safeMatches.slice(0, 5)
              for (const cand of candidates) {
                const label = cand.project
                  ? `${cand.project}/${cand.relativePath}`
                  : cand.relativePath
                deps.uiActions?.recordLink(triggerId, {
                  kind: 'open_file',
                  label,
                  payload: { path: cand.path, ...(cand.project ? { project: cand.project } : {}) },
                })
              }
              return {
                ok: true,
                status: 'ambiguous',
                candidates,
              }
            }
          }
        }

        if (!targetPath)
          return { ok: false, code: 'NOT_FOUND', error: `file not found: ${rawPath}` }
        const check = await checkAllowedFilePath(targetPath, allowedRoots)
        if (!check.ok) return { ...check }

        const project =
          projectHint && findProjectByRef(c.projects, { name: projectHint })
            ? projectHint
            : resolveProjectNameForPath(c, check.realPath)
        const startLine =
          typeof args.startLine === 'number' &&
          Number.isFinite(args.startLine) &&
          args.startLine >= 1
            ? Math.floor(args.startLine)
            : undefined
        const endLine =
          startLine !== undefined &&
          typeof args.endLine === 'number' &&
          Number.isFinite(args.endLine) &&
          args.endLine >= startLine
            ? Math.floor(args.endLine)
            : startLine
        const rel = project
          ? (() => {
              const p = findProjectByRef(c.projects, { name: project })
              return p?.kind === 'local' && p.path
                ? relative(resolve(expandHome(p.path.trim())), check.realPath)
                : basename(check.realPath)
            })()
          : basename(check.realPath)
        const lineSuffix =
          startLine !== undefined
            ? endLine && endLine !== startLine
              ? `:${startLine}-${endLine}`
              : `:${startLine}`
            : ''
        const label = `${rel}${lineSuffix}`
        const payload: Record<string, unknown> = {
          path: check.realPath,
          ...(project ? { project } : {}),
          ...(startLine !== undefined ? { startLine } : {}),
          ...(endLine !== undefined ? { endLine } : {}),
        }
        const { delivered, actionId } = emit('open_file', label, payload, true)
        const cliFallback =
          auth.caller.source === 'cli' || (delivered === 0 && !auth.caller.clientSessionId)
            ? {
                mode: 'cli_fallback',
                path: check.realPath,
                ...(startLine !== undefined ? { startLine, endLine } : {}),
                hint: `GUI 未连接，可直接查看本地文件：${check.realPath}${lineSuffix}`,
              }
            : undefined
        return {
          ok: true,
          delivered,
          ...(actionId ? { actionId } : {}),
          ...payload,
          ...(cliFallback ? { cliFallback } : {}),
        }
      }

      if (args.action === 'open_directory') {
        const projectHint = stripAt(args.project)
        let targetDir: string | undefined
        if (args.path?.trim()) {
          targetDir = resolveCandidateFilePath(c, args.path, projectHint)
        } else if (projectHint) {
          const proj = findProjectByRef(c.projects, { id: projectHint, name: projectHint })
          if (proj?.kind === 'local' && proj.path?.trim())
            targetDir = resolve(expandHome(proj.path.trim()))
        }
        if (!targetDir) return { ok: false, error: 'path or local project is required' }
        const check = await checkAllowedFilePath(targetDir, allowedRoots)
        if (!check.ok) return { ...check }
        const project = projectHint || resolveProjectNameForPath(c, check.realPath)
        const label = project ? `目录 ${project}` : basename(check.realPath)
        const payload: Record<string, unknown> = {
          path: check.realPath,
          ...(project ? { project } : {}),
        }
        const { delivered, actionId } = emit('open_directory', label, payload, true)
        const cliFallback =
          auth.caller.source === 'cli' || (delivered === 0 && !auth.caller.clientSessionId)
            ? { mode: 'cli_fallback', path: check.realPath, hint: `目录路径：${check.realPath}` }
            : undefined
        return {
          ok: true,
          delivered,
          ...(actionId ? { actionId } : {}),
          ...payload,
          ...(cliFallback ? { cliFallback } : {}),
        }
      }

      if (args.action === 'open_diff') {
        const projectHint = stripAt(args.project)
        const rawTargets: GitDiffTarget[] = []
        if (Array.isArray(args.targets) && args.targets.length > 0) {
          rawTargets.push(...args.targets)
        } else {
          let singlePath: string | undefined
          if (args.path?.trim()) {
            singlePath = resolveCandidateFilePath(c, args.path, projectHint)
          } else if (projectHint) {
            const proj = findProjectByRef(c.projects, { id: projectHint, name: projectHint })
            if (proj?.kind === 'local' && proj.path?.trim()) {
              singlePath = resolve(expandHome(proj.path.trim()))
            }
          } else if (allowedRoots.length > 0) {
            singlePath = allowedRoots[0]
          }
          if (!singlePath) {
            return {
              ok: false,
              error: 'targets or path (or local project) is required for open_diff',
            }
          }
          rawTargets.push({
            repoPath: singlePath,
            ...(args.scope ? { scope: args.scope } : {}),
            ...(args.sourceRef ? { sourceRef: args.sourceRef } : {}),
            ...(args.targetRef ? { targetRef: args.targetRef } : {}),
            ...(args.compareMode ? { compareMode: args.compareMode } : {}),
            ...(args.label ? { label: args.label } : {}),
            ...(args.prUrl ? { prUrl: args.prUrl } : {}),
          })
        }
        const cleaned = cleanGitDiffTargets(rawTargets)
        if (cleaned.length === 0) {
          return {
            ok: false,
            error: 'no valid diff targets (check repoPath, scope, sourceRef, and targetRef)',
          }
        }
        // Resolve optional planRef (forwarding planId for both admins and non-admins)
        // and build extra authorized roots for non-admins from accessible plans/tickets.
        let resolvedPlanId: number | undefined
        const extraDiffRoots = new Set<string>()
        if (args.planRef?.trim()) {
          const detail = getPlanDetail(c, stripPlanRef(args.planRef) ?? args.planRef.trim())
          if (detail && (auth.caller.admin || detail.initiator === auth.caller.login)) {
            resolvedPlanId = detail.id
          }
          if (!auth.caller.admin && detail && detail.initiator === auth.caller.login) {
            for (const art of listPlanArtifacts(c.db, detail.id)) {
              for (const dt of art.diffTargets ?? []) extraDiffRoots.add(dt.repoPath)
            }
            for (const pt of listPlanTargets(c.db, detail.id)) {
              if (pt.kind === 'workspace' && pt.path.trim()) extraDiffRoots.add(pt.path.trim())
            }
          }
        }
        if (!auth.caller.admin) {
          const reqTicketId = args.ticketId?.trim()
          if (reqTicketId && canAccessTicket(c.db, reqTicketId, auth.caller)) {
            const placement = getTicketPlacementRaw<{
              workspace?: { kind?: string; path?: string }
            }>(c.db, reqTicketId)
            if (placement?.workspace?.kind === 'local' && placement.workspace.path?.trim()) {
              extraDiffRoots.add(placement.workspace.path.trim())
            }
            for (const deliv of deps.inspect.deliverables({ ticketId: reqTicketId })) {
              for (const dt of deliv.diffTargets ?? []) extraDiffRoots.add(dt.repoPath)
            }
          }
        }
        const effectiveAllowedRoots = [...allowedRoots, ...extraDiffRoots]
        const verified: GitDiffTarget[] = []
        const seen = new Set<string>()
        for (const t of cleaned) {
          if (t.sourceRef && t.sourceRef !== 'HEAD' && !isValidGitRef(t.sourceRef)) {
            return { ok: false, error: `invalid sourceRef: ${t.sourceRef}` }
          }
          if (t.targetRef && !isValidGitRef(t.targetRef)) {
            return { ok: false, error: `invalid targetRef: ${t.targetRef}` }
          }
          const candidate = resolveCandidateFilePath(c, t.repoPath, projectHint)
          let realPath: string
          if (auth.caller.admin) {
            if (!existsSync(candidate)) {
              return { ok: false, code: 'NOT_FOUND', error: `directory not found: ${t.repoPath}` }
            }
            const realCheck = await checkAllowedFilePath(candidate, [candidate])
            if (!realCheck.ok) return { ...realCheck }
            realPath = realCheck.realPath
          } else {
            const check = await checkAllowedFilePath(candidate, effectiveAllowedRoots)
            if (!check.ok) return { ...check }
            realPath = check.realPath
          }
          const repoRoot = await detectRepoRoot(realPath)
          if (!repoRoot) {
            return { ok: false, error: `path is not a git repository: ${t.repoPath}` }
          }
          const rootCheck = auth.caller.admin
            ? null
            : await checkAllowedFilePath(repoRoot, effectiveAllowedRoots)
          const normalizedRepoPath = auth.caller.admin || rootCheck?.ok ? repoRoot : realPath
          const norm: GitDiffTarget = { ...t, repoPath: normalizedRepoPath }
          const dedupe = diffTargetDedupeKey(norm)
          if (!seen.has(dedupe)) {
            seen.add(dedupe)
            verified.push(norm)
          }
        }
        const project = projectHint || resolveProjectNameForPath(c, verified[0].repoPath)
        const chipLabel =
          args.label?.trim() ||
          (verified.length === 1
            ? `Diff · ${verified[0].label || basename(verified[0].repoPath)}`
            : `Diff · ${verified.length} 个仓库`)
        const payload: Record<string, unknown> = {
          targets: verified,
          rootPath: verified[0].repoPath,
          ...(project ? { project } : {}),
          ...(chipLabel ? { label: chipLabel } : {}),
          ...(resolvedPlanId ? { planId: resolvedPlanId } : {}),
          ...(args.ticketId?.trim() ? { ticketId: args.ticketId.trim() } : {}),
        }
        const { delivered, actionId } = emit('open_diff', chipLabel, payload, true)
        const cliHints = verified.map((t) => {
          if (t.scope === 'compare' && t.targetRef) {
            const sep = t.compareMode === 'two-dot' ? '..' : '...'
            return `git -C ${JSON.stringify(t.repoPath)} diff ${t.targetRef}${sep}${t.sourceRef || 'HEAD'}`
          }
          return `git -C ${JSON.stringify(t.repoPath)} status`
        })
        const cliFallback =
          auth.caller.source === 'cli' || (delivered === 0 && !auth.caller.clientSessionId)
            ? {
                mode: 'cli_fallback',
                commands: cliHints,
                hint: `GUI 未连接，可在终端运行：\n${cliHints.join('\n')}`,
              }
            : undefined
        return {
          ok: true,
          delivered,
          ...(actionId ? { actionId } : {}),
          targets: verified,
          rootPath: verified[0].repoPath,
          ...(cliFallback ? { cliFallback } : {}),
        }
      }

      if (args.action === 'open_terminal') {
        const adminAuth = authorize(triggerId, { requireAdmin: true })
        if (!adminAuth.ok) return { ...adminAuth }
        const projectHint = stripAt(args.project)
        let cwd: string | undefined
        if (args.cwd?.trim()) {
          cwd = resolveCandidateFilePath(c, args.cwd, projectHint)
        } else if (projectHint) {
          const proj = findProjectByRef(c.projects, { id: projectHint, name: projectHint })
          if (proj?.kind === 'local' && proj.path?.trim())
            cwd = resolve(expandHome(proj.path.trim()))
        } else if (allowedRoots.length > 0) {
          cwd = allowedRoots[0]
        }
        if (!cwd) return { ok: false, error: 'cwd or local project is required' }
        const check = await checkAllowedFilePath(cwd, allowedRoots)
        if (!check.ok) return { ...check }
        const project = projectHint || resolveProjectNameForPath(c, check.realPath)
        const runCommand = args.runCommand?.trim()
        if (runCommand) {
          return createProposalResponse(adminAuth.caller, triggerId, {
            domain: 'terminal',
            action: 'run_command',
            riskLevel: 'L2',
            summary: `在终端执行命令：${runCommand.slice(0, 80)}`,
            diff: {
              items: [
                { field: 'cwd', after: check.realPath },
                { field: 'command', after: runCommand },
              ],
              warnings: ['确认后将在右侧终端 PTY 中直接写入并执行该命令'],
              before: null,
              after: { cwd: check.realPath, ...(project ? { project } : {}), runCommand },
            },
            payload: { cwd: check.realPath, ...(project ? { project } : {}), runCommand },
          })
        }
        const label = project ? `终端 ${project}` : `终端 ${basename(check.realPath)}`
        const payload: Record<string, unknown> = {
          cwd: check.realPath,
          ...(project ? { project } : {}),
        }
        const { delivered, actionId } = emit('open_terminal', label, payload, true)
        return { ok: true, delivered, ...(actionId ? { actionId } : {}), ...payload }
      }

      if (args.action === 'open_preview') {
        const projectHint = stripAt(args.project)
        let root: string | undefined
        if (args.cwd?.trim()) {
          root = resolveCandidateFilePath(c, args.cwd, projectHint)
        } else if (args.path?.trim()) {
          root = resolveCandidateFilePath(c, args.path, projectHint)
        } else if (projectHint) {
          const proj = findProjectByRef(c.projects, { id: projectHint, name: projectHint })
          if (proj?.kind === 'local' && proj.path?.trim()) {
            root = resolve(expandHome(proj.path.trim()))
          }
        } else if (allowedRoots.length > 0) {
          root = allowedRoots[0]
        }
        let verifiedRoot: string | undefined
        if (root) {
          const check = await checkAllowedFilePath(root, allowedRoots)
          if (!check.ok) return { ...check }
          verifiedRoot = check.realPath
        }
        const rawUrl = args.url?.trim()
        if (rawUrl && !isLoopbackUrl(rawUrl)) {
          return {
            ok: false,
            error: 'Preview URL must be a loopback http(s) origin (localhost, 127.0.0.1, or [::1])',
          }
        }
        const project =
          projectHint || (verifiedRoot ? resolveProjectNameForPath(c, verifiedRoot) : undefined)
        const label =
          args.label?.trim() ||
          (args.server?.trim()
            ? `Open Preview · ${args.server.trim()}`
            : project
              ? `Open Preview · ${project}`
              : 'Open Preview')
        const payload: Record<string, unknown> = {
          ...(verifiedRoot ? { workspaceRoot: verifiedRoot } : {}),
          ...(project ? { project } : {}),
          ...(rawUrl ? { url: rawUrl } : {}),
          ...(args.server?.trim() ? { server: args.server.trim() } : {}),
        }
        const { delivered, actionId } = emit('open_preview', label, payload, true)
        return { ok: true, delivered, ...(actionId ? { actionId } : {}), ...payload }
      }

      if (args.action === 'open_ticket') {
        const tid = args.ticketId?.trim()
        if (!tid) return { ok: false, error: 'ticketId is required' }
        const t = deps.inspect.ticket(tid)
        if (!t) return { ok: false, error: `ticket not found: ${tid}` }
        if (!canAccessTicket(c.db, t.id, auth.caller)) {
          return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
        }
        const label = `${t.id} ${t.title ?? t.shortName}`.slice(0, 48)
        const payload: Record<string, unknown> = {
          ticketId: t.id,
          ...(args.openInspector ? { openInspector: true } : {}),
          ...(args.inspectorTab ? { inspectorTab: args.inspectorTab } : {}),
        }
        const { delivered, actionId } = emit('open_ticket', label, payload, true)
        const cliFallback =
          auth.caller.source === 'cli' || (delivered === 0 && !auth.caller.clientSessionId)
            ? {
                mode: 'cli_fallback',
                command: `superagent trace ${t.id}`,
                hint: `可在 CLI 运行 superagent trace ${t.id}`,
              }
            : undefined
        return {
          ok: true,
          delivered,
          ...(actionId ? { actionId } : {}),
          ...payload,
          ...(cliFallback ? { cliFallback } : {}),
        }
      }

      if (args.action === 'open_plan') {
        const ref = stripPlanRef(args.planRef)
        if (!ref) return { ok: false, error: 'planRef is required' }
        const detail = getPlanDetail(c, ref)
        if (!detail) return { ok: false, error: `plan not found: ${ref}` }
        const label = `@plan:${detail.slug}`
        const payload: Record<string, unknown> = {
          planId: detail.id,
          slug: detail.slug,
          title: detail.title,
        }
        const { delivered, actionId } = emit('open_plan', label, payload, true)
        const cliFallback =
          auth.caller.source === 'cli' || (delivered === 0 && !auth.caller.clientSessionId)
            ? {
                mode: 'cli_fallback',
                slug: detail.slug,
                hint: `计划 @plan:${detail.slug}（状态：${detail.status}）`,
              }
            : undefined
        return {
          ok: true,
          delivered,
          ...(actionId ? { actionId } : {}),
          ...payload,
          ...(cliFallback ? { cliFallback } : {}),
        }
      }

      if (args.action === 'navigate') {
        const section = args.section?.trim()
        if (!section || !VALID_NAV_SECTIONS.has(section)) {
          return {
            ok: false,
            error: `invalid section; expected one of: ${[...VALID_NAV_SECTIONS].join(', ')}`,
          }
        }
        const projectScope = stripAt(args.projectScope)
        const label = projectScope ? `前往 ${section} (${projectScope})` : `前往 ${section}`
        const payload: Record<string, unknown> = {
          section,
          ...(projectScope ? { projectScope } : {}),
        }
        const { delivered, actionId } = emit('navigate', label, payload, true)
        const cliFallback =
          auth.caller.source === 'cli' || (delivered === 0 && !auth.caller.clientSessionId)
            ? {
                mode: 'cli_fallback',
                section,
                hint: `GUI 页面导航（${section}）仅在 GUI 客户端生效`,
              }
            : undefined
        return {
          ok: true,
          delivered,
          ...(actionId ? { actionId } : {}),
          ...payload,
          ...(cliFallback ? { cliFallback } : {}),
        }
      }

      // update_prefs
      const rawPrefs = args.prefs ?? {}
      const cleanPrefs: Record<string, unknown> = {}
      if (
        rawPrefs.darkMode === 'light' ||
        rawPrefs.darkMode === 'dark' ||
        rawPrefs.darkMode === 'system'
      ) {
        cleanPrefs.darkMode = rawPrefs.darkMode
      }
      if (typeof rawPrefs.monoFontFamily === 'string') {
        cleanPrefs.monoFontFamily = rawPrefs.monoFontFamily.trim()
      }
      if (typeof rawPrefs.monoFontSize === 'number' && Number.isFinite(rawPrefs.monoFontSize)) {
        cleanPrefs.monoFontSize = Math.max(10, Math.min(24, rawPrefs.monoFontSize))
      }
      for (const boolKey of [
        'leftSidebarOpen',
        'rightInspectorOpen',
        'rightInspectorWide',
        'minimap',
        'boardShowTokens',
      ] as const) {
        if (typeof rawPrefs[boolKey] === 'boolean') cleanPrefs[boolKey] = rawPrefs[boolKey]
      }
      if (rawPrefs.boardViewMode === 'kanban' || rawPrefs.boardViewMode === 'list') {
        cleanPrefs.boardViewMode = rawPrefs.boardViewMode
      }
      if (Object.keys(cleanPrefs).length === 0) {
        return { ok: false, error: 'no valid preference fields provided' }
      }
      const { delivered, actionId } = emit('update_prefs', '更新界面偏好', cleanPrefs, false)
      const cliFallback =
        auth.caller.source === 'cli' || (delivered === 0 && !auth.caller.clientSessionId)
          ? {
              mode: 'cli_fallback',
              hint: '界面偏好仅适用于已连接的 GUI 客户端，当前 CLI 会话已忽略此项调整。',
            }
          : undefined
      return {
        ok: true,
        delivered,
        ...(actionId ? { actionId } : {}),
        prefs: cleanPrefs,
        ...(cliFallback ? { cliFallback } : {}),
      }
    },

    memories(triggerId, args) {
      const writeOp = args.action !== 'list' && args.action !== 'read'
      const auth = authorize(triggerId, writeOp ? { requireAdmin: true } : undefined)
      if (!auth.ok) return { ...auth }
      if (args.action === 'list') {
        const items = listAllMemories(c.db, {
          ...(args.scopeKind ? { scopeKind: args.scopeKind } : {}),
          ...(args.scopeId !== undefined ? { scopeId: stripAt(args.scopeId) ?? args.scopeId } : {}),
          ...(args.horizon ? { horizon: args.horizon } : {}),
          ...(args.trust ? { trust: args.trust } : {}),
          ...(args.keyPrefix ? { keyPrefix: args.keyPrefix } : {}),
          ...(args.query ? { query: args.query } : {}),
          ...(args.includeArchived ? { includeArchived: true } : {}),
          ...(args.pendingPromotionOnly ? { pendingPromotionOnly: true } : {}),
          limit: clamp(args.limit, 100, 1, 500),
        })
        return { ok: true, memories: items, standardKeys: MEMORY_STANDARD_KEYS }
      }
      if (args.action === 'read') {
        const id = typeof args.id === 'number' && Number.isInteger(args.id) ? args.id : undefined
        if (id !== undefined) {
          const rec = getMemoryById(c.db, id)
          if (!rec || rec.status === 'deleted')
            return { ok: false, status: 404, error: `no such memory ${id}` }
          return { ok: true, memory: rec }
        }
        if (args.key?.trim()) {
          const matches = listAllMemories(c.db, {
            ...(args.scopeKind ? { scopeKind: args.scopeKind } : {}),
            ...(args.scopeId !== undefined
              ? { scopeId: stripAt(args.scopeId) ?? args.scopeId }
              : {}),
            query: args.key.trim(),
            includeArchived: true,
            limit: 50,
          }).filter((m) => m.key === args.key!.trim())
          if (!matches.length)
            return { ok: false, status: 404, error: `no memory found for key "${args.key.trim()}"` }
          return { ok: true, memory: matches[0]!, matches }
        }
        return { ok: false, error: 'id or key is required for read' }
      }
      if (args.action === 'save') {
        const scopeKind = (args.scopeKind ?? 'global') as MemoryScopeKind
        const scopeId =
          scopeKind === 'global' ? '' : (stripAt(args.scopeId) ?? args.scopeId?.trim() ?? '')
        const trust: MemoryTrust = args.trust ?? 'confirmed'
        const horizon: MemoryHorizon = args.horizon ?? (scopeKind === 'plan' ? 'short' : 'long')
        const keyCheck = normalizeMemoryKey(args.key ?? '')
        if (!keyCheck.ok) return { ok: false, error: keyCheck.error }
        const abstract = String(args.abstract ?? '')
          .replace(/\s+/g, ' ')
          .trim()
        if (!abstract) return { ok: false, error: 'abstract is required' }
        const isLowRiskDirect = trust === 'note' || scopeKind === 'plan'
        const payload = {
          horizon,
          scopeKind,
          scopeId,
          trust,
          key: keyCheck.key,
          abstract,
          ...(args.content !== undefined ? { content: args.content } : {}),
        }
        if (!isLowRiskDirect && requiresProposal(auth.caller, 'L1')) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'memories',
            action: 'save',
            riskLevel: 'L1',
            summary: `记录记忆 ${keyCheck.key} (${formatMemoryScopeTag(scopeKind, scopeId)})`,
            diff: {
              items: [
                { field: 'scope', after: formatMemoryScopeTag(scopeKind, scopeId) },
                { field: 'key', after: keyCheck.key },
                { field: 'abstract', after: abstract },
              ],
            },
            payload,
          })
        }
        const res = saveMemory(c, { ...payload, sourceKind: 'human', createdBy: auth.caller.login })
        if (!res.ok) return { ok: false, status: res.status, error: res.error }
        const receipt: ControlActionReceipt = {
          domain: 'memories',
          action: 'save',
          target: `${formatMemoryScopeTag(res.memory.scopeKind, res.memory.scopeId)}:${res.memory.key}`,
          summary: `已记录记忆 ${res.memory.key} (${formatMemoryScopeTag(res.memory.scopeKind, res.memory.scopeId)})`,
          navSection: 'decisions',
        }
        recordDirectAudit(triggerId, auth.caller.login, receipt)
        return { ok: true, status: 'applied', memory: res.memory, receipt }
      }
      if (args.action === 'delete') {
        const id = typeof args.id === 'number' && Number.isInteger(args.id) ? args.id : 0
        if (id <= 0) return { ok: false, error: 'positive integer id is required' }
        const existing = getMemoryById(c.db, id)
        if (!existing || existing.status === 'deleted')
          return { ok: false, status: 404, error: `no such memory ${id}` }
        if (requiresProposal(auth.caller, 'L2')) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'memories',
            action: 'delete',
            riskLevel: 'L2',
            summary: `删除记忆 #${id} (${existing.key})`,
            diff: {
              items: [{ field: existing.key, before: existing.abstract }],
            },
            payload: { id },
          })
        }
        const res = deleteMemory(c, id, auth.caller.login)
        if (!res.ok) return { ok: false, status: res.status, error: res.error }
        const receipt: ControlActionReceipt = {
          domain: 'memories',
          action: 'delete',
          target: `#${id}`,
          summary: `已删除记忆 #${id}`,
          navSection: 'decisions',
        }
        recordDirectAudit(triggerId, auth.caller.login, receipt)
        return { ok: true, status: 'applied', deleted: true, id, receipt }
      }
      if (args.action === 'promote') {
        const id = typeof args.id === 'number' && Number.isInteger(args.id) ? args.id : 0
        if (id <= 0) return { ok: false, error: 'positive integer id is required' }
        const existing = getMemoryById(c.db, id)
        if (!existing || existing.status === 'deleted')
          return { ok: false, status: 404, error: `no such memory ${id}` }
        const scopeKind = args.scopeKind as Exclude<MemoryScopeKind, 'plan'> | undefined
        if (scopeKind && !MEMORY_LONG_TARGET_SCOPES.includes(scopeKind)) {
          return {
            ok: false,
            error: `promote target scopeKind must be one of: ${MEMORY_LONG_TARGET_SCOPES.join(', ')}`,
          }
        }
        const payload = {
          id,
          ...(scopeKind ? { scopeKind } : {}),
          ...(args.scopeId !== undefined ? { scopeId: stripAt(args.scopeId) ?? args.scopeId } : {}),
          ...(args.key !== undefined ? { key: args.key } : {}),
          ...(args.abstract !== undefined ? { abstract: args.abstract } : {}),
          ...(args.content !== undefined ? { content: args.content } : {}),
        }
        if (requiresProposal(auth.caller, 'L1')) {
          return createProposalResponse(auth.caller, triggerId, {
            domain: 'memories',
            action: 'promote',
            riskLevel: 'L1',
            summary: `提炼记忆 #${id} (${existing.key}) 为长期规则`,
            diff: {
              items: [
                {
                  field: 'source',
                  before: existing.abstract,
                  after: args.abstract ?? existing.abstract,
                },
              ],
            },
            payload,
          })
        }
        const res = promoteMemory(c, id, payload, auth.caller.login)
        if (!res.ok) return { ok: false, status: res.status, error: res.error }
        const receipt: ControlActionReceipt = {
          domain: 'memories',
          action: 'promote',
          target: res.promoted.key,
          summary: `已提炼记忆 #${id} → ${res.promoted.key}`,
          navSection: 'decisions',
        }
        recordDirectAudit(triggerId, auth.caller.login, receipt)
        return { ok: true, status: 'applied', source: res.source, promoted: res.promoted, receipt }
      }
      // dismiss_promotion
      const id = typeof args.id === 'number' && Number.isInteger(args.id) ? args.id : 0
      if (id <= 0) return { ok: false, error: 'positive integer id is required' }
      const res = dismissMemoryPromotion(c, id, auth.caller.login)
      if (!res.ok) return { ok: false, status: res.status, error: res.error }
      const receipt: ControlActionReceipt = {
        domain: 'memories',
        action: 'dismiss_promotion',
        target: `#${id}`,
        summary: `已忽略记忆 #${id} 的提炼建议`,
        navSection: 'decisions',
      }
      recordDirectAudit(triggerId, auth.caller.login, receipt)
      return { ok: true, status: 'applied', memory: res.memory, receipt }
    },

    async debug(triggerId, args) {
      const auth = authorize(triggerId)
      if (!auth.ok) return { ...auth }

      const auditDebug = (endpoint: string, params?: Record<string, unknown>) => {
        journal(
          c,
          'debug.queried',
          { triggerId },
          {
            by: auth.caller.login,
            via: 'sa_debug',
            endpoint,
            ...(params && Object.keys(params).length ? { params } : {}),
          },
        )
      }

      if (args.action === 'doctor') {
        if (!auth.caller.admin) {
          return {
            ok: false,
            status: 403,
            code: 'FORBIDDEN',
            error: 'debug/doctor requires admin privilege',
          }
        }
        auditDebug('debug/doctor')
        const { ok: healthy, ...rest } = deps.inspect.debugDoctor()
        return { ok: true, healthy, ...rest }
      }

      if (args.action === 'journal') {
        if (!auth.caller.admin) {
          return {
            ok: false,
            status: 403,
            code: 'FORBIDDEN',
            error: 'debug/journal requires admin privilege',
          }
        }
        const opts = {
          ...(args.kind?.trim() ? { kind: args.kind.trim() } : {}),
          ...(args.kindPrefix?.trim() ? { kindPrefix: args.kindPrefix.trim() } : {}),
          ...(args.ticketId?.trim() ? { ticketId: args.ticketId.trim() } : {}),
          ...(args.triggerId?.trim() ? { triggerId: args.triggerId.trim() } : {}),
          ...(args.assignmentId?.trim() ? { assignmentId: args.assignmentId.trim() } : {}),
          ...(typeof args.sinceMs === 'number' && Number.isFinite(args.sinceMs)
            ? { sinceMs: Math.floor(args.sinceMs) }
            : {}),
          ...(typeof args.untilMs === 'number' && Number.isFinite(args.untilMs)
            ? { untilMs: Math.floor(args.untilMs) }
            : {}),
          ...(typeof args.afterSeq === 'number' && Number.isFinite(args.afterSeq)
            ? { afterSeq: Math.floor(args.afterSeq) }
            : {}),
          ...(typeof args.limit === 'number' && Number.isFinite(args.limit)
            ? { limit: Math.floor(args.limit) }
            : {}),
        }
        auditDebug('debug/journal', opts)
        return { ok: true, ...deps.inspect.debugJournal(opts) }
      }

      if (args.action === 'triggers') {
        if (!auth.caller.admin) {
          return {
            ok: false,
            status: 403,
            code: 'FORBIDDEN',
            error: 'debug/triggers requires admin privilege',
          }
        }
        const opts = {
          ...(args.disposition?.trim() ? { disposition: args.disposition.trim() } : {}),
          ...(args.source?.trim() ? { source: args.source.trim() } : {}),
          ...(args.threadId?.trim() ? { threadId: args.threadId.trim() } : {}),
          ...(typeof args.sinceMs === 'number' && Number.isFinite(args.sinceMs)
            ? { sinceMs: Math.floor(args.sinceMs) }
            : {}),
          ...(typeof args.untilMs === 'number' && Number.isFinite(args.untilMs)
            ? { untilMs: Math.floor(args.untilMs) }
            : {}),
          ...(typeof args.limit === 'number' && Number.isFinite(args.limit)
            ? { limit: Math.floor(args.limit) }
            : {}),
        }
        auditDebug('debug/triggers', opts)
        return { ok: true, ...deps.inspect.debugTriggers(opts) }
      }

      if (args.action === 'queues') {
        if (!auth.caller.admin) {
          return {
            ok: false,
            status: 403,
            code: 'FORBIDDEN',
            error: 'debug/queues requires admin privilege',
          }
        }
        const queue = args.queue ?? 'all'
        if (queue !== 'effect' && queue !== 'outbox' && queue !== 'all') {
          return { ok: false, error: 'queue must be one of: effect, outbox, all' }
        }
        const state = args.state ?? 'all'
        if (state !== 'pending' && state !== 'retrying' && state !== 'dead' && state !== 'all') {
          return { ok: false, error: 'state must be one of: pending, retrying, dead, all' }
        }
        const opts = {
          queue,
          state,
          ...(args.kind?.trim() ? { kind: args.kind.trim() } : {}),
          ...(args.ticketId?.trim() ? { ticketId: args.ticketId.trim() } : {}),
          ...(typeof args.limit === 'number' && Number.isFinite(args.limit)
            ? { limit: Math.floor(args.limit) }
            : {}),
        }
        auditDebug('debug/queues', opts)
        return { ok: true, ...deps.inspect.debugQueues(opts) }
      }

      if (args.action === 'ticket') {
        const ticketId = args.ticketId?.trim()
        if (!ticketId) return { ok: false, error: 'ticketId is required' }
        const ticket = deps.inspect.ticket(ticketId)
        if (!ticket)
          return { ok: false, status: 404, code: 'NOT_FOUND', error: `no such ticket ${ticketId}` }
        if (!canAccessTicket(c.db, ticket.id, auth.caller)) {
          return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
        }
        const opts = {
          ...(typeof args.activityLimit === 'number' && Number.isFinite(args.activityLimit)
            ? { activityLimit: Math.floor(args.activityLimit) }
            : {}),
          ...(typeof args.reportLimit === 'number' && Number.isFinite(args.reportLimit)
            ? { reportLimit: Math.floor(args.reportLimit) }
            : {}),
          ...(typeof args.inputLimit === 'number' && Number.isFinite(args.inputLimit)
            ? { inputLimit: Math.floor(args.inputLimit) }
            : {}),
        }
        auditDebug('debug/ticket', { ticketId: ticket.id })
        const view = deps.inspect.debugTicket(ticket.id, opts)
        if (!view)
          return { ok: false, status: 404, code: 'NOT_FOUND', error: `no such ticket ${ticket.id}` }
        return { ok: true, ...view }
      }

      if (args.action === 'assignment') {
        const assignmentId = args.assignmentId?.trim()
        if (!assignmentId) return { ok: false, error: 'assignmentId is required' }
        const view = deps.inspect.debugAssignment(assignmentId)
        if (!view)
          return {
            ok: false,
            status: 404,
            code: 'NOT_FOUND',
            error: `no such assignment ${assignmentId}`,
          }
        if (!canAccessTicket(c.db, view.assignment.ticketId, auth.caller)) {
          return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
        }
        auditDebug('debug/assignment', { assignmentId })
        return { ok: true, ...view }
      }

      if (args.action === 'archive') {
        const assignmentId = args.assignmentId?.trim()
        if (!assignmentId) return { ok: false, error: 'assignmentId is required' }
        const file = (args.file ?? 'stderr.log') as DebugArchiveFileName
        if (!DEBUG_ARCHIVE_FILES.includes(file)) {
          return { ok: false, error: `file must be one of: ${DEBUG_ARCHIVE_FILES.join(', ')}` }
        }
        const assignment = deps.inspect.debugAssignment(assignmentId)
        if (!assignment)
          return {
            ok: false,
            status: 404,
            code: 'NOT_FOUND',
            error: `no such assignment ${assignmentId}`,
          }
        if (!canAccessTicket(c.db, assignment.assignment.ticketId, auth.caller)) {
          return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
        }
        const opts = {
          file,
          ...(typeof args.tailLines === 'number' && Number.isFinite(args.tailLines)
            ? { tailLines: Math.floor(args.tailLines) }
            : {}),
          ...(typeof args.offset === 'number' && Number.isFinite(args.offset)
            ? { offset: Math.floor(args.offset) }
            : {}),
          ...(typeof args.limitBytes === 'number' && Number.isFinite(args.limitBytes)
            ? { limitBytes: Math.floor(args.limitBytes) }
            : {}),
        }
        auditDebug('debug/archive', { assignmentId, file })
        const res = await deps.inspect.debugArchive(assignmentId, opts)
        if (!res.ok) return { ok: false, status: res.status, error: res.error }
        return { ...res }
      }

      if (args.action === 'state') {
        if (!auth.caller.admin) {
          return {
            ok: false,
            status: 403,
            code: 'FORBIDDEN',
            error: 'debug/state requires admin privilege',
          }
        }
        const section = args.section
        if (!section || !DEBUG_STATE_SECTIONS.includes(section)) {
          return { ok: false, error: `section must be one of: ${DEBUG_STATE_SECTIONS.join(', ')}` }
        }
        const opts = {
          section,
          ...(args.status?.trim() ? { status: args.status.trim() } : {}),
          ...(typeof args.limit === 'number' && Number.isFinite(args.limit)
            ? { limit: Math.floor(args.limit) }
            : {}),
        }
        auditDebug('debug/state', opts)
        return { ok: true, ...deps.inspect.debugState(opts) }
      }

      // bundle
      const ref = (args.ref ?? args.ticketId)?.trim() || undefined
      const scope = args.scope ?? (ref ? 'ticket' : 'hub')
      if (scope !== 'hub' && scope !== 'ticket' && scope !== 'plan') {
        return { ok: false, error: 'scope must be one of: hub, ticket, plan' }
      }
      const format = args.format ?? 'json'
      if (format !== 'json' && format !== 'markdown') {
        return { ok: false, error: 'format must be one of: json, markdown' }
      }
      if (scope === 'ticket' && ref) {
        const ticket = deps.inspect.ticket(ref)
        if (!ticket)
          return { ok: false, status: 404, code: 'NOT_FOUND', error: `no such ticket ${ref}` }
        if (!canAccessTicket(c.db, ticket.id, auth.caller)) {
          return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
        }
      } else if (!auth.caller.admin) {
        return {
          ok: false,
          status: 403,
          code: 'FORBIDDEN',
          error: 'debug/bundle requires admin privilege',
        }
      }
      const opts = {
        scope,
        ...(ref ? { ref } : {}),
        ...(typeof args.sinceMs === 'number' && Number.isFinite(args.sinceMs)
          ? { sinceMs: Math.floor(args.sinceMs) }
          : {}),
        format,
      }
      auditDebug('debug/bundle', { scope, ...(ref ? { ref } : {}), format })
      return { ok: true, ...(await deps.inspect.debugBundle(opts)) }
    },

    async preview(triggerId, args) {
      const auth = authorize(triggerId)
      if (!auth.ok) return { ...auth }
      if (!deps.preview) {
        return { ok: false, status: 501, code: 'UNAVAILABLE', error: 'preview service unavailable' }
      }
      const visibleTickets = deps.inspect.tickets(
        auth.caller.admin ? undefined : { initiator: auth.caller.login },
      )
      const allowedRoots = allowedFileRootsFor(c, auth.caller, visibleTickets)
      const projectHint = stripAt(args.project)
      let candidateRoot: string | undefined
      if (args.workspaceRoot?.trim()) {
        candidateRoot = resolveCandidateFilePath(c, args.workspaceRoot, projectHint)
      } else if (projectHint) {
        const proj = findProjectByRef(c.projects, { id: projectHint, name: projectHint })
        if (proj?.kind === 'local' && proj.path?.trim()) {
          candidateRoot = resolve(expandHome(proj.path.trim()))
        }
      } else if (allowedRoots.length > 0) {
        candidateRoot = allowedRoots[0]
      }
      if (!candidateRoot) {
        return { ok: false, error: 'workspaceRoot or local project is required' }
      }
      const check = auth.caller.admin
        ? await checkAllowedFilePath(candidateRoot, [candidateRoot])
        : await checkAllowedFilePath(candidateRoot, allowedRoots)
      if (!check.ok) return { ...check }
      const workspaceRoot = check.realPath
      const project = projectHint || resolveProjectNameForPath(c, workspaceRoot)

      if (args.action === 'status') {
        const snapshot = await deps.preview.getSnapshot(workspaceRoot)
        return { ok: true, snapshot }
      }

      if (args.action === 'detect') {
        const detected = await deps.preview.detectServers(workspaceRoot)
        return { ok: true, workspaceRoot, detected }
      }

      if (args.action === 'logs') {
        const logs = deps.preview.getLogs(workspaceRoot, {
          ...(args.server?.trim() ? { server: args.server.trim() } : {}),
          ...(typeof args.afterSeq === 'number' ? { afterSeq: args.afterSeq } : {}),
          ...(typeof args.limit === 'number' ? { limit: args.limit } : {}),
        })
        return { ok: true, workspaceRoot, ...logs }
      }

      if (args.action === 'save_config') {
        const adminAuth = authorize(triggerId, { requireAdmin: true })
        if (!adminAuth.ok) return { ...adminAuth }
        const validated = await validateLaunchConfig(args.config, workspaceRoot)
        if (!validated.ok) return { ok: false, error: validated.error }
        return createProposalResponse(adminAuth.caller, triggerId, {
          domain: 'preview',
          action: 'save_config',
          riskLevel: 'L2',
          summary: `写入 .superagent/launch.json（${validated.config.servers.length} 个开发服务）`,
          diff: {
            items: validated.config.servers.map((s) => ({
              field: `server.${s.name}`,
              after: `${s.command} (${s.url})`,
            })),
            warnings: [
              '确认后将在工作区写入 .superagent/launch.json 并允许 Hub 托管启动这些开发服务',
            ],
            before: null,
            after: validated.config,
          },
          payload: {
            workspaceRoot,
            ...(project ? { project } : {}),
            config: validated.config,
          },
        })
      }

      if (args.action === 'start') {
        const adminAuth = authorize(triggerId, { requireAdmin: true })
        if (!adminAuth.ok) return { ...adminAuth }
        const serverName = args.server?.trim()
        if (!serverName) return { ok: false, error: 'server is required' }
        const approved = await deps.preview.isServerCommandApproved(workspaceRoot, serverName)
        if (!approved) {
          const snap = await deps.preview.getSnapshot(workspaceRoot)
          const targetServer = snap.servers.find((s) => s.name === serverName)
          if (!targetServer) {
            return {
              ok: false,
              status: 404,
              code: 'NOT_FOUND',
              error: `Unknown server "${serverName}" in .superagent/launch.json`,
            }
          }
          const envEntries = Object.entries(targetServer.env ?? {}).sort(([a], [b]) =>
            a < b ? -1 : a > b ? 1 : 0,
          )
          const envSummary =
            envEntries.length > 0 ? envEntries.map(([k, v]) => `${k}=${v}`).join(', ') : '(none)'
          return createProposalResponse(adminAuth.caller, triggerId, {
            domain: 'preview',
            action: 'start',
            riskLevel: 'L2',
            summary: `首次启动开发服务 ${targetServer.name}：${targetServer.command}`,
            diff: {
              items: [
                { field: 'server', after: targetServer.name },
                { field: 'command', after: targetServer.command },
                { field: 'cwd', after: targetServer.cwd },
                { field: 'port', after: String(targetServer.port) },
                { field: 'url', after: targetServer.url },
                { field: 'env', after: envSummary },
              ],
              warnings: ['确认后 Hub 将拉起该本地开发服务进程并打开嵌入式预览'],
              before: null,
              after: {
                workspaceRoot,
                server: targetServer.name,
                command: targetServer.command,
                cwd: targetServer.cwd,
                port: targetServer.port,
                url: targetServer.url,
                env: Object.fromEntries(envEntries),
              },
            },
            payload: {
              workspaceRoot,
              ...(project ? { project } : {}),
              server: targetServer.name,
              expectedSignature: previewCommandSignature(targetServer),
            },
          })
        }
        const started = await deps.preview.startServer(workspaceRoot, serverName)
        if (!started.ok) return { ...started }
        deps.uiActions?.recordLink(triggerId, {
          kind: 'open_preview',
          label: `Open Preview · ${started.server.name}`,
          payload: {
            workspaceRoot,
            ...(project ? { project } : {}),
            url: started.server.url,
            server: started.server.name,
          },
        })
        return { ok: true, server: started.server, snapshot: started.snapshot }
      }

      if (args.action === 'stop') {
        const adminAuth = authorize(triggerId, { requireAdmin: true })
        if (!adminAuth.ok) return { ...adminAuth }
        const serverName = args.server?.trim()
        if (!serverName) return { ok: false, error: 'server is required' }
        const stopped = await deps.preview.stopServer(workspaceRoot, serverName)
        return stopped.ok
          ? { ok: true, server: stopped.server, snapshot: stopped.snapshot }
          : { ...stopped }
      }

      if (args.action === 'restart') {
        const adminAuth = authorize(triggerId, { requireAdmin: true })
        if (!adminAuth.ok) return { ...adminAuth }
        const serverName = args.server?.trim()
        if (!serverName) return { ok: false, error: 'server is required' }
        const approved = await deps.preview.isServerCommandApproved(workspaceRoot, serverName)
        if (!approved) {
          const snap = await deps.preview.getSnapshot(workspaceRoot)
          const targetServer = snap.servers.find((s) => s.name === serverName)
          if (!targetServer) {
            return {
              ok: false,
              status: 404,
              code: 'NOT_FOUND',
              error: `Unknown server "${serverName}" in .superagent/launch.json`,
            }
          }
          const envEntries = Object.entries(targetServer.env ?? {}).sort(([a], [b]) =>
            a < b ? -1 : a > b ? 1 : 0,
          )
          const envSummary =
            envEntries.length > 0 ? envEntries.map(([k, v]) => `${k}=${v}`).join(', ') : '(none)'
          return createProposalResponse(adminAuth.caller, triggerId, {
            domain: 'preview',
            action: 'restart',
            riskLevel: 'L2',
            summary: `首次重启开发服务 ${targetServer.name}：${targetServer.command}`,
            diff: {
              items: [
                { field: 'server', after: targetServer.name },
                { field: 'command', after: targetServer.command },
                { field: 'cwd', after: targetServer.cwd },
                { field: 'port', after: String(targetServer.port) },
                { field: 'url', after: targetServer.url },
                { field: 'env', after: envSummary },
              ],
              warnings: ['确认后 Hub 将重启该本地开发服务进程并打开嵌入式预览'],
              before: null,
              after: {
                workspaceRoot,
                server: targetServer.name,
                command: targetServer.command,
                cwd: targetServer.cwd,
                port: targetServer.port,
                url: targetServer.url,
                env: Object.fromEntries(envEntries),
              },
            },
            payload: {
              workspaceRoot,
              ...(project ? { project } : {}),
              server: targetServer.name,
              expectedSignature: previewCommandSignature(targetServer),
            },
          })
        }
        const restarted = await deps.preview.restartServer(workspaceRoot, serverName)
        if (!restarted.ok) return { ...restarted }
        deps.uiActions?.recordLink(triggerId, {
          kind: 'open_preview',
          label: `Open Preview · ${restarted.server.name}`,
          payload: {
            workspaceRoot,
            ...(project ? { project } : {}),
            url: restarted.server.url,
            server: restarted.server.name,
          },
        })
        return { ok: true, server: restarted.server, snapshot: restarted.snapshot }
      }

      if (args.action === 'set_auto_verify') {
        const adminAuth = authorize(triggerId, { requireAdmin: true })
        if (!adminAuth.ok) return { ...adminAuth }
        if (typeof args.autoVerify !== 'boolean') {
          return { ok: false, error: 'autoVerify (boolean) is required' }
        }
        try {
          const snapshot = await deps.preview.setAutoVerify(workspaceRoot, args.autoVerify)
          return { ok: true, snapshot }
        } catch (err) {
          return { ok: false, error: err instanceof Error ? err.message : String(err) }
        }
      }

      if (args.action === 'screenshot') {
        const result = await deps.preview.screenshot({
          workspaceRoot,
          ...(args.url?.trim() ? { url: args.url.trim() } : {}),
          ...(args.server?.trim() ? { server: args.server.trim() } : {}),
          ...(typeof args.viewportWidth === 'number' ? { viewportWidth: args.viewportWidth } : {}),
          ...(typeof args.viewportHeight === 'number'
            ? { viewportHeight: args.viewportHeight }
            : {}),
        })
        if (result.url && isLoopbackUrl(result.url)) {
          deps.uiActions?.recordLink(triggerId, {
            kind: 'open_preview',
            label: result.ok
              ? `Auto-verified on ${result.url.replace(/^https?:\/\//, '')} · ${result.consoleErrorCount} console errors`
              : `Preview check (${result.consoleErrorCount} errors)`,
            payload: {
              workspaceRoot,
              ...(project ? { project } : {}),
              url: result.url,
              ...(args.server?.trim() ? { server: args.server.trim() } : {}),
              verified: result.ok,
              consoleErrorCount: result.consoleErrorCount,
            },
          })
        }
        return { ...result }
      }

      if (args.action === 'console_logs') {
        const result = await deps.preview.consoleLogs({
          workspaceRoot,
          ...(args.url?.trim() ? { url: args.url.trim() } : {}),
          ...(args.server?.trim() ? { server: args.server.trim() } : {}),
        })
        return { ...result }
      }

      // interact
      const url = args.url?.trim()
      if (!url) return { ok: false, error: 'url is required for preview_interact' }
      const interactAction = args.interactAction ?? 'inspect_dom'
      const result = await deps.preview.interact({
        workspaceRoot,
        url,
        action: interactAction,
        ...(args.selector !== undefined ? { selector: args.selector } : {}),
        ...(args.value !== undefined ? { value: args.value } : {}),
        ...(args.expression !== undefined ? { expression: args.expression } : {}),
        ...(typeof args.viewportWidth === 'number' ? { viewportWidth: args.viewportWidth } : {}),
        ...(typeof args.viewportHeight === 'number' ? { viewportHeight: args.viewportHeight } : {}),
      })
      return { ...result }
    },
  }
}

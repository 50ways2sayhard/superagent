// Shared types and helpers for `src/api/routes/*` and `src/api/http.ts`.
// Zero direct SQLite access: all DB reads/writes flow through `d.queries` or Hub service methods.
import { randomUUID } from 'node:crypto'
import { join } from 'node:path'
import type { IncomingMessage, ServerResponse } from 'node:http'
import type { Duplex } from 'node:stream'
import type { Source, SourceEvent } from '../../domain/source.ts'
import {
  effectiveClaudePermissionCeiling,
  effectiveCodexSandboxCeiling,
  isHighRiskPermissionOverride,
  isPermissionModeWithinCeiling,
  isReadOnlyTicket,
  isSandboxPolicyWithinCeiling,
  parsePermissionMode,
  parseSandboxPolicy,
  parseThinkingLevel,
  type ClaudePermissionMode,
  type CodexSandboxPolicy,
  type ProfileInfo,
  type ThinkingLevel,
  type TicketTodoItem,
  type TicketTodoStatus,
} from '../../protocol/assignment.ts'
import type { HubBuildInfo } from '../../protocol/health.ts'
import type {
  HookConfig,
  HookEvent,
  HookTestResult,
  PlanHookEntry,
  PlanTargetKind,
  PlanTargetRecord,
  ResolvedPlanHookView,
} from '../../protocol/hooks.ts'
import { findRoleByRef, type ProjectConfig, type RoleConfig } from '../../config/defaults.ts'
import { modelAllowedEfforts, type ModelCatalog } from '../../config/models.ts'
import type { CliEvent } from '../../adapters/sources/cli.ts'
import type { GuiEvent } from '../../adapters/sources/gui.ts'
import type { ExternalIssuesService } from '../../adapters/issues/service.ts'
import type { TerminalManager } from '../../adapters/terminal/manager.ts'
import { parseExternalIssueRef, type ExternalIssueRef } from '../../protocol/external-issues.ts'
import type {
  GovernanceSummaryView,
  InstalledPluginManifest,
  IntegrationAuthBeginResult,
  IntegrationAuthCallbackInput,
  IntegrationAuthCallbackResult,
  IntegrationAuthCompleteResult,
  IntegrationAuthLogoutResult,
  IntegrationAuthMode,
  IntegrationAuthPollResult,
  IntegrationConfig,
  IntegrationDriverDescriptor,
  IntegrationSaveOptions,
  IntegrationTestResult,
  RedactedIntegrationView,
  SessionTarget,
} from '../../domain/integration.ts'
import type { WhyView } from '../../hub/inspect/why.ts'
import type { SessionContextSnapshot } from '../../hub/session/context-inspect.ts'
import type { DecisionLogEntry, DecisionLogKind } from '../../hub/services/decision-log.ts'
import type { Disposition } from '../../hub/engine/intake.ts'
import type { HubChangeEvent } from '../../hub/engine/context.ts'
import type {
  DiffCheckpointResult,
  ListCheckpointsResult,
  RewindTicketResult,
} from '../../hub/engine/checkpoints.ts'
import type { BranchTicketInput, BranchTicketResult } from '../../hub/engine/branch.ts'
import type { User, Users } from '../../hub/store/users.ts'
import type { ClientApiQueries } from '../../hub/store/client-queries.ts'
import type { MainSessionModel } from '../../hub/session/main-session.ts'
import type {
  MemoryHorizon,
  MemoryMutationError,
  MemoryMutationResult,
  MemoryRecord,
  MemoryScopeKind,
  MemoryStatus,
  MemoryTrust,
} from '../../hub/services/memory.ts'
import type {
  ClearSnoozeResult,
  SetSnoozeResult,
  SnoozeEntryView,
  SnoozeTargetKind,
} from '../../hub/services/snooze.ts'
import { resolveAttachedFiles, type AttachedFile } from '../../hub/shared/files.ts'
import { parseImagesInput, saveImageAttachments } from '../../hub/shared/images.ts'
import { extractFileMentions, stripSkillAppendix } from '../../hub/shared/mentions.ts'
import type {
  PlanActivityEntry,
  PlanDetailView,
  PlanExecuteResult,
  PlanStatus,
  PlanSummaryView,
} from '../../hub/orchestration/plans/plans.ts'
import { resolveProject } from '../../hub/shared/projects.ts'
import type {
  ControlConfirmMode,
  ControlProposalRecord,
  ControlProposalStatus,
  ProposalCancelResult,
  ProposalConfirmResult,
} from '../../hub/control/proposals.ts'
import type { UiActionEvent } from '../../hub/control/ui-actions.ts'
import type {
  AnswerQuestionResult,
  QuestionAnswerItem,
  QuestionCardPayload,
  QuestionRememberInput,
  QuestionStatus,
} from '../../hub/orchestration/questions.ts'
import type { SavePlanHookInput } from '../../hub/services/hooks.ts'
import type { ReadAuthzCaller, SharedHubDeps } from '../../hub/control/hub-deps.ts'

export type { HubBuildInfo, ReadAuthzCaller }

export const MAX_WAIT_MS = 25_000
export const ACTIVITY_TAIL = 500

type RequiredApiSharedKey =
  | 'setPaused'
  | 'kick'
  | 'closeTicket'
  | 'reopenTicket'
  | 'archiveTicket'
  | 'unarchiveTicket'
  | 'addFeedback'

export interface ClientApiDeps
  extends
    Omit<SharedHubDeps, RequiredApiSharedKey>,
    Required<Pick<SharedHubDeps, RequiredApiSharedKey>> {
  queries: ClientApiQueries
  externalIssues?: ExternalIssuesService
  now?(): number
  // Hub-host directory where pasted image attachments are stored for workers to read.
  attachmentsDir?: string
  users: Users
  roles?: RoleConfig[]
  defaultRole?: string
  review?: { role?: string; capability?: string }
  projects?: ProjectConfig[]
  profiles?: ProfileInfo[]
  capabilityClasses?: string[]
  mainSessionModel?: MainSessionModel | null
  activateMainSession?(
    by: string,
    input: {
      provider: string
      modelId: string
      apiKey?: string
      baseUrl?: string
      api?: 'openai-completions' | 'openai-responses' | 'anthropic-messages'
      thinkingLevel?: MainSessionModel['thinkingLevel']
    },
  ): Promise<{
    model: MainSessionModel
    configurable: true
    models: ModelCatalog
    mainSessionStatus: 'active'
    degradedReasons: string[]
  }>
  compactMainSession?(
    by: string,
    instructions?: string,
  ): Promise<
    | { ok: true; context: SessionContextSnapshot | null }
    | { ok: false; status: number; error: string }
  >
  getControlConfirmMode?(): ControlConfirmMode
  setControlConfirmMode?(by: string, mode: ControlConfirmMode): ControlConfirmMode
  listProposals?(opts?: {
    status?: ControlProposalStatus
    actor?: string
    limit?: number
  }): ControlProposalRecord[]
  confirmProposal?(
    proposalId: string,
    by: { login: string; admin: boolean },
    via?: 'gui' | 'conversational_control',
  ): Promise<ProposalConfirmResult>
  cancelProposal?(
    proposalId: string,
    by: { login: string; admin: boolean },
    via?: 'gui' | 'conversational_control',
  ): ProposalCancelResult
  listQuestions?(opts?: {
    status?: QuestionStatus
    ticketId?: string
    planId?: number
    initiator?: string
    limit?: number
  }): QuestionCardPayload[]
  answerQuestion?(args: {
    questionId: string
    answers: QuestionAnswerItem[]
    by: { login: string; admin: boolean }
    remember?: QuestionRememberInput
  }): AnswerQuestionResult
  dismissQuestion?(args: {
    questionId: string
    by: { login: string; admin: boolean }
  }): AnswerQuestionResult
  listMemories?(filter?: {
    scopeKind?: MemoryScopeKind
    scopeId?: string
    horizon?: MemoryHorizon
    trust?: MemoryTrust
    status?: MemoryStatus
    keyPrefix?: string
    query?: string
    pendingPromotionOnly?: boolean
    includeArchived?: boolean
    includeContent?: boolean
    ownerLogin?: string
    limit?: number
  }): MemoryRecord[]
  getMemory?(id: number): MemoryRecord | undefined
  saveMemory?(input: {
    id?: number
    horizon?: MemoryHorizon
    scopeKind: MemoryScopeKind
    scopeId?: string
    trust?: MemoryTrust
    key: string
    abstract: string
    content?: string | null
    by: string
  }): MemoryMutationResult | MemoryMutationError
  deleteMemory?(id: number, by: string): { ok: true; id: number } | MemoryMutationError
  promoteMemory?(
    memoryId: number,
    target: {
      scopeKind?: Exclude<MemoryScopeKind, 'plan'>
      scopeId?: string
      key?: string
      abstract?: string
      content?: string
    },
    by: string,
  ): { ok: true; source: MemoryRecord; promoted: MemoryRecord } | MemoryMutationError
  dismissMemoryPromotion?(memoryId: number, by: string): MemoryMutationResult | MemoryMutationError
  planInitiator?(planRef: number | string): string | undefined
  proposalActor?(proposalId: string): string | undefined
  questionInitiator?(questionId: string): string | undefined
  listSnoozes?(opts?: { targetKind?: SnoozeTargetKind; initiator?: string }): SnoozeEntryView[]
  setSnooze?(args: {
    targetKind: SnoozeTargetKind
    targetId: string
    snoozedUntil: number
    by: { login: string; admin: boolean }
  }): SetSnoozeResult
  clearSnooze?(args: {
    targetKind: SnoozeTargetKind
    targetId: string
    by: { login: string; admin: boolean }
    reason?: string
  }): ClearSnoozeResult
  listTicketTodos?(
    ticketId: string,
    by: { login: string; admin: boolean; scope?: string },
  ):
    | { ok: true; ticketId: string; todos: TicketTodoItem[]; openCount: number; totalCount: number }
    | { ok: false; status: number; error: string; code?: string }
  createTicketTodo?(
    ticketId: string,
    input: { content: string; status?: TicketTodoStatus },
    by: { login: string; admin: boolean },
  ):
    | {
        ok: true
        ticketId: string
        todo: TicketTodoItem
        todos: TicketTodoItem[]
        openCount: number
        totalCount: number
      }
    | { ok: false; status: number; error: string; code?: string }
  updateTicketTodo?(
    ticketId: string,
    todoId: string,
    patch: { content?: string; status?: TicketTodoStatus },
    by: { login: string; admin: boolean },
  ):
    | {
        ok: true
        ticketId: string
        todo: TicketTodoItem
        todos: TicketTodoItem[]
        openCount: number
        totalCount: number
      }
    | { ok: false; status: number; error: string; code?: string }
  toggleTicketTodo?(
    ticketId: string,
    todoId: string,
    completed: boolean | undefined,
    by: { login: string; admin: boolean },
  ):
    | {
        ok: true
        ticketId: string
        todo: TicketTodoItem
        todos: TicketTodoItem[]
        openCount: number
        totalCount: number
      }
    | { ok: false; status: number; error: string; code?: string }
  deleteTicketTodo?(
    ticketId: string,
    todoId: string,
    by: { login: string; admin: boolean },
  ):
    | {
        ok: true
        ticketId: string
        deleted: boolean
        todos: TicketTodoItem[]
        openCount: number
        totalCount: number
      }
    | { ok: false; status: number; error: string; code?: string }
  listIntegrations?(): RedactedIntegrationView[]
  governanceSummary?(by?: ReadAuthzCaller): GovernanceSummaryView
  integrationDrivers?(): IntegrationDriverDescriptor[]
  installedPlugins?(): InstalledPluginManifest[] | Promise<InstalledPluginManifest[]>
  previewPluginInstall?(input: {
    source: string
    mode?: 'managed' | 'link'
    ref?: string
  }): Promise<unknown>
  installPlugin?(input: {
    source: string
    mode?: 'managed' | 'link'
    ref?: string
    force?: boolean
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<{ ok: boolean; error?: string; [k: string]: unknown }>
  runPluginSetup?(input: {
    id: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<{ ok: boolean; error?: string; [k: string]: unknown }>
  updatePlugin?(input: {
    id: string
    source?: string
    ref?: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<{ ok: boolean; error?: string; [k: string]: unknown }>
  removePlugin?(input: { id: string; force?: boolean }): Promise<{
    ok: boolean
    status?: number
    error?: string
    activeIntegrations?: string[]
    [k: string]: unknown
  }>
  reloadPlugin?(
    id: string,
  ): Promise<{ ok: boolean; id: string; reloadedCount: number; integrations: string[] }>
  readPluginInstallLog?(
    id: string,
    opts?: { tailBytes?: number },
  ): Promise<{
    ok: boolean
    status?: number
    error?: string
    id: string
    logPath?: string
    content: string
    truncated: boolean
  }>
  beginIntegrationAuth?(input: {
    id: string
    mode?: IntegrationAuthMode
  }): Promise<IntegrationAuthBeginResult>
  pollIntegrationAuth?(input: { id: string; sessionId: string }): Promise<IntegrationAuthPollResult>
  completeIntegrationAuth?(input: {
    id: string
    sessionId: string
    code?: string
    state?: string
    error?: string
    errorDescription?: string
    params?: Record<string, string>
  }): Promise<IntegrationAuthCompleteResult>
  handleIntegrationAuthCallback?(
    input: IntegrationAuthCallbackInput,
  ): Promise<IntegrationAuthCallbackResult>
  logoutIntegrationAuth?(id: string): Promise<IntegrationAuthLogoutResult>
  saveIntegrationsBatch?(
    by: string,
    cfgs: readonly IntegrationConfig[],
    opts?: IntegrationSaveOptions,
  ): Promise<RedactedIntegrationView[]>
  testIntegration?(input: {
    id?: string
    config?: IntegrationConfig
    clearSecrets?: string[]
  }): Promise<IntegrationTestResult>
  syncIntegrations?(id?: string): Promise<{
    ok: boolean
    refreshed: string[]
    errors: Record<string, string>
    watches: { checked: number; triggered: number; errors: number }
  }>
  listWatches?(opts?: { planId?: number; integrationId?: string; by?: ReadAuthzCaller }): {
    watches: unknown[]
    wakeups: unknown[]
  }
  cancelWatch?(
    kind: 'watch' | 'wakeup',
    id: string,
    by: ReadAuthzCaller,
  ): { ok: true; cancelled: boolean } | { ok: false; status: number; error: string }
  notifySession?(input: {
    target: SessionTarget
    topic: string
    title: string
    body: string
    sender: string
    sourceKind?: string
    dedupeKey?: string
  }):
    | { ok: true; noticeId: string; deduped?: boolean }
    | { ok: false; status: number; error: string }
  listPlans?(opts?: {
    projectId?: string
    project?: string
    status?: PlanStatus
    includeArchived?: boolean
    initiator?: string
  }): PlanSummaryView[]
  getPlan?(
    planRef: number | string,
    opts?: { includeArtifactBodies?: boolean },
  ): PlanDetailView | null
  getPlanOwner?(planRef: number | string): { id: number; initiator: string } | null
  executePlan?(
    planRef: number | string,
    opts: {
      mode: 'auto' | 'backlog'
      stepKeys?: string[]
      roleOverrides?: Record<string, string>
      by: { login: string; admin: boolean }
    },
  ): { ok: true; result: PlanExecuteResult } | { ok: false; status: number; error: string }
  startPlanBacklog?(
    planRef: number | string,
    opts: { ticketIds?: string[]; by: { login: string; admin: boolean } },
  ):
    | { ok: true; plan: PlanDetailView; startedTicketIds: string[] }
    | { ok: false; status: number; error: string }
  testHook?(
    input: { id?: string; hook?: HookConfig; event?: HookEvent },
    by: { login: string; admin: boolean },
  ): Promise<{ ok: true; result: HookTestResult } | { ok: false; status: number; error: string }>
  savePlanHook?(
    planRef: number | string,
    input: SavePlanHookInput,
    by: { login: string; admin: boolean },
  ):
    | { ok: true; entry: PlanHookEntry; hooks: ResolvedPlanHookView[] }
    | { ok: false; status: number; error: string }
  deletePlanHook?(
    planRef: number | string,
    hookId: string,
    by: { login: string; admin: boolean },
  ):
    | { ok: true; deleted: boolean; hooks: ResolvedPlanHookView[] }
    | { ok: false; status: number; error: string }
  registerPlanTarget?(
    planRef: number | string,
    input: { key: string; path: string; kind?: PlanTargetKind; note?: string },
    by: { login: string; admin: boolean },
  ):
    | { ok: true; target: PlanTargetRecord; targets: PlanTargetRecord[] }
    | { ok: false; status: number; error: string }
  removePlanTarget?(
    planRef: number | string,
    key: string,
    by: { login: string; admin: boolean },
  ):
    | { ok: true; removed: boolean; targets: PlanTargetRecord[] }
    | { ok: false; status: number; error: string }
  hasPlanSessions?: boolean
  sendPlanMessage?(
    planRef: number | string,
    input: {
      text: string
      by: { login: string; admin: boolean }
      triggerId?: string
      images?: ReturnType<typeof parseImagesInput>
      replyToId?: number
    },
  ):
    | { ok: true; planId: number; sessionId: string; messageId: number }
    | { ok: false; status: number; error: string }
  planActivity?(
    planRef: number | string,
    after?: number,
    by?: ReadAuthzCaller,
  ): { ok: true; items: PlanActivityEntry[] } | { ok: false; status: number; error: string }
  receive(event: SourceEvent): Disposition
  ensureClientSource?(
    factory: (deliver: (thread: string, body: string) => void) => Source<any>,
  ): void
  recordDecision(input: {
    kind: DecisionLogKind
    topic: string
    quote: string
    by: string
    scope?: string
    ticketId?: string
  }): DecisionLogEntry
  updateDecision?(
    id: number,
    input: {
      kind?: DecisionLogKind
      topic?: string
      quote?: string
      scope?: string | null
      by: string
    },
  ): DecisionLogEntry | null
  deleteDecision?(id: number, by: string): boolean
  listCheckpoints?(
    ticketId: string,
    by: { login: string; admin: boolean; scope?: string },
  ): Promise<ListCheckpointsResult>
  diffCheckpoint?(
    ticketId: string,
    checkpointId: string,
    by: { login: string; admin: boolean; scope?: string },
  ): Promise<DiffCheckpointResult>
  rewindTicket?(
    ticketId: string,
    checkpointId: string | undefined,
    by: { login: string; admin: boolean },
  ): Promise<RewindTicketResult>
  branchTicket?(input: BranchTicketInput): Promise<BranchTicketResult>
  terminal?: TerminalManager
  scratchRoot?: string
  buildInfo?: HubBuildInfo
  subscribeChanges?(fn: (ev: HubChangeEvent) => void): () => void
  subscribeUiActions?(
    login: string,
    clientSessionId: string,
    fn: (ev: UiActionEvent) => void,
  ): () => void
  auditDebugQuery?(by: string, op: string, filters?: Record<string, unknown>): void
}

export interface ClientApiOptions {
  terminal?: TerminalManager
  externalIssues?: ExternalIssuesService
}

export interface ClientApiHandlers {
  clientApi: (req: IncomingMessage, res: ServerResponse) => Promise<unknown>
  clientWs: (req: IncomingMessage, socket: Duplex, head: Buffer) => void
  terminalWs: (req: IncomingMessage, socket: Duplex, head: Buffer) => void
}

export interface RouteDef {
  admin?: boolean
  run: (d: ClientApiDeps, user: User, body: any) => Promise<any>
}

export const fail = (status: number, error: string, extra?: Record<string, unknown>) =>
  extra ? { status, error, ...extra } : { status, error }

export function canGlobalDebug(user: ReadAuthzCaller): boolean {
  return user.admin || user.scope === 'readonly_debug'
}

export function canReadInitiator(
  user: ReadAuthzCaller,
  initiator: string | null | undefined,
  opts?: { allowGlobalDebug?: boolean },
): boolean {
  if (user.admin) return true
  if (opts?.allowGlobalDebug && user.scope === 'readonly_debug') return true
  const login = user.login.trim()
  const normalized = initiator?.trim()
  return Boolean(login && normalized && normalized === login)
}

export function canReadTicket(
  d: Pick<ClientApiDeps, 'queries'>,
  user: ReadAuthzCaller,
  ticketId: string,
  opts?: { allowGlobalDebug?: boolean },
): boolean {
  if (user.admin) return true
  if (opts?.allowGlobalDebug && user.scope === 'readonly_debug') return true
  const placement = d.queries.getTicketPlacement(ticketId)
  return canReadInitiator(user, placement?.initiator, opts)
}

export function canReadPlan(
  d: Pick<ClientApiDeps, 'planInitiator'>,
  user: ReadAuthzCaller,
  planRef: number | string,
  opts?: { allowGlobalDebug?: boolean },
): boolean {
  if (user.admin) return true
  if (opts?.allowGlobalDebug && user.scope === 'readonly_debug') return true
  return canReadInitiator(user, d.planInitiator?.(planRef), opts)
}

export function canReadWhyRef(
  d: Pick<ClientApiDeps, 'queries'>,
  user: ReadAuthzCaller,
  ref: string,
  why: WhyView,
  opts?: { allowGlobalDebug?: boolean },
): boolean {
  if (user.admin) return true
  if (opts?.allowGlobalDebug && user.scope === 'readonly_debug') return true
  if (d.queries.ticketExists(ref)) {
    return canReadTicket(d, user, ref, opts)
  }
  if (why.ticketId) {
    return canReadTicket(d, user, why.ticketId, opts)
  }
  if (why.ticketIds && why.ticketIds.length > 0) {
    return why.ticketIds.every((id) => canReadTicket(d, user, id, opts))
  }
  if (why.triggerId) {
    return canReadInitiator(user, d.queries.getTriggerActorLogin(why.triggerId), opts)
  }
  return false
}

export function requireNonEmpty(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined
  const trimmed = raw.trim()
  return trimmed || undefined
}

export function resolveRequestId(
  raw: unknown,
): { ok: true; value: string } | { ok: false; error: string } {
  if (raw === undefined || raw === null || raw === '') return { ok: true, value: randomUUID() }
  const str = String(raw)
  if (!/^[A-Za-z0-9._-]{1,100}$/.test(str) || str === '.' || str === '..') {
    return { ok: false, error: 'bad request id' }
  }
  return { ok: true, value: str }
}

export function parseTaskScheduleArgs(
  d: Pick<ClientApiDeps, 'queries' | 'roles'>,
  user: ReadAuthzCaller,
  b: any,
):
  | {
      ok: true
      role?: string
      dependsOn?: string[]
      startMode?: 'immediate' | 'backlog'
      externalIssue?: ExternalIssueRef
    }
  | { ok: false; error: string } {
  const role = requireNonEmpty(b?.role)
  if (role && d.roles?.length && !d.roles.some((r) => r.name === role)) {
    return { ok: false, error: `unknown role ${role}` }
  }
  let dependsOn: string[] | undefined
  if (b?.dependsOn !== undefined && b?.dependsOn !== null) {
    if (!Array.isArray(b.dependsOn))
      return { ok: false, error: 'dependsOn must be an array of ticket IDs' }
    dependsOn = [
      ...new Set<string>(b.dependsOn.map((x: unknown) => String(x).trim()).filter(Boolean)),
    ]
    for (const depId of dependsOn) {
      if (!d.queries.ticketExists(depId) || !canReadTicket(d, user, depId))
        return { ok: false, error: `unknown dependency ticket ${depId}` }
    }
  }
  let startMode: 'immediate' | 'backlog' | undefined
  if (b?.startMode !== undefined && b?.startMode !== null && b?.startMode !== '') {
    if (b.startMode !== 'immediate' && b.startMode !== 'backlog') {
      return { ok: false, error: 'startMode must be immediate or backlog' }
    }
    startMode = b.startMode
  }
  let externalIssue: ExternalIssueRef | undefined
  if (b?.externalIssue !== undefined && b?.externalIssue !== null) {
    externalIssue = parseExternalIssueRef(b.externalIssue)
    if (!externalIssue) {
      return {
        ok: false,
        error:
          'externalIssue must have provider (github|linear), identifier, and https provider url',
      }
    }
  }
  return {
    ok: true,
    ...(role ? { role } : {}),
    ...(dependsOn?.length ? { dependsOn } : {}),
    ...(startMode ? { startMode } : {}),
    ...(externalIssue ? { externalIssue } : {}),
  }
}

export interface ParsedSessionOverrides {
  permissionMode?: ClaudePermissionMode | null
  sandboxPolicy?: CodexSandboxPolicy | null
  effort?: ThinkingLevel | null
}

type TicketPlacementOverrideRef = NonNullable<ReturnType<ClientApiQueries['getTicketPlacement']>>

function resolveCandidateProfiles(
  d: Pick<ClientApiDeps, 'profiles' | 'roles' | 'defaultRole' | 'queries'>,
  opts?: { role?: string; ticketId?: string; placement?: TicketPlacementOverrideRef },
): { profiles: ProfileInfo[]; role?: RoleConfig } {
  const allProfiles = d.profiles ?? []
  const roles = d.roles ?? []
  const roleRef = opts?.role ?? opts?.placement?.role ?? d.defaultRole
  const role = roleRef ? findRoleByRef(roles, { name: roleRef }) : undefined

  if (opts?.ticketId) {
    const assignee = d.queries.latestAssignee(opts.ticketId) as { profile?: string } | undefined
    if (assignee?.profile) {
      const assigned = allProfiles.filter((p) => p.id === assignee.profile)
      if (assigned.length > 0) return { profiles: assigned, role }
    }
  }
  if (role?.workers?.length) {
    const roleWorkers = allProfiles.filter((p) => role.workers.includes(p.id))
    if (roleWorkers.length > 0) return { profiles: roleWorkers, role }
  }
  return { profiles: allProfiles, role }
}

export function parseSessionOverrideArgs(
  d: Pick<
    ClientApiDeps,
    'profiles' | 'roles' | 'defaultRole' | 'review' | 'modelCatalog' | 'queries'
  >,
  user: ReadAuthzCaller,
  b: any,
  opts?: {
    mode?: string
    role?: string
    ticketId?: string
    placement?: TicketPlacementOverrideRef
    allowClear?: boolean
  },
): ({ ok: true } & ParsedSessionOverrides) | { ok: false; status: 400 | 403; error: string } {
  let permissionMode: ClaudePermissionMode | null | undefined
  let sandboxPolicy: CodexSandboxPolicy | null | undefined
  let effort: ThinkingLevel | null | undefined

  if (b?.permissionMode === null || b?.permissionMode === '') {
    if (opts?.allowClear) permissionMode = null
  } else if (b?.permissionMode !== undefined) {
    try {
      permissionMode = parsePermissionMode(b.permissionMode, 'permissionMode')
    } catch (e) {
      return { ok: false, status: 400, error: e instanceof Error ? e.message : String(e) }
    }
  }

  if (b?.sandboxPolicy === null || b?.sandboxPolicy === '') {
    if (opts?.allowClear) sandboxPolicy = null
  } else if (b?.sandboxPolicy !== undefined) {
    try {
      sandboxPolicy = parseSandboxPolicy(b.sandboxPolicy, 'sandboxPolicy')
    } catch (e) {
      return { ok: false, status: 400, error: e instanceof Error ? e.message : String(e) }
    }
  }

  if (b?.effort === null || b?.effort === '') {
    if (opts?.allowClear) effort = null
  } else if (b?.effort !== undefined) {
    try {
      effort = parseThinkingLevel(b.effort, 'effort')
    } catch (e) {
      return { ok: false, status: 400, error: e instanceof Error ? e.message : String(e) }
    }
  }

  const { profiles: candidates, role } = resolveCandidateProfiles(d, opts)

  // Cross-agent invalid override checks (400): reject fields that cannot apply to any candidate.
  if (candidates.length > 0) {
    if (permissionMode) {
      if (candidates.every((p) => p.agent === 'codex')) {
        return {
          ok: false,
          status: 400,
          error: 'permissionMode is not supported for codex profiles; use sandboxPolicy instead',
        }
      }
      if (permissionMode !== 'plan' && candidates.every((p) => p.agent === 'pi')) {
        return {
          ok: false,
          status: 400,
          error: 'only permissionMode "plan" is supported for pi profiles',
        }
      }
    }
    if (sandboxPolicy) {
      if (candidates.every((p) => p.agent === 'claude_code')) {
        return {
          ok: false,
          status: 400,
          error:
            'sandboxPolicy is not supported for claude_code profiles; use permissionMode instead',
        }
      }
      if (sandboxPolicy !== 'read-only' && candidates.every((p) => p.agent === 'pi')) {
        return {
          ok: false,
          status: 400,
          error: 'only sandboxPolicy "read-only" is supported for pi profiles',
        }
      }
    }
  }

  const readOnlyTicket = isReadOnlyTicket({
    mode: opts?.mode,
    role: opts?.role ?? role?.name,
    placement: opts?.placement,
    review: d.review,
  })

  if (readOnlyTicket) {
    if (permissionMode && permissionMode !== 'plan') {
      return {
        ok: false,
        status: 403,
        error: 'write-capable permissionMode is not allowed on read-only tickets',
      }
    }
    if (sandboxPolicy && sandboxPolicy !== 'read-only') {
      return {
        ok: false,
        status: 403,
        error: 'write-capable sandboxPolicy is not allowed on read-only tickets',
      }
    }
  }

  if (isHighRiskPermissionOverride({ permissionMode, sandboxPolicy }) && !user.admin) {
    return {
      ok: false,
      status: 403,
      error: 'only admins can select full-access permission modes',
    }
  }

  if (permissionMode) {
    const claudeProfiles = candidates.filter((p) => p.agent === 'claude_code')
    if (
      claudeProfiles.length > 0 &&
      !claudeProfiles.some((p) =>
        isPermissionModeWithinCeiling(permissionMode, effectiveClaudePermissionCeiling(p)),
      )
    ) {
      return {
        ok: false,
        status: 403,
        error: `permissionMode "${permissionMode}" exceeds the configured worker profile ceiling`,
      }
    }
  }

  if (sandboxPolicy) {
    const codexProfiles = candidates.filter((p) => p.agent === 'codex')
    if (
      codexProfiles.length > 0 &&
      !codexProfiles.some((p) =>
        isSandboxPolicyWithinCeiling(sandboxPolicy, effectiveCodexSandboxCeiling(p)),
      )
    ) {
      return {
        ok: false,
        status: 403,
        error: `sandboxPolicy "${sandboxPolicy}" exceeds the configured worker profile ceiling`,
      }
    }
  }

  if (effort && d.modelCatalog) {
    const modelRefs: Array<{ provider?: string; modelId: string }> = []
    for (const p of candidates) {
      if (p.model) {
        modelRefs.push({ provider: p.piProvider ?? p.provider.name, modelId: p.model })
      }
    }
    if (modelRefs.length === 0 && role?.model?.modelId) {
      modelRefs.push({ provider: role.model.provider.name, modelId: role.model.modelId })
    }
    if (modelRefs.length > 0) {
      const allowedLists = modelRefs.map((ref) =>
        modelAllowedEfforts(d.modelCatalog, ref.provider, ref.modelId),
      )
      if (!allowedLists.some((allowed) => allowed.includes(effort))) {
        const union = [...new Set(allowedLists.flat())]
        return {
          ok: false,
          status: 400,
          error: `effort must be one of: ${union.join(', ')}`,
        }
      }
    }
  }

  return {
    ok: true,
    ...(permissionMode !== undefined ? { permissionMode } : {}),
    ...(sandboxPolicy !== undefined ? { sandboxPolicy } : {}),
    ...(effort !== undefined ? { effort } : {}),
  }
}

export async function planChannelImages(
  d: ClientApiDeps,
  raw: unknown,
  requestId: string,
): Promise<
  { ok: true; images: ReturnType<typeof parseImagesInput> } | { ok: false; error: string }
> {
  if (raw === undefined || raw === null) return { ok: true, images: [] }
  let images: ReturnType<typeof parseImagesInput>
  try {
    images = parseImagesInput(raw)
  } catch (e) {
    return { ok: false, error: e instanceof Error ? e.message : String(e) }
  }
  if (!images.length) return { ok: true, images }
  if (!d.attachmentsDir)
    return { ok: false, error: 'image attachments are not available on this hub' }
  try {
    return {
      ok: true,
      images: await saveImageAttachments(
        images,
        join(d.attachmentsDir, requestId),
        requestId,
        d.attachmentsDir,
      ),
    }
  } catch (e) {
    return { ok: false, error: e instanceof Error ? e.message : String(e) }
  }
}

export function parseOptionalReplyToId(
  rawId: unknown,
): { ok: true; replyToId?: number } | { ok: false; error: string } {
  if (rawId === undefined || rawId === null || rawId === '') return { ok: true }
  if (typeof rawId !== 'number' && typeof rawId !== 'string') {
    return { ok: false, error: 'invalid replyToId' }
  }
  const id = Number(rawId)
  if (!Number.isInteger(id) || id <= 0) return { ok: false, error: 'invalid replyToId' }
  return { ok: true, replyToId: id }
}

export function guiReplyMeta(
  d: ClientApiDeps,
  user: User,
  rawId: unknown,
): Pick<GuiEvent, 'replyToId' | 'replyTo'> {
  const id = Number(rawId)
  if (!Number.isInteger(id) || id <= 0) return {}
  const target = user.admin
    ? d.queries.conversationItemById(id)
    : d.queries.conversationItemByIdForOwner(id, user.login)
  if (!target) return user.admin ? { replyToId: id } : {}
  const clean = stripSkillAppendix(target.text).replace(/\s+/g, ' ').trim()
  const preview = clean.length > 200 ? `${clean.slice(0, 199)}…` : clean
  return {
    replyToId: id,
    replyTo: { id: target.id, author: target.role ?? target.author, preview },
  }
}

export async function resolveEventFiles(
  d: ClientApiDeps,
  user: User,
  opts: {
    text: string
    scope?: string
    extraFiles?: unknown
    projectRoot?: string
    gitWorkspace?: boolean
  },
): Promise<AttachedFile[]> {
  const mentioned = extractFileMentions(opts.text)
  const extra = Array.isArray(opts.extraFiles)
    ? opts.extraFiles.map((x) => String(x ?? '').trim()).filter(Boolean)
    : []
  const rawPaths = [...mentioned, ...extra]
  if (!rawPaths.length) return []
  let projectRoot = opts.projectRoot
  let gitWorkspace = opts.gitWorkspace ?? false
  if (projectRoot === undefined && !gitWorkspace) {
    const project = resolveProject(d.projects ?? [], { text: opts.text, scope: opts.scope })
    projectRoot = project?.kind === 'local' ? project.path : undefined
    gitWorkspace = project?.kind === 'git'
  }
  const projectRoots = (d.projects ?? [])
    .filter((p) => p.kind === 'local' && !!p.path)
    .map((p) => p.path!)
  return resolveAttachedFiles(rawPaths, {
    projectRoot,
    projectRoots,
    allowHostPaths: user.admin,
    gitWorkspace,
  })
}

export async function submitClientAsk(
  d: ClientApiDeps,
  user: User,
  e: CliEvent | GuiEvent,
  extraFiles?: unknown,
  workspaceOpts?: { projectRoot?: string; gitWorkspace?: boolean },
  rawImages?: unknown,
) {
  let images: ReturnType<typeof parseImagesInput> = []
  const req = resolveRequestId(e.requestId)
  if (!req.ok) return fail(400, req.error)
  if (rawImages !== undefined && rawImages !== null) {
    try {
      images = parseImagesInput(rawImages)
    } catch (err) {
      return fail(400, err instanceof Error ? err.message : String(err))
    }
    if (images.length) {
      if (!d.attachmentsDir) return fail(400, 'image attachments are not available on this hub')
      images = await saveImageAttachments(
        images,
        join(d.attachmentsDir, req.value),
        req.value,
        d.attachmentsDir,
      )
    }
  }
  if (!String(e.text ?? '').trim() && !images.length) return fail(400, 'text is empty')
  const files = await resolveEventFiles(d, user, {
    text: e.text,
    scope: e.scope,
    extraFiles,
    projectRoot: workspaceOpts?.projectRoot,
    gitWorkspace: workspaceOpts?.gitWorkspace,
  })
  const baseEvent = { ...e, requestId: req.value }
  const withFiles = files.length ? { ...baseEvent, files } : baseEvent
  const event = images.length ? { ...withFiles, images } : withFiles
  const disposition = d.receive(event)
  d.kick()
  const fileWarnings = files
    .filter((f) => f.missing || f.error)
    .map((f) => `${f.path}: ${f.error ?? 'file not found'}`)
  return {
    disposition,
    triggerId: `${e.source}:${e.kind}:${req.value}`,
    ...(fileWarnings.length ? { fileWarnings } : {}),
  }
}

export async function submitClientReply(d: ClientApiDeps, user: User, b: any) {
  const ticketId = requireNonEmpty(b.ticketId)
  if (!ticketId) return fail(400, 'ticketId is required')
  const existing = d.inspect.ticket(ticketId)
  if (!existing) return fail(404, 'no such ticket')
  if (!String(b.text ?? '').trim() && !Array.isArray(b.images)) return fail(400, 'text is empty')
  const req = resolveRequestId(b.requestId)
  if (!req.ok) return fail(400, req.error)
  const sched = parseTaskScheduleArgs(d, user, { role: b.role })
  if (!sched.ok) return fail(400, sched.error)
  const placement = d.queries.getTicketPlacement(ticketId)
  if (!user.admin && placement?.initiator !== user.login) {
    return fail(403, 'only the person who asked or an admin can reply to this ticket')
  }
  const overrides = parseSessionOverrideArgs(d, user, b, {
    role: sched.role,
    ticketId,
    placement: placement ?? undefined,
    allowClear: true,
  })
  if (!overrides.ok) return fail(overrides.status, overrides.error)
  const existingThread = d.queries.listClientThreads(ticketId).at(-1)
  const hasGuiReplyRef = Number.isInteger(Number(b.replyToId)) && Number(b.replyToId) > 0
  const thread = existingThread ?? `${hasGuiReplyRef ? 'gui' : 'cli'}:${req.value}`
  if (existing.phase === 'ended' || existing.phase === 'archived') {
    if (d.reopenTicket(ticketId, user, thread) === 'forbidden') {
      return fail(
        403,
        'that ticket has ended; only the person who asked or an admin can take it up again',
      )
    }
  } else if (!existingThread) {
    d.queries.ensureTicketSubscription(ticketId, thread)
  }
  const cursor = d.queries.listTicketMessages(ticketId, 0).at(-1)?.id ?? 0
  const activityCursor = d.queries.listTicketActivity(ticketId, 0, 1).at(-1)?.id ?? 0
  const source = thread.startsWith('gui:') ? 'gui' : 'cli'
  const replyMeta = source === 'gui' ? guiReplyMeta(d, user, b.replyToId) : {}
  const projectRoot = placement?.workspace?.kind === 'local' ? placement.workspace.path : undefined
  const gitWorkspace = placement?.workspace?.kind === 'git'
  const to =
    typeof b.to === 'string' && b.to.trim() ? b.to.trim() : hasGuiReplyRef ? 'main' : ticketId
  const r = await submitClientAsk(
    d,
    user,
    {
      source,
      kind: 'reply',
      requestId: req.value,
      login: user.login,
      text: b.text,
      thread,
      ...(placement?.scope ? { scope: placement.scope } : {}),
      ...(sched.role ? { role: sched.role } : {}),
      ...(overrides.permissionMode !== undefined
        ? { permissionMode: overrides.permissionMode }
        : {}),
      ...(overrides.sandboxPolicy !== undefined ? { sandboxPolicy: overrides.sandboxPolicy } : {}),
      ...(overrides.effort !== undefined ? { effort: overrides.effort } : {}),
      to,
      ...replyMeta,
    },
    b.files,
    { projectRoot, gitWorkspace },
    b.images,
  )
  return 'error' in r ? r : { ...r, ticketId, cursor, activityCursor }
}

export function waitForChange(d: ClientApiDeps, waitMs: number, ticketId?: string): Promise<void> {
  if (waitMs <= 0) return Promise.resolve()
  if (!d.subscribeChanges) {
    return new Promise((r) => setTimeout(r, Math.min(waitMs, 50)))
  }
  return new Promise((resolve) => {
    let done = false
    const finish = () => {
      if (done) return
      done = true
      clearTimeout(timer)
      unsub()
      resolve()
    }
    const timer = setTimeout(finish, Math.min(waitMs, 1000))
    const unsub = d.subscribeChanges!((ev) => {
      if (!ticketId || !ev.ticketId || ev.ticketId === ticketId) finish()
    })
  })
}

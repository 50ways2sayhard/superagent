// Shared types and helpers for `src/api/routes/*` and `src/api/http.ts`.
// Zero direct SQLite access: all DB reads/writes flow through `d.queries` or Hub service methods.
import { randomUUID } from 'node:crypto'
import { join } from 'node:path'
import type { IncomingMessage, ServerResponse } from 'node:http'
import type { Duplex } from 'node:stream'
import type { Source, SourceEvent } from '../../domain/source.ts'
import type {
  LocalSkillSummary,
  ProfileInfo,
  RuntimeProbeResult,
  SkillFileContent,
} from '../../protocol/assignment.ts'
import type { HubBuildInfo } from '../../protocol/health.ts'
import type {
  HookConfig,
  HookEvent,
  HookRunStatus,
  HookRunView,
  HookTestResult,
  PlanHookEntry,
  PlanTargetKind,
  PlanTargetRecord,
  ResolvedPlanHookView,
} from '../../protocol/hooks.ts'
import type { ProjectConfig, RoleConfig } from '../../config/defaults.ts'
import type { ModelCatalog } from '../../config/models.ts'
import type { CliEvent } from '../../adapters/sources/cli.ts'
import type { GuiEvent } from '../../adapters/sources/gui.ts'
import type { TerminalManager } from '../../adapters/terminal/manager.ts'
import type {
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
import type { CronJob } from '../../hub/services/cron.ts'
import type { CronJobStatusView } from '../../hub/hub.ts'
import type { Inspector } from '../../hub/inspect/index.ts'
import type { WhyView } from '../../hub/inspect/why.ts'
import type { FeedbackLabel } from '../../hub/inspect/replay.ts'
import type { SessionContextSnapshot } from '../../hub/session/context-inspect.ts'
import type { DecisionLogEntry, DecisionLogKind } from '../../hub/services/decision-log.ts'
import type { Disposition } from '../../hub/engine/intake.ts'
import type { HubChangeEvent } from '../../hub/engine/context.ts'
import type {
  DiffCheckpointResult,
  ListCheckpointsResult,
  RewindTicketResult,
} from '../../hub/engine/checkpoints.ts'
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
  CreatePlanInput,
  PlanActivityEntry,
  PlanDetailView,
  PlanExecuteResult,
  PlanExportResult,
  PlanStatus,
  PlanSummaryView,
  UpdatePlanPatch,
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

export type { HubBuildInfo }

export const MAX_WAIT_MS = 25_000
export const ACTIVITY_TAIL = 500

export interface ClientApiDeps {
  queries: ClientApiQueries
  now?(): number
  // Hub-host directory where pasted image attachments are stored for workers to read.
  attachmentsDir?: string
  users: Users
  inspect: Inspector
  roles?: RoleConfig[]
  defaultRole?: string
  projects?: ProjectConfig[]
  profiles?: ProfileInfo[]
  capabilityClasses?: string[]
  mainSessionModel?: MainSessionModel | null
  modelCatalog?: ModelCatalog
  setRoles?(
    by: string,
    roles: RoleConfig[],
    opts?: {
      renamed?: { from: string; to: string }
      force?: boolean
      onClearedProjectOwners?: (names: string[]) => void
    },
  ): RoleConfig[]
  setProfiles?(
    by: string,
    profiles: ProfileInfo[],
    opts?: { renamed?: { from: string; to: string } },
  ): ProfileInfo[]
  setProjects?(
    by: string,
    projects: ProjectConfig[],
    opts?: { renamed?: { from: string; to: string } },
  ): ProjectConfig[]
  setMainSessionModel?(by: string, model: MainSessionModel): Promise<MainSessionModel>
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
  inspectContext?(target?: string): Promise<SessionContextSnapshot | null>
  compactMainSession?(
    by: string,
    instructions?: string,
  ): Promise<
    | { ok: true; context: SessionContextSnapshot | null }
    | { ok: false; status: number; error: string }
  >
  getAutoArchiveDays?(): number
  setAutoArchiveDays?(by: string, days: number): number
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
  listCronJobs?(): CronJobStatusView[]
  saveCronJob?(by: string, job: CronJob, opts?: { renameFrom?: string }): CronJobStatusView[]
  deleteCronJob?(by: string, jobName: string): CronJobStatusView[]
  runCronJobNow?(by: string, jobName: string): { triggerId: string; job: string }
  listIntegrations?(): RedactedIntegrationView[]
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
  saveIntegration?(
    by: string,
    cfg: IntegrationConfig,
    opts?: IntegrationSaveOptions,
  ): Promise<RedactedIntegrationView>
  saveIntegrationsBatch?(
    by: string,
    cfgs: readonly IntegrationConfig[],
    opts?: IntegrationSaveOptions,
  ): Promise<RedactedIntegrationView[]>
  deleteIntegration?(
    by: string,
    id: string,
    opts?: { force?: boolean },
  ): Promise<{ ok: true } | { ok: false; status: number; error: string; activeWatches?: unknown[] }>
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
  listSkills?(): LocalSkillSummary[]
  readSkillFile?(name: string, relPath: string): Promise<SkillFileContent | null>
  reloadSkills?(by: string): Promise<LocalSkillSummary[]>
  probeRuntimes?(): Promise<RuntimeProbeResult[]>
  setTicketDeps?(
    ticketId: string,
    dependsOn: string[],
    by: { login: string; admin: boolean },
  ): { ok: true; unlocked: boolean } | { ok: false; status: number; error: string }
  startTicket?(
    ticketId: string,
    by: { login: string; admin: boolean },
  ): { ok: true; started: boolean } | { ok: false; status: number; error: string }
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
  createPlan?(
    input: CreatePlanInput,
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  updatePlan?(
    planRef: number | string,
    patch: UpdatePlanPatch,
    by: { login: string; admin: boolean },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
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
  acceptPlan?(
    planRef: number | string,
    opts: {
      by: { login: string; admin: boolean }
      skipHookIds?: string[]
      approvedPlanHookIds?: string[]
    },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  cancelPlan?(
    planRef: number | string,
    opts: {
      stopRunningTickets?: boolean
      reason?: string
      by: { login: string; admin: boolean }
      skipHookIds?: string[]
      approvedPlanHookIds?: string[]
    },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  hooksConfigurable?: boolean
  listHooks?(opts?: { projectId?: string; project?: string }): HookConfig[]
  saveHook?(by: string, hook: HookConfig, opts?: { renameFrom?: string }): HookConfig[]
  deleteHook?(by: string, id: string): HookConfig[]
  listHookRuns?(filter?: {
    planId?: number
    hookId?: string
    projectId?: string
    status?: HookRunStatus
    initiator?: string
    by?: ReadAuthzCaller
    limit?: number
  }): HookRunView[]
  readHookRunLog?(
    runId: string,
    opts?: { tailBytes?: number; by?: ReadAuthzCaller },
  ): Promise<
    | { ok: true; runId: string; logPath: string; content: string; truncated: boolean }
    | { ok: false; status: number; error: string }
  >
  retryHookRun?(
    runId: string,
    by: { login: string; admin: boolean },
  ): { ok: true; run: HookRunView } | { ok: false; status: number; error: string }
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
  archivePlan?(
    planRef: number | string,
    by: { login: string; admin: boolean },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  unarchivePlan?(
    planRef: number | string,
    by: { login: string; admin: boolean },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  deletePlan?(
    planRef: number | string,
    opts: { by: { login: string; admin: boolean } },
  ):
    | { ok: true; deletedPlanId: number; slug: string }
    | { ok: false; status: number; error: string }
  exportPlan?(
    planRef: number | string,
    by: { login: string; admin: boolean },
    opts?: { writeToProject?: boolean },
  ): { ok: true; result: PlanExportResult } | { ok: false; status: number; error: string }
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
  setPaused(by: string, pause: boolean, reason?: string): void
  addFeedback(
    ref: string,
    label: FeedbackLabel,
    by: string,
    note?: string,
  ): { triggerId: string; ticketId?: string } | null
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
  retryHealthItem?(kind: 'effect' | 'outbox', id: number, by: string): boolean
  dismissHealthItem?(kind: 'effect' | 'outbox', id: number, by: string): boolean
  stopTicket?(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): 'stopped' | 'not_found' | 'forbidden' | 'ended'
  retryTicket?(
    ticketId: string,
    by: { login: string; admin: boolean },
    opts?: { fresh?: boolean; profile?: string },
  ):
    | 'retried'
    | 'not_found'
    | 'forbidden'
    | 'ended'
    | 'busy'
    | 'unknown_profile'
    | 'incompatible_profile'
  closeTicket(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): 'closed' | 'not_found' | 'forbidden' | 'ended'
  archiveTicket(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): 'archived' | 'not_found' | 'forbidden' | 'already_archived' | 'in_progress'
  unarchiveTicket(
    ticketId: string,
    by: { login: string; admin: boolean },
  ): 'unarchived' | 'not_found' | 'forbidden' | 'not_archived'
  reopenTicket(
    ticketId: string,
    by: { login: string; admin: boolean },
    thread: string,
  ): 'reopened' | 'not_found' | 'forbidden' | 'open'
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
  terminal?: TerminalManager
  scratchRoot?: string
  buildInfo?: HubBuildInfo
  kick(): void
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

export interface ReadAuthzCaller {
  login: string
  admin: boolean
  scope?: User['scope']
}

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
  | { ok: true; role?: string; dependsOn?: string[]; startMode?: 'immediate' | 'backlog' }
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
  return {
    ok: true,
    ...(role ? { role } : {}),
    ...(dependsOn?.length ? { dependsOn } : {}),
    ...(startMode ? { startMode } : {}),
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

// The Hub: composes the Engine (single writer of domain state) with Sources, the main
// session, and an Executor. Every side effect is persisted to `effect` / `outbox` first and
// executed after commit (§1 principle 5).
import { createHash, randomUUID } from 'node:crypto'
import { dirname, join } from 'node:path'
import type {
  GovernanceSummarySourceDisplay,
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
  IntegrationManagerPort,
  IntegrationSaveOptions,
  IntegrationTestResult,
  NormalizedWebhookEvent,
  PluginInstallMode,
  PluginInstallResult,
  PluginIntegrationSettings,
  PluginLogsResult,
  PluginPreviewResult,
  PluginReloadResult,
  PluginRemoveResult,
  RedactedIntegrationView,
  SessionTarget,
} from '../domain/integration.ts'
import type { Source, SourceEvent } from '../domain/source.ts'
import type { ChannelAddress } from '../domain/trigger.ts'
import {
  cancelActiveWatchesForIntegration,
  cancelActiveWatchesForOwner,
  cancelExternalWatchById,
  cancelPendingWakeupById,
  cancelPendingWakeupsForOwner,
  countExternalWatches,
  countScheduledWakeups,
  deliverSessionNotice,
  getExternalWatchById,
  handleIncomingWebhookEvent,
  listExternalWatches,
  listScheduledWakeups,
  pollDueWatches,
  settleNoticeFallback,
  sweepDueWakeups,
  type ExternalWatchRecord,
  type ScheduledWakeupRecord,
} from './orchestration/notices.ts'
import {
  allowedEffortsForAgent,
  assertNoBudgetArgConflicts,
  assertNoPermissionArgConflicts,
  parseMaxConcurrent,
  parseMaxCostUsd,
  parseMaxTurns,
  parsePermissionMode,
  parseProfileEnv,
  parseSandboxPolicy,
  parseThinkingLevel,
  type DebugMcpConfig,
  type Executor,
  type LocalSkillSummary,
  type ProfileInfo,
  type RuntimeProbeResult,
  type SkillFileContent,
  type TicketTodoItem,
  type TicketTodoStatus,
} from '../protocol/assignment.ts'
import type {
  HookConfig,
  HookEvent,
  HookRunnerPort,
  HookRunStatus,
  HookRunView,
  HookTestResult,
  PlanHookEntry,
  PlanTargetKind,
  PlanTargetRecord,
  ResolvedPlanHookView,
} from '../protocol/hooks.ts'
import type { PreviewManagerPort } from '../protocol/preview.ts'
import { validateHooks } from '../config/hooks.ts'
import {
  ExplicitAcceptSession,
  type MainSession,
  type MainSessionModel,
} from './session/main-session.ts'
import type { ImageAttachment } from './shared/images.ts'
import { openStore, tx } from './store/db.ts'
import {
  getAssignmentCancelScope,
  getAssignmentStatusAndRole,
  hasAnyUnqueuedPendingAssignment,
  listAssignmentsForTicket,
} from './repos/assignments.ts'
import { insertCliMessage } from './repos/conversations.ts'
import {
  countTicketTodos,
  createTicketTodo as createTicketTodoRecord,
  deleteTicketTodo as deleteTicketTodoRecord,
  listTicketTodos as listTicketTodoRecords,
  MAX_TICKET_TODOS,
  toggleTicketTodo as toggleTicketTodoRecord,
  updateTicketTodo as updateTicketTodoRecord,
} from './repos/todos.ts'
import {
  dismissDeadEffect,
  dismissDeadOutbox,
  hasPendingCancelForScope,
  listDueOutbox,
  retryDeadEffect,
  retryDeadOutbox,
  wakeDeferredRelays,
} from './repos/effects.ts'
import { listTicketAssignmentEndedData } from './repos/journal.ts'
import { deleteStateByPrefix } from './repos/kv.ts'
import { getPlanById, getPlanOwner, getPlanSessionRef } from './repos/plans.ts'
import { getMemoryById } from './repos/memory.ts'
import {
  getTicketPlacementRaw,
  listOpenTicketRoles,
  listTicketsMissingProjectId,
  listTicketsWithPlacement,
  setTicketPlacementJson,
} from './repos/tickets.ts'
import { getScheduledWakeupById } from './repos/wakeups.ts'
import {
  findLatestTicketIdForTriggerDecision,
  findLatestTriggerByPrefix,
} from './repos/triggers.ts'
import { getQuestionInitiator } from './repos/questions.ts'
import {
  enqueueReply,
  notePhase,
  ticketChannel,
  type CommittedDecision,
  type Ctx,
  type HubChangeEvent,
} from './engine/context.ts'
import { formatProposalPlainText } from './control/plain-text.ts'
import { journal } from './store/journal.ts'
import { receive, type Disposition } from './engine/intake.ts'
import { failEval, runEval, runTitle } from './engine/eval.ts'
import { setTicketDependencies, startBacklogTicket } from './engine/dependencies.ts'
import {
  archiveTicket,
  cancelPendingInput,
  closeTicket,
  executorEvents,
  interruptAndRedirect,
  reconcile,
  reopenTicket,
  retryTicket,
  type RetryTicketOptions,
  runCancel,
  runLaunch,
  runRetry,
  stopTicket,
  sweepAutoArchive,
  unarchiveTicket,
  updatePendingInput,
} from './engine/assignments.ts'
import {
  diffTicketCheckpoint,
  listTicketCheckpointsView,
  rewindTicketWorkspace,
  type DiffCheckpointResult,
  type ListCheckpointsResult,
  type RewindTicketResult,
} from './engine/checkpoints.ts'
import {
  branchTicket as branchTicketEngine,
  type BranchTicketInput,
  type BranchTicketResult,
} from './engine/branch.ts'
import { sweepStalledTickets } from './engine/stall.ts'
import { providerAllowed, satisfies } from './engine/placement.ts'
import { inspector, type Inspector } from './inspect/index.ts'
import {
  claimNextEffect,
  deliverOutboxRow,
  outboxDestinationKey,
  runEffects,
  type EffectHandler,
} from './engine/effects.ts'
import {
  DEFAULT_SETTINGS,
  DEFAULT_TIMING,
  type ProjectConfig,
  type RoleConfig,
  type Settings,
  type Timing,
} from '../config/defaults.ts'
import { findProjectByRef, validateProjects } from './shared/projects.ts'
import { Users, type UserScope } from './store/users.ts'
import type { HubBuildInfo } from '../protocol/health.ts'
import { createClientApiQueries } from './store/client-queries.ts'
import {
  appendConversation,
  conversationImages,
  planConversationScope,
  resolveAuthorizedPlanReplyRef,
} from './store/conversation.ts'
import {
  runRelay,
  runRelayDeadline,
  runReviewDeadline,
  sweepRelayBackstop,
} from './engine/reports.ts'
import {
  cronSource,
  dueSlots,
  previewNextRuns,
  validateCronJob,
  type CronEvent,
  type CronJob,
} from './services/cron.ts'
import type { Rule } from './shared/policy.ts'
import { internalSource, type InternalEvent } from './shared/internal.ts'
import { paused, setPaused } from './services/pause.ts'
import { sessionEngine } from './session/engine.ts'
import { createControlEngine } from './control/engine.ts'
import {
  answerUserQuestion,
  dismissPendingHumanQuestionsForPlanInTx,
  dismissPendingQuestionsForTicket,
  dismissUserQuestion,
  listQuestions,
  type AnswerQuestionResult,
  type QuestionAnswerItem,
  type QuestionCardPayload,
  type QuestionRememberInput,
  type QuestionStatus,
} from './orchestration/questions.ts'
import {
  createProposalStore,
  type ControlConfirmMode,
  type ControlProposalRecord,
  type ControlProposalStatus,
  type ProposalCancelResult,
  type ProposalConfirmResult,
} from './control/proposals.ts'
import { createUiActionBroker } from './control/ui-actions.ts'
import type { SharedHubDeps } from './control/hub-deps.ts'
import {
  buildContextSnapshot,
  computeCacheStats,
  type ContextSectionInput,
  type SessionContextSnapshot,
} from './session/context-inspect.ts'
import {
  AutoRoleSessions,
  enqueueRoleCard,
  finishReviewVerdict,
  getReviewCycle,
  handleReviewWorkerUnplaced,
  handleRoleWorkerReport,
  roleEngine,
  runRoleCard,
  type RoleSessions,
} from './orchestration/roles.ts'
import {
  enqueuePlanCard,
  exportSyncedPlanDoc,
  failPlanCard,
  planEngine,
  runPlanCard,
  type PlanSessions,
} from './orchestration/plans/plan-sessions.ts'
import {
  clearSnooze,
  listActiveSnoozes,
  setSnooze,
  sweepExpiredSnoozes,
  type ClearSnoozeResult,
  type SetSnoozeResult,
  type SnoozeEntryView,
  type SnoozeTargetKind,
} from './services/snooze.ts'
import { addFeedback, type FeedbackLabel } from './inspect/replay.ts'
import { maybeRunIdleMemoryConsolidation } from './services/memory-consolidation.ts'
import {
  deleteDecisionLog,
  listDecisionLog,
  recordDecisionLog,
  updateDecisionLog,
  type DecisionLogEntry,
  type DecisionLogKind,
} from './services/decision-log.ts'
import {
  deleteMemory,
  dismissMemoryPromotion,
  formatConfirmedMemoryInspectorText,
  listAllMemories,
  promoteMemory,
  resolveEffectiveMemories,
  saveMemory,
  updateMemory,
  type MemoryHorizon,
  type MemoryMutationError,
  type MemoryMutationResult,
  type MemoryRecord,
  type MemoryScopeKind,
  type MemoryStatus,
  type MemoryTrust,
} from './services/memory.ts'
import { buildRoleSkillCatalogInputs } from './services/skill-budget.ts'
import {
  deletePlanHook as deletePlanHookService,
  executeHookEffect,
  normalizeHookCwd,
  registerPlanTarget as registerPlanTargetService,
  removePlanTarget as removePlanTargetService,
  retryHookRun as retryHookRunService,
  savePlanHook as savePlanHookService,
  setPlanHookContextVars,
  testHook as testHookService,
  type SavePlanHookInput,
  type TestHookInput,
} from './services/hooks.ts'
import {
  getHookRunById,
  getHookRunCwdById,
  listHookRuns as listHookRunsRepo,
} from './repos/hooks.ts'
import {
  sanitizeHookConfigForRead,
  sanitizeHookRunForRead,
  sanitizeHookRunLogForRead,
  shouldRedactHookRead,
} from './inspect/hooks.ts'
import {
  acceptPlan,
  archivePlan,
  backfillPlanProjectIds,
  cancelPlan,
  createPlan,
  deletePlan,
  executePlan,
  exportPlanToProjectFile,
  getPlanDetail,
  listPlans,
  notePlanStatus,
  readPlanActivity,
  renamePlanOrchestratorRole,
  renamePlanProject,
  resolvePlanId,
  startPlanBacklog,
  unarchivePlan,
  updatePlan,
  type CreatePlanInput,
  type PlanActivityEntry,
  type PlanDetailView,
  type PlanExecuteResult,
  type PlanExportResult,
  type PlanStatus,
  type PlanSummaryView,
  type UpdatePlanPatch,
} from './orchestration/plans/plans.ts'
import { modelContextWindow, type ModelCatalog } from '../config/models.ts'

export type { Disposition } from './engine/intake.ts'
export type {
  DecisionView,
  DeliverableFilter,
  DeliverableSourceSession,
  DeliverableView,
  DeliverableViewKind,
  Phase,
  TicketView,
} from './inspect/views.ts'
export type {
  SessionContextSnapshot,
  ContextZoneView,
  ContextSectionView,
  ContextCacheStats,
} from './session/context-inspect.ts'
export type { WhyView } from './inspect/why.ts'
export type { TraceEntry, TraceView } from './inspect/trace.ts'
export type { StatusItem, StatusView } from './inspect/status.ts'
export type { MetricsView, TicketUsage, UsageView } from './inspect/usage.ts'
export type { FeedbackLabel, ReplayItem, ReplayView } from './inspect/replay.ts'
export type { DecisionLogEntry, DecisionLogKind } from './services/decision-log.ts'
export type {
  MemoryHorizon,
  MemoryMutationError,
  MemoryMutationResult,
  MemoryPromotionProposal,
  MemoryRecord,
  MemoryScopeKind,
  MemorySourceKind,
  MemoryStatus,
  MemoryTrust,
} from './services/memory.ts'
export type {
  CollaborationMode,
  ProjectConfig,
  ProjectKind,
  RoleConfig,
  Settings,
  Timing,
} from '../config/defaults.ts'
export type {
  RoleCard,
  RoleEngine,
  RoleReportContext,
  RoleSessions,
  RoleTicketContext,
  RoleToolResult,
} from './orchestration/roles.ts'
export type {
  PlanCardEvent,
  PlanContextPayload,
  PlanEngine,
  PlanSessions,
} from './orchestration/plans/plan-sessions.ts'
export type {
  CreatePlanInput,
  PlanActivityEntry,
  PlanDetailView,
  PlanExecuteResult,
  PlanExportResult,
  PlanRoleSummary,
  PlanStatus,
  PlanStepInput,
  PlanStepView,
  PlanSummaryView,
  PlanTimelineEntry,
  UpdatePlanPatch,
} from './orchestration/plans/plans.ts'

export interface ActivateMainSessionInput {
  provider: string
  modelId: string
  apiKey?: string
  baseUrl?: string
  api?: 'openai-completions' | 'openai-responses' | 'anthropic-messages'
  thinkingLevel?: MainSessionModel['thinkingLevel']
}

export interface ActivatedMainSessionBundle {
  mainSession: MainSession
  roleSessions?: RoleSessions
  planSessions?: PlanSessions
  modelCatalog: ModelCatalog
  model: MainSessionModel
}

export interface ActivateMainSessionResult {
  model: MainSessionModel
  configurable: true
  models: ModelCatalog
  mainSessionStatus: 'active'
  degradedReasons: string[]
}

export interface ActivateMainSessionContext {
  roles: RoleConfig[]
  persistModel: (model: MainSessionModel) => void
  closePrevious: () => Promise<void>
  restorePrevious: (bundle: {
    mainSession: MainSession
    roleSessions?: RoleSessions
    planSessions?: PlanSessions
  }) => void
}

export interface HubOptions {
  dbPath: string
  allowlist: string[]
  sources: Source<any>[]
  resolveDynamicSource?: (name: string, integrationId?: string) => Source<any> | undefined
  resolveDynamicArtifact?: (url: string) => { threadId: string; url: string } | null
  mainSession: MainSession
  onMainSessionModelChanged?: (model: MainSessionModel) => void
  onActivateMainSession?: (
    input: ActivateMainSessionInput,
    ctx: ActivateMainSessionContext,
  ) => Promise<ActivatedMainSessionBundle>
  roleSessions?: RoleSessions
  planSessions?: PlanSessions
  // Prompt section builders injected by the wiring layer (`src/server/serve.ts`) so `src/hub/`
  // never imports `src/adapters/sessions/*` directly.
  promptSections?: {
    orchestrator?: (opts?: {
      activeSummary?: string
      decisionsSummary?: string
      memoriesSummary?: string
      notes?: string
    }) => {
      stable: ContextSectionInput[]
      adaptive: ContextSectionInput[]
    }
    role?: (
      role: RoleConfig,
      opts?: {
        isReviewer?: boolean
        mode?: 'work' | 'plan'
        stepsSummary?: string
        decisionsSummary?: string
        memoriesSummary?: string
        notes?: string
        boundSkills?: {
          name: string
          description?: string
          files?: string[]
          usageScore?: number
          content?: string
        }[]
      },
    ) => { stable: ContextSectionInput[]; adaptive: ContextSectionInput[] }
    plan?: (opts: {
      planId: number
      role?: RoleConfig
      isReadOnly: boolean
      memoriesSummary?: string
    }) => { stable: ContextSectionInput[]; adaptive: ContextSectionInput[] }
  }
  // Optional built-in client sources (`cli` / `gui`) injected by the wiring layer (`src/server/serve.ts`)
  // or `createClientApi(hub.apiDeps)`.
  clientSources?: ((deliver: (thread: string, body: string) => void) => Source<any>)[]
  // Which code this process loaded; surfaced by `GET /api/v1/health`.
  buildInfo?: HubBuildInfo
  executor: Executor
  settings?: Settings
  roles?: RoleConfig[]
  onRolesChanged?: (roles: RoleConfig[]) => void
  onProfilesChanged?: (profiles: ProfileInfo[]) => void
  projects?: ProjectConfig[]
  onProjectsChanged?: (projects: ProjectConfig[]) => void
  hooks?: HookConfig[]
  onHooksChanged?: (hooks: HookConfig[]) => void
  hookRunner?: HookRunnerPort
  preview?: PreviewManagerPort
  timing?: Partial<Timing>
  onAutoArchiveDaysChanged?: (days: number) => void
  modelCatalog?: ModelCatalog
  // Policy rules (rules.yaml, §6.2) and scheduled jobs (§6.3).
  rules?: Rule[]
  cron?: CronJob[]
  onCronChanged?: (jobs: CronJob[]) => void
  integrations?: IntegrationManagerPort
  resolveDebugMcp?: () => DebugMcpConfig | undefined
  now?: () => number
  log?: (entry: Record<string, unknown>) => void
}

export interface CronJobStatusView extends CronJob {
  nextRuns: number[]
  lastRunAt?: number
  lastTicketId?: string
  lastTicketPhase?: string
}

export interface Hub extends Inspector {
  receive(event: SourceEvent): Disposition
  // The pause switch (`superagent pause` / `resume`).
  setPaused(by: string, pause: boolean, reason?: string): void
  // Replace configured roles at runtime (validates against workers & data classes).
  setRoles(
    by: string,
    roles: RoleConfig[],
    opts?: {
      renamed?: { from: string; to: string }
      force?: boolean
      onClearedProjectOwners?: (names: string[]) => void
    },
  ): RoleConfig[]
  // Replace configured local worker profiles at runtime (validates against placement & roles).
  setProfiles(
    by: string,
    profiles: ProfileInfo[],
    opts?: { renamed?: { from: string; to: string } },
  ): ProfileInfo[]
  // Replace configured projects at runtime (validates paths/urls and ownerRole).
  setProjects(
    by: string,
    projects: ProjectConfig[],
    opts?: { renamed?: { from: string; to: string } },
  ): ProjectConfig[]
  getMainSessionModel(): MainSessionModel | null
  setMainSessionModel(by: string, model: MainSessionModel): Promise<MainSessionModel>
  activateMainSession(
    by: string,
    input: ActivateMainSessionInput,
  ): Promise<ActivateMainSessionResult>
  inspectContext(target?: string): Promise<SessionContextSnapshot | null>
  compactMainSession(
    by: string,
    instructions?: string,
  ): Promise<
    | { ok: true; context: SessionContextSnapshot | null }
    | { ok: false; status: number; error: string }
  >
  getAutoArchiveDays(): number
  setAutoArchiveDays(by: string, days: number): number
  getControlConfirmMode(): ControlConfirmMode
  setControlConfirmMode(by: string, mode: ControlConfirmMode): ControlConfirmMode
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
  listQuestions(opts?: {
    status?: QuestionStatus
    ticketId?: string
    planId?: number
    initiator?: string
    limit?: number
  }): QuestionCardPayload[]
  answerQuestion(args: {
    questionId: string
    answers: QuestionAnswerItem[]
    by: { login: string; admin: boolean }
    remember?: QuestionRememberInput
  }): AnswerQuestionResult
  dismissQuestion(args: {
    questionId: string
    by: { login: string; admin: boolean }
  }): AnswerQuestionResult
  listMemories(filter?: {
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
  getMemory(id: number): MemoryRecord | undefined
  saveMemory(input: {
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
  deleteMemory(id: number, by: string): { ok: true; id: number } | MemoryMutationError
  promoteMemory(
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
  dismissMemoryPromotion(memoryId: number, by: string): MemoryMutationResult | MemoryMutationError
  listSnoozes(opts?: { targetKind?: SnoozeTargetKind; initiator?: string }): SnoozeEntryView[]
  setSnooze(args: {
    targetKind: SnoozeTargetKind
    targetId: string
    snoozedUntil: number
    by: { login: string; admin: boolean }
  }): SetSnoozeResult
  clearSnooze(args: {
    targetKind: SnoozeTargetKind
    targetId: string
    by: { login: string; admin: boolean }
    reason?: string
  }): ClearSnoozeResult
  cronJobs(): CronJobStatusView[]
  saveCronJob(by: string, job: CronJob, opts?: { renameFrom?: string }): CronJobStatusView[]
  deleteCronJob(by: string, jobName: string): CronJobStatusView[]
  runCronJobNow(by: string, jobName: string): { triggerId: string; job: string }
  receiveWebhookEvent(
    integrationId: string,
    ev: NormalizedWebhookEvent,
  ): { matched: number; disposition: string }
  listIntegrations(): RedactedIntegrationView[]
  governanceSummary(by?: {
    login: string
    admin: boolean
    scope?: UserScope
  }): GovernanceSummaryView
  integrationDrivers(): IntegrationDriverDescriptor[]
  installedPlugins(): Promise<InstalledPluginManifest[]>
  previewPluginInstall(input: {
    source: string
    mode?: PluginInstallMode
    ref?: string
  }): Promise<PluginPreviewResult>
  installPlugin(input: {
    source: string
    mode?: PluginInstallMode
    ref?: string
    force?: boolean
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<PluginInstallResult>
  runPluginSetup(input: {
    id: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<PluginInstallResult>
  updatePlugin(input: {
    id: string
    source?: string
    ref?: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<PluginInstallResult>
  removePlugin(input: { id: string; force?: boolean }): Promise<PluginRemoveResult>
  reloadPlugin(id: string): Promise<PluginReloadResult>
  readPluginInstallLog(id: string, opts?: { tailBytes?: number }): Promise<PluginLogsResult>
  beginIntegrationAuth(input: {
    id: string
    mode?: IntegrationAuthMode
  }): Promise<IntegrationAuthBeginResult>
  pollIntegrationAuth(input: { id: string; sessionId: string }): Promise<IntegrationAuthPollResult>
  completeIntegrationAuth(input: {
    id: string
    sessionId: string
    code?: string
    state?: string
    error?: string
    errorDescription?: string
    params?: Record<string, string>
  }): Promise<IntegrationAuthCompleteResult>
  handleIntegrationAuthCallback(
    input: IntegrationAuthCallbackInput,
  ): Promise<IntegrationAuthCallbackResult>
  logoutIntegrationAuth(id: string): Promise<IntegrationAuthLogoutResult>
  saveIntegration(
    by: string,
    cfg: IntegrationConfig,
    opts?: IntegrationSaveOptions,
  ): Promise<RedactedIntegrationView>
  saveIntegrationsBatch(
    by: string,
    cfgs: readonly IntegrationConfig[],
    opts?: IntegrationSaveOptions,
  ): Promise<RedactedIntegrationView[]>
  deleteIntegration(
    by: string,
    id: string,
    opts?: { force?: boolean },
  ): Promise<
    | { ok: true }
    | { ok: false; status: number; error: string; activeWatches?: ExternalWatchRecord[] }
  >
  testIntegration(input: {
    id?: string
    config?: IntegrationConfig
    clearSecrets?: string[]
  }): Promise<IntegrationTestResult>
  syncIntegrations(id?: string): Promise<{
    ok: boolean
    refreshed: string[]
    errors: Record<string, string>
    watches: { checked: number; triggered: number; errors: number }
  }>
  listWatches(opts?: {
    planId?: number
    integrationId?: string
    by?: { login: string; admin: boolean; scope?: UserScope }
  }): {
    watches: Array<ExternalWatchRecord & { canCancel: boolean }>
    wakeups: Array<ScheduledWakeupRecord & { canCancel: boolean }>
  }
  cancelWatch(
    kind: 'watch' | 'wakeup',
    id: string,
    by: { login: string; admin: boolean; scope?: UserScope },
  ): { ok: true; cancelled: boolean } | { ok: false; status: number; error: string }
  notifySession(input: {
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
  listSkills(): LocalSkillSummary[]
  readSkillFile(name: string, relPath: string): Promise<SkillFileContent | null>
  reloadSkills(by: string): Promise<LocalSkillSummary[]>
  probeRuntimes(): Promise<RuntimeProbeResult[]>
  setTicketDeps(
    ticketId: string,
    dependsOn: string[],
    by: { login: string; admin: boolean },
  ): { ok: true; unlocked: boolean } | { ok: false; status: number; error: string }
  startTicket(
    ticketId: string,
    by: { login: string; admin: boolean },
  ): { ok: true; started: boolean } | { ok: false; status: number; error: string }
  listTicketTodos(
    ticketId: string,
    by: { login: string; admin: boolean; scope?: UserScope },
  ):
    | { ok: true; ticketId: string; todos: TicketTodoItem[]; openCount: number; totalCount: number }
    | { ok: false; status: number; error: string; code?: string }
  createTicketTodo(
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
  updateTicketTodo(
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
  toggleTicketTodo(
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
  deleteTicketTodo(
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
  listPlans(opts?: {
    projectId?: string
    project?: string
    status?: PlanStatus
    includeArchived?: boolean
    initiator?: string
  }): PlanSummaryView[]
  getPlan(
    planRef: number | string,
    opts?: { includeArtifactBodies?: boolean },
  ): PlanDetailView | null
  getPlanOwner(planRef: number | string): { id: number; initiator: string } | null
  createPlan(
    input: CreatePlanInput,
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  updatePlan(
    planRef: number | string,
    patch: UpdatePlanPatch,
    by: { login: string; admin: boolean },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  executePlan(
    planRef: number | string,
    opts: {
      mode: 'auto' | 'backlog'
      stepKeys?: string[]
      roleOverrides?: Record<string, string>
      by: { login: string; admin: boolean }
    },
  ): { ok: true; result: PlanExecuteResult } | { ok: false; status: number; error: string }
  startPlanBacklog(
    planRef: number | string,
    opts: { ticketIds?: string[]; by: { login: string; admin: boolean } },
  ):
    | { ok: true; plan: PlanDetailView; startedTicketIds: string[] }
    | { ok: false; status: number; error: string }
  acceptPlan(
    planRef: number | string,
    opts: {
      by: { login: string; admin: boolean }
      skipHookIds?: string[]
      approvedPlanHookIds?: string[]
    },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  cancelPlan(
    planRef: number | string,
    opts: {
      stopRunningTickets?: boolean
      reason?: string
      by: { login: string; admin: boolean }
      skipHookIds?: string[]
      approvedPlanHookIds?: string[]
    },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  listHooks(opts?: {
    projectId?: string
    project?: string
    by?: { login: string; admin: boolean; scope?: UserScope }
  }): HookConfig[]
  saveHook(by: string, hook: HookConfig, opts?: { renameFrom?: string }): HookConfig[]
  deleteHook(by: string, id: string): HookConfig[]
  listHookRuns(filter?: {
    planId?: number
    hookId?: string
    projectId?: string
    status?: HookRunStatus
    initiator?: string
    by?: { login: string; admin: boolean; scope?: UserScope }
    limit?: number
  }): HookRunView[]
  readHookRunLog(
    runId: string,
    opts?: { tailBytes?: number; by?: { login: string; admin: boolean; scope?: UserScope } },
  ): Promise<
    | { ok: true; runId: string; logPath?: string; content: string; truncated: boolean }
    | { ok: false; status: number; error: string }
  >
  retryHookRun(
    runId: string,
    by: { login: string; admin: boolean },
  ): { ok: true; run: HookRunView } | { ok: false; status: number; error: string }
  testHook(
    input: TestHookInput,
    by: { login: string; admin: boolean },
  ): Promise<{ ok: true; result: HookTestResult } | { ok: false; status: number; error: string }>
  savePlanHook(
    planRef: number | string,
    input: SavePlanHookInput,
    by: { login: string; admin: boolean },
  ):
    | { ok: true; entry: PlanHookEntry; hooks: ResolvedPlanHookView[] }
    | { ok: false; status: number; error: string }
  deletePlanHook(
    planRef: number | string,
    hookId: string,
    by: { login: string; admin: boolean },
  ):
    | { ok: true; deleted: boolean; hooks: ResolvedPlanHookView[] }
    | { ok: false; status: number; error: string }
  registerPlanTarget(
    planRef: number | string,
    input: { key: string; path: string; kind?: PlanTargetKind; note?: string },
    by: { login: string; admin: boolean },
  ):
    | { ok: true; target: PlanTargetRecord; targets: PlanTargetRecord[] }
    | { ok: false; status: number; error: string }
  removePlanTarget(
    planRef: number | string,
    key: string,
    by: { login: string; admin: boolean },
  ):
    | { ok: true; removed: boolean; targets: PlanTargetRecord[] }
    | { ok: false; status: number; error: string }
  setPlanHookVars(
    planRef: number | string,
    vars: Record<string, string>,
    opts: { merge?: boolean; by: { login: string; admin: boolean } },
  ): { ok: true; vars: Record<string, string> } | { ok: false; status: number; error: string }
  archivePlan(
    planRef: number | string,
    by: { login: string; admin: boolean },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  unarchivePlan(
    planRef: number | string,
    by: { login: string; admin: boolean },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  deletePlan(
    planRef: number | string,
    opts: { by: { login: string; admin: boolean } },
  ):
    | { ok: true; deletedPlanId: number; slug: string }
    | { ok: false; status: number; error: string }
  exportPlan(
    planRef: number | string,
    by: { login: string; admin: boolean },
    opts?: { writeToProject?: boolean },
  ): { ok: true; result: PlanExportResult } | { ok: false; status: number; error: string }
  sendPlanMessage(
    planRef: number | string,
    input: {
      text: string
      by: { login: string; admin: boolean }
      triggerId?: string
      images?: ImageAttachment[]
      replyToId?: number
    },
  ):
    | { ok: true; planId: number; sessionId: string; messageId: number }
    | { ok: false; status: number; error: string }
  planActivity(
    planRef: number | string,
    after?: number,
    by?: { login: string; admin: boolean; scope?: UserScope },
  ): { ok: true; items: PlanActivityEntry[] } | { ok: false; status: number; error: string }
  // Attach a feedback label (`correct`, `false_wake`, `missed_wake`, `bad_output`) to a Decision (§17.6).
  addFeedback(
    ref: string,
    label: FeedbackLabel,
    by: string,
    note?: string,
  ): { triggerId: string; ticketId?: string } | null
  // Record / update / delete standing rulings (`decided` or `wont_do`) in `decision_log` (§5.3, §11, §13).
  recordDecision(input: {
    kind: DecisionLogKind
    topic: string
    quote: string
    by: string
    scope?: string
    ticketId?: string
  }): DecisionLogEntry
  updateDecision(
    id: number,
    input: {
      kind?: DecisionLogKind
      topic?: string
      quote?: string
      scope?: string | null
      by: string
    },
  ): DecisionLogEntry | null
  deleteDecision(id: number, by: string): boolean
  // A person ends a Ticket (`superagent close`), stops its active run (`POST /api/v1/stop`), or retries (`POST /api/v1/retry`).
  stopTicket(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): ReturnType<typeof stopTicket>
  updatePendingInput(
    ticketId: string,
    inputId: number,
    text: string,
    by: { login: string; admin: boolean },
  ): ReturnType<typeof updatePendingInput>
  cancelPendingInput(
    ticketId: string,
    inputId: number,
    by: { login: string; admin: boolean },
  ): ReturnType<typeof cancelPendingInput>
  interruptAndRedirect(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): ReturnType<typeof interruptAndRedirect>
  retryTicket(
    ticketId: string,
    by: { login: string; admin: boolean },
    opts?: RetryTicketOptions,
  ): ReturnType<typeof retryTicket>
  closeTicket(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): ReturnType<typeof closeTicket>
  // Archive / unarchive a Ticket (`superagent archive` / `unarchive`).
  archiveTicket(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): ReturnType<typeof archiveTicket>
  unarchiveTicket(
    ticketId: string,
    by: { login: string; admin: boolean },
  ): ReturnType<typeof unarchiveTicket>
  listCheckpoints(
    ticketId: string,
    by: { login: string; admin: boolean; scope?: string },
  ): Promise<ListCheckpointsResult>
  diffCheckpoint(
    ticketId: string,
    checkpointId: string,
    by: { login: string; admin: boolean; scope?: string },
  ): Promise<DiffCheckpointResult>
  rewindTicket(
    ticketId: string,
    checkpointId: string | undefined,
    by: { login: string; admin: boolean },
  ): Promise<RewindTicketResult>
  branchTicket(input: BranchTicketInput): Promise<BranchTicketResult>
  // Run effects and outbox until quiescent. With untilRunning, return as soon as only
  // running Agents remain instead of waiting for them to finish.
  drain(opts?: { untilRunning?: boolean }): Promise<void>
  // Run effects / outbox / sweeps on a timer, so the Hub moves on its own (the app's main loop).
  start(opts?: { pumpMs?: number }): void
  users: Users
  control: ReturnType<typeof createControlEngine>
  // Narrow dependencies passed to `createClientApi(hub.apiDeps, ...)` in `src/api/http.ts`.
  apiDeps: any
  notifyPreviewChanged(): void
  close(): Promise<void>
}

const FAST_EFFECT_KINDS = ['launch', 'retry', 'unplaced', 'review_deadline', 'internal'] as const
const SLOW_EXCLUDE_KINDS = [...FAST_EFFECT_KINDS, 'cancel'] as const

const handlers: Record<string, EffectHandler> = {
  eval: runEval,
  title: runTitle,
  launch: runLaunch,
  retry: runRetry,
  cancel: runCancel,
  unplaced: runReviewDeadline,
  review_deadline: runReviewDeadline,
  role_card: runRoleCard,
  plan_card: runPlanCard,
  relay: runRelay,
  relay_deadline: runRelayDeadline,
  hook: (ctx, payload) => executeHookEffect(ctx, payload as { runId?: string; cwd?: string }),
}

const COLLABS = new Set<string>(['solo', 'delegate', 'review'])
const AGENT_KINDS = new Set<string>(['claude_code', 'codex', 'pi'])

export function validateProfiles(profiles: ProfileInfo[], settings: Settings): ProfileInfo[] {
  if (!profiles.length) return []
  const seen = new Set<string>()
  const levels = settings.placement.dataClasses.levels
  return profiles.map((p) => {
    const id = typeof p.id === 'string' ? p.id.trim() : ''
    if (!id) throw new Error('every profile needs an id')
    if (/\s/.test(id)) throw new Error(`profile ${id}: id must not contain whitespace`)
    if (seen.has(id)) throw new Error(`duplicate profile ${id}`)
    seen.add(id)
    const agent = typeof p.agent === 'string' ? p.agent.trim() : ''
    if (!AGENT_KINDS.has(agent))
      throw new Error(`profile ${id}: agent must be claude_code, codex or pi`)
    const piProvider =
      typeof p.piProvider === 'string' && p.piProvider.trim() ? p.piProvider.trim() : undefined
    const provName = typeof p.provider?.name === 'string' ? p.provider.name.trim() : ''
    const provKind = typeof p.provider?.kind === 'string' ? p.provider.kind.trim() : ''
    const provider =
      provName && provKind
        ? { name: provName, kind: provKind }
        : agent === 'claude_code'
          ? { name: 'anthropic', kind: 'approved_saas' }
          : agent === 'codex'
            ? { name: 'openai', kind: 'approved_saas' }
            : agent === 'pi' && piProvider
              ? { name: piProvider, kind: 'private' }
              : undefined
    if (!provider?.name || !provider?.kind) {
      throw new Error(`profile ${id}: provider.name and provider.kind are required`)
    }
    if (!levels.some((lvl) => providerAllowed(provider, lvl, settings.placement))) {
      throw new Error(
        `profile ${id}: provider ${provider.name} (${provider.kind}) is not allowed for any data class`,
      )
    }
    const sat = Array.isArray(p.satisfies)
      ? [...new Set(p.satisfies.map((s) => String(s).trim()).filter(Boolean))]
      : []
    if (!sat.length)
      throw new Error(`profile ${id}: satisfies must list at least one Capability Class`)
    const caps = Array.isArray(p.capabilities)
      ? [...new Set(p.capabilities.map((c) => String(c).trim()).filter(Boolean))]
      : undefined
    const model = typeof p.model === 'string' && p.model.trim() ? p.model.trim() : undefined
    const effort = parseThinkingLevel(
      p.effort,
      `profile ${id}: effort`,
      allowedEffortsForAgent(agent),
    )
    const permissionMode = parsePermissionMode(
      p.permissionMode,
      `profile ${id}: permissionMode`,
      agent,
    )
    const sandboxPolicy = parseSandboxPolicy(p.sandboxPolicy, `profile ${id}: sandboxPolicy`, agent)
    const bin = typeof p.bin === 'string' && p.bin.trim() ? p.bin.trim() : undefined
    const args = Array.isArray(p.args)
      ? p.args.map((a) => String(a)).filter((a) => a.length > 0)
      : undefined
    const maxConcurrent = parseMaxConcurrent(p.maxConcurrent, `profile ${id}: max_concurrent`)
    const maxCostUsd = parseMaxCostUsd(p.maxCostUsd, `profile ${id}: max_cost_usd`)
    const maxTurns = parseMaxTurns(p.maxTurns, `profile ${id}: max_turns`)
    const env = parseProfileEnv(p.env, `profile ${id}: env`)
    assertNoPermissionArgConflicts({
      label: `profile ${id}`,
      agent,
      permissionMode,
      sandboxPolicy,
      args,
    })
    assertNoBudgetArgConflicts({
      label: `profile ${id}`,
      agent,
      maxCostUsd,
      maxTurns,
      args,
    })
    const normalized: ProfileInfo = {
      id,
      agent,
      provider,
      satisfies: sat,
      ...(caps?.length ? { capabilities: caps } : {}),
      ...(model !== undefined ? { model } : {}),
      ...(effort !== undefined ? { effort } : {}),
      ...(permissionMode !== undefined ? { permissionMode } : {}),
      ...(sandboxPolicy !== undefined ? { sandboxPolicy } : {}),
      ...(bin !== undefined ? { bin } : {}),
      ...(args?.length ? { args } : {}),
      ...(piProvider !== undefined ? { piProvider } : {}),
      ...(maxConcurrent !== undefined ? { maxConcurrent } : {}),
      ...(maxCostUsd !== undefined ? { maxCostUsd } : {}),
      ...(maxTurns !== undefined ? { maxTurns } : {}),
      ...(env ? { env } : {}),
    }
    for (const cls of sat) {
      const spec = settings.placement.classes[cls]
      if (!spec) continue
      if (!satisfies(normalized, cls, settings.placement)) {
        const capSet = new Set(caps ?? [])
        const missing = (spec.needs ?? []).filter((n) => !capSet.has(n))
        const forbidden = (spec.forbid ?? []).filter((f) =>
          (caps ?? []).some((c) => c === f || c.startsWith(f + ':')),
        )
        const reasons = [
          ...(missing.length ? [`missing capabilities: ${missing.join(', ')}`] : []),
          ...(forbidden.length ? [`forbidden capabilities: ${forbidden.join(', ')}`] : []),
        ]
        throw new Error(
          `profile ${id}: does not satisfy ${cls}${reasons.length ? ` (${reasons.join('; ')})` : ''}`,
        )
      }
    }
    return normalized
  })
}

export function validateRoles(
  roles: RoleConfig[],
  settings: Settings,
  profiles?: ProfileInfo[],
): RoleConfig[] {
  if (!roles.length) return []
  const seen = new Set<string>()
  const seenIds = new Set<string>()
  const profileMap = new Map((profiles ?? []).map((p) => [p.id, p]))
  const levels = settings.placement.dataClasses.levels
  const normalized: RoleConfig[] = roles.map((r) => {
    const name = typeof r.name === 'string' ? r.name.trim() : ''
    if (!name) throw new Error('every role needs a name')
    if (seen.has(name)) throw new Error(`duplicate role ${name}`)
    seen.add(name)
    const id =
      typeof r.id === 'string' && r.id.trim() ? r.id.trim() : `role_${randomUUID().slice(0, 8)}`
    if (seenIds.has(id)) throw new Error(`duplicate role id ${id}`)
    seenIds.add(id)
    if (typeof r.prompt !== 'string' || !r.prompt.trim())
      throw new Error(`role ${name}: prompt must not be empty`)
    const prov = r.model?.provider
    if (!prov?.name?.trim() || !prov?.kind?.trim() || !r.model?.modelId?.trim()) {
      throw new Error(`role ${name}: needs model.provider.{name, kind} and model.modelId`)
    }
    if (!COLLABS.has(r.collaboration))
      throw new Error(`role ${name}: collaboration must be solo, delegate or review`)
    if (r.maxRework !== undefined && (!Number.isInteger(r.maxRework) || r.maxRework < 0)) {
      throw new Error(`role ${name}: max_rework must be a non-negative integer`)
    }
    if (r.leadFirstAnswer !== undefined && typeof r.leadFirstAnswer !== 'boolean') {
      throw new Error(`role ${name}: leadFirstAnswer must be a boolean`)
    }
    if (
      r.maxLeadAnswers !== undefined &&
      (typeof r.maxLeadAnswers !== 'number' ||
        !Number.isInteger(r.maxLeadAnswers) ||
        r.maxLeadAnswers < 0)
    ) {
      throw new Error(`role ${name}: maxLeadAnswers must be a non-negative integer`)
    }
    if (r.debugTools !== undefined && typeof r.debugTools !== 'boolean') {
      throw new Error(`role ${name}: debugTools must be a boolean`)
    }
    const workers = Array.isArray(r.workers)
      ? r.workers.map((w) => String(w).trim()).filter(Boolean)
      : []
    if (r.collaboration !== 'solo' && !workers.length)
      throw new Error(`role ${name}: workers must not be empty`)
    if (
      r.skills !== undefined &&
      (!Array.isArray(r.skills) ||
        !r.skills.every((s) => typeof s === 'string' && s.trim().length > 0))
    ) {
      throw new Error(`role ${name}: skills must be a list of non-empty skill names`)
    }
    const skills = Array.isArray(r.skills) ? [...new Set(r.skills.map((s) => s.trim()))] : undefined
    if (
      r.mcpServers !== undefined &&
      (!Array.isArray(r.mcpServers) ||
        !r.mcpServers.every((s) => typeof s === 'string' && s.trim().length > 0))
    ) {
      throw new Error(`role ${name}: mcpServers must be a list of non-empty integration IDs`)
    }
    const mcpServers = Array.isArray(r.mcpServers)
      ? [...new Set(r.mcpServers.map((s) => s.trim().toLowerCase()))]
      : undefined
    if (profiles?.length) {
      const unknown = workers.find((w) => !profileMap.has(w))
      if (unknown) throw new Error(`role ${name}: unknown worker profile ${unknown}`)
    }
    const provider = { name: prov.name.trim(), kind: prov.kind.trim() }
    if (!levels.some((lvl) => providerAllowed(provider, lvl, settings.placement))) {
      throw new Error(
        `role ${name}: model provider ${provider.name} (${provider.kind}) is not allowed for any data class`,
      )
    }
    const avatar = typeof r.avatar === 'string' && r.avatar.trim() ? r.avatar.trim() : undefined
    const thinkingLevel = parseThinkingLevel(r.thinkingLevel, `role ${name}: thinkingLevel`)
    return {
      id,
      name,
      ...(avatar !== undefined ? { avatar } : {}),
      prompt: r.prompt,
      model: { provider, modelId: r.model.modelId.trim() },
      ...(thinkingLevel !== undefined ? { thinkingLevel } : {}),
      workers,
      ...(skills?.length ? { skills } : {}),
      collaboration: r.collaboration,
      ...(r.maxRework !== undefined ? { maxRework: r.maxRework } : {}),
      ...(r.leadFirstAnswer !== undefined ? { leadFirstAnswer: r.leadFirstAnswer } : {}),
      ...(r.maxLeadAnswers !== undefined ? { maxLeadAnswers: r.maxLeadAnswers } : {}),
      ...(r.debugTools === true ? { debugTools: true } : {}),
      ...(mcpServers?.length ? { mcpServers } : {}),
    }
  })
  if (settings.defaultRole && !normalized.some((r) => r.name === settings.defaultRole)) {
    throw new Error(`default_role ${settings.defaultRole} not found in roles.yaml`)
  }
  if (settings.review || normalized.some((r) => r.collaboration === 'review')) {
    const revName = settings.review?.role ?? 'reviewer'
    const revCap = settings.review?.capability ?? 'reviewer.readonly'
    const revRole = normalized.find((r) => r.name === revName)
    if (!revRole) throw new Error(`review.role ${revName} not found in roles.yaml`)
    if (revRole.collaboration !== 'solo')
      throw new Error(`review.role ${revName} must have collaboration: solo`)
    if (!revRole.workers.length)
      throw new Error(`review.role ${revName}: workers must not be empty`)
    if (
      profiles?.length &&
      !revRole.workers.some((w) => satisfies(profileMap.get(w)!, revCap, settings.placement))
    ) {
      throw new Error(`review.role ${revName} has no worker profile that can do ${revCap}`)
    }
  }
  return normalized
}

export function openHub(opts: HubOptions): Hub {
  const settings = opts.settings ?? DEFAULT_SETTINGS
  const profiles = opts.executor.profiles
  if (profiles?.length) {
    const required: [string, string][] = [
      ['default_class', settings.defaultClass],
      ...(settings.review
        ? [['review.capability', settings.review.capability] as [string, string]]
        : []),
    ]
    const missing = required
      .filter(([, cls]) => !profiles.some((p) => satisfies(p, cls, settings.placement)))
      .map(([key, cls]) => `${key} ${cls}`)
    if (missing.length) throw new Error(`no profile in workers.yaml can do ${missing.join('; ')}`)
  }
  const roles = validateRoles(opts.roles ?? [], settings, profiles)
  const projects = validateProjects(opts.projects ?? [], roles)
  const lifecycleHooks = validateHooks(opts.hooks ?? [], projects)
  const hubDir = opts.dbPath === ':memory:' ? undefined : dirname(opts.dbPath)
  const roleSessions = opts.roleSessions ?? (roles.length ? new AutoRoleSessions(roles) : undefined)
  let modelCatalog = opts.modelCatalog
  const buildInfo: HubBuildInfo | undefined = opts.buildInfo
    ? {
        ...opts.buildInfo,
        ...(opts.buildInfo.degradedReasons
          ? { degradedReasons: [...opts.buildInfo.degradedReasons] }
          : {}),
      }
    : undefined
  const db = openStore(opts.dbPath)
  const now = opts.now ?? Date.now
  const timing: Timing = { ...DEFAULT_TIMING, ...opts.timing }
  const changeListeners = new Set<(ev: HubChangeEvent) => void>()
  const notifyChange = (ev: HubChangeEvent) => {
    queueMicrotask(() => {
      for (const fn of [...changeListeners]) {
        try {
          fn(ev)
        } catch {}
      }
    })
  }
  const subscribeChanges = (fn: (ev: HubChangeEvent) => void) => {
    changeListeners.add(fn)
    return () => {
      changeListeners.delete(fn)
    }
  }
  const decisionListeners = new Map<string, Set<(decision: CommittedDecision) => void>>()
  const notifyDecision = (triggerId: string, decision: CommittedDecision) => {
    if (!decisionListeners.get(triggerId)?.size) return
    queueMicrotask(() => {
      const current = decisionListeners.get(triggerId)
      if (!current?.size) return
      for (const fn of [...current]) {
        try {
          fn(decision)
        } catch {
          // Decision listeners must not break other waiters or committed mutations.
        }
      }
    })
  }
  const subscribeDecision = (triggerId: string, fn: (decision: CommittedDecision) => void) => {
    let set = decisionListeners.get(triggerId)
    if (!set) {
      set = new Set()
      decisionListeners.set(triggerId, set)
    }
    set.add(fn)
    return () => {
      const current = decisionListeners.get(triggerId)
      if (!current) return
      current.delete(fn)
      if (current.size === 0) decisionListeners.delete(triggerId)
    }
  }
  const baseRules: Rule[] = [...(opts.rules ?? [])]
  const cronOwner = opts.allowlist[0] ?? 'admin'
  const cronList: CronJob[] = (opts.cron ?? []).map((j) => {
    const validated = validateCronJob(j, 'cron')
    const matched = findProjectByRef(projects, { id: validated.projectId, name: validated.project })
    if (!matched) return validated
    return {
      ...validated,
      ...(matched.id ? { projectId: matched.id } : {}),
      project: matched.name,
    }
  })
  if (projects.length > 0) {
    tx(db, () => {
      backfillPlanProjectIds(db, projects)
      const ticketRows = listTicketsMissingProjectId(db)
      if (ticketRows.length > 0) {
        for (const tr of ticketRows) {
          try {
            const p = JSON.parse(tr.placement) as { project?: string; projectId?: string }
            if (!p.project || p.projectId) continue
            const matched = projects.find((x) => x.name === p.project)
            if (!matched?.id) continue
            p.projectId = matched.id
            setTicketPlacementJson(db, tr.id, JSON.stringify(p))
          } catch {
            // Skip malformed placement JSON.
          }
        }
      }
    })
  }
  const buildEffectiveRules = (): Rule[] => {
    const out: Rule[] = [...baseRules]
    for (const j of cronList) {
      if (!j.prompt?.trim()) continue
      const hasExplicit = baseRules.some((r) => r.match.source === 'cron' && r.match.job === j.job)
      if (hasExplicit) continue
      out.push({
        id: `cron:${j.job}`,
        instruction: j.prompt.trim(),
        match: { source: 'cron', job: j.job },
        owner: cronOwner,
        ...(j.role ? { role: j.role } : {}),
        ...(j.ticketMode ? { ticket: j.ticketMode } : {}),
        mode: 'auto',
      })
    }
    return out
  }
  const c: Ctx = {
    db,
    now,
    sources: new Map(
      [
        ...opts.sources,
        ...(opts.clientSources ?? []).map((factory) =>
          factory((thread, body) => deliver(thread, body)),
        ),
        cronSource(),
        internalSource(),
      ].map((src) => [src.name, src]),
    ),
    executor: opts.executor,
    mainSession: opts.mainSession,
    roleSessions,
    planSessions: opts.planSessions,
    allowlist: opts.allowlist,
    settings,
    roles,
    projects,
    lifecycleHooks,
    ...(opts.hookRunner ? { hookRunner: opts.hookRunner } : {}),
    ...(hubDir ? { hubDir } : {}),
    timing,
    rules: buildEffectiveRules(),
    ...(opts.resolveDebugMcp ? { resolveDebugMcp: opts.resolveDebugMcp } : {}),
    ...(opts.integrations ? { integrations: opts.integrations } : {}),
    ...(opts.resolveDynamicSource ? { resolveDynamicSource: opts.resolveDynamicSource } : {}),
    ...(opts.resolveDynamicArtifact ? { resolveDynamicArtifact: opts.resolveDynamicArtifact } : {}),
    log: opts.log,
    notifyChange,
    notifyDecision,
    subscribeDecision,
    hooks: {
      notePlanStatus,
      dismissPendingQuestionsForTicket,
      enqueueRoleCard,
      finishReviewVerdict,
      handleRoleWorkerReport,
      handleReviewWorkerUnplaced,
      exportSyncedPlanDoc,
      settleNoticeFallback,
      onPlanClosed: (ctx, planId) => {
        cancelActiveWatchesForOwner(ctx.db, 'plan', String(planId))
        cancelPendingWakeupsForOwner(ctx.db, 'plan', String(planId))
      },
      createAgentProposal: (ctx, input) => {
        const rec = proposals.createProposal({
          triggerId: input.triggerId,
          actor: input.actor,
          domain: input.domain,
          action: input.action,
          riskLevel: input.riskLevel,
          summary: input.summary,
          diff: input.sourceTicketId
            ? { ...input.diff, sourceTicketId: input.sourceTicketId }
            : input.diff,
          sourceTicketId: input.sourceTicketId,
          payload: input.payload,
          baseHash:
            input.domain === 'integrations'
              ? createHash('sha256')
                  .update(
                    JSON.stringify(
                      (ctx.integrations?.list() ?? []).map((i) => ({
                        id: i.id,
                        enabled: i.enabled,
                        settings: i.settings,
                      })),
                    ),
                  )
                  .digest('hex')
              : undefined,
        })
        const cardPayload = {
          proposalId: rec.id,
          domain: rec.domain,
          action: rec.action,
          riskLevel: rec.riskLevel,
          status: rec.status,
          summary: rec.summary,
          diff: rec.diff,
          ...(rec.sourceTicketId ? { sourceTicketId: rec.sourceTicketId } : {}),
          createdAt: rec.createdAt,
          expiresAt: rec.expiresAt,
        }
        if (typeof input.planId === 'number') {
          appendConversation(
            ctx.db,
            ctx.now,
            {
              speaker: 'router',
              author: 'router',
              origin: 'system',
              originMeta: { sourceKind: 'system', planId: input.planId },
              planId: input.planId,
              to: planConversationScope(input.planId),
              status: 'waiting',
              proposalCards: [cardPayload],
              text: rec.summary,
            },
            ctx.notifyChange,
          )
        }
        appendConversation(
          ctx.db,
          ctx.now,
          {
            speaker: 'router',
            author: 'router',
            origin: 'system',
            originMeta: {
              sourceKind: 'system',
              ...(typeof input.planId === 'number' ? { planId: input.planId } : {}),
            },
            ...(typeof input.planId === 'number' ? { planId: input.planId } : {}),
            to: 'main',
            status: 'waiting',
            proposalCards: [cardPayload],
            text: rec.summary,
          },
          ctx.notifyChange,
        )
        if (input.sourceTicketId) {
          let channel: ChannelAddress | undefined
          try {
            channel = ticketChannel(ctx, input.sourceTicketId)
          } catch {
            // Ticket may not exist in synthetic setups; skip channel notification.
          }
          if (channel && channel.source !== 'gui') {
            enqueueReply(ctx, input.sourceTicketId, channel, formatProposalPlainText(cardPayload), {
              skipConversation: true,
            })
          }
        }
        return { proposalId: rec.id, status: 'pending' as const }
      },
    },
    policyVersion: createHash('sha256')
      .update(JSON.stringify({ allowlist: [...opts.allowlist].sort(), rules: opts.rules ?? [] }))
      .digest('hex')
      .slice(0, 12),
  }

  function deliver(thread: string, body: string) {
    insertCliMessage(db, thread, body, now())
    notifyChange({ kind: 'cli_message' })
  }
  const users = new Users({ db, now, log: opts.log })
  roleSessions?.bind?.(roleEngine(c, kick))
  opts.planSessions?.bind?.(planEngine(c, kick))

  // Agent-requested work enters like any Source event, after the report's transaction.
  const effects: Record<string, EffectHandler> = {
    ...handlers,
    internal: async (_c, payload) => void receive(c, payload as InternalEvent),
  }
  const onGiveUp = { eval: failEval, plan_card: failPlanCard }

  journal(c, 'hub.opened', {}, { policy: c.policyVersion, sources: [...c.sources.keys()] })
  deleteStateByPrefix(db, 'plan_session_active:')
  reconcile(c)
  c.executor.attach(executorEvents(c, () => kick()))

  opts.integrations?.subscribeChanged(() => {
    notifyChange({ kind: 'integrations' })
  })

  const AUTO_ARCHIVE_SWEEP_MAX_INTERVAL_MS = 60_000
  const STALL_SWEEP_MAX_INTERVAL_MS = 15_000
  const MEMORY_CONSOLIDATION_SWEEP_MAX_INTERVAL_MS = 60_000

  let closing = false
  let lastBackstopAt = now()
  let lastAutoArchiveAt = now()
  let lastStallSweepAt = now()
  let lastMemoryConsolidationAt = now()

  interface Lane {
    kick(): void
    waitIdle(): Promise<void>
    isActive(): boolean
  }

  function createSingleFlightLane(name: string, runPass: () => Promise<boolean>): Lane {
    let running: Promise<void> | undefined
    let dirty = false

    function kickLane() {
      if (closing) return
      dirty = true
      if (running) return
      running = (async () => {
        // Yield via setImmediate so synchronous callers and pending markEffectDone microtasks
        // finish committing before the kicked lane executes.
        await new Promise<void>((r) => setImmediate(r))
        try {
          while (dirty && !closing) {
            dirty = false
            const progressed = await runPass()
            if (progressed && !closing) dirty = true
          }
        } catch (e) {
          console.error(`${name} lane failed`, e)
        } finally {
          running = undefined
          if (dirty && !closing) kickLane()
        }
      })()
    }

    async function waitIdle() {
      while (running) await running
    }

    return {
      kick: kickLane,
      waitIdle,
      isActive: () => Boolean(running || (dirty && !closing)),
    }
  }

  function runControlSweeps() {
    for (const e of dueSlots(c, cronList)) {
      const cfg = cronList.find((j) => j.job === e.job)
      if (cfg?.target && (cfg.target.kind === 'plan' || cfg.target.kind === 'main')) {
        const slotIso = new Date(e.slot).toISOString().slice(0, 19)
        const target: SessionTarget =
          cfg.target.kind === 'plan' && cfg.target.planId
            ? { kind: 'plan', planId: cfg.target.planId }
            : { kind: 'main' }
        deliverSessionNotice(c, {
          target,
          sourceKind: 'cron',
          sourceRef: cfg.job,
          sender: `cron:${cfg.job}`,
          topic: `cron:${cfg.job}`,
          title: `定时任务：${cfg.job}`,
          body: cfg.prompt?.trim() || `Scheduled cron slot ${slotIso} for job ${cfg.job}`,
          meta: { job: cfg.job, slot: slotIso },
          dedupeKey: `cron:${cfg.job}:${slotIso}`,
        })
        continue
      }
      receive(c, e)
    }
    sweepDueWakeups(c, kick)
    const sweepNow = now()
    const autoArchiveIntervalMs =
      c.timing.autoArchiveAfterMs > 0
        ? Math.min(AUTO_ARCHIVE_SWEEP_MAX_INTERVAL_MS, c.timing.autoArchiveAfterMs)
        : 0
    if (autoArchiveIntervalMs > 0 && sweepNow - lastAutoArchiveAt >= autoArchiveIntervalMs) {
      lastAutoArchiveAt = sweepNow
      sweepAutoArchive(c)
    }
    sweepExpiredSnoozes(c)
    const stallIntervalMs =
      c.timing.silentAfterMs > 0 ? Math.min(STALL_SWEEP_MAX_INTERVAL_MS, c.timing.silentAfterMs) : 0
    const memoryConsolidationIntervalMs =
      c.timing.memoryConsolidationIdleMs > 0
        ? Math.min(MEMORY_CONSOLIDATION_SWEEP_MAX_INTERVAL_MS, c.timing.memoryConsolidationIdleMs)
        : 0
    const stallDue = stallIntervalMs > 0 && sweepNow - lastStallSweepAt >= stallIntervalMs
    const consolidationDue =
      memoryConsolidationIntervalMs > 0 &&
      sweepNow - lastMemoryConsolidationAt >= memoryConsolidationIntervalMs
    const backstopDue =
      c.timing.backstopIntervalMs > 0 && sweepNow - lastBackstopAt >= c.timing.backstopIntervalMs
    if ((stallDue || consolidationDue || backstopDue) && !paused(db)) {
      if (stallDue) {
        lastStallSweepAt = sweepNow
        sweepStalledTickets(c)
      }
      if (consolidationDue) {
        lastMemoryConsolidationAt = sweepNow
        try {
          maybeRunIdleMemoryConsolidation(c)
        } catch {
          // Consolidation failures must never block hub control lane.
        }
      }
      if (backstopDue) {
        lastBackstopAt = sweepNow
        sweepRelayBackstop(c)
      }
    }
  }

  const activeCancelTasks = new Set<Promise<void>>()
  const activeCancelTicketIds = new Map<string, number>()
  const activeCancelSessionRefs = new Map<string, number>()
  const activeRoleCancelTickets = new Map<string, number>()
  const activeEffectTasks = new Set<Promise<void>>()
  const activeSessionKeys = new Set<string>()
  const legacyHookCwdCache = new Map<string, string | null>()
  let activeRelays = 0
  let schedulingEffects = false

  function incRef(map: Map<string, number>, key: string) {
    map.set(key, (map.get(key) ?? 0) + 1)
  }

  function decRef(map: Map<string, number>, key: string) {
    const next = (map.get(key) ?? 0) - 1
    if (next <= 0) map.delete(key)
    else map.set(key, next)
  }

  function cancelScopeForAssignmentPayload(
    rawPayload?: string,
  ): { ticketId: string; sessionRef: string | null } | undefined {
    if (!rawPayload) return undefined
    try {
      const parsed = JSON.parse(rawPayload) as { assignmentId?: unknown }
      if (typeof parsed.assignmentId !== 'string' || !parsed.assignmentId) return undefined
      return getAssignmentCancelScope(db, parsed.assignmentId)
    } catch {
      return undefined
    }
  }

  function isLaunchBlockedByCancel(rawPayload?: string): boolean {
    const scope = cancelScopeForAssignmentPayload(rawPayload)
    if (!scope) return false
    if ((activeCancelTicketIds.get(scope.ticketId) ?? 0) > 0) return true
    if (scope.sessionRef && (activeCancelSessionRefs.get(scope.sessionRef) ?? 0) > 0) return true
    return hasPendingCancelForScope(db, scope.ticketId, scope.sessionRef)
  }

  function roleCardTicketId(rawPayload?: string): string | undefined {
    if (!rawPayload) return undefined
    try {
      const parsed = JSON.parse(rawPayload) as { ticketId?: unknown }
      return typeof parsed.ticketId === 'string' && parsed.ticketId ? parsed.ticketId : undefined
    } catch {
      return undefined
    }
  }

  function cancelRoleSession(ticketId: string): void {
    const cancelFn = c.roleSessions?.cancel
    if (!cancelFn) return
    incRef(activeRoleCancelTickets, ticketId)
    let pending: Promise<void>
    try {
      pending = Promise.resolve(cancelFn.call(c.roleSessions, ticketId)).then(() => {})
    } catch (e) {
      pending = Promise.reject(e)
    }
    const task = pending
      .catch(() => {})
      .finally(() => {
        decRef(activeRoleCancelTickets, ticketId)
        activeCancelTasks.delete(task)
        if (!closing) kick()
      })
    activeCancelTasks.add(task)
  }
  c.cancelRoleSession = cancelRoleSession
  let effectsDirty = false
  let effectSchedulePending = false

  function lookupLegacyHookCwd(runId: string): string | null {
    const cached = legacyHookCwdCache.get(runId)
    if (cached !== undefined) {
      // Refresh recency so eviction removes the least-recently-used entry.
      legacyHookCwdCache.delete(runId)
      legacyHookCwdCache.set(runId, cached)
      return cached
    }
    const cwd = getHookRunCwdById(db, runId)
    const normalized = typeof cwd === 'string' && cwd.trim() ? normalizeHookCwd(cwd) : null
    if (legacyHookCwdCache.size >= 256) {
      const oldest = legacyHookCwdCache.keys().next().value
      if (oldest !== undefined) legacyHookCwdCache.delete(oldest)
    }
    legacyHookCwdCache.set(runId, normalized)
    return normalized
  }

  function sessionKeyForEffect(kind: string, rawPayload?: string): string | undefined {
    if (kind !== 'role_card' && kind !== 'plan_card' && kind !== 'hook') return undefined
    if (!rawPayload) return undefined
    try {
      const parsed = JSON.parse(rawPayload) as {
        ticketId?: unknown
        planId?: unknown
        cwd?: unknown
        runId?: unknown
      }
      if (kind === 'role_card' && typeof parsed.ticketId === 'string' && parsed.ticketId) {
        return `role_card:${parsed.ticketId}`
      }
      if (kind === 'plan_card' && typeof parsed.planId === 'number') {
        return `plan_card:${parsed.planId}`
      }
      if (kind === 'hook') {
        if (typeof parsed.cwd === 'string' && parsed.cwd.trim()) {
          return `hook:${normalizeHookCwd(parsed.cwd)}`
        }
        if (typeof parsed.runId === 'string' && parsed.runId.trim()) {
          const normalized = lookupLegacyHookCwd(parsed.runId.trim())
          if (normalized) return `hook:${normalized}`
        }
      }
    } catch {
      // ignore malformed payload
    }
    return undefined
  }

  function isWorkerReportWaitingForEnd(kind: string, rawPayload?: string): boolean {
    if (kind !== 'role_card' || !rawPayload) return false
    try {
      const parsed = JSON.parse(rawPayload) as { kind?: unknown; assignmentId?: unknown }
      if (
        parsed.kind !== 'worker_report' ||
        typeof parsed.assignmentId !== 'string' ||
        !parsed.assignmentId
      ) {
        return false
      }
      const row = getAssignmentStatusAndRole(db, parsed.assignmentId)
      return Boolean(row && row.status !== 'ended')
    } catch {
      return false
    }
  }

  function kickEffects() {
    if (closing) return
    effectsDirty = true
    if (effectSchedulePending || schedulingEffects) return
    effectSchedulePending = true
    setImmediate(() => {
      effectSchedulePending = false
      if (!closing) scheduleEffects()
    })
  }

  function scheduleEffects(): boolean {
    if (closing) return false
    effectsDirty = true
    if (schedulingEffects) return false
    schedulingEffects = true
    let dispatched = false
    try {
      while (effectsDirty && !closing) {
        effectsDirty = false

        // Always dispatch due `cancel` effects immediately without waiting on slow LLM turns or pause state.
        for (;;) {
          const cancelRes = claimNextEffect(c, effects, {
            only: ['cancel'],
            respectHumanPriority: false,
            onGiveUp,
          })
          if (cancelRes.kind !== 'claimed') break
          dispatched = true
          const work = cancelRes.work
          const cancelScope = cancelScopeForAssignmentPayload(work.payload)
          if (cancelScope) {
            incRef(activeCancelTicketIds, cancelScope.ticketId)
            if (cancelScope.sessionRef) incRef(activeCancelSessionRefs, cancelScope.sessionRef)
          }
          const task = Promise.resolve()
            .then(() => work.run())
            .catch((e) => console.error('cancel effect failed', e))
            .finally(() => {
              if (cancelScope) {
                decRef(activeCancelTicketIds, cancelScope.ticketId)
                if (cancelScope.sessionRef) decRef(activeCancelSessionRefs, cancelScope.sessionRef)
              }
              activeCancelTasks.delete(task)
              if (!closing) kick()
            })
          activeCancelTasks.add(task)
        }

        if (paused(db)) continue

        const maxConcurrency = Math.max(1, Math.floor(c.timing.effectConcurrency ?? 4))
        while (activeEffectTasks.size < maxConcurrency && !closing) {
          const res = claimNextEffect(c, effects, {
            excludeKinds: SLOW_EXCLUDE_KINDS,
            skipRelay: activeRelays > 0,
            shouldSkip: (e) => {
              if (e.kind === 'role_card') {
                const tid = roleCardTicketId(e.payload)
                if (tid && (activeRoleCancelTickets.get(tid) ?? 0) > 0) return true
              }
              const key = sessionKeyForEffect(e.kind, e.payload)
              if (key && activeSessionKeys.has(key)) return true
              return isWorkerReportWaitingForEnd(e.kind, e.payload)
            },
            respectHumanPriority: true,
            onGiveUp,
          })
          if (res.kind === 'yielded_to_human') {
            controlLane.kick()
            break
          }
          if (res.kind !== 'claimed') break
          dispatched = true
          const work = res.work
          const sessionKey = sessionKeyForEffect(work.effectKind, work.payload)
          if (work.isRelay) activeRelays++
          if (sessionKey) activeSessionKeys.add(sessionKey)
          const task = Promise.resolve()
            .then(() => work.run())
            .catch((e) => console.error(`effect ${work.effectKind} failed`, e))
            .finally(() => {
              activeEffectTasks.delete(task)
              if (work.isRelay) activeRelays--
              if (sessionKey) activeSessionKeys.delete(sessionKey)
              if (work.effectKind === 'hook' && legacyHookCwdCache.size > 0 && work.payload) {
                try {
                  const parsed = JSON.parse(work.payload) as { runId?: unknown }
                  if (typeof parsed.runId === 'string' && parsed.runId.trim()) {
                    legacyHookCwdCache.delete(parsed.runId.trim())
                  }
                } catch {
                  // ignore malformed payload
                }
              }
              if (!closing) kick()
            })
          activeEffectTasks.add(task)
        }
      }
    } finally {
      schedulingEffects = false
    }
    return dispatched
  }

  const activeOutboxTasks = new Set<Promise<void>>()
  const activeOutboxIds = new Set<number>()
  const activeOutboxDestinations = new Set<string>()
  let schedulingOutbox = false
  let outboxDirty = false
  let outboxSchedulePending = false

  function kickOutbox() {
    if (closing) return
    outboxDirty = true
    if (outboxSchedulePending || schedulingOutbox) return
    outboxSchedulePending = true
    setImmediate(() => {
      outboxSchedulePending = false
      if (!closing) scheduleOutbox()
    })
  }

  function scheduleOutbox(): boolean {
    if (closing) return false
    outboxDirty = true
    if (schedulingOutbox) return false
    schedulingOutbox = true
    let dispatched = false
    try {
      while (outboxDirty && !closing) {
        outboxDirty = false
        if (paused(db)) continue

        const maxConcurrency = Math.max(1, Math.floor(c.timing.outboxConcurrency ?? 4))
        if (activeOutboxTasks.size >= maxConcurrency) continue

        const due = listDueOutbox(c.db, c.now())
        for (const row of due) {
          if (closing || activeOutboxTasks.size >= maxConcurrency) break
          if (activeOutboxIds.has(row.id)) continue
          const destKey = outboxDestinationKey(row.address, row.id)
          if (activeOutboxDestinations.has(destKey)) continue

          dispatched = true
          activeOutboxIds.add(row.id)
          activeOutboxDestinations.add(destKey)
          const task = Promise.resolve()
            .then(() => deliverOutboxRow(c, row))
            .catch((e) => console.error(`outbox row ${row.id} failed`, e))
            .finally(() => {
              activeOutboxTasks.delete(task)
              activeOutboxIds.delete(row.id)
              activeOutboxDestinations.delete(destKey)
              if (!closing) kickOutbox()
            })
          activeOutboxTasks.add(task)
        }
      }
    } finally {
      schedulingOutbox = false
    }
    return dispatched
  }

  let sweepsPending = false

  const controlLane = createSingleFlightLane('control', async () => {
    const stopped = !!paused(db)
    const fastProgressed =
      !stopped &&
      (await runEffects(
        c,
        effects,
        [...FAST_EFFECT_KINDS],
        onGiveUp,
        (e) => e.kind === 'launch' && isLaunchBlockedByCancel(e.payload),
      ))
    const executorSwept = !!c.executor.sweep?.()
    let ranSweeps = false
    if (sweepsPending) {
      sweepsPending = false
      runControlSweeps()
      ranSweeps = true
    }
    if (!closing) {
      kickEffects()
      if (!stopped) kickOutbox()
    }
    return fastProgressed || executorSwept || ranSweeps
  })

  const watchLane = createSingleFlightLane('watch', async () => {
    if (closing || !c.integrations || paused(db)) return false
    await pollDueWatches(c, { kick })
    return false
  })

  function hasActiveLanesOrTasks(): boolean {
    return (
      controlLane.isActive() ||
      watchLane.isActive() ||
      effectSchedulePending ||
      outboxSchedulePending ||
      activeCancelTasks.size > 0 ||
      activeEffectTasks.size > 0 ||
      activeOutboxTasks.size > 0
    )
  }

  async function waitAllLanesSettled(): Promise<void> {
    for (;;) {
      if (effectSchedulePending || outboxSchedulePending) {
        await new Promise<void>((r) => setImmediate(r))
        continue
      }
      if (controlLane.isActive()) {
        await controlLane.waitIdle()
        continue
      }
      if (watchLane.isActive()) {
        await watchLane.waitIdle()
        continue
      }
      if (activeCancelTasks.size > 0 || activeEffectTasks.size > 0 || activeOutboxTasks.size > 0) {
        await Promise.allSettled([...activeCancelTasks, ...activeEffectTasks, ...activeOutboxTasks])
        continue
      }
      return
    }
  }

  let pump: NodeJS.Timeout | undefined
  async function drain(o: { untilRunning?: boolean } = {}) {
    if (closing) return
    kickSweeps()
    kick()
    for (;;) {
      await waitAllLanesSettled()
      if (closing) return
      if (scheduleEffects() || scheduleOutbox() || hasActiveLanesOrTasks()) continue
      if (!c.executor.busy()) return
      if (o.untilRunning) {
        await new Promise((r) => setImmediate(r))
        await waitAllLanesSettled()
        if (closing) return
        if (scheduleEffects() || scheduleOutbox() || hasActiveLanesOrTasks()) continue
        const stillLaunching = hasAnyUnqueuedPendingAssignment(c.db)
        if (!stillLaunching) return
        kick()
        continue
      }
      await c.executor.idle()
      if (closing) return
      kick()
    }
  }
  function kickSweeps() {
    if (closing) return
    sweepsPending = true
    controlLane.kick()
    if (!paused(db) && c.integrations) watchLane.kick()
  }
  function kick() {
    if (closing) return
    controlLane.kick()
    kickEffects()
    if (!paused(db)) {
      kickOutbox()
    }
  }
  const attachMainSessionIdle = (session: MainSession) => {
    session.onIdle?.(() => {
      try {
        const t = now()
        tx(db, () => {
          wakeDeferredRelays(db, t)
        })
      } catch {}
      kick()
    })
  }
  attachMainSessionIdle(opts.mainSession)
  const inspect = inspector({ ...c, dbPath: opts.dbPath })
  const stop = (ticketId: string, by: { login: string; admin: boolean }, reason?: string) => {
    const r = stopTicket(c, ticketId, by, reason)
    kick()
    return r
  }
  const updateInput = (
    ticketId: string,
    inputId: number,
    text: string,
    by: { login: string; admin: boolean },
  ) => {
    const r = updatePendingInput(c, ticketId, inputId, text, by)
    if (r === 'updated') kick()
    return r
  }
  const cancelInput = (
    ticketId: string,
    inputId: number,
    by: { login: string; admin: boolean },
  ) => {
    const r = cancelPendingInput(c, ticketId, inputId, by)
    if (r === 'deleted') kick()
    return r
  }
  const redirect = (ticketId: string, by: { login: string; admin: boolean }, reason?: string) => {
    const r = interruptAndRedirect(c, ticketId, by, reason)
    if (r === 'redirected') kick()
    return r
  }
  const retry = (
    ticketId: string,
    by: { login: string; admin: boolean },
    opts?: RetryTicketOptions,
  ) => {
    const r = retryTicket(c, ticketId, by, opts)
    kick()
    return r
  }
  const close = (ticketId: string, by: { login: string; admin: boolean }, reason?: string) => {
    const r = closeTicket(c, ticketId, by, reason)
    kick()
    return r
  }
  const archive = (ticketId: string, by: { login: string; admin: boolean }, reason?: string) => {
    const r = archiveTicket(c, ticketId, by, reason)
    kick()
    return r
  }
  const unarchive = (ticketId: string, by: { login: string; admin: boolean }) => {
    const r = unarchiveTicket(c, ticketId, by)
    kick()
    return r
  }
  const listCheckpoints = (
    ticketId: string,
    by: { login: string; admin: boolean; scope?: string },
  ) => listTicketCheckpointsView(c, ticketId, by)
  const diffCheckpoint = (
    ticketId: string,
    checkpointId: string,
    by: { login: string; admin: boolean; scope?: string },
  ) => diffTicketCheckpoint(c, ticketId, checkpointId, by)
  const rewindTicket = (
    ticketId: string,
    checkpointId: string | undefined,
    by: { login: string; admin: boolean },
  ) => rewindTicketWorkspace(c, ticketId, checkpointId, by)
  const branchTicket = async (input: BranchTicketInput): Promise<BranchTicketResult> => {
    const res = await branchTicketEngine(c, input)
    if (res.ok && input.prompt?.trim()) {
      kick()
    }
    return res
  }

  const pause = (by: string, on: boolean, reason?: string) => {
    setPaused(c, by, on, reason)
    kick()
  }

  const setRoles = (
    by: string,
    next: RoleConfig[],
    roleOpts?: {
      renamed?: { from: string; to: string }
      force?: boolean
      onClearedProjectOwners?: (names: string[]) => void
    },
  ): RoleConfig[] => {
    const prevById = new Map(c.roles.filter((r) => r.id).map((r) => [r.id!, r]))
    const prevByName = new Map(c.roles.map((r) => [r.name, r]))
    const withPreservedIds = next.map((r) => {
      if (r.id?.trim()) return r
      const prev =
        prevByName.get(r.name) ??
        (roleOpts?.renamed && r.name === roleOpts.renamed.to
          ? prevByName.get(roleOpts.renamed.from)
          : undefined)
      return prev?.id ? { ...r, id: prev.id } : r
    })
    const validated = validateRoles(withPreservedIds, settings, c.executor.profiles)
    const nextNames = new Set(validated.map((r) => r.name))
    const renameFrom = roleOpts?.renamed?.from
    const deletedRoles = c.roles
      .map((r) => r.name)
      .filter((name) => !nextNames.has(name) && name !== renameFrom)
    if (!roleOpts?.force && deletedRoles.length > 0) {
      const deletedSet = new Set(deletedRoles)
      const openRows = listOpenTicketRoles(db)
      const activeRefs = openRows.filter((r) => r.role && deletedSet.has(r.role))
      if (activeRefs.length > 0) {
        const activeTickets = activeRefs.map((x) => x.id)
        throw Object.assign(
          new Error(
            `cannot delete role ${deletedRoles.join(', ')}: referenced by open ticket(s) ${activeTickets.join(', ')}; pass force: true to delete anyway`,
          ),
          { status: 409, activeTickets },
        )
      }
    }
    const roleRenames: { id?: string; from: string; to: string }[] = []
    for (const cur of validated) {
      if (!cur.id) continue
      const prev = prevById.get(cur.id)
      if (prev && prev.name !== cur.name) {
        roleRenames.push({ id: cur.id, from: prev.name, to: cur.name })
      }
    }
    if (roleOpts?.renamed && roleOpts.renamed.from !== roleOpts.renamed.to) {
      const matched = validated.find((r) => r.name === roleOpts.renamed!.to)
      if (
        !roleRenames.some((x) => x.from === roleOpts.renamed!.from && x.to === roleOpts.renamed!.to)
      ) {
        roleRenames.push({ id: matched?.id, from: roleOpts.renamed.from, to: roleOpts.renamed.to })
      }
    }
    if (roleRenames.length > 0) {
      tx(c.db, () => {
        for (const rr of roleRenames) {
          renamePlanOrchestratorRole(c.db, rr.from, rr.to, rr.id)
        }
      })
    }
    c.roles.splice(0, c.roles.length, ...validated)
    if (validated.length > 0) {
      if (!c.roleSessions) {
        const auto = new AutoRoleSessions(c.roles)
        auto.bind(roleEngine(c, kick))
        c.roleSessions = auto
      } else {
        c.roleSessions.updateRoles?.(c.roles)
      }
    } else {
      c.roleSessions?.updateRoles?.(c.roles)
    }
    c.planSessions?.updateRoles?.(c.roles)
    opts.onRolesChanged?.([...c.roles])
    journal(c, 'roles.updated', {}, { by, roles: c.roles.map((r) => r.name) })
    notifyChange({ kind: 'roles' })
    if (roleRenames.length > 0) notifyChange({ kind: 'plan' })
    if (c.projects.length > 0) {
      const renameTo = roleOpts?.renamed?.to
      const validRoles = new Set(c.roles.map((r) => r.name))
      let projectsChanged = false
      const clearedOwners: string[] = []
      const updatedProjects = c.projects.map((p) => {
        let ownerRole = p.ownerRole
        if (
          ownerRole &&
          renameFrom &&
          renameTo &&
          renameFrom !== renameTo &&
          ownerRole === renameFrom
        ) {
          ownerRole = renameTo
          projectsChanged = true
        }
        if (ownerRole && !validRoles.has(ownerRole)) {
          ownerRole = undefined
          projectsChanged = true
          clearedOwners.push(p.name)
        }
        if (ownerRole === p.ownerRole) return p
        const nextProj: ProjectConfig = { ...p }
        if (ownerRole) nextProj.ownerRole = ownerRole
        else delete nextProj.ownerRole
        return nextProj
      })
      if (projectsChanged) {
        c.projects.splice(0, c.projects.length, ...updatedProjects)
        opts.onProjectsChanged?.([...c.projects])
        journal(c, 'projects.updated', {}, { by, projects: c.projects.map((p) => p.name) })
        notifyChange({ kind: 'projects' })
      }
      if (clearedOwners.length > 0) roleOpts?.onClearedProjectOwners?.(clearedOwners)
    }
    return [...c.roles]
  }

  const setProfiles = (
    by: string,
    next: ProfileInfo[],
    profileOpts?: { renamed?: { from: string; to: string } },
  ): ProfileInfo[] => {
    const validated = validateProfiles(next, settings)
    const nextIds = new Set(validated.map((p) => p.id))
    const renameFrom = profileOpts?.renamed?.from
    const renameTo = profileOpts?.renamed?.to
    const deletedIds = (c.executor.profiles ?? [])
      .map((p) => p.id)
      .filter((id) => !nextIds.has(id) && id !== renameFrom)
    if (deletedIds.length > 0) {
      const deletedSet = new Set(deletedIds)
      const referencingRoles = c.roles
        .filter((r) => r.workers.some((w) => deletedSet.has(w)))
        .map((r) => r.name)
      if (referencingRoles.length > 0) {
        throw Object.assign(
          new Error(
            `cannot delete profile ${deletedIds.join(', ')}: referenced by role(s) ${referencingRoles.join(', ')}`,
          ),
          { status: 409 },
        )
      }
    }
    let rolesChanged = false
    const candidateRoles = c.roles.map((r) => {
      if (!renameFrom || !renameTo || renameFrom === renameTo || !r.workers.includes(renameFrom))
        return r
      rolesChanged = true
      const nextWorkers: string[] = []
      const seen = new Set<string>()
      for (const w of r.workers) {
        const mapped = w === renameFrom ? renameTo : w
        if (!seen.has(mapped)) {
          seen.add(mapped)
          nextWorkers.push(mapped)
        }
      }
      return { ...r, workers: nextWorkers }
    })
    const validatedRoles = validateRoles(candidateRoles, settings, validated)
    c.executor.updateProfiles?.([...validated])
    opts.onProfilesChanged?.([...validated])
    journal(c, 'profiles.updated', {}, { by, profiles: validated.map((p) => p.id) })
    notifyChange({ kind: 'profiles' })
    if (rolesChanged) {
      c.roles.splice(0, c.roles.length, ...validatedRoles)
      c.roleSessions?.updateRoles?.(c.roles)
      c.planSessions?.updateRoles?.(c.roles)
      opts.onRolesChanged?.([...c.roles])
      journal(c, 'roles.updated', {}, { by, roles: c.roles.map((r) => r.name) })
      notifyChange({ kind: 'roles' })
    }
    return [...validated]
  }

  const setProjects = (
    by: string,
    next: ProjectConfig[],
    pOpts?: { renamed?: { from: string; to: string } },
  ): ProjectConfig[] => {
    const prevById = new Map(c.projects.filter((p) => p.id).map((p) => [p.id!, p]))
    const validated = validateProjects(next, c.roles)
    c.projects.splice(0, c.projects.length, ...validated)

    const renames: { id?: string; from: string; to: string }[] = []
    const seenRenameKeys = new Set<string>()
    for (const cur of validated) {
      if (!cur.id) continue
      const prev = prevById.get(cur.id)
      if (prev && prev.name !== cur.name) {
        const key = `${cur.id}:${prev.name}->${cur.name}`
        seenRenameKeys.add(key)
        renames.push({ id: cur.id, from: prev.name, to: cur.name })
      }
    }
    if (pOpts?.renamed && pOpts.renamed.from !== pOpts.renamed.to) {
      const matched = validated.find((p) => p.name === pOpts.renamed!.to)
      const key = `${matched?.id ?? ''}:${pOpts.renamed.from}->${pOpts.renamed.to}`
      if (!seenRenameKeys.has(key)) {
        renames.push({ id: matched?.id, from: pOpts.renamed.from, to: pOpts.renamed.to })
      }
    }

    if (renames.length > 0) {
      let plansUpdated = 0
      let ticketsUpdated = 0
      tx(c.db, () => {
        const ticketRows = listTicketsWithPlacement(c.db)
        for (const r of renames) {
          plansUpdated += renamePlanProject(c.db, r.from, r.to, r.id)
          for (const tr of ticketRows) {
            try {
              const p = JSON.parse(tr.placement) as {
                projectId?: string
                project?: string
                scope?: string
                workspace?: { name?: string; [k: string]: unknown }
              }
              const matches = (r.id && p.projectId === r.id) || p.project === r.from
              if (!matches) continue
              if (r.id) p.projectId = r.id
              p.project = r.to
              if (p.scope === r.from) p.scope = r.to
              if (p.workspace && typeof p.workspace === 'object' && p.workspace.name === r.from) {
                p.workspace = { ...p.workspace, name: r.to }
              }
              const serialized = JSON.stringify(p)
              if (serialized !== tr.placement) {
                tr.placement = serialized
                setTicketPlacementJson(c.db, tr.id, serialized)
                ticketsUpdated++
              }
            } catch {
              // Skip malformed placement JSON.
            }
          }
        }
      })
      let cronUpdated = false
      for (const r of renames) {
        for (let i = 0; i < cronList.length; i++) {
          const j = cronList[i]
          if ((r.id && j.projectId === r.id) || j.project === r.from) {
            cronList[i] = { ...j, ...(r.id ? { projectId: r.id } : {}), project: r.to }
            cronUpdated = true
          }
        }
      }
      if (cronUpdated) {
        c.rules = buildEffectiveRules()
        opts.onCronChanged?.([...cronList])
        notifyChange({ kind: 'cron' })
      }
      if (plansUpdated > 0) notifyChange({ kind: 'plan' })
      if (ticketsUpdated > 0) notifyChange({ kind: 'ticket' })
      if (c.lifecycleHooks && c.lifecycleHooks.length > 0) {
        let hooksUpdated = false
        const nextHooks = c.lifecycleHooks.map((h) => {
          if (h.scope !== 'project') return h
          const match = renames.find((r) => (r.id && h.projectId === r.id) || h.project === r.from)
          if (!match) return h
          hooksUpdated = true
          return {
            ...h,
            ...(match.id ? { projectId: match.id } : {}),
            project: match.to,
          }
        })
        if (hooksUpdated) {
          c.lifecycleHooks.splice(0, c.lifecycleHooks.length, ...nextHooks)
          opts.onHooksChanged?.([...c.lifecycleHooks])
          notifyChange({ kind: 'hooks' })
        }
      }
    }
    opts.onProjectsChanged?.([...c.projects])
    journal(c, 'projects.updated', {}, { by, projects: c.projects.map((p) => p.name) })
    notifyChange({ kind: 'projects' })
    return [...c.projects]
  }

  const getMainSessionModel = (): MainSessionModel | null => c.mainSession.getModel?.() ?? null

  const setMainSessionModel = async (
    by: string,
    raw: MainSessionModel,
  ): Promise<MainSessionModel> => {
    if (!c.mainSession.setModel) {
      throw Object.assign(new Error('main session model switching is not enabled on this hub'), {
        status: 501,
      })
    }
    const provider = typeof raw?.provider === 'string' ? raw.provider.trim() : ''
    const modelId = typeof raw?.modelId === 'string' ? raw.modelId.trim() : ''
    if (!provider || !modelId) {
      throw new Error('provider and modelId are required')
    }
    if (modelCatalog?.providers.length) {
      const prov = modelCatalog.providers.find((p) => p.id === provider)
      if (!prov || !prov.models.some((m) => m.id === modelId)) {
        throw new Error(
          `unknown model ${provider}/${modelId}; query /api/v1/models for available models`,
        )
      }
    }
    const thinkingLevel = parseThinkingLevel(raw?.thinkingLevel, 'thinkingLevel')
    const next: MainSessionModel = {
      provider,
      modelId,
      ...(thinkingLevel ? { thinkingLevel } : {}),
    }
    await c.mainSession.setModel(next)
    opts.onMainSessionModelChanged?.(next)
    journal(
      c,
      'main_session.model_updated',
      {},
      { by, provider, modelId, ...(thinkingLevel ? { thinkingLevel } : {}) },
    )
    notifyChange({ kind: 'main_session' })
    return next
  }

  let bindMainSessionFn: ((session: MainSession) => void) | undefined
  let activateMainSessionQueue: Promise<unknown> = Promise.resolve()

  const runActivateMainSession = async (
    by: string,
    raw: ActivateMainSessionInput,
  ): Promise<ActivateMainSessionResult> => {
    if (!opts.onActivateMainSession) {
      throw Object.assign(new Error('in-app main session activation is not enabled on this hub'), {
        status: 501,
      })
    }
    const provider = typeof raw?.provider === 'string' ? raw.provider.trim() : ''
    const modelId = typeof raw?.modelId === 'string' ? raw.modelId.trim() : ''
    if (!provider || !modelId) {
      throw new Error('provider and modelId are required')
    }
    const thinkingLevel = parseThinkingLevel(raw?.thinkingLevel, 'thinkingLevel')

    const prevMain = c.mainSession
    const prevRoles = c.roleSessions
    const prevPlans = c.planSessions
    let modelPersisted = false
    let prevClosed = false
    let prevRestored = false

    const closePrevious = async () => {
      if (prevClosed) return
      prevClosed = true
      await Promise.allSettled([prevMain.close?.(), prevRoles?.close?.(), prevPlans?.close?.()])
    }

    const restorePrevious = (restored: {
      mainSession: MainSession
      roleSessions?: RoleSessions
      planSessions?: PlanSessions
    }) => {
      prevRestored = true
      c.mainSession = restored.mainSession
      if (restored.roleSessions) {
        c.roleSessions = restored.roleSessions
        c.roleSessions.bind?.(roleEngine(c, kick))
        c.roleSessions.updateRoles?.([...c.roles])
      } else {
        c.roleSessions = undefined
      }
      if (restored.planSessions) {
        c.planSessions = restored.planSessions
        c.planSessions.bind?.(planEngine(c, kick))
        c.planSessions.updateRoles?.([...c.roles])
      } else {
        c.planSessions = undefined
      }
      attachMainSessionIdle(c.mainSession)
      bindMainSessionFn?.(c.mainSession)
    }

    let bundle: ActivatedMainSessionBundle
    try {
      bundle = await opts.onActivateMainSession(
        {
          provider,
          modelId,
          ...(typeof raw.apiKey === 'string' && raw.apiKey.trim()
            ? { apiKey: raw.apiKey.trim() }
            : {}),
          ...(typeof raw.baseUrl === 'string' && raw.baseUrl.trim()
            ? { baseUrl: raw.baseUrl.trim() }
            : {}),
          ...(raw.api ? { api: raw.api } : {}),
          ...(thinkingLevel ? { thinkingLevel } : {}),
        },
        {
          roles: [...c.roles],
          persistModel: (model) => {
            opts.onMainSessionModelChanged?.(model)
            modelPersisted = true
          },
          closePrevious,
          restorePrevious,
        },
      )
    } catch (err) {
      if (prevClosed && !prevRestored) {
        c.mainSession = new ExplicitAcceptSession()
        c.roleSessions = undefined
        c.planSessions = undefined
        attachMainSessionIdle(c.mainSession)
        bindMainSessionFn?.(c.mainSession)
        if (buildInfo) {
          buildInfo.mainSessionStatus = 'degraded'
          if (!buildInfo.degradedReasons || buildInfo.degradedReasons.length === 0) {
            buildInfo.degradedReasons = ['main_session_activation_failed']
          }
        }
        notifyChange({ kind: 'main_session' })
      }
      throw err
    }

    // Persist hub.yaml before committing the live state swap so a persistence
    // error never leaves memory flipped to active.
    if (!modelPersisted) {
      try {
        opts.onMainSessionModelChanged?.(bundle.model)
      } catch (err) {
        await Promise.allSettled([
          bundle.mainSession !== prevMain ? bundle.mainSession.close?.() : undefined,
          bundle.roleSessions && bundle.roleSessions !== prevRoles
            ? bundle.roleSessions.close?.()
            : undefined,
          bundle.planSessions && bundle.planSessions !== prevPlans
            ? bundle.planSessions.close?.()
            : undefined,
        ])
        throw err
      }
    }

    c.mainSession = bundle.mainSession
    if (bundle.roleSessions) {
      c.roleSessions = bundle.roleSessions
      c.roleSessions.bind?.(roleEngine(c, kick))
      c.roleSessions.updateRoles?.([...c.roles])
    }
    if (bundle.planSessions) {
      c.planSessions = bundle.planSessions
      c.planSessions.bind?.(planEngine(c, kick))
      c.planSessions.updateRoles?.([...c.roles])
    }
    attachMainSessionIdle(c.mainSession)
    bindMainSessionFn?.(c.mainSession)

    modelCatalog = bundle.modelCatalog
    if (buildInfo) {
      buildInfo.mainSessionStatus = 'active'
      buildInfo.degradedReasons = []
    }

    if (!prevClosed) {
      await Promise.allSettled([
        prevMain !== c.mainSession ? prevMain.close?.() : undefined,
        prevRoles && prevRoles !== c.roleSessions ? prevRoles.close?.() : undefined,
        prevPlans && prevPlans !== c.planSessions ? prevPlans.close?.() : undefined,
      ])
    }

    journal(
      c,
      'main_session.activated',
      {},
      {
        by,
        provider: bundle.model.provider,
        modelId: bundle.model.modelId,
        ...(bundle.model.thinkingLevel ? { thinkingLevel: bundle.model.thinkingLevel } : {}),
      },
    )
    notifyChange({ kind: 'main_session' })
    kick()
    return {
      model: bundle.model,
      configurable: true,
      models: bundle.modelCatalog,
      mainSessionStatus: 'active',
      degradedReasons: [],
    }
  }

  // Single-flight serialization prevents concurrent activations from racing on
  // auth.json/models.json writes or opening duplicate durable session handles.
  const activateMainSession = (
    by: string,
    raw: ActivateMainSessionInput,
  ): Promise<ActivateMainSessionResult> => {
    const next = activateMainSessionQueue.then(
      () => runActivateMainSession(by, raw),
      () => runActivateMainSession(by, raw),
    )
    activateMainSessionQueue = next.catch(() => {})
    return next
  }

  const getAutoArchiveDays = (): number => {
    const ms = c.timing.autoArchiveAfterMs
    return ms > 0 ? Math.max(0, Math.round(ms / (24 * 60 * 60_000))) : 0
  }

  const setAutoArchiveDays = (by: string, rawDays: number): number => {
    if (typeof rawDays !== 'number' || !Number.isFinite(rawDays) || rawDays < 0 || rawDays > 3650) {
      throw new Error('autoArchiveDays must be a finite number between 0 and 3650')
    }
    const days = Math.round(rawDays)
    c.timing.autoArchiveAfterMs = days * 24 * 60 * 60_000
    opts.onAutoArchiveDaysChanged?.(days)
    journal(c, 'settings.updated', {}, { by, autoArchiveDays: days })
    notifyChange({ kind: 'settings' })
    kick()
    return days
  }

  const inspectContext = async (rawTarget = 'main'): Promise<SessionContextSnapshot | null> => {
    const target = rawTarget.trim() || 'main'
    const formatDecisions = (entries: DecisionLogEntry[]) =>
      entries
        .slice(-20)
        .map((e) => `- [${e.kind}] ${e.topic}${e.scope ? ` (${e.scope})` : ''}: ${e.quote}`)
        .join('\n')
    const formatNotes = (resolved: ReturnType<typeof resolveEffectiveMemories>) =>
      resolved.notes
        .map(
          (m) =>
            `- [${m.scopeKind}${m.scopeId ? `:${m.scopeId}` : ''}] ${m.key}: ${m.abstract}${m.hasDetail ? ' [+detail]' : ''}`,
        )
        .join('\n')

    if (target === 'main') {
      const counts = inspect.ticketPhaseCounts()
      const activeSummary = `Open tickets: ${counts.open} (working: ${counts.working}, waiting on person: ${counts.needsPerson}, ended: ${counts.ended})`
      const decisionsSummary = formatDecisions(listDecisionLog(db))
      const resolvedMem = resolveEffectiveMemories(db, {}, now())
      const memoriesSummary = formatConfirmedMemoryInspectorText(resolvedMem)
      const notes = formatNotes(resolvedMem)
      const sections = opts.promptSections?.orchestrator
        ? opts.promptSections.orchestrator({
            activeSummary,
            decisionsSummary,
            memoriesSummary,
            notes,
          })
        : {
            stable: [{ id: 'base', label: '协议与安全红线', text: 'SuperAgent Router' }],
            adaptive: [
              ...(activeSummary
                ? [{ id: 'steps', label: '当前状态摘要', text: activeSummary }]
                : []),
              ...(decisionsSummary
                ? [{ id: 'decisions', label: '高信任团队定论', text: decisionsSummary }]
                : []),
              ...(memoriesSummary
                ? [{ id: 'memory', label: '高信任长期记忆', text: memoriesSummary }]
                : []),
              ...(notes
                ? [{ id: 'memory', label: '低信任备忘 [untrusted notes]', text: notes }]
                : []),
            ],
          }
      const live = await c.mainSession.inspectContext?.()
      const model = c.mainSession.getModel?.() ?? undefined
      return buildContextSnapshot({
        target: 'main',
        role: 'router',
        model,
        stable: sections.stable,
        adaptive: sections.adaptive,
        historyTokens: live?.historyTokens,
        cacheStats: live?.cacheStats,
        contextWindow: modelContextWindow(modelCatalog, model?.provider, model?.modelId),
      })
    }

    const planMatch = /^plan:(\d+)$/.exec(target)
    if (planMatch) {
      const planId = Number(planMatch[1])
      const detail = getPlanDetail(c, planId)
      if (!detail) return null
      const roleCfg = detail.orchestratorRole
        ? c.roles.find((r) => r.name === detail.orchestratorRole)
        : undefined
      const isReadOnly = detail.status === 'drafting' || detail.status === 'pending_review'
      const resolvedMem = resolveEffectiveMemories(
        db,
        {
          planId,
          project: detail.project,
          role: roleCfg?.name ?? detail.orchestratorRole,
        },
        now(),
      )
      const sections = opts.promptSections?.plan
        ? opts.promptSections.plan({
            planId,
            role: roleCfg,
            isReadOnly,
            memoriesSummary: formatConfirmedMemoryInspectorText(resolvedMem),
          })
        : {
            stable: [
              { id: 'base', label: '协议与安全红线', text: `PlanSession plan:${planId}` },
              ...(roleCfg
                ? [{ id: 'persona', label: '角色定义与职责', text: roleCfg.prompt }]
                : []),
            ],
            adaptive: [
              ...(formatConfirmedMemoryInspectorText(resolvedMem)
                ? [
                    {
                      id: 'memory',
                      label: '高信任长期记忆',
                      text: formatConfirmedMemoryInspectorText(resolvedMem),
                    },
                  ]
                : []),
            ],
          }
      const notesText = formatNotes(resolvedMem)
      const adaptive = notesText
        ? [
            ...sections.adaptive,
            { id: 'memory', label: '低信任备忘 [untrusted notes]', text: notesText },
          ]
        : sections.adaptive
      const live = await c.planSessions?.inspectContext?.(planId)
      const model = roleCfg
        ? {
            provider: roleCfg.model.provider.name,
            modelId: roleCfg.model.modelId,
            ...(roleCfg.thinkingLevel ? { thinkingLevel: roleCfg.thinkingLevel } : {}),
          }
        : (c.mainSession.getModel?.() ?? undefined)
      return buildContextSnapshot({
        target: `plan:${planId}`,
        role: roleCfg?.name ?? detail.orchestratorRole ?? 'plan',
        model,
        stable: sections.stable,
        adaptive,
        historyTokens: live?.historyTokens,
        cacheStats: live?.cacheStats,
        contextWindow: modelContextWindow(modelCatalog, model?.provider, model?.modelId),
      })
    }

    const tView = inspect.ticket(target)
    if (!tView) return null
    const assignRows = listAssignmentsForTicket(db, target)
    const cycle = getReviewCycle(c, target)
    const stepsLines = [
      `Ticket: ${tView.id} (${tView.shortName})`,
      `Phase: ${tView.phase}${tView.statusReason ? ` (${tView.statusReason})` : ''}`,
      ...(tView.project ? [`Project: ${tView.project}`] : []),
      ...(tView.scope ? [`Scope: ${tView.scope}`] : []),
      `Assignments: ${assignRows.length} total (${assignRows.filter((a) => a.status === 'running').length} running, ${assignRows.filter((a) => a.status === 'ended').length} ended)`,
      ...(cycle ? [`Review cycle: ${cycle.status} (round ${cycle.round})`] : []),
    ]
    const decisionsSummary = formatDecisions(
      listDecisionLog(db, tView.scope ? { scope: tView.scope } : undefined),
    )
    const roleCfg: RoleConfig = (tView.role
      ? c.roles.find((r) => r.name === tView.role)
      : undefined) ?? {
      name: tView.role ?? 'worker',
      prompt: 'Execute the assigned ticket according to the workspace and context file.',
      model: { provider: { name: 'local', kind: 'private' }, modelId: 'default' },
      workers: [],
      collaboration: 'solo',
    }
    const resolvedMem = resolveEffectiveMemories(
      db,
      {
        project: tView.project ?? tView.scope,
        role: roleCfg.name,
        planId: tView.planId,
      },
      now(),
    )
    const memoriesSummary = formatConfirmedMemoryInspectorText(resolvedMem)
    const notes = formatNotes(resolvedMem)
    const isReviewer = roleCfg.name === (settings.review?.role ?? 'reviewer')
    const boundSkills = roleCfg.skills?.length
      ? buildRoleSkillCatalogInputs(db, now(), roleCfg.skills, c.executor.listSkills?.() ?? [])
      : undefined
    const sections = opts.promptSections?.role
      ? opts.promptSections.role(roleCfg, {
          isReviewer,
          stepsSummary: stepsLines.join('\n'),
          decisionsSummary,
          memoriesSummary,
          notes,
          ...(boundSkills ? { boundSkills } : {}),
        })
      : {
          stable: [{ id: 'persona', label: '角色定义与职责', text: roleCfg.prompt }],
          adaptive: [
            { id: 'steps', label: '当前状态摘要', text: stepsLines.join('\n') },
            ...(decisionsSummary
              ? [{ id: 'decisions', label: '高信任团队定论', text: decisionsSummary }]
              : []),
            ...(memoriesSummary
              ? [{ id: 'memory', label: '高信任长期记忆', text: memoriesSummary }]
              : []),
            ...(notes
              ? [{ id: 'memory', label: '低信任备忘 [untrusted notes]', text: notes }]
              : []),
          ],
        }
    const live = tView.role ? await c.roleSessions?.inspectContext?.(tView.role, target) : undefined
    let cacheStats = live?.cacheStats
    if (!cacheStats) {
      let cacheRead = 0
      let cacheWrite = 0
      let inputTokens = 0
      for (const d of listTicketAssignmentEndedData(db, target)) {
        const u = d.usage as Record<string, unknown> | undefined
        if (!u || typeof u !== 'object') continue
        const r = Number(u.cacheRead ?? u.cacheReadTokens ?? u.cache_read_input_tokens ?? 0)
        const w = Number(u.cacheWrite ?? u.cacheWriteTokens ?? u.cache_creation_input_tokens ?? 0)
        const inp = Number(u.inputTokens ?? u.input_tokens ?? 0)
        if (Number.isFinite(r) && r > 0) cacheRead += r
        if (Number.isFinite(w) && w > 0) cacheWrite += w
        if (Number.isFinite(inp) && inp > 0) inputTokens += inp
      }
      cacheStats = computeCacheStats(cacheRead, cacheWrite, inputTokens)
    }
    return buildContextSnapshot({
      target,
      role: roleCfg.name,
      model: {
        provider: roleCfg.model.provider.name,
        modelId: roleCfg.model.modelId,
        ...(roleCfg.thinkingLevel ? { thinkingLevel: roleCfg.thinkingLevel } : {}),
      },
      stable: sections.stable,
      adaptive: sections.adaptive,
      historyTokens: live?.historyTokens,
      cacheStats,
      contextWindow: modelContextWindow(
        modelCatalog,
        roleCfg.model.provider.name,
        roleCfg.model.modelId,
      ),
    })
  }

  const compactMainSession = async (
    by: string,
    instructions?: string,
  ): Promise<
    | { ok: true; context: SessionContextSnapshot | null }
    | { ok: false; status: number; error: string }
  > => {
    if (!c.mainSession.compact) {
      return { ok: false, status: 501, error: 'main session compaction is not enabled on this hub' }
    }
    const trimmed = instructions?.trim()
    await c.mainSession.compact(trimmed || undefined)
    journal(c, 'main_session.compacted', {}, { by, hasInstructions: Boolean(trimmed) })
    notifyChange({ kind: 'main_session' })
    const snapshot = await inspectContext('main')
    return { ok: true, context: snapshot }
  }

  const retryHealthItem = (kind: 'effect' | 'outbox', id: number, by: string): boolean => {
    const changed = tx(db, () => {
      const ok = kind === 'effect' ? retryDeadEffect(db, id, now()) : retryDeadOutbox(db, id, now())
      if (ok) journal(c, 'health.retried', { ref: id }, { kind, by })
      return ok
    })
    if (changed) kick()
    return changed
  }

  const dismissHealthItem = (kind: 'effect' | 'outbox', id: number, by: string): boolean => {
    return tx(db, () => {
      const ok = kind === 'effect' ? dismissDeadEffect(db, id) : dismissDeadOutbox(db, id)
      if (ok) journal(c, 'health.dismissed', { ref: id }, { kind, by })
      return ok
    })
  }

  const cronJobs = (): CronJobStatusView[] => {
    const tNow = now()
    return cronList.map((j) => {
      const trig = findLatestTriggerByPrefix(db, `cron:${j.job}:`)
      let lastTicketId: string | undefined
      let lastTicketPhase: string | undefined
      if (trig) {
        const ticketId = findLatestTicketIdForTriggerDecision(db, trig.id)
        if (ticketId) {
          lastTicketId = ticketId
          lastTicketPhase = inspect.ticket(ticketId)?.phase
        }
      }
      return {
        ...j,
        enabled: j.enabled !== false,
        nextRuns: previewNextRuns(j, tNow, 5),
        ...(trig ? { lastRunAt: trig.receivedAt } : {}),
        ...(lastTicketId ? { lastTicketId } : {}),
        ...(lastTicketPhase ? { lastTicketPhase } : {}),
      }
    })
  }

  const saveCronJob = (
    by: string,
    rawJob: CronJob,
    saveOpts: { renameFrom?: string } = {},
  ): CronJobStatusView[] => {
    const validated = validateCronJob(rawJob, 'cron')
    if (validated.role && c.roles.length > 0 && !c.roles.some((r) => r.name === validated.role)) {
      throw new Error(`cron.${validated.job}: unknown role "${validated.role}"`)
    }
    let normalizedJob = validated
    if (validated.projectId || validated.project) {
      const matched = findProjectByRef(c.projects, {
        id: validated.projectId,
        name: validated.project,
      })
      if (!matched) {
        throw new Error(
          `cron.${validated.job}: unknown project "${validated.project ?? validated.projectId}"`,
        )
      }
      normalizedJob = {
        ...validated,
        ...(matched.id ? { projectId: matched.id } : {}),
        project: matched.name,
      }
    }
    const renameFrom = saveOpts.renameFrom?.trim()
    const targetIdx = renameFrom
      ? cronList.findIndex((j) => j.job === renameFrom)
      : cronList.findIndex((j) => j.job === normalizedJob.job)
    if (renameFrom && targetIdx < 0) {
      throw new Error(`cron job "${renameFrom}" not found`)
    }
    if (
      renameFrom &&
      renameFrom !== normalizedJob.job &&
      cronList.some((j) => j.job === normalizedJob.job)
    ) {
      throw new Error(`cron job "${normalizedJob.job}" already exists`)
    }
    const next = [...cronList]
    if (targetIdx >= 0) next[targetIdx] = normalizedJob
    else next.push(normalizedJob)
    opts.onCronChanged?.(next)
    cronList.splice(0, cronList.length, ...next)
    c.rules.splice(0, c.rules.length, ...buildEffectiveRules())
    journal(c, 'cron.updated', {}, { by, job: validated.job, enabled: validated.enabled !== false })
    notifyChange({ kind: 'cron' })
    return cronJobs()
  }

  const deleteCronJob = (by: string, jobName: string): CronJobStatusView[] => {
    const idx = cronList.findIndex((j) => j.job === jobName)
    if (idx < 0) throw new Error(`cron job "${jobName}" not found`)
    const next = cronList.filter((j) => j.job !== jobName)
    opts.onCronChanged?.(next)
    cronList.splice(0, cronList.length, ...next)
    c.rules.splice(0, c.rules.length, ...buildEffectiveRules())
    journal(c, 'cron.deleted', {}, { by, job: jobName })
    notifyChange({ kind: 'cron' })
    return cronJobs()
  }

  const runCronJobNow = (by: string, jobName: string): { triggerId: string; job: string } => {
    const found = cronList.find((j) => j.job === jobName)
    if (!found) throw new Error(`cron job "${jobName}" not found`)
    const slot = now()
    const slotIso = new Date(slot).toISOString().slice(0, 19)
    if (found.target && (found.target.kind === 'plan' || found.target.kind === 'main')) {
      const target: SessionTarget =
        found.target.kind === 'plan' && found.target.planId
          ? { kind: 'plan', planId: found.target.planId }
          : { kind: 'main' }
      const res = deliverSessionNotice(c, {
        target,
        sourceKind: 'cron',
        sourceRef: found.job,
        sender: `cron:${found.job}`,
        topic: `cron:${found.job}`,
        title: `定时任务：${found.job}`,
        body: found.prompt?.trim() || `Manual cron trigger ${slotIso} for job ${found.job}`,
        meta: { job: found.job, slot: slotIso, manual: true },
        dedupeKey: `cron:${found.job}:manual:${slotIso}-${slot % 1000}`,
      })
      if (!res.ok) throw new Error(res.error)
      journal(c, 'cron.triggered_manually', { ref: res.notice.id }, { by, job: found.job })
      kick()
      return { triggerId: res.notice.id, job: found.job }
    }
    const event: CronEvent = {
      source: 'cron',
      job: found.job,
      slot,
      manual: true,
      ...(found.project ? { scope: found.project } : {}),
    }
    const triggerId = `cron:${found.job}:manual:${slotIso}-${slot % 1000}`
    receive(c, event)
    journal(c, 'cron.triggered_manually', { triggerId }, { by, job: found.job })
    kick()
    return { triggerId, job: found.job }
  }

  const receiveWebhookEvent = (integrationId: string, ev: NormalizedWebhookEvent) => {
    const raw = c.integrations?.getRaw?.(integrationId)
    const defaultTarget =
      raw?.kind === 'plugin'
        ? (raw.settings as unknown as PluginIntegrationSettings).policy?.defaultTarget
        : undefined
    return handleIncomingWebhookEvent(c, integrationId, defaultTarget, ev, kick)
  }

  const listIntegrations = (): RedactedIntegrationView[] => c.integrations?.list() ?? []

  const governanceSummary = (by?: {
    login: string
    admin: boolean
    scope?: UserScope
  }): GovernanceSummaryView => {
    const scopedLogin = by && !isGlobalDebugCaller(by) ? by.login.trim() : undefined
    const activeWatchCount = countExternalWatches(c.db, {
      ...(scopedLogin !== undefined ? { ownerLogin: scopedLogin } : {}),
      status: 'active',
    })
    const pendingWakeupCount = countScheduledWakeups(c.db, {
      ...(scopedLogin !== undefined ? { ownerLogin: scopedLogin } : {}),
      status: 'pending',
    })
    const optStr = (raw: unknown): string | undefined => {
      if (typeof raw !== 'string') return undefined
      const t = raw.trim()
      return t.length > 0 ? t : undefined
    }
    const sourceMap = new Map<string, GovernanceSummarySourceDisplay>()
    for (const intg of listIntegrations()) {
      if (intg.kind !== 'plugin') continue
      const src = optStr(intg.status.pluginMeta?.sourceName)?.toLowerCase()
      if (!src) continue
      const base = intg.status.pluginMeta?.display
      const rawOverride = intg.settings?.display
      const override =
        rawOverride && typeof rawOverride === 'object' && !Array.isArray(rawOverride)
          ? (rawOverride as Record<string, unknown>)
          : undefined
      const label = optStr(override?.label) ?? optStr(base?.label) ?? intg.name
      const avatar = optStr(override?.avatar) ?? optStr(base?.avatar)
      const accentColorHex = optStr(override?.accentColor) ?? optStr(base?.accentColor)
      const humanChannel = intg.status.pluginMeta?.humanChannel
      sourceMap.set(src, {
        source: src,
        label,
        ...(avatar !== undefined ? { avatar } : {}),
        ...(accentColorHex !== undefined ? { accentColorHex } : {}),
        ...(humanChannel !== undefined ? { humanChannel } : {}),
        integrationId: intg.id,
      })
    }
    return {
      cronCount: cronList.length,
      pendingWakeupCount,
      activeWatchCount,
      hooksSupported: true,
      pluginSources: [...sourceMap.values()],
    }
  }
  const integrationDrivers = (): IntegrationDriverDescriptor[] => c.integrations?.drivers() ?? []
  const installedPlugins = async (): Promise<InstalledPluginManifest[]> =>
    (await c.integrations?.installedPlugins?.()) ?? []
  const previewPluginInstall = async (input: {
    source: string
    mode?: PluginInstallMode
    ref?: string
  }) => {
    if (!c.integrations?.previewPluginInstall)
      throw new Error('plugin management is not enabled on this hub')
    return c.integrations.previewPluginInstall(input)
  }
  const installPlugin = async (input: {
    source: string
    mode?: PluginInstallMode
    ref?: string
    force?: boolean
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }) => {
    if (!c.integrations?.installPlugin)
      throw new Error('plugin management is not enabled on this hub')
    const res = await c.integrations.installPlugin(input)
    if (res.ok) {
      journal(
        c,
        'plugin.installed',
        { ref: res.plugin.id },
        { mode: res.mode, version: res.plugin.version, updated: res.updated === true },
      )
      notifyChange({ kind: 'integrations' })
    }
    return res
  }
  const runPluginSetup = async (input: {
    id: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }) => {
    if (!c.integrations?.runPluginSetup)
      throw new Error('plugin management is not enabled on this hub')
    const res = await c.integrations.runPluginSetup(input)
    journal(c, 'plugin.setup', { ref: input.id }, { ok: res.ok })
    notifyChange({ kind: 'integrations' })
    return res
  }
  const updatePlugin = async (input: {
    id: string
    source?: string
    ref?: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }) => {
    if (!c.integrations?.updatePlugin)
      throw new Error('plugin management is not enabled on this hub')
    const res = await c.integrations.updatePlugin(input)
    if (res.ok) {
      journal(c, 'plugin.updated', { ref: res.plugin.id }, { version: res.plugin.version })
      notifyChange({ kind: 'integrations' })
    }
    return res
  }
  const removePlugin = async (input: { id: string; force?: boolean }) => {
    if (!c.integrations?.removePlugin) {
      return {
        ok: false,
        status: 501,
        error: 'plugin management is not enabled on this hub',
        id: input.id,
      }
    }
    const res = await c.integrations.removePlugin(input)
    if (res.ok) {
      journal(c, 'plugin.removed', { ref: input.id }, { mode: res.mode })
      notifyChange({ kind: 'integrations' })
    }
    return res
  }
  const reloadPlugin = async (id: string) => {
    if (!c.integrations?.reloadPlugin)
      throw new Error('plugin management is not enabled on this hub')
    const res = await c.integrations.reloadPlugin(id)
    journal(c, 'plugin.reloaded', { ref: res.id }, { reloadedCount: res.reloadedCount })
    notifyChange({ kind: 'integrations' })
    return res
  }
  const readPluginInstallLog = async (
    id: string,
    logOpts?: { tailBytes?: number },
  ): Promise<PluginLogsResult> => {
    if (!c.integrations?.readPluginInstallLog) {
      return {
        ok: false,
        status: 501,
        error: 'plugin management is not enabled on this hub',
        id,
        content: '',
        truncated: false,
      }
    }
    return c.integrations.readPluginInstallLog(id, logOpts)
  }

  const beginIntegrationAuth = async (input: {
    id: string
    mode?: IntegrationAuthMode
  }): Promise<IntegrationAuthBeginResult> => {
    if (!c.integrations?.beginIntegrationAuth) {
      return {
        ok: false,
        status: 501,
        error: 'integration auth is not enabled on this hub',
        integrationId: input.id,
      }
    }
    const res = await c.integrations.beginIntegrationAuth(input)
    if (res.ok) {
      journal(c, 'integration.auth_started', { ref: input.id }, { mode: res.mode })
    }
    return res
  }

  const pollIntegrationAuth = async (input: {
    id: string
    sessionId: string
  }): Promise<IntegrationAuthPollResult> => {
    if (!c.integrations?.pollIntegrationAuth) {
      return {
        ok: false,
        httpStatus: 501,
        error: 'integration auth is not enabled on this hub',
        integrationId: input.id,
        sessionId: input.sessionId,
        status: 'error',
      }
    }
    const res = await c.integrations.pollIntegrationAuth(input)
    if (res.status === 'completed') {
      journal(c, 'integration.auth_completed', { ref: input.id }, { via: 'poll' })
      notifyChange({ kind: 'integrations' })
    }
    return res
  }

  const completeIntegrationAuth = async (input: {
    id: string
    sessionId: string
    code?: string
    state?: string
    error?: string
    errorDescription?: string
    params?: Record<string, string>
  }): Promise<IntegrationAuthCompleteResult> => {
    if (!c.integrations?.completeIntegrationAuth) {
      return {
        ok: false,
        status: 501,
        error: 'integration auth is not enabled on this hub',
        integrationId: input.id,
        sessionId: input.sessionId,
      }
    }
    const res = await c.integrations.completeIntegrationAuth(input)
    if (res.ok) {
      journal(c, 'integration.auth_completed', { ref: input.id }, { via: 'complete' })
      notifyChange({ kind: 'integrations' })
    }
    return res
  }

  const handleIntegrationAuthCallback = async (
    input: IntegrationAuthCallbackInput,
  ): Promise<IntegrationAuthCallbackResult> => {
    if (!c.integrations?.handleIntegrationAuthCallback) {
      return {
        ok: false,
        status: 501,
        title: 'Authorization Callback Unavailable',
        message: 'Integration auth callbacks are not enabled on this hub.',
      }
    }
    const res = await c.integrations.handleIntegrationAuthCallback(input)
    if (res.ok && res.integrationId) {
      journal(c, 'integration.auth_completed', { ref: res.integrationId }, { via: 'callback' })
      notifyChange({ kind: 'integrations' })
    }
    return res
  }

  const logoutIntegrationAuth = async (id: string): Promise<IntegrationAuthLogoutResult> => {
    if (!c.integrations?.logoutIntegrationAuth) {
      return {
        ok: false,
        status: 501,
        error: 'integration auth is not enabled on this hub',
        integrationId: id,
        cleared: false,
      }
    }
    const res = await c.integrations.logoutIntegrationAuth(id)
    if (res.ok) {
      journal(c, 'integration.auth_logout', { ref: id }, { cleared: res.cleared })
      notifyChange({ kind: 'integrations' })
    }
    return res
  }

  const saveIntegration = async (
    by: string,
    cfg: IntegrationConfig,
    saveOpts?: IntegrationSaveOptions,
  ) => {
    if (!c.integrations) throw new Error('integrations are not enabled on this hub')
    const saved = await c.integrations.save(by, cfg, saveOpts)
    journal(
      c,
      'integration.saved',
      { ref: saved.id },
      { by, kind: saved.kind, enabled: saved.enabled },
    )
    notifyChange({ kind: 'integrations' })
    return saved
  }

  const saveIntegrationsBatch = async (
    by: string,
    cfgs: readonly IntegrationConfig[],
    saveOpts?: IntegrationSaveOptions,
  ) => {
    if (!c.integrations) throw new Error('integrations are not enabled on this hub')
    if (cfgs.length === 0) return []
    const savedList = c.integrations.saveBatch
      ? await c.integrations.saveBatch(by, cfgs, saveOpts)
      : await (async () => {
          const out: RedactedIntegrationView[] = []
          for (const cfg of cfgs) {
            out.push(await c.integrations!.save(by, cfg, saveOpts))
          }
          return out
        })()
    tx(c.db, () => {
      for (const saved of savedList) {
        journal(
          c,
          'integration.saved',
          { ref: saved.id },
          { by, kind: saved.kind, enabled: saved.enabled },
        )
      }
    })
    // Note: c.integrations.saveBatch already emits a single subscribeChanged -> notifyChange({ kind: 'integrations' }).
    return savedList
  }

  const deleteIntegration = async (by: string, id: string, delOpts?: { force?: boolean }) => {
    if (!c.integrations)
      return { ok: false as const, status: 501, error: 'integrations are not enabled on this hub' }
    const activeWatches = listExternalWatches(c.db, { integrationId: id, status: 'active' })
    if (activeWatches.length > 0 && delOpts?.force !== true) {
      return {
        ok: false as const,
        status: 409,
        error: `integration "${id}" still has ${activeWatches.length} active watch(es); pass force: true to cancel them and delete`,
        activeWatches,
      }
    }
    if (activeWatches.length > 0) {
      tx(c.db, () => cancelActiveWatchesForIntegration(c.db, id))
      notifyChange({ kind: 'watches' })
    }
    const deleted = await c.integrations.delete(by, id)
    if (!deleted) return { ok: false as const, status: 404, error: `no such integration ${id}` }
    journal(c, 'integration.deleted', { ref: id }, { by })
    notifyChange({ kind: 'integrations' })
    return { ok: true as const }
  }

  const testIntegration = async (input: {
    id?: string
    config?: IntegrationConfig
    clearSecrets?: string[]
  }) => {
    if (!c.integrations) return { ok: false, summary: 'integrations are not enabled on this hub' }
    return c.integrations.testConnection(input)
  }

  const syncIntegrations = async (id?: string) => {
    if (!c.integrations) {
      return {
        ok: false,
        refreshed: [],
        errors: { hub: 'integrations are not enabled' },
        watches: { checked: 0, triggered: 0, errors: 0 },
      }
    }
    const mcpRes = await c.integrations.syncNow(id)
    const watches = await pollDueWatches(c, { forceAll: true, integrationId: id, kick })
    return { ...mcpRes, watches }
  }

  const isGlobalDebugCaller = (by?: {
    login: string
    admin: boolean
    scope?: UserScope
  }): boolean => Boolean(by && (by.admin || by.scope === 'readonly_debug'))

  const isOwnerOfWatchOrWakeupResource = (
    ownerKind: 'plan' | 'ticket',
    ownerId: string,
    login: string,
  ): boolean => {
    if (ownerKind === 'plan') {
      const planId = Number(ownerId)
      if (!Number.isInteger(planId) || planId <= 0) return false
      const owner = getPlanById(c.db, planId)?.initiator
      return Boolean(owner && owner === login)
    }
    const owner = getTicketPlacementRaw<{ initiator?: string }>(c.db, ownerId)?.initiator
    return Boolean(owner && owner === login)
  }

  const canCancelWatchOrWakeup = (
    item:
      | { kind: 'watch'; watch: ExternalWatchRecord }
      | { kind: 'wakeup'; wakeup: ScheduledWakeupRecord },
    by?: { login: string; admin: boolean; scope?: UserScope },
  ): boolean => {
    if (!by) return false
    if (by.scope === 'readonly_debug') return false
    if (by.admin) return true
    if (item.kind === 'watch') {
      const w = item.watch
      if (w.target.kind === 'main') return false
      if (w.ownerKind === 'plan' || w.ownerKind === 'ticket') {
        return isOwnerOfWatchOrWakeupResource(w.ownerKind, w.ownerId, by.login)
      }
      if (w.ownerKind === 'user') {
        return w.ownerId === by.login
      }
      return false
    }
    const wu = item.wakeup
    if (wu.ownerKind === 'plan' || wu.ownerKind === 'ticket') {
      return isOwnerOfWatchOrWakeupResource(wu.ownerKind, wu.ownerId, by.login)
    }
    return false
  }

  const listWatchesFn = (wOpts?: {
    planId?: number
    integrationId?: string
    by?: { login: string; admin: boolean; scope?: UserScope }
  }) => {
    const scopedLogin =
      wOpts?.by && !isGlobalDebugCaller(wOpts.by) ? wOpts.by.login.trim() : undefined
    const annotate = (watches: ExternalWatchRecord[], wakeups: ScheduledWakeupRecord[]) => ({
      watches: watches.map((w) => ({
        ...w,
        canCancel: canCancelWatchOrWakeup({ kind: 'watch', watch: w }, wOpts?.by),
      })),
      wakeups: wakeups.map((wu) => ({
        ...wu,
        canCancel: canCancelWatchOrWakeup({ kind: 'wakeup', wakeup: wu }, wOpts?.by),
      })),
    })
    if (typeof wOpts?.planId === 'number') {
      if (scopedLogin !== undefined) {
        const initiator = getPlanById(c.db, wOpts.planId)?.initiator?.trim()
        if (!scopedLogin || !initiator || initiator !== scopedLogin) {
          return { watches: [], wakeups: [] }
        }
      }
      return annotate(
        listExternalWatches(c.db, {
          ownerKind: 'plan',
          ownerId: String(wOpts.planId),
          ...(scopedLogin !== undefined ? { ownerLogin: scopedLogin } : {}),
          status: 'active',
        }),
        listScheduledWakeups(c.db, {
          ownerKind: 'plan',
          ownerId: String(wOpts.planId),
          ...(scopedLogin !== undefined ? { ownerLogin: scopedLogin } : {}),
          status: 'pending',
        }),
      )
    }
    return annotate(
      listExternalWatches(c.db, {
        ...(wOpts?.integrationId ? { integrationId: wOpts.integrationId } : {}),
        ...(scopedLogin !== undefined ? { ownerLogin: scopedLogin } : {}),
        status: 'active',
      }),
      listScheduledWakeups(c.db, {
        ...(scopedLogin !== undefined ? { ownerLogin: scopedLogin } : {}),
        status: 'pending',
      }),
    )
  }

  const cancelWatchFn = (
    kind: 'watch' | 'wakeup',
    id: string,
    by: { login: string; admin: boolean; scope?: UserScope },
  ) => {
    if (kind === 'watch') {
      const existing = getExternalWatchById(c.db, id)
      if (!existing) return { ok: false as const, status: 404, error: `watch not found: ${id}` }
      if (!canCancelWatchOrWakeup({ kind: 'watch', watch: existing }, by)) {
        return { ok: false as const, status: 403, error: 'forbidden' }
      }
      const cancelled = tx(c.db, () => cancelExternalWatchById(c.db, id))
      notifyChange({
        kind: 'watches',
        ...(existing.ownerKind === 'plan' ? { planId: Number(existing.ownerId) } : {}),
        ...(existing.ownerKind === 'ticket' ? { ticketId: existing.ownerId } : {}),
      })
      return { ok: true as const, cancelled }
    }
    const existing = getScheduledWakeupById(c.db, id)
    if (!existing)
      return { ok: false as const, status: 404, error: `pending wakeup not found: ${id}` }
    if (!canCancelWatchOrWakeup({ kind: 'wakeup', wakeup: existing }, by)) {
      return { ok: false as const, status: 403, error: 'forbidden' }
    }
    if (existing.status !== 'pending')
      return { ok: false as const, status: 404, error: `pending wakeup not found: ${id}` }
    const cancelled = tx(c.db, () => cancelPendingWakeupById(c.db, id))
    if (!cancelled)
      return { ok: false as const, status: 404, error: `pending wakeup not found: ${id}` }
    notifyChange({
      kind: 'watches',
      ...(existing.ownerKind === 'plan' ? { planId: Number(existing.ownerId) } : {}),
      ...(existing.ownerKind === 'ticket' ? { ticketId: existing.ownerId } : {}),
    })
    return { ok: true as const, cancelled }
  }

  const notifySessionFn = (input: {
    target: SessionTarget
    topic: string
    title: string
    body: string
    sender: string
    sourceKind?: string
    dedupeKey?: string
  }) => {
    const res = deliverSessionNotice(
      c,
      {
        target: input.target,
        sourceKind: input.sourceKind ?? 'external_api',
        sender: input.sender,
        topic: input.topic,
        title: input.title,
        body: input.body,
        dedupeKey: input.dedupeKey,
      },
      kick,
    )
    return res.ok
      ? { ok: true as const, noticeId: res.notice.id, ...(res.deduped ? { deduped: true } : {}) }
      : { ok: false as const, status: res.status, error: res.error }
  }

  const listSkills = (): LocalSkillSummary[] => c.executor.listSkills?.() ?? []
  const readSkillFile = async (name: string, relPath: string): Promise<SkillFileContent | null> =>
    (await c.executor.readSkillFile?.(name, relPath)) ?? null
  const reloadSkills = async (by: string): Promise<LocalSkillSummary[]> => {
    const next = c.executor.reloadSkills ? await c.executor.reloadSkills() : listSkills()
    journal(c, 'skills.reloaded', {}, { by, count: next.length })
    notifyChange({ kind: 'skills' })
    return next
  }
  const probeRuntimes = async (): Promise<RuntimeProbeResult[]> =>
    c.executor.probeRuntimes ? c.executor.probeRuntimes() : []

  const setTicketDeps = (
    ticketId: string,
    dependsOn: string[],
    by: { login: string; admin: boolean },
  ) => {
    const res = setTicketDependencies(c, ticketId, dependsOn, by)
    if (res.ok) {
      tx(db, () => notePhase(c, ticketId))
      notifyChange({ kind: 'ticket', ticketId })
      if (res.unlocked) kick()
    }
    return res
  }

  const startTicket = (ticketId: string, by: { login: string; admin: boolean }) => {
    const res = startBacklogTicket(c, ticketId, by)
    if (res.ok) {
      tx(db, () => notePhase(c, ticketId))
      notifyChange({ kind: 'ticket', ticketId })
      if (res.started) kick()
    }
    return res
  }

  const authorizeTicketTodoAccess = (
    ticketId: string,
    by: { login: string; admin: boolean; scope?: UserScope },
    opts?: { readOnly?: boolean },
  ): { ok: true } | { ok: false; status: number; error: string } => {
    if (!queries.ticketExists(ticketId)) {
      return { ok: false, status: 404, error: 'no such ticket' }
    }
    if (by.admin || (opts?.readOnly && by.scope === 'readonly_debug')) {
      return { ok: true }
    }
    const initiator = queries.listTicketInitiatorsByIds([ticketId]).get(ticketId)
    if (!initiator || initiator !== by.login) {
      return {
        ok: false,
        status: 403,
        error: 'only the person who asked or an admin can access ticket todos',
      }
    }
    return { ok: true }
  }

  const listTicketTodosFn = (
    ticketId: string,
    by: { login: string; admin: boolean; scope?: UserScope },
  ) => {
    const auth = authorizeTicketTodoAccess(ticketId, by, { readOnly: true })
    if (!auth.ok) return auth
    const todos = listTicketTodoRecords(db, ticketId)
    const counts = countTicketTodos(db, ticketId)
    return { ok: true as const, ticketId, todos, openCount: counts.open, totalCount: counts.total }
  }

  const createTicketTodoFn = (
    ticketId: string,
    input: { content: string; status?: TicketTodoStatus },
    by: { login: string; admin: boolean },
  ) => {
    const auth = authorizeTicketTodoAccess(ticketId, by)
    if (!auth.ok) return auth
    const out = tx(db, () => {
      const created = createTicketTodoRecord(db, {
        ticketId,
        content: input.content,
        status: input.status,
        source: 'user',
        now: now(),
      })
      if (!created.ok) return created
      journal(
        c,
        'ticket.todo.created',
        { ticketId, ref: created.todo.id },
        { todoId: created.todo.id, status: created.todo.status, by: by.login },
      )
      const todos = listTicketTodoRecords(db, ticketId)
      const counts = countTicketTodos(db, ticketId)
      return { ok: true as const, todo: created.todo, todos, counts }
    })
    if (!out.ok) {
      if (out.code === 'TODO_LIMIT_EXCEEDED') {
        return {
          ok: false as const,
          status: 400,
          code: 'TODO_LIMIT_EXCEEDED',
          error: `workspace checklist is capped at ${MAX_TICKET_TODOS} items`,
        }
      }
      return { ok: false as const, status: 400, error: 'content is required' }
    }
    notifyChange({ kind: 'ticket.todos', ticketId })
    notifyChange({ kind: 'ticket', ticketId })
    return {
      ok: true as const,
      ticketId,
      todo: out.todo,
      todos: out.todos,
      openCount: out.counts.open,
      totalCount: out.counts.total,
    }
  }

  const updateTicketTodoFn = (
    ticketId: string,
    todoId: string,
    patch: { content?: string; status?: TicketTodoStatus },
    by: { login: string; admin: boolean },
  ) => {
    const auth = authorizeTicketTodoAccess(ticketId, by)
    if (!auth.ok) return auth
    const out = tx(db, () => {
      const updated = updateTicketTodoRecord(db, {
        ticketId,
        todoId,
        ...(patch.content !== undefined ? { content: patch.content } : {}),
        ...(patch.status !== undefined ? { status: patch.status, userToggled: true } : {}),
        now: now(),
      })
      if (!updated.ok) return updated
      journal(
        c,
        'ticket.todo.updated',
        { ticketId, ref: updated.todo.id },
        {
          todoId: updated.todo.id,
          status: updated.todo.status,
          contentChanged: patch.content !== undefined,
          statusChanged: patch.status !== undefined,
          by: by.login,
        },
      )
      const todos = listTicketTodoRecords(db, ticketId)
      const counts = countTicketTodos(db, ticketId)
      return { ok: true as const, todo: updated.todo, todos, counts }
    })
    if (!out.ok) {
      if (out.code === 'NOT_FOUND') {
        return { ok: false as const, status: 404, error: 'no such todo item' }
      }
      return { ok: false as const, status: 400, error: 'content must be a non-empty string' }
    }
    notifyChange({ kind: 'ticket.todos', ticketId })
    notifyChange({ kind: 'ticket', ticketId })
    return {
      ok: true as const,
      ticketId,
      todo: out.todo,
      todos: out.todos,
      openCount: out.counts.open,
      totalCount: out.counts.total,
    }
  }

  const toggleTicketTodoFn = (
    ticketId: string,
    todoId: string,
    completed: boolean | undefined,
    by: { login: string; admin: boolean },
  ) => {
    const auth = authorizeTicketTodoAccess(ticketId, by)
    if (!auth.ok) return auth
    const out = tx(db, () => {
      const toggled = toggleTicketTodoRecord(db, {
        ticketId,
        todoId,
        completed,
        now: now(),
      })
      if (!toggled.ok) return toggled
      journal(
        c,
        'ticket.todo.toggled',
        { ticketId, ref: toggled.todo.id },
        { todoId: toggled.todo.id, status: toggled.todo.status, by: by.login },
      )
      const todos = listTicketTodoRecords(db, ticketId)
      const counts = countTicketTodos(db, ticketId)
      return { ok: true as const, todo: toggled.todo, todos, counts }
    })
    if (!out.ok) {
      return { ok: false as const, status: 404, error: 'no such todo item' }
    }
    notifyChange({ kind: 'ticket.todos', ticketId })
    notifyChange({ kind: 'ticket', ticketId })
    return {
      ok: true as const,
      ticketId,
      todo: out.todo,
      todos: out.todos,
      openCount: out.counts.open,
      totalCount: out.counts.total,
    }
  }

  const deleteTicketTodoFn = (
    ticketId: string,
    todoId: string,
    by: { login: string; admin: boolean },
  ) => {
    const auth = authorizeTicketTodoAccess(ticketId, by)
    if (!auth.ok) return auth
    const out = tx(db, () => {
      const deleted = deleteTicketTodoRecord(db, ticketId, todoId)
      if (!deleted) return { ok: false as const }
      journal(c, 'ticket.todo.deleted', { ticketId, ref: todoId }, { todoId, by: by.login })
      const todos = listTicketTodoRecords(db, ticketId)
      const counts = countTicketTodos(db, ticketId)
      return { ok: true as const, todos, counts }
    })
    if (!out.ok) {
      return { ok: false as const, status: 404, error: 'no such todo item' }
    }
    notifyChange({ kind: 'ticket.todos', ticketId })
    notifyChange({ kind: 'ticket', ticketId })
    return {
      ok: true as const,
      ticketId,
      deleted: true,
      todos: out.todos,
      openCount: out.counts.open,
      totalCount: out.counts.total,
    }
  }

  const uiActions = createUiActionBroker(now)
  const proposals = createProposalStore(c)

  const listHooksFn = (hOpts?: {
    projectId?: string
    project?: string
    by?: { login: string; admin: boolean; scope?: UserScope }
  }): HookConfig[] => {
    const all = c.lifecycleHooks ?? []
    const redact = shouldRedactHookRead(hOpts?.by)
    const formatHook = (h: HookConfig): HookConfig =>
      redact
        ? sanitizeHookConfigForRead(h)
        : {
            ...h,
            action: { ...h.action },
            on: [...h.on],
            ...(h.vars ? { vars: { ...h.vars } } : {}),
          }
    if (!hOpts?.projectId && !hOpts?.project) return all.map(formatHook)
    const matched = findProjectByRef(c.projects, { id: hOpts.projectId, name: hOpts.project })
    return all
      .filter((h) => {
        if (h.scope !== 'project') return false
        if (matched?.id && h.projectId === matched.id) return true
        if (hOpts.projectId && h.projectId === hOpts.projectId) return true
        if (matched?.name && h.project === matched.name) return true
        if (hOpts.project && h.project === hOpts.project) return true
        return false
      })
      .map(formatHook)
  }

  const saveHookFn = (
    by: string,
    rawHook: HookConfig,
    hOpts?: { renameFrom?: string },
  ): HookConfig[] => {
    const cur = [...(c.lifecycleHooks ?? [])]
    const targetId = hOpts?.renameFrom?.trim() || rawHook.id
    const idx = cur.findIndex((h) => h.id === targetId)
    const nextRaw = idx >= 0 ? cur.map((h, i) => (i === idx ? rawHook : h)) : [...cur, rawHook]
    const validated = validateHooks(nextRaw, c.projects, 'hooks')
    c.lifecycleHooks = validated
    opts.onHooksChanged?.([...validated])
    journal(c, 'hooks.updated', {}, { by, hookId: rawHook.id, count: validated.length })
    notifyChange({ kind: 'hooks' })
    return listHooksFn()
  }

  const deleteHookFn = (by: string, id: string): HookConfig[] => {
    const cleanId = id.trim()
    const cur = c.lifecycleHooks ?? []
    const next = cur.filter((h) => h.id !== cleanId)
    if (next.length === cur.length) {
      throw Object.assign(new Error(`no such hook ${cleanId}`), { status: 404 })
    }
    c.lifecycleHooks = next
    opts.onHooksChanged?.([...next])
    journal(c, 'hooks.deleted', {}, { by, hookId: cleanId, count: next.length })
    notifyChange({ kind: 'hooks' })
    return listHooksFn()
  }

  const listHookRunsFn = (filter?: {
    planId?: number
    hookId?: string
    projectId?: string
    status?: HookRunStatus
    initiator?: string
    by?: { login: string; admin: boolean; scope?: UserScope }
    limit?: number
  }): HookRunView[] => {
    const initiator =
      filter?.by && !isGlobalDebugCaller(filter.by) ? filter.by.login : filter?.initiator
    const runs = listHookRunsRepo(c.db, {
      ...(filter?.planId !== undefined ? { planId: filter.planId } : {}),
      ...(filter?.hookId ? { hookId: filter.hookId } : {}),
      ...(filter?.projectId ? { projectId: filter.projectId } : {}),
      ...(filter?.status ? { status: filter.status } : {}),
      ...(initiator !== undefined ? { initiator } : {}),
      ...(filter?.limit !== undefined ? { limit: filter.limit } : {}),
    })
    return shouldRedactHookRead(filter?.by) ? runs.map(sanitizeHookRunForRead) : runs
  }

  const readHookRunLogFn = async (
    runId: string,
    lOpts?: { tailBytes?: number; by?: { login: string; admin: boolean; scope?: UserScope } },
  ): Promise<
    | { ok: true; runId: string; logPath?: string; content: string; truncated: boolean }
    | { ok: false; status: number; error: string }
  > => {
    const rec = getHookRunById(c.db, runId)
    if (lOpts?.by && !isGlobalDebugCaller(lOpts.by)) {
      if (!rec) return { ok: false, status: 403, error: 'forbidden' }
      const plan = typeof rec.planId === 'number' ? getPlanById(c.db, rec.planId) : undefined
      const login = lOpts.by.login.trim()
      const initiator = plan?.initiator?.trim()
      if (!login || !initiator || initiator !== login) {
        return { ok: false, status: 403, error: 'forbidden' }
      }
    }
    if (!rec) return { ok: false, status: 404, error: `no such hook run ${runId}` }
    if (!rec.logPath) return { ok: false, status: 404, error: `hook run ${runId} has no log file` }
    if (!c.hookRunner)
      return { ok: false, status: 501, error: 'hook runner is not configured on this hub' }
    const out = await c.hookRunner.readLog(rec.logPath, lOpts)
    if (!out.ok) return { ok: false, status: 404, error: out.error }
    if (shouldRedactHookRead(lOpts?.by)) {
      return {
        ok: true,
        ...sanitizeHookRunLogForRead({
          runId: rec.id,
          logPath: rec.logPath,
          content: out.content,
          truncated: out.truncated,
        }),
      }
    }
    return {
      ok: true,
      runId: rec.id,
      logPath: rec.logPath,
      content: out.content,
      truncated: out.truncated,
    }
  }

  const retryHookRunFn = (runId: string, by: { login: string; admin: boolean }) => {
    const res = retryHookRunService(c, runId, by)
    if (res.ok) kick()
    return res
  }

  const testHookFn = (
    input: { id?: string; hook?: HookConfig; event?: HookEvent },
    by: { login: string; admin: boolean },
  ) => testHookService(c, input, by.login)

  const sharedDeps = {
    inspect,
    inspectContext,
    getAutoArchiveDays,
    listCronJobs: cronJobs,
    listSkills,
    readSkillFile,
    probeRuntimes: c.executor.probeRuntimes ? probeRuntimes : undefined,
    setProjects,
    setRoles,
    setProfiles: c.executor.updateProfiles || opts.onProfilesChanged ? setProfiles : undefined,
    setAutoArchiveDays,
    setPaused: pause,
    reloadSkills: c.executor.reloadSkills ? reloadSkills : undefined,
    kick,
    saveCronJob,
    deleteCronJob,
    runCronJobNow,
    hooksConfigurable: Boolean(opts.onHooksChanged || c.hookRunner),
    listHooks: listHooksFn,
    saveHook: saveHookFn,
    deleteHook: deleteHookFn,
    listHookRuns: listHookRunsFn,
    readHookRunLog: readHookRunLogFn,
    retryHookRun: retryHookRunFn,
    saveIntegration,
    deleteIntegration,
    stopTicket: stop,
    updatePendingInput: updateInput,
    cancelPendingInput: cancelInput,
    interruptAndRedirect: redirect,
    retryTicket: retry,
    closeTicket: close,
    reopenTicket: (ticketId: string, by: { login: string; admin: boolean }, thread: string) =>
      reopenTicket(c, ticketId, by, thread),
    archiveTicket: archive,
    unarchiveTicket: unarchive,
    startTicket,
    setTicketDeps,
    addFeedback: (ref: string, label: FeedbackLabel, by: string, note?: string) =>
      addFeedback(c, ref, label, by, note),
    createPlan: (input: CreatePlanInput) => createPlan(c, input),
    updatePlan: (
      planRef: number | string,
      patch: UpdatePlanPatch,
      by: { login: string; admin: boolean },
    ) => updatePlan(c, planRef, patch, by),
    acceptPlan: (
      planRef: number | string,
      pOpts: {
        by: { login: string; admin: boolean }
        skipHookIds?: string[]
        approvedPlanHookIds?: string[]
      },
    ) => {
      const res = acceptPlan(c, planRef, pOpts)
      if (res.ok) kick()
      return res
    },
    cancelPlan: (
      planRef: number | string,
      pOpts: {
        stopRunningTickets?: boolean
        reason?: string
        by: { login: string; admin: boolean }
        skipHookIds?: string[]
        approvedPlanHookIds?: string[]
      },
    ) => {
      const res = cancelPlan(c, planRef, pOpts)
      if (res.ok) kick()
      return res
    },
    archivePlan: (planRef: number | string, by: { login: string; admin: boolean }) =>
      archivePlan(c, planRef, by),
    unarchivePlan: (planRef: number | string, by: { login: string; admin: boolean }) =>
      unarchivePlan(c, planRef, by),
    deletePlan: (planRef: number | string, pOpts: { by: { login: string; admin: boolean } }) =>
      deletePlan(c, planRef, pOpts),
    exportPlan: (
      planRef: number | string,
      by: { login: string; admin: boolean },
      pOpts?: { writeToProject?: boolean },
    ) => exportPlanToProjectFile(c, planRef, by, pOpts),
    retryHealthItem,
    dismissHealthItem,
    ...(opts.preview ? { preview: opts.preview } : {}),
  } satisfies Omit<SharedHubDeps, 'modelCatalog' | 'setMainSessionModel'>

  const control = createControlEngine(c, {
    ...sharedDeps,
    getMainSessionModel,
    get modelCatalog() {
      return modelCatalog
    },
    get setMainSessionModel() {
      return c.mainSession.setModel ? setMainSessionModel : undefined
    },
    uiActions,
    proposals,
  })

  const getControlConfirmMode = (): ControlConfirmMode => proposals.getConfirmMode()
  const setControlConfirmMode = (by: string, mode: ControlConfirmMode): ControlConfirmMode =>
    proposals.setConfirmMode(by, mode, { via: 'settings_ui' })

  const sendPlanMessage = (
    planRef: number | string,
    input: {
      text: string
      by: { login: string; admin: boolean }
      triggerId?: string
      images?: ImageAttachment[]
      replyToId?: number
    },
  ):
    | { ok: true; planId: number; sessionId: string; messageId: number }
    | { ok: false; status: number; error: string } => {
    if (!c.planSessions)
      return { ok: false, status: 501, error: 'plan sessions are not enabled on this hub' }
    const text = String(input.text ?? '').trim()
    if (!text && !input.images?.length)
      return { ok: false, status: 400, error: 'text or images required' }
    const images = input.images ?? []
    // The stored files go to the plan session (a screenshot the orchestrator can read and hand to
    // a worker); the conversation entry keeps only the base64 the GUI renders.
    const cardImages = images.flatMap((img) =>
      img.path ? [{ path: img.path, mimeType: img.mimeType, bytes: img.bytes }] : [],
    )
    const res = tx(c.db, () => {
      const planId = resolvePlanId(c.db, planRef)
      if (!planId) return { ok: false as const, status: 404, error: `no such plan ${planRef}` }
      const row = getPlanSessionRef(c.db, planId)
      if (!row) return { ok: false as const, status: 404, error: `no such plan ${planRef}` }
      if (!input.by.admin && row.initiator !== input.by.login) {
        return {
          ok: false as const,
          status: 403,
          error: 'only the plan initiator or an admin can message this plan',
        }
      }
      let resolvedReplyTo: { id: number; author: string; preview: string } | undefined
      if (input.replyToId !== undefined) {
        const replyCheck = resolveAuthorizedPlanReplyRef(c.db, {
          planId,
          replyToId: input.replyToId,
          by: input.by,
        })
        if (!replyCheck.ok) return replyCheck
        resolvedReplyTo = replyCheck.replyTo
      }
      const sessionId = row.sessionId ?? `plan_sess_${row.id}`
      const messageId =
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'person',
            author: input.by.login,
            origin: 'direct',
            ...(input.triggerId ? { triggerId: input.triggerId } : {}),
            source: 'gui',
            planId,
            ...(input.replyToId !== undefined && resolvedReplyTo
              ? { replyToId: input.replyToId, replyTo: resolvedReplyTo }
              : {}),
            to: planConversationScope(planId),
            text,
            ...(images.length ? { images: conversationImages(images)! } : {}),
          },
          c.notifyChange,
        ) ?? 0
      dismissPendingHumanQuestionsForPlanInTx(c, planId, 'human_reply')
      enqueuePlanCard(c, {
        kind: 'human_message',
        planId,
        messageId,
        ...(input.triggerId ? { triggerId: input.triggerId } : {}),
        actor: input.by.login,
        source: 'plan_channel',
        ...(cardImages.length ? { images: cardImages } : {}),
      })
      c.notifyChange?.({ kind: 'plan', planId })
      return { ok: true as const, planId, sessionId, messageId }
    })
    if (res.ok) kick()
    return res
  }

  const planActivity = (
    planRef: number | string,
    after = 0,
    by?: { login: string; admin: boolean; scope?: UserScope },
  ): { ok: true; items: PlanActivityEntry[] } | { ok: false; status: number; error: string } => {
    const planId = resolvePlanId(c.db, planRef)
    if (by && !isGlobalDebugCaller(by)) {
      if (!planId) return { ok: false, status: 403, error: 'forbidden' }
      const row = getPlanById(c.db, planId)
      const login = by.login.trim()
      const initiator = row?.initiator?.trim()
      if (!login || !initiator || initiator !== login) {
        return { ok: false, status: 403, error: 'forbidden' }
      }
    }
    if (!planId) return { ok: false, status: 404, error: `no such plan ${planRef}` }
    return { ok: true, items: readPlanActivity(c.db, planId, after) }
  }

  const answerQuestionFn = (args: {
    questionId: string
    answers: QuestionAnswerItem[]
    by: { login: string; admin: boolean }
    remember?: QuestionRememberInput
  }): AnswerQuestionResult => {
    const res = answerUserQuestion(c, args)
    if (res.ok) kick()
    return res
  }

  const dismissQuestionFn = (args: {
    questionId: string
    by: { login: string; admin: boolean }
  }): AnswerQuestionResult => {
    const res = dismissUserQuestion(c, args)
    if (res.ok) kick()
    return res
  }

  const listMemoriesFn = (filter?: {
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
  }): MemoryRecord[] => listAllMemories(c.db, filter)

  const getMemoryFn = (id: number): MemoryRecord | undefined => getMemoryById(c.db, id)

  const saveMemoryFn = (input: {
    id?: number
    horizon?: MemoryHorizon
    scopeKind: MemoryScopeKind
    scopeId?: string
    trust?: MemoryTrust
    key: string
    abstract: string
    content?: string | null
    by: string
  }): MemoryMutationResult | MemoryMutationError => {
    const res =
      input.id !== undefined
        ? updateMemory(c, input.id, {
            horizon: input.horizon,
            scopeKind: input.scopeKind,
            scopeId: input.scopeId,
            trust: input.trust,
            key: input.key,
            abstract: input.abstract,
            content: input.content,
            by: input.by,
          })
        : saveMemory(c, {
            horizon: input.horizon,
            scopeKind: input.scopeKind,
            scopeId: input.scopeId,
            trust: input.trust ?? 'confirmed',
            key: input.key,
            abstract: input.abstract,
            content: input.content ?? undefined,
            sourceKind: 'human',
            createdBy: input.by,
          })
    if (res.ok) kick()
    return res
  }

  const deleteMemoryFn = (
    id: number,
    by: string,
  ): { ok: true; id: number } | MemoryMutationError => {
    const res = deleteMemory(c, id, by)
    if (res.ok) kick()
    return res
  }

  const promoteMemoryFn = (
    memoryId: number,
    target: {
      scopeKind?: Exclude<MemoryScopeKind, 'plan'>
      scopeId?: string
      key?: string
      abstract?: string
      content?: string
    },
    by: string,
  ): { ok: true; source: MemoryRecord; promoted: MemoryRecord } | MemoryMutationError => {
    const res = promoteMemory(c, memoryId, target, by)
    if (res.ok) kick()
    return res
  }

  const dismissMemoryPromotionFn = (
    memoryId: number,
    by: string,
  ): MemoryMutationResult | MemoryMutationError => {
    const res = dismissMemoryPromotion(c, memoryId, by)
    if (res.ok) kick()
    return res
  }

  const recordDecisionFn = (input: {
    kind: DecisionLogKind
    topic: string
    quote: string
    by: string
    scope?: string
    ticketId?: string
  }) => {
    const entry = recordDecisionLog(c, input)
    c.notifyChange?.({ kind: 'memory' })
    kick()
    return entry
  }

  const updateDecisionFn = (
    id: number,
    input: {
      kind?: DecisionLogKind
      topic?: string
      quote?: string
      scope?: string | null
      by: string
    },
  ) => {
    const entry = updateDecisionLog(c, id, input)
    if (entry) {
      c.notifyChange?.({ kind: 'memory' })
      kick()
    }
    return entry
  }

  const deleteDecisionFn = (id: number, by: string) => {
    const deleted = deleteDecisionLog(c, id, by)
    if (deleted) {
      c.notifyChange?.({ kind: 'memory' })
      kick()
    }
    return deleted
  }

  const resolveAuthorizedPlanId = (
    planRef: number | string,
    by: { login: string; admin: boolean },
  ): { ok: true; planId: number } | { ok: false; status: number; error: string } => {
    const planId = resolvePlanId(c.db, planRef)
    if (!planId) return { ok: false, status: 404, error: `no such plan ${planRef}` }
    const row = getPlanById(c.db, planId)
    if (!row) return { ok: false, status: 404, error: `no such plan ${planRef}` }
    if (!by.admin && row.initiator !== by.login) {
      return {
        ok: false,
        status: 403,
        error: 'only an admin or the plan initiator can modify this plan',
      }
    }
    return { ok: true, planId }
  }

  const savePlanHookFn = (
    planRef: number | string,
    input: SavePlanHookInput,
    by: { login: string; admin: boolean },
  ) => {
    if (!by.admin) {
      return { ok: false as const, status: 403, error: 'only an admin can save plan hooks' }
    }
    const auth = resolveAuthorizedPlanId(planRef, by)
    if (!auth.ok) return auth
    return savePlanHookService(
      c,
      auth.planId,
      { ...input, source: 'user', approved: true },
      by.login,
    )
  }

  const deletePlanHookFn = (
    planRef: number | string,
    hookId: string,
    by: { login: string; admin: boolean },
  ) => {
    const auth = resolveAuthorizedPlanId(planRef, by)
    if (!auth.ok) return auth
    return deletePlanHookService(c, auth.planId, hookId, by.login)
  }

  const registerPlanTargetFn = (
    planRef: number | string,
    input: { key: string; path: string; kind?: PlanTargetKind; note?: string },
    by: { login: string; admin: boolean },
  ) => {
    if (!by.admin) {
      return { ok: false as const, status: 403, error: 'only an admin can save plan targets' }
    }
    const auth = resolveAuthorizedPlanId(planRef, by)
    if (!auth.ok) return auth
    return registerPlanTargetService(c, auth.planId, input, by.login)
  }

  const removePlanTargetFn = (
    planRef: number | string,
    key: string,
    by: { login: string; admin: boolean },
  ) => {
    const auth = resolveAuthorizedPlanId(planRef, by)
    if (!auth.ok) return auth
    return removePlanTargetService(c, auth.planId, key, by.login)
  }

  const setPlanHookVarsFn = (
    planRef: number | string,
    vars: Record<string, string>,
    vOpts: { merge?: boolean; by: { login: string; admin: boolean } },
  ) => {
    const auth = resolveAuthorizedPlanId(planRef, vOpts.by)
    if (!auth.ok) return auth
    return setPlanHookContextVars(c, auth.planId, vars, { merge: vOpts.merge, by: vOpts.by.login })
  }

  const queries = createClientApiQueries(db, () => c.projects, now)

  const clientDeps = {
    ...sharedDeps,
    get buildInfo() {
      return buildInfo
    },
    scratchRoot: c.executor.scratchRoot,
    queries,
    now,
    users,
    ensureClientSource(
      factory: (deliverFn: (thread: string, body: string) => void) => Source<any>,
    ) {
      const src = factory((thread, body) => deliver(thread, body))
      if (!c.sources.has(src.name)) c.sources.set(src.name, src)
    },
    // Pasted images are stored next to the hub database; `:memory:` test hubs disable them.
    attachmentsDir:
      opts.dbPath === ':memory:' ? undefined : join(dirname(opts.dbPath), 'attachments'),
    roles: c.roles,
    defaultRole: settings.defaultRole,
    get review() {
      return c.settings.review
    },
    projects: c.projects,
    get profiles() {
      return c.executor.profiles ?? []
    },
    get capabilityClasses() {
      return Object.keys(c.settings.placement.classes)
    },
    get mainSessionModel() {
      return c.mainSession.getModel?.() ?? null
    },
    get modelCatalog() {
      return modelCatalog
    },
    get setMainSessionModel() {
      return c.mainSession.setModel ? setMainSessionModel : undefined
    },
    activateMainSession: opts.onActivateMainSession ? activateMainSession : undefined,
    get compactMainSession() {
      return c.mainSession.compact ? compactMainSession : undefined
    },
    getControlConfirmMode,
    setControlConfirmMode,
    listProposals: (pOpts?: { status?: ControlProposalStatus; actor?: string; limit?: number }) =>
      control.listProposals(pOpts),
    confirmProposal: (
      proposalId: string,
      by: { login: string; admin: boolean },
      via?: 'gui' | 'conversational_control',
    ) => control.confirmProposal(proposalId, by, via),
    cancelProposal: (
      proposalId: string,
      by: { login: string; admin: boolean },
      via?: 'gui' | 'conversational_control',
    ) => control.cancelProposal(proposalId, by, via),
    listQuestions: (qOpts?: {
      status?: QuestionStatus
      ticketId?: string
      planId?: number
      initiator?: string
      limit?: number
    }) => listQuestions(c.db, { ...qOpts, now: c.now() }),
    answerQuestion: answerQuestionFn,
    dismissQuestion: dismissQuestionFn,
    listMemories: listMemoriesFn,
    getMemory: getMemoryFn,
    saveMemory: saveMemoryFn,
    deleteMemory: deleteMemoryFn,
    promoteMemory: promoteMemoryFn,
    dismissMemoryPromotion: dismissMemoryPromotionFn,
    planInitiator: (planRef: number | string) => {
      const id = typeof planRef === 'number' ? planRef : resolvePlanId(db, planRef)
      return id ? getPlanById(db, id)?.initiator : undefined
    },
    proposalActor: (proposalId: string) => proposals.getProposal(proposalId)?.actor,
    questionInitiator: (questionId: string) => getQuestionInitiator(db, questionId),
    listSnoozes: (sOpts?: { targetKind?: SnoozeTargetKind; initiator?: string }) =>
      listActiveSnoozes(c.db, c.now(), sOpts),
    setSnooze: (args: {
      targetKind: SnoozeTargetKind
      targetId: string
      snoozedUntil: number
      by: { login: string; admin: boolean }
    }) => setSnooze(c, args),
    clearSnooze: (args: {
      targetKind: SnoozeTargetKind
      targetId: string
      by: { login: string; admin: boolean }
      reason?: string
    }) => clearSnooze(c, args),
    listIntegrations,
    governanceSummary,
    integrationDrivers,
    installedPlugins,
    previewPluginInstall,
    installPlugin,
    runPluginSetup,
    updatePlugin,
    removePlugin,
    reloadPlugin,
    readPluginInstallLog,
    beginIntegrationAuth,
    pollIntegrationAuth,
    completeIntegrationAuth,
    handleIntegrationAuthCallback,
    logoutIntegrationAuth,
    saveIntegrationsBatch,
    testIntegration,
    syncIntegrations,
    listWatches: listWatchesFn,
    cancelWatch: cancelWatchFn,
    notifySession: notifySessionFn,
    listPlans: (pOpts?: {
      projectId?: string
      project?: string
      status?: PlanStatus
      includeArchived?: boolean
      initiator?: string
    }) => listPlans(c, pOpts),
    getPlan: (planRef: number | string, opts?: { includeArtifactBodies?: boolean }) =>
      getPlanDetail(c, planRef, opts),
    getPlanOwner: (planRef: number | string) => {
      if (typeof planRef === 'number' && Number.isInteger(planRef) && planRef > 0) {
        return getPlanOwner(c.db, planRef) ?? null
      }
      const trimmed = String(planRef ?? '').trim()
      if (/^\d+$/.test(trimmed)) {
        const direct = getPlanOwner(c.db, Number(trimmed))
        if (direct) return direct
      }
      const planId = resolvePlanId(c.db, planRef)
      return planId ? (getPlanOwner(c.db, planId) ?? null) : null
    },
    executePlan: (
      planRef: number | string,
      pOpts: {
        mode: 'auto' | 'backlog'
        stepKeys?: string[]
        roleOverrides?: Record<string, string>
        by: { login: string; admin: boolean }
      },
    ) => {
      const res = executePlan(c, planRef, pOpts)
      if (res.ok && res.result.startedTicketIds.length > 0) kick()
      return res
    },
    startPlanBacklog: (
      planRef: number | string,
      pOpts: { ticketIds?: string[]; by: { login: string; admin: boolean } },
    ) => {
      const res = startPlanBacklog(c, planRef, pOpts)
      if (res.ok && res.startedTicketIds.length > 0) kick()
      return res
    },
    testHook: testHookFn,
    savePlanHook: savePlanHookFn,
    deletePlanHook: deletePlanHookFn,
    registerPlanTarget: registerPlanTargetFn,
    removePlanTarget: removePlanTargetFn,
    setPlanHookVars: setPlanHookVarsFn,
    get hasPlanSessions() {
      return Boolean(c.planSessions)
    },
    sendPlanMessage,
    planActivity,
    receive: (e: SourceEvent) => receive(c, e),
    listCheckpoints,
    diffCheckpoint,
    rewindTicket,
    branchTicket,
    listTicketTodos: listTicketTodosFn,
    createTicketTodo: createTicketTodoFn,
    updateTicketTodo: updateTicketTodoFn,
    toggleTicketTodo: toggleTicketTodoFn,
    deleteTicketTodo: deleteTicketTodoFn,
    recordDecision: recordDecisionFn,
    updateDecision: updateDecisionFn,
    deleteDecision: deleteDecisionFn,
    subscribeChanges,
    subscribeUiActions: uiActions.subscribe,
    auditDebugQuery(by: string, op: string, filters?: Record<string, unknown>) {
      journal(c, 'debug.queried', {}, { by, op, ...(filters ? { filters } : {}) })
    },
  }

  bindMainSessionFn = (session: MainSession) => {
    session.bind?.(sessionEngine(c, control, uiActions, proposals, kick))
  }
  bindMainSessionFn(opts.mainSession)

  return {
    receive: (event) => receive(c, event),
    stopTicket: stop,
    updatePendingInput: updateInput,
    cancelPendingInput: cancelInput,
    interruptAndRedirect: redirect,
    retryTicket: retry,
    closeTicket: close,
    archiveTicket: archive,
    unarchiveTicket: unarchive,
    listCheckpoints,
    diffCheckpoint,
    rewindTicket,
    branchTicket,
    setPaused: pause,
    setRoles,
    setProfiles,
    setProjects,
    getMainSessionModel,
    setMainSessionModel,
    activateMainSession,
    inspectContext,
    compactMainSession,
    getAutoArchiveDays,
    setAutoArchiveDays,
    getControlConfirmMode,
    setControlConfirmMode,
    listProposals: (pOpts?: { status?: ControlProposalStatus; actor?: string; limit?: number }) =>
      control.listProposals(pOpts),
    confirmProposal: (
      proposalId: string,
      by: { login: string; admin: boolean },
      via?: 'gui' | 'conversational_control',
    ) => control.confirmProposal(proposalId, by, via),
    cancelProposal: (
      proposalId: string,
      by: { login: string; admin: boolean },
      via?: 'gui' | 'conversational_control',
    ) => control.cancelProposal(proposalId, by, via),
    listQuestions: (qOpts?: {
      status?: QuestionStatus
      ticketId?: string
      planId?: number
      initiator?: string
      limit?: number
    }) => listQuestions(c.db, { ...qOpts, now: c.now() }),
    answerQuestion: answerQuestionFn,
    dismissQuestion: dismissQuestionFn,
    listMemories: listMemoriesFn,
    getMemory: getMemoryFn,
    saveMemory: saveMemoryFn,
    deleteMemory: deleteMemoryFn,
    promoteMemory: promoteMemoryFn,
    dismissMemoryPromotion: dismissMemoryPromotionFn,
    listSnoozes: (sOpts?: { targetKind?: SnoozeTargetKind; initiator?: string }) =>
      listActiveSnoozes(c.db, c.now(), sOpts),
    setSnooze: (args: {
      targetKind: SnoozeTargetKind
      targetId: string
      snoozedUntil: number
      by: { login: string; admin: boolean }
    }) => setSnooze(c, args),
    clearSnooze: (args: {
      targetKind: SnoozeTargetKind
      targetId: string
      by: { login: string; admin: boolean }
      reason?: string
    }) => clearSnooze(c, args),
    cronJobs,
    saveCronJob,
    deleteCronJob,
    runCronJobNow,
    receiveWebhookEvent,
    listIntegrations,
    governanceSummary,
    integrationDrivers,
    installedPlugins,
    previewPluginInstall,
    installPlugin,
    runPluginSetup,
    updatePlugin,
    removePlugin,
    reloadPlugin,
    readPluginInstallLog,
    beginIntegrationAuth,
    pollIntegrationAuth,
    completeIntegrationAuth,
    handleIntegrationAuthCallback,
    logoutIntegrationAuth,
    saveIntegration,
    saveIntegrationsBatch,
    deleteIntegration,
    testIntegration,
    syncIntegrations,
    listWatches: listWatchesFn,
    cancelWatch: cancelWatchFn,
    notifySession: notifySessionFn,
    listSkills,
    readSkillFile,
    reloadSkills,
    probeRuntimes,
    setTicketDeps,
    startTicket,
    listTicketTodos: listTicketTodosFn,
    createTicketTodo: createTicketTodoFn,
    updateTicketTodo: updateTicketTodoFn,
    toggleTicketTodo: toggleTicketTodoFn,
    deleteTicketTodo: deleteTicketTodoFn,
    listPlans: clientDeps.listPlans,
    getPlan: clientDeps.getPlan,
    getPlanOwner: clientDeps.getPlanOwner,
    createPlan: clientDeps.createPlan,
    updatePlan: clientDeps.updatePlan,
    executePlan: clientDeps.executePlan,
    startPlanBacklog: clientDeps.startPlanBacklog,
    acceptPlan: clientDeps.acceptPlan,
    cancelPlan: clientDeps.cancelPlan,
    listHooks: listHooksFn,
    saveHook: saveHookFn,
    deleteHook: deleteHookFn,
    listHookRuns: listHookRunsFn,
    readHookRunLog: readHookRunLogFn,
    retryHookRun: retryHookRunFn,
    testHook: testHookFn,
    savePlanHook: savePlanHookFn,
    deletePlanHook: deletePlanHookFn,
    registerPlanTarget: registerPlanTargetFn,
    removePlanTarget: removePlanTargetFn,
    setPlanHookVars: setPlanHookVarsFn,
    archivePlan: clientDeps.archivePlan,
    unarchivePlan: clientDeps.unarchivePlan,
    deletePlan: clientDeps.deletePlan,
    exportPlan: clientDeps.exportPlan,
    sendPlanMessage,
    planActivity,
    addFeedback: (ref, label, by, note) => addFeedback(c, ref, label, by, note),
    recordDecision: recordDecisionFn,
    updateDecision: updateDecisionFn,
    deleteDecision: deleteDecisionFn,
    start(o = {}) {
      pump ??= setInterval(() => {
        kickSweeps()
        kick()
      }, o.pumpMs ?? 1000)
    },
    users,
    control,
    apiDeps: clientDeps,
    notifyPreviewChanged() {
      notifyChange({ kind: 'preview' })
    },
    drain,
    ...inspect,
    async close() {
      closing = true
      clearInterval(pump)
      pump = undefined
      await waitAllLanesSettled()
      await opts.preview?.close?.()
      await c.executor.close()
      await c.hookRunner?.close?.()
      await c.planSessions?.close?.()
      await c.roleSessions?.close?.()
      await c.mainSession.close?.()
      decisionListeners.clear()
      c.db.close()
    },
  }
}

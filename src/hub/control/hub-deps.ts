// Shared Hub dependency contract consumed by both `ControlDeps` (`src/hub/control/engine.ts`)
// and `ClientApiDeps` (`src/api/routes/types.ts`). Type-only module with zero runtime imports.
import type { ProjectConfig, RoleConfig } from '../../config/defaults.ts'
import type { ModelCatalog } from '../../config/models.ts'
import type {
  IntegrationConfig,
  IntegrationSaveOptions,
  RedactedIntegrationView,
} from '../../domain/integration.ts'
import type {
  LocalSkillSummary,
  ProfileInfo,
  RuntimeProbeResult,
  SkillFileContent,
} from '../../protocol/assignment.ts'
import type { HookConfig, HookRunStatus, HookRunView } from '../../protocol/hooks.ts'
import type { PreviewManagerPort } from '../../protocol/preview.ts'
import type { CronJobStatusView } from '../hub.ts'
import type { Inspector } from '../inspect/index.ts'
import type { FeedbackLabel } from '../inspect/replay.ts'
import type {
  CreatePlanInput,
  PlanDetailView,
  PlanExportResult,
  UpdatePlanPatch,
} from '../orchestration/plans/plans.ts'
import type { CronJob } from '../services/cron.ts'
import type { SessionContextSnapshot } from '../session/context-inspect.ts'
import type { MainSessionModel } from '../session/main-session.ts'
import type { User } from '../store/users.ts'

export interface ReadAuthzCaller {
  login: string
  admin: boolean
  scope?: User['scope']
}

export interface SharedHubDeps {
  inspect: Inspector
  preview?: PreviewManagerPort
  modelCatalog?: ModelCatalog
  inspectContext?(target?: string): Promise<SessionContextSnapshot | null>
  getAutoArchiveDays?(): number
  listCronJobs?(): CronJobStatusView[]
  listSkills?(): LocalSkillSummary[]
  readSkillFile?(name: string, relPath: string): Promise<SkillFileContent | null>
  probeRuntimes?(): Promise<RuntimeProbeResult[]>
  setProjects?(
    by: string,
    projects: ProjectConfig[],
    opts?: { renamed?: { from: string; to: string } },
  ): ProjectConfig[]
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
  setMainSessionModel?(by: string, model: MainSessionModel): Promise<MainSessionModel>
  setAutoArchiveDays?(by: string, days: number): number
  setPaused?(by: string, pause: boolean, reason?: string): void
  reloadSkills?(by: string): Promise<LocalSkillSummary[]>
  kick?(): void
  saveCronJob?(by: string, job: CronJob, opts?: { renameFrom?: string }): CronJobStatusView[]
  deleteCronJob?(by: string, jobName: string): CronJobStatusView[]
  runCronJobNow?(by: string, jobName: string): { triggerId: string; job: string }
  hooksConfigurable?: boolean
  listHooks?(opts?: { projectId?: string; project?: string; by?: ReadAuthzCaller }): HookConfig[]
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
    | { ok: true; runId: string; logPath?: string; content: string; truncated: boolean }
    | { ok: false; status: number; error: string }
  >
  retryHookRun?(
    runId: string,
    by: { login: string; admin: boolean },
  ): { ok: true; run: HookRunView } | { ok: false; status: number; error: string }
  saveIntegration?(
    by: string,
    cfg: IntegrationConfig,
    opts?: IntegrationSaveOptions,
  ): Promise<RedactedIntegrationView>
  deleteIntegration?(
    by: string,
    id: string,
    opts?: { force?: boolean },
  ): Promise<{ ok: true } | { ok: false; status: number; error: string; activeWatches?: unknown[] }>
  stopTicket?(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): 'stopped' | 'not_found' | 'forbidden' | 'ended'
  updatePendingInput?(
    ticketId: string,
    inputId: number,
    text: string,
    by: { login: string; admin: boolean },
  ): 'updated' | 'not_found' | 'forbidden' | 'ended' | 'input_not_found' | 'already_bound'
  cancelPendingInput?(
    ticketId: string,
    inputId: number,
    by: { login: string; admin: boolean },
  ): 'deleted' | 'not_found' | 'forbidden' | 'ended' | 'input_not_found' | 'already_bound'
  interruptAndRedirect?(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): 'redirected' | 'not_found' | 'forbidden' | 'ended' | 'no_pending_inputs'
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
  closeTicket?(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): 'closed' | 'not_found' | 'forbidden' | 'ended'
  reopenTicket?(
    ticketId: string,
    by: { login: string; admin: boolean },
    thread: string,
  ): 'reopened' | 'not_found' | 'forbidden' | 'open'
  archiveTicket?(
    ticketId: string,
    by: { login: string; admin: boolean },
    reason?: string,
  ): 'archived' | 'not_found' | 'forbidden' | 'already_archived' | 'in_progress'
  unarchiveTicket?(
    ticketId: string,
    by: { login: string; admin: boolean },
  ): 'unarchived' | 'not_found' | 'forbidden' | 'not_archived'
  startTicket?(
    ticketId: string,
    by: { login: string; admin: boolean },
  ): { ok: true; started: boolean } | { ok: false; status: number; error: string }
  setTicketDeps?(
    ticketId: string,
    dependsOn: string[],
    by: { login: string; admin: boolean },
  ): { ok: true; unlocked: boolean } | { ok: false; status: number; error: string }
  addFeedback?(
    ref: string,
    label: FeedbackLabel,
    by: string,
    note?: string,
  ): { triggerId: string; ticketId?: string } | null
  createPlan?(
    input: CreatePlanInput,
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
  updatePlan?(
    planRef: number | string,
    patch: UpdatePlanPatch,
    by: { login: string; admin: boolean },
  ): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string }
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
  retryHealthItem?(kind: 'effect' | 'outbox', id: number, by: string): boolean
  dismissHealthItem?(kind: 'effect' | 'outbox', id: number, by: string): boolean
}

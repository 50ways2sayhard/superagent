// Lifecycle Hooks domain service: 3-tier resolution (global < project < plan),
// transactional enqueueing on plan lifecycle transitions, per-cwd serialized execution,
// Plan conversation receipts, retry, and target/vars/plan-hook mutation helpers.
// Strictly depends downward (`shared`, `repos`, `store`, `config`, `protocol`).
import { randomUUID } from 'node:crypto'
import { realpathSync } from 'node:fs'
import { unlink } from 'node:fs/promises'
import { basename, dirname, join, resolve } from 'node:path'
import type { ProjectConfig } from '../../config/defaults.ts'
import { validateHooks } from '../../config/hooks.ts'
import { expandHome } from '../../config/path.ts'
import {
  DEFAULT_HOOK_PRIORITY,
  DEFAULT_HOOK_TIMEOUT_MS,
  isHookEvent,
  isHookVisibility,
  isPlanTargetKind,
  MAX_HOOK_DRY_RUN_TIMEOUT_MS,
  MAX_HOOK_TIMEOUT_MS,
  MIN_HOOK_TIMEOUT_MS,
  sanitizeHookVars,
  type HookConfig,
  type HookContextPayload,
  type HookEvent,
  type HookRunnerPort,
  type HookRunView,
  type HookTestResult,
  type HookVisibility,
  type PlanHookEntry,
  type PlanTargetBaseline,
  type PlanTargetKind,
  type PlanTargetRecord,
  type ResolvedPlanHookView,
} from '../../protocol/hooks.ts'
import { truncateHeadTail } from '../../protocol/text.ts'
import { findProjectByRef } from '../shared/projects.ts'
import { planStatusFromCode } from '../shared/plan-status.ts'
import { EFFECT_PRIORITY, insertEffect } from '../repos/effects.ts'
import {
  approvePlanHooksInTx,
  deletePlanHook as deletePlanHookRow,
  deletePlanTarget as deletePlanTargetRow,
  finishHookRun,
  getHookRunById,
  getPlanHook,
  getPlanHookVars,
  insertHookRun,
  listHookRuns,
  listPlanHooks,
  listPlanTargets,
  markHookRunRunning,
  setPlanHookVars as setPlanHookVarsRow,
  stripHookRunRecord,
  upsertPlanHook,
  upsertPlanTarget,
} from '../repos/hooks.ts'
import { getStatesByKeys } from '../repos/kv.ts'
import { getPlanById, listPlanStepsWithDeps, type PlanRecord } from '../repos/plans.ts'
import { listPlanTickets } from '../repos/tickets.ts'
import { appendConversation, planConversationScope } from '../store/conversation.ts'
import { tx, type Db } from '../store/db.ts'
import { journal } from '../store/journal.ts'

export interface HookChangeEvent {
  kind: string
  planId?: number
  hookRunId?: string
}

export interface HooksCtx {
  db: Db
  now: () => number
  projects: ProjectConfig[]
  lifecycleHooks?: HookConfig[]
  hookRunner?: HookRunnerPort
  hubDir?: string
  log?: (entry: Record<string, unknown>) => void
  notifyChange?: (ev: HookChangeEvent) => void
}

const HOOK_ID_RE = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$/
const cwdQueues = new Map<string, Promise<void>>()

export function normalizeHookCwd(cwd: string): string {
  const resolved = resolve(expandHome(cwd.trim()))
  let canonical = resolved
  try {
    canonical = realpathSync(resolved)
  } catch {
    // Walk up to the nearest existing ancestor so symlinked-parent missing paths
    // (e.g. `/var/.../new-sub` vs `/private/var/.../new-sub`) still align.
    const suffix: string[] = []
    let current = resolved
    while (true) {
      const parent = dirname(current)
      if (parent === current) break
      suffix.push(basename(current))
      current = parent
      try {
        canonical = join(realpathSync(current), ...suffix.reverse())
        break
      } catch {
        // Keep walking up until an existing ancestor is found or filesystem root is reached.
      }
    }
  }
  return process.platform === 'win32' ? canonical.toLowerCase() : canonical
}

function runSerializedForCwd<T>(cwd: string, fn: () => Promise<T>): Promise<T> {
  const key = normalizeHookCwd(cwd)
  const prev = cwdQueues.get(key) ?? Promise.resolve()
  const next = prev.then(fn, fn)
  const tail = next.then(
    () => undefined,
    () => undefined,
  )
  cwdQueues.set(key, tail)
  void tail.finally(() => {
    if (cwdQueues.get(key) === tail) {
      cwdQueues.delete(key)
    }
  })
  return next
}

export function resolveHookCwd(
  rawCwd: string | undefined,
  project: ProjectConfig | undefined,
  hubDir: string | undefined,
): string {
  const trimmed = rawCwd?.trim() ?? 'project'
  const fallback = hubDir ? resolve(expandHome(hubDir)) : process.cwd()
  if (trimmed === 'hub_dir') return fallback
  if (trimmed === 'project') {
    if (project?.kind === 'local' && project.path?.trim()) {
      return resolve(expandHome(project.path))
    }
    return fallback
  }
  return resolve(expandHome(trimmed))
}

function projectMatchesHook(
  planRow: Pick<PlanRecord, 'projectId' | 'projectName'>,
  hook: HookConfig,
): boolean {
  if (hook.scope === 'global') return true
  if (hook.projectId && planRow.projectId) {
    return hook.projectId === planRow.projectId
  }
  if (hook.project && planRow.projectName) {
    return hook.project === planRow.projectName
  }
  return false
}

export function resolveEffectivePlanHooks(
  db: Db,
  hooks: readonly HookConfig[],
  projects: ProjectConfig[],
  planRow: Pick<PlanRecord, 'id' | 'projectId' | 'projectName'>,
  opts?: { event?: HookEvent; hubDir?: string },
): ResolvedPlanHookView[] {
  const project = findProjectByRef(projects, { id: planRow.projectId, name: planRow.projectName })
  const planHooks = listPlanHooks(db, planRow.id)
  const overrides = new Map<string, PlanHookEntry>()
  const customs: PlanHookEntry[] = []
  for (const ph of planHooks) {
    if (ph.kind === 'override' && ph.baseHookId) overrides.set(ph.baseHookId, ph)
    else if (ph.kind === 'custom') customs.push(ph)
  }

  const planVars = getPlanHookVars(db, planRow.id)
  const resolved: ResolvedPlanHookView[] = []

  for (const h of hooks) {
    if (!projectMatchesHook(planRow, h)) continue
    const ov = overrides.get(h.id)
    const on = ov?.on?.length ? [...ov.on] : [...h.on]
    if (opts?.event && !on.includes(opts.event)) continue
    const mergedVars = { ...(h.vars ?? {}), ...(ov?.vars ?? {}), ...planVars }
    const origin = ov?.source === 'agent' && ov.command ? 'agent' : 'user'
    const approved = origin === 'agent' ? Boolean(ov?.approved) : true
    const rawCwd = ov?.cwd ?? h.action.cwd ?? 'project'
    resolved.push({
      id: h.id,
      name: ov?.name ?? h.name,
      sourceScope: h.scope,
      overridden: Boolean(ov),
      enabled: ov?.enabled ?? h.enabled,
      on,
      priority: ov?.priority ?? h.priority,
      command: ov?.command ?? h.action.command,
      cwd: resolveHookCwd(rawCwd, project, opts?.hubDir),
      timeoutMs: ov?.timeoutMs ?? h.action.timeoutMs ?? DEFAULT_HOOK_TIMEOUT_MS,
      visibility: ov?.visibility ?? h.visibility,
      vars: mergedVars,
      origin,
      approved,
      requiresApproval: origin === 'agent' && !approved,
      ...(h.projectId ? { projectId: h.projectId } : {}),
      ...(h.project ? { project: h.project } : {}),
    })
  }

  for (const c of customs) {
    const on: HookEvent[] = c.on?.length ? [...c.on] : ['plan.completed']
    if (opts?.event && !on.includes(opts.event)) continue
    const mergedVars = { ...(c.vars ?? {}), ...planVars }
    const approved = c.source === 'agent' ? c.approved : true
    resolved.push({
      id: c.id,
      name: c.name ?? c.id,
      sourceScope: 'plan',
      overridden: false,
      enabled: c.enabled ?? true,
      on,
      priority: c.priority ?? DEFAULT_HOOK_PRIORITY,
      command: c.command ?? '',
      cwd: resolveHookCwd(c.cwd ?? 'project', project, opts?.hubDir),
      timeoutMs: c.timeoutMs ?? DEFAULT_HOOK_TIMEOUT_MS,
      visibility: c.visibility ?? 'summary',
      vars: mergedVars,
      origin: c.source,
      approved,
      requiresApproval: c.source === 'agent' && !approved,
      ...(project?.id ? { projectId: project.id } : {}),
      ...(project?.name ? { project: project.name } : {}),
    })
  }

  resolved.sort((a, b) =>
    a.priority !== b.priority ? a.priority - b.priority : a.id.localeCompare(b.id),
  )
  return resolved
}

type SharedPlanHookContext = Pick<HookContextPayload, 'plan' | 'project' | 'tickets' | 'targets'>

function buildSharedPlanHookContext(
  db: Db,
  projects: ProjectConfig[],
  planRow: PlanRecord,
): SharedPlanHookContext {
  const project = findProjectByRef(projects, { id: planRow.projectId, name: planRow.projectName })
  const { rows: stepRows } = listPlanStepsWithDeps(db, planRow.id)
  const stepKeyByTicketId = new Map<string, string>()
  for (const s of stepRows) {
    if (s.ticketId) stepKeyByTicketId.set(s.ticketId, s.stepKey)
  }
  const ticketRows = listPlanTickets(db, planRow.id)
  const titlesByKey = getStatesByKeys(
    db,
    ticketRows.map((t) => `ticket_title:${t.id}`),
  )
  const tickets = ticketRows.map((t) => {
    const title = titlesByKey.get(`ticket_title:${t.id}`)
    const stepKey = stepKeyByTicketId.get(t.id)
    const phase = t.phase ?? (t.archived ? 'archived' : t.ended ? 'ended' : 'working')
    return {
      id: t.id,
      ...(stepKey ? { stepKey } : {}),
      phase,
      ...(title ? { title } : {}),
    }
  })
  const targets = listPlanTargets(db, planRow.id).map((t) => ({
    key: t.key,
    path: t.path,
    kind: t.kind,
    ...(t.note ? { note: t.note } : {}),
    ...(t.baseline ? { baseline: t.baseline } : {}),
  }))
  return {
    plan: {
      id: planRow.id,
      slug: planRow.slug,
      title: planRow.title,
      status: planStatusFromCode(planRow.status),
      initiator: planRow.initiator,
    },
    project: project
      ? {
          ...(project.id ? { id: project.id } : {}),
          name: project.name,
          kind: project.kind,
          ...(project.kind === 'local' && project.path
            ? { dir: resolve(expandHome(project.path)) }
            : {}),
        }
      : null,
    tickets,
    targets,
  }
}

function buildPlanHookContext(
  shared: SharedPlanHookContext,
  hook: ResolvedPlanHookView,
  runId: string,
  event: HookEvent,
  triggeredAt: number,
  triggeredBy: string,
): HookContextPayload {
  return {
    hookId: hook.id,
    hookName: hook.name,
    runId,
    event,
    triggeredAt,
    triggeredBy,
    plan: shared.plan,
    project: shared.project,
    tickets: shared.tickets,
    targets: shared.targets,
    vars: { ...hook.vars },
  }
}

export function enqueuePlanHooksInTx(
  c: HooksCtx,
  planRow: PlanRecord,
  event: HookEvent,
  opts: {
    by: string
    skipHookIds?: string[]
    approvedPlanHookIds?: string[]
    allowApprove?: boolean
  },
): { enqueuedRunIds: string[]; skippedRunIds: string[] } {
  const now = c.now()
  const approvedIds = (opts.approvedPlanHookIds ?? []).map((s) => s.trim()).filter(Boolean)
  if (opts.allowApprove === true && approvedIds.length > 0) {
    approvePlanHooksInTx(c.db, planRow.id, approvedIds, now)
  }
  const skipSet = new Set((opts.skipHookIds ?? []).map((s) => s.trim()).filter(Boolean))
  const effective = resolveEffectivePlanHooks(c.db, c.lifecycleHooks ?? [], c.projects, planRow, {
    event,
    hubDir: c.hubDir,
  })
  const enqueuedRunIds: string[] = []
  const skippedRunIds: string[] = []
  let sharedContext: SharedPlanHookContext | undefined

  for (const h of effective) {
    if (!h.enabled || !h.command.trim()) continue
    const runId = `hr_${randomUUID().slice(0, 12)}`
    sharedContext ??= buildSharedPlanHookContext(c.db, c.projects, planRow)
    const context = buildPlanHookContext(sharedContext, h, runId, event, now, opts.by)
    const shouldSkip = skipSet.has(h.id) || h.requiresApproval
    if (shouldSkip) {
      const reason = h.requiresApproval ? 'unapproved_agent_hook' : 'skipped_by_user'
      insertHookRun(c.db, {
        id: runId,
        hookId: h.id,
        hookName: h.name,
        sourceScope: h.sourceScope,
        event,
        entityType: 'plan',
        entityId: String(planRow.id),
        planId: planRow.id,
        planSlug: planRow.slug,
        projectId: h.projectId ?? planRow.projectId ?? null,
        projectName: h.project ?? planRow.projectName ?? null,
        command: h.command,
        cwd: h.cwd,
        timeoutMs: h.timeoutMs,
        visibility: h.visibility,
        status: 'skipped',
        summary: reason,
        context,
        triggeredBy: opts.by,
        createdAt: now,
        finishedAt: now,
      })
      journal(
        c,
        'hook.skipped',
        {},
        { runId, hookId: h.id, event, planId: planRow.id, reason, by: opts.by },
      )
      skippedRunIds.push(runId)
      continue
    }

    insertHookRun(c.db, {
      id: runId,
      hookId: h.id,
      hookName: h.name,
      sourceScope: h.sourceScope,
      event,
      entityType: 'plan',
      entityId: String(planRow.id),
      planId: planRow.id,
      planSlug: planRow.slug,
      projectId: h.projectId ?? planRow.projectId ?? null,
      projectName: h.project ?? planRow.projectName ?? null,
      command: h.command,
      cwd: h.cwd,
      timeoutMs: h.timeoutMs,
      visibility: h.visibility,
      status: 'pending',
      context,
      triggeredBy: opts.by,
      createdAt: now,
    })
    insertEffect(c.db, 'hook', { runId, cwd: normalizeHookCwd(h.cwd) }, now, EFFECT_PRIORITY.normal)
    journal(
      c,
      'hook.triggered',
      {},
      { runId, hookId: h.id, event, planId: planRow.id, scope: h.sourceScope, by: opts.by },
    )
    enqueuedRunIds.push(runId)
  }

  if (enqueuedRunIds.length > 0 || skippedRunIds.length > 0) {
    c.notifyChange?.({ kind: 'hook_run', planId: planRow.id })
  }
  return { enqueuedRunIds, skippedRunIds }
}

function appendHookReceipt(
  c: HooksCtx,
  run: { id: string; hookName: string; planId?: number; visibility: HookVisibility },
  outcome: {
    status: 'succeeded' | 'failed' | 'timed_out'
    exitCode?: number
    durationMs: number
    summary?: string
    error?: string
  },
): void {
  if (typeof run.planId !== 'number') return
  const secs = `${(outcome.durationMs / 1000).toFixed(1)}s`
  if (outcome.status === 'succeeded') {
    if (run.visibility !== 'summary') return
    appendConversation(
      c.db,
      c.now,
      {
        speaker: 'router',
        author: 'hooks',
        planId: run.planId,
        to: planConversationScope(run.planId),
        origin: 'system',
        status: 'ready',
        text: `✓ Hook「${run.hookName}」已执行完成（${secs}）`,
      },
      c.notifyChange,
    )
    return
  }
  const detail = outcome.summary
    ? truncateHeadTail(outcome.summary, { maxChars: 600, pointer: '请在 Hooks 面板查看完整日志' })
        .text
    : ''
  const headline =
    outcome.status === 'timed_out'
      ? `⚠ Hook「${run.hookName}」执行超时（${secs}）：${outcome.error ?? 'timed out'}`
      : `⚠ Hook「${run.hookName}」执行失败（${outcome.exitCode !== undefined ? `exit ${outcome.exitCode}` : (outcome.error ?? 'failed')}，${secs}）`
  appendConversation(
    c.db,
    c.now,
    {
      speaker: 'router',
      author: 'hooks',
      planId: run.planId,
      to: planConversationScope(run.planId),
      origin: 'system',
      status: 'failed',
      text: detail ? `${headline}\n\n\`\`\`text\n${detail}\n\`\`\`` : headline,
    },
    c.notifyChange,
  )
}

export async function executeHookEffect(
  c: HooksCtx,
  payload: { runId?: string; cwd?: string },
): Promise<void> {
  const runId = typeof payload?.runId === 'string' ? payload.runId.trim() : ''
  if (!runId) return
  const initial = getHookRunById(c.db, runId)
  if (!initial || initial.status !== 'pending') return

  await runSerializedForCwd(initial.cwd, async () => {
    const rec = getHookRunById(c.db, runId)
    if (!rec || rec.status !== 'pending') return
    const startedAt = c.now()
    if (!c.hookRunner) {
      const error = 'hook runner is not configured on this hub'
      tx(c.db, () => {
        finishHookRun(c.db, runId, {
          status: 'failed',
          durationMs: 0,
          error,
          finishedAt: startedAt,
        })
        journal(c, 'hook.failed', {}, { runId, hookId: rec.hookId, planId: rec.planId, error })
        appendHookReceipt(c, rec, { status: 'failed', durationMs: 0, error })
      })
      c.notifyChange?.({
        kind: 'hook_run',
        hookRunId: runId,
        ...(rec.planId ? { planId: rec.planId } : {}),
      })
      if (rec.planId) c.notifyChange?.({ kind: 'plan', planId: rec.planId })
      return
    }

    const claimed = tx(c.db, () => markHookRunRunning(c.db, runId, startedAt))
    if (!claimed) return
    c.notifyChange?.({
      kind: 'hook_run',
      hookRunId: runId,
      ...(rec.planId ? { planId: rec.planId } : {}),
    })

    const context: HookContextPayload = rec.context ?? {
      hookId: rec.hookId,
      hookName: rec.hookName,
      runId: rec.id,
      event: rec.event,
      triggeredAt: rec.createdAt,
      triggeredBy: rec.triggeredBy,
      plan: {
        id: rec.planId ?? 0,
        slug: rec.planSlug ?? '',
        title: '',
        status: '',
        initiator: rec.triggeredBy,
      },
      project: rec.project
        ? { ...(rec.projectId ? { id: rec.projectId } : {}), name: rec.project, kind: 'local' }
        : null,
      tickets: [],
      targets: [],
      vars: {},
    }

    const result = await c.hookRunner.run({
      runId: rec.id,
      hookId: rec.hookId,
      event: rec.event,
      command: rec.command,
      cwd: rec.cwd,
      timeoutMs: rec.timeoutMs,
      context,
    })
    const finishedAt = c.now()
    const journalKind =
      result.status === 'succeeded'
        ? 'hook.succeeded'
        : result.status === 'timed_out'
          ? 'hook.timed_out'
          : 'hook.failed'

    tx(c.db, () => {
      finishHookRun(c.db, runId, {
        status: result.status,
        exitCode: result.exitCode,
        durationMs: result.durationMs,
        summary: result.summary,
        error: result.error,
        logPath: result.logPath,
        contextPath: result.contextPath,
        finishedAt,
      })
      journal(
        c,
        journalKind,
        {},
        {
          runId,
          hookId: rec.hookId,
          event: rec.event,
          ...(rec.planId !== undefined ? { planId: rec.planId } : {}),
          ...(result.exitCode !== undefined ? { exitCode: result.exitCode } : {}),
          durationMs: result.durationMs,
          ...(result.error ? { error: result.error } : {}),
        },
      )
      appendHookReceipt(c, rec, result)
    })

    c.notifyChange?.({
      kind: 'hook_run',
      hookRunId: runId,
      ...(rec.planId ? { planId: rec.planId } : {}),
    })
    if (rec.planId) c.notifyChange?.({ kind: 'plan', planId: rec.planId })
  })
}

export interface TestHookInput {
  id?: string
  hook?: HookConfig
  event?: HookEvent
}

export async function testHook(
  c: HooksCtx,
  input: TestHookInput,
  by: string,
): Promise<{ ok: true; result: HookTestResult } | { ok: false; status: number; error: string }> {
  if (!c.hookRunner) {
    return { ok: false, status: 501, error: 'hook runner is not configured on this hub' }
  }
  if (input.event !== undefined && !isHookEvent(input.event)) {
    return { ok: false, status: 400, error: `invalid hook event "${String(input.event)}"` }
  }

  let resolvedHook: HookConfig
  if (input.hook) {
    const candidate: HookConfig = {
      ...input.hook,
      id: input.hook.id?.trim() || input.id?.trim() || 'dry-run-hook',
      name: input.hook.name?.trim() || input.hook.id?.trim() || 'Dry-run Hook',
      on: input.hook.on?.length ? input.hook.on : [input.event ?? 'plan.completed'],
    }
    try {
      const [validated] = validateHooks([candidate], c.projects, 'hooks/test')
      resolvedHook = validated!
    } catch (e) {
      return { ok: false, status: 400, error: e instanceof Error ? e.message : String(e) }
    }
  } else {
    const id = input.id?.trim()
    if (!id) {
      return { ok: false, status: 400, error: 'id or hook config is required' }
    }
    const found = (c.lifecycleHooks ?? []).find((h) => h.id === id)
    if (!found) {
      return { ok: false, status: 404, error: `no such hook ${id}` }
    }
    resolvedHook = found
  }

  const event: HookEvent = input.event ?? resolvedHook.on[0] ?? 'plan.completed'
  const project =
    resolvedHook.scope === 'project'
      ? findProjectByRef(c.projects, { id: resolvedHook.projectId, name: resolvedHook.project })
      : undefined
  if (resolvedHook.scope === 'project' && !project) {
    return {
      ok: false,
      status: 400,
      error: `project-scoped hook "${resolvedHook.id}" references unknown project "${resolvedHook.project ?? resolvedHook.projectId ?? ''}"`,
    }
  }
  const cwd = resolveHookCwd(resolvedHook.action.cwd, project, c.hubDir)
  const rawTimeout = resolvedHook.action.timeoutMs ?? DEFAULT_HOOK_TIMEOUT_MS
  const timeoutMs = Math.min(
    MAX_HOOK_DRY_RUN_TIMEOUT_MS,
    Math.max(MIN_HOOK_TIMEOUT_MS, Math.floor(rawTimeout)),
  )
  const runId = `dryrun_${randomUUID().slice(0, 12)}`
  const now = c.now()
  const context: HookContextPayload = {
    hookId: resolvedHook.id,
    hookName: resolvedHook.name,
    runId,
    event,
    triggeredAt: now,
    triggeredBy: by,
    plan: {
      id: 0,
      slug: 'dry-run-sample',
      title: 'Dry-run sample plan',
      status: event === 'plan.cancelled' ? 'cancelled' : 'completed',
      initiator: by,
    },
    project: project
      ? {
          ...(project.id ? { id: project.id } : {}),
          name: project.name,
          kind: project.kind,
          ...(project.kind === 'local' && project.path
            ? { dir: resolve(expandHome(project.path)) }
            : {}),
        }
      : null,
    tickets: [],
    targets: [],
    vars: { ...(resolvedHook.vars ?? {}) },
  }

  let execResult: Awaited<ReturnType<HookRunnerPort['run']>> | undefined
  const expectedContextPath = c.hubDir ? join(c.hubDir, '.hooks', `${runId}.context.json`) : ''
  try {
    execResult = await runSerializedForCwd(cwd, () =>
      c.hookRunner!.run({
        runId,
        hookId: resolvedHook.id,
        event,
        command: resolvedHook.action.command,
        cwd,
        timeoutMs,
        context,
        dryRun: true,
      }),
    )
  } catch (e) {
    return {
      ok: false,
      status: 500,
      error: e instanceof Error ? e.message : String(e),
    }
  } finally {
    const pathsToRemove = new Set<string>()
    if (execResult?.contextPath) pathsToRemove.add(execResult.contextPath)
    else if (expectedContextPath) pathsToRemove.add(expectedContextPath)
    if (execResult?.logPath) pathsToRemove.add(execResult.logPath)
    if (pathsToRemove.size > 0) {
      await Promise.all([...pathsToRemove].map((p) => unlink(p).catch(() => undefined)))
    }
  }

  const timedOut = Boolean(execResult.timedOut || execResult.status === 'timed_out')
  return {
    ok: true,
    result: {
      ok: execResult.status === 'succeeded',
      hookId: resolvedHook.id,
      hookName: resolvedHook.name,
      event,
      cwd,
      status: execResult.status,
      ...(execResult.exitCode !== undefined ? { exitCode: execResult.exitCode } : {}),
      durationMs: execResult.durationMs,
      timedOut,
      stdout: execResult.stdout ?? '',
      stderr: execResult.stderr ?? '',
      ...(execResult.summary ? { summary: execResult.summary } : {}),
      ...(execResult.error ? { error: execResult.error } : {}),
    },
  }
}

export function retryHookRun(
  c: HooksCtx,
  runId: string,
  by: { login: string; admin: boolean },
): { ok: true; run: HookRunView } | { ok: false; status: number; error: string } {
  const res = tx(
    c.db,
    ():
      | { ok: true; newId: string; planId?: number }
      | { ok: false; status: number; error: string } => {
      const orig = getHookRunById(c.db, runId)
      if (!orig) return { ok: false, status: 404, error: `no such hook run ${runId}` }
      if (!by.admin) {
        const plan = typeof orig.planId === 'number' ? getPlanById(c.db, orig.planId) : undefined
        if (!plan || plan.initiator !== by.login) {
          return {
            ok: false,
            status: 403,
            error: 'only an admin or the plan initiator can retry this hook run',
          }
        }
        if (orig.status === 'skipped' && orig.summary === 'unapproved_agent_hook') {
          return {
            ok: false,
            status: 403,
            error: 'only an admin can retry an unapproved hook run',
          }
        }
      }
      if (orig.status === 'pending' || orig.status === 'running') {
        return { ok: false, status: 409, error: `hook run ${runId} is still ${orig.status}` }
      }
      const now = c.now()
      const newId = `hr_${randomUUID().slice(0, 12)}`
      const nextCtx = orig.context
        ? { ...orig.context, runId: newId, triggeredAt: now, triggeredBy: by.login }
        : undefined
      insertHookRun(c.db, {
        id: newId,
        hookId: orig.hookId,
        hookName: orig.hookName,
        sourceScope: orig.sourceScope,
        event: orig.event,
        entityType: orig.entityType,
        entityId: orig.entityId,
        planId: orig.planId ?? null,
        planSlug: orig.planSlug ?? null,
        projectId: orig.projectId ?? null,
        projectName: orig.project ?? null,
        command: orig.command,
        cwd: orig.cwd,
        timeoutMs: orig.timeoutMs,
        visibility: orig.visibility,
        status: 'pending',
        context: nextCtx,
        triggeredBy: by.login,
        retryOfRunId: orig.id,
        createdAt: now,
      })
      insertEffect(
        c.db,
        'hook',
        { runId: newId, cwd: normalizeHookCwd(orig.cwd) },
        now,
        EFFECT_PRIORITY.normal,
      )
      journal(
        c,
        'hook.retried',
        {},
        {
          runId: newId,
          retryOfRunId: orig.id,
          hookId: orig.hookId,
          planId: orig.planId,
          by: by.login,
        },
      )
      c.notifyChange?.({
        kind: 'hook_run',
        hookRunId: newId,
        ...(orig.planId ? { planId: orig.planId } : {}),
      })
      if (orig.planId) c.notifyChange?.({ kind: 'plan', planId: orig.planId })
      return { ok: true, newId, planId: orig.planId }
    },
  )
  if (!res.ok) return res
  const created = getHookRunById(c.db, res.newId)!
  return { ok: true, run: stripHookRunRecord(created) }
}

export function listPlanHookRuns(
  c: Pick<HooksCtx, 'db'>,
  planId: number,
  limit = 50,
): HookRunView[] {
  return listHookRuns(c.db, { planId, limit })
}

export interface SavePlanHookInput {
  id: string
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
  source?: 'user' | 'agent'
  approved?: boolean
}

export function savePlanHook(
  c: HooksCtx,
  planId: number,
  input: SavePlanHookInput,
  by: string,
):
  | { ok: true; entry: PlanHookEntry; hooks: ResolvedPlanHookView[] }
  | { ok: false; status: number; error: string } {
  const planRow = getPlanById(c.db, planId)
  if (!planRow) return { ok: false, status: 404, error: `no such plan ${planId}` }
  const id = String(input.id ?? '').trim()
  if (!id || !HOOK_ID_RE.test(id)) {
    return { ok: false, status: 400, error: `invalid hook id "${id}"` }
  }
  const kind = input.kind
  if (kind !== 'override' && kind !== 'custom') {
    return { ok: false, status: 400, error: 'kind must be override or custom' }
  }
  const existing = getPlanHook(c.db, planId, id)
  const prev = existing && existing.kind === kind ? existing : undefined
  const baseHookId =
    kind === 'override' ? String(input.baseHookId ?? prev?.baseHookId ?? id).trim() : undefined
  if (kind === 'override' && !baseHookId) {
    return { ok: false, status: 400, error: 'override requires baseHookId' }
  }
  let on: HookEvent[] | undefined = prev?.on
  if (input.on !== undefined) {
    if (!Array.isArray(input.on) || input.on.length === 0) {
      return { ok: false, status: 400, error: 'on must be a non-empty list of hook events' }
    }
    on = []
    for (const ev of input.on) {
      if (!isHookEvent(ev))
        return { ok: false, status: 400, error: `invalid hook event "${String(ev)}"` }
      if (!on.includes(ev)) on.push(ev)
    }
  }
  if (input.visibility !== undefined && !isHookVisibility(input.visibility)) {
    return { ok: false, status: 400, error: `invalid visibility "${String(input.visibility)}"` }
  }
  if (input.timeoutMs !== undefined) {
    if (
      typeof input.timeoutMs !== 'number' ||
      !Number.isInteger(input.timeoutMs) ||
      input.timeoutMs < MIN_HOOK_TIMEOUT_MS ||
      input.timeoutMs > MAX_HOOK_TIMEOUT_MS
    ) {
      return {
        ok: false,
        status: 400,
        error: `timeoutMs must be an integer between ${MIN_HOOK_TIMEOUT_MS} and ${MAX_HOOK_TIMEOUT_MS}`,
      }
    }
  }
  const resolvedCommand = input.command !== undefined ? input.command.trim() : prev?.command
  if (kind === 'custom' && !resolvedCommand) {
    return { ok: false, status: 400, error: 'custom plan hook requires a non-empty command' }
  }
  const resolvedName = input.name !== undefined ? input.name.trim() || undefined : prev?.name
  const resolvedEnabled = input.enabled !== undefined ? input.enabled : prev?.enabled
  const resolvedPriority = input.priority !== undefined ? input.priority : prev?.priority
  const resolvedCwd = input.cwd !== undefined ? input.cwd.trim() || undefined : prev?.cwd
  const resolvedTimeoutMs = input.timeoutMs !== undefined ? input.timeoutMs : prev?.timeoutMs
  const resolvedVisibility = input.visibility ?? prev?.visibility
  const resolvedVars = input.vars
    ? { ...(prev?.vars ?? {}), ...sanitizeHookVars(input.vars) }
    : prev?.vars
  const source: 'user' | 'agent' = input.source === 'agent' ? 'agent' : 'user'
  const approved = input.approved === true
  const now = c.now()
  const entry: PlanHookEntry = {
    id,
    planId,
    kind,
    ...(baseHookId ? { baseHookId } : {}),
    ...(resolvedName ? { name: resolvedName } : {}),
    ...(resolvedEnabled !== undefined ? { enabled: resolvedEnabled } : {}),
    ...(on?.length ? { on } : {}),
    ...(resolvedPriority !== undefined ? { priority: resolvedPriority } : {}),
    ...(resolvedCommand !== undefined ? { command: resolvedCommand } : {}),
    ...(resolvedCwd ? { cwd: resolvedCwd } : {}),
    ...(resolvedTimeoutMs !== undefined ? { timeoutMs: resolvedTimeoutMs } : {}),
    ...(resolvedVisibility ? { visibility: resolvedVisibility } : {}),
    ...(resolvedVars && Object.keys(resolvedVars).length > 0 ? { vars: resolvedVars } : {}),
    source,
    approved,
    createdAt: existing?.createdAt ?? now,
    updatedAt: now,
  }
  tx(c.db, () => {
    upsertPlanHook(c.db, entry)
    journal(c, 'plan.hook_saved', {}, { planId, hookId: id, kind, source, approved, by })
  })
  c.notifyChange?.({ kind: 'plan', planId })
  const hooks = resolveEffectivePlanHooks(c.db, c.lifecycleHooks ?? [], c.projects, planRow, {
    hubDir: c.hubDir,
  })
  return { ok: true, entry, hooks }
}

export function deletePlanHook(
  c: HooksCtx,
  planId: number,
  hookId: string,
  by: string,
):
  | { ok: true; deleted: boolean; hooks: ResolvedPlanHookView[] }
  | { ok: false; status: number; error: string } {
  const planRow = getPlanById(c.db, planId)
  if (!planRow) return { ok: false, status: 404, error: `no such plan ${planId}` }
  const deleted = tx(c.db, () => {
    const removed = deletePlanHookRow(c.db, planId, hookId.trim())
    if (removed) journal(c, 'plan.hook_deleted', {}, { planId, hookId: hookId.trim(), by })
    return removed
  })
  c.notifyChange?.({ kind: 'plan', planId })
  const hooks = resolveEffectivePlanHooks(c.db, c.lifecycleHooks ?? [], c.projects, planRow, {
    hubDir: c.hubDir,
  })
  return { ok: true, deleted, hooks }
}

export function registerPlanTarget(
  c: HooksCtx,
  planId: number,
  input: {
    key: string
    path: string
    kind?: PlanTargetKind
    note?: string
    baseline?: PlanTargetBaseline
  },
  by: string,
):
  | { ok: true; target: PlanTargetRecord; targets: PlanTargetRecord[] }
  | { ok: false; status: number; error: string } {
  const planRow = getPlanById(c.db, planId)
  if (!planRow) return { ok: false, status: 404, error: `no such plan ${planId}` }
  const key = String(input.key ?? '').trim()
  if (!key || !HOOK_ID_RE.test(key)) {
    return {
      ok: false,
      status: 400,
      error: `invalid target key "${key}" (must match ${HOOK_ID_RE})`,
    }
  }
  const path = String(input.path ?? '').trim()
  if (!path) {
    return { ok: false, status: 400, error: 'target path is required' }
  }
  const kind: PlanTargetKind = input.kind ?? 'workspace'
  if (!isPlanTargetKind(kind)) {
    return { ok: false, status: 400, error: `invalid target kind "${String(kind)}"` }
  }
  const note = input.note?.trim() ? input.note.trim().slice(0, 500) : undefined
  const target = tx(c.db, () => {
    const saved = upsertPlanTarget(c.db, {
      planId,
      key,
      path: expandHome(path),
      kind,
      note,
      baseline: input.baseline,
      createdBy: by,
      now: c.now(),
    })
    journal(c, 'plan.target_registered', {}, { planId, key, kind, by })
    return saved
  })
  c.notifyChange?.({ kind: 'plan', planId })
  return { ok: true, target, targets: listPlanTargets(c.db, planId) }
}

export function removePlanTarget(
  c: HooksCtx,
  planId: number,
  key: string,
  by: string,
):
  | { ok: true; removed: boolean; targets: PlanTargetRecord[] }
  | { ok: false; status: number; error: string } {
  const planRow = getPlanById(c.db, planId)
  if (!planRow) return { ok: false, status: 404, error: `no such plan ${planId}` }
  const cleanKey = key.trim()
  const removed = tx(c.db, () => {
    const ok = deletePlanTargetRow(c.db, planId, cleanKey)
    if (ok) journal(c, 'plan.target_removed', {}, { planId, key: cleanKey, by })
    return ok
  })
  c.notifyChange?.({ kind: 'plan', planId })
  return { ok: true, removed, targets: listPlanTargets(c.db, planId) }
}

export function setPlanHookContextVars(
  c: HooksCtx,
  planId: number,
  vars: Record<string, string>,
  opts: { merge?: boolean; by: string },
): { ok: true; vars: Record<string, string> } | { ok: false; status: number; error: string } {
  const planRow = getPlanById(c.db, planId)
  if (!planRow) return { ok: false, status: 404, error: `no such plan ${planId}` }
  const cleaned = sanitizeHookVars(vars)
  const merged = tx(c.db, () => {
    const next = opts.merge === false ? cleaned : { ...getPlanHookVars(c.db, planId), ...cleaned }
    setPlanHookVarsRow(c.db, planId, next, c.now())
    journal(c, 'plan.hook_context_updated', {}, { planId, keys: Object.keys(cleaned), by: opts.by })
    return next
  })
  c.notifyChange?.({ kind: 'plan', planId })
  return { ok: true, vars: merged }
}

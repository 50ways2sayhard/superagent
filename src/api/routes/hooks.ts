// Lifecycle Hooks, Hook Run history/logs/retry, and Plan-level Hook/Target routes.
import {
  DEFAULT_HOOK_PRIORITY,
  DEFAULT_HOOK_TIMEOUT_MS,
  HOOK_RUN_STATUSES,
  isHookEvent,
  sanitizeHookVars,
  type HookConfig,
  type HookEvent,
  type HookRunStatus,
  type HookScope,
  type HookVisibility,
  type PlanTargetKind,
} from '../../protocol/hooks.ts'
import { fail, requireNonEmpty, type RouteDef } from './types.ts'

function parseHookConfigInput(raw: any): HookConfig {
  const actionObj = raw?.action && typeof raw.action === 'object' ? raw.action : raw
  const timeoutRaw = actionObj?.timeoutMs ?? actionObj?.timeout_ms
  const rawProjectId = raw?.projectId ?? raw?.project_id
  const scope = (typeof raw?.scope === 'string' ? raw.scope.trim() : 'project') as HookScope
  const on = Array.isArray(raw?.on)
    ? raw.on.map((e: unknown) => String(e).trim()).filter(Boolean)
    : []
  const vars = raw?.vars ? sanitizeHookVars(raw.vars) : undefined
  return {
    id: typeof raw?.id === 'string' ? raw.id.trim() : '',
    name: typeof raw?.name === 'string' ? raw.name.trim() : '',
    enabled: raw?.enabled === undefined ? true : Boolean(raw.enabled),
    scope,
    ...(typeof rawProjectId === 'string' && rawProjectId.trim()
      ? { projectId: rawProjectId.trim() }
      : {}),
    ...(typeof raw?.project === 'string' && raw.project.trim()
      ? { project: raw.project.trim() }
      : {}),
    on: on as HookEvent[],
    priority:
      typeof raw?.priority === 'number' && Number.isFinite(raw.priority)
        ? Math.floor(raw.priority)
        : DEFAULT_HOOK_PRIORITY,
    action: {
      type: 'command',
      command: typeof actionObj?.command === 'string' ? actionObj.command.trim() : '',
      cwd:
        typeof actionObj?.cwd === 'string' && actionObj.cwd.trim()
          ? actionObj.cwd.trim()
          : 'project',
      timeoutMs:
        typeof timeoutRaw === 'number' && Number.isFinite(timeoutRaw)
          ? Math.floor(timeoutRaw)
          : DEFAULT_HOOK_TIMEOUT_MS,
    },
    visibility: (typeof raw?.visibility === 'string'
      ? raw.visibility.trim()
      : 'summary') as HookVisibility,
    ...(vars && Object.keys(vars).length > 0 ? { vars } : {}),
  }
}

export const hooksRoutes: Record<string, RouteDef> = {
  hooks: {
    run: async (d, user, b) => {
      if (!d.listHooks) return fail(501, 'hooks are not enabled on this hub')
      const projectId = requireNonEmpty(b?.projectId)
      const project = requireNonEmpty(b?.project)
      return {
        hooks: d.listHooks({
          ...(projectId ? { projectId } : {}),
          ...(project ? { project } : {}),
          by: user,
        }),
        configurable: Boolean(d.hooksConfigurable),
      }
    },
  },
  'hooks/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.saveHook) return fail(501, 'hook editing is not enabled on this hub')
      if (!b?.hook || typeof b.hook !== 'object') return fail(400, 'hook object is required')
      try {
        const parsed = parseHookConfigInput(b.hook)
        const renameFrom = requireNonEmpty(b?.renameFrom)
        const hooks = d.saveHook(user.login, parsed, renameFrom ? { renameFrom } : undefined)
        return { hooks, configurable: true }
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'hooks/delete': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.deleteHook) return fail(501, 'hook editing is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      if (!id) return fail(400, 'id is required')
      try {
        const hooks = d.deleteHook(user.login, id)
        return { hooks, configurable: true }
      } catch (e) {
        const status = (e as { status?: number })?.status
        return fail(status === 404 ? 404 : 400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'hooks/runs': {
    run: async (d, user, b) => {
      if (!d.listHookRuns) return fail(501, 'hooks are not enabled on this hub')
      const rawPlanId = b?.planId
      let planId: number | undefined
      if (rawPlanId !== undefined && rawPlanId !== null && String(rawPlanId).trim() !== '') {
        const n = Number(rawPlanId)
        if (!Number.isInteger(n) || n <= 0) return fail(400, 'invalid planId')
        planId = n
      }
      const hookId = requireNonEmpty(b?.hookId)
      const projectId = requireNonEmpty(b?.projectId)
      const rawStatus = requireNonEmpty(b?.status)
      if (rawStatus && !(HOOK_RUN_STATUSES as readonly string[]).includes(rawStatus)) {
        return fail(400, `unknown hook run status "${rawStatus}"`)
      }
      const rawLimit = b?.limit
      const limit =
        rawLimit !== undefined && rawLimit !== null && String(rawLimit).trim() !== ''
          ? Math.min(200, Math.max(1, Number(rawLimit) || 50))
          : 50
      return {
        runs: d.listHookRuns({
          ...(planId !== undefined ? { planId } : {}),
          ...(hookId ? { hookId } : {}),
          ...(projectId ? { projectId } : {}),
          ...(rawStatus ? { status: rawStatus as HookRunStatus } : {}),
          by: user,
          limit,
        }),
      }
    },
  },
  'hooks/run-log': {
    run: async (d, user, b) => {
      if (!d.readHookRunLog) return fail(501, 'hooks are not enabled on this hub')
      const runId = requireNonEmpty(b?.runId ?? b?.id)
      if (!runId) return fail(400, 'runId is required')
      const rawTail = b?.tailBytes
      const tailBytes =
        rawTail !== undefined && rawTail !== null && String(rawTail).trim() !== ''
          ? Number(rawTail)
          : undefined
      const res = await d.readHookRunLog(runId, {
        ...(tailBytes && Number.isFinite(tailBytes) ? { tailBytes } : {}),
        by: user,
      })
      return res.ok
        ? {
            runId: res.runId,
            ...(user.admin && user.scope !== 'readonly_debug' && res.logPath !== undefined
              ? { logPath: res.logPath }
              : {}),
            content: res.content,
            truncated: res.truncated,
          }
        : fail(res.status, res.error)
    },
  },
  'hooks/retry': {
    run: async (d, user, b) => {
      if (!d.retryHookRun) return fail(501, 'hooks are not enabled on this hub')
      const runId = requireNonEmpty(b?.runId ?? b?.id)
      if (!runId) return fail(400, 'runId is required')
      const res = d.retryHookRun(runId, user)
      return res.ok ? { run: res.run } : fail(res.status, res.error)
    },
  },
  'hooks/test': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.testHook) return fail(501, 'hook testing is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      if (b?.event !== undefined && b?.event !== null && typeof b.event !== 'string') {
        return fail(400, 'event must be a string')
      }
      const rawEvent = requireNonEmpty(b?.event)
      if (rawEvent && !isHookEvent(rawEvent)) {
        return fail(400, `invalid hook event "${rawEvent}"`)
      }
      if (b?.hook !== undefined && b?.hook !== null) {
        if (typeof b.hook !== 'object' || Array.isArray(b.hook)) {
          return fail(400, 'hook must be a plain object')
        }
      }
      const hook = b?.hook && typeof b.hook === 'object' ? parseHookConfigInput(b.hook) : undefined
      if (!id && !hook) return fail(400, 'id or hook config is required')
      const res = await d.testHook(
        {
          ...(id ? { id } : {}),
          ...(hook ? { hook } : {}),
          ...(rawEvent ? { event: rawEvent as HookEvent } : {}),
        },
        user,
      )
      return res.ok ? { result: res.result } : fail(res.status, res.error)
    },
  },
  'plans/hooks/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.savePlanHook) return fail(501, 'hooks are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const hookObj = b?.hook && typeof b.hook === 'object' ? b.hook : b
      const hookId = requireNonEmpty(hookObj?.hookId ?? hookObj?.id)
      if (!hookId) return fail(400, 'hookId is required')
      const kind = hookObj?.kind === 'custom' ? 'custom' : 'override'
      const on = Array.isArray(hookObj?.on)
        ? hookObj.on.map((e: unknown) => String(e).trim()).filter(Boolean)
        : undefined
      const res = d.savePlanHook(
        typeof ref === 'number' ? ref : String(ref),
        {
          id: hookId,
          kind,
          ...(typeof hookObj?.baseHookId === 'string' && hookObj.baseHookId.trim()
            ? { baseHookId: hookObj.baseHookId.trim() }
            : {}),
          ...(typeof hookObj?.name === 'string' ? { name: hookObj.name } : {}),
          ...(typeof hookObj?.enabled === 'boolean' ? { enabled: hookObj.enabled } : {}),
          ...(on?.length ? { on: on as HookEvent[] } : {}),
          ...(typeof hookObj?.priority === 'number' && Number.isInteger(hookObj.priority)
            ? { priority: hookObj.priority }
            : {}),
          ...(typeof hookObj?.command === 'string' ? { command: hookObj.command } : {}),
          ...(typeof hookObj?.cwd === 'string' ? { cwd: hookObj.cwd } : {}),
          ...(typeof hookObj?.timeoutMs === 'number' && Number.isInteger(hookObj.timeoutMs)
            ? { timeoutMs: hookObj.timeoutMs }
            : {}),
          ...(typeof hookObj?.visibility === 'string'
            ? { visibility: hookObj.visibility as HookVisibility }
            : {}),
          ...(hookObj?.vars && typeof hookObj.vars === 'object'
            ? { vars: sanitizeHookVars(hookObj.vars) }
            : {}),
        },
        user,
      )
      return res.ok ? { entry: res.entry, hooks: res.hooks } : fail(res.status, res.error)
    },
  },
  'plans/hooks/delete': {
    run: async (d, user, b) => {
      if (!d.deletePlanHook) return fail(501, 'hooks are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const hookId = requireNonEmpty(b?.hookId)
      if (!hookId) return fail(400, 'hookId is required')
      const res = d.deletePlanHook(typeof ref === 'number' ? ref : String(ref), hookId, user)
      return res.ok ? { deleted: res.deleted, hooks: res.hooks } : fail(res.status, res.error)
    },
  },
  'plans/targets/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.registerPlanTarget) return fail(501, 'hooks are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const targetObj = b?.target && typeof b.target === 'object' ? b.target : b
      const key = requireNonEmpty(targetObj?.key)
      const path = requireNonEmpty(targetObj?.path)
      if (!key) return fail(400, 'key is required')
      if (!path) return fail(400, 'path is required')
      const res = d.registerPlanTarget(
        typeof ref === 'number' ? ref : String(ref),
        {
          key,
          path,
          ...(typeof targetObj?.kind === 'string'
            ? { kind: targetObj.kind as PlanTargetKind }
            : {}),
          ...(typeof targetObj?.note === 'string' ? { note: targetObj.note } : {}),
        },
        user,
      )
      return res.ok ? { target: res.target, targets: res.targets } : fail(res.status, res.error)
    },
  },
  'plans/targets/delete': {
    run: async (d, user, b) => {
      if (!d.removePlanTarget) return fail(501, 'hooks are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const key = requireNonEmpty(b?.key)
      if (!key) return fail(400, 'key is required')
      const res = d.removePlanTarget(typeof ref === 'number' ? ref : String(ref), key, user)
      return res.ok ? { removed: res.removed, targets: res.targets } : fail(res.status, res.error)
    },
  },
}

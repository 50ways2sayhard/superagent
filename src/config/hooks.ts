// hooks.yaml configuration schema, validation, and YAML load/save.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { parse, stringify } from 'yaml'
import {
  DEFAULT_HOOK_PRIORITY,
  DEFAULT_HOOK_TIMEOUT_MS,
  HOOK_EVENTS,
  HOOK_SCOPES,
  HOOK_VISIBILITIES,
  isHookEvent,
  isHookScope,
  isHookVisibility,
  MAX_HOOK_TIMEOUT_MS,
  MIN_HOOK_TIMEOUT_MS,
  sanitizeHookVars,
  type HookConfig,
  type HookEvent,
  type HookScope,
  type HookVisibility,
} from '../protocol/hooks.ts'
import type { ProjectConfig } from './defaults.ts'
import { expandHome } from './path.ts'
import { findProjectByRef } from './projects.ts'

const HOOK_ID_RE = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$/

function parseHookEntry(raw: unknown, index: number, source: string): HookConfig {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error(`${source}: hooks[${index}] must be an object`)
  }
  const obj = raw as Record<string, unknown>
  const id = typeof obj.id === 'string' ? obj.id.trim() : ''
  if (!id || !HOOK_ID_RE.test(id)) {
    throw new Error(`${source}: hooks[${index}].id "${id}" must match ${HOOK_ID_RE}`)
  }
  const name = typeof obj.name === 'string' ? obj.name.trim() : ''
  if (!name) {
    throw new Error(`${source}: hook ${id} needs a non-empty name`)
  }
  const enabled = obj.enabled === undefined ? true : Boolean(obj.enabled)
  const rawScope = obj.scope === undefined ? 'project' : obj.scope
  if (!isHookScope(rawScope)) {
    throw new Error(`${source}: hook ${id}: scope must be one of ${HOOK_SCOPES.join(', ')}`)
  }
  const scope: HookScope = rawScope
  const rawProjectId = obj.project_id ?? obj.projectId
  const rawProject = obj.project
  const projectId =
    typeof rawProjectId === 'string' && rawProjectId.trim() ? rawProjectId.trim() : undefined
  const project =
    typeof rawProject === 'string' && rawProject.trim() ? rawProject.trim() : undefined

  if (!Array.isArray(obj.on) || obj.on.length === 0) {
    throw new Error(
      `${source}: hook ${id}: "on" must be a non-empty list of events (${HOOK_EVENTS.join(', ')})`,
    )
  }
  const on: HookEvent[] = []
  for (const ev of obj.on) {
    if (!isHookEvent(ev)) {
      throw new Error(
        `${source}: hook ${id}: invalid event "${String(ev)}" (valid: ${HOOK_EVENTS.join(', ')})`,
      )
    }
    if (!on.includes(ev)) on.push(ev)
  }

  const rawPriority = obj.priority
  let priority = DEFAULT_HOOK_PRIORITY
  if (rawPriority !== undefined) {
    if (typeof rawPriority !== 'number' || !Number.isInteger(rawPriority)) {
      throw new Error(`${source}: hook ${id}: priority must be an integer`)
    }
    priority = rawPriority
  }

  const rawAction = obj.action
  if (!rawAction || typeof rawAction !== 'object' || Array.isArray(rawAction)) {
    throw new Error(`${source}: hook ${id}: action must be an object`)
  }
  const actionObj = rawAction as Record<string, unknown>
  const actionType = actionObj.type ?? 'command'
  if (actionType !== 'command') {
    throw new Error(
      `${source}: hook ${id}: unsupported action.type "${String(actionType)}" (only "command" is supported)`,
    )
  }
  const command = typeof actionObj.command === 'string' ? actionObj.command.trim() : ''
  if (!command) {
    throw new Error(`${source}: hook ${id}: action.command must be a non-empty string`)
  }
  const rawCwd =
    typeof actionObj.cwd === 'string' && actionObj.cwd.trim() ? actionObj.cwd.trim() : 'project'
  const rawTimeout = actionObj.timeout_ms ?? actionObj.timeoutMs
  let timeoutMs = DEFAULT_HOOK_TIMEOUT_MS
  if (rawTimeout !== undefined) {
    if (
      typeof rawTimeout !== 'number' ||
      !Number.isFinite(rawTimeout) ||
      !Number.isInteger(rawTimeout) ||
      rawTimeout < MIN_HOOK_TIMEOUT_MS ||
      rawTimeout > MAX_HOOK_TIMEOUT_MS
    ) {
      throw new Error(
        `${source}: hook ${id}: action.timeout_ms must be an integer between ${MIN_HOOK_TIMEOUT_MS} and ${MAX_HOOK_TIMEOUT_MS}`,
      )
    }
    timeoutMs = rawTimeout
  }

  const rawVisibility = obj.visibility === undefined ? 'summary' : obj.visibility
  if (!isHookVisibility(rawVisibility)) {
    throw new Error(
      `${source}: hook ${id}: visibility must be one of ${HOOK_VISIBILITIES.join(', ')}`,
    )
  }
  const visibility: HookVisibility = rawVisibility

  const vars = sanitizeHookVars(obj.vars)
  return {
    id,
    name,
    enabled,
    scope,
    ...(scope === 'project' && projectId ? { projectId } : {}),
    ...(scope === 'project' && project ? { project } : {}),
    on,
    priority,
    action: {
      type: 'command',
      command,
      cwd: rawCwd,
      timeoutMs,
    },
    visibility,
    ...(Object.keys(vars).length > 0 ? { vars } : {}),
  }
}

export function validateHooks(
  rawHooks: HookConfig[],
  projects?: ProjectConfig[],
  source = 'hooks',
): HookConfig[] {
  if (!Array.isArray(rawHooks)) throw new Error(`${source}: hooks must be a list`)
  const seen = new Set<string>()
  return rawHooks.map((raw, idx) => {
    const parsed = parseHookEntry(raw, idx, source)
    if (seen.has(parsed.id)) {
      throw new Error(`${source}: duplicate hook id "${parsed.id}"`)
    }
    seen.add(parsed.id)
    if (parsed.scope === 'global') {
      const { projectId: _pid, project: _p, ...rest } = parsed
      return rest
    }
    if (!parsed.projectId && !parsed.project) {
      throw new Error(`${source}: project-scoped hook "${parsed.id}" requires projectId or project`)
    }
    if (projects && projects.length > 0) {
      const matched = findProjectByRef(projects, { id: parsed.projectId, name: parsed.project })
      if (!matched) {
        throw new Error(
          `${source}: hook "${parsed.id}" references unknown project "${parsed.projectId ?? parsed.project}"`,
        )
      }
      return {
        ...parsed,
        ...(matched.id ? { projectId: matched.id } : {}),
        project: matched.name,
      }
    }
    return parsed
  })
}

export function loadHooksFile(
  rawPath: string | undefined,
  projects?: ProjectConfig[],
): { hooks: HookConfig[]; migrated: boolean } {
  if (!rawPath) return { hooks: [], migrated: false }
  const path = resolve(expandHome(rawPath))
  if (!existsSync(path)) return { hooks: [], migrated: false }
  const doc = (parse(readFileSync(path, 'utf8')) ?? {}) as { version?: unknown; hooks?: unknown }
  if (doc.hooks === undefined) return { hooks: [], migrated: false }
  if (!Array.isArray(doc.hooks)) throw new Error(`${path}: hooks must be a list`)
  const rawList = doc.hooks as HookConfig[]
  const hooks = validateHooks(rawList, projects, path)
  const migrated = rawList.some((raw, idx) => {
    const r = raw as unknown as Record<string, unknown>
    const h = hooks[idx]
    return h.scope === 'project' && Boolean(h.projectId) && !r.project_id
  })
  return { hooks, migrated }
}

export function saveHooksFile(rawPath: string, hooks: HookConfig[]): void {
  const path = resolve(expandHome(rawPath))
  mkdirSync(dirname(path), { recursive: true })
  const doc = {
    version: 1,
    hooks: hooks.map((h) => ({
      id: h.id,
      name: h.name,
      enabled: h.enabled,
      scope: h.scope,
      ...(h.scope === 'project' && h.projectId ? { project_id: h.projectId } : {}),
      ...(h.scope === 'project' && h.project ? { project: h.project } : {}),
      on: [...h.on],
      priority: h.priority,
      action: {
        type: 'command',
        command: h.action.command,
        cwd: h.action.cwd ?? 'project',
        timeout_ms: h.action.timeoutMs ?? DEFAULT_HOOK_TIMEOUT_MS,
      },
      visibility: h.visibility,
      ...(h.vars && Object.keys(h.vars).length > 0 ? { vars: { ...h.vars } } : {}),
    })),
  }
  writeFileSync(path, stringify(doc))
}

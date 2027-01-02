// Loads capabilities.yaml (§8.3 / §8.7) into Hub Settings. The file uses the documented
// snake_case keys; anything left out falls back to the defaults.
import { randomBytes, randomUUID } from 'node:crypto'
import { chmodSync, mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs'
import { dirname } from 'node:path'
import { parse, stringify } from 'yaml'
import { parseThinkingLevel } from '../protocol/assignment.ts'
import {
  DEFAULT_SETTINGS,
  type CollaborationMode,
  type ProjectConfig,
  type RoleConfig,
  type Settings,
} from './defaults.ts'
import { validateProjects } from './projects.ts'
import { validateCronJob, type CronJob } from './cron.ts'
import { parseRules, type ParsedRule } from '../protocol/rules.ts'

interface CapabilitiesFile {
  default_class?: string
  default_role?: string
  classes?: Record<string, { needs?: string[]; forbid?: string[] }>
  data_classes?: { levels?: string[]; providers?: Record<string, string[]> }
  approved_saas?: string[]
  review?: { role?: string; capability?: string; max_rounds?: number }
  sources?: Record<string, { default?: string; scopes?: Record<string, string>; pinned?: string[] }>
}

const VALID_SETTINGS_KEYS = new Set([
  'default_class',
  'default_role',
  'classes',
  'data_classes',
  'approved_saas',
  'review',
  'sources',
])

export function loadSettings(path: string | undefined): Settings {
  if (!path) return DEFAULT_SETTINGS
  const f = (parse(readFileSync(path, 'utf8')) ?? {}) as CapabilitiesFile & Record<string, unknown>
  const unknown = Object.keys(f).filter((k) => !VALID_SETTINGS_KEYS.has(k))
  if (unknown.length) throw new Error(`${path}: unknown key(s): ${unknown.join(', ')}`)
  const d = DEFAULT_SETTINGS
  return {
    defaultClass: f.default_class ?? d.defaultClass,
    ...(f.default_role ? { defaultRole: f.default_role } : {}),
    placement: {
      classes: f.classes ?? d.placement.classes,
      dataClasses: {
        levels: f.data_classes?.levels ?? d.placement.dataClasses.levels,
        providers: f.data_classes?.providers ?? d.placement.dataClasses.providers,
      },
      approvedSaas: f.approved_saas ?? d.placement.approvedSaas,
    },
    sources: f.sources ?? d.sources,
    ...(f.review
      ? {
          review: {
            ...(f.review.role ? { role: f.review.role } : {}),
            capability: f.review.capability ?? 'reviewer.readonly',
            maxRounds: f.review.max_rounds ?? 3,
          },
        }
      : {}),
  }
}

interface RoleFileEntry {
  id?: unknown
  name?: unknown
  avatar?: unknown
  prompt?: unknown
  model?: unknown
  thinking_level?: unknown
  thinkingLevel?: unknown
  workers?: unknown
  skills?: unknown
  collaboration?: unknown
  max_rework?: unknown
  lead_first_answer?: unknown
  leadFirstAnswer?: unknown
  max_lead_answers?: unknown
  maxLeadAnswers?: unknown
  debug_tools?: unknown
  debugTools?: unknown
  mcp_servers?: unknown
  mcpServers?: unknown
}

const COLLABORATIONS = new Set<CollaborationMode>(['solo', 'delegate', 'review'])

// roles.yaml (§8.3): role templates dispatched by Router and enforced by the Engine.
export function loadRolesWithMeta(path: string | undefined): {
  roles: RoleConfig[]
  migrated: boolean
} {
  if (!path) return { roles: [], migrated: false }
  const f = (parse(readFileSync(path, 'utf8')) ?? {}) as { roles?: RoleFileEntry[] }
  if (!Array.isArray(f.roles)) throw new Error(`${path}: roles must be a list`)
  if (f.roles.length === 0) return { roles: [], migrated: false }
  const seen = new Set<string>()
  const seenIds = new Set<string>()
  let migrated = false
  const roles: RoleConfig[] = f.roles.map((r) => {
    if (typeof r.name !== 'string' || !r.name.trim())
      throw new Error(`${path}: every role needs a name`)
    if (seen.has(r.name)) throw new Error(`${path}: duplicate role ${r.name}`)
    seen.add(r.name)
    let id = typeof r.id === 'string' && r.id.trim() ? r.id.trim() : undefined
    if (!id) {
      id = `role_${randomUUID().slice(0, 8)}`
      migrated = true
    }
    if (seenIds.has(id)) throw new Error(`${path}: duplicate role id ${id}`)
    seenIds.add(id)
    if (typeof r.prompt !== 'string' || !r.prompt.trim())
      throw new Error(`${path}: role ${r.name} needs a prompt`)
    let providerName: string | undefined
    let providerKind: string | undefined
    let modelId: string | undefined
    if (typeof r.model === 'string') {
      const modelStr = r.model
      const slash = modelStr.indexOf('/')
      if (slash > 0 && slash < modelStr.length - 1) {
        const pName = modelStr.slice(0, slash).trim()
        providerName = pName
        modelId = modelStr.slice(slash + 1).trim()
        providerKind = ['anthropic', 'openai', 'deepseek', 'google'].includes(pName)
          ? 'approved_saas'
          : 'private'
      }
    } else if (r.model && typeof r.model === 'object') {
      const m = r.model as { provider?: { name?: unknown; kind?: unknown }; modelId?: unknown }
      providerName = typeof m.provider?.name === 'string' ? m.provider.name : undefined
      providerKind = typeof m.provider?.kind === 'string' ? m.provider.kind : undefined
      modelId = typeof m.modelId === 'string' ? m.modelId : undefined
    }
    if (!providerName || !providerKind || !modelId) {
      throw new Error(
        `${path}: role ${r.name} needs model.provider.{name, kind} and model.modelId (or "provider/modelId")`,
      )
    }
    if (
      typeof r.collaboration !== 'string' ||
      !COLLABORATIONS.has(r.collaboration as CollaborationMode)
    ) {
      throw new Error(`${path}: role ${r.name}: collaboration must be solo, delegate or review`)
    }
    const collaboration = r.collaboration as CollaborationMode
    let workers: string[]
    if (r.workers === undefined) {
      if (collaboration !== 'solo') {
        throw new Error(`${path}: role ${r.name} needs non-empty workers`)
      }
      workers = []
    } else {
      if (
        !Array.isArray(r.workers) ||
        !r.workers.every((w) => typeof w === 'string' && w.trim().length > 0)
      ) {
        throw new Error(`${path}: role ${r.name} workers must be a list of profile ids`)
      }
      workers = r.workers.map((w) => w.trim())
      if (collaboration !== 'solo' && workers.length === 0) {
        throw new Error(`${path}: role ${r.name} needs non-empty workers`)
      }
    }
    let skills: string[] | undefined
    if (r.skills !== undefined) {
      if (
        !Array.isArray(r.skills) ||
        !r.skills.every((s) => typeof s === 'string' && s.trim().length > 0)
      ) {
        throw new Error(`${path}: role ${r.name} skills must be a list of non-empty skill names`)
      }
      skills = [...new Set(r.skills.map((s) => s.trim()))]
    }
    if (
      r.max_rework !== undefined &&
      (typeof r.max_rework !== 'number' || !Number.isInteger(r.max_rework) || r.max_rework < 0)
    ) {
      throw new Error(`${path}: role ${r.name}: max_rework must be a non-negative integer`)
    }
    const rawLeadFirst = r.lead_first_answer ?? r.leadFirstAnswer
    if (rawLeadFirst !== undefined && typeof rawLeadFirst !== 'boolean') {
      throw new Error(`${path}: role ${r.name}: lead_first_answer must be a boolean`)
    }
    const rawMaxLeadAnswers = r.max_lead_answers ?? r.maxLeadAnswers
    if (
      rawMaxLeadAnswers !== undefined &&
      (typeof rawMaxLeadAnswers !== 'number' ||
        !Number.isInteger(rawMaxLeadAnswers) ||
        rawMaxLeadAnswers < 0)
    ) {
      throw new Error(`${path}: role ${r.name}: max_lead_answers must be a non-negative integer`)
    }
    const rawDebugTools = r.debug_tools ?? r.debugTools
    if (rawDebugTools !== undefined && typeof rawDebugTools !== 'boolean') {
      throw new Error(`${path}: role ${r.name}: debug_tools must be a boolean`)
    }
    const rawMcpServers = r.mcp_servers ?? r.mcpServers
    let mcpServers: string[] | undefined
    if (rawMcpServers !== undefined) {
      if (
        !Array.isArray(rawMcpServers) ||
        !rawMcpServers.every((s) => typeof s === 'string' && s.trim().length > 0)
      ) {
        throw new Error(
          `${path}: role ${r.name}: mcp_servers must be a list of non-empty integration ids`,
        )
      }
      const deduped = [...new Set(rawMcpServers.map((s) => s.trim().toLowerCase()))]
      if (deduped.length > 0) mcpServers = deduped
    }
    if (r.avatar !== undefined && typeof r.avatar !== 'string') {
      throw new Error(`${path}: role ${r.name}: avatar must be a string`)
    }
    const avatar = typeof r.avatar === 'string' && r.avatar.trim() ? r.avatar.trim() : undefined
    const thinkingLevel = parseThinkingLevel(
      r.thinking_level ?? r.thinkingLevel,
      `${path}: role ${r.name}: thinking_level`,
    )
    return {
      id,
      name: r.name,
      ...(avatar !== undefined ? { avatar } : {}),
      prompt: r.prompt,
      model: { provider: { name: providerName, kind: providerKind }, modelId },
      ...(thinkingLevel ? { thinkingLevel } : {}),
      workers,
      ...(skills?.length ? { skills } : {}),
      collaboration,
      ...(r.max_rework !== undefined ? { maxRework: r.max_rework } : {}),
      ...(rawLeadFirst !== undefined ? { leadFirstAnswer: rawLeadFirst } : {}),
      ...(rawMaxLeadAnswers !== undefined ? { maxLeadAnswers: rawMaxLeadAnswers } : {}),
      ...(rawDebugTools !== undefined ? { debugTools: rawDebugTools } : {}),
      ...(mcpServers?.length ? { mcpServers } : {}),
    }
  })
  return { roles, migrated }
}

export function loadRoles(path: string | undefined): RoleConfig[] {
  return loadRolesWithMeta(path).roles
}

export function saveRoles(path: string, roles: RoleConfig[]): void {
  mkdirSync(dirname(path), { recursive: true })
  const doc = {
    roles: roles.map((r) => ({
      id:
        typeof r.id === 'string' && r.id.trim() ? r.id.trim() : `role_${randomUUID().slice(0, 8)}`,
      name: r.name,
      ...(r.avatar !== undefined && r.avatar.trim() ? { avatar: r.avatar.trim() } : {}),
      prompt: r.prompt,
      model: r.model,
      ...(r.thinkingLevel ? { thinking_level: r.thinkingLevel } : {}),
      workers: r.workers,
      ...(r.skills?.length ? { skills: r.skills } : {}),
      collaboration: r.collaboration,
      ...(r.maxRework !== undefined ? { max_rework: r.maxRework } : {}),
      ...(r.leadFirstAnswer !== undefined ? { lead_first_answer: r.leadFirstAnswer } : {}),
      ...(r.maxLeadAnswers !== undefined ? { max_lead_answers: r.maxLeadAnswers } : {}),
      ...(r.debugTools !== undefined ? { debug_tools: r.debugTools } : {}),
      ...(r.mcpServers?.length ? { mcp_servers: r.mcpServers } : {}),
    })),
  }
  writeFileSync(path, stringify(doc))
}

interface ProjectFileEntry {
  id?: unknown
  name?: unknown
  kind?: unknown
  path?: unknown
  gitUrl?: unknown
  git_url?: unknown
  branch?: unknown
  isolation?: unknown
  baseBranch?: unknown
  base_branch?: unknown
  ownerRole?: unknown
  owner_role?: unknown
  description?: unknown
  githubRepo?: unknown
  github_repo?: unknown
  linearTeamKey?: unknown
  linear_team_key?: unknown
  env?: unknown
}

export function loadProjectsWithMeta(path: string | undefined): {
  projects: ProjectConfig[]
  migrated: boolean
} {
  if (!path) return { projects: [], migrated: false }
  const f = (parse(readFileSync(path, 'utf8')) ?? {}) as { projects?: ProjectFileEntry[] }
  if (!Array.isArray(f.projects)) throw new Error(`${path}: projects must be a list`)
  if (f.projects.length === 0) return { projects: [], migrated: false }
  let migrated = false
  const raw: ProjectConfig[] = f.projects.map((p) => {
    const rawId = typeof p?.id === 'string' && p.id.trim() ? p.id.trim() : undefined
    if (!rawId) migrated = true
    const gitUrl = p?.gitUrl ?? p?.git_url
    const baseBranch = p?.baseBranch ?? p?.base_branch
    const ownerRole = p?.ownerRole ?? p?.owner_role
    const githubRepo = p?.githubRepo ?? p?.github_repo
    const linearTeamKey = p?.linearTeamKey ?? p?.linear_team_key
    return {
      ...(rawId ? { id: rawId } : {}),
      name: typeof p?.name === 'string' ? p.name : '',
      kind: String(p?.kind ?? '') as ProjectConfig['kind'],
      ...(typeof p?.path === 'string' ? { path: p.path } : {}),
      ...(typeof gitUrl === 'string' ? { gitUrl } : {}),
      ...(typeof p?.branch === 'string' ? { branch: p.branch } : {}),
      ...(typeof p?.isolation === 'string'
        ? { isolation: p.isolation as ProjectConfig['isolation'] }
        : {}),
      ...(typeof baseBranch === 'string' ? { baseBranch } : {}),
      ...(typeof ownerRole === 'string' ? { ownerRole } : {}),
      ...(typeof p?.description === 'string' ? { description: p.description } : {}),
      ...(typeof githubRepo === 'string' ? { githubRepo } : {}),
      ...(typeof linearTeamKey === 'string' ? { linearTeamKey } : {}),
      ...(p?.env !== undefined && p?.env !== null ? { env: p.env as Record<string, string> } : {}),
    }
  })
  try {
    return { projects: validateProjects(raw), migrated }
  } catch (e) {
    throw new Error(`${path}: ${e instanceof Error ? e.message : String(e)}`)
  }
}

export function loadProjects(path: string | undefined): ProjectConfig[] {
  return loadProjectsWithMeta(path).projects
}

export function saveProjects(path: string, projects: ProjectConfig[]): void {
  mkdirSync(dirname(path), { recursive: true })
  const normalized = validateProjects(projects)
  const doc = {
    projects: normalized.map((p) => ({
      id: p.id,
      name: p.name,
      kind: p.kind,
      ...(p.kind === 'local' && p.path ? { path: p.path } : {}),
      ...(p.kind === 'git' && p.gitUrl
        ? { git_url: p.gitUrl, ...(p.branch ? { branch: p.branch } : {}) }
        : {}),
      ...(p.isolation ? { isolation: p.isolation } : {}),
      ...(p.baseBranch ? { base_branch: p.baseBranch } : {}),
      ...(p.ownerRole ? { owner_role: p.ownerRole } : {}),
      ...(p.description ? { description: p.description } : {}),
      ...(p.githubRepo ? { github_repo: p.githubRepo } : {}),
      ...(p.linearTeamKey ? { linear_team_key: p.linearTeamKey } : {}),
      ...(p.env && Object.keys(p.env).length > 0 ? { env: p.env } : {}),
    })),
  }
  const hasEnv = normalized.some((p) => p.env && Object.keys(p.env).length > 0)
  const content = stringify(doc)
  if (hasEnv) {
    const tmpPath = `${path}.${process.pid}.${randomBytes(6).toString('hex')}.tmp`
    try {
      writeFileSync(tmpPath, content, { mode: 0o600 })
      try {
        chmodSync(tmpPath, 0o600)
      } catch {
        // Ignore on filesystems without POSIX modes.
      }
      renameSync(tmpPath, path)
    } catch (err) {
      try {
        unlinkSync(tmpPath)
      } catch {
        // Best-effort cleanup of temp file.
      }
      throw err
    }
  } else {
    writeFileSync(path, content)
  }
}

// rules.yaml (§6.2). A rule acts for `owner`, by default the Hub's admin.
export function loadRules(path: string | undefined, admin: string): ParsedRule[] {
  if (!path) return []
  return parseRules(parse(readFileSync(path, 'utf8')), path, admin)
}

interface CronFileEntry {
  job?: unknown
  enabled?: unknown
  prompt?: unknown
  role?: unknown
  projectId?: unknown
  project_id?: unknown
  project?: unknown
  ticketMode?: unknown
  ticket_mode?: unknown
  target?: unknown
  at?: unknown
  every_ms?: unknown
  everyMs?: unknown
  weekdays?: unknown
  timezone?: unknown
  cron?: unknown
}

export function loadCronJobs(path: string | undefined): CronJob[] {
  if (!path) return []
  const rawDoc = parse(readFileSync(path, 'utf8')) as
    | { jobs?: CronFileEntry[] }
    | CronFileEntry[]
    | null
  const list = Array.isArray(rawDoc) ? rawDoc : rawDoc?.jobs
  if (list === undefined) return []
  if (!Array.isArray(list)) throw new Error(`${path}: jobs must be a list`)
  const seen = new Set<string>()
  return list.map((entry) => {
    const rawJob: CronJob = {
      job: typeof entry?.job === 'string' ? entry.job : '',
      ...(entry?.enabled !== undefined ? { enabled: entry.enabled as boolean } : {}),
      ...(entry?.prompt !== undefined ? { prompt: entry.prompt as string } : {}),
      ...(entry?.role !== undefined ? { role: entry.role as string } : {}),
      ...((entry?.projectId ?? entry?.project_id) !== undefined
        ? { projectId: (entry?.projectId ?? entry?.project_id) as string }
        : {}),
      ...(entry?.project !== undefined ? { project: entry.project as string } : {}),
      ...((entry?.ticketMode ?? entry?.ticket_mode) !== undefined
        ? { ticketMode: (entry?.ticketMode ?? entry?.ticket_mode) as CronJob['ticketMode'] }
        : {}),
      ...(entry?.target !== undefined ? { target: entry.target as CronJob['target'] } : {}),
      ...(entry?.at !== undefined ? { at: entry.at as string[] } : {}),
      ...((entry?.every_ms ?? entry?.everyMs) !== undefined
        ? { every_ms: (entry?.every_ms ?? entry?.everyMs) as number }
        : {}),
      ...(entry?.weekdays !== undefined ? { weekdays: entry.weekdays as number[] } : {}),
      ...(entry?.timezone !== undefined ? { timezone: entry.timezone as string } : {}),
      ...(entry?.cron !== undefined ? { cron: entry.cron as string } : {}),
    }
    const validated = validateCronJob(rawJob, path)
    if (seen.has(validated.job)) throw new Error(`${path}: duplicate cron job ${validated.job}`)
    seen.add(validated.job)
    return validated
  })
}

export function saveCronJobs(path: string, jobs: CronJob[]): void {
  mkdirSync(dirname(path), { recursive: true })
  const doc = {
    jobs: jobs.map((j) => ({
      job: j.job,
      ...(j.enabled !== undefined ? { enabled: j.enabled } : {}),
      ...(j.prompt !== undefined ? { prompt: j.prompt } : {}),
      ...(j.role !== undefined ? { role: j.role } : {}),
      ...(j.projectId !== undefined ? { project_id: j.projectId } : {}),
      ...(j.project !== undefined ? { project: j.project } : {}),
      ...(j.ticketMode !== undefined ? { ticket_mode: j.ticketMode } : {}),
      ...(j.target !== undefined ? { target: j.target } : {}),
      ...(j.at !== undefined ? { at: j.at } : {}),
      ...(j.every_ms !== undefined ? { every_ms: j.every_ms } : {}),
      ...(j.weekdays !== undefined ? { weekdays: j.weekdays } : {}),
      ...(j.timezone !== undefined ? { timezone: j.timezone } : {}),
      ...(j.cron !== undefined ? { cron: j.cron } : {}),
    })),
  }
  writeFileSync(path, stringify(doc))
}

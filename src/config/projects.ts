// Pure project configuration validation & lookup helpers (zero DB / mention dependencies).
import { randomBytes } from 'node:crypto'
import { parseProfileEnv, type ProjectWorkspace } from '../protocol/assignment.ts'
import { normalizeGithubRepoSlug, normalizeLinearTeamKey } from '../protocol/external-issues.ts'
import type { ProjectConfig, RoleConfig } from './defaults.ts'

const PROJECT_KINDS = new Set<string>(['local', 'git'])
const PROJECT_ISOLATIONS = new Set<string>(['worktree', 'direct'])

export function generateProjectId(): string {
  return `prj_${randomBytes(6).toString('hex')}`
}

export function findProjectByRef(
  projects: ProjectConfig[],
  ref: { id?: string | null; name?: string | null },
): ProjectConfig | undefined {
  const id = typeof ref.id === 'string' ? ref.id.trim() : ''
  if (id) {
    const byId = projects.find((p) => p.id === id)
    if (byId) return byId
  }
  const name = typeof ref.name === 'string' ? ref.name.trim() : ''
  if (name) {
    const byName = projects.find((p) => p.name === name)
    if (byName) return byName
  }
  return undefined
}

export function validateProjects(
  projects: ProjectConfig[],
  roles: RoleConfig[] = [],
): ProjectConfig[] {
  if (!projects.length) return []
  const seenNames = new Set<string>()
  const seenIds = new Set<string>()
  const roleNames = new Set(roles.map((r) => r.name))
  return projects.map((raw) => {
    const name = typeof raw.name === 'string' ? raw.name.trim() : ''
    if (!name) throw new Error('every project needs a name')
    if (/[\s@]/.test(name))
      throw new Error(`project ${name}: name must not contain whitespace or @`)
    if (seenNames.has(name)) throw new Error(`duplicate project ${name}`)
    seenNames.add(name)

    let id = typeof raw.id === 'string' ? raw.id.trim() : ''
    if (id) {
      if (/[\s@]/.test(id)) throw new Error(`project ${name}: id must not contain whitespace or @`)
      if (seenIds.has(id)) throw new Error(`duplicate project id ${id}`)
    } else {
      do {
        id = generateProjectId()
      } while (seenIds.has(id))
    }
    seenIds.add(id)

    let path = typeof raw.path === 'string' ? raw.path.trim() : ''
    let gitUrl = typeof raw.gitUrl === 'string' ? raw.gitUrl.trim() : ''
    let kind = String(raw.kind ?? '').trim()
    if (!kind) {
      if (gitUrl) kind = 'git'
      else if (path && (/^(https?:\/\/|ssh:\/\/|git@)/i.test(path) || /\.git$/i.test(path))) {
        gitUrl = path
        path = ''
        kind = 'git'
      } else if (path) {
        kind = 'local'
      }
    }
    if (!PROJECT_KINDS.has(kind)) throw new Error(`project ${name}: kind must be local or git`)
    const branch =
      typeof raw.branch === 'string' && raw.branch.trim() ? raw.branch.trim() : undefined
    const rawIsolation =
      typeof raw.isolation === 'string' && raw.isolation.trim() ? raw.isolation.trim() : undefined
    if (rawIsolation !== undefined && !PROJECT_ISOLATIONS.has(rawIsolation)) {
      throw new Error(`project ${name}: isolation must be worktree or direct`)
    }
    const isolation = rawIsolation as ProjectConfig['isolation']
    const baseBranch =
      typeof raw.baseBranch === 'string' && raw.baseBranch.trim()
        ? raw.baseBranch.trim()
        : undefined
    if (baseBranch?.startsWith('-')) {
      throw new Error(`project ${name}: baseBranch must not start with -`)
    }
    const ownerRole =
      typeof raw.ownerRole === 'string' && raw.ownerRole.trim() ? raw.ownerRole.trim() : undefined
    const description =
      typeof raw.description === 'string' && raw.description.trim()
        ? raw.description.trim()
        : undefined
    const rawGithubRepo = typeof raw.githubRepo === 'string' ? raw.githubRepo.trim() : ''
    let githubRepo: string | undefined
    if (rawGithubRepo) {
      githubRepo = normalizeGithubRepoSlug(rawGithubRepo)
      if (!githubRepo) {
        throw new Error(
          `project ${name}: githubRepo must be a valid owner/repo slug (got "${rawGithubRepo}")`,
        )
      }
    }
    const rawLinearTeamKey = typeof raw.linearTeamKey === 'string' ? raw.linearTeamKey.trim() : ''
    let linearTeamKey: string | undefined
    if (rawLinearTeamKey) {
      linearTeamKey = normalizeLinearTeamKey(rawLinearTeamKey)
      if (!linearTeamKey) {
        throw new Error(
          `project ${name}: linearTeamKey must be a valid team key like ENG (got "${rawLinearTeamKey}")`,
        )
      }
    }

    const env = parseProfileEnv(raw.env, `project ${name}: env`)

    if (kind === 'local') {
      if (!path) throw new Error(`project ${name}: local project needs path`)
    } else {
      if (!gitUrl) throw new Error(`project ${name}: git project needs gitUrl`)
      if (gitUrl.startsWith('-')) throw new Error(`project ${name}: gitUrl must not start with -`)
      if (branch?.startsWith('-')) throw new Error(`project ${name}: branch must not start with -`)
    }

    if (ownerRole && roles.length > 0 && !roleNames.has(ownerRole)) {
      throw new Error(`project ${name}: unknown owner role ${ownerRole}`)
    }

    return {
      id,
      name,
      kind: kind as ProjectConfig['kind'],
      ...(kind === 'local' ? { path } : { gitUrl, ...(branch ? { branch } : {}) }),
      ...(isolation ? { isolation } : {}),
      ...(baseBranch ? { baseBranch } : {}),
      ...(ownerRole ? { ownerRole } : {}),
      ...(description ? { description } : {}),
      ...(githubRepo ? { githubRepo } : {}),
      ...(linearTeamKey ? { linearTeamKey } : {}),
      ...(env ? { env } : {}),
    }
  })
}

export function projectWorkspaceOf(project: ProjectConfig): ProjectWorkspace {
  const env = project.env && Object.keys(project.env).length > 0 ? { ...project.env } : undefined
  if (project.kind === 'local') {
    return {
      kind: 'local',
      name: project.name,
      path: project.path!,
      ...(project.isolation ? { isolation: project.isolation } : {}),
      ...(project.baseBranch ? { baseBranch: project.baseBranch } : {}),
      ...(env ? { env } : {}),
    }
  }
  return {
    kind: 'git',
    name: project.name,
    gitUrl: project.gitUrl!,
    ...(project.branch ? { branch: project.branch } : {}),
    ...(project.isolation ? { isolation: project.isolation } : {}),
    ...(project.baseBranch ? { baseBranch: project.baseBranch } : {}),
    ...(env ? { env } : {}),
  }
}

export function projectLocation(project: ProjectConfig): string {
  return project.kind === 'local' ? (project.path ?? '') : (project.gitUrl ?? '')
}

export function gitRepoSlug(gitUrl: string | undefined): string | undefined {
  if (!gitUrl) return undefined
  const cleaned = gitUrl
    .trim()
    .replace(/\/+$/, '')
    .replace(/\.git$/i, '')
  const ssh = /^[^@\s]+@[^:\s]+:([^/\s]+(?:\/[^/\s]+)*)$/.exec(cleaned)
  if (ssh) return ssh[1]
  const url = /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^/]+\/([^/\s]+(?:\/[^/\s]+)*)$/.exec(cleaned)
  return url?.[1]
}

export function projectSummaryLine(
  project: Pick<ProjectConfig, 'name' | 'kind' | 'path' | 'gitUrl' | 'branch' | 'description'>,
): string {
  const target =
    project.kind === 'local'
      ? `local directory ${project.path}`
      : `git repository ${project.gitUrl}${project.branch ? ` (branch ${project.branch})` : ''}`
  const desc = project.description ? ` — ${project.description}` : ''
  return `Project: ${project.name} (${target})${desc}. Your working directory is already set to this project workspace.`
}

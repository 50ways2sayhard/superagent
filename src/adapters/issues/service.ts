// Read-only external issue provider (GitHub via `gh` CLI, Linear via GraphQL API) with short-lived caching.
// Strictly read-only: never mutates remote issue state, assignees, or comments.
import { execFile } from 'node:child_process'
import type { ProjectConfig } from '../../config/defaults.ts'
import { mapWithConcurrency } from '../../domain/integration.ts'
import {
  isValidExternalIssueUrl,
  normalizeGithubRepoSlug,
  normalizeLinearTeamKey,
  parseIssueReferenceString,
  type ExternalIssueItem,
  type ExternalIssueListResult,
  type ExternalIssueProvider,
  type ExternalIssueProviderStatus,
} from '../../protocol/external-issues.ts'

export interface ExecResult {
  stdout: string
  stderr: string
  exitCode: number
  enoent?: boolean
  timedOut?: boolean
}

export type IssueExecFn = (cmd: string, args: string[], timeoutMs: number) => Promise<ExecResult>

export type IssueFetchFn = typeof fetch

export interface ExternalIssuesServiceOptions {
  cacheTtlMs?: number
  timeoutMs?: number
  githubConcurrency?: number
  now?: () => number
  exec?: IssueExecFn
  fetchFn?: IssueFetchFn
  linearApiKey?: () => string | undefined
}

export interface ListExternalIssuesInput {
  projects: ProjectConfig[]
  source?: 'all' | ExternalIssueProvider
  project?: string
  query?: string
  limit?: number
  refresh?: boolean
}

export interface GetExternalIssueInput {
  projects: ProjectConfig[]
  ref: string
  source?: ExternalIssueProvider
  project?: string
  refresh?: boolean
  allowUnbound?: boolean
}

export interface ExternalIssuesService {
  list(input: ListExternalIssuesInput): Promise<ExternalIssueListResult>
  get(
    input: GetExternalIssueInput,
  ): Promise<
    | { ok: true; issue: ExternalIssueItem; fromCache: boolean }
    | { ok: false; status: number; error: string }
  >
  clearCache(): void
}

const DEFAULT_CACHE_TTL_MS = 30_000
const DEFAULT_TIMEOUT_MS = 12_000
const DEFAULT_GITHUB_CONCURRENCY = 4
const DEFAULT_LIMIT = 30
const MAX_LIMIT = 100
const MAX_LIST_CACHE_ENTRIES = 64
const MAX_DETAIL_CACHE_ENTRIES = 128
const LINEAR_GRAPHQL_URL = 'https://api.linear.app/graphql'

function setBoundedCache<V extends { expiresAt: number }>(
  cache: Map<string, V>,
  key: string,
  value: V,
  maxEntries: number,
  nowMs: number,
): void {
  if (cache.has(key)) cache.delete(key)
  if (cache.size >= maxEntries) {
    for (const [k, entry] of cache) {
      if (entry.expiresAt <= nowMs) cache.delete(k)
    }
  }
  while (cache.size >= maxEntries) {
    const oldestKey = cache.keys().next().value
    if (oldestKey === undefined) break
    cache.delete(oldestKey)
  }
  cache.set(key, value)
}

function defaultExec(cmd: string, args: string[], timeoutMs: number): Promise<ExecResult> {
  return new Promise((resolve) => {
    execFile(
      cmd,
      args,
      { timeout: timeoutMs, maxBuffer: 8 * 1024 * 1024 },
      (err, stdout, stderr) => {
        if (!err) {
          resolve({ stdout: String(stdout ?? ''), stderr: String(stderr ?? ''), exitCode: 0 })
          return
        }
        const e = err as NodeJS.ErrnoException & { killed?: boolean; code?: number | string }
        if (e.code === 'ENOENT') {
          resolve({ stdout: '', stderr: '', exitCode: 127, enoent: true })
          return
        }
        if (e.killed) {
          resolve({
            stdout: String(stdout ?? ''),
            stderr: String(stderr ?? ''),
            exitCode: 124,
            timedOut: true,
          })
          return
        }
        resolve({
          stdout: String(stdout ?? ''),
          stderr: String(stderr ?? ''),
          exitCode: typeof e.code === 'number' ? e.code : 1,
        })
      },
    )
  })
}

function isGhUnauthenticatedError(stderr: string): boolean {
  const lower = stderr.toLowerCase()
  return (
    lower.includes('gh auth login') ||
    lower.includes('not logged into') ||
    lower.includes('authentication required') ||
    lower.includes('http 401')
  )
}

function extractGithubRepoFromGitUrl(gitUrl: string): string | undefined {
  const trimmed = gitUrl.trim()
  if (!trimmed) return undefined
  const sshMatch = /^[^@\s/:]+@([^:\s/]+):([^/\s]+(?:\/[^/\s]+)*)$/.exec(trimmed)
  if (sshMatch) {
    if (sshMatch[1].toLowerCase() !== 'github.com') return undefined
    return normalizeGithubRepoSlug(sshMatch[2].replace(/\/+$/, '').replace(/\.git$/i, ''))
  }
  try {
    const parsed = new URL(trimmed)
    if (parsed.hostname.toLowerCase() !== 'github.com') return undefined
    const slug = parsed.pathname
      .replace(/^\/+/, '')
      .replace(/\/+$/, '')
      .replace(/\.git$/i, '')
    return normalizeGithubRepoSlug(slug)
  } catch {
    return undefined
  }
}

export function resolveProjectGithubRepo(project: ProjectConfig): string | undefined {
  if (project.githubRepo) return normalizeGithubRepoSlug(project.githubRepo)
  if (project.kind === 'git' && project.gitUrl) {
    return extractGithubRepoFromGitUrl(project.gitUrl)
  }
  return undefined
}

function resolveScopedProjects(projects: ProjectConfig[], projectFilter?: string): ProjectConfig[] {
  const needle = projectFilter?.trim()
  if (!needle) return projects
  const lower = needle.toLowerCase()
  return projects.filter(
    (p) =>
      p.name.toLowerCase() === lower ||
      p.id?.toLowerCase() === lower ||
      resolveProjectGithubRepo(p)?.toLowerCase() === lower ||
      p.linearTeamKey?.toLowerCase() === lower,
  )
}

function parseGithubIssueRecord(
  obj: Record<string, unknown>,
  repo: string,
): ExternalIssueItem | null {
  const num = typeof obj.number === 'number' ? obj.number : Number(obj.number)
  if (!Number.isSafeInteger(num) || num <= 0) return null
  const title = typeof obj.title === 'string' ? obj.title.trim() : ''
  if (!title) return null
  const candidateUrl = typeof obj.url === 'string' ? obj.url.trim() : ''
  const url =
    candidateUrl && isValidExternalIssueUrl('github', candidateUrl)
      ? candidateUrl
      : `https://github.com/${repo}/issues/${num}`
  const body = typeof obj.body === 'string' ? obj.body : ''
  const state = typeof obj.state === 'string' && obj.state.trim() ? obj.state.trim() : 'OPEN'
  const labels = Array.isArray(obj.labels)
    ? obj.labels
        .map((l) => {
          if (typeof l === 'string') return l.trim()
          if (l && typeof l === 'object' && typeof (l as { name?: unknown }).name === 'string') {
            return String((l as { name: string }).name).trim()
          }
          return ''
        })
        .filter(Boolean)
    : []
  const authorObj = obj.author as { login?: unknown } | null | undefined
  const author =
    typeof authorObj?.login === 'string' && authorObj.login.trim()
      ? authorObj.login.trim()
      : undefined
  const assignees = Array.isArray(obj.assignees) ? obj.assignees : []
  const firstAssignee = assignees[0] as { login?: unknown } | undefined
  const assignee =
    typeof firstAssignee?.login === 'string' && firstAssignee.login.trim()
      ? firstAssignee.login.trim()
      : undefined
  const updatedAt =
    typeof obj.updatedAt === 'string' && obj.updatedAt.trim() ? obj.updatedAt.trim() : undefined

  return {
    provider: 'github',
    identifier: `#${num}`,
    title,
    body,
    url,
    state,
    labels,
    repo,
    ...(author ? { author } : {}),
    ...(assignee ? { assignee } : {}),
    ...(updatedAt ? { updatedAt } : {}),
  }
}

function mapLinearPriority(raw: unknown): string | undefined {
  const n = typeof raw === 'number' ? raw : Number(raw)
  switch (n) {
    case 1:
      return 'Urgent'
    case 2:
      return 'High'
    case 3:
      return 'Medium'
    case 4:
      return 'Low'
    default:
      return undefined
  }
}

function parseLinearIssueNode(node: Record<string, unknown>): ExternalIssueItem | null {
  const identifier = typeof node.identifier === 'string' ? node.identifier.trim().toUpperCase() : ''
  const title = typeof node.title === 'string' ? node.title.trim() : ''
  const url = typeof node.url === 'string' ? node.url.trim() : ''
  if (!identifier || !title || !isValidExternalIssueUrl('linear', url)) return null
  const body = typeof node.description === 'string' ? node.description : ''
  const stateObj = node.state as { name?: unknown } | null | undefined
  const state =
    typeof stateObj?.name === 'string' && stateObj.name.trim() ? stateObj.name.trim() : 'Open'
  const teamObj = node.team as { key?: unknown; name?: unknown } | null | undefined
  const teamKey =
    typeof teamObj?.key === 'string' && teamObj.key.trim()
      ? teamObj.key.trim().toUpperCase()
      : undefined
  const teamName =
    typeof teamObj?.name === 'string' && teamObj.name.trim() ? teamObj.name.trim() : undefined
  const labelsConn = node.labels as { nodes?: unknown } | null | undefined
  const labels = Array.isArray(labelsConn?.nodes)
    ? labelsConn.nodes
        .map((l) =>
          l && typeof l === 'object' && typeof (l as { name?: unknown }).name === 'string'
            ? String((l as { name: string }).name).trim()
            : '',
        )
        .filter(Boolean)
    : []
  const priority =
    typeof node.priorityLabel === 'string' &&
    node.priorityLabel.trim() &&
    node.priorityLabel.trim().toLowerCase() !== 'no priority'
      ? node.priorityLabel.trim()
      : mapLinearPriority(node.priority)
  const creatorObj = node.creator as { name?: unknown } | null | undefined
  const author =
    typeof creatorObj?.name === 'string' && creatorObj.name.trim()
      ? creatorObj.name.trim()
      : undefined
  const assigneeObj = node.assignee as { name?: unknown } | null | undefined
  const assignee =
    typeof assigneeObj?.name === 'string' && assigneeObj.name.trim()
      ? assigneeObj.name.trim()
      : undefined
  const updatedAt =
    typeof node.updatedAt === 'string' && node.updatedAt.trim() ? node.updatedAt.trim() : undefined

  return {
    provider: 'linear',
    identifier,
    title,
    body,
    url,
    state,
    labels,
    ...(priority ? { priority } : {}),
    ...(teamKey ? { teamKey } : {}),
    ...(teamName ? { teamName } : {}),
    ...(author ? { author } : {}),
    ...(assignee ? { assignee } : {}),
    ...(updatedAt ? { updatedAt } : {}),
  }
}

function matchesSearchQuery(issue: ExternalIssueItem, query: string): boolean {
  const needle = query.trim().toLowerCase()
  if (!needle) return true
  return (
    issue.identifier.toLowerCase().includes(needle) ||
    issue.title.toLowerCase().includes(needle) ||
    issue.body.toLowerCase().includes(needle) ||
    issue.labels.some((l) => l.toLowerCase().includes(needle)) ||
    (issue.repo?.toLowerCase().includes(needle) ?? false) ||
    (issue.teamKey?.toLowerCase().includes(needle) ?? false) ||
    (issue.teamName?.toLowerCase().includes(needle) ?? false)
  )
}

const GH_ISSUE_JSON_FIELDS = 'number,title,body,url,state,labels,author,assignees,updatedAt'

const LINEAR_LIST_QUERY = `
query SuperAgentListIssues($first: Int!, $filter: IssueFilter) {
  issues(first: $first, filter: $filter, orderBy: updatedAt) {
    nodes {
      identifier
      title
      description
      url
      priority
      priorityLabel
      updatedAt
      state { name type }
      team { key name }
      labels { nodes { name } }
      creator { name }
      assignee { name }
    }
  }
}
`

const LINEAR_GET_QUERY = `
query SuperAgentGetIssue($id: String!) {
  issue(id: $id) {
    identifier
    title
    description
    url
    priority
    priorityLabel
    updatedAt
    state { name type }
    team { key name }
    labels { nodes { name } }
    creator { name }
    assignee { name }
  }
}
`

export function createExternalIssuesService(
  opts?: ExternalIssuesServiceOptions,
): ExternalIssuesService {
  const cacheTtlMs = Math.max(0, opts?.cacheTtlMs ?? DEFAULT_CACHE_TTL_MS)
  const timeoutMs = Math.max(1000, opts?.timeoutMs ?? DEFAULT_TIMEOUT_MS)
  const rawGithubConcurrency = opts?.githubConcurrency
  const githubConcurrency =
    typeof rawGithubConcurrency === 'number' && Number.isFinite(rawGithubConcurrency)
      ? Math.max(1, Math.floor(rawGithubConcurrency))
      : DEFAULT_GITHUB_CONCURRENCY
  const now = opts?.now ?? (() => Date.now())
  const exec = opts?.exec ?? defaultExec
  const fetchFn = opts?.fetchFn ?? fetch
  const getLinearApiKey =
    opts?.linearApiKey ??
    (() => process.env.LINEAR_API_KEY?.trim() || process.env.SA_LINEAR_API_KEY?.trim() || undefined)

  const listCache = new Map<
    string,
    {
      expiresAt: number
      cachedAt: number
      issues: ExternalIssueItem[]
      providers: ExternalIssueProviderStatus[]
    }
  >()
  const detailCache = new Map<string, { expiresAt: number; issue: ExternalIssueItem }>()

  async function fetchGithubIssuesForRepos(
    repos: string[],
    query: string,
    limit: number,
  ): Promise<{ issues: ExternalIssueItem[]; status: ExternalIssueProviderStatus }> {
    if (repos.length === 0) {
      return {
        issues: [],
        status: {
          provider: 'github',
          available: true,
          authenticated: true,
          notice:
            'No GitHub repository bound to the selected project(s). Bind a GitHub repo in Settings → Projects.',
        },
      }
    }
    const perRepoLimit = Math.max(10, Math.min(MAX_LIMIT, limit))
    type GithubRepoFetchOutcome =
      | { kind: 'ok'; issues: ExternalIssueItem[] }
      | { kind: 'notice'; notice: string }
      | { kind: 'fatal'; status: ExternalIssueProviderStatus }
      | { kind: 'skipped' }

    let fatalStatus: ExternalIssueProviderStatus | undefined

    const outcomes = await mapWithConcurrency<string, GithubRepoFetchOutcome>(
      repos,
      githubConcurrency,
      async (repo) => {
        if (fatalStatus) return { kind: 'skipped' }
        const args = [
          'issue',
          'list',
          '--repo',
          repo,
          '--state',
          'open',
          '--limit',
          String(perRepoLimit),
          '--json',
          GH_ISSUE_JSON_FIELDS,
        ]
        if (query) {
          args.push(`--search=${query}`)
        }
        const res = await exec('gh', args, timeoutMs)
        if (res.enoent) {
          const status: ExternalIssueProviderStatus = {
            provider: 'github',
            available: false,
            authenticated: false,
            notice: 'GitHub CLI (gh) is not installed. Install it and run `gh auth login`.',
          }
          fatalStatus ??= status
          return { kind: 'fatal', status }
        }
        if (res.timedOut) {
          return { kind: 'notice', notice: `GitHub issue fetch timed out for ${repo}.` }
        }
        if (res.exitCode !== 0) {
          const errText = res.stderr.trim()
          if (isGhUnauthenticatedError(errText)) {
            const status: ExternalIssueProviderStatus = {
              provider: 'github',
              available: true,
              authenticated: false,
              notice: 'GitHub CLI (gh) is not authenticated. Run `gh auth login`.',
            }
            fatalStatus ??= status
            return { kind: 'fatal', status }
          }
          return {
            kind: 'notice',
            notice: errText.slice(0, 240) || `Unable to list GitHub issues for ${repo}.`,
          }
        }
        try {
          const parsed = JSON.parse(res.stdout) as unknown
          const repoIssues: ExternalIssueItem[] = []
          if (Array.isArray(parsed)) {
            for (const raw of parsed) {
              if (raw && typeof raw === 'object') {
                const item = parseGithubIssueRecord(raw as Record<string, unknown>, repo)
                if (item) repoIssues.push(item)
              }
            }
          }
          return { kind: 'ok', issues: repoIssues }
        } catch {
          return {
            kind: 'notice',
            notice: `Failed to parse GitHub issues response for ${repo}.`,
          }
        }
      },
    )

    const allIssues: ExternalIssueItem[] = []
    let notice: string | undefined

    for (const outcome of outcomes) {
      if (outcome.kind === 'fatal') {
        return { issues: [], status: outcome.status }
      }
      if (outcome.kind === 'notice') {
        notice = outcome.notice
        continue
      }
      if (outcome.kind === 'ok') {
        allIssues.push(...outcome.issues)
      }
    }

    return {
      issues: allIssues,
      status: {
        provider: 'github',
        available: true,
        authenticated: true,
        ...(notice ? { notice } : {}),
      },
    }
  }

  async function fetchLinearIssues(
    teamKeys: string[],
    query: string,
    limit: number,
  ): Promise<{ issues: ExternalIssueItem[]; status: ExternalIssueProviderStatus }> {
    const apiKey = getLinearApiKey()
    if (!apiKey) {
      return {
        issues: [],
        status: {
          provider: 'linear',
          available: true,
          authenticated: false,
          notice: 'LINEAR_API_KEY is not configured on the Hub.',
        },
      }
    }
    if (teamKeys.length === 0) {
      return {
        issues: [],
        status: {
          provider: 'linear',
          available: true,
          authenticated: true,
          notice:
            'No Linear team key bound to the selected project(s). Bind a Linear team key in Settings → Projects.',
        },
      }
    }
    const filter: Record<string, unknown> = {
      state: { type: { nin: ['completed', 'canceled'] } },
      team: { key: { in: teamKeys } },
    }
    if (query) {
      filter.or = [
        { title: { containsIgnoreCase: query } },
        { description: { containsIgnoreCase: query } },
      ]
    }
    const controller = new AbortController()
    const timer = setTimeout(() => controller.abort(), timeoutMs)
    try {
      const resp = await fetchFn(LINEAR_GRAPHQL_URL, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          authorization: apiKey,
        },
        body: JSON.stringify({
          query: LINEAR_LIST_QUERY,
          variables: { first: Math.min(MAX_LIMIT, limit), filter },
        }),
        signal: controller.signal,
      })
      if (resp.status === 401 || resp.status === 403) {
        return {
          issues: [],
          status: {
            provider: 'linear',
            available: true,
            authenticated: false,
            notice: 'Linear API rejected the configured LINEAR_API_KEY.',
          },
        }
      }
      if (!resp.ok) {
        return {
          issues: [],
          status: {
            provider: 'linear',
            available: true,
            authenticated: true,
            notice: `Linear API returned HTTP ${resp.status}.`,
          },
        }
      }
      const json = (await resp.json()) as {
        data?: { issues?: { nodes?: unknown[] } }
        errors?: { message?: string }[]
      }
      if (json.errors?.length) {
        return {
          issues: [],
          status: {
            provider: 'linear',
            available: true,
            authenticated: true,
            notice: json.errors[0]?.message || 'Linear GraphQL query failed.',
          },
        }
      }
      const nodes = json.data?.issues?.nodes ?? []
      const issues: ExternalIssueItem[] = []
      for (const n of nodes) {
        if (n && typeof n === 'object') {
          const parsed = parseLinearIssueNode(n as Record<string, unknown>)
          if (parsed) issues.push(parsed)
        }
      }
      return {
        issues,
        status: {
          provider: 'linear',
          available: true,
          authenticated: true,
        },
      }
    } catch (e) {
      return {
        issues: [],
        status: {
          provider: 'linear',
          available: true,
          authenticated: true,
          notice: e instanceof Error ? e.message : 'Failed to reach Linear API.',
        },
      }
    } finally {
      clearTimeout(timer)
    }
  }

  return {
    clearCache() {
      listCache.clear()
      detailCache.clear()
    },

    async list(input: ListExternalIssuesInput): Promise<ExternalIssueListResult> {
      const source = input.source ?? 'all'
      const query = (input.query ?? '').trim()
      const limit = Math.max(1, Math.min(MAX_LIMIT, Math.floor(input.limit ?? DEFAULT_LIMIT)))
      const scopedProjects = resolveScopedProjects(input.projects, input.project)

      const repos = [
        ...new Set(
          scopedProjects.map(resolveProjectGithubRepo).filter((r): r is string => Boolean(r)),
        ),
      ].sort()
      const teamKeys = [
        ...new Set(
          scopedProjects
            .map((p) => normalizeLinearTeamKey(p.linearTeamKey))
            .filter((k): k is string => Boolean(k)),
        ),
      ].sort()

      const cacheKey = JSON.stringify({ source, repos, teamKeys, query, limit })
      const ts = now()
      if (!input.refresh && cacheTtlMs > 0) {
        const hit = listCache.get(cacheKey)
        if (hit && hit.expiresAt > ts) {
          return {
            issues: hit.issues.map((i) => ({ ...i, labels: [...i.labels] })),
            providers: hit.providers.map((p) => ({ ...p })),
            cachedAt: hit.cachedAt,
            fromCache: true,
          }
        }
      }

      const wantGithub = source === 'all' || source === 'github'
      const wantLinear = source === 'all' || source === 'linear'

      const [ghRes, linearRes] = await Promise.all([
        wantGithub ? fetchGithubIssuesForRepos(repos, query, limit) : Promise.resolve(null),
        wantLinear ? fetchLinearIssues(teamKeys, query, limit) : Promise.resolve(null),
      ])

      const providers: ExternalIssueProviderStatus[] = []
      const combined: ExternalIssueItem[] = []
      if (ghRes) {
        providers.push(ghRes.status)
        combined.push(...ghRes.issues)
      }
      if (linearRes) {
        providers.push(linearRes.status)
        combined.push(...linearRes.issues)
      }

      const filtered = query ? combined.filter((i) => matchesSearchQuery(i, query)) : combined
      filtered.sort((a, b) => (b.updatedAt ?? '').localeCompare(a.updatedAt ?? ''))
      const sliced = filtered.slice(0, limit)

      if (cacheTtlMs > 0) {
        setBoundedCache(
          listCache,
          cacheKey,
          {
            expiresAt: ts + cacheTtlMs,
            cachedAt: ts,
            issues: sliced,
            providers,
          },
          MAX_LIST_CACHE_ENTRIES,
          ts,
        )
      }

      return {
        issues: sliced.map((i) => ({ ...i, labels: [...i.labels] })),
        providers: providers.map((p) => ({ ...p })),
        cachedAt: ts,
        fromCache: false,
      }
    },

    async get(input: GetExternalIssueInput) {
      const parsedRef = parseIssueReferenceString(input.ref, input.source)
      if (!parsedRef) {
        return {
          ok: false,
          status: 400,
          error: `unrecognized issue reference "${input.ref}" (expected e.g. ENG-142, #418, owner/repo#418, or a GitHub/Linear issue URL)`,
        }
      }

      const scopedProjects = resolveScopedProjects(input.projects, input.project)
      if (parsedRef.provider === 'github') {
        const boundRepos = scopedProjects
          .map(resolveProjectGithubRepo)
          .filter((r): r is string => Boolean(r))
        const boundRepoSet = new Set(boundRepos.map((r) => r.toLowerCase()))
        const repo = parsedRef.repo ?? boundRepos[0]
        if (!repo) {
          return {
            ok: false,
            status: 400,
            error:
              'cannot resolve GitHub repository for issue reference; pass owner/repo#num or bind a GitHub repo to your project',
          }
        }
        if (!input.allowUnbound && !boundRepoSet.has(repo.toLowerCase())) {
          return {
            ok: false,
            status: 403,
            error: `GitHub repository "${repo}" is not bound to any configured project`,
          }
        }
        const cacheKey = `github:${repo.toLowerCase()}#${parsedRef.number}`
        const ts = now()
        if (!input.refresh && cacheTtlMs > 0) {
          const hit = detailCache.get(cacheKey)
          if (hit && hit.expiresAt > ts) {
            return {
              ok: true,
              issue: { ...hit.issue, labels: [...hit.issue.labels] },
              fromCache: true,
            }
          }
        }
        const res = await exec(
          'gh',
          [
            'issue',
            'view',
            String(parsedRef.number),
            '--repo',
            repo,
            '--json',
            GH_ISSUE_JSON_FIELDS,
          ],
          timeoutMs,
        )
        if (res.enoent) {
          return {
            ok: false,
            status: 503,
            error: 'GitHub CLI (gh) is not installed on the Hub.',
          }
        }
        if (res.timedOut) {
          return {
            ok: false,
            status: 504,
            error: `gh issue view timed out for ${repo}#${parsedRef.number}`,
          }
        }
        if (res.exitCode !== 0) {
          const errText = res.stderr.trim()
          if (isGhUnauthenticatedError(errText)) {
            return { ok: false, status: 401, error: 'GitHub CLI (gh) is not authenticated.' }
          }
          return {
            ok: false,
            status: /not found|could not resolve/i.test(errText) ? 404 : 502,
            error:
              errText.slice(0, 240) || `Unable to fetch GitHub issue ${repo}#${parsedRef.number}`,
          }
        }
        try {
          const raw = JSON.parse(res.stdout) as Record<string, unknown>
          const issue = parseGithubIssueRecord(raw, repo)
          if (!issue) {
            return { ok: false, status: 502, error: 'Failed to parse GitHub issue response.' }
          }
          if (cacheTtlMs > 0) {
            setBoundedCache(
              detailCache,
              cacheKey,
              { expiresAt: ts + cacheTtlMs, issue },
              MAX_DETAIL_CACHE_ENTRIES,
              ts,
            )
          }
          return { ok: true, issue: { ...issue, labels: [...issue.labels] }, fromCache: false }
        } catch {
          return { ok: false, status: 502, error: 'Failed to parse GitHub issue JSON.' }
        }
      }

      // Linear issue detail
      const boundTeamKeys = new Set(
        scopedProjects
          .map((p) => normalizeLinearTeamKey(p.linearTeamKey))
          .filter((k): k is string => Boolean(k)),
      )
      if (!input.allowUnbound && !boundTeamKeys.has(parsedRef.teamKey)) {
        return {
          ok: false,
          status: 403,
          error: `Linear team "${parsedRef.teamKey}" is not bound to any configured project`,
        }
      }
      const cacheKey = `linear:${parsedRef.identifier.toLowerCase()}`
      const ts = now()
      if (!input.refresh && cacheTtlMs > 0) {
        const hit = detailCache.get(cacheKey)
        if (hit && hit.expiresAt > ts) {
          return {
            ok: true,
            issue: { ...hit.issue, labels: [...hit.issue.labels] },
            fromCache: true,
          }
        }
      }
      const apiKey = getLinearApiKey()
      if (!apiKey) {
        return {
          ok: false,
          status: 503,
          error: 'LINEAR_API_KEY is not configured on the Hub.',
        }
      }
      const controller = new AbortController()
      const timer = setTimeout(() => controller.abort(), timeoutMs)
      try {
        const resp = await fetchFn(LINEAR_GRAPHQL_URL, {
          method: 'POST',
          headers: {
            'content-type': 'application/json',
            authorization: apiKey,
          },
          body: JSON.stringify({
            query: LINEAR_GET_QUERY,
            variables: { id: parsedRef.identifier },
          }),
          signal: controller.signal,
        })
        if (resp.status === 401 || resp.status === 403) {
          return {
            ok: false,
            status: 401,
            error: 'Linear API rejected the configured LINEAR_API_KEY.',
          }
        }
        if (!resp.ok) {
          return { ok: false, status: 502, error: `Linear API returned HTTP ${resp.status}.` }
        }
        const json = (await resp.json()) as {
          data?: { issue?: Record<string, unknown> | null }
          errors?: { message?: string }[]
        }
        if (json.errors?.length && !json.data?.issue) {
          const msg = json.errors[0]?.message || 'Linear issue not found.'
          return {
            ok: false,
            status: /not found|entity not found/i.test(msg) ? 404 : 502,
            error: msg,
          }
        }
        if (!json.data?.issue) {
          return {
            ok: false,
            status: 404,
            error: `Linear issue ${parsedRef.identifier} not found.`,
          }
        }
        const issue = parseLinearIssueNode(json.data.issue)
        if (!issue) {
          return { ok: false, status: 502, error: 'Failed to parse Linear issue response.' }
        }
        if (
          !input.allowUnbound &&
          issue.teamKey &&
          !boundTeamKeys.has(issue.teamKey.toUpperCase())
        ) {
          return {
            ok: false,
            status: 403,
            error: `Linear team "${issue.teamKey}" is not bound to any configured project`,
          }
        }
        if (cacheTtlMs > 0) {
          setBoundedCache(
            detailCache,
            cacheKey,
            { expiresAt: ts + cacheTtlMs, issue },
            MAX_DETAIL_CACHE_ENTRIES,
            ts,
          )
        }
        return { ok: true, issue: { ...issue, labels: [...issue.labels] }, fromCache: false }
      } catch (e) {
        return {
          ok: false,
          status: 502,
          error: e instanceof Error ? e.message : 'Failed to reach Linear API.',
        }
      } finally {
        clearTimeout(timer)
      }
    },
  }
}

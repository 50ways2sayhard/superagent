// Workspace browsing (`fs/*`) and terminal session management routes.
import {
  externalIssueMatchKey,
  type ExternalIssueItem,
  type ExternalIssueLinkedTicket,
  type ExternalIssueProvider,
} from '../../protocol/external-issues.ts'
import {
  commitGitChanges,
  createPr,
  getGitFileDiff,
  getGitStatus,
  getPrStatus,
  listDirectories,
  listFsEntries,
  listGitCommits,
  listGithubRepos,
  listGitRefs,
  listPrReviewThreads,
  mergePr,
  pushGitBranch,
  readFilePreview,
  replyToPrReviewThread,
  revertGitFile,
  searchFiles,
  setPrReviewThreadResolved,
  stageGitFiles,
  unstageGitFiles,
  writeFileContent,
} from '../fs-browse.ts'
import { canGlobalDebug, fail, type ClientApiDeps, type RouteDef } from './types.ts'

function buildLinkedTicketsIndex(
  d: ClientApiDeps,
  user: Parameters<typeof canGlobalDebug>[0],
): {
  byKey: Map<string, ExternalIssueLinkedTicket[]>
  byUrl: Map<string, ExternalIssueLinkedTicket[]>
} {
  const tickets = d.inspect.tickets({
    ...(canGlobalDebug(user) ? {} : { initiator: user.login }),
    includeArchived: false,
  })
  const byKey = new Map<string, ExternalIssueLinkedTicket[]>()
  const byUrl = new Map<string, ExternalIssueLinkedTicket[]>()
  for (const t of tickets) {
    if (!t.externalIssue) continue
    const entry: ExternalIssueLinkedTicket = {
      ticketId: t.id,
      shortName: t.shortName,
      phase: t.phase,
      ...(t.title ? { title: t.title } : {}),
    }
    const key = externalIssueMatchKey(t.externalIssue)
    const keyList = byKey.get(key) ?? []
    keyList.push(entry)
    byKey.set(key, keyList)

    const urlKey = t.externalIssue.url.trim().toLowerCase()
    const urlList = byUrl.get(urlKey) ?? []
    urlList.push(entry)
    byUrl.set(urlKey, urlList)
  }
  return { byKey, byUrl }
}

function attachLinkedTickets(
  issue: ExternalIssueItem,
  index: ReturnType<typeof buildLinkedTicketsIndex>,
): ExternalIssueItem {
  const matched = new Map<string, ExternalIssueLinkedTicket>()
  const byUrl = index.byUrl.get(issue.url.trim().toLowerCase()) ?? []
  for (const t of byUrl) matched.set(t.ticketId, t)
  // For GitHub issues, prefer URL match so `#12` in repo A does not collide with `#12` in repo B;
  // fall back to provider+identifier match when no URL collision is possible (e.g. Linear `ENG-142`).
  if (issue.provider === 'linear' || !issue.repo) {
    const byKey = index.byKey.get(externalIssueMatchKey(issue)) ?? []
    for (const t of byKey) matched.set(t.ticketId, t)
  }
  if (matched.size === 0) return issue
  return { ...issue, linkedTickets: [...matched.values()] }
}

function resolveExtraDiffRoots(
  d: ClientApiDeps,
  user: { login: string; admin: boolean },
  b: Record<string, unknown> | undefined,
): string[] {
  if (user.admin) return []
  const rawPlanId = b?.planId
  const planId =
    typeof rawPlanId === 'number' && Number.isInteger(rawPlanId) && rawPlanId > 0
      ? rawPlanId
      : undefined
  const ticketId =
    typeof b?.ticketId === 'string' && b.ticketId.trim() ? b.ticketId.trim() : undefined
  if (!planId && !ticketId) return []
  return d.queries.listAuthorizedDiffRoots(user, { planId, ticketId })
}

export const workspaceRoutes: Record<string, RouteDef> = {
  'terminal/sessions': {
    admin: true,
    run: async (d) => {
      if (!d.terminal) return fail(501, 'terminal_pty_unavailable')
      return { sessions: d.terminal.listSessions() }
    },
  },
  'terminal/sessions/list': {
    admin: true,
    run: async (d) => {
      if (!d.terminal) return fail(501, 'terminal_pty_unavailable')
      return { sessions: d.terminal.listSessions() }
    },
  },
  'terminal/sessions/create': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.terminal) return fail(501, 'terminal_pty_unavailable')
      const out = d.terminal.createSession({
        user,
        cwd: typeof b?.cwd === 'string' ? b.cwd : undefined,
        cols: typeof b?.cols === 'number' ? b.cols : undefined,
        rows: typeof b?.rows === 'number' ? b.rows : undefined,
        shell: typeof b?.shell === 'string' ? b.shell : undefined,
      })
      return 'error' in out ? fail(out.status, out.error) : out
    },
  },
  'terminal/sessions/delete': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.terminal) return fail(501, 'terminal_pty_unavailable')
      const id = typeof b?.sessionId === 'string' ? b.sessionId : ''
      if (!id) return fail(400, 'sessionId is required')
      if (!d.terminal.deleteSession(id, 'client_delete'))
        return fail(404, 'unknown terminal session')
      return { ok: true }
    },
  },
  'fs/dirs': {
    admin: true,
    run: async (_d, _u, b) => {
      const out = await listDirectories({
        path: typeof b?.path === 'string' ? b.path : undefined,
        showHidden: b?.showHidden === true,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/entries': {
    run: async (d, user, b) => {
      const out = await listFsEntries({
        path: typeof b?.path === 'string' ? b.path : undefined,
        showHidden: b?.showHidden === true,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/read': {
    run: async (d, user, b) => {
      const out = await readFilePreview({
        path: typeof b?.path === 'string' ? b.path : undefined,
        maxBytes: typeof b?.maxBytes === 'number' ? b.maxBytes : undefined,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/write': {
    run: async (d, user, b) => {
      const out = await writeFileContent({
        path: typeof b?.path === 'string' ? b.path : undefined,
        content: b?.content,
        expectedMtimeMs: typeof b?.expectedMtimeMs === 'number' ? b.expectedMtimeMs : undefined,
        force: b?.force === true,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      if ('error' in out) {
        const extra: Record<string, unknown> = {}
        if (out.code) extra.code = out.code
        if (out.currentMtimeMs !== undefined) extra.currentMtimeMs = out.currentMtimeMs
        if (out.currentSizeBytes !== undefined) extra.currentSizeBytes = out.currentSizeBytes
        return fail(out.status, out.error, Object.keys(extra).length ? extra : undefined)
      }
      return out
    },
  },
  'fs/search': {
    run: async (d, user, b) => {
      const out = await searchFiles({
        projects: d.projects ?? [],
        project: typeof b?.project === 'string' ? b.project : undefined,
        path: typeof b?.path === 'string' ? b.path : undefined,
        query: typeof b?.query === 'string' ? b.query : undefined,
        limit: typeof b?.limit === 'number' ? b.limit : undefined,
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/git-refs': {
    run: async (d, user, b) => {
      const out = await listGitRefs({
        path: typeof b?.path === 'string' ? b.path : undefined,
        query: typeof b?.query === 'string' ? b.query : undefined,
        limit: typeof b?.limit === 'number' ? b.limit : undefined,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
        extraAllowedRoots: resolveExtraDiffRoots(d, user, b),
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/git-commits': {
    run: async (d, user, b) => {
      const out = await listGitCommits({
        path: typeof b?.path === 'string' ? b.path : undefined,
        scope: typeof b?.scope === 'string' ? b.scope : undefined,
        baseRef: typeof b?.baseRef === 'string' ? b.baseRef : undefined,
        sourceRef: typeof b?.sourceRef === 'string' ? b.sourceRef : undefined,
        targetRef: typeof b?.targetRef === 'string' ? b.targetRef : undefined,
        query: typeof b?.query === 'string' ? b.query : undefined,
        limit: typeof b?.limit === 'number' ? b.limit : undefined,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
        extraAllowedRoots: resolveExtraDiffRoots(d, user, b),
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/git-status': {
    run: async (d, user, b) => {
      const out = await getGitStatus({
        path: typeof b?.path === 'string' ? b.path : undefined,
        scope: typeof b?.scope === 'string' ? b.scope : undefined,
        baseRef: typeof b?.baseRef === 'string' ? b.baseRef : undefined,
        sourceRef: typeof b?.sourceRef === 'string' ? b.sourceRef : undefined,
        targetRef: typeof b?.targetRef === 'string' ? b.targetRef : undefined,
        compareMode: typeof b?.compareMode === 'string' ? b.compareMode : undefined,
        commitSha: typeof b?.commitSha === 'string' ? b.commitSha : undefined,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
        extraAllowedRoots: resolveExtraDiffRoots(d, user, b),
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/diff': {
    run: async (d, user, b) => {
      const out = await getGitFileDiff({
        path: typeof b?.path === 'string' ? b.path : undefined,
        filePath: typeof b?.filePath === 'string' ? b.filePath : undefined,
        oldPath: typeof b?.oldPath === 'string' ? b.oldPath : undefined,
        scope: typeof b?.scope === 'string' ? b.scope : undefined,
        baseRef: typeof b?.baseRef === 'string' ? b.baseRef : undefined,
        sourceRef: typeof b?.sourceRef === 'string' ? b.sourceRef : undefined,
        targetRef: typeof b?.targetRef === 'string' ? b.targetRef : undefined,
        compareMode: typeof b?.compareMode === 'string' ? b.compareMode : undefined,
        commitSha: typeof b?.commitSha === 'string' ? b.commitSha : undefined,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
        extraAllowedRoots: resolveExtraDiffRoots(d, user, b),
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/git-stage': {
    admin: true,
    run: async (d, user, b) => {
      const out = await stageGitFiles({
        path: typeof b?.path === 'string' ? b.path : undefined,
        filePaths: Array.isArray(b?.filePaths)
          ? b.filePaths.filter((x: unknown): x is string => typeof x === 'string')
          : undefined,
        all: b?.all === true,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/git-unstage': {
    admin: true,
    run: async (d, user, b) => {
      const out = await unstageGitFiles({
        path: typeof b?.path === 'string' ? b.path : undefined,
        filePaths: Array.isArray(b?.filePaths)
          ? b.filePaths.filter((x: unknown): x is string => typeof x === 'string')
          : undefined,
        all: b?.all === true,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/git-revert': {
    admin: true,
    run: async (d, user, b) => {
      const out = await revertGitFile({
        path: typeof b?.path === 'string' ? b.path : undefined,
        filePath: typeof b?.filePath === 'string' ? b.filePath : undefined,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/git-commit': {
    admin: true,
    run: async (d, user, b) => {
      const out = await commitGitChanges({
        path: typeof b?.path === 'string' ? b.path : undefined,
        message: typeof b?.message === 'string' ? b.message : undefined,
        stageAll: b?.stageAll === true,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/git-push': {
    admin: true,
    run: async (d, user, b) => {
      const out = await pushGitBranch({
        path: typeof b?.path === 'string' ? b.path : undefined,
        remote: typeof b?.remote === 'string' ? b.remote : undefined,
        branch: typeof b?.branch === 'string' ? b.branch : undefined,
        setUpstream: typeof b?.setUpstream === 'boolean' ? b.setUpstream : undefined,
        force: b?.force === true,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  // Read-only PR & CI check status inspection for registered project repos
  // (mirrors `fs/git-status` / `fs/diff`: non-admin users are strictly scoped to
  // registered project directories via `allowHostPaths: user.admin`, and
  // `readonly_debug` tokens remain blocked by `READONLY_DEBUG_ALLOWED_ROUTES`).
  'fs/pr-status': {
    run: async (d, user, b) => {
      const out = await getPrStatus({
        path: typeof b?.path === 'string' ? b.path : undefined,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/pr-create': {
    admin: true,
    run: async (d, user, b) => {
      const out = await createPr({
        path: typeof b?.path === 'string' ? b.path : undefined,
        title: typeof b?.title === 'string' ? b.title : undefined,
        body: typeof b?.body === 'string' ? b.body : undefined,
        baseRef: typeof b?.baseRef === 'string' ? b.baseRef : undefined,
        draft: b?.draft === true,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/pr-merge': {
    admin: true,
    run: async (d, user, b) => {
      const explicitTicketId =
        typeof b?.ticketId === 'string' && b.ticketId.trim() ? b.ticketId.trim() : undefined
      const out = await mergePr({
        path: typeof b?.path === 'string' ? b.path : undefined,
        prNumber: typeof b?.prNumber === 'number' ? b.prNumber : undefined,
        method: typeof b?.method === 'string' ? b.method : undefined,
        deleteBranch: b?.deleteBranch === true,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
        checkUnfinishedTodos: (repoRoot) =>
          d.queries.findOpenTodosForRepoRoot(repoRoot, explicitTicketId),
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  // Read-only GitHub PR review thread inspection (mirrors `fs/pr-status`:
  // non-admin users are strictly scoped to registered project directories via
  // `allowHostPaths: user.admin`, and `readonly_debug` tokens remain blocked).
  'fs/pr-review-threads': {
    run: async (d, user, b) => {
      let prNumber: number | undefined
      if (b?.prNumber !== undefined) {
        if (typeof b.prNumber !== 'number' || !Number.isInteger(b.prNumber) || b.prNumber <= 0) {
          return fail(400, 'invalid prNumber')
        }
        prNumber = b.prNumber
      }
      const out = await listPrReviewThreads({
        path: typeof b?.path === 'string' ? b.path : undefined,
        prNumber,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/pr-review-reply': {
    admin: true,
    run: async (d, user, b) => {
      let prNumber: number | undefined
      if (b?.prNumber !== undefined) {
        if (typeof b.prNumber !== 'number' || !Number.isInteger(b.prNumber) || b.prNumber <= 0) {
          return fail(400, 'invalid prNumber')
        }
        prNumber = b.prNumber
      }
      const out = await replyToPrReviewThread({
        path: typeof b?.path === 'string' ? b.path : undefined,
        threadId: typeof b?.threadId === 'string' ? b.threadId : undefined,
        body: typeof b?.body === 'string' ? b.body : undefined,
        prNumber,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'fs/pr-review-resolve': {
    admin: true,
    run: async (d, user, b) => {
      let prNumber: number | undefined
      if (b?.prNumber !== undefined) {
        if (typeof b.prNumber !== 'number' || !Number.isInteger(b.prNumber) || b.prNumber <= 0) {
          return fail(400, 'invalid prNumber')
        }
        prNumber = b.prNumber
      }
      const out = await setPrReviewThreadResolved({
        path: typeof b?.path === 'string' ? b.path : undefined,
        threadId: typeof b?.threadId === 'string' ? b.threadId : undefined,
        resolved: typeof b?.resolved === 'boolean' ? b.resolved : undefined,
        prNumber,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'workspace/github-repos': {
    admin: true,
    run: async (_d, _u, b) => {
      let limit: number | undefined
      const rawLimit = typeof b?.limit === 'string' ? b.limit.trim() : b?.limit
      if (rawLimit !== undefined && rawLimit !== '') {
        const parsed =
          typeof rawLimit === 'number'
            ? rawLimit
            : typeof rawLimit === 'string' && /^\d+$/.test(rawLimit)
              ? Number(rawLimit)
              : NaN
        if (!Number.isSafeInteger(parsed) || parsed < 1) {
          return fail(400, 'limit must be a positive integer')
        }
        limit = parsed
      }
      const out = await listGithubRepos({
        query: typeof b?.query === 'string' ? b.query : undefined,
        limit,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
  'issues/list': {
    run: async (d, user, b) => {
      const rawSource = typeof b?.source === 'string' ? b.source.trim().toLowerCase() : 'all'
      if (rawSource !== 'all' && rawSource !== 'github' && rawSource !== 'linear') {
        return fail(400, 'source must be all, github, or linear')
      }
      let limit: number | undefined
      const rawLimit = typeof b?.limit === 'string' ? b.limit.trim() : b?.limit
      if (rawLimit !== undefined && rawLimit !== '') {
        const parsed =
          typeof rawLimit === 'number'
            ? rawLimit
            : typeof rawLimit === 'string' && /^\d+$/.test(rawLimit)
              ? Number(rawLimit)
              : NaN
        if (!Number.isSafeInteger(parsed) || parsed < 1) {
          return fail(400, 'limit must be a positive integer')
        }
        limit = parsed
      }
      const refresh = b?.refresh === true || b?.refresh === 'true' || b?.refresh === '1'
      if (!d.externalIssues) return fail(501, 'external_issues_unavailable')
      const result = await d.externalIssues.list({
        projects: d.projects ?? [],
        source: rawSource as 'all' | ExternalIssueProvider,
        project: typeof b?.project === 'string' ? b.project : undefined,
        query: typeof b?.query === 'string' ? b.query : undefined,
        limit,
        refresh,
      })
      const linkedIndex = buildLinkedTicketsIndex(d, user)
      return {
        ...result,
        issues: result.issues.map((issue) => attachLinkedTickets(issue, linkedIndex)),
      }
    },
  },
  'issues/detail': {
    run: async (d, user, b) => {
      const ref = typeof b?.ref === 'string' ? b.ref.trim() : ''
      if (!ref) return fail(400, 'ref is required')
      const rawSource = typeof b?.source === 'string' ? b.source.trim().toLowerCase() : ''
      if (rawSource && rawSource !== 'github' && rawSource !== 'linear') {
        return fail(400, 'source must be github or linear')
      }
      const refresh = b?.refresh === true || b?.refresh === 'true' || b?.refresh === '1'
      if (!d.externalIssues) return fail(501, 'external_issues_unavailable')
      const out = await d.externalIssues.get({
        projects: d.projects ?? [],
        ref,
        source: rawSource ? (rawSource as ExternalIssueProvider) : undefined,
        project: typeof b?.project === 'string' ? b.project : undefined,
        refresh,
        allowUnbound: user.admin,
      })
      if (!out.ok) return fail(out.status, out.error)
      const linkedIndex = buildLinkedTicketsIndex(d, user)
      return {
        issue: attachLinkedTickets(out.issue, linkedIndex),
        fromCache: out.fromCache,
      }
    },
  },
}

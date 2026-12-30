// Workspace browsing (`fs/*`) and terminal session management routes.
import {
  commitGitChanges,
  createPr,
  getGitFileDiff,
  getGitStatus,
  getPrStatus,
  listDirectories,
  listFsEntries,
  listGithubRepos,
  listGitRefs,
  mergePr,
  pushGitBranch,
  readFilePreview,
  revertGitFile,
  searchFiles,
  stageGitFiles,
  unstageGitFiles,
  writeFileContent,
} from '../fs-browse.ts'
import { fail, type ClientApiDeps, type RouteDef } from './types.ts'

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
  'fs/git-status': {
    run: async (d, user, b) => {
      const out = await getGitStatus({
        path: typeof b?.path === 'string' ? b.path : undefined,
        scope: typeof b?.scope === 'string' ? b.scope : undefined,
        baseRef: typeof b?.baseRef === 'string' ? b.baseRef : undefined,
        sourceRef: typeof b?.sourceRef === 'string' ? b.sourceRef : undefined,
        targetRef: typeof b?.targetRef === 'string' ? b.targetRef : undefined,
        compareMode: typeof b?.compareMode === 'string' ? b.compareMode : undefined,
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
}

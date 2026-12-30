// Workspace browsing (`fs/*`) and terminal session management routes.
import { existsSync } from 'node:fs'
import { resolve } from 'node:path'
import { expandHome } from '../../config/path.ts'
import { validateLaunchJson } from '../../protocol/preview.ts'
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

function resolvePreviewRoot(
  d: ClientApiDeps,
  user: { login: string; admin: boolean },
  b: Record<string, unknown> | undefined,
): { ok: true; rootPath: string } | { ok: false; status: number; error: string } {
  const rawPath =
    typeof b?.rootPath === 'string'
      ? b.rootPath.trim()
      : typeof b?.path === 'string'
        ? b.path.trim()
        : ''
  const rawProject = typeof b?.project === 'string' ? b.project.trim() : ''
  const localProjects = (d.projects ?? []).filter((p) => p.kind === 'local' && p.path?.trim())

  let candidate = ''
  if (rawPath) {
    candidate = resolve(expandHome(rawPath))
  } else if (rawProject) {
    const clean = rawProject.startsWith('@') ? rawProject.slice(1) : rawProject
    const hit = localProjects.find((p) => p.name === clean || p.id === clean)
    if (!hit?.path) return { ok: false, status: 404, error: `local project not found: ${clean}` }
    candidate = resolve(expandHome(hit.path.trim()))
  } else if (localProjects.length > 0 && localProjects[0].path) {
    candidate = resolve(expandHome(localProjects[0].path.trim()))
  }
  if (!candidate) return { ok: false, status: 400, error: 'rootPath or local project is required' }
  if (!existsSync(candidate))
    return { ok: false, status: 404, error: `directory not found: ${candidate}` }

  if (!user.admin) {
    const allowed = localProjects.some((p) => {
      const pRoot = resolve(expandHome(p.path!.trim()))
      return candidate === pRoot || candidate.startsWith(`${pRoot}/`)
    })
    if (!allowed) return { ok: false, status: 403, error: 'forbidden workspace path' }
  }
  return { ok: true, rootPath: candidate }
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
      const out = await mergePr({
        path: typeof b?.path === 'string' ? b.path : undefined,
        prNumber: typeof b?.prNumber === 'number' ? b.prNumber : undefined,
        method: typeof b?.method === 'string' ? b.method : undefined,
        deleteBranch: b?.deleteBranch === true,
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
  'preview/status': {
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_supervisor_unavailable')
      const root = resolvePreviewRoot(d, user, b)
      if (!root.ok) return fail(root.status, root.error)
      return d.preview.getWorkspaceSnapshot(root.rootPath)
    },
  },
  'preview/detect': {
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_supervisor_unavailable')
      const root = resolvePreviewRoot(d, user, b)
      if (!root.ok) return fail(root.status, root.error)
      return d.preview.detectServers(root.rootPath)
    },
  },
  'preview/config/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_supervisor_unavailable')
      const root = resolvePreviewRoot(d, user, b)
      if (!root.ok) return fail(root.status, root.error)
      if (b?.confirmed !== true) {
        return fail(
          400,
          'explicit user confirmation (confirmed: true) is required to write .superagent/launch.json',
        )
      }
      const validated = validateLaunchJson(b?.config ?? { version: 1, servers: b?.servers })
      if (!validated.ok) return fail(400, validated.error)
      const res = await d.preview.writeLaunchConfig(root.rootPath, validated.config)
      if (!res.ok) return fail(400, res.error)
      const snapshot = await d.preview.getWorkspaceSnapshot(root.rootPath)
      return { ok: true, configPath: res.configPath, snapshot }
    },
  },
  'preview/start': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_supervisor_unavailable')
      const root = resolvePreviewRoot(d, user, b)
      if (!root.ok) return fail(root.status, root.error)
      const name = typeof b?.name === 'string' ? b.name.trim() : ''
      if (!name) return fail(400, 'server name is required')
      const res = await d.preview.startServer(root.rootPath, name)
      if (!res.ok) return fail(400, res.error)
      const snapshot = await d.preview.getWorkspaceSnapshot(root.rootPath)
      return { ok: true, server: res.server, snapshot }
    },
  },
  'preview/stop': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_supervisor_unavailable')
      const root = resolvePreviewRoot(d, user, b)
      if (!root.ok) return fail(root.status, root.error)
      const name = typeof b?.name === 'string' ? b.name.trim() : ''
      if (!name) return fail(400, 'server name is required')
      const res = await d.preview.stopServer(root.rootPath, name)
      if (!res.ok) return fail(400, res.error)
      const snapshot = await d.preview.getWorkspaceSnapshot(root.rootPath)
      return { ok: true, server: res.server, snapshot }
    },
  },
  'preview/restart': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_supervisor_unavailable')
      const root = resolvePreviewRoot(d, user, b)
      if (!root.ok) return fail(root.status, root.error)
      const name = typeof b?.name === 'string' ? b.name.trim() : ''
      if (!name) return fail(400, 'server name is required')
      const res = await d.preview.restartServer(root.rootPath, name)
      if (!res.ok) return fail(400, res.error)
      const snapshot = await d.preview.getWorkspaceSnapshot(root.rootPath)
      return { ok: true, server: res.server, snapshot }
    },
  },
  'preview/logs': {
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_supervisor_unavailable')
      const root = resolvePreviewRoot(d, user, b)
      if (!root.ok) return fail(root.status, root.error)
      const name = typeof b?.name === 'string' ? b.name.trim() : ''
      if (!name) return fail(400, 'server name is required')
      const rawAfter = typeof b?.afterSeq === 'string' ? Number(b.afterSeq) : b?.afterSeq
      const rawLimit = typeof b?.limit === 'string' ? Number(b.limit) : b?.limit
      const logs = d.preview.getLogs(root.rootPath, name, {
        afterSeq: typeof rawAfter === 'number' && Number.isFinite(rawAfter) ? rawAfter : undefined,
        limit: typeof rawLimit === 'number' && Number.isFinite(rawLimit) ? rawLimit : undefined,
      })
      return { ok: true, rootPath: root.rootPath, name, logs }
    },
  },
  'preview/auto-verify': {
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_supervisor_unavailable')
      const root = resolvePreviewRoot(d, user, b)
      if (!root.ok) return fail(root.status, root.error)
      if (typeof b?.enabled !== 'boolean') return fail(400, 'enabled (boolean) is required')
      const enabled = d.preview.setAutoVerify(root.rootPath, b.enabled)
      return { ok: true, rootPath: root.rootPath, autoVerify: enabled }
    },
  },
  'preview/verify': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_supervisor_unavailable')
      const root = resolvePreviewRoot(d, user, b)
      if (!root.ok) return fail(root.status, root.error)
      const res = await d.preview.screenshot({
        rootPath: root.rootPath,
        url: typeof b?.url === 'string' ? b.url : undefined,
        serverName: typeof b?.name === 'string' ? b.name : undefined,
        fullPage: b?.fullPage === true,
      })
      if ('ok' in res && res.ok === false) return fail(400, res.error)
      const snapshot = await d.preview.getWorkspaceSnapshot(root.rootPath)
      return { ok: true, verification: res, snapshot }
    },
  },
}

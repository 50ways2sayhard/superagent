// Workspace browsing (`fs/*`) and terminal session management routes.
import {
  getGitFileDiff,
  getGitStatus,
  listDirectories,
  listFsEntries,
  readFilePreview,
  searchFiles,
} from '../fs-browse.ts'
import { fail, type RouteDef } from './types.ts'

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
  'fs/git-status': {
    run: async (d, user, b) => {
      const out = await getGitStatus({
        path: typeof b?.path === 'string' ? b.path : undefined,
        scope: typeof b?.scope === 'string' ? b.scope : undefined,
        baseRef: typeof b?.baseRef === 'string' ? b.baseRef : undefined,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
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
        scope: typeof b?.scope === 'string' ? b.scope : undefined,
        baseRef: typeof b?.baseRef === 'string' ? b.baseRef : undefined,
        projects: d.projects ?? [],
        allowHostPaths: user.admin,
      })
      return 'error' in out
        ? fail(out.status, out.error, out.code ? { code: out.code } : undefined)
        : out
    },
  },
}

// Preview & managed `.superagent/launch.json` dev-server lifecycle routes (`/api/v1/preview/*`).
import { realpath } from 'node:fs/promises'
import { resolve } from 'node:path'
import { validateLaunchConfig } from '../../config/launch.ts'
import { expandHome } from '../../config/path.ts'
import { isPathInside } from '../../hub/shared/path-guard.ts'
import { findProjectByRef } from '../../hub/shared/projects.ts'
import type { PreviewInteractAction } from '../../protocol/preview.ts'
import { fail, type ClientApiDeps, type RouteDef } from './types.ts'

export async function resolvePreviewWorkspaceRoot(
  d: ClientApiDeps,
  user: { login: string; admin: boolean },
  b: Record<string, unknown> | undefined,
): Promise<{ ok: true; root: string } | { ok: false; status: number; error: string }> {
  return resolveWorkspaceRoot(d, user, b)
}

async function resolveWorkspaceRoot(
  d: ClientApiDeps,
  user: { login: string; admin: boolean },
  b: Record<string, unknown> | undefined,
): Promise<{ ok: true; root: string } | { ok: false; status: number; error: string }> {
  const projects = d.projects ?? []
  const allowedRoots = projects
    .filter((p) => p.kind === 'local' && p.path?.trim())
    .map((p) => resolve(expandHome(p.path!.trim())))
  const rawProject = typeof b?.project === 'string' ? b.project.trim() : ''
  const rawPath =
    typeof b?.workspaceRoot === 'string' && b.workspaceRoot.trim()
      ? b.workspaceRoot.trim()
      : typeof b?.path === 'string' && b.path.trim()
        ? b.path.trim()
        : ''

  let candidate = ''
  if (rawPath) {
    candidate = resolve(expandHome(rawPath))
  } else if (rawProject) {
    const proj = findProjectByRef(projects, { id: rawProject, name: rawProject })
    if (proj?.kind === 'local' && proj.path?.trim()) {
      candidate = resolve(expandHome(proj.path.trim()))
    }
  } else if (allowedRoots.length > 0) {
    candidate = allowedRoots[0]
  }

  if (!candidate) {
    return { ok: false, status: 400, error: 'workspaceRoot or local project is required' }
  }
  let realCandidate: string
  try {
    realCandidate = await realpath(candidate)
  } catch {
    return { ok: false, status: 404, error: `workspace directory not found: ${candidate}` }
  }
  if (!user.admin) {
    const realRoots: string[] = []
    for (const r of allowedRoots) {
      try {
        realRoots.push(await realpath(r))
      } catch {
        // ignore missing roots
      }
    }
    if (!realRoots.some((r) => isPathInside(realCandidate, r))) {
      return {
        ok: false,
        status: 403,
        error: 'workspace path is outside configured local projects',
      }
    }
  }
  return { ok: true, root: realCandidate }
}

const VALID_INTERACT_ACTIONS = new Set<PreviewInteractAction>([
  'click',
  'fill',
  'type',
  'inspect_dom',
  'evaluate',
])

export const previewRoutes: Record<string, RouteDef> = {
  'preview/state': {
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_unavailable')
      const resolved = await resolveWorkspaceRoot(d, user, b)
      if (!resolved.ok) return fail(resolved.status, resolved.error)
      return d.preview.getSnapshot(resolved.root)
    },
  },
  'preview/detect': {
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_unavailable')
      const resolved = await resolveWorkspaceRoot(d, user, b)
      if (!resolved.ok) return fail(resolved.status, resolved.error)
      const detected = await d.preview.detectServers(resolved.root)
      return { workspaceRoot: resolved.root, detected }
    },
  },
  'preview/save-config': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_unavailable')
      const resolved = await resolveWorkspaceRoot(d, user, b)
      if (!resolved.ok) return fail(resolved.status, resolved.error)
      if (b?.confirmed !== true) {
        return fail(
          400,
          'explicit user confirmation (confirmed: true) is required to write .superagent/launch.json',
        )
      }
      const validated = await validateLaunchConfig(b?.config, resolved.root)
      if (!validated.ok) return fail(400, validated.error)
      try {
        return await d.preview.saveConfig(resolved.root, validated.config, {
          approveCommands: b?.approveCommands !== false,
        })
      } catch (err) {
        return fail(400, err instanceof Error ? err.message : String(err))
      }
    },
  },
  'preview/auto-verify': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_unavailable')
      const resolved = await resolveWorkspaceRoot(d, user, b)
      if (!resolved.ok) return fail(resolved.status, resolved.error)
      if (typeof b?.enabled !== 'boolean') {
        return fail(400, 'enabled (boolean) is required')
      }
      try {
        return await d.preview.setAutoVerify(resolved.root, b.enabled)
      } catch (err) {
        return fail(400, err instanceof Error ? err.message : String(err))
      }
    },
  },
  'preview/start': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_unavailable')
      const resolved = await resolveWorkspaceRoot(d, user, b)
      if (!resolved.ok) return fail(resolved.status, resolved.error)
      const server = typeof b?.server === 'string' ? b.server.trim() : ''
      if (!server) return fail(400, 'server is required')
      const alreadyApproved = await d.preview.isServerCommandApproved(resolved.root, server)
      if (!alreadyApproved && b?.confirmed !== true) {
        return fail(
          400,
          'explicit user confirmation (confirmed: true) is required before running a server command for the first time',
          { code: 'CONFIRMATION_REQUIRED' },
        )
      }
      const out = await d.preview.startServer(resolved.root, server, {
        approve: b?.confirmed === true,
      })
      return out.ok ? out : fail(out.status, out.error, { code: out.code })
    },
  },
  'preview/stop': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_unavailable')
      const resolved = await resolveWorkspaceRoot(d, user, b)
      if (!resolved.ok) return fail(resolved.status, resolved.error)
      const server = typeof b?.server === 'string' ? b.server.trim() : ''
      if (!server) return fail(400, 'server is required')
      const out = await d.preview.stopServer(resolved.root, server)
      return out.ok ? out : fail(out.status, out.error, { code: out.code })
    },
  },
  'preview/restart': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_unavailable')
      const resolved = await resolveWorkspaceRoot(d, user, b)
      if (!resolved.ok) return fail(resolved.status, resolved.error)
      const server = typeof b?.server === 'string' ? b.server.trim() : ''
      if (!server) return fail(400, 'server is required')
      const alreadyApproved = await d.preview.isServerCommandApproved(resolved.root, server)
      if (!alreadyApproved && b?.confirmed !== true) {
        return fail(
          400,
          'explicit user confirmation (confirmed: true) is required before running a server command for the first time',
          { code: 'CONFIRMATION_REQUIRED' },
        )
      }
      const out = await d.preview.restartServer(resolved.root, server, {
        approve: b?.confirmed === true,
      })
      return out.ok ? out : fail(out.status, out.error, { code: out.code })
    },
  },
  'preview/logs': {
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_unavailable')
      const resolved = await resolveWorkspaceRoot(d, user, b)
      if (!resolved.ok) return fail(resolved.status, resolved.error)
      const rawAfter = b?.afterSeq
      const afterSeq =
        typeof rawAfter === 'number' && Number.isSafeInteger(rawAfter) && rawAfter >= 0
          ? rawAfter
          : undefined
      const rawLimit = b?.limit
      const limit =
        typeof rawLimit === 'number' && Number.isSafeInteger(rawLimit) && rawLimit > 0
          ? rawLimit
          : undefined
      const server = typeof b?.server === 'string' && b.server.trim() ? b.server.trim() : undefined
      return d.preview.getLogs(resolved.root, { server, afterSeq, limit })
    },
  },
  'preview/logs/subscribe': {
    // WebSocket connections intercept this op in clientWs to push live `preview.log`
    // events; over plain HTTP return `subscribed: false` so clients fall back to polling.
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_unavailable')
      const resolved = await resolveWorkspaceRoot(d, user, b)
      if (!resolved.ok) return fail(resolved.status, resolved.error)
      return { workspaceRoot: resolved.root, subscribed: false }
    },
  },
  'preview/logs/unsubscribe': {
    run: async () => ({ unsubscribed: true }),
  },
  'preview/verify': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.preview) return fail(501, 'preview_unavailable')
      const resolved = await resolveWorkspaceRoot(d, user, b)
      if (!resolved.ok) return fail(resolved.status, resolved.error)
      const mode = typeof b?.mode === 'string' ? b.mode.trim() : 'screenshot'
      const url = typeof b?.url === 'string' && b.url.trim() ? b.url.trim() : undefined
      const server = typeof b?.server === 'string' && b.server.trim() ? b.server.trim() : undefined
      if (mode === 'console_logs') {
        return d.preview.consoleLogs({ workspaceRoot: resolved.root, url, server })
      }
      if (mode === 'interact') {
        const action =
          typeof b?.action === 'string' ? (b.action.trim() as PreviewInteractAction) : 'inspect_dom'
        if (!VALID_INTERACT_ACTIONS.has(action)) {
          return fail(400, `invalid interact action: ${action}`)
        }
        return d.preview.interact({
          workspaceRoot: resolved.root,
          url: url ?? '',
          action,
          selector: typeof b?.selector === 'string' ? b.selector : undefined,
          value: typeof b?.value === 'string' ? b.value : undefined,
          expression: typeof b?.expression === 'string' ? b.expression : undefined,
          viewportWidth:
            typeof b?.viewportWidth === 'number' && Number.isSafeInteger(b.viewportWidth)
              ? b.viewportWidth
              : undefined,
          viewportHeight:
            typeof b?.viewportHeight === 'number' && Number.isSafeInteger(b.viewportHeight)
              ? b.viewportHeight
              : undefined,
        })
      }
      return d.preview.screenshot({
        workspaceRoot: resolved.root,
        url,
        server,
        viewportWidth:
          typeof b?.viewportWidth === 'number' && Number.isSafeInteger(b.viewportWidth)
            ? b.viewportWidth
            : undefined,
        viewportHeight:
          typeof b?.viewportHeight === 'number' && Number.isSafeInteger(b.viewportHeight)
            ? b.viewportHeight
            : undefined,
      })
    },
  },
}

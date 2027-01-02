// Client API Gateway (`src/api/`): external HTTP + WebSocket surface for CLI & GUI clients.
// Zero direct SQLite access; delegates all state access to Hub services & `deps.queries`.
import type { IncomingMessage, ServerResponse } from 'node:http'
import type { Duplex } from 'node:stream'
import { upgradeRawWs, upgradeWs, type RawWsPeer } from '../protocol/ws.ts'
import { createExternalIssuesService } from '../adapters/issues/service.ts'
import { cliSource } from '../adapters/sources/cli.ts'
import { guiSource } from '../adapters/sources/gui.ts'
import { conversationRoutes } from './routes/conversation.ts'
import { diagnosticsRoutes } from './routes/diagnostics.ts'
import { governanceRoutes } from './routes/governance.ts'
import { hooksRoutes } from './routes/hooks.ts'
import { integrationRoutes } from './routes/integrations.ts'
import { planRoutes } from './routes/plans.ts'
import { previewRoutes, resolvePreviewWorkspaceRoot } from './routes/preview.ts'
import { hasSnoozeMutationParams, ticketRoutes } from './routes/tickets.ts'
import { workspaceRoutes } from './routes/workspace.ts'
import type { HubChangeEvent } from '../hub/engine/context.ts'
import type { User } from '../hub/store/users.ts'
import type {
  ClientApiDeps,
  ClientApiHandlers,
  ClientApiOptions,
  HubBuildInfo,
  RouteDef,
} from './routes/types.ts'

export type { ClientApiDeps, ClientApiHandlers, ClientApiOptions, HubBuildInfo, RouteDef }

const MAX_BODY = 20 << 20 // image attachments ride base64 inside JSON bodies (12 MiB decoded + base64/JSON overhead)

const CORS_HEADERS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, OPTIONS',
  'access-control-allow-headers': 'authorization, content-type',
}

const GET_ROUTES = new Set([
  'health',
  'whoami',
  'conversation',
  'conversation/export',
  'roles',
  'profiles',
  'main-session',
  'projects',
  'models',
  'tickets',
  'tickets/export',
  'tickets/todos',
  'tickets/checkpoints',
  'tickets/checkpoint-diff',
  'status',
  'usage',
  'metrics',
  'decision-log',
  'memories',
  'memories/detail',
  'why',
  'trace',
  'run',
  'run/stream',
  'context',
  'deliverables',
  'settings',
  'cron',
  'governance/summary',
  'hooks',
  'hooks/runs',
  'hooks/run-log',
  'integrations',
  'watches',
  'skills',
  'skills/file',
  'runtimes/probe',
  'messages',
  'fs/dirs',
  'fs/entries',
  'fs/read',
  'fs/search',
  'fs/git-status',
  'fs/git-refs',
  'fs/git-commits',
  'fs/diff',
  'workspace/github-repos',
  'issues/list',
  'issues/detail',
  'plans',
  'plans/detail',
  'plans/activity',
  'preview/state',
  'preview/detect',
  'preview/logs',
  'proposals',
  'questions',
  'snooze',
  'debug/doctor',
  'debug/journal',
  'debug/triggers',
  'debug/queues',
  'debug/ticket',
  'debug/assignment',
  'debug/archive',
  'debug/state',
  'debug/bundle',
])

// Strict route allowlist for `readonly_debug` tokens (no writes, no host fs reads, no terminal).
export const READONLY_DEBUG_ALLOWED_ROUTES = new Set([
  'whoami',
  'status',
  'tickets',
  'tickets/todos',
  'tickets/checkpoints',
  'why',
  'trace',
  'run',
  'usage',
  'metrics',
  'decision-log',
  'deliverables',
  'context',
  'plans',
  'plans/detail',
  'plans/activity',
  'roles',
  'profiles',
  'projects',
  'models',
  'main-session',
  'settings',
  'cron',
  'governance/summary',
  'hooks',
  'hooks/runs',
  'hooks/run-log',
  'integrations',
  'watches',
  'skills',
  'proposals',
  'questions',
  'snooze',
  'memories',
  'memories/detail',
  'debug/doctor',
  'debug/journal',
  'debug/triggers',
  'debug/queues',
  'debug/ticket',
  'debug/assignment',
  'debug/archive',
  'debug/state',
  'debug/bundle',
])

export const ROUTES: Record<string, RouteDef> = {
  ...governanceRoutes,
  ...hooksRoutes,
  ...integrationRoutes,
  ...conversationRoutes,
  ...ticketRoutes,
  ...planRoutes,
  ...previewRoutes,
  ...diagnosticsRoutes,
  ...workspaceRoutes,
}

export function createClientApi(deps: ClientApiDeps, opts?: ClientApiOptions): ClientApiHandlers {
  deps.ensureClientSource?.((deliver) => cliSource({ deliver }))
  deps.ensureClientSource?.((deliver) => guiSource({ deliver }))
  const overrides: Partial<ClientApiDeps> = {}
  if (opts?.terminal) overrides.terminal = opts.terminal
  if (opts?.externalIssues) {
    overrides.externalIssues = opts.externalIssues
  } else if (!deps.externalIssues) {
    overrides.externalIssues = createExternalIssuesService()
  }
  const resolvedDeps: ClientApiDeps =
    Object.keys(overrides).length > 0 ? Object.assign(Object.create(deps), overrides) : deps
  return {
    clientApi: clientApi(resolvedDeps),
    clientWs: clientWs(resolvedDeps),
    terminalWs: terminalWs(resolvedDeps),
  }
}

export function clientApi(d: ClientApiDeps) {
  return async (req: IncomingMessage, res: ServerResponse) => {
    const send = (status: number, body?: unknown) =>
      res
        .writeHead(
          status,
          body === undefined
            ? CORS_HEADERS
            : { ...CORS_HEADERS, 'content-type': 'application/json; charset=utf-8' },
        )
        .end(body === undefined ? undefined : JSON.stringify(body))
    if (req.method === 'OPTIONS') return send(204)
    const url = new URL(req.url ?? '/', 'http://localhost')
    const path = url.pathname.replace(/^\/api\/v1\//, '')
    if (path === 'health' && (req.method === 'GET' || req.method === 'POST')) {
      return send(200, { service: 'superagent-hub', ok: true, pid: process.pid, ...d.buildInfo })
    }
    if (path === 'integrations/auth/callback' && req.method === 'GET') {
      const sendHtml = (status: number, ok: boolean, title: string, message: string) => {
        const html = renderAuthCallbackHtml(ok, title, message)
        return res
          .writeHead(status, {
            'content-type': 'text/html; charset=utf-8',
            'cache-control': 'no-store',
            'referrer-policy': 'no-referrer',
            'x-content-type-options': 'nosniff',
          })
          .end(html)
      }
      if (!d.handleIntegrationAuthCallback) {
        return sendHtml(
          501,
          false,
          'Authorization Callback Unavailable',
          'Integration auth callbacks are not enabled on this hub.',
        )
      }
      const params: Record<string, string> = {}
      for (const [k, v] of url.searchParams.entries()) params[k] = v
      try {
        const result = await d.handleIntegrationAuthCallback({
          state: url.searchParams.get('state') ?? '',
          code: url.searchParams.get('code') ?? undefined,
          error: url.searchParams.get('error') ?? undefined,
          errorDescription: url.searchParams.get('error_description') ?? undefined,
          params,
        })
        return sendHtml(result.status, result.ok, result.title, result.message)
      } catch (e) {
        console.error('oauth callback failed', e)
        return sendHtml(
          500,
          false,
          'Authorization Error',
          'Internal error while completing authorization.',
        )
      }
    }
    const restDeleteMatch = path.match(/^terminal\/sessions\/([^/]+)$/)
    if (path === 'terminal/sessions' || (restDeleteMatch && req.method === 'DELETE')) {
      const auth2 = req.headers.authorization
      const user2 = d.users.authenticate(auth2?.startsWith('Bearer ') ? auth2.slice(7) : undefined)
      if (!user2) return send(401, { error: 'unknown or missing token' })
      if (!user2.admin) return send(403, { error: 'admin only' })
      if (!d.terminal) return send(501, { error: 'terminal_pty_unavailable' })
      const terminal = d.terminal
      if (path === 'terminal/sessions' && req.method === 'GET') {
        return send(200, { sessions: terminal.listSessions() })
      }
      if (path === 'terminal/sessions' && req.method === 'POST') {
        let restBody: any = {}
        try {
          restBody = await readJson(req)
        } catch {
          return send(400, { error: 'body must be JSON' })
        }
        const out = terminal.createSession({
          user: user2,
          cwd: typeof restBody.cwd === 'string' ? restBody.cwd : undefined,
          cols: typeof restBody.cols === 'number' ? restBody.cols : undefined,
          rows: typeof restBody.rows === 'number' ? restBody.rows : undefined,
          shell: typeof restBody.shell === 'string' ? restBody.shell : undefined,
        })
        return 'error' in out ? send(out.status, { error: out.error }) : send(200, out)
      }
      if (restDeleteMatch && req.method === 'DELETE') {
        const ok = terminal.deleteSession(restDeleteMatch[1], 'client_delete')
        if (!ok) return send(404, { error: 'unknown terminal session' })
        return send(200, { ok: true })
      }
      return send(405, { error: 'method not allowed' })
    }
    if (req.method !== 'POST' && !(req.method === 'GET' && GET_ROUTES.has(path)))
      return send(405, { error: 'method not allowed' })
    const auth = req.headers.authorization
    const user = d.users.authenticate(auth?.startsWith('Bearer ') ? auth.slice(7) : undefined)
    if (!user) return send(401, { error: 'unknown or missing token' })
    let body: any
    if (req.method === 'GET') {
      body = Object.fromEntries(url.searchParams.entries())
    } else {
      try {
        body = await readJson(req)
      } catch {
        return send(400, { error: 'body must be JSON' })
      }
    }
    try {
      const route = ROUTES[path]
      if (!route) return send(404, { error: 'no such endpoint' })
      if (user.scope === 'readonly_debug' && !READONLY_DEBUG_ALLOWED_ROUTES.has(path)) {
        return send(403, {
          error: 'readonly_debug token is restricted to read-only diagnostic endpoints',
        })
      }
      if (route.admin && !user.admin) return send(403, { error: 'admin only' })
      if (req.method === 'GET' && path === 'snooze' && hasSnoozeMutationParams(body)) {
        return send(405, { error: 'method not allowed' })
      }
      const out = await route.run(d, user, body)
      if (out && typeof out === 'object' && 'error' in out && 'status' in out) {
        const { status, ...payload } = out as { status: number; error: string } & Record<
          string,
          unknown
        >
        return send(status, payload)
      }
      return send(200, out)
    } catch (e) {
      console.error('client api failed', e)
      return send(500, { error: 'internal error' })
    }
  }
}

function parsePlanScopeId(to: string | undefined): number | undefined {
  if (!to) return undefined
  const m = /^plan:(\d+)$/.exec(to.trim())
  if (!m) return undefined
  const id = Number(m[1])
  return Number.isInteger(id) && id > 0 ? id : undefined
}

function canReceiveHubChange(d: ClientApiDeps, user: User, ev: HubChangeEvent): boolean {
  if (user.admin && user.scope !== 'readonly_debug') return true
  if (
    user.scope === 'readonly_debug' &&
    (ev.kind === 'conversation' || ev.kind === 'cli_message')
  ) {
    return false
  }
  if (ev.activity && !ev.ticketId) return false
  if (ev.ticketId) {
    const placement = d.queries.getTicketPlacement(ev.ticketId)
    if (!placement || placement.initiator !== user.login) return false
  }
  if (ev.proposalId) {
    const owned = d.proposalActor
      ? d.proposalActor(ev.proposalId) === user.login
      : Boolean(d.listProposals?.({ actor: user.login }).some((p) => p.id === ev.proposalId))
    if (!owned) return false
  }
  if (ev.questionId) {
    const owned = d.questionInitiator
      ? d.questionInitiator(ev.questionId) === user.login
      : Boolean(
          d.listQuestions?.({ initiator: user.login }).some((q) => q.questionId === ev.questionId),
        )
    if (!owned) return false
  }
  const planId = typeof ev.planId === 'number' ? ev.planId : parsePlanScopeId(ev.to)
  if (planId !== undefined) {
    const initiator = d.planInitiator?.(planId)
    if (!initiator || initiator !== user.login) return false
  }
  return true
}

export function clientWs(d: ClientApiDeps) {
  return (req: IncomingMessage, socket: Duplex, head: Buffer) => {
    const auth = req.headers.authorization
    const url = new URL(req.url ?? '/', 'http://localhost')
    const token =
      (auth?.startsWith('Bearer ') ? auth.slice(7) : undefined) ??
      url.searchParams.get('token') ??
      undefined
    const clientSessionId = url.searchParams.get('clientSessionId')?.trim() || undefined
    const user = d.users.authenticate(token)
    if (!user) {
      socket.end('HTTP/1.1 401 Unauthorized\r\n\r\n')
      return
    }
    let unsub: (() => void) | undefined
    let unsubUi: (() => void) | undefined
    let unsubPreviewLogs: (() => void) | undefined
    let closed = false
    let previewSubEpoch = 0
    let previewSubToken: string | undefined
    let previewSubRequestSeq = 0
    let pendingPreviewSub: { seq: number; token: string | undefined } | undefined
    upgradeWs(
      req,
      socket,
      head,
      async (peer, msg) => {
        const id = msg?.id
        const op = String(msg?.op ?? '')
        if (op === 'preview/logs/subscribe') {
          if (user.scope === 'readonly_debug') {
            return peer.send({
              id,
              ok: false,
              status: 403,
              error: 'readonly_debug token is restricted to read-only diagnostic endpoints',
            })
          }
          if (!d.preview?.subscribeLogs) {
            return peer.send({
              id,
              ok: false,
              status: 501,
              error: 'preview_log_stream_unavailable',
            })
          }
          const rawToken = typeof msg?.body?.token === 'string' ? msg.body.token.trim() : ''
          const subToken = rawToken.length > 0 ? rawToken : undefined
          const reqSeq = ++previewSubRequestSeq
          pendingPreviewSub = { seq: reqSeq, token: subToken }
          const resolved = await resolvePreviewWorkspaceRoot(d, user, msg?.body ?? {})
          if (pendingPreviewSub?.seq === reqSeq) {
            pendingPreviewSub = undefined
          }
          if (closed || reqSeq !== previewSubRequestSeq) {
            if (!closed) {
              peer.send({
                id,
                ok: true,
                data: {
                  workspaceRoot: resolved.ok ? resolved.root : '',
                  subscribed: false,
                },
              })
            }
            return
          }
          if (!resolved.ok) {
            return peer.send({ id, ok: false, status: resolved.status, error: resolved.error })
          }
          const epoch = ++previewSubEpoch
          previewSubToken = subToken
          unsubPreviewLogs?.()
          unsubPreviewLogs = d.preview.subscribeLogs(resolved.root, (entry) => {
            if (closed || epoch !== previewSubEpoch) return
            peer.send({
              event: 'preview.log',
              workspaceRoot: resolved.root,
              entry,
            })
          })
          return peer.send({
            id,
            ok: true,
            data: { workspaceRoot: resolved.root, subscribed: true },
          })
        }
        if (op === 'preview/logs/unsubscribe') {
          const rawToken = typeof msg?.body?.token === 'string' ? msg.body.token.trim() : ''
          const reqToken = rawToken.length > 0 ? rawToken : undefined
          if (reqToken !== undefined) {
            const matchesActive = reqToken === previewSubToken
            const matchesPending =
              pendingPreviewSub !== undefined && reqToken === pendingPreviewSub.token
            if (!matchesActive && !matchesPending) {
              return peer.send({ id, ok: true, data: { unsubscribed: false } })
            }
            if (matchesActive) {
              previewSubEpoch++
              previewSubToken = undefined
              unsubPreviewLogs?.()
              unsubPreviewLogs = undefined
            }
            if (matchesPending) {
              previewSubRequestSeq++
              pendingPreviewSub = undefined
            }
            return peer.send({ id, ok: true, data: { unsubscribed: true } })
          }
          previewSubEpoch++
          previewSubRequestSeq++
          previewSubToken = undefined
          pendingPreviewSub = undefined
          unsubPreviewLogs?.()
          unsubPreviewLogs = undefined
          return peer.send({ id, ok: true, data: { unsubscribed: true } })
        }
        const route = ROUTES[op]
        if (!route) return peer.send({ id, ok: false, status: 404, error: 'no such endpoint' })
        if (user.scope === 'readonly_debug' && !READONLY_DEBUG_ALLOWED_ROUTES.has(op)) {
          return peer.send({
            id,
            ok: false,
            status: 403,
            error: 'readonly_debug token is restricted to read-only diagnostic endpoints',
          })
        }
        if (route.admin && !user.admin)
          return peer.send({ id, ok: false, status: 403, error: 'admin only' })
        try {
          const out = await route.run(d, user, msg?.body ?? {})
          if (out && typeof out === 'object' && 'error' in out && 'status' in out) {
            const { status, error, ...extra } = out as { status: number; error: string } & Record<
              string,
              unknown
            >
            peer.send({ id, ok: false, status, error, ...extra })
          } else {
            peer.send({ id, ok: true, data: out })
          }
        } catch {
          peer.send({ id, ok: false, status: 500, error: 'internal error' })
        }
      },
      () => {
        closed = true
        previewSubEpoch++
        previewSubRequestSeq++
        previewSubToken = undefined
        pendingPreviewSub = undefined
        unsub?.()
        unsubUi?.()
        unsubPreviewLogs?.()
        unsubPreviewLogs = undefined
      },
      (peer) => {
        unsub = d.subscribeChanges?.((ev) => {
          if (!canReceiveHubChange(d, user, ev)) return
          peer.send({
            event: 'hub.changed',
            kind: ev.kind,
            ...(ev.ticketId ? { ticketId: ev.ticketId } : {}),
            ...(typeof ev.planId === 'number' ? { planId: ev.planId } : {}),
            ...(ev.hookRunId ? { hookRunId: ev.hookRunId } : {}),
            ...(typeof ev.memoryId === 'number' ? { memoryId: ev.memoryId } : {}),
            ...(ev.proposalId ? { proposalId: ev.proposalId } : {}),
            ...(ev.questionId ? { questionId: ev.questionId } : {}),
            ...(ev.to ? { to: ev.to } : {}),
            ...(ev.activity ? { activity: ev.activity } : {}),
          })
        })
        if (clientSessionId && d.subscribeUiActions && user.scope !== 'readonly_debug') {
          unsubUi = d.subscribeUiActions(user.login, clientSessionId, (ev) => {
            peer.send({
              event: 'ui.action',
              ...ev,
            })
          })
        }
      },
    )
  }
}

export function terminalWs(d: ClientApiDeps) {
  return (req: IncomingMessage, socket: Duplex, head: Buffer) => {
    const auth = req.headers.authorization
    const url = new URL(req.url ?? '/', 'http://localhost')
    const token =
      (auth?.startsWith('Bearer ') ? auth.slice(7) : undefined) ??
      url.searchParams.get('token') ??
      undefined
    const user = d.users.authenticate(token)
    if (!user) {
      socket.end('HTTP/1.1 401 Unauthorized\r\n\r\n')
      return
    }
    if (!user.admin) {
      socket.end('HTTP/1.1 403 Forbidden\r\n\r\n')
      return
    }
    if (!d.terminal) {
      socket.end('HTTP/1.1 501 Not Implemented\r\n\r\n')
      return
    }
    const sessionId = url.searchParams.get('sessionId') ?? ''
    if (!sessionId) {
      socket.end('HTTP/1.1 400 Bad Request\r\n\r\n')
      return
    }
    if (!d.terminal.getSession(sessionId)) {
      socket.end('HTTP/1.1 404 Not Found\r\n\r\n')
      return
    }
    const terminal = d.terminal
    let peerRef: RawWsPeer | null = null
    upgradeRawWs(req, socket, head, {
      onBinary: (_peer, data) => terminal.handleBinary(sessionId, data),
      onText: (peer, msg) => {
        const reply = terminal.handleText(sessionId, msg)
        if (reply) peer.sendText(reply)
      },
      onClose: () => {
        if (peerRef) terminal.detachWs(sessionId, peerRef)
      },
      onOpen: (peer) => {
        peerRef = peer
        terminal.attachWs(sessionId, peer)
      },
    })
  }
}

function escapeHtml(raw: string): string {
  return raw
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;')
}

function renderAuthCallbackHtml(ok: boolean, title: string, message: string): string {
  const safeTitle = escapeHtml(title)
  const safeMessage = escapeHtml(message)
  const accent = ok ? '#10b981' : '#ef4444'
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>${safeTitle} - SuperAgent</title>
<style>
  body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center; background: #f7f8fa; color: #111827; }
  .card { max-width: 440px; width: calc(100% - 32px); background: #fff; border: 1px solid #e5e7eb; border-top: 4px solid ${accent}; border-radius: 12px; padding: 28px; box-shadow: 0 8px 24px rgba(0,0,0,0.06); }
  h1 { margin: 0 0 12px; font-size: 20px; }
  p { margin: 0; line-height: 1.6; color: #4b5563; word-break: break-word; }
</style>
</head>
<body>
  <div class="card">
    <h1>${safeTitle}</h1>
    <p>${safeMessage}</p>
  </div>
</body>
</html>`
}

async function readJson(req: IncomingMessage): Promise<unknown> {
  const chunks: Buffer[] = []
  let size = 0
  for await (const chunk of req) {
    size += chunk.length
    if (size > MAX_BODY) throw new Error('body too large')
    chunks.push(chunk)
  }
  return JSON.parse(Buffer.concat(chunks).toString() || '{}')
}

// Pure, self-contained helper logic for the `plugins/gitlab/` (`sa-ext/v1`) plugin.
// Zero imports outside Node built-ins so the plugin folder can be copied standalone.
import { execFile } from 'node:child_process'
import { timingSafeEqual } from 'node:crypto'

const SAFE_ENV_KEYS = [
  'PATH',
  'HOME',
  'USER',
  'XDG_CONFIG_HOME',
  'APPDATA',
  'LOCALAPPDATA',
  'GITLAB_HOST',
  'SSL_CERT_FILE',
  'NODE_EXTRA_CA_CERTS',
  'HTTP_PROXY',
  'HTTPS_PROXY',
  'NO_PROXY',
  'http_proxy',
  'https_proxy',
  'no_proxy',
]

export function normalizeHost(raw) {
  const input = typeof raw === 'string' && raw.trim() ? raw.trim() : 'gitlab.com'
  const withScheme = /^https?:\/\//i.test(input) ? input : `https://${input}`
  const parsed = new URL(withScheme)
  const origin = parsed.origin
  const host = parsed.host
  return {
    host,
    origin,
    apiBase: `${origin}/api/v4`,
  }
}

export function buildGlabEnv(baseEnv = process.env, host = 'gitlab.com') {
  const env = {}
  for (const key of SAFE_ENV_KEYS) {
    if (baseEnv[key] !== undefined) env[key] = baseEnv[key]
  }
  env.GITLAB_HOST = host
  return env
}

export function parseWatchedMrRef(raw) {
  if (typeof raw !== 'string') return null
  const m = /^([^!\s]+)!(\d+)$/.exec(raw.trim())
  if (!m) return null
  const projectPath = m[1].replace(/^\/+|\/+$/g, '')
  const mrIid = Number(m[2])
  if (!projectPath || !Number.isInteger(mrIid) || mrIid <= 0) return null
  return { projectPath, mrIid }
}

export function isEnoentError(err) {
  return Boolean(
    err && (err.code === 'ENOENT' || /ENOENT|not found/i.test(String(err.message ?? err))),
  )
}

export function isGlabAuthError(msg) {
  return /\b(401|403)\b|unauthorized|invalid[_ ]token|not logged in|no token|glab auth login|forbidden/i.test(
    String(msg ?? ''),
  )
}

export function glabBinaryPath(config = {}) {
  return typeof config.glabBinary === 'string' && config.glabBinary.trim()
    ? config.glabBinary.trim()
    : 'glab'
}

export function glabLoginCommand(config = {}) {
  const { host } = normalizeHost(config.host)
  return host === 'gitlab.com' ? 'glab auth login' : `glab auth login --hostname ${host}`
}

function headerValue(headers, name) {
  if (!headers || typeof headers !== 'object') return undefined
  const lower = name.toLowerCase()
  for (const [k, v] of Object.entries(headers)) {
    if (k.toLowerCase() !== lower) continue
    return Array.isArray(v) ? v[0] : v
  }
  return undefined
}

function safeEqual(a, b) {
  const ba = Buffer.from(String(a))
  const bb = Buffer.from(String(b))
  return ba.length === bb.length && timingSafeEqual(ba, bb)
}

function mentions(text, login) {
  const target = typeof login === 'string' ? login.trim() : ''
  if (!target || !text) return false
  const escaped = target.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
  return new RegExp(`(^|[^\\w-])@${escaped}(?![\\w-])`, 'i').test(text)
}

function eventAllowed(config, eventType) {
  const allowed = Array.isArray(config?.allowedEvents) ? config.allowedEvents : []
  if (allowed.length === 0) return true
  return allowed.includes('*') || allowed.includes(eventType)
}

function defaultExecGlab(bin, args, opts = {}) {
  return new Promise((resolve, reject) => {
    const child = execFile(
      bin,
      args,
      {
        env: opts.env,
        timeout: opts.timeoutMs ?? 15_000,
        maxBuffer: 4 * 1024 * 1024,
        shell: false,
      },
      (err, stdout, stderr) => {
        if (err) {
          reject(
            Object.assign(
              new Error(String(stderr || err.message || stdout || 'glab api failed').trim()),
              {
                code: err.code,
              },
            ),
          )
          return
        }
        resolve({ stdout: String(stdout ?? ''), stderr: String(stderr ?? '') })
      },
    )
    if (opts.stdinText !== undefined && child.stdin) {
      child.stdin.end(opts.stdinText, 'utf8')
    }
  })
}

export async function gitlabApiRequest({
  config = {},
  secrets = {},
  credentials = null,
  method = 'GET',
  endpoint,
  body,
  execGlab = defaultExecGlab,
  fetchImpl = fetch,
  baseEnv = process.env,
}) {
  const authMode =
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'glab'
  const { host, apiBase } = normalizeHost(config.host)
  const cleanEndpoint = String(endpoint ?? '').replace(/^\/+/, '')

  if (authMode === 'glab') {
    const bin = glabBinaryPath(config)
    const args = ['api', cleanEndpoint, '--hostname', host]
    let stdinText
    if (method.toUpperCase() !== 'GET') {
      args.push('-X', method.toUpperCase(), '-H', 'Content-Type: application/json')
      if (body !== undefined) {
        args.push('--input', '-')
        stdinText = JSON.stringify(body)
      }
    }
    try {
      const res = await execGlab(bin, args, {
        env: buildGlabEnv(baseEnv, host),
        timeoutMs: 15_000,
        stdinText,
      })
      const text = res.stdout.trim()
      return text ? JSON.parse(text) : {}
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err)
      if (isEnoentError(err)) {
        throw Object.assign(new Error(msg), {
          status: 503,
          setupRequired: true,
          retryable: false,
        })
      }
      if (isGlabAuthError(msg)) {
        throw Object.assign(new Error(msg), {
          status: 401,
          authRequired: true,
          retryable: false,
        })
      }
      throw Object.assign(new Error(msg), { status: 502, retryable: true })
    }
  }

  const vaultToken =
    credentials && typeof credentials.accessToken === 'string' && credentials.accessToken.trim()
      ? credentials.accessToken.trim()
      : ''
  const secretToken =
    secrets && typeof secrets.token === 'string' && secrets.token.trim() ? secrets.token.trim() : ''
  if (!vaultToken && !secretToken) {
    throw Object.assign(new Error('GitLab token is not configured'), {
      status: 401,
      authRequired: true,
      retryable: false,
    })
  }
  const headers = {
    accept: 'application/json',
    ...(vaultToken ? { authorization: `Bearer ${vaultToken}` } : { 'private-token': secretToken }),
    ...(body !== undefined ? { 'content-type': 'application/json' } : {}),
  }
  const res = await fetchImpl(`${apiBase}/${cleanEndpoint}`, {
    method: method.toUpperCase(),
    headers,
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
  })
  const text = await res.text()
  if (!res.ok) {
    const authReq = res.status === 401 || res.status === 403
    throw Object.assign(new Error(`GitLab API HTTP ${res.status}: ${text.slice(0, 300)}`), {
      status: res.status,
      authRequired: authReq,
      retryable: !authReq && (res.status === 429 || res.status >= 500),
    })
  }
  return text.trim() ? JSON.parse(text) : {}
}

export async function probeGitLab(config = {}, secrets = {}, credentials = null, opts = {}) {
  const authMode =
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'glab'
  if (authMode === 'webhook_only') {
    const hasSecret =
      typeof secrets?.webhookSecret === 'string' && secrets.webhookSecret.trim().length > 0
    if (!hasSecret && config.allowUnauthenticated !== true) {
      return {
        ok: false,
        mode: 'webhook_only',
        setupRequired: true,
        error: 'webhookSecret is not configured',
      }
    }
    return { ok: true, mode: 'webhook_only' }
  }
  try {
    const user = await gitlabApiRequest({
      config,
      secrets,
      credentials,
      method: 'GET',
      endpoint: 'user',
      execGlab: opts.execGlab,
      fetchImpl: opts.fetchImpl,
      baseEnv: opts.baseEnv,
    })
    return {
      ok: true,
      mode: authMode,
      username: typeof user?.username === 'string' ? user.username : undefined,
      name: typeof user?.name === 'string' ? user.name : undefined,
    }
  } catch (err) {
    return {
      ok: false,
      mode: authMode,
      error: err instanceof Error ? err.message : String(err),
      setupRequired: Boolean(err?.setupRequired),
      authRequired: Boolean(err?.authRequired),
    }
  }
}

export function normalizeGitLabWebhook(integrationId, headers, rawBody, config = {}, secrets = {}) {
  const secret = typeof secrets?.webhookSecret === 'string' ? secrets.webhookSecret.trim() : ''
  const allowUnauthenticated = config?.allowUnauthenticated === true
  if (secret) {
    const token = headerValue(headers, 'x-gitlab-token')
    if (typeof token !== 'string' || !safeEqual(token, secret)) {
      return { status: 401, body: { error: 'invalid x-gitlab-token' } }
    }
  } else if (!allowUnauthenticated) {
    return { status: 401, body: { error: 'webhookSecret is not configured' } }
  }
  let payload
  try {
    const text = Buffer.isBuffer(rawBody) ? rawBody.toString('utf8') : String(rawBody ?? '')
    const parsed = JSON.parse(text || '{}')
    payload =
      parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : { value: parsed }
  } catch {
    return { status: 400, body: { error: 'webhook body must be valid JSON' } }
  }

  const headerEvent = headerValue(headers, 'x-gitlab-event') ?? ''
  const objectKind = String(payload.object_kind ?? '')
  const projectPath = String(
    payload.project?.path_with_namespace ?? payload.repository?.name ?? '',
  ).trim()
  const actor = String(payload.user?.username ?? payload.user?.name ?? '').trim()
  const botLogin = typeof config.botLogin === 'string' ? config.botLogin.trim() : ''
  const emitChannelOnMention = config.emitChannelOnMention !== false
  const notices = []
  const channelEvents = []

  if (objectKind === 'merge_request' || headerEvent === 'Merge Request Hook') {
    const attrs = payload.object_attributes ?? {}
    const iid = Number(attrs.iid)
    const action = String(attrs.action ?? attrs.state ?? 'update')
    const state = String(attrs.state ?? '')
    const merged = state === 'merged' || action === 'merge'
    const closed = state === 'closed' || action === 'close'
    const eventType = merged ? 'merged' : closed ? 'closed' : `mr.${action}`
    const artifactRef = projectPath && iid ? `${projectPath}!${iid}` : undefined
    const threadId = artifactRef ? `gitlab:${integrationId}:${artifactRef}` : undefined
    if (eventAllowed(config, eventType)) {
      notices.push({
        dedupeKey: `mr:${artifactRef ?? 'unknown'}:${eventType}:${String(attrs.updated_at ?? attrs.last_commit?.id ?? '')}`,
        eventType,
        ...(artifactRef ? { artifactRef } : {}),
        ...(threadId ? { threadId } : {}),
        title: `GitLab MR ${artifactRef ?? ''} ${eventType}`.trim(),
        summary: String(attrs.title ?? attrs.url ?? eventType).slice(0, 500),
        ...(actor ? { actor } : {}),
        ...(merged ? { merged: true } : {}),
        preset: 'gitlab',
        payload,
      })
    }
    if ((merged || closed) && projectPath && Number.isInteger(iid) && iid > 0) {
      channelEvents.push({
        eventId: `mr-close:${projectPath}!${iid}:${eventType}:${String(attrs.updated_at ?? '')}`,
        kind: 'thread_closed',
        threadId: `${projectPath}!${iid}`,
        ...(attrs.url ? { threadUrl: String(attrs.url) } : {}),
        sender: { id: actor || 'gitlab', name: actor || 'gitlab', isBot: false },
        addressed: null,
        replyAddress: { projectPath, mrIid: iid },
        meta: { merged, title: attrs.title },
      })
    }
    return {
      status: 200,
      body: { ok: true, eventType, notices: notices.length, channelEvents: channelEvents.length },
      notices,
      channelEvents,
    }
  }

  if (objectKind === 'note' || headerEvent === 'Note Hook') {
    const attrs = payload.object_attributes ?? {}
    const mrIid = Number(payload.merge_request?.iid ?? 0)
    const issueIid = Number(payload.issue?.iid ?? 0)
    const noteText = String(attrs.note ?? '')
    const isSystem = attrs.system === true
    const artifactRef =
      projectPath && mrIid > 0
        ? `${projectPath}!${mrIid}`
        : projectPath && issueIid > 0
          ? `${projectPath}#${issueIid}`
          : undefined
    const threadId = artifactRef ? `gitlab:${integrationId}:${artifactRef}` : undefined
    if (!isSystem && (!botLogin || actor !== botLogin)) {
      if (eventAllowed(config, 'comment')) {
        notices.push({
          dedupeKey: `note:${String(attrs.id ?? '')}`,
          eventType: 'comment',
          ...(artifactRef ? { artifactRef } : {}),
          ...(threadId ? { threadId } : {}),
          title: `GitLab comment on ${(artifactRef ?? projectPath) || integrationId}`,
          summary: noteText.slice(0, 500),
          ...(actor ? { actor } : {}),
          preset: 'gitlab',
          payload,
        })
      }
      if (emitChannelOnMention && projectPath && mrIid > 0) {
        const isMention = mentions(noteText, botLogin)
        channelEvents.push({
          eventId: `note:${String(attrs.id ?? Date.now())}`,
          kind: 'message',
          threadId: `${projectPath}!${mrIid}`,
          ...(attrs.url ? { threadUrl: String(attrs.url) } : {}),
          sender: {
            id: actor || 'unknown',
            name: String(payload.user?.name ?? actor) || 'unknown',
            isBot: false,
          },
          addressed: isMention ? 'mention' : null,
          text: noteText,
          replyAddress: { projectPath, mrIid },
          meta: { noteId: attrs.id, title: payload.merge_request?.title },
        })
      }
    }
    return {
      status: 200,
      body: {
        ok: true,
        eventType: 'comment',
        notices: notices.length,
        channelEvents: channelEvents.length,
      },
      notices,
      channelEvents,
    }
  }

  if (objectKind === 'pipeline' || headerEvent === 'Pipeline Hook') {
    const attrs = payload.object_attributes ?? {}
    const status = String(attrs.status ?? 'unknown')
    const mrIid = Number(payload.merge_request?.iid ?? 0)
    const artifactRef =
      projectPath && mrIid > 0 ? `${projectPath}!${mrIid}` : projectPath || undefined
    const eventType =
      status === 'failed'
        ? 'pipeline_failed'
        : status === 'success'
          ? 'pipeline_succeeded'
          : `pipeline.${status}`
    if (eventAllowed(config, eventType)) {
      notices.push({
        dedupeKey: `pipeline:${String(attrs.id ?? '')}:${status}`,
        eventType,
        ...(artifactRef ? { artifactRef } : {}),
        ...(artifactRef ? { threadId: `gitlab:${integrationId}:${artifactRef}` } : {}),
        title: `GitLab pipeline ${status}${artifactRef ? ` (${artifactRef})` : ''}`,
        summary: `ref=${String(attrs.ref ?? '')} status=${status}`,
        ...(actor ? { actor } : {}),
        preset: 'gitlab',
        payload,
      })
    }
    return {
      status: 200,
      body: { ok: true, eventType, notices: notices.length },
      notices,
      channelEvents,
    }
  }

  const eventType = objectKind || headerEvent || 'event'
  if (eventAllowed(config, eventType)) {
    notices.push({
      dedupeKey: `${eventType}:${headerValue(headers, 'x-gitlab-event-uuid') ?? Date.now()}`,
      eventType,
      ...(projectPath
        ? { artifactRef: projectPath, threadId: `gitlab:${integrationId}:${projectPath}` }
        : {}),
      title: `GitLab ${eventType}`,
      summary: JSON.stringify(payload).slice(0, 400),
      ...(actor ? { actor } : {}),
      preset: 'gitlab',
      payload,
    })
  }
  return {
    status: 200,
    body: { ok: true, eventType, notices: notices.length },
    notices,
    channelEvents,
  }
}

export async function pollGitLabOnce(
  pollState,
  integrationId,
  config = {},
  secrets = {},
  credentials = null,
  opts = {},
) {
  const notices = []
  const channelEvents = []
  const botLogin = typeof config.botLogin === 'string' ? config.botLogin.trim() : ''
  const emitChannelOnMention = config.emitChannelOnMention !== false
  const targetMap = new Map()

  const watchedMrs = Array.isArray(config.watchedMrs) ? config.watchedMrs : []
  for (const rawRef of watchedMrs) {
    const parsed = parseWatchedMrRef(rawRef)
    if (!parsed) continue
    targetMap.set(`${parsed.projectPath}!${parsed.mrIid}`, { ...parsed, mr: null })
  }

  const projects = Array.isArray(config.projects) ? config.projects : []
  for (const rawProj of projects) {
    const projectPath = String(rawProj ?? '')
      .trim()
      .replace(/^\/+|\/+$/g, '')
    if (!projectPath) continue
    const list = await gitlabApiRequest({
      config,
      secrets,
      credentials,
      method: 'GET',
      endpoint: `projects/${encodeURIComponent(projectPath)}/merge_requests?order_by=updated_at&sort=desc&per_page=10`,
      execGlab: opts.execGlab,
      fetchImpl: opts.fetchImpl,
      baseEnv: opts.baseEnv,
    })
    if (Array.isArray(list)) {
      for (const mr of list) {
        const iid = Number(mr?.iid)
        if (Number.isInteger(iid) && iid > 0) {
          targetMap.set(`${projectPath}!${iid}`, { projectPath, mrIid: iid, mr })
        }
      }
    }
  }

  for (const [mrKey, target] of targetMap.entries()) {
    const mr =
      target.mr ??
      (await gitlabApiRequest({
        config,
        secrets,
        credentials,
        method: 'GET',
        endpoint: `projects/${encodeURIComponent(target.projectPath)}/merge_requests/${target.mrIid}`,
        execGlab: opts.execGlab,
        fetchImpl: opts.fetchImpl,
        baseEnv: opts.baseEnv,
      }))
    const notesRaw = await gitlabApiRequest({
      config,
      secrets,
      credentials,
      method: 'GET',
      endpoint: `projects/${encodeURIComponent(target.projectPath)}/merge_requests/${target.mrIid}/notes?sort=desc&per_page=10`,
      execGlab: opts.execGlab,
      fetchImpl: opts.fetchImpl,
      baseEnv: opts.baseEnv,
    })
    const notes = Array.isArray(notesRaw) ? notesRaw : []
    const maxNoteId = notes.reduce(
      (acc, n) => (typeof n?.id === 'number' && n.id > acc ? n.id : acc),
      0,
    )
    const state = String(mr?.state ?? '')
    const pipelineStatus = String(mr?.head_pipeline?.status ?? mr?.pipeline?.status ?? '')
    const prev = pollState.mrs.get(mrKey)

    if (!prev) {
      // Seed baseline silently to avoid emitting historical events on startup.
      pollState.mrs.set(mrKey, { state, pipelineStatus, lastNoteId: maxNoteId })
      continue
    }

    if (state !== prev.state && (state === 'merged' || state === 'closed')) {
      const merged = state === 'merged'
      const eventType = merged ? 'merged' : 'closed'
      if (eventAllowed(config, eventType)) {
        notices.push({
          dedupeKey: `poll:${mrKey}:${eventType}:${String(mr?.updated_at ?? '')}`,
          eventType,
          artifactRef: mrKey,
          threadId: `gitlab:${integrationId}:${mrKey}`,
          title: `GitLab MR ${mrKey} ${eventType}`,
          summary: String(mr?.title ?? eventType).slice(0, 500),
          ...(merged ? { merged: true } : {}),
          preset: 'gitlab',
          payload: mr,
        })
      }
      channelEvents.push({
        eventId: `poll-mr-close:${mrKey}:${eventType}:${String(mr?.updated_at ?? '')}`,
        kind: 'thread_closed',
        threadId: mrKey,
        ...(mr?.web_url ? { threadUrl: String(mr.web_url) } : {}),
        sender: {
          id: String(mr?.author?.username ?? 'gitlab'),
          name: String(mr?.author?.name ?? 'gitlab'),
          isBot: false,
        },
        addressed: null,
        replyAddress: { projectPath: target.projectPath, mrIid: target.mrIid },
        meta: { merged, title: mr?.title },
      })
    }

    if (pipelineStatus && pipelineStatus !== prev.pipelineStatus) {
      const eventType =
        pipelineStatus === 'failed'
          ? 'pipeline_failed'
          : pipelineStatus === 'success'
            ? 'pipeline_succeeded'
            : `pipeline.${pipelineStatus}`
      if (eventAllowed(config, eventType)) {
        notices.push({
          dedupeKey: `poll:${mrKey}:pipeline:${String(mr?.head_pipeline?.id ?? '')}:${pipelineStatus}`,
          eventType,
          artifactRef: mrKey,
          threadId: `gitlab:${integrationId}:${mrKey}`,
          title: `GitLab pipeline ${pipelineStatus} (${mrKey})`,
          summary: String(mr?.title ?? pipelineStatus).slice(0, 500),
          preset: 'gitlab',
          payload: mr?.head_pipeline ?? mr,
        })
      }
    }

    const newNotes = notes
      .filter((n) => typeof n?.id === 'number' && n.id > prev.lastNoteId && n?.system !== true)
      .sort((a, b) => a.id - b.id)
    for (const note of newNotes) {
      const author = String(note?.author?.username ?? '')
      if (botLogin && author === botLogin) continue
      const bodyText = String(note?.body ?? '')
      if (eventAllowed(config, 'comment')) {
        notices.push({
          dedupeKey: `poll-note:${mrKey}:${note.id}`,
          eventType: 'comment',
          artifactRef: mrKey,
          threadId: `gitlab:${integrationId}:${mrKey}`,
          title: `GitLab comment on ${mrKey}`,
          summary: bodyText.slice(0, 500),
          ...(author ? { actor: author } : {}),
          preset: 'gitlab',
          payload: note,
        })
      }
      if (emitChannelOnMention && mentions(bodyText, botLogin)) {
        channelEvents.push({
          eventId: `poll-note:${note.id}`,
          kind: 'message',
          threadId: mrKey,
          ...(mr?.web_url ? { threadUrl: String(mr.web_url) } : {}),
          sender: {
            id: author || 'unknown',
            name: String(note?.author?.name ?? author) || 'unknown',
            isBot: false,
          },
          addressed: 'mention',
          text: bodyText,
          replyAddress: { projectPath: target.projectPath, mrIid: target.mrIid },
          meta: { noteId: note.id, title: mr?.title },
        })
      }
    }

    pollState.mrs.set(mrKey, {
      state,
      pipelineStatus,
      lastNoteId: Math.max(prev.lastNoteId, maxNoteId),
    })
  }

  return { notices, channelEvents }
}

export async function postGitLabMrNote(
  config = {},
  secrets = {},
  credentials = null,
  address = {},
  body = '',
  opts = {},
) {
  const projectPath = typeof address?.projectPath === 'string' ? address.projectPath.trim() : ''
  const mrIid = Number(address?.mrIid)
  if (!projectPath || !Number.isInteger(mrIid) || mrIid <= 0) {
    throw Object.assign(
      new Error('invalid GitLab MR replyAddress (requires projectPath and mrIid)'),
      {
        status: 400,
        retryable: false,
      },
    )
  }
  const created = await gitlabApiRequest({
    config,
    secrets,
    credentials,
    method: 'POST',
    endpoint: `projects/${encodeURIComponent(projectPath)}/merge_requests/${mrIid}/notes`,
    body: { body: String(body ?? '') },
    execGlab: opts.execGlab,
    fetchImpl: opts.fetchImpl,
    baseEnv: opts.baseEnv,
  })
  return {
    ok: true,
    ...(created?.id !== undefined ? { externalMessageId: String(created.id) } : {}),
  }
}

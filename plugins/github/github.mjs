// Pure, self-contained helper logic for the `plugins/github/` (`sa-ext/v1`) plugin.
// Zero imports outside Node built-ins so the plugin folder can be copied standalone.
import { execFile } from 'node:child_process'
import { createHmac, timingSafeEqual } from 'node:crypto'

const SAFE_ENV_KEYS = [
  'PATH',
  'HOME',
  'USER',
  'XDG_CONFIG_HOME',
  'APPDATA',
  'LOCALAPPDATA',
  'GH_HOST',
  'GH_CONFIG_DIR',
  'SSL_CERT_FILE',
  'NODE_EXTRA_CA_CERTS',
  'HTTP_PROXY',
  'HTTPS_PROXY',
  'NO_PROXY',
  'http_proxy',
  'https_proxy',
  'no_proxy',
]

export function matchRepo(pattern, repo) {
  const p = String(pattern ?? '').trim()
  const r = String(repo ?? '').trim()
  if (!p || !r) return false
  if (p.endsWith('/*')) return r.startsWith(p.slice(0, -1))
  return p === r
}

export function isEnoentError(err) {
  return Boolean(
    err && (err.code === 'ENOENT' || /ENOENT|not found/i.test(String(err.message ?? err))),
  )
}

export function isGhAuthError(msg) {
  return /\b(401|403)\b|unauthorized|bad credentials|not logged into|gh auth login|no oauth token/i.test(
    String(msg ?? ''),
  )
}

export function ghBinaryPath(config = {}) {
  return typeof config.ghBinary === 'string' && config.ghBinary.trim()
    ? config.ghBinary.trim()
    : 'gh'
}

export function oauthBaseUrl(config = {}) {
  const raw =
    typeof config.oauthBaseUrl === 'string' && config.oauthBaseUrl.trim()
      ? config.oauthBaseUrl.trim()
      : 'https://github.com'
  return raw.replace(/\/+$/, '')
}

export function apiBaseUrl(config = {}) {
  const raw =
    typeof config.apiBaseUrl === 'string' && config.apiBaseUrl.trim()
      ? config.apiBaseUrl.trim()
      : 'https://api.github.com'
  return raw.replace(/\/+$/, '')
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

export function verifyGitHubSignature(secret, rawBody, signatureHeader) {
  const key = String(secret ?? '').trim()
  if (!key) return false
  if (typeof signatureHeader !== 'string' || !signatureHeader) return false
  const bodyBuf = Buffer.isBuffer(rawBody) ? rawBody : Buffer.from(String(rawBody ?? ''), 'utf8')
  const expected = `sha256=${createHmac('sha256', key).update(bodyBuf).digest('hex')}`
  return safeEqual(signatureHeader, expected)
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

function buildGhEnv(baseEnv = process.env) {
  const env = {}
  for (const key of SAFE_ENV_KEYS) {
    if (baseEnv[key] !== undefined) env[key] = baseEnv[key]
  }
  return env
}

function defaultExecGh(bin, args, opts = {}) {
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
              new Error(String(stderr || err.message || stdout || 'gh api failed').trim()),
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

export async function githubApiRequest({
  config = {},
  secrets = {},
  credentials = null,
  method = 'GET',
  endpoint,
  body,
  etag,
  execGh = defaultExecGh,
  fetchImpl = fetch,
  baseEnv = process.env,
}) {
  const authMode =
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'gh'
  const cleanEndpoint = String(endpoint ?? '').replace(/^\/+/, '')

  if (authMode === 'gh') {
    const bin = ghBinaryPath(config)
    const args = ['api', cleanEndpoint]
    let stdinText
    if (method.toUpperCase() !== 'GET') {
      args.push('-X', method.toUpperCase(), '--input', '-')
      stdinText = body !== undefined ? JSON.stringify(body) : '{}'
    }
    try {
      const res = await execGh(bin, args, {
        env: buildGhEnv(baseEnv),
        timeoutMs: 15_000,
        stdinText,
      })
      const text = res.stdout.trim()
      return { notModified: false, etag: undefined, data: text ? JSON.parse(text) : {} }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err)
      if (isEnoentError(err)) {
        throw Object.assign(new Error(msg), { status: 503, setupRequired: true, retryable: false })
      }
      if (isGhAuthError(msg)) {
        throw Object.assign(new Error(msg), { status: 401, authRequired: true, retryable: false })
      }
      throw Object.assign(new Error(msg), { status: 502, retryable: true })
    }
  }

  const vaultToken =
    credentials && typeof credentials.accessToken === 'string' && credentials.accessToken.trim()
      ? credentials.accessToken.trim()
      : ''
  const patToken =
    secrets && typeof secrets.token === 'string' && secrets.token.trim() ? secrets.token.trim() : ''
  const token = authMode === 'device_code' ? vaultToken || patToken : patToken || vaultToken
  if (!token) {
    throw Object.assign(new Error('GitHub token is not configured'), {
      status: 401,
      authRequired: true,
      retryable: false,
    })
  }
  const headers = {
    accept: 'application/vnd.github+json',
    authorization: `Bearer ${token}`,
    ...(etag ? { 'if-none-match': etag } : {}),
    ...(body !== undefined ? { 'content-type': 'application/json' } : {}),
  }
  const res = await fetchImpl(`${apiBaseUrl(config)}/${cleanEndpoint}`, {
    method: method.toUpperCase(),
    headers,
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
  })
  if (res.status === 304) {
    return { notModified: true, etag: res.headers.get('etag') || etag, data: null }
  }
  const text = await res.text()
  if (!res.ok) {
    const authReq = res.status === 401 || res.status === 403
    throw Object.assign(new Error(`GitHub API HTTP ${res.status}: ${text.slice(0, 300)}`), {
      status: res.status,
      authRequired: authReq,
      retryable: !authReq && (res.status === 429 || res.status >= 500),
    })
  }
  return {
    notModified: false,
    etag: res.headers.get('etag') || undefined,
    data: text.trim() ? JSON.parse(text) : {},
  }
}

export async function probeGitHub(config = {}, secrets = {}, credentials = null, opts = {}) {
  const authMode =
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'gh'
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
    const res = await githubApiRequest({
      config,
      secrets,
      credentials,
      method: 'GET',
      endpoint: 'user',
      execGh: opts.execGh,
      fetchImpl: opts.fetchImpl,
      baseEnv: opts.baseEnv,
    })
    return {
      ok: true,
      mode: authMode,
      login: typeof res.data?.login === 'string' ? res.data.login : undefined,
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

export function normalizeGitHubWebhook(integrationId, headers, rawBody, config = {}, secrets = {}) {
  const secret = typeof secrets?.webhookSecret === 'string' ? secrets.webhookSecret.trim() : ''
  const allowUnauthenticated = config?.allowUnauthenticated === true
  if (secret) {
    const sig = headerValue(headers, 'x-hub-signature-256')
    if (!verifyGitHubSignature(secret, rawBody, sig)) {
      return { status: 401, body: { error: 'invalid x-hub-signature-256' } }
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

  const ghEvent = headerValue(headers, 'x-github-event') ?? 'event'
  const delivery = headerValue(headers, 'x-github-delivery')
  const repo = String(payload.repository?.full_name ?? '').trim()
  const repos = Array.isArray(config.repos) ? config.repos.filter(Boolean) : []
  if (repos.length > 0 && (!repo || !repos.some((pat) => matchRepo(pat, repo)))) {
    return {
      status: 200,
      body: { ok: true, filtered: true, reason: 'out_of_scope', repo, notices: 0 },
      notices: [],
      channelEvents: [],
    }
  }

  const botLogin = typeof config.botLogin === 'string' ? config.botLogin.trim() : ''
  const notices = []
  const channelEvents = []

  if (ghEvent === 'issue_comment' && payload.action === 'created' && payload.comment) {
    const issue = payload.issue ?? {}
    const comment = payload.comment
    const actor = String(comment.user?.login ?? '').trim()
    if (botLogin && actor === botLogin) {
      return {
        status: 200,
        body: { ok: true, filtered: true, reason: 'self' },
        notices: [],
        channelEvents: [],
      }
    }
    const number = Number(issue.number)
    const artifactRef = repo && number ? `${repo}#${number}` : undefined
    const text = String(comment.body ?? '')
    if (eventAllowed(config, 'comment')) {
      notices.push({
        dedupeKey: delivery || `comment:${String(comment.id ?? '')}`,
        eventType: 'comment',
        ...(artifactRef ? { artifactRef, threadId: `github:${integrationId}:${artifactRef}` } : {}),
        title: `GitHub comment on ${artifactRef ?? repo}`,
        summary: text.slice(0, 500),
        ...(actor ? { actor } : {}),
        preset: 'github',
        payload,
      })
    }
    if (repo && Number.isInteger(number) && number > 0) {
      channelEvents.push({
        eventId: `comment:${String(comment.id ?? delivery ?? Date.now())}`,
        kind: 'message',
        threadId: `${repo}#${number}`,
        ...(issue.html_url ? { threadUrl: String(issue.html_url) } : {}),
        sender: {
          id: actor || 'unknown',
          name: actor || 'unknown',
          isBot: comment.user?.type === 'Bot',
        },
        addressed: mentions(text, botLogin) ? 'mention' : null,
        text,
        replyAddress: { repo, number },
        meta: { title: issue.title, url: comment.html_url, ...(delivery ? { delivery } : {}) },
      })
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

  if (ghEvent === 'pull_request' && payload.pull_request) {
    const pr = payload.pull_request
    const number = Number(pr.number)
    const action = String(payload.action ?? '')
    const merged = action === 'closed' && pr.merged === true
    const closed = action === 'closed'
    const eventType = merged ? 'merged' : closed ? 'closed' : `pr.${action}`
    const artifactRef = repo && number ? `${repo}#${number}` : undefined
    const actor = String(payload.sender?.login ?? '').trim()
    if (eventAllowed(config, eventType)) {
      notices.push({
        dedupeKey:
          delivery || `pr:${artifactRef ?? 'x'}:${eventType}:${String(pr.updated_at ?? '')}`,
        eventType,
        ...(artifactRef ? { artifactRef, threadId: `github:${integrationId}:${artifactRef}` } : {}),
        title: `GitHub PR ${artifactRef ?? ''} ${eventType}`.trim(),
        summary: String(pr.title ?? pr.html_url ?? eventType).slice(0, 500),
        ...(actor ? { actor } : {}),
        ...(merged ? { merged: true } : {}),
        preset: 'github',
        payload,
      })
    }
    if (closed && repo && Number.isInteger(number) && number > 0) {
      channelEvents.push({
        eventId: `pr-close:${repo}#${number}:${String(pr.closed_at ?? delivery ?? '')}`,
        kind: 'thread_closed',
        threadId: `${repo}#${number}`,
        ...(pr.html_url ? { threadUrl: String(pr.html_url) } : {}),
        sender: {
          id: actor || 'github',
          name: actor || 'github',
          isBot: payload.sender?.type === 'Bot',
        },
        addressed: null,
        replyAddress: { repo, number },
        meta: { merged, title: pr.title, url: pr.html_url },
      })
    }
    return {
      status: 200,
      body: { ok: true, eventType, notices: notices.length, channelEvents: channelEvents.length },
      notices,
      channelEvents,
    }
  }

  if (eventAllowed(config, ghEvent)) {
    notices.push({
      dedupeKey: delivery || `${ghEvent}:${Date.now()}`,
      eventType: ghEvent,
      ...(repo ? { artifactRef: repo, threadId: `github:${integrationId}:${repo}` } : {}),
      title: `GitHub ${ghEvent}`,
      summary: JSON.stringify(payload).slice(0, 400),
      ...(payload.sender?.login ? { actor: String(payload.sender.login) } : {}),
      preset: 'github',
      payload,
    })
  }
  return {
    status: 200,
    body: { ok: true, eventType: ghEvent, notices: notices.length },
    notices,
    channelEvents,
  }
}

export async function beginGitHubDeviceAuth(config = {}, fetchImpl = fetch) {
  const clientId = typeof config.oauthClientId === 'string' ? config.oauthClientId.trim() : ''
  if (!clientId) {
    throw Object.assign(
      new Error('oauthClientId is required for GitHub device_code authentication'),
      {
        status: 400,
        retryable: false,
      },
    )
  }
  const scope =
    typeof config.oauthScope === 'string' && config.oauthScope.trim()
      ? config.oauthScope.trim()
      : 'repo read:user'
  const res = await fetchImpl(`${oauthBaseUrl(config)}/login/device/code`, {
    method: 'POST',
    headers: { accept: 'application/json', 'content-type': 'application/json' },
    body: JSON.stringify({ client_id: clientId, scope }),
  })
  const data = await res.json()
  if (!res.ok || !data?.device_code || !data?.user_code || !data?.verification_uri) {
    throw Object.assign(
      new Error(
        String(data?.error_description || data?.error || `GitHub device flow HTTP ${res.status}`),
      ),
      { status: res.ok ? 400 : res.status, retryable: false },
    )
  }
  const expiresIn =
    typeof data.expires_in === 'number' && data.expires_in > 0 ? data.expires_in : 900
  return {
    deviceCode: String(data.device_code),
    userCode: String(data.user_code),
    verificationUrl: String(data.verification_uri),
    ...(data.verification_uri_complete
      ? { verificationUrlComplete: String(data.verification_uri_complete) }
      : {}),
    intervalSec: typeof data.interval === 'number' && data.interval > 0 ? data.interval : 5,
    expiresAt: Date.now() + expiresIn * 1_000,
  }
}

export async function pollGitHubDeviceAuth(session, config = {}, fetchImpl = fetch) {
  const clientId = typeof config.oauthClientId === 'string' ? config.oauthClientId.trim() : ''
  const res = await fetchImpl(`${oauthBaseUrl(config)}/login/oauth/access_token`, {
    method: 'POST',
    headers: { accept: 'application/json', 'content-type': 'application/json' },
    body: JSON.stringify({
      client_id: clientId,
      device_code: session.deviceCode,
      grant_type: 'urn:ietf:params:oauth:grant-type:device_code',
    }),
  })
  const data = await res.json()
  if (data?.access_token) {
    let accountLabel
    try {
      const userRes = await fetchImpl(`${apiBaseUrl(config)}/user`, {
        headers: {
          accept: 'application/vnd.github+json',
          authorization: `Bearer ${String(data.access_token)}`,
        },
      })
      if (userRes.ok) {
        const user = await userRes.json()
        if (typeof user?.login === 'string' && user.login.trim()) accountLabel = user.login.trim()
      }
    } catch {
      // best effort
    }
    return {
      status: 'completed',
      message: accountLabel
        ? `Signed in to GitHub (@${accountLabel})`
        : 'GitHub authorization completed',
      credentials: {
        accessToken: String(data.access_token),
        ...(typeof data.refresh_token === 'string' && data.refresh_token
          ? { refreshToken: data.refresh_token }
          : {}),
        ...(typeof data.token_type === 'string' && data.token_type
          ? { tokenType: data.token_type }
          : {}),
        ...(typeof data.scope === 'string' && data.scope ? { scope: data.scope } : {}),
        ...(accountLabel ? { accountLabel } : {}),
      },
    }
  }
  const errCode = String(data?.error ?? '')
  if (errCode === 'authorization_pending') {
    return {
      status: 'pending',
      intervalSec: session.intervalSec,
      message: 'Waiting for GitHub authorization confirmation',
    }
  }
  if (errCode === 'slow_down') {
    const nextInterval = (session.intervalSec || 5) + 5
    session.intervalSec = nextInterval
    return {
      status: 'pending',
      intervalSec: nextInterval,
      message: 'Polling too fast; backing off polling interval',
    }
  }
  if (errCode === 'expired_token') {
    return { status: 'expired', message: String(data?.error_description || 'Device code expired') }
  }
  if (errCode === 'access_denied') {
    return {
      status: 'denied',
      message: String(data?.error_description || 'Authorization denied by user'),
    }
  }
  return {
    status: 'error',
    message: String(data?.error_description || errCode || `GitHub OAuth HTTP ${res.status}`),
  }
}

export async function pollGitHubOnce(
  pollState,
  integrationId,
  config = {},
  secrets = {},
  credentials = null,
  opts = {},
) {
  const notices = []
  const channelEvents = []
  const repos = (Array.isArray(config.repos) ? config.repos : [])
    .map((r) => String(r ?? '').trim())
    .filter((r) => r && !r.includes('*') && r.includes('/'))

  for (const repo of repos) {
    const prevEtag = pollState.etags.get(repo)
    const res = await githubApiRequest({
      config,
      secrets,
      credentials,
      method: 'GET',
      endpoint: `repos/${repo}/pulls?state=all&sort=updated&direction=desc&per_page=10`,
      etag: prevEtag,
      execGh: opts.execGh,
      fetchImpl: opts.fetchImpl,
      baseEnv: opts.baseEnv,
    })
    if (res.etag) pollState.etags.set(repo, res.etag)
    if (res.notModified || !Array.isArray(res.data)) continue

    for (const pr of res.data) {
      const number = Number(pr?.number)
      if (!Number.isInteger(number) || number <= 0) continue
      const prKey = `${repo}#${number}`
      const state = String(pr?.state ?? '')
      const merged = Boolean(pr?.merged_at) || pr?.merged === true
      const prev = pollState.prs.get(prKey)
      if (!prev) {
        pollState.prs.set(prKey, { state, merged })
        continue
      }
      if (state === 'closed' && prev.state !== 'closed') {
        const eventType = merged ? 'merged' : 'closed'
        if (eventAllowed(config, eventType)) {
          notices.push({
            dedupeKey: `poll:${prKey}:${eventType}:${String(pr?.closed_at ?? pr?.updated_at ?? '')}`,
            eventType,
            artifactRef: prKey,
            threadId: `github:${integrationId}:${prKey}`,
            title: `GitHub PR ${prKey} ${eventType}`,
            summary: String(pr?.title ?? eventType).slice(0, 500),
            ...(merged ? { merged: true } : {}),
            preset: 'github',
            payload: pr,
          })
        }
        channelEvents.push({
          eventId: `poll-pr-close:${prKey}:${String(pr?.closed_at ?? pr?.updated_at ?? '')}`,
          kind: 'thread_closed',
          threadId: prKey,
          ...(pr?.html_url ? { threadUrl: String(pr.html_url) } : {}),
          sender: {
            id: String(pr?.user?.login ?? 'github'),
            name: String(pr?.user?.login ?? 'github'),
            isBot: false,
          },
          addressed: null,
          replyAddress: { repo, number },
          meta: { merged, title: pr?.title, url: pr?.html_url },
        })
      }
      pollState.prs.set(prKey, { state, merged })
    }
  }
  return { notices, channelEvents }
}

export async function postGitHubComment(
  config = {},
  secrets = {},
  credentials = null,
  address = {},
  body = '',
  opts = {},
) {
  const repo = typeof address?.repo === 'string' ? address.repo.trim() : ''
  const number = Number(address?.number)
  if (!repo || !Number.isInteger(number) || number <= 0) {
    throw Object.assign(new Error('invalid GitHub replyAddress (requires repo and number)'), {
      status: 400,
      retryable: false,
    })
  }
  const res = await githubApiRequest({
    config,
    secrets,
    credentials,
    method: 'POST',
    endpoint: `repos/${repo}/issues/${number}/comments`,
    body: { body: String(body ?? '') },
    execGh: opts.execGh,
    fetchImpl: opts.fetchImpl,
    baseEnv: opts.baseEnv,
  })
  return {
    ok: true,
    ...(res.data?.id !== undefined ? { externalMessageId: String(res.data.id) } : {}),
  }
}

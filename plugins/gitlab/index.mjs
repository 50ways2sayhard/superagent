// Standalone `sa-ext/v1` external process plugin for GitLab (glab CLI-first,
// zero-public-IP polling, Webhook transform, and bidirectional MR comments).
// Zero imports outside this folder + Node built-ins.
import { createInterface } from 'node:readline'
import {
  glabLoginCommand,
  normalizeGitLabWebhook,
  pollGitLabOnce,
  postGitLabMrNote,
  probeGitLab,
} from './gitlab.mjs'

const SA_EXT_PROTOCOL_VERSION = 'sa-ext/v1'
let integrationId = ''
let config = {}
let secrets = {}
let credentials = null
let dryRun = false
let stopping = false
let pollTimer
let polling = false
const pollState = { mrs: new Map() }

function sendFrame(obj) {
  process.stdout.write(`${JSON.stringify(obj)}\n`)
}

function sendNotification(method, params) {
  if (stopping) return
  sendFrame({ jsonrpc: '2.0', method, params })
}

function sendResult(id, result) {
  sendFrame({ jsonrpc: '2.0', id, result })
}

function sendError(id, code, message, data) {
  sendFrame({ jsonrpc: '2.0', id, error: { code, message, ...(data ? { data } : {}) } })
}

function updateStatus(state, detail, remediation) {
  sendNotification('status/update', {
    state,
    ...(detail ? { detail } : {}),
    ...(remediation ? { remediation } : {}),
  })
}

function installRemediation() {
  return {
    missing: ['glab'],
    installCommand: 'brew install glab',
    docUrl: 'https://gitlab.com/gitlab-org/cli',
    summary: 'Local glab CLI not found. Install glab or switch authMode to token or webhook_only.',
  }
}

function webhookRemediation() {
  return {
    missing: ['webhookSecret'],
    summary:
      'Configure webhookSecret (or explicitly enable allowUnauthenticated) for GitLab webhook_only mode.',
  }
}

function authRemediation() {
  return {
    loginCommand: glabLoginCommand(config),
    summary:
      'GitLab is not authorized or credentials have expired. Sign in and retry the health check.',
  }
}

function stopPolling() {
  if (pollTimer) {
    clearInterval(pollTimer)
    pollTimer = undefined
  }
}

function hasPollTargets() {
  const projects = Array.isArray(config.projects) ? config.projects.filter(Boolean) : []
  const watchedMrs = Array.isArray(config.watchedMrs) ? config.watchedMrs.filter(Boolean) : []
  return projects.length > 0 || watchedMrs.length > 0
}

async function runPollCycle() {
  if (stopping || polling || !hasPollTargets()) return
  polling = true
  try {
    const out = await pollGitLabOnce(pollState, integrationId, config, secrets, credentials)
    for (const n of out.notices) sendNotification('notice/emit', n)
    for (const ev of out.channelEvents) sendNotification('channel/event', ev)
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err)
    if (err?.setupRequired) {
      stopPolling()
      updateStatus('setup_required', msg, installRemediation())
    } else if (err?.authRequired) {
      stopPolling()
      updateStatus('auth_required', msg, authRemediation())
    } else {
      sendNotification('log', { level: 'warn', msg: `gitlab poll error: ${msg}` })
    }
  } finally {
    polling = false
  }
}

function startPollingIfConfigured() {
  stopPolling()
  const authMode =
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'glab'
  if (dryRun || authMode === 'webhook_only' || !hasPollTargets()) return
  const intervalSec = Number(config.pollIntervalSec ?? 60)
  if (!Number.isFinite(intervalSec) || intervalSec <= 0) return
  void runPollCycle()
  const intervalMs = Math.max(500, Math.floor(intervalSec * 1_000))
  pollTimer = setInterval(() => void runPollCycle(), intervalMs)
  pollTimer.unref()
}

function hasWebhookSecret() {
  return typeof secrets?.webhookSecret === 'string' && secrets.webhookSecret.trim().length > 0
}

function isWebhookTransformEnabled() {
  if (hasWebhookSecret()) return true
  const authMode =
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'glab'
  return authMode === 'webhook_only' && config.allowUnauthenticated === true
}

async function handleStartup() {
  const authMode =
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'glab'
  if (authMode === 'webhook_only') {
    if (hasWebhookSecret()) {
      updateStatus('connected', 'Webhook-only mode (token verification enabled)')
    } else if (config.allowUnauthenticated === true) {
      updateStatus('connected', 'Webhook-only mode (unauthenticated requests allowed)')
    } else {
      updateStatus(
        'setup_required',
        'Webhook-only mode requires webhookSecret (or allowUnauthenticated: true)',
        webhookRemediation(),
      )
    }
    return
  }
  const probe = await probeGitLab(config, secrets, credentials)
  if (stopping) return
  if (!probe.ok) {
    if (probe.setupRequired) {
      updateStatus('setup_required', probe.error || 'glab binary not found', installRemediation())
      return
    }
    if (probe.authRequired) {
      updateStatus(
        'auth_required',
        probe.error || 'glab authentication required',
        authRemediation(),
      )
      return
    }
    updateStatus('error', probe.error || 'GitLab probe failed')
    return
  }
  updateStatus(
    'connected',
    probe.mode === 'glab'
      ? `Local glab signed in${probe.username ? ` · @${probe.username}` : ''}`
      : `Signed in${probe.username ? ` · @${probe.username}` : ''}`,
  )
  startPollingIfConfigured()
}

async function handleRequest(msg) {
  const { id, method, params } = msg
  if (method === 'initialize') {
    integrationId =
      typeof params?.integrationId === 'string'
        ? params.integrationId
        : process.env.SA_INTEGRATION_ID || ''
    config = params?.config && typeof params.config === 'object' ? params.config : {}
    secrets = params?.secrets && typeof params.secrets === 'object' ? params.secrets : {}
    credentials =
      params?.credentials && typeof params.credentials === 'object' ? params.credentials : null
    dryRun = params?.dryRun === true
    sendResult(id, {
      protocolVersion: SA_EXT_PROTOCOL_VERSION,
      plugin: {
        name: 'gitlab',
        version: '1.0.0',
        sourceName: 'gitlab',
        humanChannel: false,
        display: {
          label: 'GitLab',
          avatar: 'lucide:git-merge',
          accentColor: '#FC6D26',
        },
      },
      capabilities: {
        channel: {
          inbound: true,
          outbound: true,
          supportsThreadReply: false,
          supportsStructuredQuestion: false,
        },
        notices: true,
        webhookTransform: isWebhookTransformEnabled(),
        artifactPatterns: [
          {
            regex: '^https?://[^/]+/(.+?)/-/merge_requests/(\\d+)',
            threadIdTemplate: 'gitlab:$integrationId:$1!$2',
          },
        ],
        auth: { modes: ['external_cli'] },
      },
    })
    return
  }

  if (method === 'initialized') {
    if (!dryRun) void handleStartup()
    return
  }

  if (method === 'auth/tokens_updated') {
    credentials =
      params &&
      typeof params === 'object' &&
      params.credentials &&
      typeof params.credentials === 'object'
        ? params.credentials
        : null
    return
  }

  if (method === 'health/check') {
    const probe = await probeGitLab(config, secrets, credentials)
    if (!probe.ok) {
      if (probe.setupRequired) {
        if (probe.mode === 'webhook_only') {
          sendResult(id, {
            ok: false,
            state: 'setup_required',
            summary:
              'GitLab webhookSecret is not configured (webhook ingestion is disabled in webhook_only mode). Set webhookSecret or enable allowUnauthenticated.',
            remediation: webhookRemediation(),
            details: {
              ...probe,
              webhookTransform: isWebhookTransformEnabled(),
              webhookSecretConfigured: hasWebhookSecret(),
            },
          })
          return
        }
        sendResult(id, {
          ok: false,
          state: 'setup_required',
          summary: `GitLab CLI not installed: ${probe.error || 'glab not found'}`,
          remediation: installRemediation(),
          details: probe,
        })
        return
      }
      if (probe.authRequired) {
        sendResult(id, {
          ok: false,
          state: 'auth_required',
          summary: `GitLab authentication failed: ${probe.error || 'auth required'}`,
          remediation: authRemediation(),
          details: probe,
        })
        return
      }
      sendResult(id, {
        ok: false,
        state: 'error',
        summary: `GitLab health check failed: ${probe.error || 'unknown error'}`,
        details: probe,
      })
      return
    }
    const summary =
      probe.mode === 'webhook_only'
        ? hasWebhookSecret()
          ? 'GitLab ready (webhook_only, token verification enabled)'
          : 'GitLab ready (webhook_only, unauthenticated requests allowed)'
        : `GitLab ready (${probe.mode}${probe.username ? ` · @${probe.username}` : ''})`
    sendResult(id, {
      ok: true,
      state: 'ok',
      summary,
      details: {
        ...probe,
        webhookTransform: isWebhookTransformEnabled(),
        webhookSecretConfigured: hasWebhookSecret(),
      },
    })
    return
  }

  if (method === 'webhook/handle') {
    const rawBody = Buffer.from(String(params?.bodyBase64 ?? ''), 'base64')
    const out = normalizeGitLabWebhook(
      integrationId,
      params?.headers ?? {},
      rawBody,
      config,
      secrets,
    )
    sendResult(id, out)
    return
  }

  if (method === 'channel/send') {
    try {
      const res = await postGitLabMrNote(
        config,
        secrets,
        credentials,
        params?.address ?? {},
        params?.body ?? '',
      )
      sendResult(id, res)
    } catch (err) {
      const status = typeof err?.status === 'number' ? err.status : 502
      const retryable =
        typeof err?.retryable === 'boolean' ? err.retryable : status >= 500 || status === 429
      const message = err instanceof Error ? err.message : String(err)
      if (err?.authRequired) updateStatus('auth_required', message, authRemediation())
      if (err?.setupRequired) updateStatus('setup_required', message, installRemediation())
      sendError(id, err?.authRequired ? -32003 : -32001, message, { status, retryable })
    }
    return
  }

  if (method === 'auth/begin') {
    const loginCommand = glabLoginCommand(config)
    sendResult(id, {
      mode: 'external_cli',
      sessionId: `glab-${Date.now()}`,
      loginCommand,
      message: 'Complete glab authentication in your terminal, then re-test the connection.',
    })
    return
  }

  if (method === 'auth/logout') {
    credentials = null
    sendResult(id, {
      ok: true,
      message:
        'Cleared Vault credentials. If using glab CLI mode, run glab auth logout in your terminal if needed.',
    })
    return
  }

  if (method === 'shutdown') {
    stopping = true
    stopPolling()
    sendResult(id, { ok: true })
    setImmediate(() => process.exit(0))
    return
  }

  if (id !== undefined && id !== null) {
    sendError(id, -32601, `method not found: ${method}`, { status: 404, retryable: false })
  }
}

const rl = createInterface({ input: process.stdin, crlfDelay: Infinity })
rl.on('line', (line) => {
  const trimmed = line.trim()
  if (!trimmed) return
  try {
    const msg = JSON.parse(trimmed)
    if (msg && typeof msg === 'object' && !Array.isArray(msg)) void handleRequest(msg)
  } catch {
    // ignore malformed frame
  }
})

rl.on('close', () => {
  if (stopping) return
  stopping = true
  stopPolling()
  process.exit(0)
})

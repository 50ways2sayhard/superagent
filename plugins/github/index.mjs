// Standalone `sa-ext/v1` external process plugin for GitHub (gh CLI, Device Flow OAuth
// backed by Hub Credential Vault, Webhook HMAC-SHA256 transform, ETag polling, and PR replies).
// Zero imports outside this folder + Node built-ins.
import { createInterface } from 'node:readline'
import {
  beginGitHubDeviceAuth,
  normalizeGitHubWebhook,
  pollGitHubDeviceAuth,
  pollGitHubOnce,
  postGitHubComment,
  probeGitHub,
} from './github.mjs'

const SA_EXT_PROTOCOL_VERSION = 'sa-ext/v1'
let integrationId = ''
let config = {}
let secrets = {}
let credentials = null
let dryRun = false
let stopping = false
let pollTimer
let polling = false
const pollState = { etags: new Map(), prs: new Map() }
const deviceSessions = new Map()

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
    missing: ['gh'],
    installCommand: 'brew install gh',
    docUrl: 'https://cli.github.com',
    summary: '未找到本机 gh 命令，请先安装或切换为 device_code / token / webhook_only 模式。',
  }
}

function webhookRemediation() {
  return {
    missing: ['webhookSecret'],
    summary:
      '未配置 webhookSecret（webhook_only 模式下默认关闭 Webhook 接收），请配置 webhookSecret 或显式开启 allowUnauthenticated。',
  }
}

function authRemediation() {
  const mode =
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'gh'
  if (mode === 'device_code') {
    return {
      summary: '尚未完成 GitHub Device Flow 授权，请点击「去登录」进行设备码认证。',
    }
  }
  return {
    loginCommand: 'gh auth login',
    summary: 'GitHub 未授权或登录态失效，请完成登录后重新检测。',
  }
}

function stopPolling() {
  if (pollTimer) {
    clearInterval(pollTimer)
    pollTimer = undefined
  }
}

function hasPollRepos() {
  return (Array.isArray(config.repos) ? config.repos : []).some(
    (r) => typeof r === 'string' && r.includes('/') && !r.includes('*'),
  )
}

async function runPollCycle() {
  if (stopping || polling || !hasPollRepos()) return
  polling = true
  try {
    const out = await pollGitHubOnce(pollState, integrationId, config, secrets, credentials)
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
      sendNotification('log', { level: 'warn', msg: `github poll error: ${msg}` })
    }
  } finally {
    polling = false
  }
}

function startPollingIfConfigured() {
  stopPolling()
  const authMode =
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'gh'
  if (dryRun || authMode === 'webhook_only' || !hasPollRepos()) return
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
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'gh'
  return authMode === 'webhook_only' && config.allowUnauthenticated === true
}

async function handleStartup() {
  const authMode =
    typeof config.authMode === 'string' && config.authMode.trim() ? config.authMode.trim() : 'gh'
  if (authMode === 'webhook_only') {
    if (hasWebhookSecret()) {
      updateStatus('connected', '仅被动 Webhook 模式（已开启验签）')
    } else if (config.allowUnauthenticated === true) {
      updateStatus('connected', '仅被动 Webhook 模式（已显式允许未验签请求）')
    } else {
      updateStatus(
        'setup_required',
        '仅被动 Webhook 模式（未配置 webhookSecret，Webhook 接收默认关闭）',
        webhookRemediation(),
      )
    }
    return
  }
  const probe = await probeGitHub(config, secrets, credentials)
  if (stopping) return
  if (!probe.ok) {
    if (probe.setupRequired) {
      updateStatus('setup_required', probe.error || 'gh binary not found', installRemediation())
      return
    }
    if (probe.authRequired) {
      updateStatus(
        'auth_required',
        probe.error || 'GitHub authentication required',
        authRemediation(),
      )
      return
    }
    updateStatus('error', probe.error || 'GitHub probe failed')
    return
  }
  updateStatus(
    'connected',
    probe.mode === 'gh'
      ? `本机 gh 已登录${probe.login ? ` · @${probe.login}` : ''}`
      : `已登录${probe.login ? ` · @${probe.login}` : ''}`,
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
        name: 'github',
        version: '1.0.0',
        sourceName: 'github',
        humanChannel: false,
        display: {
          label: 'GitHub',
          avatar: 'lucide:git-pull-request',
          accentColor: '#24292F',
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
            regex: '^https://github\\.com/([^/]+/[^/]+)/pull/(\\d+)',
            threadIdTemplate: 'github:$integrationId:$1#$2',
            urlTemplate: 'https://github.com/$1/pull/$2',
          },
        ],
        auth: { modes: ['device_code', 'external_cli'] },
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
    if (!dryRun && credentials) {
      updateStatus('connected', 'GitHub credentials updated')
      startPollingIfConfigured()
    }
    return
  }

  if (method === 'health/check') {
    const probe = await probeGitHub(config, secrets, credentials)
    if (!probe.ok) {
      if (probe.setupRequired) {
        if (probe.mode === 'webhook_only') {
          sendResult(id, {
            ok: false,
            state: 'setup_required',
            summary:
              'GitHub 未配置 webhookSecret（webhook_only 模式下默认关闭 Webhook 接收，请配置 webhookSecret 或显式开启 allowUnauthenticated）',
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
          summary: `GitHub CLI 未安装：${probe.error || 'gh not found'}`,
          remediation: installRemediation(),
          details: probe,
        })
        return
      }
      if (probe.authRequired) {
        sendResult(id, {
          ok: false,
          state: 'auth_required',
          summary: `GitHub 鉴权失败：${probe.error || 'auth required'}`,
          remediation: authRemediation(),
          details: probe,
        })
        return
      }
      sendResult(id, {
        ok: false,
        state: 'error',
        summary: `GitHub 检查失败：${probe.error || 'unknown error'}`,
        details: probe,
      })
      return
    }
    const summary =
      probe.mode === 'webhook_only'
        ? hasWebhookSecret()
          ? 'GitHub 就绪（webhook_only · 验签已开启）'
          : 'GitHub 就绪（webhook_only · 已显式允许未验签请求）'
        : `GitHub 就绪（${probe.mode}${probe.login ? ` · @${probe.login}` : ''}）`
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
    const out = normalizeGitHubWebhook(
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
      const res = await postGitHubComment(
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
    const mode =
      typeof params?.mode === 'string' && params.mode.trim()
        ? params.mode.trim()
        : config.authMode === 'device_code'
          ? 'device_code'
          : 'external_cli'
    if (mode === 'external_cli') {
      sendResult(id, {
        mode: 'external_cli',
        sessionId: `gh-cli-${Date.now()}`,
        loginCommand: 'gh auth login',
        message: '请在终端运行 gh auth login 完成授权，完成后点击「重新检测连接」。',
      })
      return
    }
    try {
      const session = await beginGitHubDeviceAuth(config)
      const sessionId = `gh-dev-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`
      deviceSessions.set(sessionId, session)
      sendResult(id, {
        mode: 'device_code',
        sessionId,
        verificationUrl: session.verificationUrl,
        ...(session.verificationUrlComplete
          ? { verificationUrlComplete: session.verificationUrlComplete }
          : {}),
        userCode: session.userCode,
        intervalSec: session.intervalSec,
        expiresAt: session.expiresAt,
      })
    } catch (err) {
      const status = typeof err?.status === 'number' ? err.status : 400
      sendError(id, -32001, err instanceof Error ? err.message : String(err), {
        status,
        retryable: false,
      })
    }
    return
  }

  if (method === 'auth/poll') {
    const sessionId = typeof params?.sessionId === 'string' ? params.sessionId : ''
    const session = deviceSessions.get(sessionId)
    if (!session) {
      sendResult(id, { status: 'expired', message: 'device auth session not found or expired' })
      return
    }
    try {
      const res = await pollGitHubDeviceAuth(session, config)
      if (res.status !== 'pending') deviceSessions.delete(sessionId)
      if (res.status === 'completed' && res.credentials) {
        credentials = res.credentials
      }
      sendResult(id, res)
    } catch (err) {
      sendResult(id, { status: 'error', message: err instanceof Error ? err.message : String(err) })
    }
    return
  }

  if (method === 'auth/logout') {
    credentials = null
    stopPolling()
    sendResult(id, { ok: true, message: '已清除 GitHub Vault 凭据。' })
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

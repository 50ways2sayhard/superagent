// Standalone `sa-ext/v1` external process plugin for generic HTTP Webhooks.
// Zero imports outside this folder + Node built-ins.
import { createInterface } from 'node:readline'
import { normalizeGenericWebhook } from './webhook.mjs'

const SA_EXT_PROTOCOL_VERSION = 'sa-ext/v1'
let integrationId = ''
let config = {}
let secrets = {}
let dryRun = false
let stopping = false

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

function effectiveHeader() {
  return typeof config.signatureHeader === 'string' && config.signatureHeader.trim()
    ? config.signatureHeader.trim().toLowerCase()
    : 'x-webhook-secret'
}

function hasSecretConfigured() {
  return Boolean(
    (typeof secrets?.secret === 'string' && secrets.secret.trim()) ||
    (typeof config?.secret === 'string' && config.secret.trim()),
  )
}

function isAllowUnauthenticated() {
  return config?.allowUnauthenticated === true
}

function webhookRemediation() {
  return {
    missing: ['secret'],
    summary:
      'Configure secret (or explicitly enable allowUnauthenticated) so inbound webhook requests are accepted.',
  }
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
    dryRun = params?.dryRun === true
    sendResult(id, {
      protocolVersion: SA_EXT_PROTOCOL_VERSION,
      plugin: {
        name: 'webhook',
        version: '1.0.0',
        sourceName: 'webhook',
        humanChannel: false,
        display: {
          label: 'Webhook',
          avatar: 'lucide:webhook',
          accentColor: '#6366F1',
        },
      },
      capabilities: {
        channel: false,
        notices: true,
        webhookTransform: true,
        auth: { modes: [] },
      },
    })
    return
  }

  if (method === 'initialized') {
    if (!dryRun) {
      if (hasSecretConfigured()) {
        sendNotification('status/update', {
          state: 'connected',
          detail: `Webhook listener ready (header: ${effectiveHeader()}, secret: on)`,
        })
      } else if (isAllowUnauthenticated()) {
        sendNotification('status/update', {
          state: 'connected',
          detail: `Webhook listener ready (header: ${effectiveHeader()}, unauthenticated allowed)`,
        })
      } else {
        sendNotification('status/update', {
          state: 'setup_required',
          detail: `Webhook secret is not configured (header: ${effectiveHeader()}, rejecting requests with HTTP 401)`,
          remediation: webhookRemediation(),
        })
      }
    }
    return
  }

  if (method === 'health/check') {
    const secretConfigured = hasSecretConfigured()
    const allowUnauthenticated = isAllowUnauthenticated()
    const details = {
      signatureHeader: effectiveHeader(),
      secretConfigured,
      allowUnauthenticated,
    }
    if (!secretConfigured && !allowUnauthenticated) {
      sendResult(id, {
        ok: false,
        state: 'setup_required',
        summary: `Generic webhook secret is not configured (header: ${effectiveHeader()}; rejecting unauthenticated requests with HTTP 401). Set secret or enable allowUnauthenticated.`,
        remediation: webhookRemediation(),
        details,
      })
      return
    }
    const summary = secretConfigured
      ? `Generic webhook ready (header: ${effectiveHeader()}, signature verification enabled)`
      : `Generic webhook ready (header: ${effectiveHeader()}, unauthenticated requests allowed)`
    sendResult(id, {
      ok: true,
      state: 'ok',
      summary,
      details,
    })
    return
  }

  if (method === 'webhook/handle') {
    const rawBody = Buffer.from(String(params?.bodyBase64 ?? ''), 'base64')
    const out = normalizeGenericWebhook(
      integrationId,
      params?.headers ?? {},
      rawBody,
      config,
      secrets,
    )
    sendResult(id, out)
    return
  }

  if (method === 'shutdown') {
    stopping = true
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
  process.exit(0)
})

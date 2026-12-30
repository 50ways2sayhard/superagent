// Standalone `sa-ext/v1` external process plugin wrapping local `lark-cli`.
// Zero imports outside this folder + Node built-ins, so it can be copied directly
// into `~/.superagent/plugins/lark-cli/`.
import { spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import {
  buildLarkEnv,
  enrichLarkEventImages,
  isAuthOrPermissionError,
  larkBinaryPath,
  larkProfileArgs,
  probeLarkBot,
  sendLarkReply,
  translateLarkRawEvent,
} from './lark.mjs'

const SA_EXT_PROTOCOL_VERSION = 'sa-ext/v1'
const BACKOFF_STEPS_MS = [2_000, 5_000, 10_000, 30_000]
const GRACEFUL_STOP_TIMEOUT_MS = 3_000

let config = {}
let dryRun = false
let stopping = false
let authRequired = false
let setupRequired = false
let proc
let restartTimer
let backoffIndex = 0
let consumerStarted = false
const inboundQueues = new Map()
const shutdownController = new AbortController()

const LARK_INSTALL_REMEDIATION = {
  missing: ['lark-cli'],
  installCommand: 'brew install larksuite/tap/lark-cli',
  docUrl: 'https://open.feishu.cn',
  summary:
    'Local lark-cli binary not found. Install lark-cli or update the configured binary path.',
}

const LARK_AUTH_REMEDIATION = {
  loginCommand: 'lark-cli auth login',
  summary:
    'Lark bot is not authorized or credentials have expired. Complete sign-in and retry the health check.',
}

function isEnoentError(err) {
  return Boolean(
    err && (err.code === 'ENOENT' || /ENOENT|not found/i.test(String(err.message ?? err))),
  )
}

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
  const params = {
    state,
    ...(detail ? { detail } : {}),
    ...(remediation ? { remediation } : {}),
  }
  sendNotification('status/update', params)
}

function consumerArgs() {
  if (Array.isArray(config.consumeArgs) && config.consumeArgs.every((a) => typeof a === 'string')) {
    return config.consumeArgs
  }
  return [...larkProfileArgs(config), 'event', 'consume', 'im.message.receive_v1', '--as', 'bot']
}

function startConsumer() {
  if (stopping || dryRun || authRequired || setupRequired) return
  const binary = larkBinaryPath(config)
  const args = consumerArgs()
  let child
  try {
    // Keep stdin piped and open so `lark-cli event consume` does not exit immediately on EOF.
    child = spawn(binary, args, {
      stdio: ['pipe', 'pipe', 'pipe'],
      env: buildLarkEnv(process.env),
    })
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err)
    if (isEnoentError(err)) {
      setupRequired = true
      updateStatus('setup_required', msg, LARK_INSTALL_REMEDIATION)
      return
    }
    updateStatus('error', msg)
    scheduleReconnect()
    return
  }

  proc = child
  let lastErrLine = ''

  const outRl = createInterface({ input: child.stdout, crlfDelay: Infinity })
  outRl.on('line', (line) => {
    const trimmed = line.trim()
    if (!trimmed) return
    let raw
    try {
      raw = JSON.parse(trimmed)
    } catch {
      sendNotification('log', { level: 'warn', msg: 'ignored non-JSON line from lark-cli stdout' })
      return
    }
    const ev = translateLarkRawEvent(raw, config)
    if (!ev) return
    const chatKey = String(ev.replyAddress?.chatId || ev.threadId || 'default')
    const prev = inboundQueues.get(chatKey) ?? Promise.resolve()
    const next = prev
      .then(async () => {
        if (stopping) return
        const { event: enriched, warnings } = await enrichLarkEventImages(raw, ev, config, {
          dataDir: process.env.SA_DATA_DIR,
          signal: shutdownController.signal,
        })
        if (stopping) return
        for (const msg of warnings) {
          sendNotification('log', { level: 'warn', msg })
        }
        if (!stopping) sendNotification('channel/event', enriched)
      })
      .catch((err) => {
        if (stopping) return
        const msg = err instanceof Error ? err.message : String(err)
        sendNotification('log', {
          level: 'warn',
          msg: `failed to process inbound lark event: ${msg}`,
        })
        if (!stopping) sendNotification('channel/event', ev)
      })
    const tail = next.finally(() => {
      if (inboundQueues.get(chatKey) === tail) {
        inboundQueues.delete(chatKey)
      }
    })
    inboundQueues.set(chatKey, tail)
  })

  const errRl = createInterface({ input: child.stderr, crlfDelay: Infinity })
  errRl.on('line', (line) => {
    const trimmed = line.trim()
    if (!trimmed) return
    if (
      trimmed.includes('[event] ready event_key=im.message.receive_v1') ||
      trimmed.includes('[source] feishu-websocket: connected')
    ) {
      backoffIndex = 0
      authRequired = false
      updateStatus('connected', 'Local lark-cli connected')
      return
    }
    lastErrLine = trimmed.slice(0, 400)
  })

  child.on('error', (err) => {
    lastErrLine = err.message
    if (isEnoentError(err)) {
      setupRequired = true
      updateStatus('setup_required', err.message, LARK_INSTALL_REMEDIATION)
    }
  })

  child.on('exit', (code, signal) => {
    if (proc === child) proc = undefined
    if (stopping || setupRequired) return
    const errMsg =
      lastErrLine ||
      `lark-cli exited unexpectedly (code=${code ?? 'null'}, signal=${signal ?? 'null'})`
    if (isAuthOrPermissionError(new Error(errMsg))) {
      authRequired = true
      updateStatus('auth_required', errMsg, LARK_AUTH_REMEDIATION)
      return
    }
    updateStatus('error', errMsg)
    scheduleReconnect()
  })
}

function scheduleReconnect() {
  if (stopping || authRequired || setupRequired || restartTimer) return
  const delay = BACKOFF_STEPS_MS[Math.min(backoffIndex, BACKOFF_STEPS_MS.length - 1)]
  backoffIndex = Math.min(backoffIndex + 1, BACKOFF_STEPS_MS.length - 1)
  restartTimer = setTimeout(() => {
    restartTimer = undefined
    startConsumer()
  }, delay)
  restartTimer.unref()
}

async function stopConsumer() {
  if (restartTimer) {
    clearTimeout(restartTimer)
    restartTimer = undefined
  }
  const child = proc
  proc = undefined
  if (!child || child.exitCode !== null || child.killed) return
  await new Promise((resolve) => {
    let settled = false
    let killTimer
    const finish = () => {
      if (settled) return
      settled = true
      if (killTimer) clearTimeout(killTimer)
      child.off('exit', finish)
      resolve()
    }
    child.once('exit', finish)
    try {
      child.stdin.end()
    } catch {
      // Ignore broken pipe.
    }
    try {
      child.kill('SIGTERM')
    } catch {
      finish()
      return
    }
    killTimer = setTimeout(() => {
      try {
        if (child.exitCode === null) child.kill('SIGKILL')
      } catch {
        // Ignore.
      }
      finish()
    }, GRACEFUL_STOP_TIMEOUT_MS)
    killTimer.unref()
  })
}

async function beginShutdown() {
  stopping = true
  shutdownController.abort()
  await stopConsumer()
  const pending = Array.from(inboundQueues.values())
  if (pending.length > 0) {
    await Promise.race([
      Promise.allSettled(pending),
      new Promise((resolve) => setTimeout(resolve, GRACEFUL_STOP_TIMEOUT_MS).unref()),
    ])
  }
}

async function handleRequest(msg) {
  const { id, method, params } = msg
  if (method === 'initialize') {
    config = params?.config && typeof params.config === 'object' ? params.config : {}
    dryRun = params?.dryRun === true
    sendResult(id, {
      protocolVersion: SA_EXT_PROTOCOL_VERSION,
      plugin: {
        name: 'lark-cli',
        version: '1.0.0',
        sourceName: 'lark',
        humanChannel: true,
        display: {
          label: 'Lark',
          avatar: 'lucide:send',
          accentColor: '#3370FF',
        },
      },
      capabilities: {
        channel: {
          inbound: true,
          outbound: true,
          supportsThreadReply: true,
          supportsStructuredQuestion: false,
        },
        notices: false,
        webhookTransform: false,
        auth: { modes: ['external_cli'] },
      },
    })
    return
  }

  if (method === 'initialized') {
    if (!consumerStarted && !dryRun) {
      consumerStarted = true
      startConsumer()
    }
    return
  }

  if (method === 'health/check') {
    const res = await probeLarkBot(config)
    if (!res.ok) {
      const missingCli = isEnoentError(new Error(res.error ?? ''))
      if (missingCli) {
        if (consumerStarted && !dryRun) {
          setupRequired = true
          updateStatus(
            'setup_required',
            res.error ?? 'lark-cli binary not found',
            LARK_INSTALL_REMEDIATION,
          )
        }
        sendResult(id, {
          ok: false,
          state: 'setup_required',
          summary: `Lark CLI not installed: ${res.error ?? 'lark-cli not found'}`,
          remediation: LARK_INSTALL_REMEDIATION,
          details: res,
        })
        return
      }
      if (res.authRequired && consumerStarted && !dryRun) {
        authRequired = true
        updateStatus(
          'auth_required',
          res.error ?? 'bot identity unavailable',
          LARK_AUTH_REMEDIATION,
        )
      }
      sendResult(id, {
        ok: false,
        state: res.authRequired ? 'auth_required' : 'error',
        summary: `Lark bot check failed: ${res.error ?? 'unknown error'}`,
        ...(res.authRequired ? { remediation: LARK_AUTH_REMEDIATION } : {}),
        details: res,
      })
      return
    }
    setupRequired = false
    authRequired = false
    const label = [res.appId, res.userName ? `owner=${res.userName}` : '']
      .filter(Boolean)
      .join(', ')
    sendResult(id, {
      ok: true,
      state: 'ok',
      summary: `Lark bot ready${label ? ` (${label})` : ''}`,
      details: res,
    })
    return
  }

  if (method === 'channel/send') {
    try {
      const res = await sendLarkReply(config, params?.address ?? {}, params?.body ?? '')
      sendResult(id, res)
    } catch (err) {
      const status = typeof err?.status === 'number' ? err.status : 503
      const retryable =
        typeof err?.retryable === 'boolean' ? err.retryable : status >= 500 || status === 429
      const message = err instanceof Error ? err.message : String(err)
      if (status === 403) {
        authRequired = true
        updateStatus('auth_required', message, LARK_AUTH_REMEDIATION)
      }
      sendError(id, status === 403 ? -32003 : -32001, message, { status, retryable })
    }
    return
  }

  if (method === 'auth/begin') {
    const loginCommand = ['lark-cli', ...larkProfileArgs(config), 'auth', 'login'].join(' ')
    sendResult(id, {
      mode: 'external_cli',
      sessionId: `lark-cli-${Date.now()}`,
      loginCommand,
      message:
        'Run the command above in your terminal to authorize Lark, then re-test the connection.',
    })
    return
  }

  if (method === 'auth/logout') {
    sendResult(id, {
      ok: true,
      message: 'Run lark-cli auth logout in your terminal to clear the local CLI session.',
    })
    return
  }

  if (method === 'shutdown') {
    await beginShutdown()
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
  let msg
  try {
    msg = JSON.parse(trimmed)
  } catch {
    return
  }
  if (msg && typeof msg === 'object' && !Array.isArray(msg)) {
    void handleRequest(msg)
  }
})

rl.on('close', () => {
  if (stopping) return
  void beginShutdown().finally(() => process.exit(0))
})

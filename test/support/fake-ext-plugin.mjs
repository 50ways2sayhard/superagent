// Fake `sa-ext/v1` external plugin speaking JSON-RPC 2.0 over stdio NDJSON.
// Used by unit tests and E2E hot-plug / flood / circuit-breaker tests.
import { appendFileSync, existsSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

let config = {}
let secrets = {}
const initializedMeta = {
  integrationId: process.env.SA_INTEGRATION_ID || '',
  protocolVersion: process.env.SA_PROTOCOL_VERSION || '',
  dataDir: process.env.SA_DATA_DIR || '',
}
let failSendCount = 0
let cmdTimer
let stopping = false

function send(obj) {
  if (stopping) return
  process.stdout.write(`${JSON.stringify(obj)}\n`)
}

function sendNotification(method, params) {
  send({ jsonrpc: '2.0', method, params })
}

function sendResult(id, result) {
  send({ jsonrpc: '2.0', id, result })
}

function sendError(id, code, message, data) {
  send({ jsonrpc: '2.0', id, error: { code, message, ...(data ? { data } : {}) } })
}

function appendReply(entry) {
  if (config.replyLogFile) {
    appendFileSync(config.replyLogFile, `${JSON.stringify(entry)}\n`, 'utf8')
  }
}

function appendConcurrencyEvent(phase, event) {
  if (config.concurrencyLogFile) {
    appendFileSync(
      config.concurrencyLogFile,
      `${JSON.stringify({ phase, id: initializedMeta.integrationId || String(process.pid), pid: process.pid, event, at: Date.now() })}\n`,
      'utf8',
    )
  }
}

function handleModeAfterInit() {
  const mode = config.mode || 'interactive'
  if (mode === 'crash_once' && initializedMeta.dataDir) {
    const marker = join(initializedMeta.dataDir, 'crashed-once.flag')
    if (!existsSync(marker)) {
      writeFileSync(marker, '1', 'utf8')
      process.stderr.write('simulated one-shot crash\n')
      process.exit(1)
    }
  }
  if (mode === 'oversized') {
    const big = 'x'.repeat(300 * 1024)
    process.stdout.write(
      `${JSON.stringify({ jsonrpc: '2.0', method: 'log', params: { msg: big } })}\n`,
    )
    return
  }
  if (mode === 'invalid_json') {
    const count = Number(config.invalidCount || 15)
    for (let i = 0; i < count; i++) {
      process.stdout.write(`{broken-json-${i}\n`)
    }
    return
  }
  if (mode === 'flood') {
    const count = Number(config.floodCount || 120)
    for (let i = 0; i < count; i++) {
      sendNotification('channel/event', {
        eventId: `flood-${i}`,
        kind: 'message',
        threadId: `thread-flood-${i}`,
        chatType: 'p2p',
        sender: { id: 'u1', name: 'Alice', isBot: false },
        addressed: 'direct',
        text: `flood message ${i}`,
        replyAddress: { chatId: 'c1', msgId: `flood-${i}` },
      })
    }
    return
  }
  if (Array.isArray(config.emitOnInit)) {
    for (const item of config.emitOnInit) {
      sendNotification(item.method, item.params)
    }
  }
  if (config.commandFile) {
    cmdTimer = setInterval(() => {
      if (stopping || !existsSync(config.commandFile)) return
      try {
        const raw = readFileSync(config.commandFile, 'utf8')
        unlinkSync(config.commandFile)
        for (const line of raw.split('\n')) {
          const trimmed = line.trim()
          if (!trimmed) continue
          const cmd = JSON.parse(trimmed)
          if (cmd.method === 'crash') process.exit(cmd.code ?? 1)
          if (cmd.method) sendNotification(cmd.method, cmd.params || {})
        }
      } catch (err) {
        process.stderr.write(`cmd poll err: ${err.message}\n`)
      }
    }, 25)
    cmdTimer.unref()
  }
}

function handleMessage(raw) {
  let msg
  try {
    msg = JSON.parse(raw)
  } catch {
    return
  }
  if (!msg || typeof msg !== 'object') return

  if (msg.method === 'initialize') {
    config = (msg.params && msg.params.config) || {}
    secrets = (msg.params && msg.params.secrets) || {}
    if (config.hangInit) {
      return
    }
    failSendCount = config.failFirstSend ? 1 : 0
    const sourceName = typeof config.sourceName === 'string' ? config.sourceName : 'fakeext'
    const reply = () => {
      appendConcurrencyEvent('init', 'exit')
      sendResult(msg.id, {
        protocolVersion: 'sa-ext/v1',
        plugin: {
          name: config.pluginName || 'fake-ext-plugin',
          version: '1.0.0',
          sourceName,
          humanChannel: config.humanChannel !== false,
          display: {
            label: config.displayLabel || 'FakeExt',
            avatar: config.avatar || 'lucide:plug',
            accentColor: config.accentColor || '#2563EB',
          },
        },
        capabilities: config.capabilities || {
          channel: {
            inbound: true,
            outbound: true,
            supportsThreadReply: true,
            supportsStructuredQuestion: Boolean(config.supportsStructuredQuestion),
          },
          notices: true,
          webhookTransform: true,
          artifactPatterns: [
            {
              regex: '^https://fake\\.example/([^/]+/[^/]+)/mr/(\\d+)$',
              threadIdTemplate: `${sourceName}:$integrationId:mr:$1!$2`,
              urlTemplate: 'https://fake.example/$1/mr/$2',
            },
          ],
        },
      })
    }
    appendConcurrencyEvent('init', 'enter')
    const initDelayMs = Number(config.initDelayMs || 0)
    if (initDelayMs > 0) {
      setTimeout(reply, initDelayMs)
    } else {
      reply()
    }
    return
  }

  if (msg.method === 'initialized') {
    handleModeAfterInit()
    return
  }

  if (msg.method === 'health/check') {
    sendResult(msg.id, {
      ok: config.healthOk !== false,
      summary: config.healthSummary || 'fake plugin healthy',
      details: {
        env: initializedMeta,
        customEnvHost: process.env.FAKE_CUSTOM_HOST || null,
        leakedHubSecret: process.env.HUB_SUPER_SECRET || null,
        configKeys: Object.keys(config).sort(),
        secretKeys: Object.keys(secrets).sort(),
        hasSecretValue: Object.values(secrets).every((v) => typeof v === 'string' && v.length > 0),
      },
    })
    return
  }

  if (msg.method === 'channel/send') {
    if (failSendCount > 0) {
      failSendCount -= 1
      sendError(msg.id, -32001, 'simulated 429 rate limit', { status: 429, retryable: true })
      return
    }
    const entry = {
      at: Date.now(),
      address: msg.params && msg.params.address,
      body: msg.params && msg.params.body,
    }
    appendReply(entry)
    sendResult(msg.id, { ok: true, externalMessageId: `ext-msg-${Date.now()}` })
    return
  }

  if (msg.method === 'webhook/handle') {
    const bodyText = Buffer.from((msg.params && msg.params.bodyBase64) || '', 'base64').toString(
      'utf8',
    )
    let parsed = {}
    try {
      parsed = JSON.parse(bodyText)
    } catch {
      sendResult(msg.id, { status: 400, body: { error: 'bad json' } })
      return
    }
    sendResult(msg.id, {
      status: 202,
      body: { accepted: true, kind: parsed.event || 'unknown' },
      notices: parsed.emitNotice
        ? [
            {
              dedupeKey: parsed.dedupeKey || `wh-${Date.now()}`,
              eventType: parsed.event || 'mr.merged',
              topic: 'gitlab',
              title: parsed.title || 'Webhook transformed',
              summary: parsed.summary || 'Transformed by fake plugin',
              artifactRef: parsed.artifactRef,
              merged: parsed.merged === true,
              preset: 'gitlab',
              payload: parsed,
            },
          ]
        : [],
    })
    return
  }

  if (msg.method === 'shutdown') {
    const delayMs = Number(config.shutdownDelayMs || 0)
    if (cmdTimer) clearInterval(cmdTimer)
    appendConcurrencyEvent('shutdown', 'enter')
    const finish = () => {
      appendConcurrencyEvent('shutdown', 'exit')
      sendResult(msg.id, { ok: true })
      stopping = true
      setImmediate(() => process.exit(0))
    }
    if (delayMs > 0) {
      setTimeout(finish, delayMs)
    } else {
      finish()
    }
    return
  }
}

let buf = ''
process.stdin.setEncoding('utf8')
process.stdin.on('data', (chunk) => {
  buf += chunk
  let nl
  while ((nl = buf.indexOf('\n')) !== -1) {
    const line = buf.slice(0, nl).trim()
    buf = buf.slice(nl + 1)
    if (line) handleMessage(line)
  }
})
process.stdin.on('end', () => {
  if (cmdTimer) clearInterval(cmdTimer)
  process.exit(0)
})

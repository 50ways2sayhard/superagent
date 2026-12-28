// Zero-dependency Node ESM helper for writing `sa-ext/v1` external process plugins.
// Speaks JSON-RPC 2.0 over stdio NDJSON (`\n`-delimited); stderr is reserved for diagnostics.
import { createInterface } from 'node:readline'

export const SA_EXT_PROTOCOL_VERSION = 'sa-ext/v1'

/**
 * Starts a `sa-ext/v1` stdio JSON-RPC 2.0 plugin loop.
 *
 * @param {object} spec
 * @param {(ctx: object) => object | Promise<object>} spec.initialize
 * @param {(ctx: object) => void | Promise<void>} [spec.initialized]
 * @param {(ctx: object) => object | Promise<object>} [spec.healthCheck]
 * @param {(params: object, ctx: object) => object | Promise<object>} [spec.channelSend]
 * @param {(params: object, ctx: object) => object | Promise<object>} [spec.webhookHandle]
 * @param {(params: object, ctx: object) => object | Promise<object>} [spec.authBegin]
 * @param {(params: object, ctx: object) => object | Promise<object>} [spec.authPoll]
 * @param {(params: object, ctx: object) => object | Promise<object>} [spec.authComplete]
 * @param {(ctx: object) => object | Promise<object>} [spec.authLogout]
 * @param {(credentials: object | null, ctx: object) => void | Promise<void>} [spec.tokensUpdated]
 * @param {(reason: string, ctx: object) => void | Promise<void>} [spec.shutdown]
 */
export function runPlugin(spec) {
  let closed = false
  let initialized = false
  const ctx = {
    integrationId: process.env.SA_INTEGRATION_ID || '',
    protocolVersion: process.env.SA_PROTOCOL_VERSION || SA_EXT_PROTOCOL_VERSION,
    dataDir: process.env.SA_DATA_DIR || '',
    hub: { version: '', publicUrl: '' },
    config: {},
    secrets: {},
    credentials: null,
    dryRun: false,
    emitChannelEvent(params) {
      sendNotification('channel/event', params)
    },
    emitNotice(params) {
      sendNotification('notice/emit', params)
    },
    emitTokensRefreshed(credentials) {
      ctx.credentials = credentials
      sendNotification('auth/tokens_refreshed', { credentials })
    },
    updateStatus(state, detail, remediation) {
      const payload = {
        state,
        ...(detail ? { detail } : {}),
        ...(remediation ? { remediation } : {}),
      }
      sendNotification('status/update', payload)
    },
    log(level, msg, data) {
      sendNotification('log', data ? { level, msg, data } : { level, msg })
    },
  }

  function writeFrame(frame) {
    if (closed) return
    process.stdout.write(`${JSON.stringify(frame)}\n`)
  }

  function sendNotification(method, params) {
    writeFrame({ jsonrpc: '2.0', method, params })
  }

  function sendResult(id, result) {
    writeFrame({ jsonrpc: '2.0', id, result })
  }

  function sendError(id, code, message, data) {
    writeFrame({
      jsonrpc: '2.0',
      id,
      error: { code, message, ...(data ? { data } : {}) },
    })
  }

  async function doShutdown(reason) {
    if (closed) return
    try {
      await spec.shutdown?.(reason, ctx)
    } catch (err) {
      process.stderr.write(`shutdown error: ${err instanceof Error ? err.message : String(err)}\n`)
    }
    closed = true
  }

  async function dispatch(msg) {
    const { id, method, params } = msg
    if (typeof method !== 'string' || !method) return

    try {
      if (method === 'initialize') {
        const p = params && typeof params === 'object' ? params : {}
        ctx.integrationId =
          typeof p.integrationId === 'string' ? p.integrationId : ctx.integrationId
        ctx.hub = p.hub && typeof p.hub === 'object' ? p.hub : ctx.hub
        ctx.config = p.config && typeof p.config === 'object' ? p.config : {}
        ctx.secrets = p.secrets && typeof p.secrets === 'object' ? p.secrets : {}
        ctx.credentials = p.credentials && typeof p.credentials === 'object' ? p.credentials : null
        ctx.dryRun = p.dryRun === true
        const meta = await spec.initialize(ctx)
        sendResult(id, {
          protocolVersion: SA_EXT_PROTOCOL_VERSION,
          ...meta,
        })
        return
      }

      if (method === 'initialized') {
        if (!initialized) {
          initialized = true
          await spec.initialized?.(ctx)
        }
        return
      }

      if (method === 'health/check') {
        if (!spec.healthCheck) {
          sendResult(id, { ok: true, summary: 'ok' })
          return
        }
        const res = await spec.healthCheck(ctx)
        sendResult(id, res)
        return
      }

      if (method === 'channel/send') {
        if (!spec.channelSend) {
          sendError(id, -32601, 'channel/send is not supported by this plugin', {
            status: 400,
            retryable: false,
          })
          return
        }
        const res = await spec.channelSend(params ?? {}, ctx)
        sendResult(id, res ?? { ok: true })
        return
      }

      if (method === 'webhook/handle') {
        if (!spec.webhookHandle) {
          sendError(id, -32601, 'webhook/handle is not supported by this plugin', {
            status: 404,
            retryable: false,
          })
          return
        }
        const res = await spec.webhookHandle(params ?? {}, ctx)
        sendResult(id, res)
        return
      }

      if (method === 'auth/tokens_updated') {
        ctx.credentials =
          params &&
          typeof params === 'object' &&
          params.credentials &&
          typeof params.credentials === 'object'
            ? params.credentials
            : null
        await spec.tokensUpdated?.(ctx.credentials, ctx)
        return
      }

      if (method === 'auth/begin') {
        if (!spec.authBegin) {
          sendError(id, -32601, 'auth/begin is not supported by this plugin', {
            status: 404,
            retryable: false,
          })
          return
        }
        const res = await spec.authBegin(params ?? {}, ctx)
        sendResult(id, res)
        return
      }

      if (method === 'auth/poll') {
        if (!spec.authPoll) {
          sendError(id, -32601, 'auth/poll is not supported by this plugin', {
            status: 404,
            retryable: false,
          })
          return
        }
        const res = await spec.authPoll(params ?? {}, ctx)
        sendResult(id, res)
        return
      }

      if (method === 'auth/complete') {
        if (!spec.authComplete) {
          sendError(id, -32601, 'auth/complete is not supported by this plugin', {
            status: 404,
            retryable: false,
          })
          return
        }
        const res = await spec.authComplete(params ?? {}, ctx)
        sendResult(id, res)
        return
      }

      if (method === 'auth/logout') {
        ctx.credentials = null
        const res = spec.authLogout ? await spec.authLogout(ctx) : { ok: true }
        sendResult(id, res ?? { ok: true })
        return
      }

      if (method === 'shutdown') {
        const reason = typeof params?.reason === 'string' ? params.reason : 'shutdown'
        await doShutdown(reason)
        process.stdout.write(`${JSON.stringify({ jsonrpc: '2.0', id, result: { ok: true } })}\n`)
        setImmediate(() => process.exit(0))
        return
      }

      if (id !== undefined && id !== null) {
        sendError(id, -32601, `method not found: ${method}`, { status: 404, retryable: false })
      }
    } catch (err) {
      if (id === undefined || id === null) {
        process.stderr.write(
          `notification error (${method}): ${err instanceof Error ? err.message : String(err)}\n`,
        )
        return
      }
      const status = typeof err?.status === 'number' ? err.status : undefined
      const retryable =
        typeof err?.retryable === 'boolean'
          ? err.retryable
          : status === undefined || status === 408 || status === 429 || status >= 500
      sendError(
        id,
        status === 403 ? -32003 : -32001,
        err instanceof Error ? err.message : String(err),
        {
          ...(status !== undefined ? { status } : {}),
          retryable,
        },
      )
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
      process.stderr.write(`invalid json frame on stdin\n`)
      return
    }
    if (msg && typeof msg === 'object' && !Array.isArray(msg)) {
      void dispatch(msg)
    }
  })

  rl.on('close', () => {
    if (closed) return
    void doShutdown('stdin_eof').finally(() => process.exit(0))
  })
}

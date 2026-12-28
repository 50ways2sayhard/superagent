// Shared bounded raw body reader for incoming webhook endpoints.
import type { IncomingMessage, ServerResponse } from 'node:http'

export const MAX_WEBHOOK_BODY = 10 << 20 // 10 MiB

export type ReadRawBodyResult =
  | { ok: true; body: Buffer }
  | { ok: false; reason: 'too_large' | 'aborted' }
  | { ok: false; reason: 'error'; error: Error }

export function readRawBody(
  req: IncomingMessage,
  maxBytes: number = MAX_WEBHOOK_BODY,
): Promise<ReadRawBodyResult> {
  const rawLength = req.headers['content-length']
  if (typeof rawLength === 'string') {
    const contentLength = Number(rawLength)
    if (Number.isFinite(contentLength) && contentLength > maxBytes) {
      req.pause()
      req.on('error', () => {})
      return Promise.resolve({ ok: false, reason: 'too_large' })
    }
  }

  return new Promise<ReadRawBodyResult>((resolve) => {
    const chunks: Buffer[] = []
    let size = 0
    let settled = false

    const cleanup = () => {
      req.off('data', onData)
      req.off('end', onEnd)
      req.off('error', onError)
      req.off('close', onClose)
    }

    const finish = (result: ReadRawBodyResult) => {
      if (settled) return
      settled = true
      cleanup()
      resolve(result)
    }

    const onData = (chunk: Buffer | string) => {
      if (settled) return
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)
      size += buf.length
      if (size > maxBytes) {
        chunks.length = 0
        req.pause()
        // Keep a no-op error listener so tearing down the stream cannot emit an unhandled error.
        req.on('error', () => {})
        finish({ ok: false, reason: 'too_large' })
        return
      }
      chunks.push(buf)
    }

    const onEnd = () => {
      finish({ ok: true, body: Buffer.concat(chunks, size) })
    }

    const onError = (err: Error) => {
      chunks.length = 0
      finish({ ok: false, reason: 'error', error: err })
    }

    const onClose = () => {
      if (!req.complete) {
        chunks.length = 0
        finish({ ok: false, reason: 'aborted' })
      }
    }

    req.on('data', onData)
    req.on('end', onEnd)
    req.on('error', onError)
    req.on('close', onClose)
  })
}

const PAYLOAD_TOO_LARGE_BODY = JSON.stringify({ error: 'payload too large' })
const PAYLOAD_TOO_LARGE_LENGTH = String(Buffer.byteLength(PAYLOAD_TOO_LARGE_BODY))
const PAYLOAD_TOO_LARGE_WIRE =
  `HTTP/1.1 413 Payload Too Large\r\n` +
  `Content-Type: application/json; charset=utf-8\r\n` +
  `Content-Length: ${PAYLOAD_TOO_LARGE_LENGTH}\r\n` +
  `Connection: close\r\n` +
  `\r\n` +
  PAYLOAD_TOO_LARGE_BODY
const PAYLOAD_TOO_LARGE_DESTROY_DELAY_MS = 1_000
const handledResponses = new WeakSet<ServerResponse>()

export function sendPayloadTooLarge(req: IncomingMessage, res: ServerResponse): void {
  if (res.writableEnded || res.headersSent || handledResponses.has(res)) return
  handledResponses.add(res)
  const sock = res.socket
  if (
    sock &&
    !sock.destroyed &&
    typeof sock.write === 'function' &&
    typeof sock.end === 'function'
  ) {
    req.pause()
    sock.on('error', () => {})
    sock.write(PAYLOAD_TOO_LARGE_WIRE)
    // Half-close (TCP FIN only) instead of ServerResponse.end() with `connection: close`,
    // which calls socket.destroySoon() immediately and triggers TCP RST on BSD/macOS
    // when unread request bytes remain in the kernel receive buffer.
    sock.end()
    const timer = setTimeout(() => {
      if (!sock.destroyed) sock.destroy()
    }, PAYLOAD_TOO_LARGE_DESTROY_DELAY_MS)
    timer.unref()
    sock.once('close', () => clearTimeout(timer))
    sock.once('end', () => {
      clearTimeout(timer)
      if (!sock.destroyed) sock.destroy()
    })
    return
  }
  res.writeHead(413, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': PAYLOAD_TOO_LARGE_LENGTH,
    connection: 'close',
  })
  res.end(PAYLOAD_TOO_LARGE_BODY)
}

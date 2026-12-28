// Minimal RFC 6455 WebSocket upgrade and text-frame transport over `node:http` (M5, §8.4, §17.4).
// Used by the Hub to expose the Client API (`/api/v1/ws`) and Node API (`/v1/ws`) over WebSocket,
// and by clients (`Client`, `RemoteNode`) when speaking WebSocket.
import { createHash } from 'node:crypto'
import type { IncomingMessage } from 'node:http'
import type { Duplex } from 'node:stream'

const GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'
const MAX_WS_BYTES = 20 << 20 // image attachments ride base64 inside client RPC frames (12 MiB decoded + base64/JSON overhead)

export interface WsPeer {
  send(data: unknown): void
  close(): void
}

interface UpgradeSocketOptions {
  allowBinary: boolean
  onText?: (msg: any) => void | Promise<void>
  onBinary?: (data: Uint8Array) => void | Promise<void>
  onOpen?: () => void
  onClose?: () => void
}

function sendJson(socket: Duplex, data: unknown): void {
  if (!socket.destroyed) socket.write(encodeFrame(0x1, Buffer.from(JSON.stringify(data), 'utf8')))
}

function closeSocket(socket: Duplex): void {
  if (!socket.destroyed) {
    socket.write(encodeFrame(0x8, Buffer.alloc(0)))
    socket.destroy()
  }
}

function upgradeSocket(
  req: IncomingMessage,
  socket: Duplex,
  head: Buffer,
  opts: UpgradeSocketOptions,
): boolean {
  const key = req.headers['sec-websocket-key']
  if (typeof key !== 'string' || req.headers.upgrade?.toLowerCase() !== 'websocket') {
    socket.end('HTTP/1.1 400 Bad Request\r\n\r\n')
    return false
  }
  const accept = createHash('sha1')
    .update(key + GUID)
    .digest('base64')
  socket.write(
    [
      'HTTP/1.1 101 Switching Protocols',
      'Upgrade: websocket',
      'Connection: Upgrade',
      `Sec-WebSocket-Accept: ${accept}`,
      '',
      '',
    ].join('\r\n'),
  )
  if ('unref' in socket && typeof (socket as any).unref === 'function') (socket as any).unref()

  let buf: Buffer = head.length > 0 ? Buffer.from(head) : Buffer.alloc(0)
  let fragments: Buffer[] = []
  let fragmentBytes = 0
  let fragmentOpcode = 0
  const onData = (chunk: Buffer) => {
    if (buf.length + chunk.length > MAX_WS_BYTES) {
      socket.destroy()
      return
    }
    buf = Buffer.concat([buf, chunk])
    for (;;) {
      const f = decodeFrame(buf)
      if (!f) break
      if (f === 'too_large') {
        socket.destroy()
        return
      }
      buf = f.rest
      if (f.opcode === 0x8) {
        closeSocket(socket)
        return
      }
      if (f.opcode === 0x9) {
        if (!socket.destroyed) socket.write(encodeFrame(0x0a, f.payload))
        continue
      }
      const isDataFrame = f.opcode === 0x1 || (opts.allowBinary && f.opcode === 0x2)
      if (isDataFrame || f.opcode === 0x0) {
        if (isDataFrame) {
          fragments = [f.payload]
          fragmentBytes = f.payload.length
          fragmentOpcode = f.opcode
        } else if (fragments.length > 0) {
          fragmentBytes += f.payload.length
          if (fragmentBytes > MAX_WS_BYTES) {
            socket.destroy()
            return
          }
          fragments.push(f.payload)
        } else {
          continue
        }
        if (!f.fin) continue
        const full = fragments.length === 1 ? fragments[0] : Buffer.concat(fragments)
        const opcode = fragmentOpcode
        fragments = []
        fragmentBytes = 0
        fragmentOpcode = 0
        if (opcode === 0x2) {
          Promise.resolve(
            opts.onBinary?.(new Uint8Array(full.buffer, full.byteOffset, full.byteLength)),
          ).catch(() => {})
        } else {
          let parsed: any
          try {
            parsed = JSON.parse(full.toString('utf8'))
          } catch {
            continue
          }
          Promise.resolve(opts.onText?.(parsed)).catch(() => {})
        }
      }
    }
  }

  socket.on('data', onData)
  socket.once('close', () => opts.onClose?.())
  socket.once('error', () => socket.destroy())
  opts.onOpen?.()
  if (buf.length > 0) onData(Buffer.alloc(0))
  return true
}

export function upgradeWs(
  req: IncomingMessage,
  socket: Duplex,
  head: Buffer,
  onMessage: (peer: WsPeer, msg: any) => void | Promise<void>,
  onClose?: () => void,
  onOpen?: (peer: WsPeer) => void,
): boolean {
  const peer: WsPeer = {
    send(data) {
      sendJson(socket, data)
    },
    close() {
      closeSocket(socket)
    },
  }
  return upgradeSocket(req, socket, head, {
    allowBinary: false,
    onText: (msg) => onMessage(peer, msg),
    onClose,
    onOpen: () => onOpen?.(peer),
  })
}

function encodeFrame(opcode: number, payload: Buffer): Buffer {
  const len = payload.length
  let header: Buffer
  if (len < 126) {
    header = Buffer.from([0x80 | opcode, len])
  } else if (len < 65536) {
    header = Buffer.alloc(4)
    header[0] = 0x80 | opcode
    header[1] = 126
    header.writeUInt16BE(len, 2)
  } else {
    header = Buffer.alloc(10)
    header[0] = 0x80 | opcode
    header[1] = 127
    header.writeBigUInt64BE(BigInt(len), 2)
  }
  return Buffer.concat([header, payload])
}

function decodeFrame(
  buf: Buffer,
): { fin: boolean; opcode: number; payload: Buffer; rest: Buffer } | 'too_large' | null {
  if (buf.length < 2) return null
  const fin = (buf[0] & 0x80) !== 0
  const opcode = buf[0] & 0x0f
  const masked = (buf[1] & 0x80) !== 0
  let len = buf[1] & 0x7f
  let offset = 2
  if (len === 126) {
    if (buf.length < 4) return null
    len = buf.readUInt16BE(2)
    offset = 4
  } else if (len === 127) {
    if (buf.length < 10) return null
    len = Number(buf.readBigUInt64BE(2))
    offset = 10
  }
  if (len > MAX_WS_BYTES) return 'too_large'
  const maskLen = masked ? 4 : 0
  if (buf.length < offset + maskLen + len) return null
  const mask = masked ? buf.subarray(offset, offset + 4) : null
  offset += maskLen
  const payload = Buffer.from(buf.subarray(offset, offset + len))
  if (mask) for (let i = 0; i < payload.length; i++) payload[i] ^= mask[i & 3]
  return { fin, opcode, payload, rest: buf.subarray(offset + len) }
}

export interface RawWsPeer {
  sendText(data: unknown): void
  sendBinary(data: Uint8Array): void
  close(): void
}

/**
 * Binary-capable WebSocket upgrade for the terminal channel. Text frames carry
 * JSON control messages, binary frames carry raw PTY bytes in both directions.
 */
export function upgradeRawWs(
  req: IncomingMessage,
  socket: Duplex,
  head: Buffer,
  handlers: {
    onText?: (peer: RawWsPeer, msg: any) => void | Promise<void>
    onBinary?: (peer: RawWsPeer, data: Uint8Array) => void | Promise<void>
    onClose?: () => void
    onOpen?: (peer: RawWsPeer) => void
  },
): boolean {
  const peer: RawWsPeer = {
    sendText(data) {
      sendJson(socket, data)
    },
    sendBinary(data) {
      if (!socket.destroyed)
        socket.write(encodeFrame(0x2, Buffer.from(data.buffer, data.byteOffset, data.byteLength)))
    },
    close() {
      closeSocket(socket)
    },
  }
  return upgradeSocket(req, socket, head, {
    allowBinary: true,
    onText: (msg) => handlers.onText?.(peer, msg),
    onBinary: (data) => handlers.onBinary?.(peer, data),
    onClose: handlers.onClose,
    onOpen: () => handlers.onOpen?.(peer),
  })
}

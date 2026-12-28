import { test } from 'node:test'
import assert from 'node:assert/strict'
import type { IncomingMessage } from 'node:http'
import { Duplex } from 'node:stream'
import { upgradeRawWs, upgradeWs, type RawWsPeer, type WsPeer } from '../../src/protocol/ws.ts'

const RFC_KEY = 'dGhlIHNhbXBsZSBub25jZQ=='
const RFC_ACCEPT = 's3pPLMBiTxaQ9kYGzzhZRbK+xOo='
const MAX_WS_BYTES = 20 << 20

class MockSocket extends Duplex {
  written: Buffer[] = []
  unreffed = false

  override _read(): void {}

  override _write(
    chunk: Buffer | string,
    _encoding: BufferEncoding,
    callback: (error?: Error | null) => void,
  ): void {
    this.written.push(typeof chunk === 'string' ? Buffer.from(chunk, 'utf8') : Buffer.from(chunk))
    callback()
  }

  unref(): this {
    this.unreffed = true
    return this
  }

  feed(data: Buffer): void {
    this.emit('data', data)
  }

  output(): Buffer {
    return Buffer.concat(this.written)
  }

  outputAfterHandshake(): Buffer {
    const out = this.output()
    const idx = out.indexOf('\r\n\r\n')
    return idx === -1 ? out : out.subarray(idx + 4)
  }
}

function makeReq(headers: Record<string, string | undefined> = {}): IncomingMessage {
  return {
    headers: {
      upgrade: 'websocket',
      'sec-websocket-key': RFC_KEY,
      ...headers,
    },
  } as IncomingMessage
}

function makeClientFrame(
  opcode: number,
  payload: Buffer,
  opts: { fin?: boolean; masked?: boolean; maskKey?: Buffer } = {},
): Buffer {
  const fin = opts.fin ?? true
  const masked = opts.masked ?? true
  const len = payload.length
  const firstByte = (fin ? 0x80 : 0x00) | (opcode & 0x0f)
  let header: Buffer
  if (len < 126) {
    header = Buffer.from([firstByte, (masked ? 0x80 : 0x00) | len])
  } else if (len < 65536) {
    header = Buffer.alloc(4)
    header[0] = firstByte
    header[1] = (masked ? 0x80 : 0x00) | 126
    header.writeUInt16BE(len, 2)
  } else {
    header = Buffer.alloc(10)
    header[0] = firstByte
    header[1] = (masked ? 0x80 : 0x00) | 127
    header.writeBigUInt64BE(BigInt(len), 2)
  }
  if (!masked) return Buffer.concat([header, payload])
  const mask = opts.maskKey ?? Buffer.from([0x37, 0xfa, 0x21, 0x3d])
  const maskedPayload = Buffer.from(payload)
  for (let i = 0; i < maskedPayload.length; i++) maskedPayload[i] ^= mask[i & 3]
  return Buffer.concat([header, mask, maskedPayload])
}

function decodeServerFrames(buf: Buffer): Array<{ fin: boolean; opcode: number; payload: Buffer }> {
  const frames: Array<{ fin: boolean; opcode: number; payload: Buffer }> = []
  let offset = 0
  while (offset + 2 <= buf.length) {
    const fin = (buf[offset] & 0x80) !== 0
    const opcode = buf[offset] & 0x0f
    const masked = (buf[offset + 1] & 0x80) !== 0
    assert.equal(masked, false, 'server frames must be unmasked')
    let len = buf[offset + 1] & 0x7f
    offset += 2
    if (len === 126) {
      len = buf.readUInt16BE(offset)
      offset += 2
    } else if (len === 127) {
      len = Number(buf.readBigUInt64BE(offset))
      offset += 8
    }
    const payload = buf.subarray(offset, offset + len)
    offset += len
    frames.push({ fin, opcode, payload })
  }
  return frames
}

test('upgradeWs and upgradeRawWs reject invalid upgrade headers with 400 Bad Request', () => {
  for (const headers of [
    { 'sec-websocket-key': undefined, upgrade: 'websocket' },
    { 'sec-websocket-key': RFC_KEY, upgrade: 'http/2' },
    { 'sec-websocket-key': RFC_KEY, upgrade: undefined },
  ]) {
    let opened = false
    const s1 = new MockSocket()
    const ok1 = upgradeWs(
      makeReq(headers),
      s1,
      Buffer.alloc(0),
      () => {},
      undefined,
      () => {
        opened = true
      },
    )
    assert.equal(ok1, false)
    assert.equal(opened, false)
    assert.equal(s1.output().toString('utf8'), 'HTTP/1.1 400 Bad Request\r\n\r\n')

    const s2 = new MockSocket()
    const ok2 = upgradeRawWs(makeReq(headers), s2, Buffer.alloc(0), {
      onOpen: () => {
        opened = true
      },
    })
    assert.equal(ok2, false)
    assert.equal(opened, false)
    assert.equal(s2.output().toString('utf8'), 'HTTP/1.1 400 Bad Request\r\n\r\n')
  }
})

test('upgradeWs completes RFC 6455 handshake, calls unref, and drains head after onOpen', () => {
  const socket = new MockSocket()
  const events: string[] = []
  const head = makeClientFrame(0x1, Buffer.from(JSON.stringify({ op: 'hello' }), 'utf8'))

  const ok = upgradeWs(
    makeReq({ upgrade: 'WebSocket' }),
    socket,
    head,
    (_peer, msg) => {
      events.push(`msg:${msg.op}`)
    },
    () => events.push('close'),
    () => events.push('open'),
  )

  assert.equal(ok, true)
  assert.equal(socket.unreffed, true)
  const handshake = socket.output().toString('utf8')
  assert.match(handshake, /^HTTP\/1\.1 101 Switching Protocols\r\n/)
  assert.ok(handshake.includes(`Sec-WebSocket-Accept: ${RFC_ACCEPT}\r\n`))
  assert.deepEqual(events, ['open', 'msg:hello'])
})

test('upgradeRawWs drains head binary and text frames after onOpen', () => {
  const socket = new MockSocket()
  const events: string[] = []
  const head = Buffer.concat([
    makeClientFrame(0x1, Buffer.from(JSON.stringify({ type: 'ping' }), 'utf8')),
    makeClientFrame(0x2, Buffer.from([1, 2, 3])),
  ])

  const ok = upgradeRawWs(makeReq(), socket, head, {
    onOpen: () => events.push('open'),
    onText: (_peer, msg) => {
      events.push(`text:${msg.type}`)
    },
    onBinary: (_peer, data) => {
      events.push(`bin:${Array.from(data).join(',')}`)
    },
  })

  assert.equal(ok, true)
  assert.deepEqual(events, ['open', 'text:ping', 'bin:1,2,3'])
})

test('ping frames receive pong replies with identical payload in both upgradeWs and upgradeRawWs', () => {
  const payload = Buffer.from('heartbeat-123')

  const s1 = new MockSocket()
  upgradeWs(makeReq(), s1, Buffer.alloc(0), () => {})
  s1.feed(makeClientFrame(0x9, payload))
  const frames1 = decodeServerFrames(s1.outputAfterHandshake())
  assert.equal(frames1.length, 1)
  assert.equal(frames1[0].opcode, 0x0a)
  assert.deepEqual(frames1[0].payload, payload)

  const s2 = new MockSocket()
  upgradeRawWs(makeReq(), s2, Buffer.alloc(0), {})
  s2.feed(makeClientFrame(0x9, payload))
  const frames2 = decodeServerFrames(s2.outputAfterHandshake())
  assert.equal(frames2.length, 1)
  assert.equal(frames2[0].opcode, 0x0a)
  assert.deepEqual(frames2[0].payload, payload)
})

test('upgradeWs reassembles fragmented text frames, ignores binary frames without disturbing fragments, and ignores orphan continuations', () => {
  const socket = new MockSocket()
  const received: unknown[] = []
  upgradeWs(makeReq(), socket, Buffer.alloc(0), (_peer, msg) => {
    received.push(msg)
  })

  // Orphan continuation should be ignored.
  socket.feed(makeClientFrame(0x0, Buffer.from('{"orphan":true}'), { fin: true }))
  // Standalone binary frame should be ignored.
  socket.feed(makeClientFrame(0x2, Buffer.from([0xde, 0xad, 0xbe, 0xef]), { fin: true }))
  // Fragmented text with an interleaved binary frame should still reassemble cleanly.
  socket.feed(makeClientFrame(0x1, Buffer.from('{"part":'), { fin: false }))
  socket.feed(makeClientFrame(0x2, Buffer.from([0x01, 0x02]), { fin: true }))
  socket.feed(makeClientFrame(0x0, Buffer.from('"one",'), { fin: false }))
  socket.feed(makeClientFrame(0x0, Buffer.from('"ok":true}'), { fin: true }))

  assert.deepEqual(received, [{ part: 'one', ok: true }])
})

test('upgradeRawWs reassembles fragmented text and binary frames and ignores orphan continuations', () => {
  const socket = new MockSocket()
  const texts: unknown[] = []
  const binaries: Buffer[] = []
  upgradeRawWs(makeReq(), socket, Buffer.alloc(0), {
    onText: (_peer, msg) => {
      texts.push(msg)
    },
    onBinary: (_peer, data) => {
      binaries.push(Buffer.from(data))
    },
  })

  // Orphan continuation should be ignored.
  socket.feed(makeClientFrame(0x0, Buffer.from([9, 9]), { fin: true }))

  // Fragmented text.
  socket.feed(makeClientFrame(0x1, Buffer.from('{"type":"re'), { fin: false }))
  socket.feed(makeClientFrame(0x0, Buffer.from('size","cols":80}'), { fin: true }))

  // Fragmented binary.
  socket.feed(makeClientFrame(0x2, Buffer.from([0x41, 0x42]), { fin: false }))
  socket.feed(makeClientFrame(0x0, Buffer.from([0x43, 0x44]), { fin: false }))
  socket.feed(makeClientFrame(0x0, Buffer.from([0x45]), { fin: true }))

  assert.deepEqual(texts, [{ type: 'resize', cols: 80 }])
  assert.equal(binaries.length, 1)
  assert.deepEqual(binaries[0], Buffer.from('ABCDE'))
})

test('invalid JSON text frames are tolerated without disconnecting', () => {
  const socket = new MockSocket()
  const received: unknown[] = []
  upgradeWs(makeReq(), socket, Buffer.alloc(0), (_peer, msg) => {
    received.push(msg)
  })

  socket.feed(makeClientFrame(0x1, Buffer.from('{not valid json')))
  socket.feed(makeClientFrame(0x1, Buffer.from(JSON.stringify({ ok: 1 }))))

  assert.equal(socket.destroyed, false)
  assert.deepEqual(received, [{ ok: 1 }])
})

test('MAX_WS_BYTES limit disconnects on oversized frame header or fragmented payload overflow', () => {
  // 1. Oversized frame length header (> MAX_WS_BYTES) via 64-bit extended length.
  const s1 = new MockSocket()
  upgradeWs(makeReq(), s1, Buffer.alloc(0), () => {})
  const oversizedHeader = Buffer.alloc(10)
  oversizedHeader[0] = 0x81
  oversizedHeader[1] = 127
  oversizedHeader.writeBigUInt64BE(BigInt(MAX_WS_BYTES + 1), 2)
  s1.feed(oversizedHeader)
  assert.equal(s1.destroyed, true)

  // 2. Fragment accumulation exceeding MAX_WS_BYTES.
  const s2 = new MockSocket()
  upgradeRawWs(makeReq(), s2, Buffer.alloc(0), {})
  const chunk = Buffer.alloc(8 << 20, 0x61) // 8 MiB
  s2.feed(makeClientFrame(0x2, chunk, { fin: false, masked: false }))
  assert.equal(s2.destroyed, false)
  s2.feed(makeClientFrame(0x0, chunk, { fin: false, masked: false }))
  assert.equal(s2.destroyed, false)
  s2.feed(makeClientFrame(0x0, chunk, { fin: true, masked: false })) // 24 MiB > 20 MiB
  assert.equal(s2.destroyed, true)
})

test('close frame, peer.close, and socket error destroy the socket and trigger onClose', async () => {
  // Incoming close frame (0x8).
  const s1 = new MockSocket()
  let closed1 = 0
  upgradeWs(
    makeReq(),
    s1,
    Buffer.alloc(0),
    () => {},
    () => {
      closed1++
    },
  )
  s1.feed(makeClientFrame(0x8, Buffer.alloc(0)))
  await new Promise<void>((r) => setImmediate(r))
  assert.equal(s1.destroyed, true)
  assert.equal(closed1, 1)
  const closeFrames = decodeServerFrames(s1.outputAfterHandshake())
  assert.equal(closeFrames.length, 1)
  assert.equal(closeFrames[0].opcode, 0x8)

  // Peer-initiated close + send methods (including >= 126-byte payload).
  const s2 = new MockSocket()
  let peerRef: RawWsPeer | null = null
  let closed2 = 0
  upgradeRawWs(makeReq(), s2, Buffer.alloc(0), {
    onOpen: (peer) => {
      peerRef = peer
    },
    onClose: () => {
      closed2++
    },
  })
  assert.ok(peerRef)
  const peer = peerRef as RawWsPeer
  const bigText = { msg: 'x'.repeat(200) }
  peer.sendText(bigText)
  peer.sendBinary(new Uint8Array([10, 20, 30]))
  peer.close()
  await new Promise<void>((r) => setImmediate(r))
  assert.equal(s2.destroyed, true)
  assert.equal(closed2, 1)
  const outFrames = decodeServerFrames(s2.outputAfterHandshake())
  assert.equal(outFrames.length, 3)
  assert.equal(outFrames[0].opcode, 0x1)
  assert.deepEqual(JSON.parse(outFrames[0].payload.toString('utf8')), bigText)
  assert.equal(outFrames[1].opcode, 0x2)
  assert.deepEqual(outFrames[1].payload, Buffer.from([10, 20, 30]))
  assert.equal(outFrames[2].opcode, 0x8)

  // Socket error destroys socket and invokes onClose.
  const s3 = new MockSocket()
  let wsPeer: WsPeer | null = null
  let closed3 = 0
  upgradeWs(
    makeReq(),
    s3,
    Buffer.alloc(0),
    () => {},
    () => {
      closed3++
    },
    (p) => {
      wsPeer = p
    },
  )
  assert.ok(wsPeer)
  ;(wsPeer as WsPeer).send({ ok: true })
  s3.emit('error', new Error('boom'))
  await new Promise<void>((r) => setImmediate(r))
  assert.equal(s3.destroyed, true)
  assert.equal(closed3, 1)
})

import { test } from 'node:test'
import assert from 'node:assert/strict'
import { request as httpRequest } from 'node:http'
import type { AddressInfo } from 'node:net'
import { serve } from '../../src/server/serve.ts'
import { tempDbPath } from '../support/fakes.ts'

function postRaw(
  port: number,
  path: string,
  body: Buffer | string,
  headers: Record<string, string> = {},
) {
  return new Promise<{ status: number; body: string }>((resolve, reject) => {
    const buf = Buffer.isBuffer(body) ? body : Buffer.from(body)
    let settled = false
    let gotResponse = false
    const req = httpRequest(
      {
        hostname: '127.0.0.1',
        port,
        path,
        method: 'POST',
        headers: {
          'content-length': String(buf.length),
          ...headers,
        },
      },
      (res) => {
        gotResponse = true
        const chunks: Buffer[] = []
        res.on('data', (c: Buffer) => chunks.push(c))
        res.on('end', () => {
          if (settled) return
          settled = true
          req.destroy()
          resolve({ status: res.statusCode ?? 0, body: Buffer.concat(chunks).toString('utf8') })
        })
      },
    )
    req.on('error', (err) => {
      if (settled || gotResponse) return
      settled = true
      reject(err)
    })
    req.end(buf)
  })
}

test('malformed webhook paths return 400 without crashing the hub, and oversized webhook bodies return 413', async (t) => {
  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: tempDbPath(),
      admin: { login: 'admin' },
      allowlist: [],
      github: {
        token: 'ghp_test',
        webhookSecret: 'webhook-secret',
        botLogin: 'bot',
        repos: [],
      },
    },
    () => {},
  )
  t.after(() => served.close())
  const port = (served.server.address() as AddressInfo).port

  // 1. Malformed percent-encoding in /webhooks/:id returns 400 and leaves the hub healthy.
  const malformed = await postRaw(port, '/webhooks/%E0%A4%A', '{}')
  assert.equal(malformed.status, 400)
  assert.deepEqual(JSON.parse(malformed.body), { error: 'invalid webhook path' })

  const health = await fetch(`http://127.0.0.1:${port}/api/v1/health`)
  assert.equal(health.status, 200)

  // 2. Oversized 21 MiB unauthenticated bodies on /webhooks/github and /webhooks/nonexistent return 413.
  const oversized = Buffer.alloc(21 << 20, 0x61)

  const ghRes = await postRaw(port, '/webhooks/github', oversized, { 'x-github-event': 'push' })
  assert.equal(ghRes.status, 413)
  assert.deepEqual(JSON.parse(ghRes.body), { error: 'payload too large' })

  const pluginRes = await postRaw(port, '/webhooks/nonexistent', oversized)
  assert.equal(pluginRes.status, 413)
  assert.deepEqual(JSON.parse(pluginRes.body), { error: 'payload too large' })

  // 3. Oversized chunked body without Content-Length also returns 413.
  const chunkedRes = await new Promise<{ status: number; body: string }>((resolve, reject) => {
    let settled = false
    let gotResponse = false
    const req = httpRequest(
      {
        hostname: '127.0.0.1',
        port,
        path: '/webhooks/nonexistent',
        method: 'POST',
        headers: { 'transfer-encoding': 'chunked' },
      },
      (res) => {
        gotResponse = true
        const chunks: Buffer[] = []
        res.on('data', (c: Buffer) => chunks.push(c))
        res.on('end', () => {
          if (settled) return
          settled = true
          req.destroy()
          resolve({ status: res.statusCode ?? 0, body: Buffer.concat(chunks).toString('utf8') })
        })
      },
    )
    req.on('error', (err) => {
      if (settled || gotResponse) return
      settled = true
      reject(err)
    })
    const chunk = Buffer.alloc(1 << 20, 0x62) // 1 MiB
    for (let i = 0; i < 11; i++) req.write(chunk)
    req.end()
  })
  assert.equal(chunkedRes.status, 413)
  assert.deepEqual(JSON.parse(chunkedRes.body), { error: 'payload too large' })

  // 4. Valid percent-encoded plugin ID within the limit still reaches integration routing (404 for unknown plugin).
  const validEncoded = await postRaw(port, '/webhooks/unknown%20plugin', '{}')
  assert.equal(validEncoded.status, 404)

  const healthAfter = await fetch(`http://127.0.0.1:${port}/api/v1/health`)
  assert.equal(healthAfter.status, 200)
})

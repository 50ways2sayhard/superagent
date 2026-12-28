import { test, type TestContext } from 'node:test'
import assert from 'node:assert/strict'
import { createServer, request as httpRequest, type Server } from 'node:http'
import { createHmac } from 'node:crypto'
import type { AddressInfo } from 'node:net'
import { githubWebhook } from '../../src/adapters/sources/github/webhook.ts'
import type { GitHubEvent } from '../../src/adapters/sources/github/index.ts'

const SECRET = 'webhook-secret'

async function serve(t: TestContext, opts?: { maxBodyBytes?: number }) {
  const received: GitHubEvent[] = []
  const server: Server = createServer(
    githubWebhook({
      secret: SECRET,
      ...(opts?.maxBodyBytes !== undefined ? { maxBodyBytes: opts.maxBodyBytes } : {}),
      receive(event) {
        received.push(event)
        return 'queued'
      },
    }),
  )
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r))
  const port = (server.address() as AddressInfo).port
  const url = `http://127.0.0.1:${port}/`
  t.after(() => new Promise<void>((r) => (server.close(() => r()), server.closeAllConnections())))
  return { url, port, received }
}

const sign = (body: string, secret = SECRET) =>
  'sha256=' + createHmac('sha256', secret).update(body).digest('hex')

function post(url: string, body: string, headers: Record<string, string>) {
  return fetch(url, {
    method: 'POST',
    body,
    headers: { 'x-github-event': 'issue_comment', ...headers },
  })
}

test('a correctly signed delivery is handed to the hub and its disposition echoed back', async (t) => {
  const s = await serve(t)
  const body = JSON.stringify({ action: 'created', repository: { full_name: 'acme/app' } })

  const res = await post(s.url, body, {
    'x-hub-signature-256': sign(body),
    'x-github-delivery': 'd-42',
  })

  assert.equal(res.status, 200)
  assert.deepEqual(await res.json(), { disposition: 'queued' })
  assert.deepEqual(s.received, [
    { source: 'github', name: 'issue_comment', deliveryId: 'd-42', payload: JSON.parse(body) },
  ])
})

test('deliveries with a missing, wrong, or tampered signature are rejected unseen', async (t) => {
  const s = await serve(t)
  const body = JSON.stringify({ action: 'created' })

  const missing = await post(s.url, body, {})
  const wrongSecret = await post(s.url, body, { 'x-hub-signature-256': sign(body, 'other') })
  const tampered = await post(s.url, body.replace('created', 'deleted'), {
    'x-hub-signature-256': sign(body),
  })

  assert.deepEqual([missing.status, wrongSecret.status, tampered.status], [401, 401, 401])
  assert.equal(s.received.length, 0)
})

test('a signed delivery that is not JSON is a bad request, not a server error', async (t) => {
  const s = await serve(t)
  const body = 'not json'

  const res = await post(s.url, body, { 'x-hub-signature-256': sign(body) })

  assert.equal(res.status, 400)
  assert.equal(s.received.length, 0)
})

test('oversized unauthenticated deliveries return 413 before signature verification', async (t) => {
  const s = await serve(t, { maxBodyBytes: 64 })
  const oversized = 'x'.repeat(65)

  const res = await post(s.url, oversized, {})

  assert.equal(res.status, 413)
  assert.deepEqual(await res.json(), { error: 'payload too large' })
  assert.equal(s.received.length, 0)
})

test('oversized chunked deliveries without Content-Length return 413', async (t) => {
  const s = await serve(t, { maxBodyBytes: 64 })

  const result = await new Promise<{ status: number; body: string }>((resolve, reject) => {
    let settled = false
    let gotResponse = false
    const req = httpRequest(
      {
        hostname: '127.0.0.1',
        port: s.port,
        path: '/',
        method: 'POST',
        headers: {
          'x-github-event': 'issue_comment',
          'transfer-encoding': 'chunked',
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
    req.write('a'.repeat(40))
    req.end('b'.repeat(40))
  })

  assert.equal(result.status, 413)
  assert.deepEqual(JSON.parse(result.body), { error: 'payload too large' })
  assert.equal(s.received.length, 0)
})

test('a signed delivery exactly at maxBodyBytes is accepted', async (t) => {
  const body = JSON.stringify({ action: 'created' })
  const s = await serve(t, { maxBodyBytes: Buffer.byteLength(body) })

  const res = await post(s.url, body, { 'x-hub-signature-256': sign(body) })

  assert.equal(res.status, 200)
  assert.equal(s.received.length, 1)
})

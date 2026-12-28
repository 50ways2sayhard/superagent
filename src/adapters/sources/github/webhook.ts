// GitHub webhook endpoint: signature check (X-Hub-Signature-256) and event framing.
import type { IncomingMessage, ServerResponse } from 'node:http'
import { createHmac, timingSafeEqual } from 'node:crypto'
import type { GitHubEvent } from './translate.ts'
import { MAX_WEBHOOK_BODY, readRawBody, sendPayloadTooLarge } from '../webhook-body.ts'

export interface WebhookOptions {
  secret: string
  maxBodyBytes?: number
  // Returns the disposition to echo back to GitHub (visible in the delivery log).
  receive(event: GitHubEvent): string
}

export function githubWebhook(opts: WebhookOptions) {
  const maxBodyBytes = opts.maxBodyBytes ?? MAX_WEBHOOK_BODY
  return (req: IncomingMessage, res: ServerResponse) => {
    void readRawBody(req, maxBodyBytes).then((read) => {
      if (!read.ok) {
        if (read.reason === 'too_large') sendPayloadTooLarge(req, res)
        return
      }
      if (res.writableEnded || res.headersSent) return
      const body = read.body
      if (!verify(opts.secret, body, req.headers['x-hub-signature-256'] as string | undefined)) {
        return void res.writeHead(401).end()
      }
      let payload: unknown
      try {
        payload = JSON.parse(body.toString())
      } catch {
        return void res.writeHead(400).end()
      }
      try {
        const delivery = req.headers['x-github-delivery']
        const event: GitHubEvent = {
          source: 'github',
          name: String(req.headers['x-github-event']),
          ...(typeof delivery === 'string' ? { deliveryId: delivery } : {}),
          payload,
        }
        const disposition = opts.receive(event)
        res
          .writeHead(200, { 'content-type': 'application/json' })
          .end(JSON.stringify({ disposition }))
      } catch (e) {
        console.error('github webhook failed', e)
        if (!res.writableEnded && !res.headersSent) res.writeHead(500).end()
      }
    })
  }
}

function verify(secret: string, body: Buffer, signature: string | undefined): boolean {
  if (!signature) return false
  const expected = Buffer.from('sha256=' + createHmac('sha256', secret).update(body).digest('hex'))
  const got = Buffer.from(signature)
  return got.length === expected.length && timingSafeEqual(got, expected)
}

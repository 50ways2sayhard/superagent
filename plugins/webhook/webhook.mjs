// Pure, self-contained helper logic for the `plugins/webhook/` (`sa-ext/v1`) plugin.
// Zero imports outside Node built-ins so the plugin folder can be copied standalone.
import { createHmac, timingSafeEqual } from 'node:crypto'

function headerValue(headers, name) {
  if (!headers || typeof headers !== 'object') return undefined
  const lower = String(name ?? '').toLowerCase()
  for (const [k, v] of Object.entries(headers)) {
    if (k.toLowerCase() !== lower) continue
    return Array.isArray(v) ? v[0] : v
  }
  return undefined
}

function safeEqual(a, b) {
  const ba = Buffer.from(String(a))
  const bb = Buffer.from(String(b))
  return ba.length === bb.length && timingSafeEqual(ba, bb)
}

function readDotPath(root, dotPath) {
  const raw = typeof dotPath === 'string' ? dotPath.trim() : ''
  if (!raw) return undefined
  const parts = raw
    .split('.')
    .map((p) => p.trim())
    .filter(Boolean)
  let cur = root
  for (const part of parts) {
    if (cur === null || cur === undefined) return undefined
    if (Array.isArray(cur)) {
      const idx = Number(part)
      if (!Number.isInteger(idx) || idx < 0 || idx >= cur.length) return undefined
      cur = cur[idx]
      continue
    }
    if (typeof cur === 'object') {
      cur = cur[part]
      continue
    }
    return undefined
  }
  return cur
}

function nonEmptyString(val) {
  if (typeof val === 'string' && val.trim()) return val.trim()
  if (typeof val === 'number' || typeof val === 'boolean') return String(val)
  return undefined
}

function eventAllowed(config, eventType) {
  const allowed = Array.isArray(config?.allowedEvents) ? config.allowedEvents : []
  if (allowed.length === 0) return true
  return allowed.includes('*') || allowed.includes(eventType)
}

export function verifyGenericWebhookSecret(headers, rawBody, config = {}, secrets = {}) {
  const secret =
    typeof secrets?.secret === 'string' && secrets.secret.trim()
      ? secrets.secret.trim()
      : typeof config?.secret === 'string' && config.secret.trim()
        ? config.secret.trim()
        : ''
  if (!secret) return config?.allowUnauthenticated === true
  const hdrName =
    typeof config?.signatureHeader === 'string' && config.signatureHeader.trim()
      ? config.signatureHeader.trim().toLowerCase()
      : 'x-webhook-secret'
  const got = headerValue(headers, hdrName)
  if (typeof got !== 'string' || !got) return false
  if (got.startsWith('sha256=')) {
    const bodyBuf = Buffer.isBuffer(rawBody) ? rawBody : Buffer.from(String(rawBody ?? ''))
    const expected = `sha256=${createHmac('sha256', secret).update(bodyBuf).digest('hex')}`
    return safeEqual(got, expected)
  }
  return safeEqual(got, secret)
}

export function normalizeGenericWebhook(
  integrationId,
  headers,
  rawBody,
  config = {},
  secrets = {},
) {
  if (!verifyGenericWebhookSecret(headers, rawBody, config, secrets)) {
    return { status: 401, body: { error: 'invalid webhook secret' } }
  }

  let payload
  try {
    const text = Buffer.isBuffer(rawBody) ? rawBody.toString('utf8') : String(rawBody ?? '')
    const parsed = JSON.parse(text || '{}')
    payload =
      parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : { value: parsed }
  } catch {
    return { status: 400, body: { error: 'webhook body must be valid JSON' } }
  }

  const eventType =
    nonEmptyString(readDotPath(payload, config.eventField)) ??
    nonEmptyString(payload.eventType) ??
    nonEmptyString(payload.event) ??
    nonEmptyString(payload.type) ??
    nonEmptyString(headerValue(headers, 'x-event-type')) ??
    'webhook'

  if (!eventAllowed(config, eventType)) {
    return {
      status: 200,
      body: { ok: true, eventType, filtered: true, notices: 0 },
      notices: [],
    }
  }

  const artifactRef =
    nonEmptyString(readDotPath(payload, config.artifactField)) ??
    nonEmptyString(payload.artifactRef) ??
    nonEmptyString(payload.ref)
  const title = (
    nonEmptyString(readDotPath(payload, config.titleField)) ??
    nonEmptyString(payload.title) ??
    `${integrationId} · ${eventType}`
  ).slice(0, 200)
  const summary = (
    nonEmptyString(readDotPath(payload, config.summaryField)) ??
    nonEmptyString(payload.summary) ??
    nonEmptyString(payload.message) ??
    JSON.stringify(payload)
  ).slice(0, 500)
  const actor =
    nonEmptyString(payload.actor) ??
    nonEmptyString(payload.sender?.name) ??
    nonEmptyString(payload.user?.name)
  const threadId =
    nonEmptyString(payload.threadId) ??
    (artifactRef ? `webhook:${integrationId}:${artifactRef}` : undefined)
  const dedupeSeed =
    nonEmptyString(payload.dedupeKey) ??
    nonEmptyString(payload.id) ??
    nonEmptyString(headerValue(headers, 'x-delivery-id')) ??
    `${Date.now()}`

  return {
    status: 200,
    body: { ok: true, eventType, notices: 1 },
    notices: [
      {
        dedupeKey: `generic:${eventType}:${dedupeSeed}`,
        eventType,
        ...(artifactRef ? { artifactRef } : {}),
        ...(threadId ? { threadId } : {}),
        title,
        summary,
        ...(actor ? { actor } : {}),
        preset: 'generic',
        payload,
      },
    ],
  }
}

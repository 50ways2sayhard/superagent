// Pure validation and helper rules for universal `SessionNotice` delivery (Triage-First).
import type { SessionTarget } from '../../domain/integration.ts'
import type { SessionNoticeRecord, SessionNoticeStatus } from '../repos/notices.ts'

export type { SessionNoticeRecord, SessionNoticeStatus }

export const MAX_NOTICE_DEPTH = 3
export const MAX_NOTICE_TITLE_CHARS = 160
export const MAX_NOTICE_BODY_CHARS = 8_000
export const MAX_NOTICE_TOPIC_CHARS = 80

export function parseSessionTarget(raw: unknown): SessionTarget | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null
  const r = raw as Record<string, unknown>
  if (r.kind === 'main') return { kind: 'main' }
  if (r.kind === 'plan') {
    const planId = Number(r.planId)
    if (!Number.isInteger(planId) || planId <= 0) return null
    return { kind: 'plan', planId }
  }
  if (r.kind === 'ticket') {
    const ticketId = typeof r.ticketId === 'string' ? r.ticketId.trim() : ''
    if (!ticketId) return null
    return { kind: 'ticket', ticketId }
  }
  return null
}

export function sessionTargetKey(target: SessionTarget): string {
  if (target.kind === 'main') return 'main'
  if (target.kind === 'plan') return `plan:${target.planId}`
  return `ticket:${target.ticketId}`
}

export function isSameSessionTarget(a: SessionTarget | undefined, b: SessionTarget): boolean {
  if (!a) return false
  return sessionTargetKey(a) === sessionTargetKey(b)
}

export function sanitizeNoticeText(raw: string, maxChars: number): string {
  return raw.trim().slice(0, maxChars)
}

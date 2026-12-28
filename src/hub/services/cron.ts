// cron Source (§6.3), built into the Hub like the CLI channel: each due slot of a job becomes a
// non-human Trigger `cron:<job>:<slot>`, so a slot fires once even across restarts. Until a chat
// Source exists, replies go to the CLI inbox on the run's own thread (`superagent messages`,
// `superagent reply` continue it).
import type { Source, SourceEvent } from '../../domain/source.ts'
import type { Translation } from '../../domain/trigger.ts'
import { journal } from '../store/journal.ts'
import { getCronJobSince, recordCronJobIfUnseen } from '../repos/cron.ts'
import { tx, type Db } from '../store/db.ts'

import {
  parseCronExpression,
  type CronJob,
  type CronTarget,
  type CronTicketMode,
  type ParsedCronExpr,
} from '../../config/cron.ts'
export { parseCronExpression, validateCronJob } from '../../config/cron.ts'
export type { CronJob, CronTarget, CronTicketMode, ParsedCronExpr }

export interface CronEvent extends SourceEvent {
  source: 'cron'
  job: string
  // The slot's time, ms epoch.
  slot: number
  manual?: boolean
  scope?: string
}

const WEEKDAY_MAP: Record<string, number> = {
  Sun: 0,
  Mon: 1,
  Tue: 2,
  Wed: 3,
  Thu: 4,
  Fri: 5,
  Sat: 6,
}

const fmtCache = new Map<string, Intl.DateTimeFormat>()

function getZonedFormatter(timeZone: string): Intl.DateTimeFormat {
  let fmt = fmtCache.get(timeZone)
  if (!fmt) {
    fmt = new Intl.DateTimeFormat('en-US', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      weekday: 'short',
      hourCycle: 'h23',
    })
    fmtCache.set(timeZone, fmt)
  }
  return fmt
}

interface WallParts {
  year: number
  month: number // 1..12
  day: number // 1..31
  hour: number // 0..23
  minute: number // 0..59
  dow: number // 0..6 (Sun..Sat)
}

function zonedParts(epochMs: number, timezone?: string): WallParts {
  if (!timezone) {
    const d = new Date(epochMs)
    return {
      year: d.getFullYear(),
      month: d.getMonth() + 1,
      day: d.getDate(),
      hour: d.getHours(),
      minute: d.getMinutes(),
      dow: d.getDay(),
    }
  }
  const parts = getZonedFormatter(timezone).formatToParts(new Date(epochMs))
  let year = 0
  let month = 1
  let day = 1
  let hour = 0
  let minute = 0
  let dow = 0
  for (const p of parts) {
    if (p.type === 'year') year = Number(p.value)
    else if (p.type === 'month') month = Number(p.value)
    else if (p.type === 'day') day = Number(p.value)
    else if (p.type === 'hour') hour = Number(p.value) % 24
    else if (p.type === 'minute') minute = Number(p.value)
    else if (p.type === 'weekday') dow = WEEKDAY_MAP[p.value] ?? 0
  }
  return { year, month, day, hour, minute, dow }
}

// Convert wall-clock (year, month 1..12, day, hour, minute) in optional IANA timezone to ms epoch.
function wallToEpochMs(
  year: number,
  month: number,
  day: number,
  hour: number,
  minute: number,
  timezone?: string,
): number {
  if (!timezone) {
    return new Date(year, month - 1, day, hour, minute, 0, 0).getTime()
  }
  const targetUtc = Date.UTC(year, month - 1, day, hour, minute, 0, 0)
  let guess = targetUtc
  for (let i = 0; i < 3; i++) {
    const p = zonedParts(guess, timezone)
    const asUtc = Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, 0, 0)
    const diff = targetUtc - asUtc
    if (diff === 0) break
    guess += diff
  }
  return guess
}

function matchesCronDay(parsed: ParsedCronExpr, p: WallParts): boolean {
  if (!parsed.months.has(p.month)) return false
  const domHit = parsed.doms.has(p.day)
  const dowHit = parsed.dows.has(p.dow)
  if (!parsed.domWildcard && !parsed.dowWildcard) return domHit || dowHit
  return domHit && dowHit
}

export function cronSource(): Source<CronEvent> {
  return {
    name: 'cron',
    translate(e): Translation {
      const slot = new Date(e.slot).toISOString().slice(0, 19)
      const idSuffix = e.manual ? `manual:${slot}-${e.slot % 1000}` : slot
      const thread = `cli:cron:${e.job}:${idSuffix}`
      return {
        kind: 'trigger',
        trigger: {
          id: `cron:${e.job}:${idSuffix}`,
          source: 'cron',
          kind: 'message',
          threadId: thread,
          threadUrl: `superagent://cron/${e.job}/${idSuffix}`,
          ...(e.scope ? { scope: e.scope } : {}),
          guidance:
            `This run was started on a schedule (job ${e.job}). Your report goes to the superagent command line, where a person may reply. ` +
            'Do the work in the current directory, which may start empty. If there is nothing worth reporting, report status "dropped".',
          actor: { login: `cron:${e.job}`, human: false },
          addressed: null,
          text: '',
          channel: { source: 'cli', thread },
          meta: { job: e.job, slot, ...(e.manual ? { manual: true } : {}) },
        },
      }
    },
    // Replies travel on the CLI channel.
    async send() {},
    resolveArtifact: () => null,
  }
}

// The latest slot of each job that is due now and came after the job was first seen. Older
// missed slots are skipped: after downtime a job runs once, not once per missed slot.
export function dueSlots(
  c: { db: Db; now: () => number; log?: (e: Record<string, unknown>) => void },
  jobs: CronJob[],
): CronEvent[] {
  const { db } = c
  const now = c.now()
  const out: CronEvent[] = []
  for (const j of jobs) {
    if (j.enabled === false) continue
    tx(db, () => {
      if (recordCronJobIfUnseen(db, j.job, now))
        journal(c, 'cron.job_seen', {}, { job: j.job, since: now })
    })
    const since = getCronJobSince(db, j.job)!
    const slot = latestSlot(j, now)
    if (slot !== undefined && slot > since) {
      out.push({ source: 'cron', job: j.job, slot, ...(j.project ? { scope: j.project } : {}) })
    }
  }
  return out
}

// Compute the next `count` scheduled trigger timestamps strictly after `now`.
export function previewNextRuns(job: CronJob, now: number, count = 5): number[] {
  if (job.enabled === false || count <= 0) return []
  if (job.cron) {
    const parsed = parseCronExpression(job.cron)
    const out: number[] = []
    let cursor = Math.floor(now / 60_000) * 60_000 + 60_000
    const limit = now + 366 * 24 * 3600_000
    let guard = 0
    while (out.length < count && cursor <= limit && guard++ < 600_000) {
      const p = zonedParts(cursor, job.timezone)
      if (!matchesCronDay(parsed, p)) {
        // Jump close to next day (24h - current hour/min, conservatively stepping to next day 00:00).
        const minsLeftToday = (23 - p.hour) * 60 + (60 - p.minute)
        cursor += Math.max(1, minsLeftToday) * 60_000
        continue
      }
      if (!parsed.hours.has(p.hour)) {
        cursor += Math.max(1, 60 - p.minute) * 60_000
        continue
      }
      if (parsed.minutes.has(p.minute)) {
        out.push(cursor)
      }
      cursor += 60_000
    }
    return out
  }
  if (job.every_ms && job.every_ms > 0) {
    const base = Math.floor(now / job.every_ms) * job.every_ms
    const out: number[] = []
    for (let k = 1; k <= count; k++) out.push(base + k * job.every_ms)
    return out
  }
  const times = job.at ?? []
  if (times.length === 0) return []
  const allowedDays = job.weekdays && job.weekdays.length > 0 ? new Set(job.weekdays) : null
  const today = zonedParts(now, job.timezone)
  const candidates: number[] = []
  for (let offset = 0; offset < 14 && candidates.length < count * 2; offset++) {
    const d = new Date(Date.UTC(today.year, today.month - 1, today.day + offset))
    const dow = d.getUTCDay()
    if (allowedDays && !allowedDays.has(dow)) continue
    const y = d.getUTCFullYear()
    const mo = d.getUTCMonth() + 1
    const da = d.getUTCDate()
    for (const hhmm of times) {
      const [h, m] = hhmm.split(':').map(Number)
      const ts = wallToEpochMs(y, mo, da, h, m, job.timezone)
      if (ts > now) candidates.push(ts)
    }
  }
  candidates.sort((a, b) => a - b)
  return candidates.slice(0, count)
}

function latestSlot(j: CronJob, now: number): number | undefined {
  if (j.cron) {
    const parsed = parseCronExpression(j.cron)
    let cursor = Math.floor(now / 60_000) * 60_000
    const floor = now - 8 * 24 * 3600_000
    let guard = 0
    while (cursor >= floor && guard++ < 15_000) {
      const p = zonedParts(cursor, j.timezone)
      if (!matchesCronDay(parsed, p)) {
        const minsIntoDay = p.hour * 60 + p.minute + 1
        cursor -= Math.max(1, minsIntoDay) * 60_000
        continue
      }
      if (!parsed.hours.has(p.hour)) {
        cursor -= Math.max(1, p.minute + 1) * 60_000
        continue
      }
      if (parsed.minutes.has(p.minute)) return cursor
      cursor -= 60_000
    }
    return undefined
  }
  if (j.every_ms) return Math.floor(now / j.every_ms) * j.every_ms
  const times = j.at ?? []
  if (times.length === 0) return undefined
  const allowedDays = j.weekdays && j.weekdays.length > 0 ? new Set(j.weekdays) : null
  const today = zonedParts(now, j.timezone)
  let best: number | undefined
  for (let offset = 0; offset < 8; offset++) {
    const d = new Date(Date.UTC(today.year, today.month - 1, today.day - offset))
    if (allowedDays && !allowedDays.has(d.getUTCDay())) continue
    const y = d.getUTCFullYear()
    const mo = d.getUTCMonth() + 1
    const da = d.getUTCDate()
    for (const hhmm of times) {
      const [h, m] = hhmm.split(':').map(Number)
      const ts = wallToEpochMs(y, mo, da, h, m, j.timezone)
      if (ts <= now && (best === undefined || ts > best)) best = ts
    }
    if (best !== undefined) break
  }
  return best
}

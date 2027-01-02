// Read-only diagnostic CLI commands: `superagent doctor` and `superagent debug <subcommand>`.
import { writeFileSync } from 'node:fs'
import { UsageError } from '../client.ts'
import { duration, line, print } from '../format.ts'
import type { Opts } from '../options.ts'

export interface DebugApi {
  call(op: string, body?: Record<string, unknown>): Promise<any>
}

function parseSinceMs(raw: string | undefined, now = Date.now()): number | undefined {
  if (!raw?.trim()) return undefined
  const s = raw.trim()
  if (/^\d+$/.test(s)) {
    const n = Number(s)
    // Epoch ms if >= 1e12, otherwise seconds ago
    return n >= 1e12 ? n : now - n * 1000
  }
  const m = /^(\d+(?:\.\d+)?)\s*(ms|s|m|h|d)$/i.exec(s)
  if (m) {
    const val = Number(m[1])
    const unit = m[2].toLowerCase()
    const mult =
      unit === 'ms'
        ? 1
        : unit === 's'
          ? 1000
          : unit === 'm'
            ? 60_000
            : unit === 'h'
              ? 3_600_000
              : 86_400_000
    return Math.floor(now - val * mult)
  }
  const parsed = Date.parse(s)
  if (!Number.isNaN(parsed)) return parsed
  throw new UsageError(
    `invalid --since value "${raw}" (use e.g. 30m, 2h, 1d, ISO timestamp, or epoch ms)`,
  )
}

function parsePositiveInt(raw: string | undefined, flag: string): number | undefined {
  if (raw === undefined || raw === '') return undefined
  const n = Number(raw)
  if (!Number.isInteger(n) || n <= 0) throw new UsageError(`${flag} must be a positive integer`)
  return n
}

const MAX_DOCTOR_DETAIL_IDS = 5

function formatBoundedList(items: string[], max = MAX_DOCTOR_DETAIL_IDS): string {
  if (items.length <= max) return items.join(', ')
  return `${items.slice(0, max).join(', ')} (+${items.length - max} more)`
}

function asNonEmptyStrings(value: unknown): string[] {
  if (!Array.isArray(value)) return []
  return value.filter((v): v is string => typeof v === 'string' && v.trim().length > 0)
}

function formatQueueCounts(value: unknown): string | undefined {
  if (!value || typeof value !== 'object') return undefined
  const v = value as Record<string, unknown>
  if (
    typeof v.pending !== 'number' ||
    typeof v.retrying !== 'number' ||
    typeof v.dead !== 'number'
  ) {
    return undefined
  }
  return `dead=${v.dead}, retrying=${v.retrying}, pending=${v.pending}`
}

export function formatDoctorDetails(details?: Record<string, unknown>): string | undefined {
  if (!details || typeof details !== 'object') return undefined

  const assignmentIds = asNonEmptyStrings(details.assignmentIds)
  if (assignmentIds.length > 0) {
    return `assignments: ${formatBoundedList(assignmentIds)}`
  }

  const proposalIds = asNonEmptyStrings(details.proposalIds)
  if (proposalIds.length > 0) {
    return `proposals: ${formatBoundedList(proposalIds)}`
  }

  if (Array.isArray(details.items) && details.items.length > 0) {
    const labels: string[] = []
    for (const raw of details.items) {
      if (!raw || typeof raw !== 'object') continue
      const item = raw as Record<string, unknown>
      const planSlug = typeof item.planSlug === 'string' ? item.planSlug : undefined
      const stepKey = typeof item.stepKey === 'string' ? item.stepKey : undefined
      const assignmentId =
        typeof item.assignmentId === 'string'
          ? item.assignmentId
          : typeof item.id === 'string'
            ? item.id
            : undefined
      const ticketId = typeof item.ticketId === 'string' ? item.ticketId : undefined

      if (planSlug && stepKey && ticketId) {
        labels.push(`${planSlug}:${stepKey} (${ticketId})`)
      } else if (assignmentId && ticketId) {
        labels.push(`${assignmentId} (${ticketId})`)
      } else if (assignmentId) {
        labels.push(assignmentId)
      } else if (ticketId) {
        labels.push(ticketId)
      }
    }
    if (labels.length > 0) {
      return `affected: ${formatBoundedList(labels)}`
    }
  }

  const effectSummary = formatQueueCounts(details.effect)
  const outboxSummary = formatQueueCounts(details.outbox)
  if (effectSummary && outboxSummary) {
    return `effect(${effectSummary}), outbox(${outboxSummary})`
  }

  if (typeof details.count === 'number') {
    const parts = [`count=${details.count}`]
    if (typeof details.oldestCreatedAt === 'number') {
      parts.push(`oldest=${new Date(details.oldestCreatedAt).toISOString()}`)
    }
    return parts.join(', ')
  }

  if (typeof details.mode === 'string' && typeof details.sizeBytes === 'number') {
    const sizeKiB = Math.round(details.sizeBytes / 1024)
    const walKiB = Math.round(Number(details.walBytes ?? 0) / 1024)
    return `mode=${details.mode}, size=${sizeKiB} KiB, wal=${walKiB} KiB`
  }

  const filePath =
    typeof details.path === 'string'
      ? details.path
      : typeof details.dbPath === 'string'
        ? details.dbPath
        : undefined
  if (filePath) {
    return `path: ${filePath}`
  }

  const degradedReasons = asNonEmptyStrings(details.degradedReasons)
  if (degradedReasons.length > 0) {
    return `reasons: ${formatBoundedList(degradedReasons)}`
  }

  return undefined
}

export async function doctor(api: DebugApi, o: Opts): Promise<number> {
  const res = await api.call('debug/doctor')
  if (o.json) {
    print(res)
    return res.code ?? (res.ok ? 0 : 1)
  }
  const s = res.summary ?? { ok: 0, warn: 0, fail: 0 }
  console.log(`doctor: ${res.ok ? 'ok' : 'fail'} (ok=${s.ok}, warn=${s.warn}, fail=${s.fail})`)
  for (const ch of (res.checks ?? []) as {
    id: string
    severity: string
    summary: string
    hint?: string
    details?: Record<string, unknown>
  }[]) {
    const tag = ch.severity.toUpperCase().padEnd(4)
    console.log(`  [${tag}] ${ch.id.padEnd(28)} ${ch.summary}`)
    if (ch.severity === 'fail' || ch.severity === 'warn') {
      const detailLine = formatDoctorDetails(ch.details)
      if (detailLine) {
        console.log(`         details: ${detailLine}`)
      }
      if (ch.hint) {
        console.log(`         hint: ${ch.hint}`)
      }
    }
  }
  return res.code ?? (res.ok ? 0 : 1)
}

export async function debug(api: DebugApi, o: Opts, rest: string[]): Promise<number> {
  const [sub, ...args] = rest
  if (!sub) {
    throw new UsageError(
      'superagent debug <journal|triggers|queues|ticket|assignment|state|bundle> [options]',
    )
  }

  switch (sub) {
    case 'journal':
      return debugJournalCmd(api, o)
    case 'triggers':
      return debugTriggersCmd(api, o)
    case 'queues':
      return debugQueuesCmd(api, o)
    case 'ticket':
      return debugTicketCmd(api, o, args)
    case 'assignment':
      return debugAssignmentCmd(api, o, args)
    case 'state':
      return debugStateCmd(api, o, args)
    case 'bundle':
      return debugBundleCmd(api, o, args)
    default:
      throw new UsageError(
        `unknown debug subcommand "${sub}" (expected journal, triggers, queues, ticket, assignment, state, or bundle)`,
      )
  }
}

async function debugJournalCmd(api: DebugApi, o: Opts): Promise<number> {
  const sinceMs = parseSinceMs(o.since)
  const limit = parsePositiveInt(o.limit, '--limit')
  const res = await api.call('debug/journal', {
    ...(o.kind ? { kind: o.kind } : {}),
    ...(o['kind-prefix'] ? { kindPrefix: o['kind-prefix'] } : {}),
    ...(o.ticket ? { ticketId: o.ticket } : {}),
    ...(o.trigger ? { triggerId: o.trigger } : {}),
    ...(o.assignment ? { assignmentId: o.assignment } : {}),
    ...(sinceMs !== undefined ? { sinceMs } : {}),
    ...(limit !== undefined ? { limit } : {}),
  })
  if (o.json) return print(res)
  console.log(`journal: showing ${res.entries.length} of ${res.total}`)
  for (const e of res.entries as {
    seq: number
    at: number
    kind: string
    ticketId?: string
    assignmentId?: string
    triggerId?: string
  }[]) {
    console.log(
      line([`#${e.seq}`, new Date(e.at).toISOString(), e.kind], {
        ticket: e.ticketId,
        assignment: e.assignmentId,
        trigger: e.triggerId,
      }),
    )
  }
  return 0
}

async function debugTriggersCmd(api: DebugApi, o: Opts): Promise<number> {
  const sinceMs = parseSinceMs(o.since)
  const limit = parsePositiveInt(o.limit, '--limit')
  const res = await api.call('debug/triggers', {
    ...(o.disposition ? { disposition: o.disposition } : {}),
    ...(o.source ? { source: o.source } : {}),
    ...(sinceMs !== undefined ? { sinceMs } : {}),
    ...(limit !== undefined ? { limit } : {}),
  })
  if (o.json) return print(res)
  console.log(`triggers: showing ${res.items.length} of ${res.total}`)
  for (const t of res.items as {
    id: string
    disposition: string
    source?: string
    actor?: string
    reason?: string
    receivedAt: number
    decision?: { decision: string; ticketId?: string }
  }[]) {
    console.log(
      line([t.id, t.disposition], {
        source: t.source,
        actor: t.actor,
        decision: t.decision?.decision,
        ticket: t.decision?.ticketId,
        reason: t.reason,
        at: new Date(t.receivedAt).toISOString(),
      }),
    )
  }
  return 0
}

async function debugQueuesCmd(api: DebugApi, o: Opts): Promise<number> {
  const limit = parsePositiveInt(o.limit, '--limit')
  const res = await api.call('debug/queues', {
    ...(o.queue ? { queue: o.queue } : {}),
    ...(o.state ? { state: o.state } : {}),
    ...(o.kind ? { kind: o.kind } : {}),
    ...(o.ticket ? { ticketId: o.ticket } : {}),
    ...(limit !== undefined ? { limit } : {}),
  })
  if (o.json) return print(res)
  const ec = res.counts?.effect ?? { pending: 0, retrying: 0, dead: 0 }
  const oc = res.counts?.outbox ?? { pending: 0, retrying: 0, dead: 0 }
  console.log(`effect queue: pending=${ec.pending} retrying=${ec.retrying} dead=${ec.dead}`)
  for (const e of (res.effects ?? []) as {
    id: number
    kind: string
    state: string
    attempts: number
    overdueMs: number
    lastError?: string
  }[]) {
    console.log(
      line([`  effect#${e.id}`, e.kind, e.state], {
        attempts: e.attempts,
        overdue: e.overdueMs > 0 ? duration(e.overdueMs) : undefined,
        error: e.lastError,
      }),
    )
  }
  console.log(`outbox queue: pending=${oc.pending} retrying=${oc.retrying} dead=${oc.dead}`)
  for (const m of (res.outbox ?? []) as {
    id: number
    ticketId?: string
    state: string
    attempts: number
    overdueMs: number
    lastError?: string
  }[]) {
    console.log(
      line([`  outbox#${m.id}`, m.state], {
        ticket: m.ticketId,
        attempts: m.attempts,
        overdue: m.overdueMs > 0 ? duration(m.overdueMs) : undefined,
        error: m.lastError,
      }),
    )
  }
  return 0
}

async function debugTicketCmd(api: DebugApi, o: Opts, args: string[]): Promise<number> {
  const ticketId = args[0] ?? o.ticket
  if (!ticketId || args.length > 1)
    throw new UsageError('superagent debug ticket <ticketId> [--json]')
  const res = await api.call('debug/ticket', { ticketId })
  if (o.json) return print(res)
  console.log(
    line([res.ticket.id, res.ticket.phase], {
      title: res.ticket.title,
      role: res.ticket.role,
      project: res.ticket.project,
    }),
  )
  console.log(
    `  assignments: ${res.assignments.length}, reports: ${res.reports.length}, inputs: ${res.inputs.length}, activities: ${res.activities.length}`,
  )
  for (const a of res.assignments as {
    id: string
    role: string
    status: string
    attempt: number
    endedReason?: string
    failure?: string
  }[]) {
    console.log(
      line([`  ${a.id}`, a.role, a.status], {
        attempt: a.attempt,
        ended: a.endedReason,
        failure: a.failure,
      }),
    )
  }
  if (res.queues.effects.length > 0 || res.queues.outbox.length > 0) {
    console.log(
      `  pending queues: effects=${res.queues.effects.length}, outbox=${res.queues.outbox.length}`,
    )
  }
  return 0
}

async function debugAssignmentCmd(api: DebugApi, o: Opts, args: string[]): Promise<number> {
  const assignmentId = args[0] ?? o.assignment
  if (!assignmentId || args.length > 1) {
    throw new UsageError(
      'superagent debug assignment <assignmentId> [--logs <file>] [--tail <n>] [--json]',
    )
  }
  if (o.logs) {
    const tailLines = parsePositiveInt(o.tail, '--tail')
    const res = await api.call('debug/archive', {
      assignmentId,
      file: o.logs,
      ...(tailLines !== undefined ? { tailLines } : {}),
    })
    if (o.json) return print(res)
    process.stdout.write(res.content)
    if (!res.content.endsWith('\n')) process.stdout.write('\n')
    if (res.truncated) console.error(`[truncated; total ${res.totalBytes} bytes]`)
    return 0
  }
  const res = await api.call('debug/assignment', { assignmentId })
  if (o.json) return print(res)
  const a = res.assignment
  console.log(
    line([a.id, a.role, a.status], {
      ticket: a.ticketId,
      attempt: a.attempt,
      accepted: a.accepted,
      ended: a.endedReason,
      failure: a.failure,
    }),
  )
  if (res.archiveFiles?.length) {
    console.log(`  archive files: ${res.archiveFiles.join(', ')}`)
  }
  if (res.reports?.length) {
    console.log(`  reports: ${res.reports.length}`)
  }
  return 0
}

async function debugStateCmd(api: DebugApi, o: Opts, args: string[]): Promise<number> {
  const section = args[0]
  if (!section || args.length > 1) {
    throw new UsageError(
      'superagent debug state <plans|questions|proposals|deps|kv|cron> [--status <s>] [--limit <n>] [--json]',
    )
  }
  const limit = parsePositiveInt(o.limit, '--limit')
  const res = await api.call('debug/state', {
    section,
    ...(o.status ? { status: o.status } : {}),
    ...(limit !== undefined ? { limit } : {}),
  })
  if (o.json) return print(res)
  console.log(`state.${res.section}: ${res.total} item(s)`)
  for (const item of res.items as Record<string, unknown>[]) {
    console.log(`  ${JSON.stringify(item)}`)
  }
  return 0
}

async function debugBundleCmd(api: DebugApi, o: Opts, args: string[]): Promise<number> {
  const ref = o.ref ?? o.ticket ?? args[0]
  const sinceMs = parseSinceMs(o.since)
  const format = o.format ?? (o.json ? 'json' : 'markdown')
  const res = await api.call('debug/bundle', {
    ...(o.scope ? { scope: o.scope } : {}),
    ...(ref ? { ref } : {}),
    ...(sinceMs !== undefined ? { sinceMs } : {}),
    format,
  })
  const output =
    res.format === 'markdown' ? String(res.markdown) : JSON.stringify(res.bundle ?? res, null, 2)
  if (o.out) {
    writeFileSync(o.out, output.endsWith('\n') ? output : `${output}\n`, 'utf8')
    if (o.json) return print({ written: o.out, format: res.format })
    console.log(`wrote diagnostic bundle to ${o.out}`)
    return 0
  }
  if (o.json && res.format !== 'json') return print(res)
  console.log(output)
  return 0
}

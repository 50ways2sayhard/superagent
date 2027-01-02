// `superagent cron [list|save|delete|run]`:
// manages scheduled Hub cron jobs via /api/v1/cron*.
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { parse as parseYaml } from 'yaml'
import { expandHome } from '../../../src/config/path.ts'
import { type Client, UsageError } from '../client.ts'
import { confirmAction } from '../confirm.ts'
import { duration, formatTimestamp, line, normalizePlanRef, print } from '../format.ts'
import type { Opts } from '../options.ts'

interface CliCronJobView {
  job: string
  enabled?: boolean
  role?: string
  project?: string
  target?: { kind: string; planId?: number }
  at?: string[]
  every_ms?: number
  timezone?: string
  cron?: string
  nextRuns?: number[]
  lastTicketId?: string
}

function loadJobFile(rawPath: string): Record<string, unknown> {
  const filePath = resolve(expandHome(rawPath))
  let content: string
  try {
    content = readFileSync(filePath, 'utf8')
  } catch (e) {
    throw new UsageError(
      `cannot read cron job file "${rawPath}": ${e instanceof Error ? e.message : String(e)}`,
    )
  }
  let parsed: unknown
  try {
    parsed = parseYaml(content)
  } catch (e) {
    throw new UsageError(
      `invalid YAML/JSON in "${rawPath}": ${e instanceof Error ? e.message : String(e)}`,
    )
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new UsageError(`cron job file "${rawPath}" must contain a YAML/JSON object`)
  }
  return parsed as Record<string, unknown>
}

function parseEveryMs(raw: string): number {
  const s = raw.trim().toLowerCase()
  const m = /^(\d+(?:\.\d+)?)\s*(ms|s|m|h|d)?$/.exec(s)
  if (!m) {
    throw new UsageError(`invalid --every "${raw}" (expected duration like 30s, 5m, 1h, or ms)`)
  }
  const val = Number(m[1])
  const unit = m[2] ?? 'ms'
  const mult =
    unit === 'ms'
      ? 1
      : unit === 's'
        ? 1_000
        : unit === 'm'
          ? 60_000
          : unit === 'h'
            ? 3_600_000
            : 86_400_000
  const ms = Math.floor(val * mult)
  if (!Number.isFinite(ms) || ms <= 0) {
    throw new UsageError(`invalid --every "${raw}" (must be positive)`)
  }
  return ms
}

function parseWeekdays(raw: string): number[] {
  const parts = raw
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean)
  if (parts.length === 0) throw new UsageError('--weekdays requires comma-separated integers 0-6')
  return parts.map((p) => {
    const n = Number(p)
    if (!Number.isInteger(n) || n < 0 || n > 6) {
      throw new UsageError(`invalid weekday "${p}" (expected integer 0-6)`)
    }
    return n
  })
}

function formatSchedule(j: CliCronJobView): string | undefined {
  if (j.cron) return j.cron
  if (j.at?.length) return `at ${j.at.join(',')}`
  if (j.every_ms) return `every ${duration(j.every_ms)}`
  return undefined
}

export async function cron(api: Client, o: Opts, rest: string[] = []): Promise<number> {
  const [sub, arg, ...extra] = rest

  if (!sub || sub === 'list') {
    if (arg !== undefined) throw new UsageError('superagent cron [list] [--json]')
    const res = await api.call<{ jobs: CliCronJobView[]; configurable: boolean }>('cron')
    if (o.json) return print(res)
    const jobs = res.jobs ?? []
    if (jobs.length === 0) {
      console.log(`No cron jobs configured on ${api.c.hub}.`)
      return 0
    }
    for (const j of jobs) {
      const target =
        j.target?.kind === 'plan'
          ? `plan:${j.target.planId}`
          : j.target?.kind && j.target.kind !== 'ticket'
            ? j.target.kind
            : undefined
      console.log(
        line([j.job, j.enabled === false ? 'disabled' : 'enabled'], {
          schedule: formatSchedule(j),
          tz: j.timezone,
          role: j.role,
          project: j.project,
          target,
          next: j.nextRuns?.[0] ? formatTimestamp(j.nextRuns[0]) : undefined,
          lastTicket: j.lastTicketId,
        }),
      )
    }
    return 0
  }

  if (sub === 'save') {
    if (extra.length > 0) {
      throw new UsageError(
        'superagent cron save [<job>] [--file <path>] [--cron <expr>] [--at <HH:MM,...>] [--every <dur>] [--weekdays <0-6,...>] [--timezone <tz>] [--prompt <text>] [--role <role>] [--project <name>] [--ticket-mode <per_run|long_lived>] [--target <ticket|main|plan>] [--plan <id>] [--enabled|--disabled] [--rename-from <job>] [--json]',
      )
    }
    if (o.enabled && o.disabled) {
      throw new UsageError('--enabled and --disabled cannot be used together')
    }
    const filePath = o.file?.[0]
    const base = filePath ? loadJobFile(filePath) : {}
    const jobName = arg?.trim() || (typeof base.job === 'string' ? base.job.trim() : '')
    if (!jobName) {
      throw new UsageError('cron save requires a <job> name (or job in --file)')
    }

    const payloadJob: Record<string, unknown> = { ...base, job: jobName }
    if (o.enabled) payloadJob.enabled = true
    else if (o.disabled) payloadJob.enabled = false
    if (o.prompt !== undefined) payloadJob.prompt = o.prompt
    if (o.role !== undefined) payloadJob.role = o.role.trim()
    if (o.project !== undefined) payloadJob.project = o.project.trim()
    if (o['ticket-mode'] !== undefined) {
      const tm = o['ticket-mode'].trim()
      if (tm !== 'per_run' && tm !== 'long_lived') {
        throw new UsageError(`invalid --ticket-mode "${tm}" (expected per_run or long_lived)`)
      }
      payloadJob.ticketMode = tm
    }
    if (o.cron !== undefined) payloadJob.cron = o.cron.trim()
    if (o.at !== undefined) {
      payloadJob.at = o.at
        .split(',')
        .map((s) => s.trim())
        .filter(Boolean)
    }
    if (o.every !== undefined) payloadJob.every_ms = parseEveryMs(o.every)
    if (o.weekdays !== undefined) payloadJob.weekdays = parseWeekdays(o.weekdays)
    if (o.timezone !== undefined) payloadJob.timezone = o.timezone.trim()

    if (o.target !== undefined || o.plan !== undefined) {
      const kind = o.target?.trim() || (o.plan ? 'plan' : 'ticket')
      if (kind !== 'ticket' && kind !== 'main' && kind !== 'plan') {
        throw new UsageError(`invalid --target "${kind}" (expected ticket, main, or plan)`)
      }
      if (kind === 'plan') {
        if (!o.plan) throw new UsageError('--target plan requires --plan <id>')
        const planRef = normalizePlanRef(o.plan)
        if (typeof planRef !== 'number' || !Number.isInteger(planRef) || planRef <= 0) {
          throw new UsageError(
            `invalid --plan "${o.plan}" (expected positive plan ID like 1 or P-1)`,
          )
        }
        payloadJob.target = { kind: 'plan', planId: planRef }
      } else {
        if (o.plan) throw new UsageError('--plan can only be used with --target plan')
        payloadJob.target = { kind }
      }
    }

    const renameFrom = o['rename-from']?.trim() || undefined
    const res = await api.call<{ jobs: CliCronJobView[] }>('cron/save', {
      job: payloadJob,
      ...(renameFrom ? { renameFrom } : {}),
    })
    if (o.json) return print(res)
    console.log(`saved cron job ${jobName} on ${api.c.hub} (${res.jobs.length} total)`)
    return 0
  }

  if (sub === 'delete') {
    if (!arg || extra.length > 0) {
      throw new UsageError('superagent cron delete <job> [--yes] [--json]')
    }
    const confirmed = await confirmAction({
      yes: o.yes,
      json: o.json,
      prompt: `Delete cron job "${arg}" permanently?`,
      nonInteractiveMessage: `Refusing to delete cron job "${arg}" without confirmation; re-run with --yes to proceed.`,
      jsonData: { job: arg },
    })
    if (!confirmed) return 1
    const res = await api.call<{ jobs: CliCronJobView[] }>('cron/delete', { job: arg })
    if (o.json) return print(res)
    console.log(`deleted cron job ${arg} on ${api.c.hub} (${res.jobs.length} remaining)`)
    return 0
  }

  if (sub === 'run') {
    if (!arg || extra.length > 0) {
      throw new UsageError('superagent cron run <job> [--json]')
    }
    const res = await api.call<{ triggerId: string; job: string }>('cron/run-now', { job: arg })
    if (o.json) return print(res)
    console.log(`triggered cron job ${res.job} on ${api.c.hub} (trigger=${res.triggerId})`)
    return 0
  }

  throw new UsageError('superagent cron <list|save|delete|run> [options]')
}

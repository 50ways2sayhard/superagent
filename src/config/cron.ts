// Pure cron job configuration schema, expression parser, and validator (zero DB dependencies).
export type CronTicketMode = 'per_run' | 'long_lived'

export interface CronTarget {
  kind: 'ticket' | 'plan' | 'main'
  planId?: number
}

export interface CronJob {
  job: string
  enabled?: boolean
  prompt?: string
  role?: string
  projectId?: string
  project?: string
  ticketMode?: CronTicketMode
  target?: CronTarget
  at?: string[]
  every_ms?: number
  weekdays?: number[]
  timezone?: string
  cron?: string
}

export interface ParsedCronExpr {
  minutes: Set<number>
  hours: Set<number>
  doms: Set<number>
  months: Set<number>
  dows: Set<number>
  domWildcard: boolean
  dowWildcard: boolean
}

function parseCronField(
  raw: string,
  min: number,
  max: number,
  label: string,
  wrapSevenToZero = false,
): Set<number> {
  const out = new Set<number>()
  const parts = raw.split(',')
  for (const part of parts) {
    if (!part) throw new Error(`cron ${label}: empty list element in "${raw}"`)
    const slashSplit = part.split('/')
    if (slashSplit.length > 2) throw new Error(`cron ${label}: invalid step "${part}"`)
    const [rangeStr, stepStr] = slashSplit
    const step = stepStr === undefined ? 1 : Number(stepStr)
    if (!Number.isInteger(step) || step <= 0) {
      throw new Error(`cron ${label}: step must be a positive integer (got "${stepStr}")`)
    }
    let start: number
    let end: number
    if (rangeStr === '*') {
      start = min
      end = max
    } else if (rangeStr.includes('-')) {
      const [aStr, bStr] = rangeStr.split('-')
      if (rangeStr.split('-').length !== 2 || !/^\d+$/.test(aStr) || !/^\d+$/.test(bStr)) {
        throw new Error(`cron ${label}: invalid range "${rangeStr}"`)
      }
      start = Number(aStr)
      end = Number(bStr)
      if (start < min || end > max || start > end) {
        throw new Error(`cron ${label}: range ${start}-${end} out of bounds [${min}, ${max}]`)
      }
    } else {
      if (!/^\d+$/.test(rangeStr)) throw new Error(`cron ${label}: invalid value "${rangeStr}"`)
      start = Number(rangeStr)
      end = stepStr === undefined ? start : max
      if (start < min || start > max) {
        throw new Error(`cron ${label}: value ${start} out of bounds [${min}, ${max}]`)
      }
    }
    for (let v = start; v <= end; v += step) {
      out.add(wrapSevenToZero && v === 7 ? 0 : v)
    }
  }
  if (out.size === 0) throw new Error(`cron ${label}: matched no values`)
  return out
}

export function parseCronExpression(expr: string): ParsedCronExpr {
  const fields = expr.trim().split(/\s+/)
  if (fields.length !== 5) {
    throw new Error(
      `cron expression must have 5 fields (min hour dom month dow), got ${fields.length}`,
    )
  }
  const [minStr, hourStr, domStr, monthStr, dowStr] = fields
  return {
    minutes: parseCronField(minStr, 0, 59, 'minute'),
    hours: parseCronField(hourStr, 0, 23, 'hour'),
    doms: parseCronField(domStr, 1, 31, 'day-of-month'),
    months: parseCronField(monthStr, 1, 12, 'month'),
    dows: parseCronField(dowStr, 0, 7, 'day-of-week', true),
    domWildcard: domStr === '*',
    dowWildcard: dowStr === '*',
  }
}

export function validateCronJob(j: CronJob, prefix = 'cron'): CronJob {
  const name = typeof j?.job === 'string' ? j.job.trim() : ''
  if (!name || !/^[A-Za-z0-9._-]+$/.test(name)) {
    throw new Error(
      `${prefix}: cron job needs a name of letters, digits, . _ - (got ${String(j?.job)})`,
    )
  }
  if (j.enabled !== undefined && typeof j.enabled !== 'boolean') {
    throw new Error(`${prefix}.${name}.enabled must be a boolean`)
  }
  if (j.prompt !== undefined && typeof j.prompt !== 'string') {
    throw new Error(`${prefix}.${name}.prompt must be a string`)
  }
  if (j.role !== undefined && typeof j.role !== 'string') {
    throw new Error(`${prefix}.${name}.role must be a string`)
  }
  if (j.projectId !== undefined && typeof j.projectId !== 'string') {
    throw new Error(`${prefix}.${name}.projectId must be a string`)
  }
  if (j.project !== undefined && typeof j.project !== 'string') {
    throw new Error(`${prefix}.${name}.project must be a string`)
  }
  if (j.ticketMode !== undefined && j.ticketMode !== 'per_run' && j.ticketMode !== 'long_lived') {
    throw new Error(`${prefix}.${name}.ticketMode must be per_run or long_lived`)
  }
  let target: CronTarget | undefined
  if (j.target !== undefined && j.target !== null) {
    if (typeof j.target !== 'object' || Array.isArray(j.target)) {
      throw new Error(`${prefix}.${name}.target must be an object`)
    }
    const kind = j.target.kind
    if (kind !== 'ticket' && kind !== 'plan' && kind !== 'main') {
      throw new Error(`${prefix}.${name}.target.kind must be ticket, plan, or main`)
    }
    if (kind === 'plan') {
      const planId = Number(j.target.planId)
      if (!Number.isInteger(planId) || planId <= 0) {
        throw new Error(`${prefix}.${name}.target.planId must be a positive integer`)
      }
      target = { kind: 'plan', planId }
    } else if (kind === 'main') {
      target = { kind: 'main' }
    } else {
      target = { kind: 'ticket' }
    }
  }
  let at: string[] | undefined
  if (j.at !== undefined) {
    if (
      !Array.isArray(j.at) ||
      !j.at.every((t) => typeof t === 'string' && /^([01]\d|2[0-3]):[0-5]\d$/.test(t))
    ) {
      throw new Error(`${prefix}.${name}.at takes "HH:MM" times`)
    }
    if (j.at.length > 0) at = [...j.at]
  }
  let every_ms: number | undefined
  if (j.every_ms !== undefined) {
    const n = Number(j.every_ms)
    if (!Number.isFinite(n) || n <= 0) {
      throw new Error(`${prefix}.${name}.every_ms must be a positive number`)
    }
    every_ms = Math.floor(n)
  }
  let weekdays: number[] | undefined
  if (j.weekdays !== undefined) {
    if (
      !Array.isArray(j.weekdays) ||
      !j.weekdays.every((d) => Number.isInteger(d) && d >= 0 && d <= 6)
    ) {
      throw new Error(`${prefix}.${name}.weekdays must be integers 0-6`)
    }
    if (j.weekdays.length > 0) weekdays = [...new Set(j.weekdays)].sort((a, b) => a - b)
  }
  let timezone: string | undefined
  if (j.timezone !== undefined && j.timezone.trim() !== '') {
    const tz = j.timezone.trim()
    try {
      new Intl.DateTimeFormat(undefined, { timeZone: tz })
    } catch {
      throw new Error(`${prefix}.${name}.timezone is invalid: ${tz}`)
    }
    timezone = tz
  }
  let cron: string | undefined
  if (j.cron !== undefined && j.cron.trim() !== '') {
    cron = j.cron.trim()
    try {
      parseCronExpression(cron)
    } catch (e) {
      throw new Error(`${prefix}.${name}: ${e instanceof Error ? e.message : String(e)}`)
    }
  }
  if (!cron && !(at && at.length > 0) && !(every_ms && every_ms > 0)) {
    throw new Error(`${prefix}.${name} needs cron, at, or every_ms`)
  }
  const prompt = j.prompt?.trim() ? j.prompt.trim() : undefined
  const role = j.role?.trim() ? j.role.trim() : undefined
  const projectId = j.projectId?.trim() ? j.projectId.trim() : undefined
  const project = j.project?.trim() ? j.project.trim() : undefined
  return {
    job: name,
    ...(j.enabled !== undefined ? { enabled: j.enabled } : {}),
    ...(prompt !== undefined ? { prompt } : {}),
    ...(role !== undefined ? { role } : {}),
    ...(projectId !== undefined ? { projectId } : {}),
    ...(project !== undefined ? { project } : {}),
    ...(j.ticketMode !== undefined ? { ticketMode: j.ticketMode } : {}),
    ...(target !== undefined ? { target } : {}),
    ...(at !== undefined ? { at } : {}),
    ...(every_ms !== undefined ? { every_ms } : {}),
    ...(weekdays !== undefined ? { weekdays } : {}),
    ...(timezone !== undefined ? { timezone } : {}),
    ...(cron !== undefined ? { cron } : {}),
  }
}

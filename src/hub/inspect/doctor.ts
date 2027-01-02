// `doctor`: read-only state-machine invariant and database hygiene checks.
import { existsSync, statSync } from 'node:fs'
import { isAbsolute, relative, resolve } from 'node:path'
import { expandHome } from '../../config/path.ts'
import { DEFAULT_TIMING } from '../../config/defaults.ts'
import type { ProfileInfo, RuntimeProbeResult } from '../../protocol/assignment.ts'
import type { MainSessionStatus } from '../../protocol/health.ts'
import {
  listOrphanedPendingAssignmentIds,
  listRunningLiveAssignmentsLastActive,
} from '../repos/assignments.ts'
import { listExpiredPendingProposals } from '../repos/control-proposals.ts'
import {
  countEffectQueueStates,
  countOutboxQueueStates,
  countPendingQuestionsDebug,
  listActiveAssignmentsOnClosedTickets,
  listPlanStepDanglingTickets,
} from '../repos/debug.ts'
import { paused } from '../services/pause.ts'
import type { InspectCtx } from './index.ts'
import { redactString } from './redact.ts'

export function sanitizeConfigError(err: unknown): string {
  const raw = err instanceof Error ? err.message : String(err)
  // Strip multi-line YAML source excerpts (YAMLParseError embeds surrounding raw lines
  // after the first newline, which may contain unredacted secrets/tokens).
  const firstLine = raw.split(/\r?\n/, 1)[0].trim().replace(/:$/, '')
  return redactString(firstLine || 'configuration parse error', 300)
}

export type DoctorSeverity = 'ok' | 'warn' | 'fail'

export interface DoctorCheck {
  id: string
  severity: DoctorSeverity
  summary: string
  hint?: string
  details?: Record<string, unknown>
}

export interface DoctorView {
  ok: boolean
  code: 0 | 1
  checkedAt: number
  summary: {
    ok: number
    warn: number
    fail: number
  }
  checks: DoctorCheck[]
}

function isInsideDir(candidate: string, dir: string): boolean {
  const rel = relative(dir, candidate)
  return rel === '' || (!rel.startsWith('..') && !isAbsolute(rel))
}

export function debugDoctor(c: InspectCtx): DoctorView {
  const now = c.now()
  const { silentAfterMs } = c.timing ?? DEFAULT_TIMING
  const checks: DoctorCheck[] = []

  // 1. Hub pause state
  const p = paused(c.db)
  checks.push(
    p
      ? {
          id: 'hub_paused',
          severity: 'warn',
          summary: `Hub is paused by ${p.by}${p.reason ? ` (${p.reason})` : ''}`,
          hint: 'Run `superagent resume` to resume Hub dispatch.',
          details: { by: p.by, ...(p.reason ? { reason: p.reason } : {}) },
        }
      : { id: 'hub_paused', severity: 'ok', summary: 'Hub dispatch is active' },
  )

  // 2. Effect & Outbox queues
  const effectCounts = countEffectQueueStates(c.db)
  const outboxCounts = countOutboxQueueStates(c.db)
  if (effectCounts.dead > 0 || outboxCounts.dead > 0) {
    checks.push({
      id: 'queues_dead',
      severity: 'fail',
      summary: `Dead queue items found (effects: ${effectCounts.dead}, outbox: ${outboxCounts.dead})`,
      hint: 'Inspect dead items with `superagent debug queues --state dead` and check recent errors with `superagent debug journal`.',
      details: { effect: effectCounts, outbox: outboxCounts },
    })
  } else if (effectCounts.retrying > 0 || outboxCounts.retrying > 0) {
    checks.push({
      id: 'queues_retrying',
      severity: 'warn',
      summary: `Retrying queue items (effects: ${effectCounts.retrying}, outbox: ${outboxCounts.retrying})`,
      hint: 'Inspect retrying items with `superagent debug queues --state retrying` to see backoff errors.',
      details: { effect: effectCounts, outbox: outboxCounts },
    })
  } else {
    checks.push({
      id: 'queues_health',
      severity: 'ok',
      summary: `Queues healthy (pending effects: ${effectCounts.pending}, pending outbox: ${outboxCounts.pending})`,
      details: { effect: effectCounts, outbox: outboxCounts },
    })
  }

  // 3. Silent running assignments
  const silent = listRunningLiveAssignmentsLastActive(c.db)
    .map((a) => ({ ...a, silentMs: now - a.lastAt }))
    .filter((a) => a.silentMs >= silentAfterMs)
  checks.push(
    silent.length > 0
      ? {
          id: 'assignments_silent',
          severity: 'fail',
          summary: `${silent.length} running assignment(s) silent beyond threshold`,
          hint: 'Inspect silent assignments with `superagent debug assignment <id>` or check runner logs with `superagent debug assignment <id> --logs stderr.log`.',
          details: { items: silent.slice(0, 20) },
        }
      : { id: 'assignments_silent', severity: 'ok', summary: 'No silent running assignments' },
  )

  // 4. Orphaned pending assignments (no launch effect)
  const orphaned = listOrphanedPendingAssignmentIds(c.db)
  checks.push(
    orphaned.length > 0
      ? {
          id: 'assignments_orphaned_pending',
          severity: 'fail',
          summary: `${orphaned.length} pending assignment(s) have no queued launch effect`,
          hint: 'Inspect orphaned assignments with `superagent debug assignment <id>` and verify queued effects with `superagent debug queues`.',
          details: { assignmentIds: orphaned.slice(0, 20) },
        }
      : {
          id: 'assignments_orphaned_pending',
          severity: 'ok',
          summary: 'No orphaned pending assignments',
        },
  )

  // 5. Active assignments attached to ended/archived tickets
  const staleActive = listActiveAssignmentsOnClosedTickets(c.db)
  checks.push(
    staleActive.length > 0
      ? {
          id: 'assignments_on_closed_tickets',
          severity: 'fail',
          summary: `${staleActive.length} active assignment(s) belong to ended or archived tickets`,
          hint: 'Inspect affected tickets and assignments with `superagent debug ticket <ticketId>` or `superagent debug assignment <id>`.',
          details: { items: staleActive.slice(0, 20) },
        }
      : {
          id: 'assignments_on_closed_tickets',
          severity: 'ok',
          summary: 'No active assignments on closed tickets',
        },
  )

  // 6. Plan steps pointing to missing tickets
  const danglingSteps = listPlanStepDanglingTickets(c.db)
  checks.push(
    danglingSteps.length > 0
      ? {
          id: 'plan_dangling_step_tickets',
          severity: 'fail',
          summary: `${danglingSteps.length} plan step(s) reference missing tickets`,
          hint: 'Inspect affected plans with `superagent debug state plans` and `superagent plan show <slug>`.',
          details: { items: danglingSteps.slice(0, 20) },
        }
      : {
          id: 'plan_dangling_step_tickets',
          severity: 'ok',
          summary: 'All bound plan steps reference valid tickets',
        },
  )

  // 7. Expired pending control proposals
  const expiredProposals = listExpiredPendingProposals(c.db, now)
  checks.push(
    expiredProposals.length > 0
      ? {
          id: 'proposals_expired_pending',
          severity: 'warn',
          summary: `${expiredProposals.length} pending control proposal(s) are past expiration`,
          hint: 'Review expired proposals with `superagent proposal list` and approve or reject them as needed.',
          details: { proposalIds: expiredProposals.slice(0, 20).map((x) => x.id) },
        }
      : {
          id: 'proposals_expired_pending',
          severity: 'ok',
          summary: 'No expired pending control proposals',
        },
  )

  // 8. Pending human questions
  const pendingQuestions = countPendingQuestionsDebug(c.db)
  checks.push(
    pendingQuestions.count > 0
      ? {
          id: 'questions_pending',
          severity: 'warn',
          summary: `${pendingQuestions.count} pending user question(s) waiting for response`,
          hint: 'Review and answer pending questions with `superagent question list`.',
          details: pendingQuestions,
        }
      : { id: 'questions_pending', severity: 'ok', summary: 'No pending user questions' },
  )

  // 9. Database file hygiene & security (when backed by a real file)
  if (c.dbPath && c.dbPath !== ':memory:' && existsSync(c.dbPath)) {
    try {
      const dbResolved = resolve(c.dbPath)
      const st = statSync(dbResolved)
      const walPath = `${dbResolved}-wal`
      const walBytes = existsSync(walPath) ? statSync(walPath).size : 0
      const modeOctal = (st.mode & 0o777).toString(8).padStart(3, '0')
      const warnings: string[] = []
      const hints: string[] = []
      if ((st.mode & 0o077) !== 0) {
        warnings.push(`database permissions are ${modeOctal} (recommended 600)`)
        const quotedPath = dbResolved.replace(/(["\\$`])/g, '\\$1')
        hints.push(`run \`chmod 600 "${quotedPath}"\` to restrict database permissions`)
      }
      if (walBytes > 64 * 1024 * 1024) {
        warnings.push(`WAL file is large (${Math.round(walBytes / (1024 * 1024))} MiB)`)
        hints.push('restart the Hub or run a WAL checkpoint to shrink the WAL file')
      }
      let insideLocalProject = false
      for (const proj of c.projects ?? []) {
        if (proj.kind !== 'local' || !proj.path) continue
        const projRoot = resolve(expandHome(proj.path) ?? proj.path)
        if (isInsideDir(dbResolved, projRoot)) {
          warnings.push(`database file resides inside local project "${proj.name}"`)
          insideLocalProject = true
        }
      }
      if (insideLocalProject) {
        hints.push('move hub.db outside the project directory and update `db` in hub.yaml')
      }
      checks.push(
        warnings.length > 0
          ? {
              id: 'db_hygiene',
              severity: 'warn',
              summary: warnings.join('; '),
              hint: `${hints.join('; ')}.`,
              details: { sizeBytes: st.size, walBytes, mode: modeOctal },
            }
          : {
              id: 'db_hygiene',
              severity: 'ok',
              summary: `Database hygiene ok (mode ${modeOctal}, ${Math.round(st.size / 1024)} KiB)`,
              details: { sizeBytes: st.size, walBytes, mode: modeOctal },
            },
      )
    } catch {
      // Skip stat errors on virtual or inaccessible paths.
    }
  }

  const summary = {
    ok: checks.filter((x) => x.severity === 'ok').length,
    warn: checks.filter((x) => x.severity === 'warn').length,
    fail: checks.filter((x) => x.severity === 'fail').length,
  }
  const ok = summary.fail === 0
  return {
    ok,
    code: ok ? 0 : 1,
    checkedAt: now,
    summary,
    checks,
  }
}

export interface DoctorRuntimeContext {
  runtimes?: RuntimeProbeResult[]
  profiles?: ProfileInfo[]
  workersConfigError?: string
  mainSessionConfigured?: boolean
  mainSessionModel?: string | null
  mainSessionStatus?: MainSessionStatus
  degradedReasons?: string[]
  hasProviderCredentials?: boolean
}

function loginRemediationForAgent(agent: string): string {
  if (agent === 'claude_code') return 'run `claude auth login` (or set ANTHROPIC_API_KEY)'
  if (agent === 'codex') return 'run `codex login` (or set OPENAI_API_KEY)'
  if (agent === 'pi')
    return 'configure ~/.pi/agent/models.json (or set ANTHROPIC_API_KEY / OPENAI_API_KEY)'
  return `authenticate ${agent}`
}

export function appendDoctorRuntimeChecks(base: DoctorView, ctx: DoctorRuntimeContext): DoctorView {
  const extra: DoctorCheck[] = []

  // 1. workers.yaml / worker profiles check
  if (ctx.workersConfigError) {
    const sanitizedError = sanitizeConfigError(ctx.workersConfigError)
    extra.push({
      id: 'workers_config',
      severity: 'fail',
      summary: `workers.yaml failed to load: ${sanitizedError}`,
      hint: 'Fix workers.yaml or regenerate it with `superagent init --force`.',
      details: { error: sanitizedError },
    })
  } else if (ctx.profiles !== undefined) {
    if (ctx.profiles.length === 0) {
      extra.push({
        id: 'workers_config',
        severity: 'warn',
        summary: 'No worker profiles configured in workers.yaml',
        hint: 'Install claude, codex, or pi and run `superagent setup` to register worker profiles.',
        details: { profileCount: 0 },
      })
    } else {
      const ids = ctx.profiles.map((p) => p.id)
      extra.push({
        id: 'workers_config',
        severity: 'ok',
        summary: `${ctx.profiles.length} worker profile(s) configured (${ids.join(', ')})`,
        details: { profileCount: ctx.profiles.length, profileIds: ids },
      })
    }
  }

  // 2. Local agent CLI runtimes & auth status
  if (ctx.runtimes !== undefined) {
    const available = ctx.runtimes.filter((r) => r.available)
    const unauthenticated = available.filter((r) => r.authStatus === 'unauthenticated')
    if (available.length === 0) {
      extra.push({
        id: 'runtime_clis',
        severity: 'warn',
        summary: 'No local agent CLI found (claude, codex, or pi)',
        hint: 'Install Claude Code (`claude`), Codex (`codex`), or `pi`, then run `superagent setup`.',
        details: {
          runtimes: ctx.runtimes.map((r) => ({
            agent: r.agent,
            bin: r.bin,
            available: r.available,
            ...(r.error ? { error: r.error } : {}),
          })),
        },
      })
    } else if (unauthenticated.length > 0) {
      const labels = available.map(
        (r) => `${r.agent} ${r.version ?? '?'} [${r.authStatus ?? 'unknown'}]`,
      )
      const hints = unauthenticated.map((r) => `${r.agent}: ${loginRemediationForAgent(r.agent)}`)
      extra.push({
        id: 'runtime_clis',
        severity: 'warn',
        summary: `Agent CLI auth required: ${labels.join(', ')}`,
        hint: hints.join('; '),
        details: { runtimes: ctx.runtimes },
      })
    } else {
      const labels = available.map(
        (r) => `${r.agent} ${r.version ?? '?'} [${r.authStatus ?? 'unknown'}]`,
      )
      extra.push({
        id: 'runtime_clis',
        severity: 'ok',
        summary: `Agent CLIs ready: ${labels.join(', ')}`,
        details: { runtimes: ctx.runtimes },
      })
    }
  }

  // 3. main_session credentials check
  if (
    ctx.mainSessionStatus !== undefined ||
    ctx.mainSessionConfigured !== undefined ||
    ctx.hasProviderCredentials !== undefined
  ) {
    if (ctx.mainSessionStatus === 'active' || ctx.mainSessionConfigured) {
      extra.push({
        id: 'main_session_credentials',
        severity: 'ok',
        summary: ctx.mainSessionModel
          ? `Main session configured (${ctx.mainSessionModel})`
          : 'Main session active',
        details: {
          ...(ctx.mainSessionModel ? { model: ctx.mainSessionModel } : {}),
          ...(ctx.mainSessionStatus ? { status: ctx.mainSessionStatus } : {}),
        },
      })
    } else if (ctx.hasProviderCredentials) {
      extra.push({
        id: 'main_session_credentials',
        severity: 'warn',
        summary: 'AI provider credentials detected, but main_session is not configured in hub.yaml',
        hint: 'Run `superagent setup` to activate conversational routing, role sessions, and /plan.',
        details: {
          status: ctx.mainSessionStatus ?? 'degraded',
          ...(ctx.degradedReasons?.length ? { degradedReasons: ctx.degradedReasons } : {}),
        },
      })
    } else {
      extra.push({
        id: 'main_session_credentials',
        severity: 'warn',
        summary:
          'No AI provider credentials configured for main_session (OAuth worker CLIs still run tasks; conversational routing, role sessions, and /plan are unavailable)',
        hint: 'Set ANTHROPIC_API_KEY or OPENAI_API_KEY (or configure ~/.pi/agent/models.json), then run `superagent setup`.',
        details: {
          status: ctx.mainSessionStatus ?? 'degraded',
          ...(ctx.degradedReasons?.length ? { degradedReasons: ctx.degradedReasons } : {}),
        },
      })
    }
  }

  if (extra.length === 0) return base
  const checks = [...base.checks, ...extra]
  const summary = {
    ok: checks.filter((x) => x.severity === 'ok').length,
    warn: checks.filter((x) => x.severity === 'warn').length,
    fail: checks.filter((x) => x.severity === 'fail').length,
  }
  const ok = summary.fail === 0
  return {
    ...base,
    ok,
    code: ok ? 0 : 1,
    summary,
    checks,
  }
}

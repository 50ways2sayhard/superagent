// `doctor`: read-only state-machine invariant and database hygiene checks.
import { existsSync, statSync } from 'node:fs'
import { isAbsolute, relative, resolve } from 'node:path'
import { expandHome } from '../../config/path.ts'
import { DEFAULT_TIMING } from '../../config/defaults.ts'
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

export type DoctorSeverity = 'ok' | 'warn' | 'fail'

export interface DoctorCheck {
  id: string
  severity: DoctorSeverity
  summary: string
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
      details: { effect: effectCounts, outbox: outboxCounts },
    })
  } else if (effectCounts.retrying > 0 || outboxCounts.retrying > 0) {
    checks.push({
      id: 'queues_retrying',
      severity: 'warn',
      summary: `Retrying queue items (effects: ${effectCounts.retrying}, outbox: ${outboxCounts.retrying})`,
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
      if ((st.mode & 0o077) !== 0) {
        warnings.push(`database permissions are ${modeOctal} (recommended 600)`)
      }
      if (walBytes > 64 * 1024 * 1024) {
        warnings.push(`WAL file is large (${Math.round(walBytes / (1024 * 1024))} MiB)`)
      }
      for (const proj of c.projects ?? []) {
        if (proj.kind !== 'local' || !proj.path) continue
        const projRoot = resolve(expandHome(proj.path) ?? proj.path)
        if (isInsideDir(dbResolved, projRoot)) {
          warnings.push(`database file resides inside local project "${proj.name}"`)
        }
      }
      checks.push(
        warnings.length > 0
          ? {
              id: 'db_hygiene',
              severity: 'warn',
              summary: warnings.join('; '),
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

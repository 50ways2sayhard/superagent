// `bundle`: one-shot sanitized diagnostic bundle for sharing with humans or external agents.
import type { InspectCtx } from './index.ts'
import { debugArchive, debugJournal, debugQueues, debugState, debugTicket } from './debug.ts'
import { debugDoctor } from './doctor.ts'
import { status } from './status.ts'
import { metrics } from './usage.ts'

export interface DebugBundleOptions {
  scope?: 'hub' | 'ticket' | 'plan'
  ref?: string
  sinceMs?: number
  format?: 'json' | 'markdown'
}

export async function debugBundle(c: InspectCtx, opts: DebugBundleOptions = {}) {
  const scope = opts.scope ?? (opts.ref ? 'ticket' : 'hub')
  const generatedAt = c.now()
  const doctorView = debugDoctor(c)
  const statusView = status(c)
  const metricsView = metrics(c)
  const queuesView = debugQueues(c, {
    state: 'all',
    limit: 30,
    ...(scope === 'ticket' && opts.ref ? { ticketId: opts.ref } : {}),
  })
  const recentJournal = debugJournal(c, {
    ...(scope === 'ticket' && opts.ref ? { ticketId: opts.ref } : {}),
    ...(typeof opts.sinceMs === 'number' ? { sinceMs: opts.sinceMs } : {}),
    limit: 50,
  })

  const ticketDetail = scope === 'ticket' && opts.ref ? debugTicket(c, opts.ref) : undefined
  let latestStderrTail: { assignmentId: string; content: string; truncated: boolean } | undefined
  if (ticketDetail) {
    const latestWithArchive = ticketDetail.assignments.find((a) => a.hasArchive)
    if (latestWithArchive) {
      const arch = await debugArchive(c, latestWithArchive.id, {
        file: 'stderr.log',
        tailLines: 60,
      })
      if (arch.ok) {
        latestStderrTail = {
          assignmentId: latestWithArchive.id,
          content: arch.content,
          truncated: arch.truncated,
        }
      }
    }
  }

  const plansState = scope === 'plan' ? debugState(c, { section: 'plans', limit: 30 }) : undefined

  const bundle = {
    generatedAt,
    scope,
    ...(opts.ref ? { ref: opts.ref } : {}),
    doctor: doctorView,
    status: statusView,
    metrics: metricsView,
    queues: queuesView,
    recentJournal,
    ...(ticketDetail ? { ticket: ticketDetail } : {}),
    ...(latestStderrTail ? { latestStderrTail } : {}),
    ...(plansState ? { plans: plansState } : {}),
  }

  if (opts.format === 'markdown') {
    return {
      format: 'markdown' as const,
      generatedAt,
      markdown: formatBundleMarkdown(bundle),
    }
  }
  return {
    format: 'json' as const,
    bundle,
  }
}

function formatBundleMarkdown(b: {
  generatedAt: number
  scope: string
  ref?: string
  doctor: ReturnType<typeof debugDoctor>
  status: ReturnType<typeof status>
  queues: ReturnType<typeof debugQueues>
  recentJournal: ReturnType<typeof debugJournal>
  ticket?: ReturnType<typeof debugTicket>
  latestStderrTail?: { assignmentId: string; content: string; truncated: boolean }
}): string {
  const lines: string[] = [
    `# SuperAgent Diagnostic Bundle (${b.scope}${b.ref ? `: ${b.ref}` : ''})`,
    '',
    `- Generated at: ${new Date(b.generatedAt).toISOString()}`,
    `- Doctor: ${b.doctor.ok ? 'OK' : 'FAIL'} (ok=${b.doctor.summary.ok}, warn=${b.doctor.summary.warn}, fail=${b.doctor.summary.fail})`,
    `- Hub status code: ${b.status.code}`,
    `- Effects: pending=${b.queues.counts.effect.pending}, retrying=${b.queues.counts.effect.retrying}, dead=${b.queues.counts.effect.dead}`,
    `- Outbox: pending=${b.queues.counts.outbox.pending}, retrying=${b.queues.counts.outbox.retrying}, dead=${b.queues.counts.outbox.dead}`,
    '',
    '## Doctor Checks',
  ]
  for (const ch of b.doctor.checks) {
    lines.push(`- [${ch.severity.toUpperCase()}] \`${ch.id}\`: ${ch.summary}`)
  }
  if (b.ticket) {
    lines.push('', `## Ticket ${b.ticket.ticket.id}`)
    lines.push(`- Phase: \`${b.ticket.ticket.phase}\``)
    if (b.ticket.ticket.title) lines.push(`- Title: ${b.ticket.ticket.title}`)
    lines.push(`- Assignments: ${b.ticket.assignments.length}`)
    for (const a of b.ticket.assignments.slice(0, 10)) {
      lines.push(
        `  - \`${a.id}\` role=${a.role} status=${a.status} attempt=${a.attempt} accepted=${a.accepted}${a.endedReason ? ` ended=${a.endedReason}` : ''}${a.failure ? ` failure=${a.failure}` : ''}`,
      )
    }
  }
  if (b.latestStderrTail && b.latestStderrTail.content.trim()) {
    lines.push(
      '',
      `## Latest stderr.log (${b.latestStderrTail.assignmentId})`,
      '```text',
      b.latestStderrTail.content.trimEnd(),
      '```',
    )
  }
  lines.push(
    '',
    `## Recent Journal (${b.recentJournal.entries.length} of ${b.recentJournal.total})`,
  )
  for (const e of b.recentJournal.entries.slice(0, 30)) {
    lines.push(
      `- #${e.seq} ${new Date(e.at).toISOString()} \`${e.kind}\`${e.ticketId ? ` ticket=${e.ticketId}` : ''}${e.assignmentId ? ` assignment=${e.assignmentId}` : ''}`,
    )
  }
  return lines.join('\n')
}

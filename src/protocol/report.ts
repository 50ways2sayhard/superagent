// A Report as an agent wrote it is untrusted: the Runner parses it from agent output, and the Hub
// receives it from Nodes it does not control. Both pass it through here, which keeps only
// well-formed fields and bounds their size.
import type { DeliverableKind, Emit, Later, Report, ReportStatus } from './assignment.ts'
import { cleanGitDiffTargets } from './git-diff.ts'

const STATUSES: ReportStatus[] = ['progress', 'waiting', 'ready', 'blocked', 'failed', 'dropped']
const DELIVERABLE_KINDS: DeliverableKind[] = ['document', 'report', 'handoff']
const MAX_DELIVERABLE = 64 * 1024
// Keys and topics end up in thread ids and links, so they stay plain.
const KEY = /^[A-Za-z0-9._-]{1,64}$/

export function cleanReport(raw: unknown): Report | null {
  if (!raw || typeof raw !== 'object') return null
  const r = raw as Record<string, any>
  if (!STATUSES.includes(r.status)) return null
  const d = r.deliverable
  const diffTargets = cleanGitDiffTargets(r.diffTargets)
  return {
    status: r.status,
    ...(r.summary ? { summary: String(r.summary) } : {}),
    ...(r.pr ? { pr: String(r.pr) } : {}),
    ...(r.needsDecision === true ? { needsDecision: true } : {}),
    ...(r.verdict === 'approve' || r.verdict === 'changes' ? { verdict: r.verdict } : {}),
    ...(diffTargets.length > 0 ? { diffTargets } : {}),
    ...(d && typeof d.body === 'string' && d.body.trim()
      ? {
          deliverable: {
            ...(DELIVERABLE_KINDS.includes(d.kind) ? { kind: d.kind as DeliverableKind } : {}),
            ...(d.title ? { title: String(d.title) } : {}),
            body: d.body.slice(0, MAX_DELIVERABLE),
            ...(Array.isArray(d.links) ? { links: d.links.map(String).slice(0, 20) } : {}),
          },
        }
      : {}),
    ...(Array.isArray(r.emit) ? emits(r.emit) : {}),
    ...(r.later ? later(r.later) : {}),
  }
}

function emits(list: any[]): { emit?: Emit[] } {
  const out = list
    .filter(
      (e) =>
        e && KEY.test(String(e.key)) && KEY.test(String(e.topic)) && typeof e.text === 'string',
    )
    .slice(0, 5)
    .map((e) => ({ key: String(e.key), topic: String(e.topic), text: e.text.slice(0, 16 * 1024) }))
  return out.length ? { emit: out } : {}
}

function later(l: any): { later?: Later } {
  if (!KEY.test(String(l.key)) || typeof l.about !== 'string') return {}
  const when =
    typeof l.at === 'string' && !Number.isNaN(Date.parse(l.at))
      ? { at: l.at }
      : Number(l.after_seconds) > 0
        ? { after_seconds: Number(l.after_seconds) }
        : null
  return when ? { later: { key: String(l.key), about: l.about.slice(0, 1000), ...when } } : {}
}

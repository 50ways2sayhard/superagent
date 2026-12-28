// Source-neutral outbound mirroring from PlanSession / Plan lifecycle events into a
// Plan's bound external channel via the normal Outbox (`skipConversation: true`).
import type { Ctx } from '../../engine/context.ts'
import { enqueueReply } from '../../engine/context.ts'
import { getPlanById } from '../../repos/plans.ts'
import { resolvePlanExternalChannel } from '../../store/plan-state.ts'

export function enqueuePlanExternalReply(
  c: Ctx,
  planId: number,
  rawBody: string,
  opts?: { includeHeader?: boolean },
): boolean {
  const body = String(rawBody ?? '').trim()
  if (!body) return false
  const channel = resolvePlanExternalChannel(c, planId)
  if (!channel) return false
  const row = getPlanById(c.db, planId)
  if (!row) return false
  const includeHeader = opts?.includeHeader !== false
  const alreadyMentions = body.includes(`@plan:${row.slug}`)
  const formatted =
    includeHeader && !alreadyMentions ? `[Plan #${row.id} · @plan:${row.slug}]\n${body}` : body
  enqueueReply(c, null, { ...channel, planId: row.id }, formatted, { skipConversation: true })
  return true
}

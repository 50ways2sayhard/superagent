// Placement (§8.4): pick the local Profile to run an Assignment on. Pure — every Profile that
// loses says why, so `superagent why` / `status` can explain an Assignment that never started.
import type { ProfileInfo } from '../../protocol/assignment.ts'
import type { PlacementConfig } from '../../config/defaults.ts'

export interface Requirement {
  capability: string
  dataClass: string
  // The Profile this Ticket last ran on in the same role: its workspace habits and session.
  affinity?: string
  // The run resumes a session, which only the Profile that started it can continue.
  pinned?: string
}

export type RejectReason = 'pinned_elsewhere' | 'class_not_satisfied' | 'provider_not_allowed'

export type Placement =
  | { ok: true; profileId: string }
  | { ok: false; rejected: { profileId: string; reason: RejectReason }[] }

export function place(
  req: Requirement,
  profiles: ProfileInfo[],
  config: PlacementConfig,
): Placement {
  const rejected: { profileId: string; reason: RejectReason }[] = []
  const fits: ProfileInfo[] = []
  for (const p of profiles) {
    const reason = rejectProfile(req, p, config)
    if (reason) rejected.push({ profileId: p.id, reason })
    else fits.push(p)
  }
  if (fits.length === 0) return { ok: false, rejected }
  // Affinity, then declaration order.
  return { ok: true, profileId: (fits.find((p) => p.id === req.affinity) ?? fits[0]).id }
}

function rejectProfile(
  req: Requirement,
  p: ProfileInfo,
  config: PlacementConfig,
): RejectReason | null {
  if (req.pinned && p.id !== req.pinned) return 'pinned_elsewhere'
  if (!satisfies(p, req.capability, config)) return 'class_not_satisfied'
  if (!providerAllowed(p.provider, req.dataClass, config)) return 'provider_not_allowed'
  return null
}

// A Profile's claim to a class only counts if its declared capabilities back it up (§8.3).
export function satisfies(
  p: Pick<ProfileInfo, 'satisfies' | 'capabilities'>,
  cls: string,
  config: PlacementConfig,
): boolean {
  if (!p.satisfies.includes(cls)) return false
  const caps = p.capabilities ?? []
  const { needs = [], forbid = [] } = config.classes[cls] ?? {}
  if (!needs.every((n) => caps.includes(n))) return false
  return !forbid.some((f) => caps.some((c) => c === f || c.startsWith(f + ':')))
}

export function providerAllowed(
  provider: { name: string; kind: string },
  dataClass: string,
  config: PlacementConfig,
): boolean {
  const allowed = config.dataClasses.providers[dataClass] ?? []
  if (allowed.includes('any')) return true
  if (!allowed.includes(provider.kind)) return false
  return provider.kind !== 'approved_saas' || (config.approvedSaas ?? []).includes(provider.name)
}

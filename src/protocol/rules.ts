// Shared `rules.yaml` parser used by both `server/config.ts` and `cli` (`replay --policy`).
export interface ParsedRule {
  id: string
  instruction: string
  match: Record<string, string>
  owner: string
  role?: string
  capability?: string
  tell?: 'always' | 'needed'
  ticket?: 'per_run' | 'long_lived'
  portable?: boolean
  mode: 'off' | 'observe' | 'auto'
}

export function parseRules(raw: unknown, sourceLabel: string, defaultOwner: string): ParsedRule[] {
  if (raw === undefined || raw === null) return []
  if (!Array.isArray(raw)) throw new Error(`${sourceLabel}: rules must be a list`)
  return raw.map((entry) => {
    const r = (entry ?? {}) as Record<string, unknown>
    if (
      !r.id ||
      !r.instruction ||
      !r.match ||
      typeof r.match !== 'object' ||
      Array.isArray(r.match)
    ) {
      throw new Error(`${sourceLabel}: every rule needs id, instruction and match`)
    }
    const id = String(r.id)
    if (r.mode !== undefined && !['off', 'observe', 'auto'].includes(String(r.mode))) {
      throw new Error(`${sourceLabel}: rule ${id}: mode is off, observe or auto`)
    }
    if (r.tell !== undefined && !['always', 'needed'].includes(String(r.tell))) {
      throw new Error(`${sourceLabel}: rule ${id}: tell is always or needed`)
    }
    if (r.ticket !== undefined && !['per_run', 'long_lived'].includes(String(r.ticket))) {
      throw new Error(`${sourceLabel}: rule ${id}: ticket is per_run or long_lived`)
    }
    return {
      id,
      instruction: String(r.instruction),
      match: Object.fromEntries(
        Object.entries(r.match as Record<string, unknown>).map(([k, v]) => [k, String(v)]),
      ),
      owner: typeof r.owner === 'string' && r.owner.trim() ? r.owner : defaultOwner,
      mode: (r.mode ?? 'observe') as ParsedRule['mode'],
      ...(typeof r.role === 'string' && r.role.trim() ? { role: r.role.trim() } : {}),
      ...(typeof r.capability === 'string' && r.capability.trim()
        ? { capability: r.capability.trim() }
        : {}),
      ...(r.tell !== undefined ? { tell: r.tell as ParsedRule['tell'] } : {}),
      ...(r.ticket !== undefined ? { ticket: r.ticket as ParsedRule['ticket'] } : {}),
      ...(r.portable !== undefined ? { portable: !!r.portable } : {}),
    }
  })
}

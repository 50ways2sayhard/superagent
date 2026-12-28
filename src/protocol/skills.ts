// Skill packages on the wire (§9.3). A Skill's version is the hash of its files, so either side
// can verify what it got.
import { createHash } from 'node:crypto'

export interface SkillRef {
  // `pack/skill`
  name: string
  version: string
}

// POST /v1/skills/fetch {name, version} → SkillBundle; 403 if this Node may not see it.
export interface SkillBundle extends SkillRef {
  // Relative path → base64 content. Includes SKILL.md.
  files: Record<string, string>
}

export function skillHash(files: Record<string, string>): string {
  const h = createHash('sha256')
  for (const path of Object.keys(files).sort())
    h.update(path).update('\0').update(files[path]).update('\0')
  return h.digest('hex').slice(0, 16)
}

// --- P8a: 30-day decay frequency scoring & budgeted on-demand skill catalog ---

export const SKILL_USAGE_DECAY_TAU_MS = 30 * 24 * 60 * 60 * 1000
export const DEFAULT_SKILL_CATALOG_BUDGET_CHARS = 2400
export const SKILL_DESC_FULL_MAX_CHARS = 220
export const SKILL_DESC_COMPACT_MAX_CHARS = 80
export const DEFAULT_ON_DEMAND_SKILL_READ_CHARS = 16_000

export interface SkillUsageRecord {
  score: number
  lastUsedAt: number
  totalUses: number
}

export function decayedSkillScore(
  record: SkillUsageRecord | undefined,
  now: number,
  tauMs: number = SKILL_USAGE_DECAY_TAU_MS,
): number {
  if (!record || !Number.isFinite(record.score) || record.score <= 0) return 0
  if (!Number.isFinite(record.lastUsedAt) || !Number.isFinite(tauMs) || tauMs <= 0) return 0
  const elapsed = Math.max(0, now - record.lastUsedAt)
  return record.score * Math.exp(-elapsed / tauMs)
}

export function nextSkillUsageRecord(
  prev: SkillUsageRecord | undefined,
  now: number,
  weight = 1,
  tauMs: number = SKILL_USAGE_DECAY_TAU_MS,
): SkillUsageRecord {
  const decayed = decayedSkillScore(prev, now, tauMs)
  const safeWeight = Number.isFinite(weight) ? Math.max(0, weight) : 0
  const prevUses =
    prev && Number.isFinite(prev.totalUses) && prev.totalUses > 0 ? Math.floor(prev.totalUses) : 0
  return {
    score: decayed + safeWeight,
    lastUsedAt: now,
    totalUses: prevUses + 1,
  }
}

export interface SkillCatalogEntryInput {
  name: string
  description?: string
  files?: string[]
  usageScore?: number
}

export type SkillCatalogEntryTier = 'full' | 'compact' | 'index'

export interface BudgetedSkillCatalogItem {
  name: string
  tier: SkillCatalogEntryTier
  line: string
  usageScore: number
}

export interface BudgetedSkillCatalogResult {
  text: string
  items: BudgetedSkillCatalogItem[]
  totalChars: number
  truncatedCount: number
}

const CATALOG_HEADER =
  'On-demand skills (call read_skills({ name, path? }) to load SKILL.md or supporting files before applying):'

function singleLine(raw: string): string {
  return raw.replace(/\s+/g, ' ').trim()
}

function clipText(text: string, maxChars: number): string {
  if (maxChars <= 0) return ''
  if (text.length <= maxChars) return text
  if (maxChars <= 1) return '…'.slice(0, maxChars)
  return `${text.slice(0, maxChars - 1).trimEnd()}…`
}

function formatExtraFilesHint(files: readonly string[] | undefined): string {
  if (!files?.length) return ''
  const extras = files.filter((f) => f && f !== 'SKILL.md')
  if (extras.length === 0) return ''
  if (extras.length <= 2) {
    const joined = extras.join(', ')
    if (joined.length <= 40) return ` [files: ${joined}]`
  }
  return ` [+${extras.length} files]`
}

export function buildBudgetedSkillCatalog(
  entries: readonly SkillCatalogEntryInput[],
  opts?: {
    budgetChars?: number
    fullDescMaxChars?: number
    compactDescMaxChars?: number
  },
): BudgetedSkillCatalogResult {
  const budgetChars = Math.max(
    0,
    Math.floor(opts?.budgetChars ?? DEFAULT_SKILL_CATALOG_BUDGET_CHARS),
  )
  const fullDescMaxChars = Math.max(
    16,
    Math.floor(opts?.fullDescMaxChars ?? SKILL_DESC_FULL_MAX_CHARS),
  )
  const compactDescMaxChars = Math.max(
    12,
    Math.floor(opts?.compactDescMaxChars ?? SKILL_DESC_COMPACT_MAX_CHARS),
  )

  const seen = new Set<string>()
  const normalized: Array<{
    name: string
    desc: string
    extraFilesHint: string
    usageScore: number
    origIndex: number
  }> = []
  for (let i = 0; i < entries.length; i++) {
    const raw = entries[i]
    const name = raw.name.trim()
    if (!name || seen.has(name)) continue
    seen.add(name)
    const usageScore =
      typeof raw.usageScore === 'number' && Number.isFinite(raw.usageScore) && raw.usageScore > 0
        ? raw.usageScore
        : 0
    normalized.push({
      name,
      desc: raw.description ? singleLine(raw.description) : '',
      extraFilesHint: formatExtraFilesHint(raw.files),
      usageScore,
      origIndex: i,
    })
  }

  if (normalized.length === 0) {
    return { text: '', items: [], totalChars: 0, truncatedCount: 0 }
  }

  normalized.sort((a, b) => b.usageScore - a.usageScore || a.origIndex - b.origIndex)

  const tiers = normalized.map((e) => {
    const index = `- ${e.name}`
    const compact = e.desc ? `- ${e.name}: ${clipText(e.desc, compactDescMaxChars)}` : index
    const full = e.desc
      ? `- ${e.name}: ${clipText(e.desc, fullDescMaxChars)}${e.extraFilesHint}`
      : `${index}${e.extraFilesHint}`
    return { entry: e, index, compact, full }
  })

  // Fit minimum `index` footprint first, reserving footer space only if truncation occurs.
  const lineCost = (line: string) => line.length + 1 // leading '\n'
  const footerFor = (count: number) =>
    `... (+${count} more bound skills; call read_skills() to list all)`

  let usedChars = CATALOG_HEADER.length
  let fitCount = 0
  const sumIndex = tiers.reduce((acc, t) => acc + lineCost(t.index), 0)
  if (CATALOG_HEADER.length + sumIndex <= budgetChars) {
    fitCount = tiers.length
    usedChars = CATALOG_HEADER.length + sumIndex
  } else {
    for (let i = 0; i < tiers.length; i++) {
      const remainingAfter = tiers.length - (i + 1)
      const footerCost = remainingAfter > 0 ? lineCost(footerFor(remainingAfter)) : 0
      const nextCost = usedChars + lineCost(tiers[i].index)
      if (nextCost + footerCost <= budgetChars) {
        usedChars = nextCost
        fitCount = i + 1
      } else {
        break
      }
    }
  }

  const truncatedCount = tiers.length - fitCount
  const footerLine = truncatedCount > 0 ? footerFor(truncatedCount) : undefined
  const reservedFooter = footerLine ? lineCost(footerLine) : 0
  let surplus = Math.max(0, budgetChars - usedChars - reservedFooter)

  const chosen: BudgetedSkillCatalogItem[] = []
  for (let i = 0; i < fitCount; i++) {
    const t = tiers[i]
    let tier: SkillCatalogEntryTier = 'index'
    let line = t.index
    const fullDelta = t.full.length - t.index.length
    const compactDelta = t.compact.length - t.index.length
    if (fullDelta > 0 && fullDelta <= surplus) {
      tier = 'full'
      line = t.full
      surplus -= fullDelta
    } else if (compactDelta > 0 && compactDelta <= surplus) {
      tier = 'compact'
      line = t.compact
      surplus -= compactDelta
    } else if (fullDelta === 0 && t.full === t.index) {
      tier = 'index'
    }
    chosen.push({
      name: t.entry.name,
      tier,
      line,
      usageScore: t.entry.usageScore,
    })
  }

  const lines = [CATALOG_HEADER, ...chosen.map((c) => c.line)]
  if (footerLine) lines.push(footerLine)
  const text = lines.join('\n')
  return {
    text,
    items: chosen,
    totalChars: text.length,
    truncatedCount,
  }
}

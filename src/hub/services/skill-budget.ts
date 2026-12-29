// Skill usage frequency tracker (30-day exponential decay) and on-demand reader.
// Stores lightweight records in `hub_state` under `skill_usage:<name>` (zero raw SQL).
import type { LocalSkillSummary, SkillFileContent } from '../../protocol/assignment.ts'
import {
  DEFAULT_ON_DEMAND_SKILL_READ_CHARS,
  decayedSkillScore,
  nextSkillUsageRecord,
  type SkillCatalogEntryInput,
  type SkillUsageRecord,
} from '../../protocol/skills.ts'
import { truncateHeadTail } from '../../protocol/text.ts'
import { getStateJson, listStateByPrefix, setStateJson } from '../repos/kv.ts'
import type { Db } from '../store/db.ts'

export const SKILL_USAGE_KEY_PREFIX = 'skill_usage:'

const MIN_ON_DEMAND_LIMIT = 200
const MAX_ON_DEMAND_LIMIT = 64_000
const MIN_REPORTED_SCORE = 1e-6

function usageKey(skillName: string): string {
  return `${SKILL_USAGE_KEY_PREFIX}${skillName.trim()}`
}

export function recordSkillUsage(
  db: Db,
  skillName: string,
  now: number,
  weight = 1,
): SkillUsageRecord {
  const key = usageKey(skillName)
  const prev = getStateJson<SkillUsageRecord>(db, key)
  const next = nextSkillUsageRecord(prev, now, weight)
  setStateJson(db, key, next)
  return next
}

export function getSkillUsageScore(db: Db, skillName: string, now: number): number {
  const rec = getStateJson<SkillUsageRecord>(db, usageKey(skillName))
  return decayedSkillScore(rec, now)
}

export function listSkillUsageScores(db: Db, now: number): Map<string, number> {
  const out = new Map<string, number>()
  for (const row of listStateByPrefix(db, SKILL_USAGE_KEY_PREFIX)) {
    const name = row.key.slice(SKILL_USAGE_KEY_PREFIX.length)
    if (!name) continue
    try {
      const rec = JSON.parse(row.value) as SkillUsageRecord
      const score = decayedSkillScore(rec, now)
      if (score >= MIN_REPORTED_SCORE) out.set(name, score)
    } catch {
      // Ignore corrupt legacy rows.
    }
  }
  return out
}

export function buildRoleSkillCatalogInputs(
  db: Db,
  now: number,
  skillNames: readonly string[],
  discovered: readonly LocalSkillSummary[],
): SkillCatalogEntryInput[] {
  const byName = new Map<string, LocalSkillSummary>()
  for (const s of discovered) byName.set(s.name, s)
  const scores = listSkillUsageScores(db, now)
  const out: SkillCatalogEntryInput[] = []
  for (const raw of skillNames) {
    const name = raw.trim()
    if (!name) continue
    const summary = byName.get(name)
    const usageScore = scores.get(name)
    out.push({
      name,
      ...(summary?.description ? { description: summary.description } : {}),
      ...(summary?.files?.length ? { files: summary.files } : {}),
      ...(usageScore !== undefined ? { usageScore } : {}),
    })
  }
  return out
}

export type OnDemandSkillReadResult =
  | {
      skill: {
        name: string
        path: string
        description?: string
        files: string[]
        totalChars: number
        offset: number
        returnedChars: number
        truncated: boolean
        nextOffset?: number
        content: string
      }
    }
  | { error: string; availableFiles?: string[] }

export async function readSkillContentOnDemand(opts: {
  db: Db
  now: number
  readSkillFile: (name: string, relPath: string) => Promise<SkillFileContent | null>
  listSkills: () => LocalSkillSummary[]
  getSkillSummary?: (name: string) => LocalSkillSummary | undefined
  name: string
  path?: string
  offset?: number
  limit?: number
  recordUsage?: boolean
}): Promise<OnDemandSkillReadResult> {
  const name = opts.name.trim()
  if (!name) return { error: 'skill name is required' }
  const relPath = opts.path?.trim() || 'SKILL.md'
  const file = await opts.readSkillFile(name, relPath)
  const summary = opts.getSkillSummary
    ? opts.getSkillSummary(name)
    : opts.listSkills().find((s) => s.name === name)
  if (!file) {
    if (summary) {
      return {
        error: `skill "${name}" has no file "${relPath}"`,
        availableFiles: summary.files,
      }
    }
    return { error: `unknown skill "${name}"` }
  }

  if (opts.recordUsage !== false) {
    recordSkillUsage(opts.db, name, opts.now)
  }

  const rawLimit =
    typeof opts.limit === 'number' && Number.isFinite(opts.limit)
      ? Math.floor(opts.limit)
      : DEFAULT_ON_DEMAND_SKILL_READ_CHARS
  const limit = Math.min(MAX_ON_DEMAND_LIMIT, Math.max(MIN_ON_DEMAND_LIMIT, rawLimit))
  const offset =
    typeof opts.offset === 'number' && Number.isFinite(opts.offset) && opts.offset > 0
      ? Math.floor(opts.offset)
      : 0

  const totalChars = file.content.length
  let content: string
  let truncated = false
  let nextOffset: number | undefined

  if (offset > 0) {
    const end = Math.min(totalChars, offset + limit)
    content = file.content.slice(offset, end)
    if (end < totalChars) {
      truncated = true
      nextOffset = end
    }
  } else if (totalChars > limit) {
    const resumeOffset = Math.min(totalChars, Math.max(1, Math.floor(limit * 0.55)))
    const res = truncateHeadTail(file.content, {
      maxChars: limit,
      pointer: `read_skills({ name: "${name}", path: "${file.path}", offset: ${resumeOffset} })`,
    })
    content = res.text
    truncated = res.truncated
    nextOffset = resumeOffset
  } else {
    content = file.content
  }

  return {
    skill: {
      name: file.name,
      path: file.path,
      ...(summary?.description ? { description: summary.description } : {}),
      files: summary?.files ?? [file.path],
      totalChars,
      offset,
      returnedChars: content.length,
      truncated,
      ...(nextOffset !== undefined ? { nextOffset } : {}),
      content,
    },
  }
}

// Explicit `@role` and `@file` mention parsing shared by Eval, Main Session, and Client APIs.
import type { RoleConfig } from '../../config/defaults.ts'

// Characters before `@` that belong to emails/identifiers (e.g. alice@example.com).
export const PRE_AT_WORD = /[A-Za-z0-9._-]/
// Punctuation/whitespace delimiters allowed right after a mention token.
export const POST_MENTION_BOUNDARY = /^[\s,.;:!?，。；：！？、()（）[\]【】<>《》"'`~|/]/

export function isMentionStart(text: string, index: number): boolean {
  return text[index] === '@' && (index === 0 || !PRE_AT_WORD.test(text[index - 1]))
}

export function isMentionBoundary(name: string, after: string): boolean {
  if (after.length === 0) return true
  if (/[A-Za-z0-9._-]$/.test(name)) return !/^[A-Za-z0-9._-]/.test(after)
  return POST_MENTION_BOUNDARY.test(after) || /^[的里中上下内]/.test(after)
}

// Consumes `@file:"..."`, `@file:'...'`, `@file:<path>`, `@./<path>`, `@~/<path>`, `@/<path>`
// starting at `@`, returning { path, endIndex } or null if `atIndex` is not a file token.
function readFileMentionAt(
  text: string,
  atIndex: number,
): { path: string; endIndex: number } | null {
  const rest = text.slice(atIndex + 1)
  const restLower = rest.toLowerCase()
  if (restLower.startsWith('file:')) {
    const afterColon = atIndex + 6
    const quote = text[afterColon]
    if (quote === '"' || quote === "'") {
      const closeIdx = text.indexOf(quote, afterColon + 1)
      if (closeIdx >= 0) {
        return { path: text.slice(afterColon + 1, closeIdx).trim(), endIndex: closeIdx + 1 }
      }
      return { path: text.slice(afterColon + 1).trim(), endIndex: text.length }
    }
    let end = afterColon
    while (end < text.length && !/\s/.test(text[end])) end++
    const raw = stripTrailingSentencePunctuation(text.slice(afterColon, end))
    return { path: raw, endIndex: end }
  }
  if (rest.startsWith('./') || rest.startsWith('~/') || rest.startsWith('/')) {
    let end = atIndex + 1
    while (end < text.length && !/\s/.test(text[end])) end++
    const raw = stripTrailingSentencePunctuation(text.slice(atIndex + 1, end))
    return { path: raw, endIndex: end }
  }
  return null
}

function stripTrailingSentencePunctuation(raw: string): string {
  return raw.replace(/[,;:!?，。；：！？)）】》]+$/u, '').trim()
}

export function consumeFileTokenEnd(text: string, atIndex: number): number | null {
  return readFileMentionAt(text, atIndex)?.endIndex ?? null
}

export function consumeRoleTokenEnd(text: string, atIndex: number): number | null {
  const rest = text.slice(atIndex + 1)
  if (!rest.toLowerCase().startsWith('role:')) return null
  let end = atIndex + 6
  const quote = text[end]
  if (quote === '"' || quote === "'") {
    const closeIdx = text.indexOf(quote, end + 1)
    return closeIdx >= 0 ? closeIdx + 1 : text.length
  }
  while (end < text.length && !/\s/.test(text[end])) end++
  return end
}

export function consumePlanTokenEnd(text: string, atIndex: number): number | null {
  const rest = text.slice(atIndex + 1)
  if (!rest.toLowerCase().startsWith('plan:')) return null
  let end = atIndex + 6
  const quote = text[end]
  if (quote === '"' || quote === "'") {
    const closeIdx = text.indexOf(quote, end + 1)
    return closeIdx >= 0 ? closeIdx + 1 : text.length
  }
  while (end < text.length && !/\s/.test(text[end])) end++
  return end
}

export type SlashCommandName = 'plan' | 'branch'

export function parseSlashCommand(
  text: string,
): { command: SlashCommandName; body: string } | null {
  const m = /^\s*\/(plan|branch)(?:\s+([\s\S]*)|\s*)$/i.exec(text ?? '')
  if (!m) return null
  return { command: m[1].toLowerCase() as SlashCommandName, body: (m[2] ?? '').trim() }
}

// Structured appendix delimiter emitted by GUI client-side SKILL.md expansion.
const SKILL_APPENDIX_RE = /\r?\n\r?\n---\r?\n\[Skill: [^\r\n]+\](?:\r?\n|$)/

// Strip appended client-expanded SKILL.md instructions (`\n\n---\n[Skill: <name>]\n...`)
// before scanning for explicit user mentions, file attachments, or ticket titles/shortNames,
// so example `@file`, `@project`, `@role`, or `@plan:` tokens inside SKILL.md never attach
// files or hijack Hub routing.
export function stripSkillAppendix(text: string): string {
  if (!text) return ''
  const match = SKILL_APPENDIX_RE.exec(text)
  return match ? text.slice(0, match.index) : text
}

// Extract plans explicitly referenced via `@plan:<slug>` or `@plan:"<slug>"` in order of appearance.
export function extractPlanMentions<T extends { slug: string }>(text: string, plans: T[]): T[] {
  const scan = stripSkillAppendix(text)
  if (!scan || !plans.length) return []
  const bySlug = new Map<string, T>()
  for (const p of plans) bySlug.set(p.slug.toLowerCase(), p)
  const out: T[] = []
  const seen = new Set<string>()
  for (let i = 0; i < scan.length; i++) {
    if (!isMentionStart(scan, i)) continue
    const fileEnd = consumeFileTokenEnd(scan, i)
    if (fileEnd !== null) {
      i = Math.max(i, fileEnd - 1)
      continue
    }
    const rest = scan.slice(i + 1)
    if (!rest.toLowerCase().startsWith('plan:')) continue
    const afterColon = i + 6
    let rawSlug = ''
    let end = afterColon
    const quote = scan[afterColon]
    if (quote === '"' || quote === "'") {
      const closeIdx = scan.indexOf(quote, afterColon + 1)
      if (closeIdx >= 0) {
        rawSlug = scan.slice(afterColon + 1, closeIdx).trim()
        end = closeIdx + 1
      } else {
        rawSlug = scan.slice(afterColon + 1).trim()
        end = scan.length
      }
    } else {
      while (end < scan.length && !/\s/.test(scan[end])) end++
      rawSlug = stripTrailingSentencePunctuation(scan.slice(afterColon, end))
    }
    const hit = bySlug.get(rawSlug.toLowerCase())
    if (hit && !seen.has(hit.slug.toLowerCase())) {
      seen.add(hit.slug.toLowerCase())
      out.push(hit)
    }
    i = Math.max(i, end - 1)
  }
  return out
}

// Extract roles explicitly targeted via `@role:<name>` or `@<name>` in order of appearance.
// Longest names win first; skips `@file:...` and `@plan:...` tokens so they never trigger role mentions.
export function extractRoleMentions(text: string, roles: RoleConfig[]): RoleConfig[] {
  const scan = stripSkillAppendix(text)
  if (!scan || !roles.length) return []
  const ordered = [...roles].sort((a, b) => b.name.length - a.name.length)
  const matches: { index: number; role: RoleConfig }[] = []
  const seen = new Set<string>()

  for (let i = 0; i < scan.length; i++) {
    if (!isMentionStart(scan, i)) continue
    const skipEnd = consumeFileTokenEnd(scan, i) ?? consumePlanTokenEnd(scan, i)
    if (skipEnd !== null) {
      i = Math.max(i, skipEnd - 1)
      continue
    }
    const rest = scan.slice(i + 1)
    const restLower = rest.toLowerCase()
    const explicitPrefix = restLower.startsWith('role:')
    const candidate = explicitPrefix ? rest.slice(5) : rest
    const candidateLower = candidate.toLowerCase()
    const hit =
      ordered.find(
        (r) =>
          candidate.startsWith(r.name) && isMentionBoundary(r.name, candidate.slice(r.name.length)),
      ) ??
      ordered.find(
        (r) =>
          candidateLower.startsWith(r.name.toLowerCase()) &&
          isMentionBoundary(r.name, candidate.slice(r.name.length)),
      )
    if (hit) {
      if (!seen.has(hit.name)) {
        seen.add(hit.name)
        matches.push({ index: i, role: hit })
      }
      i += (explicitPrefix ? 5 : 0) + hit.name.length
    }
  }
  return matches.sort((a, b) => a.index - b.index).map((m) => m.role)
}

// Extract unique file paths attached via `@file:<path>`, `@file:"<path>"`, `@./<path>`, `@~/<path>`, or `@/<path>`.
export function extractFileMentions(text: string): string[] {
  const scan = stripSkillAppendix(text)
  if (!scan) return []
  const out: string[] = []
  const seen = new Set<string>()

  for (let i = 0; i < scan.length; i++) {
    if (!isMentionStart(scan, i)) continue
    const token = readFileMentionAt(scan, i)
    if (!token) continue
    if (token.path && !seen.has(token.path)) {
      seen.add(token.path)
      out.push(token.path)
    }
    i = Math.max(i, token.endIndex - 1)
  }
  return out
}

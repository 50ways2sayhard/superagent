// Pure multi-repo Git Diff target contracts and validators shared across
// protocol, hub, adapters, API, and CLI. Zero internal imports; erasableSyntaxOnly compliant.

export const GIT_DIFF_SCOPES = ['working', 'base', 'compare'] as const
export type GitDiffScope = (typeof GIT_DIFF_SCOPES)[number]

export const GIT_COMPARE_MODES = ['three-dot', 'two-dot'] as const
export type GitCompareMode = (typeof GIT_COMPARE_MODES)[number]

export const MAX_DIFF_TARGETS = 20

/**
 * Git `-c` config overrides that disable repository-local command execution
 * vectors (`core.fsmonitor`, `core.hooksPath`, `protocol.ext.allow`).
 */
export const SAFE_GIT_CONFIG_ARGS = [
  '-c',
  'core.fsmonitor=false',
  '-c',
  'core.hooksPath=/dev/null',
  '-c',
  'protocol.ext.allow=never',
] as const

/**
 * Git `-c` config overrides for user-initiated hook-aware commands (`commit`,
 * `push`) that preserve repository hooks while still disabling `core.fsmonitor`
 * and `protocol.ext.allow`.
 */
export const SAFE_GIT_HOOK_PRESERVING_ARGS = [
  '-c',
  'core.fsmonitor=false',
  '-c',
  'protocol.ext.allow=never',
] as const

const MAX_REPO_PATH_LEN = 1024
const MAX_REF_LEN = 256
const MAX_LABEL_LEN = 120
const MAX_KEY_LEN = 64
const MAX_NOTE_LEN = 500
const MAX_URL_LEN = 1024

export interface GitDiffTarget {
  key?: string
  label?: string
  repoPath: string
  scope?: GitDiffScope
  sourceRef?: string
  targetRef?: string
  compareMode?: GitCompareMode
  commitSha?: string
  prUrl?: string
  note?: string
}

export function isValidGitDiffScope(v: unknown): v is GitDiffScope {
  return typeof v === 'string' && (GIT_DIFF_SCOPES as readonly string[]).includes(v)
}

export function isValidGitCompareMode(v: unknown): v is GitCompareMode {
  return typeof v === 'string' && (GIT_COMPARE_MODES as readonly string[]).includes(v)
}

export function isValidGitRefName(ref: string): boolean {
  const trimmed = ref.trim()
  if (!trimmed || trimmed.length > MAX_REF_LEN || trimmed.startsWith('-')) return false
  // eslint-disable-next-line no-control-regex
  if (/[\0-\x1f\x7f\s~^:?*[\]\\]/.test(trimmed)) return false
  if (trimmed.includes('..') || trimmed.includes('@{')) return false
  return true
}

function cleanHttpUrl(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined
  const trimmed = raw.trim()
  if (!trimmed || trimmed.length > MAX_URL_LEN) return undefined
  if (!/^https?:\/\/\S+$/i.test(trimmed)) return undefined
  return trimmed
}

function cleanBoundedText(raw: unknown, maxLen: number): string | undefined {
  if (typeof raw !== 'string') return undefined
  const trimmed = raw.trim()
  if (!trimmed) return undefined
  return trimmed.slice(0, maxLen)
}

export function diffTargetDedupeKey(t: GitDiffTarget): string {
  const repo = t.repoPath.trim().replace(/\/+$/, '')
  const scope: GitDiffScope =
    t.scope ?? (t.sourceRef?.trim() || t.targetRef?.trim() ? 'compare' : 'working')
  const source = t.sourceRef?.trim() ?? ''
  const target = t.targetRef?.trim() ?? ''
  const mode: GitCompareMode | '' =
    scope === 'compare' ? (t.compareMode === 'two-dot' ? 'two-dot' : 'three-dot') : ''
  const commit = t.commitSha?.trim() ?? ''
  return commit
    ? `${repo}\0${scope}\0${source}\0${target}\0${mode}\0${commit}`
    : `${repo}\0${scope}\0${source}\0${target}\0${mode}`
}

export function cleanGitDiffTarget(raw: unknown): GitDiffTarget | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null
  const r = raw as Record<string, unknown>
  const repoPath = typeof r.repoPath === 'string' ? r.repoPath.trim() : ''
  if (!repoPath || repoPath.length > MAX_REPO_PATH_LEN || /[\0\r\n]/.test(repoPath)) {
    return null
  }

  let sourceRef: string | undefined
  if (typeof r.sourceRef === 'string' && r.sourceRef.trim()) {
    const trimmed = r.sourceRef.trim()
    if (!isValidGitRefName(trimmed)) return null
    sourceRef = trimmed
  }

  let targetRef: string | undefined
  if (typeof r.targetRef === 'string' && r.targetRef.trim()) {
    const trimmed = r.targetRef.trim()
    if (!isValidGitRefName(trimmed)) return null
    targetRef = trimmed
  }

  let commitSha: string | undefined
  if (typeof r.commitSha === 'string' && r.commitSha.trim()) {
    const trimmed = r.commitSha.trim()
    if (!isValidGitRefName(trimmed)) return null
    commitSha = trimmed
  }

  let scope: GitDiffScope
  if (r.scope !== undefined && r.scope !== null && r.scope !== '') {
    if (!isValidGitDiffScope(r.scope)) return null
    scope = r.scope
  } else {
    scope = sourceRef || targetRef ? 'compare' : 'working'
  }

  let compareMode: GitCompareMode | undefined
  if (scope === 'compare') {
    if (r.compareMode !== undefined && r.compareMode !== null && r.compareMode !== '') {
      if (!isValidGitCompareMode(r.compareMode)) return null
      compareMode = r.compareMode
    } else {
      compareMode = 'three-dot'
    }
  }

  const key = cleanBoundedText(r.key, MAX_KEY_LEN)
  const label = cleanBoundedText(r.label, MAX_LABEL_LEN)
  const prUrl = cleanHttpUrl(r.prUrl)
  const note = cleanBoundedText(r.note, MAX_NOTE_LEN)

  return {
    ...(key ? { key } : {}),
    ...(label ? { label } : {}),
    repoPath,
    scope,
    ...(sourceRef ? { sourceRef } : {}),
    ...(targetRef ? { targetRef } : {}),
    ...(compareMode ? { compareMode } : {}),
    ...(commitSha ? { commitSha } : {}),
    ...(prUrl ? { prUrl } : {}),
    ...(note ? { note } : {}),
  }
}

export function cleanGitDiffTargets(raw: unknown, max = MAX_DIFF_TARGETS): GitDiffTarget[] {
  if (!Array.isArray(raw)) return []
  const out: GitDiffTarget[] = []
  const seen = new Set<string>()
  for (const item of raw) {
    if (out.length >= max) break
    const cleaned = cleanGitDiffTarget(item)
    if (!cleaned) continue
    const dedupe = diffTargetDedupeKey(cleaned)
    if (seen.has(dedupe)) continue
    seen.add(dedupe)
    out.push(cleaned)
  }
  return out
}

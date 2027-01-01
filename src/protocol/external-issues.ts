// Pure external issue contracts and ref/binding normalization helpers shared by Hub, API, and CLI.

export type ExternalIssueProvider = 'github' | 'linear'

export interface ExternalIssueRef {
  provider: ExternalIssueProvider
  identifier: string
  url: string
  title?: string
}

export interface ExternalIssueLinkedTicket {
  ticketId: string
  shortName: string
  phase: string
  title?: string
}

export interface ExternalIssueItem {
  provider: ExternalIssueProvider
  identifier: string
  title: string
  body: string
  url: string
  state: string
  labels: string[]
  priority?: string
  teamKey?: string
  teamName?: string
  repo?: string
  author?: string
  assignee?: string
  updatedAt?: string
  linkedTickets?: ExternalIssueLinkedTicket[]
}

export interface ExternalIssueProviderStatus {
  provider: ExternalIssueProvider
  available: boolean
  authenticated: boolean
  notice?: string
}

export interface ExternalIssueListResult {
  issues: ExternalIssueItem[]
  providers: ExternalIssueProviderStatus[]
  cachedAt: number
  fromCache: boolean
}

const GITHUB_REPO_RE = /^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/
const LINEAR_TEAM_KEY_RE = /^[A-Za-z][A-Za-z0-9_-]{0,23}$/
const LINEAR_ID_RE = /^([A-Za-z][A-Za-z0-9_-]{0,23})-(\d+)$/
const GITHUB_FULL_REF_RE = /^([A-Za-z0-9._-]+\/[A-Za-z0-9._-]+)#(\d+)$/
const GITHUB_SHORT_REF_RE = /^#?(\d+)$/
const GITHUB_ISSUE_URL_RE =
  /^https:\/\/github\.com\/([A-Za-z0-9._-]+\/[A-Za-z0-9._-]+)\/issues\/(\d+)(?:[/?#].*)?$/i
const LINEAR_ISSUE_URL_RE =
  /^https:\/\/linear\.app\/[^/\s]+\/issue\/([A-Za-z][A-Za-z0-9_-]{0,23}-\d+)(?:[/?#].*)?$/i

export function isValidExternalIssueUrl(provider: ExternalIssueProvider, rawUrl: string): boolean {
  const trimmed = rawUrl.trim()
  if (!trimmed) return false
  let parsed: URL
  try {
    parsed = new URL(trimmed)
  } catch {
    return false
  }
  if (parsed.protocol !== 'https:') return false
  if (parsed.username || parsed.password) return false
  const host = parsed.hostname.toLowerCase()
  if (provider === 'github') return host === 'github.com'
  if (provider === 'linear') return host === 'linear.app'
  return false
}

export function normalizeGithubRepoSlug(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined
  const trimmed = raw
    .trim()
    .replace(/^https?:\/\/github\.com\//i, '')
    .replace(/^git@github\.com:/i, '')
    .replace(/\.git$/i, '')
    .replace(/\/+$/, '')
  if (!trimmed) return undefined
  if (trimmed.startsWith('-') || !GITHUB_REPO_RE.test(trimmed)) return undefined
  return trimmed
}

export function normalizeLinearTeamKey(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined
  const trimmed = raw.trim().toUpperCase()
  if (!trimmed) return undefined
  if (trimmed.startsWith('-') || !LINEAR_TEAM_KEY_RE.test(trimmed)) return undefined
  return trimmed
}

export function parseExternalIssueRef(raw: unknown): ExternalIssueRef | undefined {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return undefined
  const obj = raw as Record<string, unknown>
  const providerRaw = typeof obj.provider === 'string' ? obj.provider.trim().toLowerCase() : ''
  if (providerRaw !== 'github' && providerRaw !== 'linear') return undefined
  const identifier = typeof obj.identifier === 'string' ? obj.identifier.trim() : ''
  const url = typeof obj.url === 'string' ? obj.url.trim() : ''
  if (!identifier || !url) return undefined
  if (!isValidExternalIssueUrl(providerRaw, url)) return undefined
  const title =
    typeof obj.title === 'string' && obj.title.trim() ? obj.title.trim().slice(0, 300) : undefined
  return {
    provider: providerRaw,
    identifier: providerRaw === 'linear' ? identifier.toUpperCase() : identifier,
    url,
    ...(title ? { title } : {}),
  }
}

export type ParsedIssueQueryRef =
  | { provider: 'github'; repo?: string; number: number }
  | { provider: 'linear'; identifier: string; teamKey: string }

export function parseIssueReferenceString(
  raw: string,
  hintedProvider?: ExternalIssueProvider,
): ParsedIssueQueryRef | undefined {
  const trimmed = raw.trim()
  if (!trimmed || trimmed.startsWith('-')) return undefined

  const ghUrl = GITHUB_ISSUE_URL_RE.exec(trimmed)
  if (ghUrl) {
    const num = Number(ghUrl[2])
    if (Number.isSafeInteger(num) && num > 0) {
      return { provider: 'github', repo: ghUrl[1], number: num }
    }
  }

  const linearUrl = LINEAR_ISSUE_URL_RE.exec(trimmed)
  if (linearUrl) {
    const identifier = linearUrl[1].toUpperCase()
    const teamKey = identifier.slice(0, identifier.lastIndexOf('-'))
    return { provider: 'linear', identifier, teamKey }
  }

  const ghFull = GITHUB_FULL_REF_RE.exec(trimmed)
  if (ghFull && (!hintedProvider || hintedProvider === 'github')) {
    const num = Number(ghFull[2])
    if (Number.isSafeInteger(num) && num > 0) {
      return { provider: 'github', repo: ghFull[1], number: num }
    }
  }

  const linearMatch = LINEAR_ID_RE.exec(trimmed)
  if (linearMatch && (!hintedProvider || hintedProvider === 'linear')) {
    const teamKey = linearMatch[1].toUpperCase()
    return { provider: 'linear', identifier: `${teamKey}-${linearMatch[2]}`, teamKey }
  }

  const ghShort = GITHUB_SHORT_REF_RE.exec(trimmed)
  if (ghShort && (!hintedProvider || hintedProvider === 'github')) {
    const num = Number(ghShort[1])
    if (Number.isSafeInteger(num) && num > 0) {
      return { provider: 'github', number: num }
    }
  }

  return undefined
}

export function externalIssueMatchKey(
  ref: Pick<ExternalIssueRef, 'provider' | 'identifier'>,
): string {
  return `${ref.provider}:${ref.identifier.trim().toLowerCase()}`
}

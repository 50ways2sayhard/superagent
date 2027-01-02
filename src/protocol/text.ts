// Pure text truncation helpers shared across Hub and Adapters (no runtime dependencies).

export interface HeadTailTruncateOptions {
  maxChars: number
  headRatio?: number
  pointer?: string
  singleLine?: boolean
}

export interface HeadTailTruncateResult {
  text: string
  truncated: boolean
  omittedChars: number
}

function isHighSurrogate(code: number): boolean {
  return code >= 0xd800 && code <= 0xdbff
}

function isLowSurrogate(code: number): boolean {
  return code >= 0xdc00 && code <= 0xdfff
}

function safeSliceHead(raw: string, len: number): string {
  if (len <= 0) return ''
  if (len >= raw.length) return raw
  let end = len
  if (isHighSurrogate(raw.charCodeAt(end - 1)) && isLowSurrogate(raw.charCodeAt(end))) {
    end -= 1
  }
  return raw.slice(0, end)
}

function safeSliceTail(raw: string, len: number): string {
  if (len <= 0) return ''
  if (len >= raw.length) return raw
  let start = raw.length - len
  if (isLowSurrogate(raw.charCodeAt(start)) && isHighSurrogate(raw.charCodeAt(start - 1))) {
    start += 1
  }
  return raw.slice(start)
}

function buildSeparator(omitted: number, opts: { singleLine?: boolean; pointer?: string }): string {
  if (opts.singleLine) {
    return opts.pointer ? ` … (${opts.pointer}) … ` : ' … '
  }
  return `\n… (omitted ${omitted} chars${opts.pointer ? `; ${opts.pointer}` : ''}) …\n`
}

/**
 * Truncates long text keeping both the leading context and trailing conclusions/errors,
 * while guaranteeing strict UTF-16 surrogate-pair safety and `text.length <= maxChars`.
 */
export function truncateHeadTail(
  raw: string,
  opts: HeadTailTruncateOptions,
): HeadTailTruncateResult {
  const maxChars = Math.max(0, Math.floor(opts.maxChars))
  if (raw.length <= maxChars) {
    return { text: raw, truncated: false, omittedChars: 0 }
  }
  if (maxChars === 0) {
    return { text: '', truncated: true, omittedChars: raw.length }
  }
  const headRatio =
    opts.headRatio !== undefined ? Math.min(0.9, Math.max(0.1, opts.headRatio)) : 0.55
  const probeSep = buildSeparator(raw.length, opts)
  const probeAvailable = maxChars - probeSep.length
  if (probeAvailable < 16) {
    const ellipsis = '…'
    if (maxChars <= 1) {
      const text = raw.length > 0 ? ellipsis.slice(0, maxChars) : ''
      return { text, truncated: true, omittedChars: raw.length }
    }
    const head = safeSliceHead(raw, maxChars - ellipsis.length)
    const text = `${head}${ellipsis}`
    return { text, truncated: true, omittedChars: raw.length - head.length }
  }

  let headLen = Math.max(1, Math.floor(probeAvailable * headRatio))
  let tailLen = Math.max(1, probeAvailable - headLen)
  let head = safeSliceHead(raw, headLen)
  let tail = safeSliceTail(raw, tailLen)
  let omitted = Math.max(0, raw.length - head.length - tail.length)
  let sep = buildSeparator(omitted, opts)

  // Shrink slightly if digit count in omitted length pushed total slightly above maxChars.
  let assembled = `${head}${sep}${tail}`
  if (assembled.length > maxChars) {
    const excess = assembled.length - maxChars
    const trimHead = Math.min(head.length - 1, Math.ceil(excess / 2))
    const trimTail = Math.min(tail.length - 1, excess - trimHead)
    headLen = Math.max(1, head.length - trimHead)
    tailLen = Math.max(1, tail.length - trimTail)
    head = safeSliceHead(raw, headLen)
    tail = safeSliceTail(raw, tailLen)
    omitted = Math.max(0, raw.length - head.length - tail.length)
    sep = buildSeparator(omitted, opts)
    assembled = `${head}${sep}${tail}`
    if (assembled.length > maxChars) {
      const fallbackHead = safeSliceHead(raw, Math.max(0, maxChars - 1))
      return {
        text: `${fallbackHead}…`,
        truncated: true,
        omittedChars: raw.length - fallbackHead.length,
      }
    }
  }

  return {
    text: assembled,
    truncated: true,
    omittedChars: omitted,
  }
}

export const FTS_INDEX_MAX_CHARS = 64_000

const CJK_CHAR_RE = /([\u3400-\u9fff\uf900-\ufaff\u3040-\u30ff\uac00-\ud7af])/g

/**
 * Normalizes text for SQLite FTS5 `unicode61` indexing/querying by inserting spaces
 * around CJK/Kana/Hangul characters while keeping Latin words, numbers, underscores,
 * and IDs intact. Paired with double-quoted phrase queries, 1/2/3+ char CJK substrings
 * match strictly adjacently.
 */
export function normalizeTextForFts(raw: string): string {
  const bounded = raw.length > FTS_INDEX_MAX_CHARS ? safeSliceHead(raw, FTS_INDEX_MAX_CHARS) : raw
  return bounded.replace(CJK_CHAR_RE, ' $1 ').replace(/\s+/g, ' ').trim()
}

function escapeFtsPhrase(term: string): string {
  return term.replace(/"/g, '').trim()
}

/**
 * Builds a safe SQLite FTS5 MATCH expression from user/agent search input.
 * Supports double-quoted phrases, `|` / uppercase `OR` group separators, and
 * `relaxed: true` (OR within groups instead of AND).
 */
export function buildFtsMatchQuery(rawQuery: string, opts?: { relaxed?: boolean }): string | null {
  const input = String(rawQuery ?? '').trim()
  if (!input) return null

  const groups: string[][] = [[]]
  const tokenRe = /"([^"]*)"|(\|)|(\S+)/g
  for (const m of input.matchAll(tokenRe)) {
    const quoted = m[1]
    const pipe = m[2]
    const bare = m[3]
    if (pipe !== undefined) {
      if (groups[groups.length - 1]!.length > 0) groups.push([])
      continue
    }
    if (bare === 'OR') {
      if (groups[groups.length - 1]!.length > 0) groups.push([])
      continue
    }
    const piece = quoted !== undefined ? quoted : (bare ?? '')
    const normalized = escapeFtsPhrase(normalizeTextForFts(piece))
    if (!normalized) continue
    groups[groups.length - 1]!.push(`"${normalized}"`)
  }

  const innerOp = opts?.relaxed ? ' OR ' : ' AND '
  const builtGroups = groups
    .filter((g) => g.length > 0)
    .map((g) => (g.length === 1 ? g[0]! : `(${g.join(innerOp)})`))
  if (builtGroups.length === 0) return null
  return builtGroups.length === 1 ? builtGroups[0]! : builtGroups.join(' OR ')
}

function pushText(out: string[], val: unknown): void {
  if (typeof val === 'string') {
    const t = val.trim()
    if (t) out.push(t)
  }
}

/**
 * Extracts searchable text fields from a conversation entry (excluding base64 images)
 * for indexing into `conversation_fts`.
 */
export function extractConversationFtsFields(bodyOrEntry: string | Record<string, unknown>): {
  content: string
  author: string
  scope: string
} {
  let entry: Record<string, unknown> | null = null
  if (typeof bodyOrEntry === 'string') {
    try {
      const parsed = JSON.parse(bodyOrEntry) as unknown
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        entry = parsed as Record<string, unknown>
      }
    } catch {
      return { content: normalizeTextForFts(bodyOrEntry), author: '', scope: 'main' }
    }
  } else if (bodyOrEntry && typeof bodyOrEntry === 'object') {
    entry = bodyOrEntry
  }
  if (!entry) return { content: '', author: '', scope: 'main' }

  const parts: string[] = []
  pushText(parts, entry.text)
  pushText(parts, entry.ticketId)

  const taskCard = entry.taskCard as Record<string, unknown> | undefined
  if (taskCard && typeof taskCard === 'object') {
    pushText(parts, taskCard.title)
    pushText(parts, taskCard.summary)
  }
  if (Array.isArray(entry.taskCards)) {
    for (const rawCard of entry.taskCards) {
      if (rawCard && typeof rawCard === 'object') {
        const tc = rawCard as Record<string, unknown>
        pushText(parts, tc.title)
        pushText(parts, tc.summary)
      }
    }
  }
  const planCard = entry.planCard as Record<string, unknown> | undefined
  if (planCard && typeof planCard === 'object') {
    pushText(parts, planCard.title)
    pushText(parts, planCard.summary)
    pushText(parts, planCard.slug)
  }
  const planNotice = entry.planNotice as Record<string, unknown> | undefined
  if (planNotice && typeof planNotice === 'object') {
    pushText(parts, planNotice.title)
    pushText(parts, planNotice.summary)
    pushText(parts, planNotice.slug)
  }
  const receipt = entry.planChangeReceipt as Record<string, unknown> | undefined
  if (receipt && typeof receipt === 'object') {
    pushText(parts, receipt.changeSummary)
  }
  const questionCard = entry.questionCard as Record<string, unknown> | undefined
  if (questionCard && typeof questionCard === 'object') {
    pushText(parts, questionCard.title)
    pushText(parts, questionCard.context)
    if (Array.isArray(questionCard.questions)) {
      for (const rawQ of questionCard.questions) {
        if (rawQ && typeof rawQ === 'object') {
          pushText(parts, (rawQ as Record<string, unknown>).prompt)
        }
      }
    }
  }

  const author = typeof entry.author === 'string' ? entry.author.trim() : ''
  const scope = typeof entry.to === 'string' && entry.to.trim() ? entry.to.trim() : 'main'
  return {
    content: normalizeTextForFts(parts.join('\n')),
    author,
    scope,
  }
}

/**
 * Slices a string chunk by `[offset, offset + maxChars)` without splitting UTF-16 surrogate pairs.
 */
export function sliceSafeUtf16(
  raw: string,
  offset: number,
  maxChars: number,
): { text: string; start: number; end: number; hasMore: boolean } {
  const safeMax = Math.max(1, Math.floor(maxChars))
  let start = Math.min(raw.length, Math.max(0, Math.floor(offset)))
  if (
    start > 0 &&
    start < raw.length &&
    isLowSurrogate(raw.charCodeAt(start)) &&
    isHighSurrogate(raw.charCodeAt(start - 1))
  ) {
    start += 1
  }
  let end = Math.min(raw.length, start + safeMax)
  if (
    end < raw.length &&
    end > start &&
    isHighSurrogate(raw.charCodeAt(end - 1)) &&
    isLowSurrogate(raw.charCodeAt(end))
  ) {
    end -= 1
  }
  return {
    text: raw.slice(start, end),
    start,
    end,
    hasMore: end < raw.length,
  }
}

const SECRET_URL_CRED_RE = /([a-zA-Z][a-zA-Z0-9+.-]*:\/\/)([^/\s@]+)@/g
const SECRET_BEARER_RE = /\b(Bearer)\s+[A-Za-z0-9._~+/=-]{6,}/gi
const SECRET_BASIC_RE = /\b(Basic)\s+[A-Za-z0-9+/=]{6,}/gi
const SECRET_KV_RE =
  /(\b(?:[A-Z0-9_]*(?:TOKEN|API_KEY|APIKEY|SECRET|PASSWORD|PASSWD|AUTH_HEADER|PRIVATE_KEY|AUTHORIZATION))[A-Z0-9_]*\s*[=:]\s*)(?:"[^"]*"|'[^']*'|\S+)/gi
const SECRET_QUERY_RE =
  /([?&](?:access_token|api_key|apikey|token|secret|password|passwd|auth|key)=)([^&#\s]+)/gi
const SECRET_GH_TOKEN_RE = /\b(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+)\b/g

/**
 * Redacts credentials, tokens, URL userinfo, sensitive query parameters, and any
 * caller-supplied secret values from diagnostic text (such as error messages,
 * subprocess stderr, or HTTP error bodies).
 */
export function redactSensitiveText(raw: string, extraSecrets?: Iterable<string>): string {
  if (!raw) return raw
  let out = raw
  if (extraSecrets) {
    const uniqueSecrets = [...new Set<string>(extraSecrets)]
      .map((s) => s.trim())
      .filter((s) => s.length >= 6)
      .sort((a, b) => b.length - a.length)
    for (const secret of uniqueSecrets) {
      if (out.includes(secret)) {
        out = out.split(secret).join('[REDACTED]')
      }
    }
  }
  return out
    .replace(SECRET_URL_CRED_RE, '$1[REDACTED]@')
    .replace(SECRET_BEARER_RE, '$1 [REDACTED]')
    .replace(SECRET_BASIC_RE, '$1 [REDACTED]')
    .replace(SECRET_KV_RE, '$1[REDACTED]')
    .replace(SECRET_QUERY_RE, '$1[REDACTED]')
    .replace(SECRET_GH_TOKEN_RE, '[REDACTED]')
}

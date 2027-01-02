// Shared redaction and size-capping utilities for read-only diagnostic outputs.
// Ensures tokens, secrets, auth headers, and oversized untrusted payloads never leak.

const SENSITIVE_SINGLE_TOKENS = new Set([
  'token',
  'tokenhash',
  'password',
  'passwords',
  'passwd',
  'passphrase',
  'secret',
  'secrets',
  'apikey',
  'privatekey',
  'sessionkey',
  'signingkey',
  'authkey',
  'encryptionkey',
  'decryptionkey',
  'masterkey',
  'hmackey',
  'accesskey',
  'authorization',
  'cookie',
  'cookies',
  'credential',
  'credentials',
])

const SENSITIVE_COMPOUND_PAIRS = new Set([
  'api_key',
  'private_key',
  'session_key',
  'signing_key',
  'auth_key',
  'pass_phrase',
  'encryption_key',
  'decryption_key',
  'master_key',
  'hmac_key',
  'access_key',
])

const TOKEN_METRIC_SUFFIXES = new Set(['count', 'usage', 'limit', 'budget'])

const SECRET_VALUE_PATTERNS: readonly [RegExp, string][] = [
  [/\b(Bearer\s+)[A-Za-z0-9._~+/=-]{8,}/gi, '$1[REDACTED]'],
  [/\b(Basic\s+)[A-Za-z0-9+/=]{8,}/gi, '$1[REDACTED]'],
  [/\b(sk-[A-Za-z0-9_-]{12,})\b/g, '[REDACTED_KEY]'],
  [/\b(gh[pousr]_[A-Za-z0-9]{16,})\b/g, '[REDACTED_GH_TOKEN]'],
  [/\b(xox[baprs]-[A-Za-z0-9-]{12,})\b/g, '[REDACTED_SLACK_TOKEN]'],
  [/([?&](?:token|access_token|api_key|key)=)[^&\s"']+/gi, '$1[REDACTED]'],
]

function normalizeKeyTokens(key: string): string[] {
  return key
    .replace(/([a-z0-9])([A-Z])/g, '$1_$2')
    .replace(/([A-Z]+)([A-Z][a-z])/g, '$1_$2')
    .replace(/([a-zA-Z])([0-9])/g, '$1_$2')
    .replace(/([0-9])([a-zA-Z])/g, '$1_$2')
    .toLowerCase()
    .split(/[^a-z0-9]+/)
    .filter(Boolean)
}

function hasSensitiveTokens(tokens: string[]): boolean {
  if (tokens.length === 0) return false
  for (let i = 0; i < tokens.length; i++) {
    if (SENSITIVE_SINGLE_TOKENS.has(tokens[i])) return true
    if (i + 1 < tokens.length && SENSITIVE_COMPOUND_PAIRS.has(`${tokens[i]}_${tokens[i + 1]}`)) {
      return true
    }
  }
  return false
}

function isPresenceFlagTokens(tokens: string[]): boolean {
  if (tokens.length <= 1) return false
  return tokens[0] === 'has' || tokens[tokens.length - 1] === 'configured'
}

function isNumericTokenMetricTokens(tokens: string[]): boolean {
  let sawTokenMetric = false
  for (let i = 0; i < tokens.length; i++) {
    const tok = tokens[i]
    if (tok === 'token') {
      const prev = i > 0 ? tokens[i - 1] : ''
      const next = i + 1 < tokens.length ? tokens[i + 1] : ''
      if (TOKEN_METRIC_SUFFIXES.has(next) || prev === 'max') {
        sawTokenMetric = true
        continue
      }
      return false
    }
    if (SENSITIVE_SINGLE_TOKENS.has(tok)) return false
    if (i + 1 < tokens.length && SENSITIVE_COMPOUND_PAIRS.has(`${tok}_${tokens[i + 1]}`)) {
      return false
    }
  }
  return sawTokenMetric
}

function shouldRedactProperty(key: string, value: unknown): boolean {
  const tokens = normalizeKeyTokens(key)
  if (!hasSensitiveTokens(tokens)) return false
  // Preserve boolean presence/status flags (e.g. hasRefreshToken, hasSecret, webhookSecretConfigured)
  // only when the value is actually a boolean.
  if (typeof value === 'boolean' && isPresenceFlagTokens(tokens)) return false
  // Preserve benign token counter/limit/usage/budget metrics only when the value is a number.
  if (typeof value === 'number' && isNumericTokenMetricTokens(tokens)) return false
  return true
}

export function isSensitiveKey(key: string): boolean {
  return hasSensitiveTokens(normalizeKeyTokens(key))
}

export function redactText(
  raw: string,
  maxChars = 500,
): { text: string; truncated: boolean; originalChars: number } {
  let out = raw
  for (const [re, replacement] of SECRET_VALUE_PATTERNS) {
    out = out.replace(re, replacement)
  }
  const originalChars = out.length
  if (maxChars > 0 && out.length > maxChars) {
    return {
      text: `${out.slice(0, Math.max(1, maxChars - 1))}…`,
      truncated: true,
      originalChars,
    }
  }
  return { text: out, truncated: false, originalChars }
}

export function redactString(raw: string, maxChars = 500): string {
  return redactText(raw, maxChars).text
}

export function redactValue(
  value: unknown,
  opts: { maxStringChars?: number; maxDepth?: number; maxArrayItems?: number } = {},
  depth = 0,
): unknown {
  const maxStringChars = opts.maxStringChars ?? 400
  const maxDepth = opts.maxDepth ?? 6
  const maxArrayItems = opts.maxArrayItems ?? 50

  if (value === null || value === undefined) return value
  if (typeof value === 'string') return redactString(value, maxStringChars)
  if (typeof value === 'number' || typeof value === 'boolean') return value
  if (depth >= maxDepth) return '[truncated]'

  if (Array.isArray(value)) {
    const sliced = value.slice(0, maxArrayItems).map((item) => redactValue(item, opts, depth + 1))
    if (value.length > maxArrayItems) {
      sliced.push(`… (${value.length - maxArrayItems} more items)`)
    }
    return sliced
  }

  if (typeof value === 'object') {
    const out: Record<string, unknown> = {}
    for (const [k, v] of Object.entries(value as Record<string, unknown>)) {
      if (shouldRedactProperty(k, v)) {
        out[k] = '[REDACTED]'
      } else {
        out[k] = redactValue(v, opts, depth + 1)
      }
    }
    return out
  }

  return String(value)
}

export function redactJsonString(
  raw: string,
  opts: { maxStringChars?: number; maxDepth?: number } = {},
): unknown {
  try {
    const parsed = JSON.parse(raw) as unknown
    return redactValue(parsed, opts)
  } catch {
    return redactString(raw, opts.maxStringChars ?? 400)
  }
}

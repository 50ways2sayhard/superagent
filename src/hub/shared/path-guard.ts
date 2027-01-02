// Unified path safety & home-expansion helpers for Hub modules.
import { extname, isAbsolute, relative, sep } from 'node:path'
import { isSuperAgentDbFilePath } from '../../protocol/db-guard.ts'

export { expandHome } from '../../config/path.ts'

export function isPathInside(candidate: string, root: string): boolean {
  const rel = relative(root, candidate)
  return (
    rel === '' ||
    (!rel.startsWith('..') && rel !== '..' && !isAbsolute(rel) && !rel.startsWith(`..${sep}`))
  )
}

const SENSITIVE_EXTS = ['.pem', '.key', '.p12', '.pfx', '.kdbx']
const SENSITIVE_KEY_PREFIXES = ['id_rsa', 'id_ed25519', 'id_ecdsa', 'id_dsa']
const SENSITIVE_DB_PREFIXES = ['hub.db', 'superagent.db', 'session.sqlite']
const SOURCE_CODE_EXTS = new Set([
  '.ts',
  '.tsx',
  '.mts',
  '.cts',
  '.js',
  '.jsx',
  '.mjs',
  '.cjs',
  '.dart',
  '.py',
  '.go',
  '.rs',
  '.java',
  '.kt',
  '.kts',
  '.rb',
  '.c',
  '.cc',
  '.cpp',
  '.cxx',
  '.h',
  '.hh',
  '.hpp',
  '.cs',
  '.swift',
  '.php',
  '.scala',
  '.lua',
  '.ex',
  '.exs',
  '.md',
  '.mdx',
  '.vue',
  '.svelte',
  '.css',
  '.scss',
  '.less',
  '.html',
  '.graphql',
  '.proto',
])

function isSensitiveSegment(seg: string, allowSourceExt: boolean): boolean {
  const lower = seg.toLowerCase()
  if (lower === '.env' || lower.startsWith('.env.')) return true
  if (lower === 'auth.json') return true
  if (lower === 'integrations.yaml' || lower === 'mcps.yaml' || lower === 'plugins.yaml')
    return true
  if (SENSITIVE_EXTS.some((ext) => lower.endsWith(ext))) return true
  if (SENSITIVE_KEY_PREFIXES.some((p) => lower === p || lower.startsWith(`${p}.`))) return true
  if (
    SENSITIVE_DB_PREFIXES.some(
      (p) => lower === p || lower.startsWith(`${p}-`) || lower.startsWith(`${p}.`),
    )
  )
    return true
  if (lower.includes('secret') || lower.includes('credential')) {
    if (!allowSourceExt) return true
    const ext = extname(lower)
    if (!ext || !SOURCE_CODE_EXTS.has(ext)) return true
  }
  return false
}

const PROTECTED_METADATA_DIRS = new Set(['.git', '.superagent'])

export function isSensitiveFilePath(filePath: string, baseDir?: string): boolean {
  if (isSuperAgentDbFilePath(filePath)) return true
  const isDirHint = /[\\/]$/.test(filePath)
  let candidate = filePath
  if (baseDir && isPathInside(filePath, baseDir)) {
    const rel = relative(baseDir, filePath)
    if (!rel) return false
    candidate = rel
  }
  const normalized = candidate.replace(/\\/g, '/')
  const segments = normalized.split('/').filter(Boolean)
  return segments.some((seg, i) => isSensitiveSegment(seg, !isDirHint && i === segments.length - 1))
}

/**
 * Returns true if `filePath` (relative to `baseDir` when inside it) traverses
 * or targets protected repository/launch metadata directories (`.git`, `.superagent`).
 * Used by write paths so `.git/config`, `.git/hooks/*`, and `.superagent/launch.json`
 * cannot be overwritten via `fs/write` while keeping read workflows functional.
 */
export function isProtectedMetadataPath(filePath: string, baseDir?: string): boolean {
  let candidate = filePath
  if (baseDir && isPathInside(filePath, baseDir)) {
    const rel = relative(baseDir, filePath)
    if (!rel) return false
    candidate = rel
  }
  const normalized = candidate.replace(/\\/g, '/')
  const segments = normalized.split('/').filter(Boolean)
  return segments.some((seg) => PROTECTED_METADATA_DIRS.has(seg.toLowerCase()))
}

// Host-enforced guard against direct SQLite / SuperAgent state database access from agent sessions.
// Lives in `src/protocol/` so both `src/hub/control/guard.ts` and `src/adapters/sessions/*` can
// enforce identical rules without violating the `adapters -> hub` runtime import boundary.

const SUPERAGENT_DB_NAMES = ['hub.db', 'superagent.db', 'session.sqlite']

const SUPERAGENT_DB_BASH_PATTERNS: readonly RegExp[] = [
  // Direct references to SuperAgent SQLite files (including -wal / -shm / -journal siblings).
  /\b(?:hub\.db|superagent\.db|session\.sqlite)(?:-(?:wal|shm|journal))?\b/i,
  // References to $SA_DB / ${SA_DB} env vars in shell commands.
  /(?:\$\{?SA_DB\}?|\bSA_DB\b)/,
  // Direct SQLite CLI or embedded driver invocations targeting .superagent state dirs.
  /\b(?:sqlite3|node:sqlite|better-sqlite3|DatabaseSync)\b[^\n]*(?:\.superagent|hub\.db|superagent\.db|session\.sqlite)/i,
  // Reading SuperAgent CLI token store directly.
  /(?:^|[\s'"`(~/\\])\.superagent(?:\/|\\)config\.json\b/i,
]

export const DB_ACCESS_BLOCK_MESSAGE =
  'Direct access to SuperAgent SQLite databases (hub.db / superagent.db / session.sqlite) or CLI token config is blocked. Use the built-in diagnostic tools (`superagent doctor`, `superagent debug`, or read-only `sa_debug_*` MCP / control tools) instead.'

function isSuperAgentDbSegment(seg: string): boolean {
  const lower = seg.toLowerCase()
  return SUPERAGENT_DB_NAMES.some(
    (name) => lower === name || lower.startsWith(`${name}-`) || lower.startsWith(`${name}.`),
  )
}

export function isSuperAgentDbFilePath(filePath: string): boolean {
  const normalized = filePath.replace(/\\/g, '/').trim()
  if (!normalized) return false
  const segments = normalized.split('/').filter(Boolean)
  if (segments.some((seg) => isSuperAgentDbSegment(seg))) return true
  // Block direct reads/writes of ~/.superagent/config.json (CLI token store)
  for (let i = 0; i < segments.length - 1; i++) {
    if (
      segments[i]!.toLowerCase() === '.superagent' &&
      segments[i + 1]!.toLowerCase() === 'config.json'
    ) {
      return true
    }
  }
  return false
}

export function isSuperAgentDbBashCommand(command: string): boolean {
  const trimmed = command.trim()
  if (!trimmed) return false
  return SUPERAGENT_DB_BASH_PATTERNS.some((re) => re.test(trimmed))
}

function extractFilePathsFromArgs(args: unknown): string[] {
  if (!args || typeof args !== 'object' || Array.isArray(args)) return []
  const rec = args as Record<string, unknown>
  const out: string[] = []
  for (const key of ['path', 'file_path', 'filePath', 'target', 'targetPath', 'file']) {
    const val = rec[key]
    if (typeof val === 'string' && val.trim()) out.push(val.trim())
  }
  return out
}

export function checkDbAccessToolCall(
  call: { name: string; arguments: unknown },
  opts?: { reason?: string },
): { block: string } | undefined {
  const reason = opts?.reason?.trim() || DB_ACCESS_BLOCK_MESSAGE
  if (call.name === 'bash') {
    const command = String(
      (call.arguments as { command?: string } | null | undefined)?.command ?? '',
    )
    if (isSuperAgentDbBashCommand(command)) {
      return { block: reason }
    }
    return undefined
  }
  for (const p of extractFilePathsFromArgs(call.arguments)) {
    if (isSuperAgentDbFilePath(p)) {
      return { block: reason }
    }
  }
  return undefined
}

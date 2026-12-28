// Shared home-directory tilde expansion used by config, hub, runner, and CLI.
import { homedir } from 'node:os'
import { join } from 'node:path'

export function expandHome(raw: string, home = homedir()): string {
  const trimmed = raw.trim()
  if (trimmed === '~') return home
  if (trimmed.startsWith('~/') || trimmed.startsWith('~\\')) {
    return join(home, trimmed.slice(2))
  }
  return raw
}
